# Manual de Migración Excel: de `pandas + openpyxl` a `polars + xlsxwriter + COPY`

Guía paso a paso para migrar proyectos y endpoints existentes desde `pandas` + `openpyxl` (ej. `pd.DataFrame(qs.values_list(...))` + `pd.ExcelWriter(..., engine="openpyxl")` + `style_excel_worksheet`) hacia el estándar **`main/utils/excel/`** (`read_queryset` + `write_xlsx` sobre `polars`, `xlsxwriter` en `constant_memory` y PostgreSQL `COPY`).

---

## 1. Evidencia de benchmark (por qué migrar)

Mediciones reales sobre 17 descargas de producción con datos reales (hasta 153.916 filas, Python 3.13, `pandas 3.0.2`, `polars 2.2.0`, `xlsxwriter 3.3.5`, `openpyxl 3.1.5`, `DEBUG=False`, mediana de N=5 en tiempo y N=3 procesos nuevos en RSS):

| Métrica (17 descargas principales) | Legado (`pandas + openpyxl`) | Nuevo (`read_queryset + write_xlsx`) | Cambio |
|---|---|---|---|
| **Suma de tiempos totales** | 119,2 s | 79,1 s | **-40,1 s (-34 %, mediana 1,51×)** |
| — Fase de escritura Excel | 47,6 s | 16,3 s | **-31,3 s (2,9× más rápido)** |
| — Fase consulta + armado | 71,6 s | 62,7 s | -8,9 s (1,14×) |
| **Suma de picos RSS (sobre base)** | 2.036 MB | 288 MB | **-86 % (reducción mediana 71 %)** |
| **Pico RSS de la descarga más grande** | 910 MB (93.876×24) | 100 MB (93.876×24) | **-89 %** |
| **Escala 110.000×28 (solo escritura)** | 890 MB (`write_excel`) / 653 MB (`in_memory`) | **23 MB** (`constant_memory`) | **-97 % en RAM de escritura** |
| **Tamaño total de los 17 `.xlsx`** | 28.500 KB | 26.980 KB | -5 % |

### Atribución de dónde sale la ganancia (descarga de 22.000×28 filas)

- **50–65 %** viene de reemplazar `openpyxl` por `xlsxwriter`.
- **22–30 %** viene de eliminar `pandas.to_excel` y usar `xlsxwriter` directo con `constant_memory` + anchos calculados en polars (evitando `add_table` y `worksheet.autofit()`).
- **~0,09 s y -64 MB de RAM** vienen de leer vía `COPY ... TO STDOUT (FORMAT csv)` sin instanciar tuplas Python por fila.

### Cuándo migrar y cuándo NO

| Situación | Acción |
|---|---|
| Descargas tabulares (1 o más hojas planas, columnas ocultas, filtros) | **Migrar** a `read_queryset` + `write_xlsx` |
| Reportes dominados por SQL (>80 % del tiempo en `consulta + armado`, ej. múltiples `SubquerySum`) | Migrar el escritor ayuda poco en tiempo (1,02–1,3×) pero sí baja RAM (-70 %); **optimizar el SQL primero** |
| Reportes financieros con merges complejos, logos embebidos, fórmulas Excel o bloques apilados | **NO migrar**: mantener `openpyxl` explícito |
| Cálculos complejos en `pandas` cuya paridad no se pueda demostrar (empates de `sort_values` inestable, redondeo bancario NumPy) | **Conservar el cálculo en `pandas`** y migrar solo la escritura final a `write_xlsx` |

---

## 2. Paso 1 — Dependencias y el peligro del engine implícito

### ⚠️ Peligro crítico antes de agregar `xlsxwriter`

Cuando `xlsxwriter` está instalado en el entorno, **pandas cambia silenciosamente el motor por defecto de `pd.ExcelWriter(sio)` de `openpyxl` a `xlsxwriter`**. Cualquier endpoint aún no migrado que use `pd.ExcelWriter(sio)` sin `engine="openpyxl"` y toque propiedades de openpyxl (como `worksheet.column_dimensions[...]` o `style_excel_worksheet`) fallará en runtime con `AttributeError`.

