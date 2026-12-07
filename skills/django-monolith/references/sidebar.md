# Sidebar — Patrón de 2 Capas (Riel + Panel)

> **Nota de tema:** los principios de arquitectura, detección de ruta activa, arranque sin parpadeo, permisos y responsive descritos aquí son agnósticos al tema visual. Cada proyecto debe documentar en su `AGENTS.md` qué tema Bootstrap 5 usa (Mofi, W3crm/Dexignzone, Cuba) y los nombres exactos de clases del vendor. Al final de este documento se resumen las notas de adaptación por tema.

---

## Arquitectura recomendada: riel persistente + panel activo

En aplicaciones con múltiples módulos/apps, reemplazar la lista única vertical por un sidebar de **dos capas**:

1. **Riel (Rail):** columna angosta persistente con un ícono (y etiqueta corta opcional) por cada app/módulo.
2. **Panel:** columna adyacente que muestra **únicamente** los ítems de la app activa (solo una sección visible a la vez).

### Dos tipos de ítems en el riel

1. **App de 1 solo destino (o página directa como Inicio / Manual):** link `<a href="{% url '...' %}">` directo en el riel, **sin** `data-app`/`data-module`. Navega con full page load (`link-nav`) y no abre panel.
2. **App de 2+ ítems:** botón/trigger en el riel con `data-app="<app>"` vinculado a su sección en el panel con el mismo `data-app="<app>"`. Un mismo partial `templates/partials/sidebar/<app>.html` puede emitir ambos modos (`mode='rail'` y `mode='panel'`), o bien `sidebar_panels.html` puede envolver el partial de cada módulo.

```html
{# templates/partials/sidebar/<app>.html — patrón single-file con mode #}
{% if mode == 'rail' %}
<button type="button" class="app-rail-item" data-app="<app>"
        data-bs-toggle="tooltip" data-bs-title="Nombre de la app">
    <i class="fa-solid fa-boxes-stacked"></i>
    <span>Nombre</span>
</button>
{% else %}
<div class="app-panel-section" data-app="<app>">
    <div class="app-panel-header">Nombre de la app</div>
    <ul class="app-panel-list">
        <li class="app-panel-item">
            <a class="app-panel-link link-nav" href="{% url '<app>_<model>_list' %}">
                <i class="fa-solid fa-tag"></i>
                <span>Subítem</span>
            </a>
        </li>
    </ul>
</div>
{% endif %}
```

Reglas generales de enlaces:
- Usar siempre `{% url '<app>_<model>_list' %}` (nunca URLs hardcodeadas).
- Navegación siempre full page load (`<a href>`, sin HTMX).
- Íconos FontAwesome `fa-solid`; no introducir funciones de "pin" (`fa-thumb-tack`) ni sub-submenús de 3 niveles salvo necesidad demostrada.

---

## Invariantes técnicos obligatorios

### 1. Detección de ruta activa 100% client-side

No pasar banderas de "menú activo" desde el backend. Al cargar la página, el JS del sidebar compara `window.location.pathname` contra todos los links del riel y del panel:
- **Match por prefijo más largo:** un link de listado (`/app/items/`) queda activo automáticamente en todas sus sub-rutas (`create/`, `update/<pk>/`, detalle) — las rutas Django terminan en `/`, lo que respeta límites de segmento.
- **Excepción para query strings:** links con querystring (ej. `?status=pending`) solo matchean por URL exacta para no activar múltiples filtros simultáneamente.
- Si el match pertenece a un panel, se marca el link activo, se abre su panel y se resalta el botón correspondiente del riel. Si pertenece a un link directo del riel (sin panel), se colapsa el panel (`.no-app-panel`) para no dejar una columna blanca vacía.

### 2. Arranque sin parpadeo (`sidebar-booting`)

El HTML servido por Django incluye una clase temporal de arranque (`#pageWrapper.sidebar-booting` o `#main-wrapper.dz-sidebar-booting`) antes de que corra cualquier `<script>`. El CSS desactiva todas las transiciones del sidebar y contenido mientras esa clase exista:

```css
.sidebar-booting .sidebar-wrapper,
.sidebar-booting .page-body,
.sidebar-booting footer {
    transition: none !important;
}
```

Un script inline temprano (o el init inicial) resuelve el estado colapsado/activo sin animar y luego quita `sidebar-booting` tras **doble `requestAnimationFrame`** para que el navegador pinte primero el estado final y reactive las transiciones solo para interacciones posteriores.

