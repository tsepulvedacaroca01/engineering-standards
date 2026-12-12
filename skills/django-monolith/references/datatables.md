# Convención DataTables (`ajax_datatable`)

## Arquitectura y declaración en template

Las tablas no renderizan filas en HTML inicial — cargan sus datos vía AJAX. `load-tables.js` detecta automáticamente cualquier `table[data-ajax-url]` dentro de `#main-content` (en `$(document).ready`) y dentro de modales HTMX (`modal-stack.js`).

```html
<div class="table-responsive">
    <table
        id="item-table"
        data-ajax-url="{% url '<app>_<model>_list_ajax' %}"
        class="display"
        style="width:100%"
    ></table>
</div>
```

URL estándar bajo `ajax/`:

```python
urlpatterns = [
    path('', ItemListView.as_view(), name='<app>_<model>_list'),
    path('ajax/', ItemAjaxDatatableView.as_view(), name='<app>_<model>_list_ajax'),
]
```

---

## Vista base `AjaxDatatableView`

```python
from django.urls import reverse_lazy
from django.utils.translation import gettext_lazy as _
from django_general_utils.utils.ajax_datatable import AjaxDatatableView

from main.utils.search import search_queryset
from main.utils.views.permission import PermissionRequiredMixin


class ItemAjaxDatatableView(PermissionRequiredMixin, AjaxDatatableView):
    model = Item
    permission_required = ['ADM']  # validate_permission = True por defecto (deny-by-default)

    def filter_queryset_all_columns(self, search_value, queryset):
        return search_queryset(
            queryset,
            search_terms=search_value,
            trigram_fields=['name', 'description'],
            icontains_fields=['external_code'],
        )

    def get_column_defs(self, request):
        return [
            {'name': 'pk', 'title': 'Id', 'searchable': False, 'visible': False},
            {'name': 'id_as_code', 'title': _('Código'), 'searchable': False, 'orderable': True},
            {'name': 'created_at', 'title': _('Creado'), 'searchable': False},
            {'name': 'name', 'title': _('Nombre'), 'searchable': False},
            {'name': 'actions', 'title': _('Acciones'), 'searchable': False, 'orderable': False},
        ]

    def customize_row(self, row, obj):
        return row.update({
            'actions': self.render_actions_column(obj),
        })

    def render_actions_column(self, obj):
        return (
            f'{self.render_detail_action(obj)} '
            f'{self.render_edit_action(obj)}'
        )

    def render_edit_action(self, instance):
        url = reverse_lazy('<app>_<model>_update', kwargs={'pk': instance.pk})
        return f'''
            <a
                href="{url}"
                class="btn btn-warning btn-sm"
                data-bs-toggle="tooltip"
                data-bs-placement="top"
                data-bs-title="Editar"
            >
                <i class="fa-solid fa-fw fa-pencil"></i>
            </a>
        '''
```

### Reglas estructurales

- **Columnas estándar:** `pk` (`visible: False`), `id_as_code`, `created_at` y `actions`.
- **`actions` siempre última columna:** el CSS global de no-apilamiento de botones apunta a `td:last-child`.
- **Navegación desde acciones:** usar `<a href>` con `.pk` (nunca `.id` ni `hx-get` a `#main-content`). Usar `fa-fw` en todos los íconos de acción.
- **Búsqueda global:** sobreescribir `filter_queryset_all_columns` usando `search_queryset` (con `GinIndex(gin_trgm_ops)` en PostgreSQL) o `search_related_queryset` si cruza múltiples tablas relacionadas. **No** depender de `search_icontains_fields`/`search_trigram_fields` del motor V1 en tablas grandes (no aprovechan índices y causan scans completos).
- **Filtrar queryset inicial:** sobreescribir siempre `get_initial_queryset(self, request=None)`, nunca `get_queryset`.

---

## Prevención de N+1 y rendimiento

### 1. Desactivar `optimize_queryset` con relaciones

`AjaxDatatableView` aplica `only()` automáticamente según `get_column_defs()`. Al combinarlo con `select_related` o `foreign_field`, Django lanza `FieldError: Field X cannot be both deferred and traversed using select_related at the same time`. Desactivarlo siempre que haya FKs/M2M:

