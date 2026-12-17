# Eager Loading, Paginación Segura y Análisis de Rendimiento

Esta guía consolida los patrones para prevenir N+1 (`AutoEagerLoadingMixin` y `AutoEagerLoadingAjaxDatatableMixin`), evitar el `count()` catastrófico en listados paginados y diagnosticar cuellos de botella con mediciones reproducibles.

> **Principio rector:** medir siempre antes y después. Aplicar un mixin o agregar `select_related` **no** da por cerrada la optimización hasta comprobar el conteo de queries contra una base de datos real (`TestQueryCount` comparando 1 fila vs N filas).

---

## 1. Eager loading en DRF ViewSets (`AutoEagerLoadingMixin`)

`AutoEagerLoadingMixin` (`django_general_utils.utils.drf.eager_loading`) deriva `select_related`, `prefetch_related` y `select_properties` introspeccionando el serializer activo, respetando además `?query=` de `django-restql` (`DynamicFieldsMixin`).

```python
from django_general_utils.utils.drf.eager_loading import AutoEagerLoadingMixin


class ProductViewSet(
    AutoEagerLoadingMixin,  # SIEMPRE primero en el MRO
    mixins.ListModelMixin,
    mixins.RetrieveModelMixin,
    GenericViewSet,
):
    queryset = Product.objects.all()  # obligatorio incluso si se sobrescribe get_queryset()
    serializer_class = ProductSerializer
```

### Reglas de `queryset` y `get_queryset()`

1. **Mixin primero en la herencia:** antes de cualquier `mixins.*ModelMixin` y `GenericViewSet`.
2. **`queryset = Modelo.objects.all()` es obligatorio incluso al sobrescribir `get_queryset()`:** `GenericAPIView.get_queryset()`, `SimpleRouter` y `drf-spectacular` dependen de `self.queryset`. Cuando existe `get_queryset()`, usar `.all()` como atributo de respaldo para no duplicar filtros.
3. **TRAMPA FATAL — nunca combinar `super().get_queryset()` con `self.get_eager_queryset(...)`:** en el MRO, `super()` dentro del ViewSet apunta a `AutoEagerLoadingMixin.get_queryset()`, que **ya** aplica eager loading. Envolverlo de nuevo duplica los `Prefetch` y revienta en relaciones anidadas de dos niveles con `ValueError: '<path>' lookup was already seen with a different queryset`:

```python
# ❌ INCORRECTO: doble eager loading
def get_queryset(self):
    return self.get_eager_queryset(super().get_queryset().filter(...))

# ✅ CORRECTO: construir desde el manager sin pasar por super()
def get_queryset(self):
    return self.get_eager_queryset(Product.objects.filter(...))
```

### Qué NO detecta la introspección automática (6 casos reales)

El mixin solo inspecciona `serializer_class._declared_fields` y `@queryable_property` listados en `Meta.fields`. Requieren manejo manual los siguientes casos:

1. **`SerializerMethodField`:** imposible introspeccionar qué relaciones toca el método.
2. **Relaciones anidadas como serializer plano** (`brand = BrandSerializer(...)` sin `LazyRefSerializerField`/`NestedPrimaryKeyRelatedField`): el mixin solo sigue forward-to-one que exponen `get_serializer_class()`, saltándose silenciosamente serializers planos → agregar `select_related("brand")` manual.
3. **Relaciones renderizadas en templates** (ej. un `SerializerMethodField` que llama `render_to_string(...)` iterando una relación reversa) → `prefetch_related(...)` manual.
4. **Un `@property` de Python que resuelve una relación manualmente** (ej. `OtroModelo.objects.filter(pk=self.otro_id).first()`) → no existe en `model._meta.get_fields()`, invisible al análisis estático → `Prefetch(..., to_attr="_prefetched_...")` y fallback en la property.
5. **M2M o relación reversa en `Meta.fields` sin declararla como atributo del serializer:** DRF la auto-genera fuera de `_declared_fields` → `prefetch_related("<campo>")` manual.
6. **Campos `<fk>_id` con `source="<fk>"`:** en versiones antiguas de `django_general_utils` generaban `select_related("<fk>_id")` (`FieldError` inmediato incluso con 0 filas). Confirmar versión actualizada de la librería.