> **Trampa vendor:** nunca permitir que scripts del tema sobrescriban todas las clases del wrapper con `.attr('class', 'page-wrapper ' + ...)` — eso borra `sidebar-booting` antes del arranque. Usar siempre `.addClass(...)`.

### 3. `pointer-events: none` en paneles inactivos y contenedores vacíos

Los paneles apilados con `position: absolute` deben alternarse con `opacity` / `visibility` / `transform` (no `display: none/block`, que no es animable). Sin embargo:
- Un contenedor `.app-panels` / `.dz-module-panels` posicionado sobre el contenido principal **intercepta clics** aunque todos sus hijos estén ocultos. Debe declarar `pointer-events: none`.
- Durante un fade-out, `visibility` cambia a `hidden` recién al 100% de la transición. Declarar `pointer-events: none` en el panel inactivo y `pointer-events: auto` únicamente en `.is-open` / `.active` (sin incluir `pointer-events` en `transition`).

### 4. Colapso recordado y hover-flyout (opcional)

Cuando el proyecto permite colapsar el panel recordando la elección en `localStorage` (solo en desktop):
- **Separar clases de click y hover:** usar una clase distinta para panel abierto por clic (empuja contenido) vs. flyout por hover (flota con sombra sin empujar contenido). Nunca usar la misma clase para decidir si un clic debe abrir o cerrar, porque `mouseenter` siempre dispara antes que `click`.
- Gatear el hover-flyout con `window.matchMedia('(hover: hover) and (pointer: fine)')` y aplicar un retraso de gracia (~`150ms`) al salir del riel/panel para permitir cruzar con el puntero entre ambos.
- Al expandir con el botón hamburguesa desde una carga inicialmente colapsada, usar el módulo de la ruta activa como fallback si `lastOpenModule` es `null`.

### 5. Responsive y alto de cabecera

- **Desktop / tablet:** riel fijo + panel que empuja el contenido (o debajo del `.page-header` con `--app-header-height` medido dinámicamente al cargar y en `resize` con debounce).
- **Mobile (`< 768px` o `< 1184px` según el tema):** el sidebar pasa a ser un **drawer off-canvas** a pantalla completa (`top: 0; height: 100vh`) con backdrop y cierre al hacer clic fuera. El umbral JS (`isMobile()`) debe coincidir exactamente con el `@media` CSS.

### 6. Gates de permisos sincronizados

Todo módulo protegido usa `{% if request|permission_is_in:'ADM,<CODE>' %}` con la **misma lista de códigos** que `permission_required` en sus vistas. En arquitecturas de 2 capas, mantener sincronizado el mismo gate en el ítem del riel, en el contenedor del panel y en el partial interno del módulo (ver [permissions-monolith.md](permissions-monolith.md)).

---

## Notas de adaptación por tema Bootstrap 5

| Tema | Estructura y gotchas específicos |
|---|---|
| **Mofi** | Sidebar debajo de `.page-header` (`top: var(--app-header-height)`). Restaurar `.header-logo-wrapper` en `compact-wrapper` y neutralizar `position: fixed` de `.header-wrapper` bajo `991.98px`. Conservar `.toggle-sidebar` en el botón de colapso. Corregir `sidebar-menu.js` de `.attr('class', ...)` a `.addClass(...)`. |
| **W3crm / Dexignzone (MetisMenu)** | `sidebar_panels.html` va **dentro de `.deznav` pero fuera de `.deznav-scroll`** (hereda ~1300 reglas `.deznav .metismenu` sin ser recortado por `overflow-y: scroll`). Inicializar MetisMenu por clase `.metismenu` (un `<ul>` por panel, nunca `id="menu"` único). Neutralizar overrides vendor de `.menu-toggle` (ancho `3.75rem`, `margin-left: 3.7rem`, `position: absolute` en submenús, `color: #fff` en hover y `content: none` en `:before`) y `z-index` de `[data-sidebar-style="overlay"]`. |
| **Cuba** | Usa `.sidebar-main-title`, `.sidebar-list`, `.sidebar-link.sidebar-title`, `.link-nav` (links directos) y `.sidebar-submenu` (submenús sin `link-nav`). Conservar esas clases si se usa el sidebar clásico del tema para no romper su JS de colapso/estado activo. |