```python
def optimize_queryset(self, qs):
    return qs
```

### 2. `AutoEagerLoadingAjaxDatatableMixin`

Deriva `select_related` automáticamente desde `get_column_defs()`, pero tiene dos límites explícitos que se declaran manualmente:

```python
class OrderAjaxDatatableView(
    PermissionRequiredMixin,
    AutoEagerLoadingAjaxDatatableMixin,
    AjaxDatatableView,
):
    model = Order
    permission_required = ['ADM']
    # Relaciones usadas en customize_row cuya columna no declara foreign_field
    eager_loading_relations = ['company', 'status']
    # @queryable_property en modelos relacionados (convierte a Prefetch + select_properties)
    eager_loading_select_properties = {'created_by': ['full_name']}

    def optimize_queryset(self, qs):
        return qs
```

### 3. Saltarse `render_column` genérico en columnas sobreescritas

`ajax_datatable` ejecuta `getattr(obj, col)` para **todas** las columnas antes de llamar a `customize_row()`. Si una columna coincide con un campo FK real (o su `__str__` accede a una `@queryable_property`), dispara queries extra aunque `customize_row()` descarte el valor inmediatamente. Evitarlo:

```python
_CUSTOM_RENDERED_COLUMNS = {'user', 'warehouse', 'source'}

def render_column(self, row, column):
    if column in self._CUSTOM_RENDERED_COLUMNS:
        return None  # placeholder — customize_row siempre lo reemplaza
    return super().render_column(row, column)
```

### 4. Queries batch por página (`prepare_results` + `@cached_property`)

Para columnas virtuales que requieren agregaciones o consultas a tablas indirectas imposibles con `select_related`/`Prefetch`, recolectar los PKs de la página en `prepare_results` y resolverlos en una sola query con `@cached_property` (nunca `@lru_cache`):

```python
from django.utils.functional import cached_property


class SaleAjaxDatatableView(PermissionRequiredMixin, AjaxDatatableView):
    def prepare_results(self, request, qs):
        self._page_ids = [obj.pk for obj in qs]
        return super().prepare_results(request, qs)

    @cached_property
    def _documents_html_by_id(self):
        return get_documents_html_batch(self._page_ids)

    def render_documents_column(self, instance):
        return self._documents_html_by_id.get(instance.pk, '')
```

### 5. Columnas ManyToMany (`m2m_foreign_field`)

```python
from django.db.models import Prefetch


def get_initial_queryset(self, request=None):
    return (
        super().get_initial_queryset(request)
        .select_related('category')
        .prefetch_related(
            Prefetch(
                'companies',
                queryset=Company.objects.only('business_name').order_by('business_name'),
                to_attr='companies_list',  # ManyToManyColumn busca <rel>_list automáticamente
            )
        )
    )

def filter_queryset_by_column(self, column_name, search_value, qs):
    if column_name == 'companies':
        return qs.filter(companies__business_name=search_value).distinct()
    return super().filter_queryset_by_column(column_name, search_value, qs)

def render_companies_column(self, obj) -> str:
    companies = getattr(obj, 'companies_list', [])
    if not companies:
        return '<span class="text-muted">—</span>'
    badges = ''.join(
        f'<span class="badge bg-light text-dark border fw-normal">{c.business_name}</span>'
        for c in companies
    )
    return f'<div class="d-flex flex-wrap gap-1">{badges}</div>'
```

| Aspecto | `foreign_field` (FK) | `m2m_foreign_field` (M2M) |
|---|---|---|
| Carga eficiente | `select_related('field')` | `Prefetch('field', to_attr='field_list')` |
| `.distinct()` en filtro | No | Sí, solo dentro de `filter_queryset_by_column` |
| `orderable` | Opcional | Siempre `False` |
| `optimize_queryset` | `return qs` | `return qs` |

---

## Filtros de columna (`searchable: True`)

> **Regla JS crítica:** `choices: []` es **truthy** en JavaScript y renderiza un `<select>` vacío; `choices: None` renderiza un `<input type="text">`. Nunca usar `choices: items or None` si se requiere un `<select>`.

`lookup_field` recomendado: `''` (exact match) cuando hay `choices`; `'__iexact'` o `'__icontains'` para texto libre.