### Cuándo NO usar `AutoEagerLoadingMixin`

- El ViewSet tiene `@action`s que acceden a relaciones vía `self.get_object()` que el serializer de listado no declara.
- Un `Prefetch` requiere un filtro de negocio o de tenant sobre el queryset de la **relación anidada** (un filtro de tenant sobre el queryset raíz sí es compatible).
- El ViewSet no tiene `queryset` real (solo `@action`s custom de reportes o agregación).

> **Endpoints "kitchen sink":** si un serializer tiene múltiples `SerializerMethodField` pesados pensados para consumirse con `?query={ id, name }` en `list` y completos solo en `retrieve`, los tests de conteo de queries deben replicar el `?query=` real del cliente.

---

## 2. Eager loading en `AjaxDatatableView` (`AutoEagerLoadingAjaxDatatableMixin`)

```python
from django_general_utils.utils.drf.eager_loading import AutoEagerLoadingAjaxDatatableMixin


class RequestAjaxDatatableView(
    PermissionRequiredMixin,
    AutoEagerLoadingAjaxDatatableMixin,
    AjaxDatatableView,
):
    model = Request
    eager_loading_relations = ["warehouse"]  # relaciones sin columna en get_column_defs()
    eager_loading_select_properties = {
        "created_by": ["full_name"],  # convierte select_related en Prefetch con select_properties
        "approved_by": ["full_name"],
    }

    def optimize_queryset(self, qs):
        return qs  # OBLIGATORIO (ver regla abajo)
```

### Reglas y trampas críticas en `AjaxDatatableView`

1. **`def optimize_queryset(self, qs): return qs` es SIEMPRE obligatorio** con `select_related` **y** con `select_properties`:
   - Con `select_related`: la implementación base aplica `.only(*columnas)`, que choca con `select_related` y lanza `FieldError: Field X cannot be both deferred and traversed`.
   - Con `select_properties`: `.only()` difiere campos de `BaseV3`, y `FieldTracker.set_saved_fields()` en `Model.from_db()` hace `getattr` sobre cada campo trackeado disparando un **`refresh_from_db()` completo por fila** (un N+1 oculto rastreable solo por traceback hacia `model_utils/tracker.py`).
2. **`select_properties()` no cruza relaciones:** `qs.select_properties("user__full_name")` lanza `QueryablePropertyError`. Usar `eager_loading_select_properties` o batchear en `prepare_results`. Tampoco se puede asignar directamente `instance.user.full_name = val` sin setter (`AttributeError`).
3. **Listar TODAS las `@queryable_property` del propio modelo** en `select_properties(...)` (incluidas las invocadas indirectamente dentro de métodos como `status_as_html` o `source_as_html`), encadenando en `get_initial_queryset()` / `prepare_queryset()`.
4. **Columna con `name` igual al attname de una FK real** (ej. `'request_id'` en vez de `'request'`): `eager_relations_from_column_defs` puede resolver el campo y pasar `'request_id'` a `select_related()` → `FieldError`. Eliminar columnas muertas o renombrar al nombre real de la FK.
5. **`.exists()` / `.count()` por fila en `render_*`:** anotar con `Count(..., distinct=True)` (si solo hace falta conteo/booleano) o usar `Prefetch(..., to_attr=...)` (si hace falta el objeto). Reutilizar anotaciones existentes.
6. **Queries arbitrarias o `@cached_property` no-relación por fila:** batchear en una sola query `IN` dentro de `prepare_results(self, request, qs)`. Al ser `@cached_property` un *non-data descriptor*, asignar `row.mi_prop = objeto` directamente evita que vuelva a ejecutar su query.
7. **Accessor reverso de `OneToOneField`:** a diferencia de una FK nullable, lanza `RelatedObjectDoesNotExist` (subclase de `AttributeError`) cuando no hay match → usar siempre `getattr(instance, "relacion", None)`.
8. **Choices de filtro en `get_column_defs`:** `get_column_defs()` corre en **cada** request AJAX, no solo al cargar la página. Cachear choices costosos para evitar `seq_scan` repetidos.

---

## 3. `count()` catastrófico en ViewSets paginados

Incidente real en producción: un listado paginado sobre ~12.000 filas con `AutoEagerLoadingMixin` + `Pagination` + `@queryable_property(annotation_based=True)` tardó **10+ minutos** (hubo que ejecutar `pg_cancel_backend`). El problema tiene **tres capas independientes**; arreglar solo una no alcanza.

