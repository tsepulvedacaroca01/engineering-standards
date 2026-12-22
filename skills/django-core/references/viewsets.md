# ViewSets — Guía de Convenciones DRF

## 1. Principio fundamental: siempre ViewSets con mixins explícitos

Todos los endpoints de recursos se implementan como **ViewSets** combinando mixins explícitos + `GenericViewSet`. **Nunca** usar `ModelViewSet` ni `APIView` directa para recursos CRUD.

Excepciones válidas:
- Vistas de autenticación JWT (`LoginView`, `RefreshView`) que heredan de `simplejwt`.
- Formularios públicos simples sin recurso CRUD (`GenericAPIView`).
- Panel web HTML/HTMX (vistas genéricas de Django).

```python
from django.utils.translation import gettext_lazy as _
from django_general_utils.utils.drf import AutoEagerLoadingMixin
from django_general_utils.utils.drf.filters import (
    BackendFilter,
    OrderingFilter,
    PostgresSearchFilter,
)
from drf_spectacular.utils import extend_schema, extend_schema_view
from rest_framework import mixins, permissions
from rest_framework.viewsets import GenericViewSet

from authentication.utils.drf.permissions import HasRolePermission
from orders.models import Order
from orders.serializers.v1.order import OrderSerializer
from orders.utils.models.order.filter_backend import OrderFilterSerializer


@extend_schema(tags=[_("Órdenes")])
@extend_schema_view(
    list=extend_schema(summary=_("Listar órdenes")),
    retrieve=extend_schema(summary=_("Obtener orden")),
    create=extend_schema(summary=_("Crear orden")),
    partial_update=extend_schema(summary=_("Actualizar orden")),
)
class OrderViewSet(
    AutoEagerLoadingMixin,
    mixins.ListModelMixin,
    mixins.RetrieveModelMixin,
    mixins.CreateModelMixin,
    mixins.UpdateModelMixin,
    GenericViewSet,
):
    queryset = Order.objects.all()
    serializer_class = OrderSerializer
    serializer_filter_fields = OrderFilterSerializer
    http_method_names = ["get", "post", "patch"]
    permission_classes = [permissions.IsAuthenticated, HasRolePermission]
    filter_backends = [BackendFilter, PostgresSearchFilter, OrderingFilter]
    filter_fields = OrderFilterSerializer.Meta.fields
    ordering_fields = ["created_at", "total_amount", "created_by__full_name"]
    ordering = ["-created_at", "pk"]
    search_trigram_fields = ["reference_code", "customer__name"]
    search_word_trigram_fields = search_trigram_fields
    search_icontains_fields = search_trigram_fields

    def get_queryset(self):
        # No delegar en super().get_queryset(): AutoEagerLoadingMixin sobreescribe
        # get_queryset() y aplicaría el eager loading dos veces.
        return self.get_eager_queryset(Order.objects.for_rol(self.request.user))
```

### Reglas base de declaración

- **`http_method_names` siempre explícito:** segunda capa de seguridad independiente de los mixins (preferir `patch` en lugar de `put`).
- **Decoradores OpenAPI obligatorios:** `@extend_schema(tags=[...])` va **siempre encima** de `@extend_schema_view(...)` (el primer tag alimenta `subject` en permisos y agrupa en Swagger).
- **`filter_fields = <Modelo>FilterSerializer.Meta.fields`:** referenciar directo para no mantener dos listas.
- **Orden de `filter_backends`:** filtros planos (`BackendFilter` y subclases/rangos) primero → búsqueda (`PostgresSearchFilter` / híbrida) → `OrderingFilter` siempre último.
- **Ordenamiento estable con agregados o columnas anulables:** si el queryset anota `Count`/`Sum`, declarar `ordering = ["-created_at", "pk"]` explícito (Django ignora `Meta.ordering` con `GROUP BY` y emite `UnorderedObjectListWarning`). Para columnas nullable usar `NullsLastOrderingFilter` (deja `NULL` al final en ambos sentidos y desempata por `pk`).
- **Ordenar por creador:** incluir `"created_by__full_name"` en `ordering_fields` (no requiere exponer `created_by` en el serializer; `User.full_name` es `queryable_property`).
- **Rutas en `<app>/paths/v1.py`:** `SimpleRouter` con `kebab-case`; todo `reverse()` hacia la API v1 debe llevar prefijo `v1:` (`reverse("v1:order-download", kwargs={"pk": pk})`). Los worker views se montan fuera de `/api/v1/` sin namespace.

