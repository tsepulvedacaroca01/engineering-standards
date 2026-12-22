# Serializers — Guía de Convenciones DRF

## 1. Principio fundamental: dónde va cada validación

Las reglas de negocio **siempre** viven en el modelo (`CheckModelRelationConstraint`, `CheckFlowStatusConstraint`, `UniqueConstraintV2`).

| Capa | Qué valida |
|---|---|
| **Modelo** (`constraints`) | Reglas de negocio, transiciones de estado, unicidad e integridad referencial |
| **Serializer** (`validate_<campo>` / `validate`) | Solo reglas dependientes del **contexto HTTP**: rol del usuario autenticado, propiedad de FKs referenciados, formato de entrada externa |

---

## 2. Clase base, campos de `BaseV3` y `UserSerializer`

Todos los serializers de modelo heredan de `DynamicFieldsMixin, serializers.ModelSerializer` y viven siempre versionados bajo `<app>/serializers/v1/`.

### Reglas estrictas de estructura

- **`LazyRefSerializerField` con `extra_kwargs={"fields": [...]}` SIEMPRE inline:** **nunca** extraer la lista a constantes de módulo (`_USER_FIELDS`, `_ORDER_FIELDS`, etc.). Cada campo define su propio contrato justo al lado de su `serializer_class`; si `created_by` y `updated_by` comparten lista, se repite inline en cada uno.
- **`UserSerializer` siempre usa `"pk"` (nunca `"id"`):** todos los serializers del proyecto, incluido `UserSerializer`, exponen `"pk"` como identificador primario.
- **`Meta.fields` es tupla `(...)`**, nunca lista (excepciones: `FilterSerializer` y `BulkUpdateSerializer`).
- **Orden canónico en `Meta.fields`:** `"pk"`, `"id_as_code"`, campos propios, FKs/relaciones, campos `BaseV3` (`"is_active"`, `"is_stopped"`, `"created_at"`, `"updated_at"`, `"stopped_at"`, `"created_by"`, `"updated_by"`). `created_by` y `updated_by` siempre al final.
- **Nunca listar `created_by` / `updated_by` solo como string** sin declararlos con `LazyRefSerializerField(read_only=True)` (DRF los devolvería como PK en lugar de objeto).
- **Serializers compactos embebidos:** si un serializer de solo lectura se usa principalmente anidado, puede omitir `created_by`, `updated_by`, `stopped_at` e `is_stopped`.
- **Excepciones a `DynamicFieldsMixin`:** modelos de librerías de terceros o serializers planos (`serializers.Serializer`) sin modelo.

```python
from django_general_utils.utils.drf.fields import LazyRefSerializerField
from django_general_utils.utils.rest_ql import DynamicFieldsMixin
from rest_framework import serializers

from orders.models import Order


class OrderSerializer(DynamicFieldsMixin, serializers.ModelSerializer):
    customer = LazyRefSerializerField(
        serializer_class="customers.serializers.v1.customer.CustomerSerializer",
        read_only=True,
        extra_kwargs={"fields": ["pk", "id_as_code", "name", "tax_id"]},
    )
    items = LazyRefSerializerField(
        serializer_class="orders.serializers.v1.order_item.OrderItemSerializer",
        many=True,
        read_only=True,
        extra_kwargs={"exclude": ["order"]},
    )
    created_by = LazyRefSerializerField(
        serializer_class="authentication.serializers.v1.user.UserSerializer",
        read_only=True,
        extra_kwargs={
            "fields": ["pk", "username", "email", "first_name", "last_name", "full_name"],
        },
    )
    updated_by = LazyRefSerializerField(
        serializer_class="authentication.serializers.v1.user.UserSerializer",
        read_only=True,
        extra_kwargs={
            "fields": ["pk", "username", "email", "first_name", "last_name", "full_name"],
        },
    )

    class Meta:
        model = Order
        fields = (
            "pk",
            "id_as_code",
            "reference_code",
            "status",
            "total_amount",
            "customer",
            "items",
            "is_active",
            "is_stopped",
            "created_at",
            "updated_at",
            "stopped_at",
            "created_by",
            "updated_by",
        )
```

---

## 3. Relaciones: `LazyRefSerializerField` vs `NestedPrimaryKeyRelatedField`

| Campo | Escritura (`POST`/`PATCH`) | Lectura (`GET`) | Cuándo usar |
|---|---|---|---|
| `LazyRefSerializerField(read_only=True)` | Ignorado | Objeto serializado | FK o relación inversa (`many=True`) de solo lectura |
| `NestedPrimaryKeyRelatedField(queryset=...)` | Acepta PK | Objeto serializado | FK escribible que devuelve objeto enriquecido al leer |

### Reglas y gotchas de campos relacionados

