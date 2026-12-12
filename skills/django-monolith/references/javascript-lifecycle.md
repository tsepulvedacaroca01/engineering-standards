# Ciclo de Vida JavaScript

## Registro global `MyApp` y estructura de archivos

Cada vista tiene una entrada en el registro global `MyApp`, cuya clave coincide exactamente con el nombre de la clase Python de la vista (`data-module="ItemListView"`).

```text
static/js/
    my-app.js              # Define únicamente: const MyApp = {};
    my-app/
        <model>.js         # Un archivo por modelo/CRUD registrado con Object.assign
    load-tables.js         # initializeTables() / destroyTables() / _startTableAutoReload()
    tooltips.js            # _initTooltips(container)
    loading-swal.js        # _showLoadingSwal(title, html)
    download-utils.js      # _triggerDownload(blob, filename) — utilidad global compartida
    select2-utils.js       # toSelect2Results(data, textFn)
    htmx-events/           # Ciclo de vida HTMX separado por responsabilidad
        csrf.js            # Inyecta X-CSRFToken en requests HTMX no-GET/HEAD
        loading.js         # SweetAlert "Cargando..." genérico + errores HTTP/red
        modal-stack.js     # Pila dinámica de modales (#modal-container + capas N)
        child-forms.js     # Animación fadeInDown + _initTooltips en #form-child
        fragments.js       # Catch-all: Swal.close() + re-init CKEditor
    custom.js              # Extensiones globales del proyecto
```

```javascript
// static/js/my-app.js
const MyApp = {};
```

```javascript
// static/js/my-app/item.js
function _itemFormInit(content) {
    content.on('submit', 'form', function (e) {
        e.preventDefault();
        const form = this;
        Swal.fire({
            icon: 'question',
            title: '¿Estás seguro?',
            html: 'Estás a punto de guardar los cambios.',
            showCancelButton: true,
            reverseButtons: true,
            confirmButtonText: 'Guardar',
            cancelButtonText: 'Cancelar',
        }).then(function (result) {
            if (result.isConfirmed) form.submit(); // POST nativo
        });
    });
}

function _itemFormDestroy(content) {
    content.off('submit', 'form');
    content.off('click', '.btn-remove-child');
}

Object.assign(MyApp, {
    'ItemListView': {
        init: function (content) {},
        destroy: function (content) {},
    },
    'ItemCreateView': {
        init: _itemFormInit,
        destroy: _itemFormDestroy,
    },
    'ItemUpdateView': {
        init: _itemFormInit,
        destroy: _itemFormDestroy,
    },
});
```

### Orden de carga en `templates/admin.html`

1. Librerías base del tema (jQuery, Bootstrap 5, DataTables, Select2, SweetAlert2, Dropzone, CKEditor, HTMX).
2. `my-app.js` **siempre antes** que los módulos CRUD.
3. Módulos CRUD (`static/js/my-app/<model>.js`).
4. Utilidades compartidas: `load-tables.js`, `tooltips.js`, `loading-swal.js`, `download-utils.js`, `select2-utils.js`.
5. Archivos de `htmx-events/*.js` (independientes entre sí; cada uno se auto-filtra por `evt.detail.target.id`).
6. Bloque `{% block script %}` / `{% block extra_scripts %}` para librerías locales bajo demanda (ej. `moment.min.js`, Google Maps).
7. Arranque en `$(document).ready`: llama a `initializeTables($('#main-content'))` y `MyApp[moduleName]?.init($('#main-content'))`.

---

## Contrato `init(content)` / `destroy(content)` y delegación

- `init(content)` recibe el wrapper jQuery de `#main-content`. Se ejecuta en `$(document).ready` (en cada full page load) y tras el swap de fragmentos internos que reinicializan un módulo.
- `destroy(content)` limpia todos los listeners registrados en `init` (se mantiene siempre por convención y es crítico cuando un fragmento interno se re-renderiza vía HTMX).

### Regla de delegación sobre `content`

Nunca hacer binding directo sobre nodos que pueden ser reemplazados por HTMX o redibujados por DataTables. Delegar siempre sobre `content` (`#main-content`) y acotar las búsquedas con `content.find(...)`:

```javascript
// ❌ Incorrecto — se pierde al reemplazar el fragmento o redibujar la tabla
$('.btn-action').on('click', handler);

// ✅ Correcto — delegado sobre el contenedor estable y búsquedas acotadas
function _moduleInit(content) {
    content.on('click', '.btn-action', function () {
        const lastRow = content.find('div.form-child:last');
        // ...
    });
}
function _moduleDestroy(content) {
    content.off('click', '.btn-action');
}
```

