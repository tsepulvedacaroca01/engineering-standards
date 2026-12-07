# Modelos — Convenciones con `django-general-utils` (`BaseV3`)

## 1. Clase base: `BaseV3`

Todos los modelos de negocio **deben** heredar de `BaseV3` (`django_general_utils.models.BaseV3`), **nunca** de `models.Model` directamente ni de `BaseV2` (legado). Siempre heredar también `Meta` desde `BaseV3.Meta` para conservar señales, ordenamiento y configuración de constraints.

### Campos y capacidades provistos por `BaseV3`

| Campo / Recurso | Tipo | Detalle |
|---|---|---|
| `uuid` (`pk`) | `UUIDField` (PK) | UUIDv7 ordenado por tiempo (`default=uuid7`, `editable=False`, `unique=True`) |
| `id` | `PositiveBigIntegerField` | Secuencia entera única (no es PK), generada con lock atómico; base numérica de `id_as_code` |
| `id_as_code` | `CharField` (`db_index=True`) | **Columna real**, no `queryable_property`. Prefijo configurable con `_ID_AS_CODE_PREFIX_`. Se llena en `save()` y `bulk_create()` |
| `order` | `PositiveIntegerField` (`editable=False`) | Provisto por `OrderedModel` (`django-ordered-model`); soporta `order_with_respect_to` como atributo de clase (fuera de `Meta`) |
| `is_active` | `BooleanField` (`default=True`) | Activación lógica (**no** se filtra automáticamente en `objects.all()`; usar `.active()`) |
| `stopped_at` / `is_stopped` | `DateTimeField` / `queryable_property` | `is_stopped` sigue siendo `queryable_property`: requiere `select_properties("is_stopped")` para `values()`/`values_list()` |
| `created_at` / `updated_at` | `DateTimeField` | Timestamps automáticos |
| `created_by` / `updated_by` | `ForeignKey -> User` | Completados automáticamente en `save()` vía `HistoryRequestMiddleware` + `GlobalRequest` |
| `tracker` | `FieldTracker` | Inyectado automáticamente para `has_changed()` y `previous()` |
| `history` | `simple_history` | Auditoría histórica por tabla |
| `get_<campo>_format_decimal()` / `_currency()` | Métodos auto-generados | Inyectados por metaclase para campos numéricos y propiedades tipadas `-> int` / `-> float` |

```python
from django.db import models
from django.utils.translation import gettext_lazy as _
from django_general_utils.models import BaseV3


class Order(BaseV3):
    _ID_AS_CODE_PREFIX_ = "ORD-"

    name = models.CharField(
        verbose_name=_("Nombre"),
        help_text=_("Nombre visible de la orden."),
        max_length=120,
    )

    class Meta(BaseV3.Meta):
        verbose_name = _("Orden")
        verbose_name_plural = _("Órdenes")

    def __str__(self):
        return f"{self.id} - {self.id_as_code}"
```

### Gotchas críticos de `BaseV3`

- **PK = `uuid`, no `id`:** en URLs, workers y lookups, `pk` es `UUIDField` (`<uuid:pk>`).
- **`instance.pk` NO distingue «nuevo» de «guardado»:** como `default=uuid7` asigna un UUID al instanciar en memoria, `if self.instance.pk:` siempre es `True` (incluso en un `CreateView`). Usar siempre `self.instance._state.adding`.
- **`id_as_code` es columna real:** nunca pasar `"id_as_code"` a `select_properties()` (lanza `QueryablePropertyDoesNotExist` o es no-op). Funciona directo en `values()`, `values_list()`, `only()`, `filter()`, `order_by()` y traversal por FK (`order__id_as_code`). Si cambia `_ID_AS_CODE_PREFIX_`/`_SUFFIX_`/`_LENGTH_`, correr `python manage.py sync_id_as_code` (`--check` para detectar drift).
- **`is_active` no se filtra solo:** `objects.all()` incluye registros inactivos. Toda vista/selector orientado al usuario final debe encadenar `.active()` explícitamente.
- **`bulk_create()` omite auditoría y señales:** no llama a `save()`, así que `created_by`/`updated_by` quedan en `NULL` y no dispara `pre_save`/`post_save`. Pasar `created_by=user` explícito en el constructor de cada objeto. Además, en **Django 6**, `bulk_create(<generador>)` no inserta nada sin error: pasar siempre una **lista**.
- **`FieldTracker` hace `deepcopy` de cada columna seguida:** en modelos con columnas pesadas (`JSONField` grandes, embeddings), declarar `tracker = FieldTracker(fields=[...])` explícito o un tracker con exclusiones para no clonar blobs en cada instancia cargada. Leer una columna no seguida lanza `FieldError`.
- **Ordenamiento:** `BaseV3` ordena del más reciente al más antiguo (`-uuid` o `-created_at` según versión de `django-general-utils`). En catálogos alfabéticos sobreescribir `Meta.ordering = ["name"]`. Cuando importe el orden de inserción o el campo `order` de `OrderedModel`, encadenar `.order_by("created_at")` o `.order_by("order")` explícitamente.
- **`order_with_respect_to` (de `OrderedModel`):** va como atributo de clase **fuera de `Meta`** (`order_with_respect_to = ("order",)`), nunca dentro de `Meta`.

