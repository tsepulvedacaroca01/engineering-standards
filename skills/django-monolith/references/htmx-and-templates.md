# Arquitectura HTMX y Convenciones de Templates

## Principio general

El monolito usa navegación tradicional de Django (full page load) para moverse entre páginas. HTMX se reserva **exclusivamente** para actualizaciones parciales dentro de la página actual (modales, child forms inline, fragmentos de búsqueda/filtro e infinite scroll).

| Acción | Mecanismo |
|---|---|
| Navegar entre páginas (sidebar, "Agregar", "Editar", "Volver") | `<a href="{% url '...' %}">` normal |
| Abrir un modal de detalle, listado o formulario | HTMX (`hx-get`, `hx-target="#modal-container"`, `hx-swap="innerHTML"`) |
| Agregar un child form inline | HTMX (`hx-get`, `hx-target="#form-child"`, `hx-swap="beforeend"`) |
| Submit de formulario create / update de página completa | POST nativo (`<form method="post">`) + `HttpResponseRedirect` |
| DataTable AJAX | `<table data-ajax-url="...">` (inicializado por `load-tables.js`) |
| Paginación de grilla de cards (catálogo) | Infinite scroll HTMX (`hx-trigger="revealed"`, `hx-swap="afterend"`) |

> **Regla estricta:** nunca usar `hx-get` + `hx-target="#main-content"` para navegación entre páginas. Reemplazar `#main-content` rompe el ciclo de vida natural de librerías pesadas (DataTables, CKEditor, Dropzone, Select2), obliga a destruir/reinicializar manualmente en cada cambio y genera bugs de doble inicialización.

### Flujos estándar

```text
Navegación entre páginas:
  Click en <a href> → full page load → complete.html (extiende admin.html)
  → $(document).ready → initializeTables() + MyApp[module].init(content)

Submit de formulario (página completa):
  <form method="post"> → confirmación SweetAlert → form.submit() (POST nativo)
  → Éxito: HttpResponseRedirect → full page load del listado
  → Error: Django renderiza complete.html con errores → $(document).ready reinicializa todo

Abrir modal:
  hx-get + hx-target="#modal-container" → loading Swal → swap parcial
  → initializeTables() si contiene tabla → bootstrap.Modal.show()

Agregar child form:
  hx-get + hx-target="#form-child" + hx-swap="beforeend"
  → htmx:afterSwap → animación fadeInDown + _initTooltips()
```

---

## `HtmxTemplateMixin` — cuándo usarlo y cuándo NO

Ubicación habitual: `main/utils/views/htmx.py`. Inyecta `htmx_view_name` (= `self.__class__.__name__`) en el contexto y alterna entre `template_name` y `htmx_template_name` cuando `request.htmx` es verdadero.

- **SÍ usar** en vistas que realmente atienden tanto carga completa como swaps parciales HTMX (ej. `ListView` con partial reutilizable o catálogos con filtrado HTMX).
- **PROHIBIDO en `CreateView` y `UpdateView`:** estas vistas siempre se cargan como página completa vía `<a href>` y envían por POST nativo. Sus templates no tienen `partial.html`; definen `data-module="ItemCreateView"` explícitamente en `complete.html`.
- **No usar** en vistas de modal (siempre devuelven el template parcial del modal).

---

## Estructura de carpetas de templates

```text
<app>/templates/<model>/
    list/
        complete.html       # Página completa (extiende admin.html)
        partial.html        # Fragmento con card y table[data-ajax-url] (sin extends)
    create/
        complete.html       # Página completa con el formulario directo (sin partial.html)
        child_form.html     # Fragmento de formulario hijo para formsets (si aplica)
    update/
        complete.html       # Página completa con el formulario directo (sin partial.html)
    modal/
        detail.html         # Modal de detalle (extiende partials/modal_base.html)
        create.html         # Modal con formulario — respuesta GET (extiende modal_base.html)
        form.html           # Partial puro del formulario — respuesta POST con errores
```

> Siempre usar `.pk` (nunca `.id`) al construir URLs en templates: `{% url 'app_item_update' object.pk %}`.

---

## `complete.html` y bloques de `admin.html`

`templates/admin.html` define el contenedor `#main-content` (sin `hx-history-elt`, el historial del navegador funciona nativamente) y expone los bloques estándar:

