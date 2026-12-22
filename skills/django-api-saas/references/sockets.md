# WebSockets en SaaS Multi-tenant (Daphne ASGI + Django Channels)

Guía para implementar tiempo real con Daphne, Django Channels y `djangochannelsrestframework` (DCRF)
evitando fallos de serialización, fugas de tenant y errores silenciosos propios del stack ASGI.

---

## 1. Arquitectura ASGI y enrutamiento

Daphne sirve HTTP y WebSocket desde el mismo proceso. En `main/asgi.py`:

```python
from channels.routing import ProtocolTypeRouter, URLRouter
from django.core.asgi import get_asgi_application
from main.utils.middleware.token_auth_middleware_socket import TokenAuthMiddlewareSocket
from main.api.v1 import websocket_urlpatterns as websocket_urlpatterns_v1

application = ProtocolTypeRouter({
    "http": get_asgi_application(),
    "websocket": TokenAuthMiddlewareSocket(URLRouter(websocket_urlpatterns_v1)),
})
```

### Estructura de archivos y registro de rutas

```text
<app>/
    sockets/
        __init__.py
        v1/
            __init__.py          # reexporta todos los consumers
            <modelo>.py
    paths/
        v1.py                    # declara urlpatterns y websocket_urlpatterns
```

Cada app declara `websocket_urlpatterns` en `<app>/paths/v1.py` y `main/api/v1.py` los concatena:

```python
# <app>/paths/v1.py
from django.urls import path
from myapp.sockets import v1 as sockets_v1

websocket_urlpatterns = [
    path("ws/v1/myapp/orders/", sockets_v1.OrderSocket.as_asgi()),
]
```

---

## 2. Autenticación WebSocket (`TokenAuthMiddlewareSocket`)

El cliente entrega el access token JWT en la cabecera `Authorization: Bearer <jwt>` (prioridad) o
como query param `?token=<jwt>`.

**Reglas obligatorias del middleware:**
1. **Nunca lanzar excepciones por tokens inutilizables:** asignar siempre `scope["user"] = AnonymousUser()`
   y dejar que el consumer cierre la conexión según `permission_classes`.
2. **Cubrir todos los rechazos de forma uniforme:** ausencia de token, token vacío/malformado/expirado,
   claim de usuario ausente, refresh token usado como access token, usuario eliminado y fallo de
   `USER_AUTHENTICATION_RULE` (p. ej. `is_active=False`, de modo que desactivar un usuario corta
   API y WebSocket a la vez).
3. **Resolver y validar el tenant por `Host`:** poblar `scope["tenant"]` desde el `Host` del
   handshake y verificar pertenencia del usuario a ese tenant (`user_belongs_to_tenant`; permitir
   superusuarios y schema `public` si corresponde). Un token válido de otro tenant debe degradarse a
   `AnonymousUser`.
4. **Rechazar tokens de soporte/suplantación:** si existen sesiones temporales de soporte, tratar sus
   tokens como anónimos para evitar que un observer empuje tokens de sesión normal por socket.

---

## 3. Consumer base: `JsonSafeAsyncAPIConsumer` y `to_json_safe`

> **Regla obligatoria:** todo consumer DCRF debe heredar de `JsonSafeAsyncAPIConsumer` (nunca de
> `GenericAsyncAPIConsumer` directo) y todo método `@<observer>.serializer` debe envolver su
> retorno con `to_json_safe(...)`.

### Por qué es crítico (`TypeError: can not serialize 'UUID' object`)

Sobre HTTP, `JSONRenderer` usa `rest_framework.utils.encoders.JSONEncoder`, que convierte `uuid.UUID`,
`Decimal` y fechas. En cambio, un `@model_observer` entrega el diccionario retornado por
`@<observer>.serializer` directamente a `channel_layer.group_send(...)` dentro de `transaction.on_commit`.
Cuando el channel layer usa Redis (`channels_redis`), serializa con **`msgpack`**, que no sabe
codificar `uuid.UUID` (frecuente en FKs planos `PrimaryKeyRelatedField` sobre modelos con PK UUID).
El fallo ocurre **antes** de que el consumer reciba el mensaje — incluso tumbando el request HTTP
que disparó el `save()`.