### Excepciones documentadas a `BaseV3`

1. Modelos exigidos por frameworks: `User` (`AbstractUser`), `Client` (`TenantMixin`), `Domain` (`DomainMixin`).
2. Modelos de infraestructura sin auditoría: `BaseModel` con `history = None` (solo soporte interno, nunca entidades de negocio).
3. Tablas derivadas / caché / logs *append-only* de alto volumen: `models.Model` plano para evitar el peso de `simple_history`, `OrderedModel` y ~10 columnas de auditoría. En logs *append-only* conservar `uuid = UUIDField(default=uuid7, editable=False, primary_key=True)`, campos `editable=False`, `created_at = DateTimeField(default=timezone.now)` (no `auto_now_add`, para poder fijarlo en tests), índices de lectura + `created_at` y comando de retención `prune_*` con `--dry-run`.

---

## 2. Convenciones de campos

- **`verbose_name` y `help_text` obligatorios con `_()`** en todos los campos.
- **`__str__` mínimo:** `f"{self.id} - {self.id_as_code}"` (o `self.name` si es catálogo único legible).
- **`editable=False`** en campos calculados automáticamente (señales `pre_save`, `GeneratedField`, embeddings).

### Tabla `null` / `blank`

| Tipo de campo | `null` | `blank` | Nota |
|---|---|---|---|
| `CharField`, `TextField` | No (usar `""`) | Sí si es opcional | **Excepción:** si el contrato del front envía `null` explícito (`string \| null`), usar `null=True, blank=True` sin `default=""` |
| `ForeignKey` opcional | Sí | Sí | — |
| `DateTimeField`, `DecimalField`, `FileField`, `ImageField` opcional | Sí | Sí | — |
| `BooleanField` | No | No | Usar `default=...` |
| `JSONField` con dict vacío | Opcional (`null=True` solo si el contrato acepta `null`) | **Sí (obligatorio)** | Siempre `default=dict, blank=True` porque `BaseV3.save()` corre `full_clean()`, que rechaza `{}` sin `blank=True` |

### Trampas de campos

- **`exclude(json__clave=True)` en `JSONField`:** descarta también filas **sin esa clave** porque la comparación evalúa a `NULL`. Usar `exclude(json__has_key="clave")` si solo existe cuando es verdadera, o `Q(json__clave__isnull=True) | Q(json__clave=False)` y cubrir ambos casos en tests.
- **Validadores en cantidades de movimiento:** todo campo numérico que representa la cantidad de una operación (línea de movimiento, pick, ajuste) lleva `validators=[MinValueValidator(1)]`. No aplicar a saldos acumulados ni estados pendientes donde `0` es legítimo.
- **Capacidades o banderas de dominio:** modelar comportamiento de entidades/integraciones como columnas booleanas del modelo (`supports_sync`, `supports_export`) con migración de datos congelada, **nunca** con condicionales `if entity.name == "..."` repartidos por servicios o vistas.

---

## 3. Choices y migraciones de datos

### Ubicación y naming

Las `choices` **nunca** se declaran inline en el archivo del modelo. Viven en `<app>/utils/models/<modelo>/choices_field/<campo>.py` (un archivo por campo) con nombre `FIELD_<NOMBRE>`, junto con constantes derivadas (`UNIQUE_<NOMBRE>`, `TYPE_DEFAULT_<NOMBRE>`, `FLOW_<NOMBRE>`):