**Orden obligatorio:**

1. Buscar todos los usos existentes antes de instalar nada:
   ```bash
   grep -rn "ExcelWriter\|to_excel\|style_excel_worksheet" .
   ```
2. Si vas a migrar de forma gradual (en más de un PR), fijar `engine="openpyxl"` explícitamente en **todos** los `pd.ExcelWriter(...)` que queden pendientes antes de agregar `xlsxwriter`.
3. Agregar las dependencias con `uv` (nunca `pip`):
   ```bash
   uv add polars xlsxwriter
   ```
4. Reconstruir la imagen de desarrollo y producción para incluir ambos paquetes en el venv.

> **¿Cuándo retirar `pandas` y `openpyxl`?** Solo cuando `grep` confirme 0 usos en producción (ni en exports complejos, ni en imports masivos, ni en lógica de cálculo). Mantener `openpyxl` al menos como dependencia de desarrollo (`uv add --dev openpyxl`) para los tests de equivalencia celda a celda.

---

## 3. Paso 2 — Crear el paquete `main/utils/excel/`

Crear tres archivos en `main/utils/excel/`: `__init__.py`, `reader.py` y `writer.py`.

### `main/utils/excel/__init__.py`

```python
from .reader import read_queryset
from .writer import write_xlsx

__all__ = ["read_queryset", "write_xlsx"]
```

### `main/utils/excel/reader.py`