| Bloque | Uso |
|---|---|
| `page_title` | Título de la pestaña del navegador |
| `breadcrumb` | Elementos `<li>` del breadcrumb (el layout ya provee el `<ol class="breadcrumb">`) |
| `css` / `extra_css` | Hojas de estilo locales de una vista puntual (solo excepciones) |
| `content` | Contenido principal dentro de `#main-content` |
| `script` / `extra_scripts` | Scripts locales opcionales (ej. Google Maps, `moment.min.js` cuando aplique) |

### Ejemplo `list/complete.html`

```html
{% extends 'admin.html' %}
{% load i18n %}

{% block page_title %}{% trans 'Elementos' %}{% endblock %}

{% block breadcrumb %}
    <li class="breadcrumb-item"><a href="javascript:void(0)">{% trans 'Módulo' %}</a></li>
    <li class="breadcrumb-item active"><a href="javascript:void(0)">{% trans 'Elementos' %}</a></li>
{% endblock %}

{% block content %}
    {% include '<app>/<model>/list/partial.html' %}
{% endblock %}
```

### Ejemplo `list/partial.html`

Reglas del partial:
1. Comienza siempre con `{% include 'partials/system_messages.html' %}`.
2. Su div raíz declara `data-module="{{ htmx_view_name }}"` (conecta con `MyApp`).
3. No lleva `{% extends %}`.

```html
{% include 'partials/system_messages.html' %}
{% load i18n %}

<div class="row" data-module="{{ htmx_view_name }}">
    <div class="col-xl-12">
        <div class="card">
            <div class="card-header d-flex justify-content-between align-items-center">
                <h4 class="card-title mb-0">{% trans 'Listado de elementos' %}</h4>
                <a href="{% url '<app>_<model>_create' %}" class="btn btn-sm btn-primary">
                    <i class="fa-solid fa-plus me-1"></i>{% trans 'Agregar' %}
                </a>
            </div>
            <div class="card-body">
                <div class="table-responsive">
                    <table
                        id="item-table"
                        data-ajax-url="{% url '<app>_<model>_list_ajax' %}"
                        class="display"
                        style="width:100%"
                    ></table>
                </div>
            </div>
        </div>
    </div>
</div>
```

### Ejemplo `create/complete.html` y `update/complete.html`

Sin `partial.html` ni `HtmxTemplateMixin`: el formulario vive directamente en `complete.html` con `data-module` explícito igual al nombre exacto de la clase vista:

```html
{% extends 'admin.html' %}
{% load i18n django_bootstrap5 %}

{% block page_title %}{% trans 'Crear elemento' %}{% endblock %}

{% block content %}
{% include 'partials/system_messages.html' %}
<div class="row" data-module="ItemCreateView">
    <div class="col-xl-8">
        <div class="card">
            <div class="card-body">
                <form action="" method="post" novalidate>
                    {% csrf_token %}
                    <!-- campos con django_bootstrap5 -->
                </form>
            </div>
        </div>
    </div>
</div>
{% endblock %}
```

---

## `child_form.html` (formsets inline con HTMX)

Fragmento reutilizable dentro de `{% for form in child_forms %}` y como respuesta de la vista `ItemChildFormView`:

```html
{% load i18n django_bootstrap5 %}
<div class="form-child">
    <div class="row align-items-center">
        <div class="col">
            {% bootstrap_field form.name addon_before='#' %}
        </div>
        <div class="col-auto">
            <button
                type="button"
                class="btn btn-danger btn-sm btn-remove-child"
                data-bs-toggle="tooltip"
                data-bs-placement="top"
                data-bs-title="{% trans 'Eliminar' %}"
            >
                <i class="fa-solid fa-trash"></i>
            </button>
        </div>
    </div>
    {# Ancla el formulario hijo a su instancia existente al editar #}
    {% if form.instance.pk %}
        <input type="hidden" name="{{ form.prefix }}-pk" value="{{ form.instance.pk }}">
    {% endif %}
</div>
```

- El contenedor padre lleva `id="form-child"` y el botón "Agregar" usa `hx-get` + `hx-target="#form-child"` + `hx-swap="beforeend"`.
- El campo oculto `{{ form.prefix }}-pk` permite que `UpdateView` mapee cada instancia existente por PK y detecte las eliminadas aunque el usuario remueva filas intermedias.

