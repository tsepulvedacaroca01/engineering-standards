# Excel — Exportación e Importación Masiva

Esta guía define el estándar de generación (export) y carga masiva (import) de archivos `.xlsx` en Django + DRF.

---

## 1. Elección de motor para exportaciones

| Tipo de exportación | Motor estándar | Por qué |
|---|---|---|
| **Listados y reportes tabulares** (1 o más hojas planas, columnas ocultas, filtros) — **default** | **`.xlsx` con `polars` + `xlsxwriter` + PostgreSQL `COPY`** (`main/utils/excel/`: `read_queryset` + `write_xlsx`, `constant_memory=True`, `strings_to_formulas=False`) | Medido sobre 17 descargas reales: **-34 % de tiempo total** (mediana **1,51×**, fase de escritura **2,9×**) y **-86 % en suma de picos RSS** (2.036 MB → 288 MB; pico máximo 910 MB → 100 MB). **Nunca CSV para exportaciones masivas.** |
| **Reportes financieros / layouts complejos** (múltiples bloques apilados con celdas combinadas, **imágenes/logos embebidos**, **fórmulas Excel**, plantillas multi-hoja muy estilizadas) — **excepción** | **`openpyxl`** | `xlsxwriter` en modo `constant_memory` escribe fila por fila sin merges retroactivos ni manipulación arbitraria de celdas ya escritas |

> Para migrar proyectos o endpoints existentes desde `pandas + openpyxl` al estándar `polars + xlsxwriter + COPY`, seguir el manual paso a paso en [excel-migration-polars.md](excel-migration-polars.md).

---

## 2. Exportación tabular estándar (`read_queryset` + `write_xlsx`)

### Estructura de archivos

```text
main/utils/excel/
  __init__.py                  ← exporta read_queryset y write_xlsx
  reader.py                    ← COPY ... TO STDOUT (FORMAT csv) → pl.DataFrame
  writer.py                    ← xlsxwriter constant_memory → io.BytesIO

<app>/
  serializers/v1/<modelo>/
    download.py                ← <Modelo>DownloadSerializer (o <modelo>_download.py si no hay subpaquete)
  viewsets/v1/<modelo>.py      ← @action download en el ViewSet existente
```

### Serializer básico (desde queryset)

```python
# <app>/serializers/v1/<modelo>/download.py
import io

from django.db.models import F
from django_general_utils.models.functions import FormattedDatetime
from rest_framework import serializers

from <app>.models import MiModelo
from main.utils.excel import read_queryset, write_xlsx


class MiModeloDownloadSerializer(serializers.Serializer):
    mi_modelo_file = serializers.SerializerMethodField()

    def get_mi_modelo_file(self, instance: dict) -> io.BytesIO:
        columns = {
            "Código": "id_as_code",
            "Nombre": "name",
            "Creado por": "created_by__full_name",
            "Fecha de creación": "formatted__created_at",
        }

        queryset = (
            MiModelo.objects.annotate(
                created_by__full_name=F("created_by__full_name"),
                formatted__created_at=FormattedDatetime("created_at"),
            )
            .order_by("-created_at", "pk")  # SIEMPRE desempate por pk
        )
        df = read_queryset(queryset, columns)

        return write_xlsx({"MiModelo": df})

    def create(self, validated_data: dict) -> dict:
        return validated_data
```

### Variante avanzada (con parámetros de filtro y nombre dinámico)

```python
class MiModeloDownloadSerializer(serializers.Serializer):
    mi_modelo_file = serializers.SerializerMethodField()
    file_name = serializers.SerializerMethodField()
    started_at = serializers.DateField()
    ended_at = serializers.DateField()

    def validate(self, attrs: dict) -> dict:
        # Rango inclusivo en ambos extremos: inicio == término es un día válido
        if attrs["started_at"] > attrs["ended_at"]:
            raise serializers.ValidationError({
                "started_at": "La fecha de inicio no puede ser mayor a la fecha de término.",
                "ended_at": "La fecha de término no puede ser menor a la fecha de inicio.",
            })
        return attrs

    def get_file_name(self, instance: dict) -> str:
        from django.utils import timezone

        now = timezone.now().strftime("%Y-%m-%d_%H-%M-%S")
        return f"mi_modelo_{now}.xlsx"

    def get_mi_modelo_file(self, instance: dict) -> io.BytesIO:
        # ... construir queryset filtrado con instance["started_at"] y instance["ended_at"]
        return write_xlsx({"MiModelo": df})

    def create(self, validated_data: dict) -> dict:
        return validated_data
```