```python
# orders/utils/models/order/choices_field/status.py
from django.utils.translation import gettext_lazy as _

FIELD_STATUSES = (
    ("Borrador", _("Borrador")),
    ("Confirmada", _("Confirmada")),
    ("Cerrada", _("Cerrada")),
)
```

- **Crecer un `choices_field` (agregar valores):** seguro con solo `AlterField`, sin `RunPython`. Si se agregan varios valores en la misma rama antes de migrar una DB real, consolidar en la migración no aplicada.
- **Achicar un `choices_field` (quitar valores):** Django no crea `CHECK` en DB para `choices`, así que las filas existentes quedan huérfanas y fallan en el próximo `full_clean()`. Incluir un `RunPython` que reasigne esas filas **antes** del `AlterField` (sin borrar filas referenciadas por FK `PROTECT`).
- **Siempre correr `python manage.py migrate` después de `makemigrations`:** los tests usan `--no-migrations`, así que una suite verde no prueba que las migraciones existan ni estén aplicadas.

### Crear filas de un modelo `BaseV3` en `RunPython`

El modelo histórico devuelto por `apps.get_model()` **no ejecuta `BaseV3.save()`**:

1. **`order` es `NOT NULL`:** omitirlo lanza `IntegrityError`. Calcular `Max("order") + 1` (o `enumerate` en seed inicial) y pasarlo en `defaults`.
2. **`id` e `id_as_code` fallan en silencio:** ambos son `nullable` en DB y quedan en `NULL` sin error, rompiendo listados/admin (`sync_id_as_code` no arregla filas con `id=NULL`). Replicar su asignación con constantes **congeladas** en la migración:

```python
_ID_AS_CODE_PREFIX = "ORD-"
_ID_AS_CODE_LENGTH = 7


def seed_catalog(apps, schema_editor):
    from django.db.models import Max

    Category = apps.get_model("orders", "Category")
    next_order = (Category.objects.aggregate(v=Max("order"))["v"] or 0) + 1
    last_id = Category.objects.filter(id__isnull=False).order_by("-id").values_list("id", flat=True).first()
    next_id = (last_id or 0) + 1

    for code, name in SEED_ITEMS:
        _row, created = Category.objects.get_or_create(
            code=code,
            defaults={
                "name": name,
                "order": next_order,
                "id": next_id,
                "id_as_code": f"{_ID_AS_CODE_PREFIX}{str(next_id).rjust(_ID_AS_CODE_LENGTH, '0')}",
            },
        )

        if created:
            next_order += 1
            next_id += 1

    return None
```

Verificar tras migrar que `Model.objects.filter(id_as_code__isnull=True).count() == 0`.

### Migración de datos tenant-scoped que necesita el `Client`

En `TENANT_APPS` la migración corre una vez por schema; obtener el tenant con `Client.objects.filter(schema_name=schema_editor.connection.schema_name).values_list("pk", flat=True).first()` (salir si es `None`). Extraer la lógica a una función pura en `utils/models/<modelo>/backfill.py` que reciba las clases de modelo para poder testearla con modelos reales.

---

## 4. Constraints y validaciones de negocio

Todas las reglas de negocio se validan en el modelo (se ejecutan automáticamente en `BaseV3.save()` vía `full_clean()`).

- **Nombre único obligatorio:** `<app>.<Model>.<nombre_descriptivo>`.
- **`CheckModelRelationConstraint`:** apunta a una función pura en `<app>/utils/models/<modelo>/validations.py` que retorna `False` si es válido o un `dict` `{campo: mensaje}` si es inválido. Usar `instance.tracker.has_changed("campo")` y `instance.tracker.previous("campo")`. Configurar `validate_on_create=False` cuando la validación requiera un estado previo (ej. transiciones).
  - *Gotcha DDL:* si el modelo combina `CheckModelRelationConstraint` y un `GeneratedField` con parámetros (ej. `SearchVector(..., config="spanish")`), verificar que `django-general-utils` tenga el fix de `create_sql()` devolviendo `'SELECT 1'` en lugar de `None` (evita `ProgrammingError: syntax error at or near "None"` al crear la tabla).
- **`CheckFlowStatusConstraint`:** valida transiciones permitidas según `FLOW_STATUSES` e `initial_statuses`.
- **`UniqueConstraintV2`:** unicidad con `violation_error_message` por campo.
- **Partial unique constraint (PostgreSQL):** usar `models.UniqueConstraint(fields=[...], condition=Q(...), name=...)` para garantizar exclusividad real sin race conditions (ej. un único `is_default=True` por dueño).