### Implementación de las dos capas de defensa

```python
# main/utils/sockets/serializers.py
import json
from rest_framework.utils.encoders import JSONEncoder

def to_json_safe(data: dict) -> dict:
    """Normaliza objetos UUID/Decimal/datetime a primitivos seguros para msgpack y JSON."""
    return json.loads(json.dumps(data, cls=JSONEncoder))
```

```python
# main/utils/sockets/consumers.py
import json
from djangochannelsrestframework.generics import GenericAsyncAPIConsumer
from rest_framework.utils.encoders import JSONEncoder

class JsonSafeAsyncAPIConsumer(GenericAsyncAPIConsumer):
    """Cubre cualquier send_json manual fuera de model_observer."""

    @classmethod
    async def encode_json(cls, content):
        return json.dumps(content, cls=JSONEncoder)
```

### Ejemplo completo de consumer

```python
from djangochannelsrestframework import permissions
from djangochannelsrestframework.decorators import action
from djangochannelsrestframework.observer import model_observer

from main.utils.sockets.consumers import JsonSafeAsyncAPIConsumer
from main.utils.sockets.serializers import to_json_safe
from orders.models import Order
from orders.serializers.v1 import OrderSerializer


class OrderSocket(JsonSafeAsyncAPIConsumer):
    queryset = Order.objects.all()
    serializer_class = OrderSerializer
    permission_classes = (permissions.IsAuthenticated,)

    @model_observer(Order)
    async def order_activity(
        self,
        data: dict,
        subscribing_request_ids=None,
        action=None,
        **kwargs,
    ):
        await self.send_json({
            "action": action,
            "errors": [],
            "response_status": 200,
            "request_id": subscribing_request_ids[0] if subscribing_request_ids else None,
            "data": data,
        })

    @order_activity.serializer
    def order_activity(self, instance: Order, action, **kwargs) -> dict:
        return to_json_safe(OrderSerializer(instance=instance).data)

    @action()
    async def subscribe_to_order_activity(self, request_id, **kwargs):
        await self.order_activity.subscribe(request_id=request_id)
```

---

## 4. `tenant_context` obligatorio en `@action` async

**Síntoma:** un `@action` que consulta un modelo en `TENANT_APPS` falla con
`ProgrammingError: relation "<app>_<model>" does not exist`, aunque el mismo query funcione en HTTP.

**Causa:** en ASGI/Channels no corre el middleware síncrono de `django-tenants` que cambia el
`search_path` de PostgreSQL. `self.scope["tenant"]` es solo metadato de la conexión.

**Solución:** envolver toda consulta a modelos de tenant dentro de `tenant_context(tenant)` en la
función sincrónica pasada a `sync_to_async`:

```python
from asgiref.sync import sync_to_async
from django_tenants.utils import tenant_context

@action()
async def subscribe_to_order(self, order_id: str, request_id, **kwargs) -> None:
    tenant = self.scope.get("tenant")
    if tenant is None or getattr(tenant, "schema_name", "public") == "public":
        await self.close()
        return

    def _exists():
        with tenant_context(tenant):
            return Order.objects.filter(pk=order_id).exists()

    if not await sync_to_async(_exists)():
        await self.close()
        return

    await self.order_activity.subscribe(order_id=order_id, request_id=request_id)
```

- **Nota:** `@<observer>.serializer` y `@<observer>.groups` corren de forma síncrona dentro del
  request HTTP que disparó `post_save`/`post_delete`, por lo que heredan el schema activo. El
  requisito de `tenant_context` aplica al código ejecutado *dentro del consumer* por acciones WS.
- Para modelos en `SHARED_APPS` (p. ej. `User`), usar `tenant_context(tenant)` cuando existe
  tenant y `contextlib.nullcontext()` como fallback.

---

## 5. Gotchas de `@model_observer`

### 5.1 `RelatedObjectDoesNotExist` en `.groups` (`post_init`)

`ModelObserver` conecta su lógica de agrupación a la señal **`post_init`**, que se dispara en
**cualquier instanciación en memoria** (p. ej. `OrderItem()` al renderizar el `empty_form` de un
inline en Django Admin), aunque todas sus FKs obligatorias estén en `None`.