### Los 3 enfoques soportados por `write_xlsx`

1. **Queryset directo (`read_queryset` + `write_xlsx`):** el caso general. `read_queryset` ejecuta `COPY (...) TO STDOUT (FORMAT csv)` sobre la conexión activa de Django (sin abrir conexión nueva, dentro de la misma transacción) y deriva el esquema de polars desde el `output_field` del ORM.
2. **Filas armadas en Python + `write_xlsx`:** cuando los datos provienen de diccionarios agregados en Python o columnas que `read_queryset` no soporta (`ArrayField`, `JSONField`), construir `pl.DataFrame(rows, schema=..., orient="row")` con esquema explícito y pasarlo a `write_xlsx`.
3. **Lógica legada compleja en `pandas` + `write_xlsx`:** si una descarga tiene cálculos complejos en `pandas` cuya traducción no es demostrablemente idéntica (ej. `sort_values` inestable en empates o redondeo bancario NumPy), conservar el cálculo y convertir a `pl.DataFrame` justo antes de llamar a `write_xlsx`.

### Reglas y garantías de `read_queryset` + `write_xlsx`

- Heredar siempre de `serializers.Serializer` (no `ModelSerializer`); `create()` retorna `validated_data`.
- Nunca iterar instancias ORM en Python para construir un listado tabular.
- Declarar en `select_properties(...)` toda `@queryable_property` incluida en `columns` (`id_as_code` es un `CharField` real en `BaseV3`, no lo requiere).
- **`output_field` correcto:** si una `queryable_property` declara un `output_field` distinto de lo que retorna su SQL (ej. `IntegerField` en una división), anotar con `Cast` explícito en el queryset.
- **Desempate obligatorio en `order_by`:** incluir siempre `"pk"` al final de `order_by(...)` para garantizar orden determinista.
- **Etiquetas únicas:** polars exige nombres de columna únicos en `columns`.
- **Valores tal cual:** `write_xlsx` desactiva `strings_to_formulas`, `strings_to_urls` y `strings_to_numbers` (un texto `=1+1` nunca se vuelve fórmula), usa formato General sin redondear, convierte datetimes a la zona horaria local del proyecto sin tzinfo, y escribe `""` y `None` como celda en blanco.
- **Múltiples hojas, trazabilidad y columnas ocultas:** pasar `write_xlsx({"Resumen": df1, "Detalle": df2, "Filtros": df_filters}, hidden_columns={"Detalle": ["ID interno"]})`. En toda exportación masiva filtrable, incluir una hoja **`Filtros`** con etiquetas legibles para el usuario (nunca claves internas de módulos o enums) y usar **siempre `.xlsx` (nunca CSV)**.
- **Memoria en Cloud Run:** `constant_memory` vuelca el XML de la hoja a `/tmp`, que en Cloud Run es memoria (`tmpfs`) y cuenta contra el límite del contenedor (~29 MB por 22k×28 filas; sigue siendo una fracción de openpyxl).

### ViewSet — `@action download`

```python
from django.http import FileResponse
from django.utils import timezone
from django.utils.translation import gettext_lazy as _
from drf_spectacular.utils import extend_schema
from rest_framework import status
from rest_framework.decorators import action


class MiModeloViewSet(mixins.ListModelMixin, GenericViewSet):
    def get_serializer_class(self):
        if self.action == "download":
            return MiModeloDownloadSerializer
        return super().get_serializer_class()

    @extend_schema(
        summary=_("Descargar Excel de MiModelo"),
        responses={200: {"type": "string", "format": "binary"}},
    )
    @action(detail=False, methods=["get"])
    def download(self, request, *args, **kwargs):
        serializer = self.get_serializer(data=request.query_params)
        serializer.is_valid(raise_exception=True)
        serializer.save()

        data = serializer.data
        filename = data.get(
            "file_name",
            f"mi_modelo_{timezone.now().strftime('%Y-%m-%d_%H-%M-%S')}.xlsx",
        )

        return FileResponse(
            data["mi_modelo_file"],
            filename=filename,
            as_attachment=True,
            content_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            status=status.HTTP_200_OK,
        )
```

### Filtros de fecha, MIME y consultas `O(1)`