### Capa 1 — `.distinct()` en el queryset base + anotaciones

`Pagination` ejecuta `queryset.count()` sobre el queryset **ya anotado**. Con `.distinct()` + columnas anotadas, Django no puede simplificar a `SELECT COUNT(*)` y genera:

```sql
SELECT COUNT(*) FROM (SELECT DISTINCT <todas las columnas y anotaciones> ...)
```

Evaluando cada `Subquery`/`Exists`/`Count` sobre **todas** las filas coincidentes, sin `LIMIT`.

- **Regla:** nunca poner `.distinct()` en el `queryset` base del ViewSet. Si un filtro puntual introduce joins `1→N`, ese filtro aplica `.distinct()` solo cuando está activo.

### Capa 2 — Mezclar `queryable_property` `Count()`-based con `Subquery`/`Exists`-based

Una anotación `Count()` fuerza `GROUP BY` en toda la query. Si en el mismo `select_properties()` convive una `Subquery`/`Exists` correlacionada, SQL obliga a incluir esa expresión en el `GROUP BY`, reevaluando la subquery por cada fila pre-agrupada del join (costo estimado saltó de ~500 a ~2.000.000 incluso paginando 12 filas conocidas por PK, sin `.distinct()`).

Lo mismo ocurre al anotar dos `Count()` de relaciones distintas en el mismo `annotate()` (producto cartesiano / fan-out).

- **Regla:** si un modelo tiene alguna `queryable_property` basada en `Subquery`/`Exists`, **todas** las `queryable_property` `Count()`-based de ese modelo deben convertirse al patrón `Coalesce(Subquery(...), 0)`:

```python
def fast_related_count(related_model, fk_field: str) -> Coalesce:
    return Coalesce(
        Subquery(
            related_model.objects.filter(**{f"{fk_field}_id": OuterRef("pk")})
            .values(f"{fk_field}_id")
            .annotate(total=Count("pk"))
            .values("total")[:1],
            output_field=models.IntegerField(),
        ),
        0,
    )
```

### Capa 3 — Paginar sobre el queryset "bare" y aplicar eager loading solo a los PKs de la página

Cuando un ViewSet paginado con `AutoEagerLoadingMixin` tiene anotaciones costosas, sobrescribir `list()` para que `filter_queryset()` y `paginate_queryset()` (incluido su `.count()`) operen sobre un queryset plano, y recién después aplicar `get_eager_queryset()` sobre los `pks` de la página:

```python
class MiModeloViewSet(AutoEagerLoadingMixin, mixins.ListModelMixin, GenericViewSet):
    queryset = MiModelo.objects.all()
    serializer_class = MiModeloSerializer

    def list(self, request, *args, **kwargs):
        bare_qs = self.filter_queryset(MiModelo.objects.order_by("-created_at", "pk"))
        page = self.paginate_queryset(bare_qs)

        if page is None:
            eager_qs = self.get_eager_queryset(MiModelo.objects.filter(pk__in=bare_qs))
            serializer = self.get_serializer(eager_qs, many=True)
            return Response(serializer.data)

        pks = [obj.pk for obj in page]
        by_pk = {
            obj.pk: obj
            for obj in self.get_eager_queryset(MiModelo.objects.filter(pk__in=pks))
        }
        ordered_page = [by_pk[pk] for pk in pks if pk in by_pk]

        serializer = self.get_serializer(ordered_page, many=True)
        return self.get_paginated_response(serializer.data)
```

> **Ordenar con agregados:** toda consulta con `GROUP BY` ignora `Meta.ordering` en Django ≥ 3.1 y dispara `UnorderedObjectListWarning`. Declarar explícitamente `ordering = ["-created_at", "pk"]` (con desempate por `pk`).

### Anti-patrón descartado: NO usar `.values("pk").count()` en un `Paginator` custom

Parece intuitivo sobrescribir el conteo con `self.object_list.values("pk").count()`, pero **no funciona** (probado y revertido con test de regresión):
- Las anotaciones de `select_properties()`/`annotate()` **sobreviven** al truncado de `.values("pk")` y PostgreSQL las sigue evaluando igual.
- Si además hay `.distinct()`, `.values("pk")` **empeora** el `GROUP BY` (agrupa por cada campo del modelo en vez de simplificar).