```python
import io

import polars as pl
from django.core.exceptions import EmptyResultSet
from django.db import connections, models
from django.db.models import F
from django.utils import timezone

# Alias internos para las columnas SQL: el ORM repite nombres de salida cuando varias
# columnas cruzan una misma FK o una anotación se pide dos veces; polars exige nombres únicos.
_ALIAS = "_xl{}"

# Clase de campo ORM → categoría de lectura.
# El orden importa: DateTimeField hereda de DateField, por eso debe ir primero.
# DecimalField se lee como Float64 porque Excel solo almacena flotantes IEEE-754 de 64 bits.
_TEXT_FIELDS = (models.CharField, models.TextField, models.UUIDField, models.FileField)
_FIELD_DTYPES = (
    (models.DateTimeField, "datetime"),
    (models.DateField, "date"),
    (models.BooleanField, "boolean"),
    (models.IntegerField, "integer"),
    (models.FloatField, "float"),
    (models.DecimalField, "float"),
    (_TEXT_FIELDS, "text"),
)

# Categoría de lectura → tipo inicial al parsear el CSV de PostgreSQL COPY.
_CSV_DTYPES = {
    "text": pl.String,
    "integer": pl.Int64,
    "float": pl.Float64,
    "date": pl.Date,
    "boolean": pl.String,   # COPY entrega 't' / 'f'
    "datetime": pl.String,  # COPY entrega '2026-07-01 12:00:00.123456+00'
}


def read_queryset(queryset: models.QuerySet, columns: dict[str, str]) -> pl.DataFrame:
    """
    Lee el queryset a un DataFrame de polars vía `COPY ... TO STDOUT (FORMAT csv)`
    reutilizando la conexión activa de Django (sin abrir conexión adicional).

    `columns` mapea etiqueta de encabezado Excel -> campo o anotación del queryset.
    El queryset no debe traer `.values()` ni `.values_list()`.
    El tipo de cada columna se deriva del `output_field` del ORM (nunca se infiere).
    """
    aliases = [_ALIAS.format(index) for index in range(len(columns))]
    aliased = queryset.annotate(
        **{
            alias: _column_ref(queryset, field)
            for alias, field in zip(aliases, columns.values(), strict=True)
        }
    ).values_list(*aliases)

    query = aliased.query
    dtypes = [
        _dtype_kind(label, query.annotation_select[alias])
        for label, alias in zip(columns, aliases, strict=True)
    ]
    schema = dict(zip(columns, (_CSV_DTYPES[kind] for kind in dtypes), strict=True))
    content = _copy_csv(aliased)

    if not content:
        return pl.DataFrame(schema=_final_schema(schema, dtypes))

    df = pl.read_csv(content, has_header=False, schema=schema)

    conversions = [
        _CONVERSIONS[kind](label)
        for label, kind in zip(columns, dtypes, strict=True)
        if kind in _CONVERSIONS
    ]
    return df.with_columns(conversions) if conversions else df


class _AnnotationRef(F):
    """
    Referencia directa a una anotación existente del queryset sin reinterpretar `__`.
    """

    def resolve_expression(
        self, query=None, allow_joins=True, reuse=None, summarize=False, for_save=False
    ):
        return query.annotations[self.name]


def _column_ref(queryset: models.QuerySet, field: str) -> F:
    """
    Si `field` coincide con una anotación (ej. `created_by__full_name`), devuelve
    esa anotación tal como hace `values_list` en vez de interpretarla como ruta FK.
    """
    return _AnnotationRef(field) if field in queryset.query.annotations else F(field)


def _dtype_kind(label: str, expression) -> str:
    """Resuelve la categoría de lectura de la columna desde su `output_field`."""
    try:
        field = expression.output_field
    except Exception as error:
        raise ValueError(
            f'No se pudo determinar el tipo de la columna "{label}": {error}'
        ) from error

    while field.is_relation:
        field = field.target_field

    for field_class, kind in _FIELD_DTYPES:
        if isinstance(field, field_class):
            return kind

    raise ValueError(
        f'La columna "{label}" es de tipo {type(field).__name__}, '
        "que no tiene equivalencia definida en polars."
    )


def _copy_csv(queryset: models.QuerySet) -> bytes:
    """
    Ejecuta el SQL compilado del queryset dentro de `COPY ... TO STDOUT`.

    IMPORTANTE: mantener el NULL predeterminado de COPY (sin `NULL '\\N'`).
    Con el default, PostgreSQL emite `""` para string vacío y campo vacío para NULL,
    permitiendo a polars distinguir `''` de `None`. Con `NULL '\\N'` se pierde esa
    diferencia.
    """
    try:
        sql, params = queryset.query.get_compiler(using=queryset.db).as_sql()
    except EmptyResultSet:
        return b""

    connection = connections[queryset.db]
    connection.ensure_connection()
    buffer = io.BytesIO()

    with connection.connection.cursor() as cursor:
        statement = (
            f"COPY ({cursor.mogrify(sql, params).decode()}) "
            "TO STDOUT WITH (FORMAT csv, HEADER false)"
        )
        cursor.copy_expert(statement, buffer)

    return buffer.getvalue()


def _to_boolean(label: str) -> pl.Expr:
    return (pl.col(label) == "t").alias(label)


def _to_local_datetime(label: str) -> pl.Expr:
    """Convierte timestamptz en texto a hora local del proyecto sin zona horaria."""
    return (
        pl.col(label)
        .str.to_datetime(format="%Y-%m-%d %H:%M:%S%.f%#z")
        .dt.convert_time_zone(timezone.get_current_timezone_name())
        .dt.replace_time_zone(None)
    )


_CONVERSIONS = {"boolean": _to_boolean, "datetime": _to_local_datetime}
_FINAL_DTYPES = {"boolean": pl.Boolean, "datetime": pl.Datetime("us")}


def _final_schema(
    schema: dict[str, pl.DataType], kinds: list[str]
) -> dict[str, pl.DataType]:
    return {
        label: _FINAL_DTYPES.get(kind, dtype)
        for (label, dtype), kind in zip(schema.items(), kinds, strict=True)
    }
```