---

## Ciclo de vida HTMX modular (`static/js/htmx-events/`)

En lugar de un único listener monolítico con múltiples `if/else`, separar por responsabilidad en `static/js/htmx-events/`. Cada archivo registra sus propios listeners en `document.body` y aplica `return` temprano por target:

```javascript
document.body.addEventListener('htmx:afterSwap', function (evt) {
    if (evt.detail.target.id !== 'form-child') return;
    // lógica específica del target
});
```

### Configuración obligatoria: `htmx.config.attributesToSettle = []`

Por defecto, HTMX restaura atributos (`class`, `style`) del servidor ~20 ms después de swapear elementos cuyo `id` ya existía en el DOM. En formularios re-renderizados con errores, esto revierte cambios hechos por JS en el init (bloques mostrados con `.show()` vuelven a `display: none`, textareas de CKEditor reaparecen). Desactivar el settle globalmente una sola vez:

```javascript
htmx.config.attributesToSettle = [];
```

### Tabla de responsabilidades

| Archivo | Evento(s) | Target | Comportamiento |
|---|---|---|---|
| `csrf.js` | `htmx:configRequest` | Cualquier no-GET/HEAD | Inyecta header `X-CSRFToken` desde cookie |
| `loading.js` | `htmx:beforeRequest` / `responseError` / `sendError` | Cualquiera fuera de `_HTMX_NO_SWAL` y sin `data-catalog-load-more` | Muestra SweetAlert "Cargando..." y reporta errores |
| `modal-stack.js` | `htmx:beforeSwap` / `afterSwap` | `#modal-container` | Cierra loading Swal, gestiona pila N capas, `initializeTables()`, `_initTooltips()`, `bootstrap.Modal.show()` |
| `child-forms.js` | `htmx:afterSwap` | `#form-child` | Cierra loading Swal, `_initTooltips()`, anima `fadeInDown` al último hijo |
| `<fragment>.js` | `htmx:beforeSwap` / `afterSwap` | `#<fragment-id>` | Re-init de módulo interno (ver regla abajo) |
| `fragments.js` | `htmx:afterSwap` | Resto (excluye `_HTMX_HANDLED_TARGETS`) | Catch-all: `Swal.close()` + re-init de CKEditor si aplica |

- `_HTMX_NO_SWAL`: `Set` de IDs de targets que gestionan su propio loading (skeletons, drawers). Para triggers repetidos sin ID único (ej. infinite scroll), comprobar un atributo `data-*` (`evt.detail.target.hasAttribute('data-catalog-load-more')`).
- **Caso híbrido (open genérico + close propio):** como `#modal-container` — NO agregar a `_HTMX_NO_SWAL`, SÍ agregar a `_HTMX_HANDLED_TARGETS` en `fragments.js`, y cerrar `Swal.close()` en su propio handler.

### Re-inicializar un módulo al swapear un fragmento interno

Si una vista refresca un fragmento interno (ej. `#checkout-content`) con widgets no delegables (Select2, tooltips), crear un handler dedicado que llame **`destroy` en `htmx:beforeSwap`** e **`init` en `htmx:afterSwap`** — pasando siempre `#main-content` como `content`:

```javascript
document.body.addEventListener('htmx:beforeSwap', function (evt) {
    if (evt.detail.target.id !== 'checkout-content') return;
    MyApp.CartCheckoutView?.destroy($('#main-content'));
});

document.body.addEventListener('htmx:afterSwap', function (evt) {
    if (evt.detail.target.id !== 'checkout-content') return;
    MyApp.CartCheckoutView?.init($('#main-content'));
});
```

> Nunca ejecutar `destroy()` en `afterSwap`: el DOM viejo ya fue reemplazado y las instancias previas quedarían huérfanas.

---

## Animación al eliminar child forms (regla estricta)

**Prohibido usar `animated fadeOutRight` de `animate.css`** (desplaza `2000px` y causa saltos de layout / scrollbar horizontal). Usar **siempre** la clase propia `.htmx-remove-child` (`40px`, definida en `modules/utilities.css`) encadenada con `slideUp(200)` para colapsar la altura suavemente antes de remover del DOM:

```javascript
content.on('click', '.btn-remove-child', function () {
    if (content.find('div.form-child').length <= 1) {
        Swal.fire({
            icon: 'warning',
            title: 'No se puede eliminar',
            html: 'Debe haber al menos un registro.',
            confirmButtonText: 'Aceptar',
        });
        return;
    }

    const child = $(this).closest('div.form-child');
    child.addClass('htmx-remove-child');
    child.one('animationend', function () {
        child.slideUp(200, function () {
            child.remove();
        });
    });
});
```

