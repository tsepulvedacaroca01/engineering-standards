# Modales Bootstrap + HTMX

## Arquitectura y base reutilizable

Todos los modales HTMX se inyectan en `#modal-container` (definido en `templates/admin.html`) y extienden `templates/partials/modal_base.html` (cuyo modal de capa 1 lleva `id="htmx-modal"`). Las vistas de modal **no** usan `HtmxTemplateMixin`: siempre devuelven el fragmento del modal.

```text
Click en trigger (hx-get + hx-target="#modal-container" + hx-swap="innerHTML")
  → loading.js abre SweetAlert "Cargando..." automáticamente
  → Django renderiza modal/*.html (extiende partials/modal_base.html)
  → modal-stack.js cierra loading Swal, inicializa tablas (initializeTables) y tooltips (_initTooltips)
  → bootstrap.Modal.show() (o apila capa dinámica N si ya hay un modal abierto)
  → Al cerrar (hidden.bs.modal): limpia el contenedor (innerHTML = '' o remueve capa dinámica)
```

### Bloques de `partials/modal_base.html`

| Bloque | Uso |
|---|---|
| `modal_size` | `modal-sm`, `modal-lg`, `modal-xl`, `modal-xxl` |
| `modal_title` | Contenido del `<h5>` del header |
| `modal_body` | Cuerpo del modal |
| `modal_footer` | Solo botones de acción positiva ("Cerrar" ya lo provee `modal_base.html` antes de este bloque — no duplicarlo ni envolverlo en otra fila `w-100`) |

- **Padding interior de parciales embebidos:** todo fragmento reutilizable de solo lectura (`read_only.html`, estados vacíos `<p class="...">`) que viva dentro de una tarjeta informativa sin padding propio (borde + header arriba) debe envolverse en un contenedor con padding (`padding: .85rem 1rem`), manteniendo `margin: 0` por defecto en el estado vacío del parcial y reservando `margin-top` solo cuando precede otro bloque hermano (dropzone o alertas).

### Loading, confirmación y prevención de encogimiento (`padding-right` en `body`)

- **Loading automático:** todo elemento con `hx-target="#modal-container"` muestra el SweetAlert "Cargando..." sin configuración extra (`data-htmx-swal="..."` para texto propio).
- **Trampa SweetAlert2 + Bootstrap `ScrollBarHelper`:** todo `Swal.fire(...)` previo a abrir un modal Bootstrap **debe** configurar `scrollbarPadding: false` y cerrarse explícitamente (`Swal.close()`) **antes** de `modal.show()`. Si el modal Bootstrap se abre mientras SweetAlert mantiene `padding-right` en `body`, `ScrollBarHelper` lo captura como base y al cerrar deja `~15 px` extra permanentes por cada modal, encogiendo la página progresivamente. En `hidden.bs.modal`, cuando `document.querySelectorAll('.modal.show').length === 0`, limpiar `paddingRight`, `data-bs-padding-right`, `overflow` y `modal-open` en `document.body`.
- **Confirmación antes de submit HTMX (`htmx:confirm`):** agregar atributos declarativos en el `<form hx-post="...">` para disparar un `Swal.fire` sin escribir JS propio:

| Atributo | Default | Uso |
|---|---|---|
| `data-confirm-title` | Sin confirmación si se omite | Título del `Swal.fire` |
| `data-confirm-html` | `''` | Mensaje HTML (usar `{% blocktrans %}`) |
| `data-confirm-button-text` | `'Continuar'` | Texto del botón de confirmación |

---

## Stacking dinámico de modales (N capas simultáneas)

Implementado en `static/js/htmx-events/modal-stack.js`. Cualquier modal existente puede abrir otro modal encima usando exactamente el mismo `hx-get` + `hx-target="#modal-container"` + `hx-swap="innerHTML"` sin código especial en la vista ni en el template.

Fórmula de `z-index`:

```text
modal capa N    = 1055 + (N - 1) × 20   → 1055, 1075, 1095, ...
backdrop capa N = z_modal − 5           → 1050, 1070, 1090, ...
```

Flujo en `htmx:beforeSwap` cuando ya existe un modal visible (`depth > 0`):
1. Cancela el swap normal (`evt.detail.shouldSwap = false`).
2. Crea `<div id="modal-container-dyn-{level}">` en `document.body`, inyecta `evt.detail.serverResponse` y renombra el modal a `id="htmx-modal-{level}"` (evita colisión con `#htmx-modal`).
3. Aplica `z-index` al modal y, en `shown.bs.modal`, al último `.modal-backdrop`.
4. Ejecuta `initializeTables()` y `_initTooltips()` sobre el nuevo contenedor y llama `bootstrap.Modal.show()`.
5. Al cerrar (`hidden.bs.modal`), elimina el contenedor dinámico de `_modalStack` y, si quedan capas visibles debajo, restaura `body.classList.add('modal-open')` y `body.style.overflow = 'hidden'`.