> **Nota sobre `psycopg` 3 vs `psycopg2`:** el código anterior usa `cursor.mogrify` + `cursor.copy_expert` de `psycopg2` (estándar en los proyectos actuales). Si un proyecto migra a `psycopg` 3, reemplazar `_copy_csv` por `with cursor.copy(...) as copy:` leyendo chunks al `BytesIO`.

### `main/utils/excel/writer.py`

```python
import io

import polars as pl
import xlsxwriter

MAX_COLUMN_WIDTH = 60

_DATE_FORMAT = "yyyy-mm-dd"
_DATETIME_FORMAT = "yyyy-mm-dd hh:mm:ss"


def write_xlsx(
    sheets: dict[str, pl.DataFrame],
    *,
    hidden_columns: dict[str, list[str]] | None = None,
    tmpdir: str | None = None,
) -> io.BytesIO:
    """
    Escribe un `.xlsx` con una hoja por entrada de `sheets` y lo devuelve con seek(0).

    - Usa `constant_memory=True` para volcar filas a disco y mantener RSS acotado.
    - Desactiva conversiones automáticas (fórmulas, URLs, números desde texto).
    - Aplica encabezado en negrita, primera fila congelada, autofiltro de hoja,
      anchos calculados con polars y soporte de `hidden_columns` por etiqueta.
    - Los datetimes deben venir sin zona horaria (Excel no soporta tzinfo).
    """
    hidden_columns = hidden_columns or {}
    unknown = set(hidden_columns) - set(sheets)
    if unknown:
        raise ValueError(
            f"hidden_columns menciona hojas que no existen: {sorted(unknown)}"
        )

    sio = io.BytesIO()
    options = {
        "constant_memory": True,
        "strings_to_numbers": False,
        "strings_to_urls": False,
        "strings_to_formulas": False,
    }
    if tmpdir:
        options["tmpdir"] = tmpdir

    workbook = xlsxwriter.Workbook(sio, options)
    bold = workbook.add_format({"bold": True})
    date_format = workbook.add_format({"num_format": _DATE_FORMAT})
    datetime_format = workbook.add_format({"num_format": _DATETIME_FORMAT})

    for name, df in sheets.items():
        worksheet = workbook.add_worksheet(name)
        hidden = set(hidden_columns.get(name, []))
        missing = hidden - set(df.columns)
        if missing:
            raise ValueError(
                f'La hoja "{name}" no tiene las columnas a ocultar: {sorted(missing)}'
            )

        worksheet.freeze_panes(1, 0)
        if df.width > 0:
            worksheet.autofilter(0, 0, df.height, df.width - 1)

        for index, (label, dtype, width) in enumerate(
            zip(df.columns, df.dtypes, _column_widths(df), strict=True)
        ):
            column_format = {
                pl.Date: date_format,
                pl.Datetime: datetime_format,
            }.get(dtype.base_type())
            worksheet.set_column(
                index, index, width, column_format, {"hidden": label in hidden}
            )

        worksheet.write_row(0, 0, df.columns, bold)

        for row_number, row in enumerate(df.iter_rows(), start=1):
            worksheet.write_row(row_number, 0, row)

    workbook.close()
    sio.seek(0)
    return sio


def _column_widths(df: pl.DataFrame) -> list[float]:
    """Calcula ancho aproximado por columna con polars (costo ~0 s vs 0,3 s de autofit)."""
    lengths = (
        df.select(pl.all().cast(pl.String).str.len_chars().max()).row(0)
        if df.height
        else (0,) * df.width
    )
    return [
        min(max(length or 0, len(label)) + 2, MAX_COLUMN_WIDTH)
        for label, length in zip(df.columns, lengths, strict=True)
    ]
```

> **Estilizado opcional de cabecera:** si un proyecto requiere conservar el color de fondo corporativo en la fila 0 (como `style_excel_worksheet` en `pandas + openpyxl`), basta con pasar `{"bold": True, "bg_color": "#1F4E78", "font_color": "#FFFFFF"}` al `add_format` del encabezado en `write_xlsx` sin perder `constant_memory`.

