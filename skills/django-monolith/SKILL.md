---
name: django-monolith
description: Estándares y patrones de arquitectura para aplicaciones monolíticas Django con templates server-rendered, Bootstrap 5, HTMX para fragmentos parciales, AjaxDatatableView, Select2 AJAX, modales apilables, Dropzone, CKEditor, status registers, Google Maps, tours guiados con driver.js, reportes jerárquicos y sistema de permisos por códigos. Usar al construir, refactorizar o revisar vistas, formularios, templates, JavaScript modular o CSS en monolitos Django.
---

# Django Monolith — Estándares y Patrones

Guía unificada de arquitectura para aplicaciones monolíticas Django renderizadas en servidor (Bootstrap 5 + jQuery + HTMX parcial + `ajax_datatable` + DRF auxiliar).

> **Idioma y nomenclatura:** toda la documentación, comentarios, docstrings y textos visibles al usuario se escriben en **español**; todos los identificadores de código (clases, funciones, variables, campos, rutas de módulo) se escriben en **inglés**.
>
> **Independencia de tema:** estos patrones son agnósticos al tema visual Bootstrap 5 (Cuba, W3crm/Dexignzone, Mofi, etc.). Cada proyecto debe declarar su tema concreto, rutas CSS/JS de vendor y clases específicas de layout en su propio `AGENTS.md`.

---

## Principios arquitectónicos no negociables

1. **Navegación full-page vs. HTMX estrictamente parcial:** toda navegación entre páginas (sidebar, "Agregar", "Editar", "Volver") usa `<a href>` normal y todo create/update usa POST nativo + `HttpResponseRedirect`. HTMX se reserva exclusivamente para **modales**, **child forms inline**, **fragmentos parciales** e **infinite scroll**. **Nunca** usar `hx-get` con `hx-target="#main-content"` para navegar páginas.
2. **Prohibido `HtmxTemplateMixin` en `CreateView` / `UpdateView`:** las vistas de creación y edición siempre sirven `complete.html` directamente con `data-module="<ViewClassName>"` explícito. `HtmxTemplateMixin` solo se usa en vistas que realmente devuelven parciales HTMX (ej. listados o catálogos con fragmentos).
3. **Permisos deny-by-default:** `PermissionRequiredMixin` tiene `validate_permission = True` por defecto y siempre va primero en el MRO. Toda vista declara `permission_required = [...]`; usar `validate_permission = False` únicamente cuando la vista es intencionalmente abierta a cualquier usuario autenticado.
4. **Caché intra-request solo con `@cached_property`:** **prohibido** usar `@lru_cache` en métodos de vistas o instancias (retiene referencias a `self` y provoca fugas o estado inesperado) y evitar caches ad-hoc con `hasattr`. Usar siempre `@cached_property`.
5. **Siempre `.pk`, nunca `.id`:** usar `.pk` de forma uniforme en URLs (`<uuid:pk>`), vistas, templates, atributos `data-pk` y botones de acción/PDF.
6. **Eliminación de child forms sin overflow:** **prohibido** usar `fadeOutRight` de `animate.css` (traslada `2000px` y provoca desbordamiento horizontal). Usar siempre `.htmx-remove-child` (`40px`) seguido de `slideUp(200)` antes de `.remove()`.
7. **`moment.js` NO es global:** preferir `<input type="date">` nativo del navegador; cargar `moment.min.js` localmente en `{% block script %}` solo en los templates que realmente lo necesiten.
8. **Dropzone múltiple con contenedor vacío:** declarar `<div class="dz-zone dz-zone--multi"></div>` vacío y definir el mensaje en `dictDefaultMessage` desde JS — nunca poner un div hijo `.dz-zone__message` dentro del contenedor (intercepta clics).
9. **Utilidad compartida de descarga:** `_triggerDownload` vive una sola vez en `static/js/download-utils.js` (cargado globalmente) — nunca redeclararla dentro de módulos individuales.
10. **FK y M2M siempre con Select2 AJAX:** ningún `ModelForm` renderiza un `<select>` estático con el queryset completo en memoria; todo Select2 AJAX debe reenviar `page: params.page || 1`.
11. **Descarga híbrida selectiva a Go:** el monolito HTMX + Gunicorn WSGI se mantiene en Django. Si una exportación masiva (`>50–100k` filas), proxy I/O lento o job histórico llega a saturar workers síncronos de Gunicorn o la memoria del job, evaluar extraer únicamente ese worker/sidecar a Go activando `django-go-hybrid`.