---

## Triggers: botón de acción vs. referencia inline (badge)

### 1. Botón de acción (exclusivo de la columna `actions` de una DataTable)

```python
def render_detail_action(self, instance):
    url = reverse_lazy('<app>_<model>_modal_detail', kwargs={'pk': instance.pk})
    return f'''
        <a
            hx-get="{url}"
            hx-target="#modal-container"
            hx-swap="innerHTML"
            class="btn btn-info btn-sm"
            data-bs-toggle="tooltip"
            data-bs-placement="top"
            data-bs-title="Ver detalle"
        >
            <i class="fa-solid fa-fw fa-eye"></i>
        </a>
    '''
```

### 2. Referencia inline — badge con tooltip

Siempre que un valor mostrado (conteo, stock, código `id_as_code` o nombre de una entidad relacionada FK/M2M) abra un modal — tanto en DataTables como en HTML generado desde Python (ej. `observation`) — usar un badge con los **5 atributos obligatorios** (nunca texto plano ni `<a>` sin estilo):

```html
<a
    hx-get="{% url '<app>_<model>_modal_detail' object.pk %}"
    hx-target="#modal-container"
    hx-swap="innerHTML"
    class="badge bg-secondary text-decoration-none"
    style="cursor:pointer"
    data-bs-toggle="tooltip"
    data-bs-placement="top"
    data-bs-title="Ver detalle"
>{{ object.id_as_code }}</a>
```

| Tipo de referencia | Clase Bootstrap estándar |
|---|---|
| Conteo/stock positivo vs. cero | `bg-primary` si `> 0`, `bg-secondary` si `0` |
| Código autogenerado (`id_as_code`) | `bg-secondary` |
| Nombre de entidad (empresa, cliente, producto, bodega) | `bg-light text-dark border fw-normal` |
| Estado FK dinámico | `style="background:{obj.status.color}"` (sin tooltip redundante) |

> **Navegar desde un modal a otra página:** usar `<a href="{% url '...' object.pk %}" data-bs-dismiss="modal">` para cerrar el modal limpiamente antes de navegar.

---

## Modales de listado (siempre DataTable)

Todo modal cuyo propósito principal sea mostrar un listado (ubicaciones, movimientos, desgloses) usa una **vista shell (`DetailView`) + vista hermana `AjaxDatatableView`** (URL sufijo `/ajax/`), nunca un `{% for %}` en HTML plano.

- `modal-stack.js` llama `initializeTables()` automáticamente en capa 1 y capas apiladas — no escribir `<script>` inline por template.
- **Tablas legacy** que todavía usan `AjaxDatatableViewUtils.initialize_table(...)` a mano **deben** incluir `drawCallback: function () { htmx.process(this.api().table().body()); }` para que los botones `hx-get` de las filas funcionen.
- **Lógica con dependencia entre filas (cascada en orden fijo):** precomputar todas las filas en `get_initial_queryset` en su orden de negocio fijo, guardarlas en `self._rows_by_pk = {pk: row}` y devolver `Model.objects.filter(pk__in=self._rows_by_pk.keys())` para mantener paginación, búsqueda y orden seguros.
- **Choices no únicos:** deduplicar con `dict.fromkeys(...)` al construir filtros de columna desde campos sin constraint único.

---

## Modal con formulario

### Regla crítica: apuntar a un `<div>` interno, nunca a `#modal-container`

Si `hx-post` apunta a `#modal-container`, un re-render con errores vuelve a disparar `bootstrap.Modal.show()` y acumula backdrops. Usar siempre **dos templates**:

```text
<app>/templates/<model>/modal/
    create.html     # Extiende partials/modal_base.html (respuesta GET)
    form.html       # Partial puro del <form> sin extends (respuesta POST con errores)
```

```html
{# modal/create.html #}
{% extends 'partials/modal_base.html' %}
{% load i18n %}

{% block modal_size %}modal-lg{% endblock %}
{% block modal_title %}<i class="fa-solid fa-warehouse me-2"></i>{{ parent.name }}{% endblock %}

{% block modal_footer %}
    <button type="submit" form="item-modal-form" class="btn btn-success">
        <i class="fa-solid fa-floppy-disk me-1"></i>{% trans 'Guardar' %}
    </button>
{% endblock %}

{% block modal_body %}
    <div id="modal-item-form">
        {% include '<app>/<model>/modal/form.html' %}
    </div>
{% endblock %}
```