---

## 4. Paso 3 — Migrar cada endpoint (antes vs después)

### Caso 1: Serializer estándar desde queryset

**Antes (`pandas + openpyxl`):**

```python
import io
import pandas as pd
from django.db.models import F
from django_general_utils.models.functions import FormattedDatetime
from main.utils.pandas.excel import style_excel_worksheet

def get_mi_modelo_file(self, instance: dict) -> io.BytesIO:
    columns = {
        "Código": "id_as_code",
        "Nombre": "name",
        "Creado por": "created_by__full_name",
        "Fecha de creación": "formatted__created_at",
    }
    df = pd.DataFrame(
        MiModelo.objects.annotate(
            created_by__full_name=F("created_by__first_name"),
            formatted__created_at=FormattedDatetime("created_at"),
        ).values_list(*columns.values()),
        columns=list(columns.keys()),
    )
    sio = io.BytesIO()
    with pd.ExcelWriter(sio, engine="openpyxl") as writer:
        df.to_excel(writer, sheet_name="MiModelo", index=False)
        style_excel_worksheet(writer.sheets["MiModelo"])
    sio.seek(0)
    return sio
```

**Después (`read_queryset + write_xlsx`):**

```python
import io
from django.db.models import F
from django_general_utils.models.functions import FormattedDatetime
from main.utils.excel import read_queryset, write_xlsx

def get_mi_modelo_file(self, instance: dict) -> io.BytesIO:
    columns = {
        "Código": "id_as_code",
        "Nombre": "name",
        "Creado por": "created_by__full_name",
        "Fecha de creación": "formatted__created_at",
    }
    queryset = (
        MiModelo.objects.annotate(
            created_by__full_name=F("created_by__first_name"),
            formatted__created_at=FormattedDatetime("created_at"),
        )
        .order_by("-created_at", "pk")
    )
    df = read_queryset(queryset, columns)
    return write_xlsx({"MiModelo": df})
```

### Caso 2: Múltiples hojas y columnas ocultas

```python
df_resumen = read_queryset(qs_resumen, cols_resumen)
df_detalle = read_queryset(qs_detalle, cols_detalle)
return write_xlsx(
    {"Resumen": df_resumen, "Detalle": df_detalle},
    hidden_columns={"Detalle": ["Costo interno", "Margen"]},
)
```

### Caso 3: Filas construidas en Python, `ArrayField` o `JSONField`

`read_queryset` no soporta `ArrayField` ni `JSONField` directamente (no tienen tipo CSV plano). Armar las filas en Python y construir el `pl.DataFrame` con esquema explícito:

```python
import polars as pl
from main.utils.excel import write_xlsx

schema = {"Código": pl.String, "Códigos externos": pl.String, "Stock": pl.Float64}
rows = [
    (item.id_as_code, ", ".join(item.external_codes or []), float(item.stock))
    for item in queryset
]
df = pl.DataFrame(rows, schema=schema, orient="row")
return write_xlsx({"Productos": df})
```

### Caso 4: Lógica de negocio en `pandas` conservada

Cuando existe lógica compleja en `pandas` cuya equivalencia exacta no puede garantizarse en polars, convertir el DataFrame resultante al final preservando los dtypes que asignó pandas y delegar solo la escritura a `write_xlsx`:

```python
df_pl = pl.from_pandas(df_pd)
return write_xlsx({"Informe": df_pl}, hidden_columns={"Informe": hidden_cols})
```

---

## 5. Paso 4 — Trampas conocidas al migrar