```python
# orders/utils/models/order/validations.py
from typing import TYPE_CHECKING, Union

from django.utils.translation import gettext_lazy as _

if TYPE_CHECKING:
    from orders.models import Order


def validate_total_amount(instance: "Order") -> Union[dict, bool]:
    if not instance.tracker.has_changed("total_amount"):
        return False

    if instance.total_amount < 0:
        return {"total_amount": _("El monto total no puede ser negativo.")}

    return False
```

---

## 5. Estados protegidos del sistema (`SystemProtectedStatusModel`)

Para catálogos de estados cuyas filas base son requeridas por la lógica del sistema (y que un admin no debe borrar, renombrar ni desactivar), usar una base abstracta `SystemProtectedStatusModel(BaseV3)` con `is_system = models.BooleanField(default=False)` y override de `delete()` que lanza `ValidationError`:

- **Capas de bloqueo:** `delete()` en el modelo (irrevocable), mixin en vistas de edición, guard `400` en acciones `toggle_active`, `has_delete_permission` en el admin, y exclusión de `is_system` en formularios de la app.
- **Seed idempotente:** el comando de datos base crea con `is_system=True` y re-afirma `.update(is_system=True)` si la fila ya existía sin la marca.
- **Desambiguación cuando varios estados comparten `type`:** si existen estados automáticos con el mismo `type` que el estado base (ej. `"Finalizado"` y `"Finalizado - Automático"`), **nunca** hacer `Status.objects.get(type="Finalizado")` ni `.filter(type=...).first()` sin `name=`: usar `Status.objects.get(type="Finalizado", name="Finalizado")`.

---

## 6. Propiedades computadas (`queryable_property`) y rendimiento SQL

Usar `@queryable_property(annotation_based=True)` + `@classmethod` para propiedades filtrables, ordenables o anotables en SQL.

```python
from django.db.models import BooleanField, Case, Count, IntegerField, OuterRef, Subquery, Value, When
from django.db.models.functions import Coalesce
from queryable_properties.properties import queryable_property


class Order(BaseV3):
    @queryable_property(annotation_based=True)
    @classmethod
    def items_count(cls) -> int:
        from orders.models import OrderItem

        subquery = (
            OrderItem.objects.filter(order_id=OuterRef("pk"))
            .values("order_id")
            .annotate(total=Count("pk"))
            .values("total")
        )

        return Coalesce(Subquery(subquery, output_field=IntegerField()), 0)
```

### Reglas críticas de `queryable_property`

1. **Nunca duplicar la expresión a mano** en vistas o querysets: encadenar `.select_properties("campo")`.
2. **`select_properties(...)` obligatorio antes de `values()` / `values_list()`** (salvo `id_as_code`, que es columna real).
3. **Traversal por FK de una `queryable_property`:** `select_properties` solo opera sobre el modelo raíz; para leer una `queryable_property` de una FK en `values_list()`, usar `.annotate(order__is_overdue=F("order__is_overdue"))`.
4. **Anti-patrón de fan-out (CRÍTICO):** **nunca** sumar dos `Count()` de relaciones distintas en el mismo `annotate()`, ni mezclar una property basada en `Count()` con otra basada en `Subquery`/`Exists` en el mismo modelo. `Count()` introduce `GROUP BY`, provoca producto cartesiano entre `LEFT JOIN`s y obliga a Postgres a reevaluar subqueries por cada fila intermedia e impide `ORDER BY + LIMIT` perezoso. Migrar **todas** las properties de conteo de ese modelo a `Subquery` correlacionado independiente.
5. **`F()` no deduplica SQL entre properties hermanas:** SQL no permite referenciar un alias del mismo `SELECT`; Django re-incrusta la subquery completa. Si dos properties comparten subexpresión, extraer el builder a un helper en `utils/models/<modelo>/functions.py` (mantenibilidad) y medir con `EXPLAIN ANALYZE` antes de introducir CTEs o materialización.
6. **Patrón par `<algo>_id` + `<algo>`:** cuando una propiedad representa una instancia relacionada, declarar `@queryable_property` `<algo>_id` con `Subquery(...).order_by(...)` explícito (nunca asumir el `Meta.ordering` del destino) seguido de `@property def <algo>(self)` que consulta el caché `_prefetched_*` o cae a consulta por PK.
7. **Indicadores temporales con `Coalesce` + `Lookup`:** combinar `Coalesce(subquery, "created_at", output_field=DateTimeField())` (pasar `output_field` al `Subquery` y al `Coalesce` porque `AutoCreatedField` y `DateTimeField` lanzan error de tipos mixtos) con `LessThanOrEqual(baseline, cutoff)` dentro de `Q(...)`. La subconsulta base vive una sola vez en `utils/models/<modelo>/functions.py`.
8. **Type hints y Python 3.14:** `BaseV3` evalúa anotaciones con `get_type_hints` **después** de poblar los campos de clase. No anotar `-> Union[uuid.UUID, None]` porque `uuid` resuelve al campo `DeferredAttribute` `uuid` del modelo; importar `from uuid import UUID` y anotar `-> Union[UUID, None]`. Aplica a cualquier módulo cuyo nombre coincida con un campo (`uuid`, `date`, `time`).
9. **Type hints numéricos para `get_<campo>_format_decimal()`:** si falta `-> int` o `-> float` en una `@property` / `@cached_property` / `@queryable_property`, la metaclase no genera los métodos de formato. En objetos falsos (`SimpleNamespace`, previews), declararlos manualmente con el mismo contrato.
10. **Agregados propios con `template=` (Django 6.0+):** incluir `%(filter)s` al final del `template`, o `filter=Q(...)` se ignora en silencio.
11. **Migrar `SerializerMethodField` puro a `queryable_property`:** si un `SerializerMethodField` solo calcula una expresión ORM sin depender de `request`, moverlo al modelo, eliminarlo del serializer y listarlo en `Meta.fields`.
12. **Validación obligatoria:** toda `queryable_property` con agregados o subqueries lleva tests con datos simultáneos en todas las relaciones involucradas y análisis `.explain()` si aparece en listados paginados.