```html
{# modal/form.html — sin extends #}
{% load i18n django_bootstrap5 %}
{% include 'partials/system_messages.html' %}

<form
    id="item-modal-form"
    method="post"
    novalidate
    hx-post="{% url '<app>_<model>_modal_create' parent.pk %}"
    hx-target="#modal-item-form"
    hx-swap="innerHTML"
    data-confirm-title="{% trans '¿Estás seguro?' %}"
    data-confirm-html="{% blocktrans with name=parent.name %}¿Confirmar cambios en <b>{{ name }}</b>?{% endblocktrans %}"
>
    {% csrf_token %}
    <!-- campos -->
</form>
```

### Vista de modal con formulario

```python
from django.core.exceptions import ValidationError
from django_htmx.http import HttpResponseClientRedirect


class ItemModalCreateView(PermissionRequiredMixin, CreateView):
    permission_required = ['ADM']
    form_class = ItemModalForm
    template_name = '<app>/<model>/modal/create.html'
    success_url = reverse_lazy('<app>_<model>_list')

    def get_template_names(self):
        if self.request.method == 'POST':
            return ['<app>/<model>/modal/form.html']
        return [self.template_name]

    @cached_property
    def parent_object(self):
        return get_object_or_404(ParentModel, pk=self.kwargs['pk'])

    def get_context_data(self, **kwargs):
        context = super().get_context_data(**kwargs)
        context['parent'] = self.parent_object
        return context

    def form_valid(self, form):
        self.object = form.save(commit=False)
        self.object.parent = self.parent_object
        try:
            self.object.save()
        except ValidationError as exc:
            for field, errors in exc.error_dict.items():
                form.add_error(field if field in form.fields else None, errors)
            return self.form_invalid(form)

        messages.success(self.request, f'<b>{self.object}</b> registrado correctamente.')
        return HttpResponseClientRedirect(self.get_success_url())
```

### Detalles obligatorios en formularios modales

- **ID estable del form:** conectar el botón del footer con `form="item-modal-form"` (sin timestamps ni UUIDs).
- **Lógica JS condicional / Select2 dependiente:** colocar una IIFE inline al final de `form.html` resolviendo elementos con `document.currentScript.closest('form')` y `document.currentScript.closest('.modal')` (nunca por ID global para ser seguro con stacking). Preservar valores ingresados en re-renders con errores.
- **Sin `htmx` settle:** `htmx.config.attributesToSettle = []` debe estar activo globalmente (ver [javascript-lifecycle.md](javascript-lifecycle.md)).
- **Variante sin `<pk>` en URL:** cuando el contexto depende del usuario/sesión actual, resolver el objeto en `@cached_property` sin `<pk>` en la ruta.

### Variante incremental (el modal permanece abierto tras guardar)

Para acciones repetibles (ej. subir adjuntos mientras se ve el listado):
1. El `<form>` vive **fuera** del div target (`#modal-files-list`) para que `htmx:afterRequest` burbujee y cierre el Swal de carga.
2. El POST devuelve solo el partial del listado (con errores arriba si hubo ítems inválidos) — **no** `HttpResponseClientRedirect`.
3. Si hubo cambios que afectan la página padre, enviar el header `response['HX-Trigger'] = 'saleFilesChanged'` (camelCase) y escuchar ese evento en `document.body` para ejecutar `ajax.reload(null, false)`.

---

## Modal de detalle (simple vs. enriquecido)

| Patrón | Cuándo usar |
|---|---|
| `<dl class="row mb-0">` | `modal-sm` / `modal-md`, 3–5 campos simples (`col-sm-5/7`, `col-sm-4/8`, `col-sm-3/9`) |
| Layout enriquecido | `modal-lg` / `modal-xl`, lienzo sutil (`.pdm-overlay`), cabecera con chip de código (`.dt-code-tag`), columna hero + meta pills (`col-lg-4`), grilla de tarjetas KPI clickeables + panel clave-valor (`col-lg-8`) y sección tabular inferior con sub-modales apilables |

### Base visual para modales de detalle enriquecidos

1. **Título en cabecera:** chip unificado `.dt-code-tag` cuando exista código + nombre principal legible (`flex-wrap`, `gap`).
2. **Lienzo y jerarquía:** `.modal-content` con borde neutro y esquinas redondeadas; fondo interior sutil delimitado (`padding: 1.25rem`) con tarjetas blancas (`border-radius: 12px`, borde neutro) para costo/KPIs/paneles.
3. **Interactividad apilable:** tarjetas KPI y tablas internas usan triggers HTMX (`.dt-code-tag.dt-code-tag--clickable` o `.stat-card-link` con tooltip) hacia `#modal-container` para navegar sin cerrar el contexto actual.

### Convenciones visuales y de queryset