---

## 2. Filtros: `BackendFilter` + `FilterSerializer`

`FilterSerializer` vive en `<app>/utils/models/<modelo>/filter_backend.py`:

- **`__in` en query strings (`NestedParser`):** `BackendFilter` parsea listas con índices entre corchetes (`?customer_id__in[0]=<uuid>&customer_id__in[1]=<uuid>`). Pasar `?customer_id__in=a,b` responde 400 (`Not a valid list`).
- **Modelos con `UniqueConstraint` compuesta:** un `FilterSerializer(serializers.ModelSerializer)` hereda `UniqueTogetherValidator` y vuelve obligatorios los campos de la restricción; apagar siempre con `validators = []` en `Meta`.
- **Filtros personalizados:**
  - *Variante A (subclase de `BackendFilter`):* reemplaza a `BackendFilter` en `filter_backends` cuando necesita sus internals (`extra_filter_fields`, params parseados).
  - *Variante B (backend independiente):* se agrega junto a `BackendFilter` cuando filtra de forma ortogonal (rangos calculados, búsqueda híbrida).
- **Campos `editable=False` en `FilterSerializer`:** DRF los vuelve read-only y el filtro se ignora en silencio; declararlos explícitamente como campos del `FilterSerializer`.

---

## 3. `queryset`, `get_queryset()` y control de acceso por datos

### `queryset` vs `get_queryset()`

- Si el filtro base es estático (sin `request.user`, `self.action` ni `connection.tenant`), declarar solo `queryset = Order.objects.active()` sin sobreescribir `get_queryset()`.
- Si se sobreescribe `get_queryset()`, **mantener `queryset = Order.objects.all()` como atributo de clase** (requerido por `SimpleRouter`, `drf-spectacular` e introspección).
- **`.distinct()` nunca en el queryset base:** solo un filter backend que realmente atraviese una relación a-muchos aplica `.distinct()` cuando ese filtro está activo. Ver `references/eager-loading-and-perf.md` para el incidente de `.distinct()` + `queryable_property` + `Paginator.count()`.

### Patrones de scoping

| Patrón | Implementación | Regla clave |
|---|---|---|
| **Por rol** | `Order.objects.for_rol(self.request.user)` | Superusuario ve todo; en modelos compartidos multi-tenant anteponer `.for_tenant()` (hijos de modelos compartidos usan anti-join `exclude(parent__in=other_tenants_pks())`, nunca `OR` con FK). |
| **Ver todo, editar lo propio (`editable_by`)** | `for_rol(user)` para lectura; `editable_by(user)` en acciones de `WRITE_ACTIONS` | Editar/borrar ajeno devuelve **404** (no 403). Crear hijo sobre padre ajeno falla con **400** en `validate_<padre>`. Exponer `is_editable` booleano en el serializer del padre. |
| **Datos personales («solo míos»)** | Modelo con FK `user`; `for_rol` filtra por `user=request.user` **sin bypass de superusuario** | `user` se asigna en `serializer.create()` desde `request.user`, nunca desde el body. FKs a otros objetos personales se validan por pertenencia (400 «no existe»). `exclude_action_permission = ["__all__"]`. |
| **Privados en espacio compartido** | `is_private` + queryset base reutilizable (`AuthorPrivateQuerySet`) | `for_rol` = `is_private=False` o `created_by=user` (sin bypass de superusuario). `editable_by` = solo autor (404 si es compartido ajeno). Hijos heredan visibilidad del padre. |
| **Identidad de sesión (`users/me/`)** | Sin `pk` en URL; `exclude_action_permission = ["me"]` | `get_permissions` exige solo `IsAuthenticated` (sin rol); token siempre en `Authorization`, nunca en la URL. |

---

## 4. `AutoEagerLoadingMixin` y `DeferUnrenderedColumnsMixin` (resumen operativo)