---

## Tabla de referencias

Consultar la referencia específica antes de implementar o modificar cualquier componente:

| Tema | Referencia | Cuándo leer |
|---|---|---|
| HTMX y templates | [htmx-and-templates.md](references/htmx-and-templates.md) | Estructura de carpetas, `complete.html` vs `partial.html`, `child_form.html`, layouts de formularios, infinite scroll HTMX |
| Ciclo de vida JS | [javascript-lifecycle.md](references/javascript-lifecycle.md) | Registro `MyApp`, `htmx-events/` modular, delegación sobre `content`, tooltips `hover`, `_showLoadingSwal`, `_triggerDownload`, `moment.js` local, CKEditor |
| DataTables AJAX | [datatables.md](references/datatables.md) | `AjaxDatatableView`, `search_queryset`, prevención N+1 (`render_column`, `prepare_results`, `AutoEagerLoadingAjaxDatatableMixin`), M2M, filtros de columna, KPIs sincronizados, polling, dropdown `"⋮"` |
| Vistas, Forms y CRUD | [views-forms-crud.md](references/views-forms-crud.md) | MRO de mixins, `CreateView`/`UpdateView` con child forms, `rsplit('-', 1)`, Dropzone simple/múltiple, validación de signals, `@cached_property`, checklist de módulo CRUD nuevo |
| Modales Bootstrap + HTMX | [modals.md](references/modals.md) | `#modal-container`, stacking N capas, confirmación `htmx:confirm`, modales con DataTable, modales con formulario (estándar e incremental con `HX-Trigger`), detalle enriquecido, badges inline |
| CSS, marca y estáticos | [css-and-theming.md](references/css-and-theming.md) | `custom-style.css` + `modules/`, sistema de variables de marca en 3 niveles (`--brand-*`), overrides de tema/Bootstrap/widgets, animaciones HTMX, limpieza y verificación de `static/` |
| Select2 | [select2.md](references/select2.md) | Patrón de queryset en `ModelForm`, paginación `page`, `toSelect2Results`, re-render en modales/fragmentos (4 pasos anti-duplicado), Select2 en SweetAlert, selects en cascada |
| Sidebar | [sidebar.md](references/sidebar.md) | Arquitectura 2 capas (riel + panel), detección de ruta activa, arranque sin parpadeo (`sidebar-booting`), hover-flyout, `pointer-events`, responsive y notas por tema (Mofi / W3crm / Cuba) |
| Registro de estados | [status-register.md](references/status-register.md) | Variantes FK y CharField, `_status_change_observation`, timeline con `Prefetch` `-created_at`, `TYPE_FLOW`, acción `change_status`, SweetAlert con motivo en `Cancelado`, `current_type_status` |
| Google Maps | [google-maps.md](references/google-maps.md) | Carga local en `extra_scripts`, Places Autocomplete (`country: 'cl'`), mapa multi-marcador + `htmx.ajax()` a modal, botón "Ir al mapa" desde DataTable |
| Tours guiados (`driver.js`) | [driver-tours.md](references/driver-tours.md) | Registro paralelo `DriverTours`, keys `<app_label>.<ViewClassName>`, `UserTourProgress`, `USER_TOUR_PROGRESS`, reglas de selectores y mantenimiento |
| Reportes jerárquicos | [hierarchical-reports.md](references/hierarchical-reports.md) | Árboles drill-down AJAX, variante pivoteada 1 nivel, variante comparada, freeze panes estilo Excel, z-index en dos carriles, exportación Excel sincronizada |
| Permisos monolito | [permissions-monolith.md](references/permissions-monolith.md) | `ChoiceArrayField`, `PermissionRequiredMixin` (deny-by-default), `permission_is_in`, `HasPermissionCode`, seguridad a nivel de fila y playbook para nuevos códigos |