### Patrón 1 — Pocas opciones desde DB (con cache)

`get_column_defs()` se ejecuta en **cada request** (inicialización, paginación, búsqueda, orden). Si los choices requieren una query costosa, cachearlos con `cached_column_choices` (o un helper equivalente sobre `django.core.cache`):

```python
def get_column_defs(self, request):
    warehouse_choices = cached_column_choices(
        'ajax_dt_choices:inventory:item:warehouse',
        lambda: [[str(w.pk), w.name] for w in Warehouse.objects.order_by('name')],
    )
    return [
        # ...
        {
            'name': 'warehouse',
            'title': _('Bodega'),
            'foreign_field': 'warehouse__name',
            'choices': warehouse_choices,
            'lookup_field': '',
            'searchable': True,
            'orderable': False,
        },
    ]
```

`load-tables.js` (`initComplete`) convierte automáticamente cada `th > select` en Select2 con `allowClear: true` y `placeholder: 'Filtrar por...'`.

### Patrón 2 — Muchas opciones (Select2 AJAX)

Enviar `choices: []` en Python. Como `initCompleteV2` genera IDs con timestamp (`${col}_${ts}_filter`) y corre de forma asíncrona, esperar el evento `init.dt`, localizar el `<select>` por `data-index`, destruir la instancia plana y re-inicializar con `ajax`:

```javascript
Object.assign(MyApp, {
    'ItemListView': {
        init: function (content) {
            content.find('table[data-ajax-url]').one('init.dt', function () {
                const supplierSelect = content.find('th > select').filter(function () {
                    return $(this).data('index') === 4;
                });
                if (!supplierSelect.length) return;

                supplierSelect.select2('destroy');
                supplierSelect.select2({
                    language: 'es',
                    width: '100%',
                    allowClear: true,
                    placeholder: 'Filtrar por...',
                    ajax: {
                        url: '/api/v1/<app>/suppliers/',
                        dataType: 'json',
                        delay: 300,
                        data: function (params) {
                            return { search: params.term || '', page: params.page || 1 };
                        },
                        processResults: function (data) {
                            return toSelect2Results(data, function (item) { return item.name; });
                        },
                    },
                });
            });
        },
        destroy: function (content) {
            content.find('th > select').select2('destroy');
        },
    },
});
```

> Al migrar tablas legacy (`${col}_filter`) a `load-tables.js`, los selectores por ID fijo se rompen silenciosamente. Referenciar siempre por `data-index`.

### Patrón 3 — Filtro dependiente (cascada)

Para un filtro que recarga sus opciones según otro filtro (ej. Categoría → Subcategoría), enviar `choices: []` en la columna hija, escuchar `init.dt`, mantener el hijo `disabled` hasta seleccionar padre y reconstruir opciones en el `change` limpiando antes con `.val('').trigger('change')`.

### Patrón 4 — Filtro de fecha por mes-año (`MM-YYYY`)

Calcular únicamente combinaciones existentes en DB con `@cached_property` y validar el query param con regex antes de hacer `int()`:

```python
import re
from django.utils.functional import cached_property

MONTH_YEAR_RE = re.compile(r'^(0[1-9]|1[0-2])-\d{4}$')


class ItemAjaxDatatableView(PermissionRequiredMixin, AjaxDatatableView):
    @cached_property
    def _month_year_choices(self):
        return [
            [f'{month:02d}-{year}', f'{month:02d}-{year}']
            for month, year in Item.objects
            .exclude(created_at__isnull=True)
            .values_list('created_at__month', 'created_at__year')
            .order_by('-created_at__year', '-created_at__month')
            .distinct()
        ]

    def filter_queryset_by_column(self, column_name, search_value, qs):
        if column_name == 'created_at':
            if not MONTH_YEAR_RE.match(search_value or ''):
                return qs
            month, year = search_value.split('-')
            return qs.filter(created_at__month=int(month), created_at__year=int(year))
        return super().filter_queryset_by_column(column_name, search_value, qs)
```

---

## Columnas especiales: estado FK y fechas manuales

### Columna de estado FK

