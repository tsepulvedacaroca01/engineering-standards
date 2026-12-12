# CSS, Marca Visual y Limpieza de Estáticos

> **Agnóstico al tema:** esta guía aplica a cualquier tema Bootstrap 5 (Cuba, W3crm/Dexignzone, Mofi, etc.). Cada proyecto debe documentar en su `AGENTS.md` qué tema usa, la ruta del CSS compilado del tema y las variables/selectores vendor específicos. **Nunca editar** los archivos compilados del tema (`style.css`) ni `static/vendor/`.

---

## Estructura de archivos CSS

```text
static/css/
    custom-style.css         # Punto de entrada: SOLO @import, nunca reglas directas
    modules/
        brand.css            # 1º — Única fuente de verdad de colores y tipografía (--brand-*)
        base.css             # 2º — Overrides globales de Bootstrap, tema y widgets terceros
        utilities.css        # 3º — Clases de utilidad y animaciones del ciclo de vida HTMX
        <module>.css         # Un archivo por módulo con prefijo corto propio (ej. sl-, csd-)
    style.css                # CSS compilado del tema (NO modificar)
static/vendor/               # Assets de terceros (NO modificar)
```

`templates/admin.html` importa únicamente `custom-style.css` (que a su vez importa `modules/*` en orden). Al crear un módulo CSS nuevo, agregar su `@import url("modules/<module>.css");` y documentar su prefijo en la cabecera de `custom-style.css`.

---

## Sistema de marca visual en 3 niveles (`modules/brand.css`)

`brand.css` se carga **primero** para redefinir variables sin tocar el tema. Nunca hardcodear un hex de marca fuera de `brand.css`.

1. **Nivel 1 — Paleta cruda de marca (`--brand-*`):** nombres semánticos estables, desacoplados de cualquier framework (`--brand-primary`, `--brand-primary-shade`, `--brand-success`, `--brand-success-tint-20`, `--brand-danger`, etc.).
2. **Nivel 2 — Variables del tema:** `--primary`, `--secondary`, `--theme-default`, `--sidebar-bg`, `--nav-headbg`, `--headerbg`, `--font-family-base`, `--font-family-title`, apuntando a `--brand-*`.
3. **Nivel 3 — Variables estándar de Bootstrap 5.3:** `--bs-primary`, `--bs-success`, `--bs-danger-rgb`, `--bs-body-font-family`, etc., apuntando a `--brand-*`.

> Redefinir en los 3 niveles no es redundancia: el tema, Bootstrap puro y los módulos propios leen variables distintas para el mismo color.

### Trampas frecuentes de temas compilados desde SCSS