---

## 7. Managers, QuerySets y estructura de archivos

- QuerySet hereda de `BaseModelWithoutSafeDeleteQuerySet` (o `BaseModelQuerySet` si usa soft-delete) en `<app>/utils/models/<modelo>/queryset.py`.
- Manager hereda de `models.Manager.from_queryset(<Modelo>QuerySet)` + `BaseV2Manager` (`django_general_utils.models.managers.base_v2` — **no** usar el alias deprecado `BaseWithoutSafeDeleteModelManager`).
- `functions.py` aloja callables sin argumentos para `default=` (`get_<descripcion>`), `upload_to` para `FileField` y subqueries/expresiones compartidas (con imports diferidos de modelos).

```python
# orders/utils/models/order/manager.py
from django.db import models
from django_general_utils.models.managers.base_v2 import BaseV2Manager

from .queryset import OrderQuerySet


class OrderManager(models.Manager.from_queryset(OrderQuerySet), BaseV2Manager):
    pass
```

---

## 8. Multi-tenancy: borrado de modelos compartidos y claves naturales

Si el proyecto usa `django-tenants` (`SHARED_APPS` en `public` referenciados por `TENANT_APPS`):

1. **Borrado puntual de filas compartidas:** ejecutar `.delete()` dentro de `schema_context(<tenant>)` (para que el collector vea tablas de tenant en `search_path`); si varios tenants referencian la fila, limpiar cada tenant primero.
2. **Borrado masivo desde `public` (retención):** no usar `queryset.delete()`. Recorrer todos los tenants con `tenant_context` para recolectar PKs protegidos (un tenant ilegible aborta la corrida; uno sin tabla no protege nada), ejecutar `_raw_delete` en orden (hijos `CASCADE`, `update(fk=None)` en `SET_NULL`, luego padre) dentro de `transaction.atomic()` y llamar a `connection.check_constraints()` antes de cerrar el bloque para que las FK diferidas validen dentro del `try`. Agregar un test que detecte cualquier nuevo modelo de tenant con FK al modelo compartido sin clasificar.
3. **Nunca apuntar con FK desde un tenant a una tabla compartida que un sync reconstruye:** el `DELETE` del sync fallará en `public` y destruiría datos del tenant. Persistir la **clave natural** normalizada (ej. `product_code` en vez de FK a tabla derivada), con constraint XOR si convive con una FK longeva y sin `""` cuando haya `UniqueConstraintV2` nullable.
4. **Política de retención de archivos:** todo flujo que almacene archivos generados por corrida o entidad debe definir cuándo y cómo se purgan (`--dry-run`, `--budget-minutes`, `--limit`).