- **Lista blanca en `?query=`:** `extra_kwargs={"fields": [...]}` actúa como lista blanca. Si se agrega un campo nuevo a un serializer hijo y el frontend lo pide vía `?query={items{nuevo_campo}}`, el endpoint devuelve **400 (`field is not found`)** hasta incluirlo en el padre. Cubrir con un test del padre usando `?query=`.
- **Nullability explícita en `NestedPrimaryKeyRelatedField`:** a diferencia de los campos auto-generados por DRF, un `NestedPrimaryKeyRelatedField` declarado a mano **no hereda** `null=True, blank=True` del modelo. Replicar siempre `required=False, allow_null=True` si el FK es opcional.
- **Seguridad multi-tenant / por rol en FKs escribibles (OBLIGATORIO):** nunca usar `queryset=Model.objects.all()` en un campo escribible si el modelo destino tiene `for_rol()` / `for_tenant()` o aislamiento por tenant (permitiría asociar un UUID ajeno y filtrar sus datos en la respuesta). Acotar el queryset en `get_fields()` usando `self.context["request"].user` (o un mixin reutilizable) y probar que un PK de otro tenant es rechazado.
- **Reverse `OneToOneField`:** `LazyRefSerializerField(read_only=True)` funciona directo sobre relaciones inversas `OneToOne` (DRF captura `ObjectDoesNotExist` y retorna `None`, sin necesidad de `SerializerMethodField`).
- **`PointField` (GeoDjango):** exponerlo por su nombre en `Meta.fields` (serializa como GeoJSON); no descomponerlo manualmente en `latitude`/`longitude`.
- **`extra_kwargs` en `Meta`:** útil para reforzar atributos puntuales (como `read_only`) sin redeclarar campos completos.

```python
from django_general_utils.utils.drf.fields import NestedPrimaryKeyRelatedField

from customers.models import Customer


class OrderWriteSerializer(DynamicFieldsMixin, serializers.ModelSerializer):
    customer = NestedPrimaryKeyRelatedField(
        queryset=Customer.objects.none(),
        required=False,
        allow_null=True,
        serializer_class="customers.serializers.v1.customer.CustomerSerializer",
        extra_kwargs={"fields": ["pk", "id_as_code", "name"]},
    )

    def get_fields(self):
        fields = super().get_fields()
        request = self.context.get("request")

        if request and request.user.is_authenticated:
            fields["customer"].queryset = Customer.objects.for_rol(request.user)

        return fields
```

---

## 4. Trampas de DRF con validadores, constraints y `QueryDict`

### `UniqueConstraint` parcial con `condition` (DRF 3.18+)

DRF convierte una `UniqueConstraint(..., condition=Q(...))` en `UniqueTogetherValidator`, cuyo `enforce_required_fields` exige el campo en `POST` incluso si el modelo permite `null=True, blank=True` y el serializer indica `required=False`. Solución: declarar `default=None, allow_null=True` en lugar de `required=False` (solo seguro si el ViewSet **no expone `PUT`**, ya que `PATCH` es parcial y no aplica defaults).

### `POST` idempotente vs unicidad del modelo

Cuando un `POST` debe devolver la fila existente en lugar de fallar con 400 ante duplicados, desactivar los validadores auto-derivados (`Meta.validators = []` y `extra_kwargs = {"campo": {"validators": []}}`) y resolver en `create()` con lookup previo. Si el duplicado sí debe responder 400, no tocar los validadores: `UniqueConstraintV2` ya devuelve el mensaje por campo.

### `BooleanField` opcional en `request.query_params`

Con `QueryDict`, DRF interpreta un booleano ausente como `False` (`default_empty_html`), filtrando registros por error cuando el parámetro no se envió. Para filtros booleanos opcionales usar siempre:

```python
is_urgent = serializers.BooleanField(required=False, allow_null=True, default=None)
```

Y descartar las claves con valor `None` antes de construir el `.filter(**filters)`.

---

## 5. Serializers planos (`serializers.Serializer`): métricas, reportes y payloads externos

### Métricas y agregaciones

Campos de entrada con `write_only=True`, campos de salida con `read_only=True`, y `create()` delegando al QuerySet:

```python
class OrderMetricsSerializer(serializers.Serializer):
    scope = serializers.ChoiceField(choices=["open", "closed"], write_only=True)
    total = serializers.IntegerField(read_only=True)
    active = serializers.IntegerField(read_only=True)

    def create(self, validated_data) -> dict:
        user = self.context["request"].user
        return Order.objects.for_rol(user).metrics(scope=validated_data["scope"])
```

- **Atención a diccionarios dinámicos:** `serializer.data` sobre un `dict` solo serializa los campos declarados; claves extra se descartan en silencio y campos faltantes se omiten con `SkipField`. Si los buckets salen de un `choices_field`, mantener los campos del serializer sincronizados y verificados en tests.

### Reportes con formas anidadas complejas