- **Hex hardcodeados en botones/badges:** muchos temas compilan `.btn-success`, `.btn-outline-*`, `.badge-*` con hex literales dentro de `--bs-btn-bg` sin leer `var(--bs-*)`. Verificar con `grep -n "^\.btn-outline-warning {" -A 5 static/css/style.css`; si hay hex literal, agregar overrides de 2 reglas (normal + `:hover/:focus/:active`) en `brand.css`.
- **SweetAlert2:** trae colores propios sin variables compartidas — sobreescribir `.swal2-confirm`, `.swal2-cancel`, `.swal2-deny` en `brand.css` (con `!important` documentado).
- **`.form-select` vs `--bs-body-bg` gris en modales:** Bootstrap/temas asignan `background-color: var(--bs-body-bg)` a `.form-select`; si `--bs-body-bg` es un gris de página (`#F4F6F9`), los `<select>` nativos (sobre todo dentro de modales) se ven sin fondo frente a Select2 (`#fff`). Definir explícitamente en `brand.css` `.form-select { background-color: var(--brand-surface); ... }` usando siempre **`background-color:`** (nunca `background:` shorthand, o desaparece el chevron SVG de Bootstrap) e igualar altura/borde/focus con `.select2-selection--single` en `base.css`.
- **Especificidad de tipografía del tema y tipografía única en tablas:** varios bundles JS fijan `body[data-typography="poppins"]` (`0,0,1,0`), que gana a `body { font-family: ... }` (`0,0,0,1`). Neutralizar ese selector junto a `table.dataTable`, `.dataTables_wrapper`, controles de formulario, `.swal2-popup`, `.tooltip` y `.popover` en `brand.css`. Evitar mezclar fuentes monoespacio en códigos o montos dentro de la UI web: usar la fuente base + `font-variant-numeric: tabular-nums` para alinear dígitos.
- **Íconos FontAwesome Solid en sidebar (`mm-active`):** algunos temas compilados (W3CRM/DexignZone) declaran `font-weight: 300` y `color: #fff` en `.deznav .metismenu > li.mm-active > a i`. Con FontAwesome 6 Free Solid (`fa-solid`) peso `300` oculta el ícono: forzar `font-weight: 900 !important` (y `400` en `.fa-regular`) en `brand.css` para estados expandido, colapsado y hover.
- **Superficies separadas (`--nav-headbg` vs `--sidebar-bg`):** no unificar el fondo del logo con el fondo del menú si el menú tiene texto oscuro. Revisar siempre con `grep -n "var(--<nombre>)" static/css/style.css` qué selectores consumen una variable antes de cambiarla.
- **Degradados:** aplicar `linear-gradient(...)` (entre color base y su `-shade`) siempre en el **contenedor más externo** que cubre el 100% del área visual y poner `background: transparent` en los hijos que antes pintaban color sólido, evitando costuras por recálculo de altura.
- **Botones de acción en `.card-header`:** usar estilo neutro (`btn btn-sm btn-outline-secondary`) para acciones de barra superior (Descargar, Agregar, Sincronizar) evitando un "arcoíris" visual; mantener colores semánticos en botones de submit (`btn-primary`), acciones por fila de DataTable y modales.

---

## Overrides globales obligatorios (`modules/base.css`)

