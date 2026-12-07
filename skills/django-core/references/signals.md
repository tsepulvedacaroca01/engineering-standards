# Señales — Registro, Callbacks, Re-entrancia y Tests

Las señales conectan efectos secundarios al ciclo de vida de un modelo (`pre_save`, `post_save`, `m2m_changed`) sin acoplar lógica externa al modelo ni a sus llamadores.

## 1. Ubicación y registro obligatorio (`SignalRegister`)

- **Un archivo por modelo disparador:** `<app>/signals/<modelo>.py`. Nunca un `signals.py` monolítico por app.
- **Registro exclusivamente en `Model.Meta.signals`** mediante `SignalRegister`. **Prohibido** usar `@receiver` o `signal.connect()` sueltos.
- El orden dentro de la lista `Meta.signals` importa cuando un callback depende del efecto de otro en el mismo evento.

```python
# orders/models/order.py
from django.db.models.signals import post_save, pre_save
from django_general_utils.models import BaseV3, SignalRegister

from orders.signals.order import normalize_reference_code, register_order_status_change


class Order(BaseV3):
    ...

    class Meta(BaseV3.Meta):
        signals = [
            SignalRegister(callback=normalize_reference_code, signal=pre_save),
            SignalRegister(callback=register_order_status_change, signal=post_save),
        ]
```

### Gotcha crítico en `apps.py`: importar `register_model_signals` desde `.base`, NUNCA desde `.signals`

`Meta.signals` solo **declara** las señales; la conexión real la hace `register_model_signals(self.name)` en `AppConfig.ready()`:

```python
# orders/apps.py
from django.apps import AppConfig


class OrdersConfig(AppConfig):
    default_auto_field = "django.db.models.BigAutoField"
    name = "orders"

    def ready(self):
        # OBLIGATORIO importar desde django_general_utils.models.base
        from django_general_utils.models.base import register_model_signals

        register_model_signals(self.name)
```

> **POR QUÉ ES CRÍTICO:** `django_general_utils.models.signals.register_model_signals` es un duplicado obsoleto que **no reconoce `BaseV3`** en su chequeo `issubclass(...)`. No lanza ningún error ni warning, pero deja todas las señales de modelos `BaseV3` de la app **desconectadas en silencio**. Verificar siempre este import al crear una app o depurar señales que no disparan.

---

## 2. Estructura canónica y naming de callbacks

### Convención de nombres (verbos en infinitivo/imperativo describiendo el efecto)

| Prefijo | Cuándo usar | Ejemplo |
|---|---|---|
| `register_<modelo>_status_change` | Crea un historial de estado al crearse o cambiar `status` | `register_order_status_change` |
| `validate_<sujeto>` | `pre_save` — valida invariante y lanza `ValidationError` | `validate_stock_movement` |
| `create_<modelo>_on_<evento>` | `post_save` — crea registro relacionado al dispararse evento | `create_invoice_on_confirmation` |
| `update_<modelo>_<campo>` / `set_<campo>` | Recalcula o normaliza un campo propio o denormalizado | `set_normalized_name` |
| `set_is_primary_<campo>` | Mantiene invariante de «único registro principal» | `set_is_primary_address` |
| `propagate_<efecto>_to_<destino>` | Replica un cambio a modelos relacionados | `propagate_order_status_to_shipments` |

### Estructura obligatoria del callback

```python
# orders/signals/order.py
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from orders.models import Order


def propagate_order_status_to_shipments(
    sender, instance: "Order", created: bool, *args, **kwargs
) -> None:
    # 1. Guard clauses de lo más barato (memoria) a lo más caro (DB)
    if created:
        return None

    if not instance.tracker.has_changed("status_id"):
        return None

    # 2. Imports diferidos para evitar imports circulares
    from orders.services.order_shipment_sync import sync_shipments_for_order

    # 3. Delegación al servicio
    sync_shipments_for_order(
        instance,
        previous_status_id=instance.tracker.previous("status_id"),
    )

    return None
```

### Reglas estrictas del callback

- Firma estándar `(sender, instance, *args, **kwargs)`; agregar `created: bool` solo en `post_save`.
- **Retornar siempre `None` explícitamente** al final y en cada guard clause.
- **Guard clauses primero**, ordenadas de menor a mayor costo: atributos en memoria (`instance.status_id`) → `instance.tracker.has_changed(...)` → queries a BD.
- **Imports diferidos** dentro de la función para modelos de otras apps y servicios.
- Para leer una `queryable_property` dentro de una señal, consultar con `sender.objects.filter(pk=instance.pk).select_properties(...).values_list(..., flat=True).first()`.
- Para leer el tenant activo, usar siempre el helper centralizado (`get_current_client()`), nunca inspeccionar `connection.tenant` manualmente.
- **Datos transitorios no columna (caso excepcional):** si el callback requiere un dato libre de un único `save()` (ej. motivo del cambio), declararlo como atributo de clase con default en el modelo, asignarlo justo antes del `save()` y **restaurarlo a su default** dentro del callback para que un `save()` posterior no lo reutilice.
- **`bulk_create()` y `QuerySet.update()` no disparan señales:** cualquier flujo masivo que reescriba campos vigilados por señales debe invocar explícitamente al servicio equivalente.