- **Exclusión de animaciones genéricas y alineación:** si un bloque de child forms implementa animaciones CSS propias (`wof-ref-entering` / `wof-row-leaving`), excluir explícitamente su selector de las animaciones genéricas en `htmx-events.js` y fijar la altura de botones/iconos inline en filas al mismo alto del input (`40px`, `margin-top: 0`) para evitar desalineaciones visuales.

---

## Guardas globales DataTables y AutoNumeric v4

1. **Nunca envolver `$.fn.dataTable` como objeto jQuery:** escribir `$($.fn.dataTable)` en DOM ready provoca `TypeError: this.each is not a function` porque `$.fn.dataTable` es el constructor de plugin, no un elemento DOM ni selector. Para escuchar redibujados globales usar siempre `$(document).on('draw.dt', ...)` comprobando `$.fn.DataTable?.isDataTable(...)`.
2. **Guardas en cargadores compartidos de tablas:** funciones globales como `initializeTables()` y `destroyTables()` (invocadas por `htmx-events.js` en todo swap de modal) deben verificar `if (!$.fn?.DataTable || typeof AjaxDatatableViewUtils === 'undefined') return;` para no fallar en formularios sin tabla; inversamente, todo formulario que abra un modal con DataTable embebido debe mantener `jquery.dataTables.min.js` y `ajax_datatable/js/utils.js` cargados en sus bloques `css`/`script`.
3. **AutoNumeric v4 sin ruido en consola:** incluir `showWarnings: false` dentro de `autoNumericSettings` cuando la configuración usa `allowDecimalPadding: false` o overrides puntuales por atributo `data-decimal-places`, preservando la precisión global por defecto.

---

## Tooltips Bootstrap

Inicializar **siempre** con `trigger: 'hover'` (el default `'hover focus'` deja el tooltip pegado tras hacer clic). Nunca usar `getOrCreateInstance` (conserva configuraciones viejas); siempre destruir e instanciar de nuevo mediante `_initTooltips(container)` (`static/js/tooltips.js`):

```javascript
function _initTooltips(container) {
    container.find('[data-bs-toggle="tooltip"]').each(function () {
        const instance = bootstrap.Tooltip.getInstance(this);
        if (instance) instance.dispose();
        new bootstrap.Tooltip(this, { trigger: 'hover' });
    });
}
```

Llamar a `_initTooltips` tras carga inicial, en `drawCallback` de DataTables, y en cada `htmx:afterSwap` que inyecte botones con tooltip (modales, child forms, drawers).

---

## Eventos Bootstrap no delegables en jQuery

Los eventos de modal (`show.bs.modal`, `shown.bs.modal`, `hide.bs.modal`, `hidden.bs.modal`) se disparan sobre el elemento `.modal` y no burbujean hasta `#main-content`. Registrarlos con `addEventListener` guardando la referencia en `this` para limpiar en `destroy()`:

```javascript
Object.assign(MyApp, {
    'ItemListView': {
        _modalShowHandler: null,

        init: function (content) {
            const self = this;
            const modalEl = document.getElementById('export-modal');

            self._modalShowHandler = function () {
                const today = new Date().toISOString().slice(0, 10);
                content.find('#download_ended_at').val(today);
            };
            modalEl?.addEventListener('show.bs.modal', self._modalShowHandler);
        },

        destroy: function (content) {
            const modalEl = document.getElementById('export-modal');
            modalEl?.removeEventListener('show.bs.modal', this._modalShowHandler);
        },
    },
});
```

Para listeners de un solo uso (ej. limpiar recursos al cerrar un modal HTMX), pasar `{ once: true }` como tercer argumento.

---

## Utilidades globales compartidas

### 1. SweetAlert de carga en `fetch()` manual (`static/js/loading-swal.js`)

Los `fetch()` manuales no disparan `htmx:beforeRequest`. Todo `fetch()` iniciado tras una acción del usuario que pueda tardar perceptiblemente debe mostrar y cerrar el indicador con el helper global `_showLoadingSwal`:

```javascript
// static/js/loading-swal.js
function _showLoadingSwal(title, html) {
    Swal.fire({
        title: title,
        html: html || undefined,
        allowOutsideClick: false,
        showConfirmButton: false,
        didOpen: function () { Swal.showLoading(); },
    });
}
```