```css
/* Estabilidad horizontal DataTables (evita content-box de jquery.dataTables.min.css y encogimientos al redibujar) */
table.dataTable {
    width: 100% !important;
    min-width: 100%;
    box-sizing: border-box;
}
table.dataTable th,
table.dataTable td {
    box-sizing: border-box;
}

/* Botones de acciones (evita saltos de línea e iguala alto de <button class="btn-sm"> y <a class="btn-sm">) */
button.btn-sm {
    font-size: 12px;
}
table.dataTable tbody td:last-child {
    white-space: nowrap;
}
table.dataTable thead th.dt-actions-col,
table.dataTable tbody td.dt-actions-col {
    position: sticky;
    right: 0;
    white-space: nowrap;
    border-left: 1px solid var(--brand-border);
}
table.dataTable thead th.dt-actions-col { z-index: 3; background-color: var(--brand-surface-subtle) !important; }
table.dataTable tbody td.dt-actions-col { z-index: 2; background-color: var(--brand-surface) !important; }
table.dataTable tbody td.dt-actions-col.dt-actions-col--open { z-index: 25; }

/* Select2: asegura dropdown sobre modales Bootstrap (1055), superficie homologada y botón limpiar visible */
.select2-container--open {
    z-index: 10000 !important;
}
.select2-container--default .select2-selection--single {
    background-color: var(--brand-surface);
    border: 1px solid var(--brand-border-strong);
    border-radius: 0.375rem;
    height: 2.5rem;
}
.select2-container--default.select2-container--focus .select2-selection--single,
.select2-container--default.select2-container--open .select2-selection--single {
    border-color: var(--brand-primary);
    box-shadow: 0 0 0 0.2rem rgba(var(--brand-primary-rgb), 0.18);
    outline: 0;
}
.select2-container--default .select2-selection--single .select2-selection__clear {
    color: var(--brand-text-muted);
}
select.form-select-sm + .select2-container--default .select2-selection--single {
    height: 2.25rem;
}

/* django-ckeditor: el wrapper trae display:inline-block inline; el textarea debe ocultarse */
.django-ckeditor-widget { display: block !important; }
.django-ckeditor-widget textarea { display: none !important; }

/* Animación fade-in/fade-out global para TODOS los .dropdown-menu Bootstrap:
   - NUNCA usar display:block; visibility:hidden cuando está cerrado (infla .table-responsive y crea scroll fantasma).
   - NUNCA usar transform CSS (pisa el translate3d inline de Popper con strategy:"fixed"); animar solo opacity.
   - El handler JS global intercepta `hide.bs.dropdown` (`preventDefault` + clase `.is-closing` + `animationend`),
     cierra al hacer clic fuera o presionar `Escape` y respeta `data-bs-auto-close="outside"` / `"false"` (ej. selector Columnas). */
@keyframes bsDropdownIn {
    from { opacity: 0; }
    to   { opacity: 1; }
}
@keyframes bsDropdownOut {
    from { opacity: 1; }
    to   { opacity: 0; }
}
.dropdown-menu.show {
    animation: bsDropdownIn .15s ease-out forwards;
}
.dropdown-menu.show.is-closing {
    pointer-events: none;
    animation: bsDropdownOut .13s ease-in forwards;
}
@media (prefers-reduced-motion: reduce) {
    .dropdown-menu.show,
    .dropdown-menu.show.is-closing {
        animation: none;
    }
}

/* Tooltips Bootstrap multilínea: muchos temas fijan `white-space: nowrap` y recortan frases largas */
.tooltip .tooltip-inner {
    white-space: normal;
    overflow-wrap: break-word;
    max-width: min(320px, calc(100vw - 24px));
    text-align: left;
}

/* Utilidades de modales de detalle */
.modal-cover-img   { width: 100%; max-height: 200px; object-fit: cover; }
.modal-gallery-img { width: 100px; height: 100px; object-fit: cover; }
.color-swatch      { display: inline-block; width: 16px; height: 16px; border-radius: 50%;
                     border: 1px solid rgba(0, 0, 0, .15); vertical-align: middle; }
```

---

## Animaciones del ciclo de vida HTMX (`modules/utilities.css`)

```css
#main-content {
    transition: opacity 0.15s ease-out;
}

/* Modificadores de duración (animate.css v3 usa animation-duration, no --animate-duration) */
#main-content.htmx-page-anim { animation-duration: 0.3s; }
.form-child.htmx-child-anim  { animation-duration: 0.6s; }

/* Salida de child form: 40px de desplazamiento sin provocar overflow horizontal.
   PROHIBIDO usar fadeOutRight de animate.css (desplaza 2000px). */
@keyframes htmxFadeOutRight {
    from { opacity: 1; transform: translateX(0); }
    to   { opacity: 0; transform: translateX(40px); }
}
.htmx-remove-child {
    animation-name: htmxFadeOutRight;
    animation-duration: 0.4s;
    animation-timing-function: ease-out;
    animation-fill-mode: both;
}
```

---

## Higiene y poda de `static/`

Los temas comerciales incluyen decenas de megabytes de demos, plugins e íconos sin uso. Regla fundamental: **un archivo vive en `static/` solo si es cargado activamente** por:
1. Un `{% static '...' %}` activo en un template usado.
2. Una referencia en JS propio (`static/js/my-app/`, `static/js/htmx-events/`).
3. Una convención de ruta relativa de una librería tercera (no visible con `grep`).

### Verificación antes de podar o agregar assets