- **Regla:** dentro del branch `if instance is not None:` de `@<observer>.groups`:
  - Usar siempre `instance.<fk>_id` (nunca `instance.<fk>`, que dispara el descriptor y falla).
  - Si el grupo necesita atravesar una segunda FK (`instance.run.order_id`), verificar primero
    `if instance.run_id is None: return`.

```python
@order_step_activity.groups
def order_step_activity(self, instance=None, **kwargs):
    if instance is not None:
        if instance.run_id is None:
            return
        yield f"order_sync__{instance.run.order_id}"
    else:
        yield f"order_sync__{kwargs.get('order_id')}"
```

- **Test de regresión mínimo:** basta instanciar el modelo en blanco (`OrderStep()`) y verificar que
  no lanza `RelatedObjectDoesNotExist`.

### 5.2 Cambios M2M no disparan `model_observer`

`ModelObserver` solo escucha `post_save` y `post_delete`. Operaciones como `.set()`, `.add()`,
`.remove()` o `.clear()` sobre un `ManyToManyField` disparan `m2m_changed`, no `post_save`.

- **Solución:** conectar un receptor `m2m_changed` que resuelva las instancias observadas afectadas
  (respetando el parámetro `reverse`) y llame explícitamente `.save()` sobre ellas para disparar el
  push.

### 5.3 Observar modelos de negocio, no colas de tareas

Aplicar `@model_observer` directamente sobre los modelos de dominio (p. ej. `SyncRun`, `Order`),
nunca sobre tablas internas de un runner de tareas (como `TaskResult` de Celery).

---

## 6. Channel Layer: `InMemoryChannelLayer` vs Redis

Configurar el channel layer mediante variable de entorno opcional (`REDIS_WEBSOCKET_HOST`):

| Modo | Backend | Cuándo sirve | Limitación |
|---|---|---|---|
| Sin Redis (local, CI, tráfico bajo) | `channels.layers.InMemoryChannelLayer` | Desarrollo local, CI y despliegues de una instancia | `group_send` solo entrega dentro del **mismo proceso**. Con múltiples réplicas (ej. Cloud Run `--max-instances > 1`), un `save()` en la instancia A no llega a clientes conectados en la instancia B |
| Con Redis | `channels_redis.pubsub.RedisPubSubChannelLayer` | Producción multi-réplica que exige tiempo real garantizado | Costo de instancia Redis/Memorystore y requisito estricto de serialización `msgpack` (`to_json_safe`) |
| **Gateway Go + Postgres `LISTEN/NOTIFY`** | Servicio `cmd/ws` en Go (`coder/websocket`) | Producción multi-réplica **sin Redis** o cuando sockets largos saturan concurrencia de Daphne | Requiere mantener componente Go y emitir `pg_notify` en `transaction.on_commit()` (`payload <= 8 KB`); ver `django-go-hybrid` y `go-backend-patterns` |

> Cuando los WebSockets se delegan a un gateway Go + `LISTEN/NOTIFY`, servir Django con **Gunicorn WSGI (`gthread`) y `CONN_MAX_AGE = 0`** (`max_instances × workers × threads <= max_connections`), manteniendo paridad exacta del comando en `Dockerfile`, scripts de despliegue y `docker-compose.production.yml` (sin referencias heredadas a ASGI/Daphne).

Si el tráfico no justifica Redis y se requiere consistencia estricta, fijar `--min-instances=1 --max-instances=1`
en el servicio; de lo contrario, documentar la intermitencia como tradeoff aceptado y reactivar
`REDIS_WEBSOCKET_HOST` cuando escale.

### Testing

No probar consumers mediante el cliente HTTP de DRF. Usar `channels.testing.WebsocketCommunicator`
con un `InMemoryChannelLayer` aislado por test y probar explícitamente:
- Conexión con JWT válido, JWT expirado/inválido, usuario inactivo y token de otro tenant.
- Acciones sobre modelos tenant-scoped (verificando que `tenant_context` evita `ProgrammingError`).
- Serialización de modelos con PKs `UUID` y FKs planos (`to_json_safe`).
- Instanciación en blanco de modelos observados (`post_init` en `.groups`).
