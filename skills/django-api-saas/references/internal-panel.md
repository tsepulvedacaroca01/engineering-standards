# Panel Interno Staff-Only (Django + HTMX + Bootstrap 5)

Guía para construir y exponer el panel web interno bajo `/panel/` en una plataforma SaaS cuya
interfaz principal para clientes es un frontend separado (SPA/móvil). El panel sirve al equipo
operativo (`is_staff` o `is_superuser`) para administrar tenants, suscripciones, alertas, soporte,
jobs y métricas sin depender del Django Admin en producción.

---

## 1. Acceso, montaje y autorización

- **Montaje:** montar `main.panel` bajo `panel/` tanto en `main/urls_public.py` (dominio público,
  pantallas de plataforma sin tenant activo) como en `main/urls.py` (dominios de tenant). Toda vista
  que opere sobre un tenant específico debe recibirlo por URL, nunca asumirlo del `Host`. Un mixin
  de tenant envuelve `get`/`post` (nunca `dispatch`, para que `PermissionRequiredMixin` corra
  primero) y despacha a `handle_get`/`handle_post` dentro de `tenant_context(tenant)`, evitando que
  `def post()` en la subclase sombree al mixin.
- **Aislamiento al iterar múltiples tenants:** cuando una vista resumen recorre todos los tenants
  capturando `DatabaseError` (por esquemas incompletos o migraciones pendientes), envolver el bloque
  en `with transaction.atomic(), tenant_context(tenant):` para que el fallo haga rollback solo de su
  savepoint y no aborte la transacción envolvente (`InFailedSqlTransaction`).
- **Regla de acceso (`has_panel_access(user)`):** permite únicamente `is_staff` o `is_superuser`.
  - Un usuario sin esos flags ve el **mismo error** que con contraseña incorrecta (no filtrar
    existencia de cuentas ni contraseñas válidas).
  - Si se le revocan ambos flags, su sesión se cierra en la siguiente petición.
  - `is_staff` e `is_superuser` nunca se editan desde la API pública; se gestionan exclusivamente
    desde el panel.
- **Login por correo:** usar el correo electrónico como identificador de login único
  (case-insensitive), calculando `username` internamente si el modelo lo requiere.
- **MRO de vistas y `PermissionRequiredMixin`:**

```python
class OrderListView(PermissionRequiredMixin, HtmxTemplateMixin, TemplateView):
    permission_required = ("order_list",)
    template_name = "orders/order/list/complete.html"
    htmx_template_name = "orders/order/list/partial.html"
```

  - `validate_permission = True` **por defecto** (denegar por defecto). Para pantallas globales de
    plataforma donde basta `is_staff`/`is_superuser`, declarar `validate_permission = False`
    directamente **en la vista** (nunca en un mixin posterior a `PermissionRequiredMixin` en el MRO,
    donde perdería precedencia).
  - Ante usuario anónimo en una petición HTMX, responder con cabecera `HX-Redirect` hacia el login
    para evitar renderizar la página de login dentro de un modal o contenedor parcial.
  - Verificar permisos en una sola query (p. ej. `user.has_role_permission()`), nunca cargando
    listas completas de permisos por request.

---

## 2. Regla fundamental: página completa vs HTMX

Django sirve páginas completas; HTMX se reserva estrictamente para actualizaciones parciales dentro
de la página actual.

| Acción | Mecanismo obligatorio |
|---|---|
| Navegar entre pantallas (sidebar, «Agregar», «Editar», «Volver») | `<a href="...">` estándar |
| Abrir un modal de detalle o formulario | HTMX (`hx-get`, `hx-target="#modal-container"`) |
| Agregar un formulario hijo en línea | HTMX (`hx-get`, `hx-swap="beforeend"`) |
| Enviar formulario crear/editar | `POST` nativo → redirect en éxito |
| Listado de registros de pantalla | **Tabla server-side** (`PanelAjaxDatatableView`), siempre |

**Nunca** usar `hx-get` + `hx-target="#main-content"` para navegación general: obliga a destruir y
reinicializar DataTables, Select2 y tooltips manualmente.

---

## 3. Estructura de archivos y disciplina de módulos