```javascript
_showLoadingSwal('Procesando solicitud...');

fetch('/api/v1/<app>/<resources>/' + pk + '/action/', {
    method: 'POST',
    headers: { 'X-CSRFToken': _getCsrfToken() },
})
    .then(function (r) {
        return r.json().then(function (data) {
            if (!r.ok) throw new Error(data.detail || 'Error del servidor');
            return data;
        });
    })
    .then(function () {
        Swal.close();
        Swal.fire({ icon: 'success', title: 'Listo', timer: 1800, showConfirmButton: false });
    })
    .catch(function (err) {
        Swal.close();
        Swal.fire({ icon: 'error', title: 'Error', text: err.message || 'Ocurrió un error inesperado.' });
    });
```

### 2. Descarga de archivos (`static/js/download-utils.js`)

`_triggerDownload` vive **una sola vez** en `static/js/download-utils.js` (cargado globalmente en `admin.html`). **Nunca redeclararla** en módulos `my-app/<model>.js` ni en scripts inline de modales o reportes:

```javascript
// static/js/download-utils.js
function _triggerDownload(blob, filename) {
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = url;
    link.download = filename;
    document.body.appendChild(link);
    link.click();
    link.remove();
    URL.revokeObjectURL(url);
}
```

### 3. Lectura de CSRF

Leer la cookie directamente sin librerías externas:

```javascript
function _getCsrfToken() {
    const match = document.cookie.match(/csrftoken=([^;]+)/);
    return match ? match[1] : '';
}
```

### 4. Tooltips en `container: 'body'`, `json_script` y refrescos HTMX serializados

- **Tooltips (`loadToolTips` / `_initTooltips`):** inicializar siempre con `container: 'body'`, `boundary: document.body` y `preventOverflow` (`padding: 10`), ocultando/eliminando tooltips huérfanos en scroll de contenedores, `htmx:beforeRequest` y `hide.bs.modal` (además del `white-space: normal` en CSS).
- **Datos desde template a JS (`json_script`):** prohibido inyectar JSON en `<script>` inline con `|safe`; usar `{{ data|json_script:"dom-id" }}` y `JSON.parse(document.getElementById('dom-id').textContent)`.
- **Drawers / listados HTMX con refrescos frecuentes (carrito, badges):** usar un contador monótono (`++_refreshSeq`) para descartar respuestas fuera de orden, preservar `scrollTop` del contenedor antes del swap y actualizar badges/controles hermanos in-place sin recargar grillas completas.

---

## Inputs de fecha y `moment.js` (NO global)

- Usar siempre `<input type="date">` nativo del navegador (formato `YYYY-MM-DD`, compatible directamente con Django y DRF). No instalar datepickers externos (`flatpickr`, `bootstrap-datepicker`).
- **`moment.js` NO se carga globalmente en `admin.html`.** Para tareas simples usar JS nativo (`new Date().toISOString().slice(0, 10)`, `Intl.DateTimeFormat('es-CL')`).
- Si una vista concreta necesita `moment.js` para manipulaciones o formatos complejos, cargarlo **localmente** en su template:

```html
{% block script %}
    <script src="{% static 'vendor/moment/moment.min.js' %}"></script>
    <script>/* lógica local */</script>
{% endblock %}
```

---

## CKEditor 4 (`django-ckeditor`)

En contenido dinámico el widget no se auto-inicializa.

1. **Carga global:** `<script src="{% static 'ckeditor/ckeditor/ckeditor.js' %}"></script>` en `admin.html` antes de los módulos CRUD.
2. **CSS en `modules/base.css`:** `.django-ckeditor-widget { display: block !important; }` y `.django-ckeditor-widget textarea { display: none !important; }`.
3. **Páginas completas (`create`/`update`):** inicializar en `my-app/<model>.js` → `init(content)` (nunca con `<script>` inline en `complete.html`, porque corre antes de cargar `ckeditor.js`).
4. **Modales / parciales HTMX:** inicializar con `<script>` inline al final del partial y destruir instancias en `htmx:beforeSwap` registrado en el **template contenedor del modal** (GET), antes de que HTMX elimine los nodos del DOM:

```javascript
// En el template contenedor del modal (respuesta GET)
(function () {
    function beforeSwapHandler(evt) {
        if (evt.detail.target && evt.detail.target.id === 'modal-x-form') {
            for (const name in CKEDITOR.instances) {
                CKEDITOR.instances[name].destroy();
            }
        }
    }
    document.addEventListener('htmx:beforeSwap', beforeSwapHandler);
    document.getElementById('htmx-modal')?.addEventListener('hide.bs.modal', function () {
        document.removeEventListener('htmx:beforeSwap', beforeSwapHandler);
    }, { once: true });
})();
```
