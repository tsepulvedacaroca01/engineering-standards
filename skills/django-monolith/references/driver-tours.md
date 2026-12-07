# Tours Guiados (`driver.js`)

## Visión general

Tours interactivos paso a paso por página usando [driver.js](https://driverjs.com/) vendored en `static/js/driverjs/` (`driver.js.iife.js` + `driver.css`, sin CDN ni `npm`).

- **Disparo:** manual mediante botón visible en la vista (sin auto-lanzamiento forzado en el panel web).
- **Alcance:** una sola vista (`ListView`, `CreateView`, `UpdateView`) o el shell compartido (`core.Shell`). Al usar navegación full-page, no se encadenan tours entre páginas.
- **Persistencia:** al cerrar cada tour se registra `UserTourProgress` (`Completado` / `Omitido`) para el usuario autenticado.

---

## Convención de `tour_key`

Toda key sigue el formato `<app_label>.<ViewClassName>` (ej. `'inventory.CategoryListView'`, `'sale.SaleListView'`). Para tours del layout compartido que no pertenecen a una app concreta usar el pseudo-app `core` (`'core.Shell'`).

La **misma key exacta** debe coincidir en 3 puntos:
1. Atributo `data-driver-tour="<key>"` del botón disparador en el template.
2. Entrada en `DriverTours['<key>']` dentro de `static/js/driver-tours/<model>.js`.
3. `UserTourProgress.tour_key` (persistido automáticamente al cerrar).

Si una vista requiere más de un tour, agregar un sufijo explícito (`'<app>.<View>.advanced'`) con su propio botón — nunca condicionales dentro de una misma key.

---

## Arquitectura desacoplada de `MyApp`

Los tours **no** viven dentro de `MyApp` ni dependen de `init`/`destroy`. Usan un registro paralelo `DriverTours` y un único listener delegado global sobre `document.body`:

```text
static/js/
    driverjs/
        driver.js.iife.js        # Librería vendored (no modificar)
        driver.css
    driver-tours.js              # Define const DriverTours = {}, _startDriverTour(), _saveDriverTourProgress()
    driver-tours/
        shell.js                 # core.Shell
        <model>.js               # Object.assign(DriverTours, { '<app>.<View>': { steps: [...] } })
    driver-tours-init.js         # Listener global delegado sobre [data-driver-tour]
static/css/modules/
    driver-tours.css             # Theming del popover usando la variable primaria del tema
```

### Contrato de datos por tour (solo `steps`, nunca `start()` propio)

```javascript
// static/js/driver-tours/<model>.js
Object.assign(DriverTours, {
    '<app_label>.<ViewClassName>': {
        steps: [
            {
                // Primer paso sin element: centrado en pantalla como bienvenida
                popover: {
                    title: 'Bienvenido al módulo',
                    description: 'Resumen breve del objetivo de esta pantalla.',
                },
            },
            {
                element: '#stable-element-id',
                popover: {
                    title: 'Crear registro',
                    description: 'Desde aquí puedes registrar un nuevo elemento.',
                    side: 'bottom',
                    align: 'start',
                },
            },
        ],
    },
});
```

### Helper compartido y listener global

```javascript
// static/js/driver-tours.js
function _startDriverTour(key) {
    const tour = DriverTours[key];
    if (!tour) return;

    const steps = tour.steps;
    const lastIndex = steps.length - 1;

    const instance = driver.js.driver({
        ...DRIVER_TOURS_DEFAULT_CONFIG,
        steps: steps,
        onDestroyed: function (element, step, opts) {
            const reachedLast = opts.state.activeIndex === lastIndex;
            _saveDriverTourProgress(key, reachedLast ? 'Completado' : 'Omitido');
        },
    });
    instance.drive();
}

// static/js/driver-tours-init.js
document.body.addEventListener('click', function (evt) {
    const trigger = evt.target.closest('[data-driver-tour]');
    if (!trigger) return;
    _startDriverTour(trigger.dataset.driverTour);
});
```

- Al delegar en `document.body`, funciona tanto en páginas completas como en botones dentro de modales HTMX.
- `_saveDriverTourProgress` envía un `PATCH` fire-and-forget; nunca bloquea el cierre del popover.

---

## Persistencia (`UserTourProgress`) y API

Modelo en `authentication` (o app de usuarios compartida):

| Campo | Tipo | Notas |
|---|---|---|
| `user` | `ForeignKey(User, related_name='tour_progress')` | Dueño del progreso |
| `tour_key` | `CharField(max_length=150)` | `<app_label>.<ViewClassName>` |
| `app_label` | `CharField(max_length=50, blank=True)` | Derivado automáticamente en `save()` (`tour_key.split('.')[0]`); `read_only=True` en serializer |
| `status` | `CharField(max_length=15, choices=...)` | `'Completado'` / `'Omitido'` |

Constraint único en `(user, tour_key)` para actualizar sin duplicar.

- **Endpoint singular (`APIView`):** `GET` (lista progreso del usuario autenticado — útil también para clientes externos/móviles) y `PATCH` (upsert por `(request.user, tour_key)`) en `/api/v1/authentication/tour-progress/`.
- **Context processor `USER_TOUR_PROGRESS`:** expone `{tour_key: status}` a todos los templates server-rendered sin requests JS adicionales.

---

## Botón en el template y reglas de selectores

Ubicar el botón junto al `<h4 class="card-title">` en el `.card-header`, separado del grupo de acciones de negocio (Descargar/Agregar). Para `core.Shell`, ubicarlo en el topbar (`partials/header.html`):

```html
<div class="d-flex align-items-center gap-2">
    <h4 class="card-title mb-0">{% trans 'Título de la vista' %}</h4>
    <button
        type="button"
        class="btn btn-sm btn-outline-primary"
        data-driver-tour="<app_label>.<ViewClassName>"
        data-bs-toggle="tooltip"
        data-bs-placement="top"
        data-bs-title="{% trans 'Iniciar tour guiado de esta página' %}"
    >
        <i class="fa-solid fa-route"></i>
    </button>
</div>
```

### Reglas de selectores y theming

- **Nunca apuntar a filas o celdas de una DataTable (`table[data-ajax-url]`):** los datos son asíncronos/paginados y cambian en cada draw. Apuntar al contenedor de la tabla (ej. `#item-table-wrapper`).
- **Selectores estables:** agregar un `id` explícito cuando no exista; nunca usar selectores frágiles tipo `.card-header a:nth-child(2)`.
- **Elementos condicionales:** marcar `skipMissingElement: true` en el paso si el elemento puede ocultarse por permisos o feature flags.
- **Theming:** usar la variable primaria del tema (`var(--primary)` / `var(--theme-default)` en `modules/driver-tours.css`), nunca hex hardcodeados.
- **No cargar `hints.iife.js`/`hints.css`** salvo que exista un caso de uso real documentado.

---

## Mantenimiento al editar templates con tour

Antes de refactorizar una vista que contiene `data-driver-tour`, ejecutar `grep -n "element:" static/js/driver-tours/<model>.js` y comprobar impacto:

| Cambio en template | Acción requerida |
|---|---|
| Se renombra o elimina un `id`/`class` usado en `step.element` | Actualizar selector o quitar el paso obsoleto |
| Se reubica un elemento manteniendo su `id` | Revisar visualmente `side`/`align` del popover |
| Se agrega una acción relevante del flujo principal | Evaluar agregar un paso nuevo |
| Cambio puramente visual (colores, spacing) | Ninguna |