- **Tipo MIME estándar OpenXML:** usar siempre `XLSX_CONTENT_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"` en `FileResponse` (nunca `"text/xlsx"`).
- **Intervalos semiabiertos compatibles con índices B-Tree:** convertir rangos de fecha a datetimes locales conscientes de zona con helpers compartidos (`local_midnight`, `local_day_end`, `local_day_bounds` en `main/utils/excel/dates.py`) y filtrar con `created_at__gte=start, created_at__lt=end` (nunca `__date__gte`/`__date__lte`, que inhiben índices). Permitir rangos de un solo día (`started_at == ends_at`).
- **Exportación completa opcional (`all_data=BooleanField(default=False)`):** cuando negocio necesite exportar todo el historial sin fechas, declararlo explícitamente en el serializer (omitiendo el filtro de fechas y ajustando `file_name`), respaldado en UI por advertencia y confirmación explícita.
- **Agregaciones `O(1)` en reportes multi-bodega / multi-ubicación:** nunca iterar bodega por bodega o ubicación por ubicación lanzando querysets por cada una. Hacer una única agregación agrupada (`values("product_id", "warehouse_id", "warehouse_location_id").annotate(stock=Sum(...))`) sobre el ledger de movimientos, consultar metadatos de producto en 1 query ordenada por `(código, pk)` y construir los DataFrames en memoria una sola vez.

### Integración Frontend (monolito HTMX/Bootstrap)

- **Cliente estándar reutilizable (`downloadExcelWithAlert` en `static/js/download-utils.js`):** centralizar `fetch(..., { credentials: "same-origin" })`, bloqueo anti doble clic (`triggerEl.dataset.downloading`), `Swal.fire` con `scrollbarPadding: false`, lectura de `Content-Disposition`, detección de redirección HTML por sesión vencida y parsing de errores DRF `400` en vez de duplicar lógica por template.
- **Agrupación y modales de parámetros:** cuando existan 2+ descargas en una vista, agruparlas en un dropdown `Exportar ▾` en cabecera; usar modales HTMX `modal-lg` planos (sin tarjeta anidada) con accesos rápidos homologados (`Hoy`, `Ayer`, `Últimos 7 días`, `Últimos 30 días`, `Mes actual`, `Mes anterior`, y `Todo el historial` con confirmación de precaución), resumen en vivo e `<input type="date">` nativo (`YYYY-MM-DD`).
- Registrar delegación con `content.on(...)` y limpiar en `destroy(content)` cuando haya botones directos fuera de modales HTMX.

---

## 3. Excepción `openpyxl` — Reportes financieros y layouts complejos

Usar `openpyxl` **únicamente** cuando el Excel requiere capacidades que un export tabular en `constant_memory` no ofrece: múltiples bloques apilados con merges, logos/imágenes embebidas, fórmulas Excel o plantillas financieras altamente estilizadas.

### Patrones probados para reportes complejos

- **Bloques apilados en una misma hoja:** extraer un helper `_write_panel_block(sheet, label, block, ...)` a nivel de módulo (no método del serializer) y llamarlo por cada bloque (cabecera + filas + fila Total + fila en blanco).
- **Logos embebidos (`openpyxl.drawing.image.Image`):** resolver la ruta siempre con `django.contrib.staticfiles.finders.find("images/logo.png")` (funciona en dev y prod sin depender de `BASE_DIR` ni `collectstatic`). Reservar fila superior (~70pt) y escalar `img.width`/`img.height` manteniendo proporción manualmente (requiere `Pillow`).
- **Regla "round-then-sum" (redondeo sin decimales):** `cell.number_format = "#,##0"` solo cambia el display y deja el float crudo debajo, haciendo que la suma visual de filas difiera del `TOTAL` en ±1. Redondear el **valor** con `round(valor)` en la granularidad más fina **antes** de escribir y **antes** de acumular subtotales hacia arriba.
- **No fusionar dicts intermedios por clave antes de sumar:** al agregar totales jerárquicos en Python, si una misma clave (ej. un holding) aparece en dos grupos distintos, fusionar dicts sobrescribe silenciosamente el primer valor. Sumar cada grupo por separado y agregar los totales.
- **Paridad de filtros con la pantalla:** DRF descarta en silencio cualquier query param que el `DownloadSerializer` no declare explícitamente (`is_valid()` pasa igual). Auditar **cada** filtro visible en pantalla (período, entidad, unidad, moneda, estado borrador/final, tasa personalizada) comprobando que (a) el serializer lo declara y (b) el builder realmente lo aplica. Reutilizar la misma función de resolución que usa la vista de pantalla.
- **Seguridad en `@action`:** nunca asumir que ocultar un botón en pantalla protege la descarga. Re-validar permisos granulares (ej. `allowed_units_for_user(request.user)`) al inicio de la `@action` antes de leer datos, lanzando `PermissionDenied` si no corresponde.
- **Hoja `"Filtros"` de trazabilidad:** en reportes filtrables, agregar una última hoja con los mismos filtros visibles (usando `"Todas"`/`"Sin datos"` en vez de vacío) más `Fecha de Descarga` y `Usuario`.
- **Hojas espejo de archivos fuente:** persistir las filas crudas completas como `JSONField` de **lista** (una clave de agrupación puede tener múltiples filas en el mismo mes) con metadata por fila (período/origen), mostrar cada fila con su signo original para reconciliación, ordenar por clave ISO (nunca por string legible `"Julio 2026"`), y separar aportes sintéticos en tabla/hoja propia.
- **Engine explícito:** si un proyecto conserva `pd.ExcelWriter` en algún reporte legado mientras `xlsxwriter` está instalado, pasar **siempre** `engine="openpyxl"` explícito (sin él, pandas elige `xlsxwriter` automáticamente y rompe llamadas a API de openpyxl).