Usar nombre virtual distinto del campo (`status_name`), `foreign_field: 'status__name'`, `choices: [[s.name, s.name], ...]`, `select_related('status')`, `optimize_queryset` desactivado, y color inline desde el modelo (nunca `bg-warning`/`bg-success` hardcodeados):

```python
if obj.status:
    status_html = (
        f'<span class="badge text-white" style="background:{obj.status.color};">'
        f'{obj.status.name}</span>'
    )
else:
    status_html = '<span class="text-muted">—</span>'
```

### Formateo manual de `DateTimeField`

Si `customize_row` formatea manualmente un `DateTimeField` (con `USE_TZ = True`), convertir primero con `timezone.localtime()` para no imprimir hora UTC:

```python
from django.utils import timezone

'last_synced_at': (
    timezone.localtime(obj.last_synced_at).strftime('%d/%m/%Y %H:%M')
    if obj.last_synced_at else '—'
),
```

---

## Tarjetas KPI sincronizadas con los filtros de la tabla

Cuando las tarjetas KPI superiores deben reflejar los filtros y búsqueda activos de la DataTable, crear una subclase de la `AjaxDatatableView` del modelo que reutilice el mismo pipeline de filtrado (`read_parameters` + `prepare_queryset`) y sobreescriba solo `get()`:

```python
class ItemKpiAjaxView(ItemAjaxDatatableView):
    def get(self, request, *args, **kwargs):
        if not request.accepts('application/json'):
            return HttpResponseBadRequest()

        params = self.read_parameters(request.REQUEST)
        qs = self.prepare_queryset(params, self.get_initial_queryset(request))
        totals = dict(qs.values_list('category').annotate(total=Sum('amount')))
        return JsonResponse({k: totals.get(k) or 0 for k in CATEGORIES})
```

En JS, escuchar `xhr.dt` y reenviar exactamente `table.ajax.params()`:

```javascript
table.on('xhr.dt', function () {
    $.ajax({
        type: 'POST',
        url: kpisUrl,
        data: table.DataTable().ajax.params(),
        dataType: 'json',
        headers: { 'X-CSRFToken': _getCsrfToken() },
    }).done(function (data) {
        content.find('#kpi-total').text(data.total);
    });
});
```

---

## Activos/inactivos, toggle y acciones agrupadas (`"⋮"`)

### Filtro `?filter=inactive`

- `ListView` expone `ctx['show_inactive'] = self.request.GET.get('filter') == 'inactive'`.
- `AjaxDatatableView.get_initial_queryset()` filtra `is_active=False` si `?filter=inactive`, si no `is_active=True`.
- El template propaga el query param en `data-ajax-url`.

> **Filtros mutables iniciales (`?status=...` desde el sidebar/KPs):** no fijar parámetros mutables como `?status=EAP` en `data-ajax-url` si `filter_queryset` los aplica incondicionalmente en cada petición AJAX (bloquea cambiar de KPI pill o "Limpiar filtros"). Pasar `data-initial-status` en el root, aplicar `api.column('status:name').search(initialStatus).draw()` en `initComplete` y limpiar `?status=` vía `window.history.replaceState` al cambiar/limpiar filtros.

> **Extracción de texto de código en JS (`_plainCode`):** cuando la columna código agrupa `.dt-code-tag` junto a badges secundarios (ej. chip `OC`), leer `container.find('.dt-code-tag').first().text().trim()` en vez de `$(html).text().trim()` para no contaminar confirmaciones ni endpoints.

### Toggle activo/inactivo

- Si el modelo tiene estados protegidos (`is_system=True`), validar en el servidor antes de desactivar devolviendo HTTP 400 y renderizar el botón `<button disabled>` con tooltip explicativo.
- Después de cualquier acción AJAX, recargar preservando página y filtros: `table.DataTable().ajax.reload(null, false)`.
- Fix global en `modules/base.css`: `button.btn-sm { font-size: 12px; }` para igualar el tamaño de `<button>` y `<a>`.

### Menú dropdown `"⋮"` para 4+ acciones y columna Código unificada

Cuando una fila supera 3 botones de acción, dejar 1–2 acciones primarias visibles (ej. ficha y editar) y mover las secundarias a un dropdown Bootstrap con `.table-actions-dropdown` + `dropdown-menu-end`:

```python
def render_more_actions_menu(self, obj) -> str:
    return f'''
        <div class="dropdown d-inline-block table-actions-dropdown">
            <button
                type="button"
                class="btn btn-light btn-sm table-actions-toggle"
                data-bs-toggle="dropdown"
                data-bs-popper-config='{{"strategy":"fixed"}}'
                aria-expanded="false"
                aria-label="{_('Más acciones')}"
                data-tooltip-title="{_('Más acciones')}"
            >
                <i class="fa-solid fa-ellipsis-vertical fa-fw"></i>
            </button>
            <ul class="dropdown-menu dropdown-menu-end">
                <li>{self.render_copy_action(obj)}</li>
                <li>{self.render_pdf_action(obj)}</li>
            </ul>
        </div>
    '''
```

- **Hermano directo obligatorio (Bootstrap 5.3):** `<button data-bs-toggle="dropdown">` debe preceder directamente a `<ul class="dropdown-menu">`; nunca envolver el botón en un `<span>` (rompe `SelectorEngine.next()`).
- **Popper `strategy: "fixed"`:** usar `data-bs-popper-config='{"strategy":"fixed"}'` para que el menú no quede recortado dentro de `.table-responsive`. No aplicar `transform` ni `display: block` cerrado por CSS (ver [css-and-theming.md](css-and-theming.md)).
- **Tooltip + cierre global con animación (`fade-in`/`fade-out`):** no combinar dos `data-bs-toggle` en el mismo botón — inicializar Tooltip vía `data-tooltip-title` y ocultar en `show.bs.dropdown`. Aplicar globalmente en `.dropdown-menu` la animación `fade-in`/`fade-out` por `opacity` (ver [css-and-theming.md](css-and-theming.md)), garantizando el cierre en fase captura al hacer clic en cualquier `.dropdown-item` (respetando `data-bs-auto-close="outside"` / `"false"` en selectores de columnas), al hacer clic fuera (aunque otro widget use `stopPropagation()`) o al presionar `Escape`.
- **Botón `Exportar` homologado en cabecera:** cuando un listado tiene 1 descarga Excel, usar `<button type="button" class="btn btn-sm btn-outline-success">` con ícono `fa-file-excel me-1` y etiqueta `Exportar`; cuando ofrece 2 o más reportes Excel, agruparlos bajo un único dropdown `Exportar ▾` (`.header-export-dropdown`, `btn-outline-success dropdown-toggle`) con ítems que incluyan ícono, título y subtítulo descriptivo, enlazando acciones con parámetros a modales HTMX y reportes directos al cliente `downloadExcelWithAlert()`.
- **Contadores clicables en columnas (`.dt-count-chip` / `.dt-count-pill`):** en columnas numéricas o relacionales que abren una tabla filtrada o detalle asociado (p. ej. cantidad de productos por marca/familia/ubicación), renderizar un `<button type="button" class="dt-count-chip ...">` con `hx-get` hacia un modal HTMX paginado (`AjaxDatatableView` filtrado) o tabla interna, procesando `htmx.process(container)` al apilar capas en `htmx:beforeSwap`.
- **Columna `actions` fija a la derecha (`position: sticky`):** etiquetar la columna `actions` con `className: 'dt-actions-col'` (y propagarlo a `thead tr.datatable-column-filter-row th:last-child` si aplica) con fondo opaco `!important` para que sea visible en pantallas estrechas; al abrir `"⋮"`, agregar `.dt-actions-col--open` (`z-index: 25`) en su `<td>` para que otras filas sticky no tapen el menú.
- Cada ítem dentro del menú usa `class="dropdown-item"` con texto visible + ícono `fa-fw`.
- **Columna Código homologada + modal al clic:** unificar visualmente los códigos mediante `.dt-code-tag` y un helper central (`render_code_tag(code, hx_get=..., modal_class=..., pk=..., tooltip=...)`) que emita `<button type="button" class="dt-code-tag dt-code-tag--clickable">` con tooltip cuando la entidad tenga modal de detalle autorizado, o `<span class="dt-code-tag">` en caso contrario.
- **Paginación sin saltos de línea ni desplazamiento vertical:** si el tema CSS fija un ancho estrecho (ej. `width: 24px`) en `.dataTables_paginate .paginate_button`, sobrescribir globalmente con `display: inline-flex; align-items: center; justify-content: center; width: auto !important; min-width: 28px; padding: 0 0.45rem !important; white-space: nowrap; font-variant-numeric: tabular-nums;` y `align-items: center` en `.dataTables_paginate > span` y `.ellipsis` para que páginas de 3–4+ dígitos no se partan ni suban respecto de los demás números.
- **Filtros de texto por columna (`<input>` sin `keyup` por tecla y soporte multi-token):** en `initComplete` / `initCompleteV2`, desactivar el listener `keyup` de `django-ajax-datatable` y aplicar solo en `Enter` (`keydown`) / `change` más limpieza inmediata al vaciar (`input`); cuando el filtro busca folios o códigos en relaciones 1:N/M2M (p. ej. columna `Documentos`), parsear múltiples valores separados por coma/espacio y filtrar mediante `Exists(Subquery)` para evitar multiplicación de filas (`fan-out`).
- **Diccionario DataTables centralizado (`window.DATATABLE_LANGUAGE_ES`):** definir el diccionario completo en el cargador base de tablas y reutilizarlo con spread en módulos custom, evitando duplicar cientos de líneas por vista.
- **Chips informativos vs. clicables:** nunca aplicar `cursor: pointer` ni animaciones `:hover`/`:active` a chips `<span>` de solo lectura; acotar la interactividad a `button.<clase>, a.<clase>` para evitar falsos affordances de clic.
- **Fila expandible server-side (`child row` HTMX lazy-load):** declarar `expand_row_url_name` en el `AjaxDatatableView` (inserta botón chevron `.dt-expand-btn` tras `id`) para cargar detalle enriquecido (`DetailView` + `.dt-expand-panel > .dt-expand-grid`) **solo bajo demanda** cuando el usuario expande una fila (`0` queries extra en el listado inicial), guardando el HTML en `tr.dataset.expandHtml` hasta el siguiente redibujado. Toda cascada JS entre `<select>` de filtro debe resolver índices por nombre (`api.column('<name>:name').index()`), nunca por posición numérica fija.