- Definir sub-formas exclusivas como **clases internas** del serializer padre; si se reutilizan fuera, extraerlas a nivel de módulo. Si dos serializers anidados o clases internas comparten nombre en OpenAPI, anotarlos con `@extend_schema_serializer(component_name="...")` para evitar colisiones en `drf-spectacular`.
- Reutilizar formas idénticas con alias de clase (`ByRegionSerializer = ByStatusSerializer`).
- Extraer la construcción de cada sección a `@staticmethod build_<seccion>(queryset)` con imports diferidos para facilitar testing unitario.

### Payloads externos guardados como snapshot en `JSONField`

Cuando un webhook o cliente externo envía un payload que se almacena íntegro en un `JSONField`:

- Usar `serializers.Serializer` plano solo para validar forma (sin `create()`).
- Respetar los nombres de campo del emisor (p. ej. `camelCase`) sin mapeos artificiales.
- Conservar strings crudos para fechas/montos de terceros y parsearlos en el consumidor si hace falta.
- Comprobar un campo obligatorio antes de asumir que un `JSONField(default=dict)` tiene contenido.

### Entrada de un cliente no confiable (extensiones, formularios públicos)

- **Estricto:** mixin que rechaza cualquier clave desconocida con 400 (sin hacer eco del valor) y topes explícitos por lista/mapa (sin truncar en silencio).
- **Saneado previo:** pasar todo texto por una función de saneamiento (normalización NFKC, sin HTML/caracteres de control/invisibles) antes de guardar o indexar.
- **URLs cerradas:** validar `https`, lista blanca de hosts permitidos y ausencia de credenciales en la URL.
- **Formatos cerrados:** regex explícito en lugar de `CharField` libre; delegación de escritura a un servicio idempotente.

---

## 6. Escrituras avanzadas: `BulkUpdateSerializer`, anidamiento y auto-derivación

- **Bulk update (`PATCH` con lista):** heredar del serializer base, declarar `id = serializers.IntegerField()` (o `pk`) explícito y asignar `list_serializer_class = BulkUpdateSerializer` en `Meta`.
- **Relaciones anidadas escribibles:** extraer los datos con `validated_data.pop(...)` en `create()`/`update()`, delegar a un helper privado `_set_<relacion>(data, instance)` y re-lanzar errores bajo la clave del campo (`raise serializers.ValidationError({"relacion": e.detail}) from e`).
- **Upsert en listas anidadas (`many=True` por `pk`):** si el child hereda `UniqueTogetherValidator` y `pk` read-only, relajar el serializer hijo en `__init__` (`child.validators = []`, `pk` y el FK al padre con `read_only=False, required=False`); la unicidad real sigue garantizada por la DB.
- **Auto-derivación en `create()`:** para slugs o códigos autogenerados, marcar `required=False, allow_blank=True` en `Meta.extra_kwargs` y sufijar con `uuid.uuid4().hex[:8]` cuando exista restricción única para evitar colisiones concurrentes.
- **Validators a nivel de `Meta`:** usar `MinMaxElementsValidator` (`django_general_utils.utils.drf.validations.fields`) para exigir cardinalidad mínima/máxima en listas anidadas.

---

## 7. Estructura de archivos y re-exports

```text
<app>/
  serializers/
    v1/
      __init__.py                 # re-exporta solo los serializers principales del recurso
      order.py                    # o subdirectorio order/order.py + order/<accion>.py
      order_download.py           # si tiene descarga Excel
```

- **Nunca** declarar clases serializer inline dentro de un ViewSet: todo serializer de `@action` vive bajo `serializers/v1/`.
- Los serializers de acciones puntuales bajo `serializers/v1/<recurso>/<accion>.py` se importan directo por su ruta completa desde el ViewSet (sin saturar `serializers/v1/__init__.py`).

---

## 8. Checklist de serializer nuevo

- [ ] Ubicado en `<app>/serializers/v1/` (nunca directo en `serializers/` ni inline en el ViewSet).
- [ ] Hereda `DynamicFieldsMixin, serializers.ModelSerializer`.
- [ ] `Meta.fields` es una tupla en el orden canónico (`pk`, `id_as_code`, propios, relaciones, campos `BaseV3` con `created_by`/`updated_by` al final).
- [ ] Todos los `LazyRefSerializerField` llevan `extra_kwargs={"fields": [...]}` **inline** (sin constantes `_USER_FIELDS`).
- [ ] `UserSerializer` referenciado usa `"pk"` (nunca `"id"`).
- [ ] Todo `NestedPrimaryKeyRelatedField` replica `required=False, allow_null=True` si el FK es nullable y acota su `queryset` por rol/tenant en `get_fields()`.
- [ ] Cero lógica de negocio en el serializer (solo validaciones de contexto HTTP).
- [ ] Si existen nombres colisionantes con otros serializers/clases internas en OpenAPI, anotar con `@extend_schema_serializer(component_name="...")`.