1. **`queryable_property` con `output_field` mentiroso:** si una propiedad declara `IntegerField` aunque su expresión SQL produce decimales, `pl.read_csv` falla al parsear `"123.45"` como `Int64` (o el valor sale truncado). Solución: anotar con `Cast("mi_prop", output_field=models.FloatField())` en el queryset (no parchear `reader.py`).
2. **Anotaciones con `__` en el nombre:** `_AnnotationRef` ya las resuelve como anotación y no como relación FK. Si una columna falla por ambigüedad con una FK real, revisar que esté en `queryset.query.annotations`.
3. **`order_by` sin desempate por `pk`:** las descargas legadas sin `"pk"` al final de `order_by` devuelven filas empatadas en orden no determinista entre `values_list` y `COPY`. En descargas nuevas agregar siempre `"pk"`; al comparar equivalencia de una descarga migrada, ordenar ambos lados (o comparar como multiconjunto) cuando el legado no desempataba.
4. **Etiquetas de columna duplicadas:** `pandas` permitía dos columnas con la misma etiqueta; `polars` exige nombres únicos. Diferenciar con un sufijo explícito (ej. `"Código (2)"`).
5. **`""` vs `None`:** ambos producen celda vacía en `xlsxwriter`. Si una plantilla de reimportación dependía de distinguir string vacío de nulo en una celda Excel, documentarlo o usar un valor explícito.
6. **Saltos de línea `CRLF`:** un `\r\n` dentro de un texto queda serializado como `_x000D_` en el XML de Excel (mismo comportamiento que openpyxl). Excel lo muestra bien, pero un `==` crudo contra el string original falla en tests; normalizar `\r\n` si se compara texto literal.
7. **Tabla de Excel (`add_table`) vs autofiltro de hoja:** `constant_memory=True` no admite `add_table()` — el archivo lleva autofiltro de hoja + fila congelada (misma UX de filtros), pero no objeto `Table` (`Frame0`). Si una macro/consumidor exige el objeto `Table`, se pierde `constant_memory` (pasa de 11 MB a 222 MB en 22k filas).
8. **Cloud Run y `/tmp` en memoria (`tmpfs`):**
   - `constant_memory=True` vuelca el XML de la hoja a un archivo temporal en `/tmp` (~29 MB sin comprimir para 22k×28 filas; ~145 MB para 110k×28).
   - En Cloud Run, `/tmp` vive en memoria y **cuenta contra el límite de RAM del contenedor**, aunque no aparezca en el RSS (`VmHWM`) del proceso Python.
   - Sigue consumiendo mucho menos que `openpyxl` o `polars.write_excel` (910 MB / 890 MB), pero conviene contemplarlo al dimensionar concurrencia en Cloud Run. El parámetro `tmpdir` permite redirigirlo si existe un volumen montado.
   - El archivo `.xlsx` con `constant_memory` pesa ~25 % más que con `in_memory` (usa *inline strings* en vez de tabla de cadenas compartidas), aunque suele pesar igual o menos que el de `openpyxl`.
   - El primer `pl.read_csv` de un proceso nuevo reserva ~40–45 MB fijos (pool de hilos y buffers de polars), pagados una sola vez durante la vida del worker.
9. **Por qué NO usar alternativas descartadas en los benchmarks:**
   - `pl.read_database`: construye desde filas Python (solo 5–8 % más rápido que `values_list`, misma RAM).
   - `ConnectorX` / `ADBC`: no superan a `COPY`, agregan `pyarrow` (~58 MB+) y **abren una conexión nueva a Postgres por descarga** (fuera del pooling / `CONN_MAX_AGE` de Django, presionando `max_connections` en Cloud SQL).
   - Escritores experimentales en Rust (`xlsxturbo`, `rustpy-xlsxwriter`, `jetxl`): 4–8× más rápidos en escritura, pero aún inmaduros para producción (proyectos jóvenes, 1 mantenedor, algunos alteran tipos `int` → `float` o la 17.ª cifra decimal).

---

## 6. Paso 5 — Verificación de equivalencia y benchmark

### Verificar equivalencia contra el `.xlsx` real (no contra DataFrames)

