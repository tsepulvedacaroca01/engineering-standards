# Registro de Cambios de Estado (Status Register)

## Propósito y variantes

El patrón **Status Register** mantiene un log inmutable y auditable de cada transición de estado de un modelo. Cada creación o cambio en el campo `status` crea automáticamente un registro hijo vía señal `post_save`.

| Aspecto | Variante A — FK dinámica (`OrderStatus`) | Variante B — `CharField` fijo |
|---|---|---|
| Estados configurables por usuario | Sí (con mantenedor CRUD y color hex) | No (conjunto cerrado en `choices`) |
| Modelo de estados | `OrderStatus` (`name`, `type`, `color`) | No existe |
| Campo `status` en el log | FK → `OrderStatus` | `CharField(choices=...)` |
| Detección en `post_save` | `instance.tracker.has_changed('status_id')` | `instance.tracker.has_changed('status')` |

---

## Modelos (Variante A — FK dinámica)

### 1. Choices de comportamiento (`FIELD_TYPES` y `TYPE_FLOW`)

`name` es la etiqueta editable por el usuario; `type` es la constante inmutable usada en lógica de negocio:

```python
# <app>/utils/models/order_status/choices_field/type.py
from django.utils.translation import gettext_lazy as _

FIELD_TYPES = (
    ('Pendiente', _('Pendiente')),
    ('En proceso', _('En proceso')),
    ('Finalizado', _('Finalizado')),
    ('Cancelado', _('Cancelado')),
)

FIELDS_TYPES_TO_DICT = dict(FIELD_TYPES)

# Transiciones permitidas: type_actual -> [types_destino]
# Lista vacía [] = estado terminal absoluto; incluir el propio type permite cambios informativos.
TYPE_FLOW = {
    'Pendiente': ['Pendiente', 'En proceso', 'Cancelado'],
    'En proceso': ['En proceso', 'Finalizado', 'Cancelado'],
    'Finalizado': ['Finalizado'],
    'Cancelado': [],
}
```

### 2. Modelo de estados (`OrderStatus`) y registro (`OrderStatusRegister`)

Todo `XxxStatusRegister` incluye `observation = RichTextField(blank=True, default='')`. No añadir `changed_by`: `created_by` ya viene heredado de `BaseV3` y se pobla vía middleware.

```python
# <app>/models/order_status.py
class OrderStatus(BaseV3):
    name = models.CharField(verbose_name=_('Nombre'), max_length=30)
    type = models.CharField(verbose_name=_('Tipo'), max_length=15, choices=FIELD_TYPES)
    color = models.CharField(verbose_name=_('Color'), max_length=7, default='#3498db')

    def __str__(self):
        return f'{self.id_as_code} - {self.name}'


# <app>/models/order_status_register.py
class OrderStatusRegister(BaseV3):
    order = models.ForeignKey(
        'Order',
        on_delete=models.CASCADE,
        related_name='status_registers',
        verbose_name=_('Orden'),
    )
    status = models.ForeignKey(
        'OrderStatus',
        on_delete=models.CASCADE,
        related_name='status_registers',
        verbose_name=_('Estado'),
    )
    observation = RichTextField(
        verbose_name=_('Observaciones'),
        blank=True,
        default='',
    )

    def __str__(self):
        return f'{self.order.pk} - {self.status.name}'
```

---

## Signal `post_save` y patrón `_status_change_observation`

Para propagar un motivo/observación capturado en un ViewSet, Form o Service hasta el signal `post_save` sin agregar columnas al modelo principal, el caller asigna el atributo transiente `instance._status_change_observation` en memoria antes de `save()`:

```python
# <app>/signals/order.py
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from <app>.models import Order


def register_order_status_change(sender, instance: 'Order', created: bool, *args, **kwargs) -> None:
    if not instance.status_id:
        return None

    if not created and not instance.tracker.has_changed('status_id'):
        return None

    from <app>.models import OrderStatusRegister

    if created:
        observation = 'Creación de orden.'
    else:
        observation = getattr(instance, '_status_change_observation', '') or ''

    OrderStatusRegister.objects.create(
        order=instance,
        status_id=instance.status_id,
        observation=observation,
    )
    return None
```

*(En Variante B con `CharField`, comprobar `instance.status` y `instance.tracker.has_changed('status')`, pasando `status=instance.status`.)*

### Cascada cross-entity con observación enriquecida

Cuando un cambio de estado propaga una transición a otra entidad (ej. cancelar una venta cancela su orden de trabajo), construir la observación HTML incluyendo un badge clickeable hacia el modal de origen (usando `.pk` y los 5 atributos de badge inline de [modals.md](modals.md)) y asignarla en `_status_change_observation` antes de `save(update_fields=['status'])`.

---

## Timeline en modales y `Prefetch` descendente obligatorio

El timeline estándar resalta el primer elemento (`forloop.first`) como estado actual (`.timeline-item--current`). Por lo tanto, la vista modal **debe** declarar un `Prefetch` explícito ordenado por **`-created_at`** (descendente) — nunca confiar en `Meta.ordering` implícito ni usar `order_by('created_at')` ascendente (invertiría el timeline silenciosamente):