```text
main/panel.py                              # agregador de rutas del panel
main/utils/views/                          # PermissionRequiredMixin, HtmxTemplateMixin, FilteredListMixin,
                                           # NextUrlRedirectMixin, PanelAjaxDatatableView, DatatablePageMixin
templates/admin.html                       # layout principal (header, sidebar, #main-content)
templates/auth.html                        # layout de login
templates/partials/                        # page_heading.html, system_messages.html, sidebar/<app>.html,
                                           # datatable_styles.html, datatable_scripts.html
<app>/
    paths/panel.py                         # URLs del panel (<app>_<model>_<action>)
    views/panel/<model>.py                 # SOLO clases de vista (sin def sueltas a nivel de módulo)
    utils/views/<model>.py                 # helpers compartidos por >= 2 vistas
    forms/<model>.py                       # formularios del panel
    templates/<app>/<model>/<op>/          # complete.html, partial.html, cells/<col>.html
static/js/my-app/<model>.js                # módulo JS registrado en MyApp[viewName]
static/css/custom/<model>.css              # estilos del módulo (importado en custom.css)
```

**Reglas organizativas:**
1. **Sin funciones sueltas en `<app>/views/panel/`:** solo clases de vista. Un helper de una sola
   vista es método privado (`_helper`); compartido entre vistas va a `<app>/utils/views/<model>.py`;
   lógica de dominio va al modelo/QuerySet/service.
2. **Cada funcionalidad operativa trae su mantenedor en `/panel/`** en el mismo PR:
   - Modelo de configuración/catálogo → lista + alta + edición + activar/desactivar.
   - Registro generado por el sistema (alertas, corridas, cargas) → lista filtrable + detalle solo
     lectura + acciones `POST` puntuales.
   - Señal operativa diaria → tarjeta en el inicio con presupuesto de queries testeado.
   - Motor IA multi-tenant → centro operativo en `/panel/` con resumen cross-tenant y detalle por
     tenant (toggles de activación, generación/estado de aprendizaje, disparos manuales redirigidos
     con `NextUrlRedirectMixin.redirect_next` e historial con llamadas IA y tokens).
3. **Templates con prefijo de app** (`<app>/<model>/...`) para evitar colisiones entre apps.

---

## 4. Formularios, plantillas y convenciones UI

- **Encabezado único (`partials/page_heading.html`):** nunca escribir `<h4>` a mano en el bloque
  `breadcrumb`. El partial trunca títulos largos (60 caracteres + tooltip con texto completo).
- **Validación visual solo en error:** configurar el renderer de `django-bootstrap5` para suprimir
  la clase `is-valid` (evita pintar en verde formularios de filtros GET).
- **UUID en `ModelForm`:** para distinguir alta de edición en modelos con PK UUID asignada en
  `__init__`, comprobar `self.instance._state.adding`, nunca `self.instance.pk is None`.
- **Mensajes seguros sin `|safe`:** `system_messages.html` nunca usa `|safe`. Para formato en
  mensajes flash usar `format_html("... <b>{}</b>", valor)` (jamás `mark_safe` ni f-strings HTML).
- **Formato de miles en Django 6 sin `humanize`:** si `django.contrib.humanize` no está instalado,
  usar el filtro integrado `|floatformat:"0g"` (en tests bajo locale español, normalizar el espacio
  no divisible `\xa0` al comparar valores formateados).
- **Columna «Acciones»:** siempre última (`class="table-actions"`), máximo 3 botones visibles (2
  acciones frecuentes con tooltip + botón «Más acciones» con dropdown `data-bs-popper-config='{"strategy": "fixed"}'`
  para no recortarse dentro de `.table-responsive`). Acciones destructivas al final del menú tras un
  divisor, en `text-danger`, como `<form method="post" data-confirm="...">`.
- **Sin columna de código interno (`id_as_code`):** identificar filas por nombre/entidad; mantener
  el código buscable en el filtro `q` y visible en detalle/formulario (excepción: códigos escritos a
  mano por operadores en CLI).
- **Confirmaciones con SweetAlert, nunca `window.confirm`:** delegadas en `document` vía atributos
  de datos (`data-confirm`, `data-confirm-title`, `data-confirm-button`, o `data-swal-confirm` con
  motivo opcional).

---

## 5. Tablas server-side (`PanelAjaxDatatableView`)

Toda pantalla de listado usa dos vistas acopladas: la página (`TemplateView` con `DatatablePageMixin`
+ `FilteredListMixin` que expone `datatable_url` preservando query params) y la vista AJAX
(`PanelAjaxDatatableView`) que entrega filas JSON.