> Detalle completo de trampas, `EXPLAIN ANALYZE` y paginación sobre `bare_qs` en [references/eager-loading-and-perf.md](eager-loading-and-perf.md).

- Orden en herencia: `DeferUnrenderedColumnsMixin` (si aplica) → `AutoEagerLoadingMixin` → mixins DRF → `GenericViewSet`.
- **Nunca** llamar `super().get_queryset()` dentro de un `get_queryset()` propio que llama a `self.get_eager_queryset(...)`: `super()` apunta a `AutoEagerLoadingMixin` y aplica eager loading dos veces (`ValueError: '...' lookup was already seen with a different queryset`).
- **Guard para `@action` con `serializers.Serializer` plano (sin `Meta`):** retornar el queryset sin `get_eager_queryset()` cuando `not hasattr(self.get_serializer_class(), "Meta")`; si no, `get_object()` lanza `AttributeError` (500).
- **Todo ViewSet optimizado exige `TestQueryCount`** (`assert_constant_queries`) ejecutado contra Postgres real, más al menos un test 200 por cada `@action` con serializer propio.

---

## 5. Escribir en un request que responde error (`ATOMIC_REQUESTS`)

Con `ATOMIC_REQUESTS = True`, toda `APIException` (`ValidationError`, `AuthenticationFailed`) hace que DRF llame `set_rollback()`, descartando lo escrito en el request. Cuando es necesario persistir un evento de fallo (ej. intento fallido de login):
- Opción preferida: devolver `Response(..., status=400)` sin lanzar excepción.
- Si la excepción ocurre en un serializer externo: escribir el evento dentro de un `transaction.atomic()` propio (savepoint) y deshacer selectivamente la marca de rollback en `handle_exception` **solo** si ese evento se escribió (nunca a ciegas).

---

## 6. Endpoints personalizados (`@action`), `overview` y cifras derivadas

### Regla de oro: `@action` es para métricas o comandos, nunca para listas

- Series, rankings cortos, contadores, métricas por instancia (`detail=True`) y descargas sí van como `@action` (`pagination_class=None`).
- **Toda lista paginada de entidades** (o tabla derivada/agrupada) va con su propio modelo/tabla + serializer + `ListModelMixin` + filtros + paginación.
- Decorar cada `@action` con `@extend_schema(summary=..., parameters=[...], responses={...})`.
- **Acciones asíncronas:** devuelven `202 Accepted` con `responses={202: None}` usando `dispatch_or_run` (fallback local cuando `GOOGLE_ENABLE_SERVICES=False`) o `trigger_cloud_task` directo en operaciones cloud-only.

### Patrón `overview` (franja de resumen de una lista)

`@action(detail=False, methods=["get"], url_path="overview", pagination_class=None)`:
1. Reutiliza exactamente `self.filter_queryset(self.get_queryset())` (mismos filtros y permisos que `list`).
2. **Una sola consulta agregada** con `.order_by().aggregate(...)` (limpiar ordenamiento previo para evitar `GROUP BY`/sort inútil).
3. La función agregadora vive en `utils/models/<modelo>/...`, no inline en el ViewSet.
4. Respuesta con `serializers.Serializer` plano (un objeto, ceros en lista vacía, `null` cuando una tasa tiene denominador 0 — **nunca `0`**).
5. **Honestidad de cifras:** no mezclar monedas; exponer cobertura (`amount_covered`, `amount_total`, `*_low_coverage`).
6. **El servidor calcula todas las cifras derivadas** (porcentajes a 1 decimal, variaciones de período, rankings, banderas `is_thin`/`is_low_coverage`): el frontend solo formatea.

### Descargas y archivos privados

- **Descargas (`Excel`/`PDF`/`ZIP`):** `responses={200: {"type": "string", "format": "binary"}}`, `Content-Disposition` explícito, respetando `self.filter_queryset(self.get_queryset())`. La generación del contenido vive en un serializer/servicio/helper, nunca en el ViewSet.
- **Archivos privados:** nunca exponer la URL cruda del bucket/storage. Usar `upload_to` con carpeta aleatoria (`<uuid4().hex>/<nombre>`), reemplazar `file` en `to_representation` por un enlace firmado con `TimestampSigner` (`salt` propio, atado al `pk`) y servirlo por streaming (`FileResponse(..., as_attachment=True)`) en `@action(detail=True, permission_classes=[AllowAny], authentication_classes=[])` validando el token (404 si es inválido o vencido).