```python
class OrderModalView(PermissionRequiredMixin, DetailView):
    model = Order
    permission_required = ['ADM']
    template_name = '<app>/order/modal/detail.html'

    def get_queryset(self):
        return (
            super().get_queryset()
            .select_related('status', 'client')
            .prefetch_related(
                Prefetch(
                    'status_registers',
                    queryset=OrderStatusRegister.objects
                    .select_related('status', 'created_by')
                    .order_by('-created_at'),
                ),
            )
        )
```

```html
{% with registers=object.status_registers.all %}
{% if registers %}
<div class="section-block">
    <h6 class="section-title">
        <i class="fa-solid fa-timeline me-2 text-primary"></i>{% trans 'Historial de estados' %}
    </h6>
    <div class="status-timeline">
        {% for reg in registers %}
        <div class="timeline-item {% if forloop.first %}timeline-item--current{% endif %}">
            <div class="timeline-dot"
                 {% if reg.status %}style="background-color:{{ reg.status.color }};"{% endif %}>
            </div>
            <div class="timeline-content">
                <div class="d-flex align-items-center gap-2 mb-1">
                    {% if reg.status %}
                    <span class="badge text-white" style="background-color:{{ reg.status.color }};font-size:.7rem;">
                        {{ reg.status.name }}
                    </span>
                    {% endif %}
                    <span class="text-muted small">{{ reg.created_at|date:"d/m/Y H:i" }}</span>
                    {% if reg.created_by %}
                    <span class="text-muted small">· {{ reg.created_by.get_full_name|default:reg.created_by.email }}</span>
                    {% endif %}
                </div>
                {% if reg.observation %}
                <div class="timeline-observation text-muted small">{{ reg.observation|safe }}</div>
                {% endif %}
            </div>
        </div>
        {% endfor %}
    </div>
</div>
{% endif %}
{% endwith %}
```

> Si `reg.created_by` es `None` (cambios automáticos sin request), omitir el usuario con `{% if reg.created_by %}`.

---

## Flujo completo de cambio de estado (`TYPE_FLOW`)

### 1. Endpoint DRF `change-status`

Exigir `observation` únicamente en transiciones irreversibles (`new_status.type == 'Cancelado'`):

```python
@action(detail=True, methods=['post'], url_path='change-status', url_name='change_status')
def change_status(self, request, pk=None):
    instance = self.get_object()
    status_pk = request.data.get('status_pk', '').strip()
    if not status_pk:
        return Response({'detail': 'El campo status_pk es requerido.'}, status=status.HTTP_400_BAD_REQUEST)

    try:
        new_status = OrderStatus.objects.get(pk=status_pk)
    except OrderStatus.DoesNotExist:
        return Response({'detail': 'Estado no encontrado.'}, status=status.HTTP_404_NOT_FOUND)

    current_type = instance.status.type if instance.status else None
    if new_status.type not in TYPE_FLOW.get(current_type, []):
        return Response(
            {'detail': f'La transición de "{current_type}" a "{new_status.type}" no está permitida.'},
            status=status.HTTP_400_BAD_REQUEST,
        )

    observation = request.data.get('observation', '').strip()
    if new_status.type == 'Cancelado' and not observation:
        return Response({'detail': 'El motivo de cancelación es requerido.'}, status=status.HTTP_400_BAD_REQUEST)

    if observation:
        instance._status_change_observation = observation

    instance.status = new_status
    instance.save(update_fields=['status'])

    return Response({
        'status_type': new_status.type,
        'status_name': new_status.name,
        'status_color': new_status.color,
    })
```

### 2. Botón en `AjaxDatatableView` (con `@cached_property`)

Incluir `'type': s.type` en `data-next-statuses` para que el JS detecte la rama `Cancelado`:

```python
import json
from django.utils.functional import cached_property


class OrderAjaxDatatableView(PermissionRequiredMixin, AjaxDatatableView):
    @cached_property
    def _statuses_by_type(self):
        result = {}
        for status_obj in OrderStatus.objects.order_by('name'):
            result.setdefault(status_obj.type, []).append(status_obj)
        return result

    def render_change_status_action(self, instance) -> str:
        if not instance.status:
            return ''

        allowed_types = TYPE_FLOW.get(instance.status.type, [])
        next_statuses = [
            {'pk': str(s.pk), 'name': s.name, 'type': s.type, 'color': s.color}
            for status_type in allowed_types
            for s in self._statuses_by_type.get(status_type, [])
            if str(s.pk) != str(instance.status_id)
        ]

        if not next_statuses:
            return '''
                <button class="btn btn-light btn-sm" disabled
                    data-bs-toggle="tooltip" data-bs-title="Sin transiciones disponibles">
                    <i class="fa-solid fa-fw fa-flag-checkered"></i>
                </button>
            '''

        return f'''
            <button
                class="btn btn-warning btn-sm btn-change-status"
                data-pk="{instance.pk}"
                data-code="{instance.id_as_code}"
                data-next-statuses='{json.dumps(next_statuses)}'
                data-bs-toggle="tooltip" data-bs-title="Cambiar estado"
            >
                <i class="fa-solid fa-fw fa-circle-arrow-right"></i>
            </button>
        '''
```