---

## Recarga automática (polling), scroll doble y `drawCallback`

### Polling consciente de visibilidad y overlays

Para listados cuyo estado cambia por terceros (órdenes, ventas, despachos), usar timers no solapados (`setTimeout`, ej. `120 s` por tabla en `WeakMap`) en vez de `setInterval` ciego:
- Omitir y diferir la recarga cuando `document.hidden` sea verdadero o exista un overlay activo (`.modal.show`, `.dropdown-menu.show`, `.swal2-container`), y reanudar al recuperar visibilidad o cerrar el overlay (`visibilitychange`, `hidden.bs.modal`, `hidden.bs.dropdown`).
- Verificar que la tabla siga montada en `document.body` antes de recargar.

### Scroll horizontal sincronizado (top + bottom) sin encogimiento

Al usar barras de scroll superior e inferior (`jquery.doubleScroll`):
- Montar el plugin sobre `.table-responsive` (no sobre `.dataTables_wrapper` interno) y garantizar que la barra superior quede inmediatamente antes de `.table-responsive` (debajo de `Buscar:`).
- Usar `ResizeObserver` único por tabla, limpiar `style="width: ...px"` residual de DataTables 1.10 y medir `selfEl.scrollWidth` directo (sin fijar anchos en píxeles en la barra superior).

### HTMX, formato numérico y tooltips en filas (`drawCallback` / `draw.dt`)

DataTables reemplaza el `<tbody>` fuera del ciclo de HTMX y Bootstrap. `load-tables.js` / `draw.dt` (y el callback al abrir una fila expandida) deben procesar siempre:

```javascript
drawCallback: function () {
    const tableJquery = $(this);
    const body = this.api().table().body();
    htmx.process(body);
    if (typeof toLocalNumberTexts === 'function') toLocalNumberTexts(tableJquery);
    loadToolTips(tableJquery);
},
```

- `loadToolTips(root)` debe hacer `dispose()` de instancias previas antes de recrear cada tooltip y registrar un único listener `click` para ocultarlo (evitando fugas de memoria y tooltips pegados).