- **Fechas:** siempre `|date:"d/m/Y H:i"` (con `|default:'—'` si es nullable). Label: "Creado".
- **Campos opcionales:** envolver con `{% if object.field %}` para no mostrar filas vacías.
- **Imágenes y swatches:** usar clases globales `.modal-cover-img`, `.modal-gallery-img` y `.color-swatch` (solo `background` inline).
- **RichTextField:** renderizar con `|safe` en sección propia bajo `<hr>`.
- **Descargas desde `modal_footer` o cabecera de listados (`downloadExcelWithAlert`):** centralizar todas las exportaciones `.xlsx` en un único helper JS (`downloadExcelWithAlert()` en `static/js/download-utils.js`) con bloqueo anti doble clic (`triggerEl.dataset.downloading`), confirmación opcional, spinner de carga con `scrollbarPadding: false`, extracción de nombre desde `Content-Disposition`, detección de respuestas HTML por sesión expirada y parseo de errores DRF HTTP `400`. Para PDFs u otros binarios puntuales usar `downloadDocumentWithAlert()` / `_triggerDownload()`.
- **Modales HTMX de descargas masivas Excel (`modal-lg` plano, sin card anidada):** cuando una exportación requiera fecha de corte o rango de fechas, usar `modal-lg` con layout plano dentro de `modal-body` (evitar anidar una tarjeta `.card`/`.pdm-form-section` dentro de un modal ya acotado):
  - **Presets rápidos homologados:**
    - *Rango de fechas:* `Hoy`, `Ayer`, `Últimos 7 días`, `Últimos 30 días` (default), `Mes actual`, `Mes anterior`, y opcionalmente `Todo el historial` (con estilo de advertencia `.preset-btn--caution`).
    - *Fecha de corte acumulada:* `Hoy (todo el inventario)` (default), `Ayer`, `Hace 7 días`, `Fin mes anterior`, `Fin año anterior`.
  - **Modo completo con precaución (`all_data=true`):** al elegir exportar toda la historia, atenuar/deshabilitar los inputs de fecha, mostrar alerta inline advirtiendo peso y tiempo de generación, y exigir confirmación explícita antes de iniciar el `fetch`.
  - **Resumen en vivo + inputs con ícono:** envolver cada `<input type="date">` en `.input-group` con ícono de calendario, validar rango (`started_at <= ends_at`) inline sin recargar página, y mostrar un bloque resumen actualizado en vivo indicando fechas y hojas incluidas en el Excel.
- **Modales ejecutivos pre-vuelo vs. prueba en vivo (acciones críticas/tributarias):**
  - Heredan la misma carcasa visual del modal estándar del proyecto: `.modal-header` blanca con `<span class="dt-code-tag">`, título legible, badge semántico de modo (ej. oficial vs prueba sin validez) y `.btn-close` oscuro (**evitar** headers oscuros con gradiente custom), `.modal-body.p-0 > .pdm-overlay` y `.modal-footer` con `.btn-secondary` + `.btn-primary` del tema.
  - Usar `.code-pill` / clases de badge semánticas en lugar de `<code>` crudo dentro de avisos y resultados para evitar el contraste magenta por defecto de Bootstrap.
  - Compartir un único generador de checklist pre-vuelo en JS (chips verde/rojo para unidades > 0, ubicaciones asignadas, completitud de kits, campos regulatorios y referencias) entre el modal de confirmación definitiva y el modal de vista previa de prueba.
  - Mostrar banner de alcance claro (emisión oficial irreversible vs. documento de prueba ejecutado dentro de un *savepoint* revertido antes de llamar a la API externa, sin validez legal ni mutación de stock), bloque de contexto comercial/operativo precargado en O(1), alerta bloqueante inline que deshabilite el botón de confirmación cuando falten requisitos obligatorios, y botón cruzado en el footer para saltar directamente a la vista previa de prueba (`hidden.bs.modal` one-shot antes de `.show()`).
- **Historial de estados (`Prefetch` obligatorio):** ordenar **descendente** (`-created_at`) para que `forloop.first` corresponda al estado actual (`.timeline-item--current`), con `select_related('status', 'created_by')` (ver [status-register.md](status-register.md)):

```python
class ItemModalView(PermissionRequiredMixin, DetailView):
    model = Item
    permission_required = ['ADM']
    template_name = '<app>/item/modal/detail.html'

    def get_queryset(self):
        return (
            super().get_queryset()
            .select_related('company', 'status')
            .prefetch_related(
                'items__product',
                Prefetch(
                    'status_registers',
                    queryset=ItemStatusRegister.objects
                    .select_related('status', 'created_by')
                    .order_by('-created_at'),
                ),
            )
        )
```