```python
class AlertAjaxDatatableView(PanelAjaxDatatableView):
    validate_permission = False
    model = OperationalAlert
    page_url_name = "ops_alerts_alert_list"
    filter_form_class = AlertFilterForm
    initial_order = [[2, "desc"]]

    def get_base_queryset(self):
        return OperationalAlert.objects.defer("message", "context")

    def get_column_defs(self, request):
        return [
            table_column("title", "Alerta", orderable=True),
            table_column("status", "Estado"),
            table_column("last_seen_at", "Última vez", orderable=True),
            table_column("actions", "Acciones", className="table-actions"),
        ]

    def customize_row(self, row, obj):
        row |= {
            "title": self.render_cell("ops_alerts/alert/list/cells/title.html", alert=obj),
            "last_seen_at": self.render_datetime(obj.last_seen_at),
        }
```

**Reglas obligatorias:**
1. **Performance explícita en `get_base_queryset()`:** aplicar `select_related`/`defer`/`only` aquí
   y desactivar el `optimize_queryset` automático de la librería (que difiere campos leídos en
   `customize_row` causando N+1). Cubrir cada tabla con un test de conteo de queries.
2. **Columnas seguras:** `table_column(...)` desactiva búsqueda y orden por defecto (`orderable=False`);
   habilitar orden solo en columnas reales (`sort_field` si ordena por FK). Al añadir/quitar columnas,
   revisar el índice numérico de `initial_order`. No nombrar columnas virtuales igual que una FK real
   del modelo (evita que la librería invoque `str(obj.fk)` con una query por fila).
3. **Escapado estricto (anti-XSS):** texto plano vía `self.render_text()` / `self.render_datetime()`
   y HTML compuesto únicamente vía `self.render_cell(template, **ctx)` o `format_html`. **Nunca
   f-strings con HTML.** `render_cell` inyecta `csrf_token` y `next_url` (URL de la página, no la
   URL AJAX).
4. **Límites y robustez:** fijar `max_length` (p. ej. 100, sin opción «Todos»), añadir `pk` como
   desempate de orden, devolver `400` ante columnas de orden o nombres inválidos, `401` JSON
   `{"redirect": login_url}` si venció la sesión (el JS redirige la ventana), y mantener protección
   CSRF en el `POST` de la tabla (`PermissionRequiredMixin` antes que el `dispatch` de la librería).
5. **Opciones perezosas en filtros:** si `filter_form_class` consulta la BD para choices, asignarlas
   con un callable perezoso para no repetir queries `DISTINCT` en cada paginación AJAX.
6. **Carga condicional de estáticos:** incluir `datatable_styles.html`/`datatable_scripts.html` solo
   en páginas con tabla.
7. **Tablas tenant-scoped:** cuando la página recibe `tenant_pk` en la URL, la subclase de
   `PanelAjaxDatatableView` sobrescribe `get_page_url()` pasando `kwargs={"tenant_pk": self.tenant.pk}`
   para que `render_cell` construya `next_url` correctamente.

---

## 6. Content-Security-Policy (CSP) estricto

Aplicar CSP usando el soporte integrado de Django 6 mediante un middleware dedicado que envíe
`settings.PANEL_CSP` **solo bajo `/panel/`** (dejando la API y herramientas de desarrollo libres).

| Directiva | Política recomendada | Motivo |
|---|---|---|
| `script-src` | `'self'` + `'nonce-<req>'` (+ origen derivado de `STATIC_URL`) | Sin `unsafe-inline` ni `unsafe-eval` |
| `style-src` | `'self' 'unsafe-inline'` + tipografías (+ origen estático) | Compatibilidad con librerías que inyectan `<style>` |
| `font-src` / `img-src` / `media-src` | `'self' data:` + origen estático / fuentes autorizadas | Íconos, tipografías y media propios |
| `connect-src` | `'self'` | DataTables y sondeo `fetch` al mismo origen |
| `object-src`, `frame-src`, `frame-ancestors` | `'none'` | Sin plugins ni clickjacking |
| `base-uri`, `form-action` | `'self'` | Impide exfiltración de formularios (redirecciones post-POST cross-domain usan página intermedia con script con nonce) |

**Reglas de plantillas y despliegue:**
- **Prohibidos `onclick=`, `onsubmit=` y cualquier handler inline `on*=`:** usar atributos
  `data-confirm`, `data-submit-form`, `data-swal-confirm` con handlers delegados en un JS estático.
- Todo `<script>` inline imprescindible lleva `nonce="{{ csp_nonce }}"` (preferir archivo en
  `static/js/`). Nada de `<style>` en plantillas.