```bash
# 1. Referencias {% static %} en templates
grep -rhoE "static '[^']+'" --include="*.html" . | sed "s/static '//;s/'$//" | sort -u

# 2. Referencias en JS propio y código Python (PDFs, emails)
grep -rn "<asset-name>" static/js/my-app static/js/htmx-events static/js/*.js
grep -rn "<asset-name>" --include="*.py" .

# 3. Confirmar que un template con referencia rota realmente se incluye
grep -rn "<template-name>.html" --include="*.html" . | grep -v "^path/to/self"
```

### Trampas conocidas en la poda de estáticos

- **Comentarios Django `{# ... #}`:** `grep` marca como "en uso" referencias dentro de bloques 100% comentados. Inspeccionar siempre las líneas coincidentes.
- **Referencia `{% static %}` rota = posible template huérfano:** antes de crear un asset faltante, verificar que el template se incluya desde algún `{% include %}`/`{% extends %}` o vista. Si es huérfano, borrar el template.
- **`.gitignore` con `lib/` sin alcance:** la regla boilerplate `lib/` de Python untrackea cualquier carpeta `static/.../lib/` (ej. `static/js/highcharts/lib/`). Comprobar siempre con `git ls-files <path>` antes de `git rm -r`.
- **Cargas dinámicas de terceros:** librerías como Highcharts (`offline-exporting.js`) descargan `lib/jspdf.js` y `lib/svg2pdf.js` por ruta relativa al hacer clic en "Descargar PDF" — invisibles para `grep`.
- **Verificación real en navegador:** antes de commitear podas grandes, recorrer vistas representativas (dashboard/gráficos, DataTable+Select2, modal, create/update con CKEditor+Dropzone) revisando consola y requests 404 a `/static/`. Al comparar con `git stash` / `git stash pop`, confirmar cualquier error supuesto "preexistente" con 2–3 recargas limpias (el autoreload de `runserver` puede generar errores transitorios durante el stash).
- **Al agregar librerías nuevas:** copiar únicamente los archivos compilados necesarios — nunca `.src.js`, `.map`, carpetas `demos/`, ni paquetes `i18n/` de idiomas no usados.

---

## 5. Responsive obligatorio y validación en navegador

Toda vista, formulario, modal, tabla y fragmento HTMX nuevo o modificado debe diseñarse responsive desde el primer template y validarse en **3 viewports**: móvil (`390×844`), tablet (`768×1024`) y escritorio (`1440×900`).

- Usar breakpoints explícitos (`col-12 col-md-6`), nunca `col-md-6` solo sin comportamiento móvil.
- Envolver tablas anchas en `.table-responsive`; evitar anchos fijos en `px` para contenedores y evitar `style="width:..."` salvo `100%` en Select2.
- Modales largos o con tablas deben usar `modal-fullscreen-md-down` para evitar doble scroll en móvil.
- Cualquier interacción solo por hover (tooltip, flyout) debe tener equivalente táctil (`@media (hover: hover)`).
- Respetar `@media (prefers-reduced-motion: reduce)` en animaciones personalizadas.
- **Chequeo mínimo (Playwright MCP / Chromium):** (1) `scrollWidth === clientWidth` (cero scroll horizontal), (2) cero `pageerror` y cero respuestas HTTP `>= 400`, (3) revisión visual en los 3 viewports.

---

## 6. Badges clickeables de entidad con color configurable

Cuando una entidad con color propio (`CharField(max_length=7, validators=[validate_hex_color])`, default `#6c757d`) se referencia desde tablas o modales de otras entidades:

- Validarlo siempre con formato estricto `#RRGGBB` antes de inyectarlo en `style="background:..."`.
- Calcular contraste de texto (`text-white` vs `text-dark`) por luminancia WCAG (`contrast_text_class(color)`), nunca texto de color fijo sobre fondo elegido por el usuario.
- Renderizarlo mediante un helper centralizado (`render_entity_badge(url=, label=, color=, tooltip=)`) que escapa el label, re-valida el color y emite un `<button class="badge entity-badge" hx-get="..." hx-target="#modal-container">` para abrir su modal de detalle (apilable).