---

## Layout de formularios, orden de campos y proporciones

### Formulario con imagen (Dropzone)

Cuando el modelo incluye una imagen principal, ubicarla en una columna lateral derecha (`col-lg-4`) y los campos principales en `col-lg-8` (en pantallas menores a `lg` la imagen apila debajo automáticamente):

```html
<div class="row g-3">
    <div class="col-lg-8">
        <div class="row g-3">
            <div class="col-md-6">{% bootstrap_field form.name %}</div>
            <div class="col-md-6">{% bootstrap_field form.category %}</div>
            <div class="col-12">{% bootstrap_field form.description %}</div>
        </div>
    </div>
    <div class="col-lg-4">
        {% include 'partials/image_dropzone.html' with field=form.image %}
        {# En update agregar: current_image=object.image.url #}
    </div>
</div>
```

### Orden canónico y dimensionamiento

| Tipo de campo | Posición recomendada |
|---|---|
| Identificador primario (nombre, código) | Primero |
| Clasificación (categoría, tipo) | Segundo |
| Relaciones M2M | Ancho completo (`col-12`), al final de los campos simples |
| Descripción / `RichTextField` (CKEditor) | Último, ancho completo (`col-12`) |
| Imagen principal | Sidebar derecho (`col-lg-4`) |

| Criterio | Regla |
|---|---|
| 2–3 campos simples | Card `col-xl-6` o `col-xl-8` (evitar `col-xl-12` excesivamente ancho) |
| 4–6 campos o con sidebar de imagen | Card `col-xl-12` con grilla interna de 2 columnas |
| Peso semántico igual / desigual | `col-md-6 / col-md-6` o `col-md-7 / col-md-5` (`col-md-8 / col-md-4`) |
| Input de color con `{% bootstrap_field %}` | Mínimo `col-md-3` (en `col-md-2` se recorta el label) |

---

## Infinite scroll HTMX (grillas de cards)

Para catálogos en grilla de cards, el **último ítem** de cada página actúa como trigger HTMX (sin `<div>` sentinel extra) insertando los siguientes ítems como hermanos (`hx-swap="afterend"`) para no romper la grilla Bootstrap:

```html
<div class="col-xl-2 col-md-4 col-sm-6"
     {% if forloop.last and next_page_url %}
         hx-get="{{ next_page_url }}"
         hx-trigger="revealed"
         hx-swap="afterend"
         hx-indicator="#catalog-load-more-indicator"
         data-catalog-load-more
     {% endif %}>
    <!-- card del ítem -->
</div>
```

Reglas en la vista (`ListView` con `paginate_by`):
1. Armar `next_page_url` en `get_context_data()` clonando `self.request.GET.copy()` y fijando `page = page_obj.next_page_number()` (preserva todos los filtros activos); devolver `None` si no hay siguiente página.
2. Si `'page' in self.request.GET`, `get_template_names()` devuelve **solo** el fragmento de ítems (`_cards.html`), sin el wrapper ni contadores. Los filtros/búsqueda nunca envían `page` (siempre reinician en página 1).
3. El atributo `data-catalog-load-more` (no `id`, porque se repite por página) permite excluir el trigger del SweetAlert "Cargando..." genérico en `loading.js`.
4. Si el queryset ordena por un ranking o campo con empates, añadir siempre `'pk'` como tiebreaker determinístico en `order_by(...)` para evitar filas duplicadas u omitidas entre páginas `LIMIT/OFFSET`.

---

## Partials globales reutilizables

Ubicados en `templates/partials/`:

| Archivo | Propósito |
|---|---|
| `system_messages.html` | Alertas Bootstrap para `django.contrib.messages` |
| `header.html` | Barra superior (logo, búsqueda, perfil, notificaciones) |
| `sidebar.html` | Contenedor raíz del sidebar (incluye `sidebar/<app>.html`) |
| `sidebar/<app>.html` | Entradas del menú por módulo/app |
| `footer.html` | Pie de página |
| `modal_base.html` | Estructura base para todos los modales HTMX |
| `image_dropzone.html` | Widget reutilizable de Dropzone para imagen única |