### Checklist de 4 puntos antes de dar por resuelto un `.count()` lento

1. `queryset` base del ViewSet **sin** `.distinct()` (si algún filter backend lo necesita, aplicarlo condicionado solo cuando ese filtro está activo).
2. Ningún `select_properties()`/`annotate()` mezcla una `queryable_property` `Count()`-based con una `Subquery`/`Exists`-based (ni dos `Count()` de relaciones distintas) — convertir todas las `Count()` a `Coalesce(Subquery(...), 0)`.
3. Si el ViewSet usa `AutoEagerLoadingMixin` y el `.count()` sigue siendo el cuello de botella, `list()` pagina sobre un queryset "bare" y aplica eager loading solo a los PKs de la página resultante.
4. Medir con `EXPLAIN (ANALYZE, BUFFERS)` y `CaptureQueriesContext` contra volumen realista de datos — un `.count()` rápido con 20 filas no descarta un bug que escala con el tamaño de la tabla.

---

## 4. Metodología de diagnóstico y análisis de carga

### Regla de oro: nunca medir con `runserver`, `DEBUG=True` ni `ENABLE_SILK=True`

- **`manage.py runserver`** no maneja concurrencia real (tiempos 3–5× peores que producción, llevando a diagnósticos falsos). Levantar siempre el servidor real de producción (**Gunicorn** para HTTP sync o **Daphne** si hay WebSockets) en otro puerto (ej. `8002`) con `-e DEBUG=False`.
- **`DEBUG=True`** almacena el historial de todas las queries en memoria (`connection.queries`).
- **`ENABLE_SILK=True` (`django-silk`)**: inserta filas en `silk_request`/`silk_sqlquery` en cada query.
  - Usar Silk **solo** para identificar *ranking relativo* de vistas lentas; luego **apagarlo** (`ENABLE_SILK=False`) antes de correr `CaptureQueriesContext` o Locust.
  - **Contamina `pytest`:** `ENABLE_SILK=True` en `.env` provoca fallos intermitentes (±1–2 queries) en `TestQueryCount`. Mantenerlo en `False` por defecto. Recordar que `docker compose restart` **no** recarga `.env`: usar `docker compose up -d <servicio>`.
  - **Multi-tenant:** `silk` vive en `SHARED_APPS` (`public`), por lo que `/silk/` (restringido a `is_superuser`) expone SQL de todos los tenants; no dejarlo activo más tiempo del necesario.
  - Al instalar `silk` en un contenedor con `uv`, usar `uv sync --active` (sin `--active` instala en `.venv` y no en `/opt/venv`).

### 1. Aislar N+1 con `CaptureQueriesContext` y traceback

```python
from collections import Counter
from django.db import connection
from django.test.utils import CaptureQueriesContext

with CaptureQueriesContext(connection) as ctx:
    resp = client.get("/ruta/", params, HTTP_ACCEPT="application/json")

# En multi-tenant por schema, descontar SET search_path (~50 % del conteo bruto)
real_queries = [q for q in ctx.captured_queries if not q["sql"].startswith("SET search_path")]
print("queries:", len(real_queries), "sql_s:", sum(float(q["time"]) for q in real_queries))

for prefix, count in Counter(q["sql"][:100] for q in real_queries).most_common(15):
    print(f"{count:>4} | {prefix}")
```

Si un bucket repetido no muestra desde dónde se dispara (por ejemplo, render genérico de `ajax_datatable` o `FieldTracker`), interceptar temporalmente `execute` con `traceback.extract_stack()`:

```python
import traceback

captured = []
orig_execute = connection.cursor().__class__.execute

def wrapped_execute(self, sql, params=None):
    if "tabla_sospechosa" in sql:
        captured.append(list(traceback.extract_stack()))
    return orig_execute(self, sql, params)

connection.cursor().__class__.execute = wrapped_execute
```

### 2. Medir el costo de una `queryable_property` y `EXPLAIN (ANALYZE, BUFFERS)`