---

## 7. Permisos, roles y acciones con autenticación especial

### `HasRolePermission`

- Declarar siempre después de `IsAuthenticated`: `permission_classes = [permissions.IsAuthenticated, HasRolePermission]`.
- Evalúa `{basename}_{action}`. Superusuarios pasan directo.
- **Atención al renombrar viewsets, `basename` o `@action`:** cambia el `operation_id` del permiso y rompe roles y referencias del frontend. Si se agrega una acción nueva que hereda permiso de una existente (ej. `overview` junto a `list`), agregar migración de datos idempotente que otorgue el nuevo permiso a los roles que ya tenían el original — o reutilizar el permiso base con `shared_action_permissions` para no inflar el JWT (ver `django-api-saas/references/roles-and-scoping.md`).
- **`exclude_action_permission`:** lista de acciones sin permiso de rol (ej. `["list", "retrieve"]`), o `["__all__"]` para excluir el ViewSet completo del registro de permisos (la autenticación sigue activa).

### Acciones públicas puntuales o con token propio

- **Acción pública con `POST`/`PATCH`/`DELETE`:** declarar **juntos** `permission_classes=[permissions.AllowAny]` y `authentication_classes=[]` en el decorador `@action`. Sin `authentication_classes=[]`, `SessionAuthentication` ejecuta `enforce_csrf()` si el cliente trae una cookie de sesión del navegador y responde `403 CSRF Failed` antes de validar el token propio.
- **Acción llamada con token firmado que requiere autoría (`request.user`):** implementar una `BaseAuthentication` propia que lea el token desde una cabecera (ej. `X-Client-Token`, nunca en query string), valide firma + nonce/revocación + pertenencia al recurso/tenant y devuelva el usuario activo. Agregar la cabecera a `CORS_ALLOW_HEADERS` si el frontend también la usa, y aplicar throttle por recurso/corrida.
- **Feed con token en ruta (clientes que no envían cabeceras, ej. `.ics`):** montar con `re_path` fuera del router usando `ViewSet.as_view({"get": "..."}, permission_classes=[AllowAny], authentication_classes=[], ...)`, almacenar solo el hash del token con rotación/revocación, revalidar dueño/permisos en cada lectura y devolver el mismo 404 con `Cache-Control: no-store` ante cualquier negativa.
- **JWT multi-tenant:** validar pertenencia al tenant activo (`user_belongs_to_tenant`) en **cada** request autenticado (HTTP y WebSocket), no solo en login/refresh.

---

## 8. Serializer dinámico por acción o rol

```python
def get_serializer_class(self):
    if self.action == "metrics" and self.request.method == "GET":
        return OrderMetricsSerializer

    return super().get_serializer_class()
```

Para acotar campos editables por rol sobre `DynamicFieldsMixin`, pasar `kwargs.setdefault("fields", ...)` en `get_serializer()` para `update`/`partial_update`.

---

## 9. Contrato OpenAPI (`drf-spectacular`) con 0 warnings

Todo proyecto DRF debe generar su esquema OpenAPI **sin errores ni advertencias**:

- **`ENUM_NAME_OVERRIDES` por ruta punteada:** cuando dos campos o modelos compartan choices o generen colisión de nombres de enum, registrar la ruta de importación punteada exacta en `SPECTACULAR_SETTINGS["ENUM_NAME_OVERRIDES"]`.
- **Autenticadores custom:** toda subclase de `BaseAuthentication` propia debe declarar su `OpenApiAuthenticationExtension` correspondiente para documentar el esquema de seguridad sin warnings.
- **Serializers anidados colisionantes:** anotar con `@extend_schema_serializer(component_name="...")` cualquier serializer anidado o interno cuyo nombre colisione con otro componente del esquema.
- **Validación automática obligatoria:** ejecutar `python manage.py spectacular --fail-on-warn` en CI y mantener un test automatizado que verifique **0 errores / 0 warnings** y compruebe que todas las rutas declaradas en listas de bloqueo o consumo de IA existan realmente en el esquema OpenAPI generado.