---

## 3. Cuándo quedarse en la señal vs delegar a un servicio

| Situación | Dónde va |
|---|---|
| Normalizar o calcular un campo propio en `pre_save` | Inline en señal |
| Validación irrevocable en `pre_save` (`raise ValidationError({"campo": ...})`, nunca `ValueError`) | Señal / constraint del modelo (nunca solo en un servicio) |
| Leer una FK ya cargada para derivar un valor propio | Inline en señal |
| Crear un único registro de historial/audit trail en la misma app | Inline en señal (o servicio si se duplica en ≥ 2 apps) |
| Invocar un thin dispatch del propio modelo (`instance.dispatch_*()`) | Inline en señal |
| Coordinar modelos de **otra app** (crear/actualizar registros) | **Servicio** |
| **Iterar** una colección produciendo efectos (ej. notificar a N usuarios) | **Servicio** |
| Armar metadata/payload complejo consumido por otro subsistema | **Servicio** |
| Llamar a una **API externa** (IA, geocoding, webhooks) | **Servicio** |

En corto: **cross-app o iteración → servicio; single-app de un solo write → inline; validación irrevocable → modelo/señal**.

---

## 4. PROHIBIDO un segundo `.save()` síncrono sobre la misma instancia en `post_save`

Nunca llamar `instance.save()` síncronamente dentro de su propio `post_save`. Existen dos soluciones según el caso:

### Caso A — Actualizar columnas sin disparar señales ni transiciones

Usar siempre `QuerySet.update()` (evita recursión, evita re-ejecutar `full_clean()` y no mueve el tracker):

```python
sender.objects.filter(pk=instance.pk).update(status="Procesada")
```

### Caso B — Disparar una segunda transición real de estado sobre la misma instancia

Usar **`transaction.on_commit(...)` + re-fetch por `pk`** (nunca `instance.save()` síncrono):

```python
def auto_advance_order(sender, instance: "Order", created: bool, *args, **kwargs) -> None:
    if created or not instance.tracker.has_changed("status_id"):
        return None

    if instance.status.type != "Pendiente":
        return None

    from django.db import transaction

    from orders.models import Order
    from orders.services.auto_advance import auto_advance_order_service

    # Re-fetch por pk tras el commit: garantiza FieldTracker limpio y transacción aislada
    transaction.on_commit(lambda: auto_advance_order_service(Order.objects.get(pk=instance.pk)))

    return None
```

**Por qué falla un `.save()` síncrono anidado (dos motivos reales):**
1. **Bug de re-entrancia en `FieldTracker` (`django-model-utils`):** `FieldsContext` solo actualiza `saved_data` cuando concluye el `save_base` **más externo**. Un `.save()` interno ve `tracker.previous("status_id")` apuntando todavía al estado previo al primer `save()`, haciendo que `CheckModelRelationConstraint` o `CheckFlowStatusConstraint` rechacen una transición válida.
2. **Acoplamiento transaccional:** si el segundo `save()` falla, revierte toda la transacción del primer `save()` ya completado.

### Corolario sobre `update_fields` con FKs y `FieldTracker`

**Nunca usar `instance.save(update_fields=["status"])` con el nombre de relación de un FK** cuando la misma instancia pueda volver a guardarse en memoria: `FieldTracker` compara `update_fields` contra el `attname` (`"status_id"`, no `"status"`). Si se pasa `"status"`, el tracker no refresca `saved_data` ni siquiera al terminar el `save()`. Usar `.save()` sin `update_fields` (o pasar el `attname` exacto `"status_id"`).

---

## 5. `m2m_changed` — manejar ambos sentidos (`reverse`)

El callback recibe `reverse: bool`:
- `reverse=False`: modificado desde el lado dueño del `ManyToManyField` (ej. `user.roles.set(...)` → `instance` es `User`, `pk_set` son PKs de `Role`).
- `reverse=True`: modificado desde el lado inverso (ej. `role.users.set(...)` → `instance` es `Role`, `pk_set` son PKs de `User`).

Si el M2M puede editarse desde ambos extremos, manejar explícitamente `if reverse:` y testear ambos casos por separado. Además, `m2m_changed` no dispara `model_observer` de Django Channels/DCRF (solo escucha `post_save`/`post_delete`).

---

## 6. Tests de señales

- Viven en `<app>/tests/models/<modelo>.py` dentro de `TestSignals`.
- Verificar el **efecto real en BD** (guardar y comprobar el registro/campo resultante); mockear solo cuando el efecto sea externo (HTTP, Cloud Tasks).
- Si la señal delega a un servicio, el servicio lleva sus propios tests unitarios de ramas en `<app>/tests/services/<servicio>.py`.
- Una señal sin ningún test o nunca disparada por las factories es un foco de código muerto: cubrir el escenario que activa sus guard clauses.