Una `queryable_property` costosa no suma queries (no aparece como N+1): suma tiempo **dentro** de una sola query. Comparar `sum(float(q["time"]))` con y sin `.select_properties("...")` y revisar `EXPLAIN (ANALYZE, BUFFERS)` buscando:
- `Seq Scan` sobre tablas grandes (`n_live_tup` alto).
- `SubPlan` / `InitPlan` dentro de un `Nested Loop` con `Rows Removed by Filter` alto.

> **En tests automatizados (`TestQueryCount`), asertar siempre conteo de queries (1 fila vs N filas), NUNCA tiempo en milisegundos** (el tiempo en CI fluctúa y produce ruido).

### 3. Diagnóstico en vivo en PostgreSQL (solo lectura)

- **`pg_stat_statements`** (requiere extensión; pedir confirmación antes de `CREATE EXTENSION` en producción): mapear tablas (`<app>_<modelo>`), detectar `_similarity` (búsqueda V1), `COUNT(*) FROM (SELECT DISTINCT ...)` (paginación con `.distinct()`), o `ORDER BY` dentro de ramas de `UNION`.
- **Sin extensiones (`pg_stat_user_tables` y `pg_stat_activity`):**
  ```sql
  SELECT schemaname, relname, seq_scan, last_seq_scan, n_live_tup
  FROM pg_stat_user_tables
  WHERE schemaname NOT IN ('pg_catalog', 'information_schema')
  ORDER BY seq_scan DESC LIMIT 15;
  ```
  En multi-tenant, agrupar/filtrar por `schemaname`. Un `seq_scan` alto en tabla chica con `now() - last_seq_scan` en segundos suele indicar `choices` sin cachear en `get_column_defs`.
- **Advisory lock de `BaseV3` (`pg_advisory_xact_lock`):** `BaseV3` asigna `MAX(id) + 1` bajo un lock transaccional por **tabla** (`cls._meta.db_table`). Protege la consistencia ante concurrencia sin `select_for_update()`, pero serializa inserciones concurrentes sobre la misma tabla aunque toquen entidades distintas. Detectar contención en `pg_stat_activity`:
  ```sql
  SELECT pid, wait_event_type, wait_event, now() - query_start AS running_for, left(query, 120)
  FROM pg_stat_activity
  WHERE wait_event_type = 'Lock' AND wait_event = 'advisory'
  ORDER BY query_start;
  ```

### 4. Pruebas de carga con Locust

- Versionar `locustfile.py` en la raíz del repo, **sin agregar `locust` a `pyproject.toml`**: instalarlo en un venv descartable en `/tmp/locust-venv` para no ensuciar el venv de `uv`.
- **Nunca hardcodear credenciales:** leer `LOCUST_PASSWORD` desde variable de entorno y fallar al arrancar si falta.
- Separar usuarios de solo lectura de usuarios de escritura (los de escritura solo corren contra tenants de prueba desechables).
- Validar con **volumen realista de datos**. Si hay que sembrar datos sintéticos en multi-tenant, usar `tenant_context(client)` (no `schema_context`, porque `FakeTenant` falla en factories que tocan `connection.tenant`) y reutilizar FKs existentes.
- **No correr Locust para diagnosticar un N+1** (usar `CaptureQueriesContext` primero) ni contra producción sin autorización explícita.

### Ciclo completo de investigación

1. Identificar endpoint lento (`pg_stat_statements` o Silk temporal en tráfico de muestra).
2. Apagar Silk (`ENABLE_SILK=False`) y confirmar con request aislada (sin búsqueda vs con búsqueda) + `CaptureQueriesContext` + `EXPLAIN (ANALYZE, BUFFERS)`.
3. Aplicar fix + escribir test de regresión `TestQueryCount` (1 fila vs N filas).
4. Reiniciar Gunicorn/Daphne (`DEBUG=False`) y validar bajo concurrencia con Locust.
5. Reportar antes/después con cifras concretas (queries, p50, p95, máx, RPS, % errores).

> **Cuándo evaluar Go híbrido:** si tras agotar la optimización SQL/ORM (`EXPLAIN ANALYZE`, índices, `TENANT_LIMIT_SET_CALLS`) el cuello de botella sigue siendo memoria RAM de Python en jobs ETL, saturación de workers por espera I/O externa o serialización/concurrencia HTTP/WebSocket, consultar la skill `django-go-hybrid` antes de escalar instancias verticalmente.