### 3. Handler JS `.btn-change-status` con rama `Cancelado`

```javascript
function _submitOrderStatusChange(pk, statusPk, observation) {
    const fd = new FormData();
    fd.append('csrfmiddlewaretoken', _getCsrfToken());
    fd.append('status_pk', statusPk);
    if (observation) fd.append('observation', observation);

    _showLoadingSwal('Actualizando estado...');
    fetch('/api/v1/<app>/orders/' + pk + '/change-status/', { method: 'POST', body: fd })
        .then(function (r) {
            return r.json().then(function (data) {
                if (!r.ok) throw new Error(data.detail || 'Error al actualizar estado.');
                return data;
            });
        })
        .then(function () {
            Swal.close();
            $.fn.DataTable.tables({ visible: true, api: true }).ajax.reload(null, false);
            Swal.fire({ icon: 'success', title: 'Estado actualizado', timer: 1800, showConfirmButton: false });
        })
        .catch(function (err) {
            Swal.close();
            Swal.fire({ icon: 'error', title: 'Error', text: err.message });
        });
}

content.on('click', '.btn-change-status', function () {
    const pk = $(this).data('pk');
    const code = $(this).data('code');
    const nextStatuses = $(this).data('next-statuses');
    const options = nextStatuses.map(function (s) {
        return '<option value="' + s.pk + '">' + s.name + '</option>';
    }).join('');

    Swal.fire({
        icon: 'question',
        title: 'Cambiar estado',
        html: 'Selecciona el nuevo estado para <b>' + code + '</b>.' +
              '<select id="swal-status-select" class="form-select mt-3">' + options + '</select>',
        showCancelButton: true,
        reverseButtons: true,
        confirmButtonText: 'Continuar',
        cancelButtonText: 'Cancelar',
    }).then(function (result) {
        if (!result.isConfirmed) return;

        const statusPk = document.getElementById('swal-status-select').value;
        const selected = nextStatuses.find(function (s) { return s.pk === statusPk; });

        if (selected.type === 'Cancelado') {
            Swal.fire({
                icon: 'warning',
                title: '¿Confirmar cancelación?',
                html: 'Indica el motivo de la cancelación de <b>' + code + '</b>.',
                input: 'textarea',
                inputPlaceholder: 'Motivo de la cancelación...',
                inputValidator: function (value) {
                    if (!value || !value.trim()) return 'El motivo es requerido.';
                },
                showCancelButton: true,
                reverseButtons: true,
                confirmButtonText: 'Sí, cancelar',
                cancelButtonText: 'Volver',
                confirmButtonColor: '#dc3545',
            }).then(function (confirm) {
                if (confirm.isConfirmed) _submitOrderStatusChange(pk, statusPk, confirm.value.trim());
            });
            return;
        }

        Swal.fire({
            icon: 'warning',
            title: '¿Confirmar cambio?',
            html: '<b>' + code + '</b> pasará al estado <b>' + selected.name + '</b>.',
            showCancelButton: true,
            reverseButtons: true,
            confirmButtonText: 'Sí, cambiar',
            cancelButtonText: 'Cancelar',
        }).then(function (confirm) {
            if (confirm.isConfirmed) _submitOrderStatusChange(pk, statusPk, '');
        });
    });
});
```

---

## Validación irrevocable en modelo y `current_type_status`

### 1. `CheckModelRelationConstraint` (`validate_on_create=False`)

En `full_clean()` (antes del `save()`), `instance.tracker.previous('status_id')` todavía conserva el valor anterior. Validar contra `TYPE_FLOW` y registrar en `Meta.constraints` con `validate_on_create=False` para bloquear transiciones inválidas incluso desde admin, tests o scripts.

### 2. `@queryable_property` `current_type_status`

Cuando acciones de negocio dependen del `type` actual (ej. solo `'Finalizado'` permite despachar), exponerlo vía anotación en el modelo y validarlo tanto en la UI (`select_properties('current_type_status')`) como en el Service (`raise ValueError(...)`):

```python
from django.db.models import F
from queryable_properties.properties import queryable_property


class Order(BaseV3):
    # ...

    @queryable_property(annotation_based=True)
    @classmethod
    def current_type_status(cls) -> str:
        return F('status__type')
```

---

## Checklist de tests mínimos

- Creación del objeto genera el primer `OrderStatusRegister` con `observation` inicial.
- Cambio de `status` genera un nuevo registro y utiliza `_status_change_observation` si está presente.
- `save()` sin cambiar `status` **no** genera registros duplicados.
- Transición no permitida por `TYPE_FLOW` lanza `ValidationError` en modelo y HTTP 400 en ViewSet.
- Transición a `'Cancelado'` sin `observation` devuelve HTTP 400.