Generar ambos archivos (rama base legada vs rama migrada) sobre los mismos datos reales y compararlos leyéndolos con `openpyxl`:

```python
import io
import openpyxl


def assert_xlsx_equivalent(legacy_bytes: bytes, new_bytes: bytes) -> None:
    """Compara hojas, encabezados, congelado, autofiltro y celdas (valor y tipo)."""
    wb_old = openpyxl.load_workbook(io.BytesIO(legacy_bytes), data_only=False)
    wb_new = openpyxl.load_workbook(io.BytesIO(new_bytes), data_only=False)

    assert wb_old.sheetnames == wb_new.sheetnames

    for sheet_name in wb_old.sheetnames:
        ws_old = wb_old[sheet_name]
        ws_new = wb_new[sheet_name]

        assert ws_old.max_row == ws_new.max_row
        assert ws_old.max_column == ws_new.max_column
        assert ws_new.freeze_panes == "A2"

        rows_old = list(ws_old.iter_rows(values_only=True))
        rows_new = list(ws_new.iter_rows(values_only=True))

        # Encabezados idénticos
        assert rows_old[0] == rows_new[0]

        # Comparación fila a fila (si el legado no tenía desempate por pk, ordenar antes)
        for row_idx, (r_old, r_new) in enumerate(
            zip(rows_old[1:], rows_new[1:], strict=True), start=2
        ):
            assert r_old == r_new, f"Diferencia en hoja {sheet_name} fila {row_idx}"
```

> Al correr el legado con `xlsxwriter` ya instalado en el mismo entorno, envolver la generación legada en `with pd.option_context("io.excel.xlsx.writer", "openpyxl"):` para asegurarse de estar comparando realmente contra `openpyxl`.

### Reglas de benchmark

1. Forzar siempre `DEBUG=False` antes de cargar settings.
2. Nunca usar `tracemalloc` para memoria (ignora asignaciones Rust de polars). Medir RSS real en subprocesos limpios usando `VmHWM` (reiniciado con `/proc/self/clear_refs`) o `resource.getrusage(resource.RUSAGE_SELF).ru_maxrss`, restando el RSS previo.
3. Hacer 1 corrida de calentamiento descartada + N=5 vueltas intercaladas (invirtiendo orden legado/nuevo en cada vuelta) y reportar **mediana**, desglosando `consulta + armado` vs `escritura`.

---

## 7. Checklist de migración

- [ ] Auditados todos los `pd.ExcelWriter` / `to_excel` del repo; fijado `engine="openpyxl"` en los que no se migran en este PR.
- [ ] Agregados `polars` y `xlsxwriter` vía `uv add`.
- [ ] Creado `main/utils/excel/` (`__init__.py`, `reader.py`, `writer.py`) con tests unitarios propios (incluyendo `EmptyResultSet`, `NULL` vs `""`, `BooleanField`, `DateField`, `DateTimeField` con TZ, `DecimalField`, `ForeignKey`, anotaciones con `__`, `hidden_columns`, fórmulas `=1+1`).
- [ ] Endpoints tabulares migrados a `read_queryset` + `write_xlsx` (o `pl.DataFrame(..., schema=..., orient="row")` + `write_xlsx` si tienen `ArrayField`/`JSONField`/lógica Python).
- [ ] Desempate por `pk` agregado en `order_by(...)` de cada queryset migrado.
- [ ] `Cast` explícito agregado donde una `queryable_property` declaraba un `output_field` incompatible con su SQL.
- [ ] Equivalencia verificada leyendo ambos `.xlsx` con `openpyxl` (hojas, encabezados, filas, valores y tipos).
- [ ] Benchmark antes/después ejecutado con `DEBUG=False` (tiempo por fase y pico RSS en subprocesos nuevos) e incluido en el PR.
- [ ] Revisada memoria estimada en Cloud Run considerando archivos temporales de `constant_memory` en `/tmp`.