- Derivar dinámicamente el origen de `STATIC_URL` (ej. bucket GCS) en settings, nunca hardcodearlo.
- **Despliegue gradual:** controlar el header con `PANEL_CSP_ENFORCE` (`False` → `Report-Only`,
  `True` → `Content-Security-Policy`). Verificar con Playwright en navegador real + **control
  negativo** (inyectar script inline, handler inline y script externo y confirmar que se bloquean).

---

## 7. Gráficos, paleta y estáticos

### Gráficos y métricas
- **Barras y contadores simples:** HTML/CSS puro con tooltips de Bootstrap y `<table class="visually-hidden">`
  para accesibilidad (sin cargar librería de gráficos).
- **Gráficos interactivos (drilldown, series temporales, apilados):** usar **Apache ECharts**
  (licencia Apache-2.0). **Nunca Highcharts** (licencia comercial para paneles internos).
- **Dashboard ligero:** nunca consultar tablas masivas en vivo en el inicio; leer tablas derivadas
  y fijar un presupuesto máximo de queries con un test de regresión.

### Paleta por script y orden de CSS
- `static/css/custom.css` contiene **solo `@import`**, con `custom/theme.css` importado **al final**
  para ganar especificidad en modo oscuro.
- No editar a mano CSS compilado de un tema externo (`style.css`/`responsive.css`). Mantener un
  script idempotente (`scripts/apply_palette.py --dry-run`) que mapee familias de color (conservando
  luminosidad relativa y contraste >= 3:1 en modo claro/oscuro) y tipografía, marcando el archivo
  para no reescribirlo dos veces.
- Definir colores de botones `btn-outline-*` mediante variables CSS claro/oscuro en un único archivo
  (`custom/buttons.css`), nunca con overrides por pantalla.
- **Higiene de estáticos:** mantener en `static/` únicamente archivos referenciados activamente.

---

## 8. Exposición segura en producción (Host dedicado + IAP + Cloud Armor)

Nunca exponer el panel en el dominio principal del producto ni en hosts de tenants. Publicarlo en
un **host dedicado** (p. ej. `panel.<dominio>`) con doble puerta de autenticación:

| Capa | Configuración | Propósito |
|---|---|---|
| **Host y `Domain`** | `panel.<dominio>` registrado en `Domain` apuntando al tenant `public` | Cookies de sesión aisladas por origen; corre sin tenant activo |
| **Backend service propio** | Reutiliza el NEG serverless existente del servicio Django; sin CDN, logs al 100%, cabecera `Strict-Transport-Security` | Aislamiento de políticas sin desplegar otro servicio |
| **URL map** | Host exacto (gana sobre wildcard `*.<dominio>`) enruta **solo** `/panel` y `/panel/*`; el resto redirige a `/panel/` | Impide alcanzar `/api`, `/ws` o el frontend desde este host |
| **IAP** | Habilitado en `backend-panel` (`--iap=enabled`); otorgar `roles/iap.httpsResourceAccessor` solo sobre ese backend service a usuarios/grupo interno (nunca `allUsers`/`allAuthenticatedUsers`) | Primera puerta (identidad corporativa) antes de llegar a Django |
| **Cloud Armor** | Política dedicada limitando `POST /panel/login/` por IP (p. ej. 10 req/min → `deny-429`) | Mitigación de fuerza bruta en la segunda puerta |
| **Login Django** | `is_staff`/`is_superuser` (`has_panel_access`) | Segunda puerta; al dar de baja a alguien, revocar IAP **y** desactivar cuenta en `/panel/users/` |

### Trampas de infraestructura frecuentes (GCP)

- `--port-name=http` es obligatorio al crear un backend service sobre un NEG serverless.
- **Agente de servicio IAP:** aprovisionar `service-<PROJECT_NUMBER>@gcp-sa-iap.iam.gserviceaccount.com`
  (`generateServiceIdentity`) y otorgarle `roles/run.invoker` sobre el servicio Cloud Run. **Nunca**
  activar IAP directamente en el servicio Cloud Run si ese mismo servicio atiende la API pública.
- `gcloud iap web` requiere `cloudresourcemanager.googleapis.com` habilitada.
- El URL map global tarda 1–3 minutos en propagarse de forma consistente; validar con `curl -sI`
  confirmando `302` a `accounts.google.com` en `/panel/` y redirección a `/panel/` en `/api/...`.
- Mantener un script idempotente con `--dry-run` y `--rollback` que desmonte host, backend, policy
  y permisos de IAP sin afectar la API ni el frontend.