---

## 4. Carga masiva Excel (import)

Existen dos variantes según si el negocio exige auditoría persistente de cada archivo subido:

| Variante | Cuándo usarla | Qué persiste | Cómo entrega el reporte |
|---|---|---|---|
| **Con historial (auditada)** | Cargas críticas/financieras donde hay que auditar quién subió qué archivo y re-descargar el original o el reporte después | Modelo dedicado (`file`, `response_file`, `json`) + página "Historial de Cargas" | `response_file` guardado en storage (hojas `"Resumen"`, `"Detalle"`, `"Errores"`) |
| **Sin historial (liviana)** | Catálogos simples con pocos campos donde solo importan los registros creados | Solo los registros del modelo destino (sin modelo de carga nuevo) | Procesamiento síncrono en `POST` retornando `report_base64` en memoria |

### Variante con historial: resumen plano + detalle desglosado

- Guardar el resumen plano en `response["summary"]["success"]` y el desglose dimensional en `response["summary"]["detail"]`.
- Acumular el desglose en un `dict` plano iterando **solo** sobre `to_create` (las filas válidas que efectivamente se persistirán), nunca haciendo `groupby` sobre el DataFrame crudo (incluiría filas rechazadas).
- Agregar `"Detalle"` como hoja adicional en `response_file` junto a `"Resumen"` y `"Errores"`.

### Variante liviana (sin historial)

```text
<app>/
  services/<modelo>_bulk_upload.py     ← dataclass Result + run_<modelo>_bulk_upload(file)
  serializers/v1/<modelo>.py           ← <Modelo>BulkUploadSerializer (validate_file + create)
  viewsets/v1/<modelo>.py              ← @action(detail=False, methods=["post"]) bulk_upload
static/templates/
  plantilla_<modelo>.xlsx              ← plantilla estática con encabezados (sin endpoint)
```

```python
# <app>/services/<modelo>_bulk_upload.py
import base64
from dataclasses import dataclass, field

import polars as pl

from main.utils.excel import write_xlsx


@dataclass
class CatalogBulkUploadResult:
    created: list[str] = field(default_factory=list)
    skipped: list[dict] = field(default_factory=list)

    def to_dict(self) -> dict:
        return {
            "summary": {
                "total_rows": len(self.created) + len(self.skipped),
                "created_count": len(self.created),
                "skipped_count": len(self.skipped),
            },
            "created": self.created,
            "skipped": self.skipped,
            "report_base64": self._build_report_base64(),
        }

    def _build_report_base64(self) -> str:
        """Genera el reporte Excel en memoria (codificado en base64) sin persistirlo."""
        created_df = pl.DataFrame({"Nombre": self.created}, schema={"Nombre": pl.String})
        skipped_df = pl.DataFrame(
            [
                {"Fila": item["row"], "Nombre": item["name"], "Motivo": item["reason"]}
                for item in self.skipped
            ],
            schema={"Fila": pl.Int64, "Nombre": pl.String, "Motivo": pl.String},
        )
        sio = write_xlsx({"Cargados": created_df, "Omitidos": skipped_df})
        return base64.b64encode(sio.read()).decode("ascii")
```

### Reglas obligatorias de carga masiva

1. **Duplicados se omiten, nunca abortan el lote:** registrar cada fila inválida o duplicada (en BD o dentro del archivo) en `skipped` con `row` (`index + 2`, considerando el encabezado) y `reason` legible.
2. **Normalización manual antes de comparar:** si el campo del modelo normaliza al guardar (ej. `AdvancedCharField(to_upper=True, strip=True)`), aplicar `.strip().upper()` manualmente en Python antes de comparar contra `set(Model.objects.values_list("name", flat=True))` — `get_prep_value` no corre en comparaciones Python puras.
3. **Creación segura ante carreras:** usar `get_or_create(name=..., defaults={...})`, nunca `create()` a secas, cuando exista restricción única.
4. **Validación en el serializer:** `FileExtensionValidator(["xlsx"])` + `validate_file` verificando legibilidad y columnas obligatorias, seguido siempre de **`value.seek(0)`** para que el service pueda releer el archivo desde el inicio.
5. **ViewSet `@action bulk_upload`:** agregar `"post"` a `http_method_names`, bifurcar en `get_serializer_class()`, y retornar `Response(serializer.save(), status=status.HTTP_200_OK)` (sin pasar por `serializer.data`).
6. **Descarga client-side del reporte:** convertir `data.report_base64` a `Blob` (`atob` → `Uint8Array`), asignar a `<a id="downloadButton" download="reporte.xlsx">`, y llamar a `URL.revokeObjectURL(...)` antes de crear una nueva URL si el usuario vuelve a subir sin cerrar el modal. Leer errores 400 desde `error.response.data.file`.

---

## 5. Checklist

### Exportación
- [ ] Exportación masiva entrega **siempre `.xlsx`** (nunca CSV) con `read_queryset` + `write_xlsx` (`constant_memory=True`, `strings_to_formulas=False`) e incluye hoja `Filtros` con etiquetas legibles para el usuario (`openpyxl` solo para layouts complejos con merges/logos/fórmulas).
- [ ] Serializer hereda de `serializers.Serializer`, `create()` retorna `validated_data`, campo `<modelo>_file` retorna `io.BytesIO`.
- [ ] `select_properties(...)` declarado para toda `queryable_property`; `Cast` si algún `output_field` difiere del SQL; `order_by(..., "pk")` determinista; rangos de fecha con `local_day_bounds` (`__gte`/`__lt`, no `__date__gte/lte`); `default=<callable>` por request para años/fechas (nunca evaluar `timezone.now().year` al importar); reportes multi-bodega o anuales agregados en `O(1)` queries planas + join en Polars (evitar N subqueries correlacionadas por fila).
- [ ] En reportes tributarios/DTE, filtrar explícitamente documentos emitidos (`status_code=200`) y su tipo: sumar facturas (`33`), restar notas de crédito (`61`) y excluir guías (`52`) o documentos rechazados.
- [ ] ViewSet bifurca en `get_serializer_class()`, responde `FileResponse(..., as_attachment=True, content_type=XLSX_CONTENT_TYPE)`, `@extend_schema` con `format: binary`.
- [ ] Todos los filtros visibles en pantalla declarados en el serializer y aplicados (incluyendo `all_data=True` si ofrece descarga histórica completa con advertencia en UI); permisos granulares re-validados dentro de la `@action`.
- [ ] Frontend conectado mediante `downloadExcelWithAlert()` (anti doble clic, `scrollbarPadding: false`, detección HTML/DRF 400); descargas con parámetros en modal HTMX `modal-lg` plano con presets homologados.
- [ ] En reportes financieros con totales redondeados: aplicar `round()` al valor antes de sumar ("round-then-sum").

### Carga masiva
- [ ] Variante elegida según necesidad de auditoría (con historial vs liviana `base64`).
- [ ] `validate_file` verifica extensión, lectura y columnas requeridas, y ejecuta `value.seek(0)`.
- [ ] Comparación de duplicados normalizada manualmente; inserción con `get_or_create`.
- [ ] Reporte siempre generado aunque `created` o `skipped` esté vacío; `URL.revokeObjectURL` en frontend.
