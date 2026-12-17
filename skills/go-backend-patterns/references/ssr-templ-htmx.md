# Panel Interno y Monolito SSR en Go (`templ` + HTMX + Bootstrap 5)

> Referencia de [`go-backend-patterns`](../SKILL.md). Define el homólogo en Go para paneles administrativos `/panel/` y monolitos server-rendered con HTMX.

---

## 1. Stack SSR y regla de oro HTMX

- **Motor de templates:** `github.com/a-h/templ` (componentes tipados en compilación, escape automático contra XSS, sin reflexión en runtime y soporte nativo de parciales).
- **Regla de navegación (paridad con `django-monolith`):**
  - Toda navegación entre páginas (`/panel/orders/`, `/panel/orders/create/`) usa `<a href>` normal (full page load) y todo formulario principal usa POST nativo + redirección `303 See Other`.
  - **HTMX** se reserva exclusivamente para **modales** (`#modal-container`), **formularios hijos inline**, **tablas parciales**, **infinite scroll** y **actualización de badges/KPIs**. Nunca usar `hx-get` reemplazando `#main-content` para navegar.
- **Idioma de UI:** etiquetas, encabezados, mensajes flash y validaciones en **español**; nombres de componentes `templ` y archivos `.templ` en **inglés**.

---

## 2. Estáticos embebidos (`embed.FS`) y Cache Busting

En Go no hace falta `collectstatic` ni subir manifiestos a un bucket separado cuando el panel tiene tráfico moderado:

- Incrustar `static/` en el binario mediante `//go:embed static/*` (o servir desde GCS/CDN si hay assets pesados).
- Calcular el hash SHA-256 corto de cada archivo al arranque (o en build) para exponer un helper `AssetURL("/static/js/app.js")` → `/static/js/app.<hash>.js`, sirviendo esos paths con `Cache-Control: public, max-age=31536000, immutable` y compresión Brotli/Gzip.

---

## 3. Seguridad CSP estricta y CSRF

- **CSP con `nonce` por request:** el middleware de `/panel/` genera 16 bytes aleatorios (`crypto/rand` en base64), los guarda en `context.Context` y fija la cabecera `Content-Security-Policy`:
  - `script-src 'self' 'nonce-<valor>'` (prohibidos handlers inline `onclick="..."` y `unsafe-inline` en scripts).
  - `object-src 'none'`, `frame-ancestors 'none'`, `base-uri 'self'`, `form-action 'self'`.
  - En los templates `templ`, pasar el nonce como `<script nonce={ middleware.Nonce(ctx) }>`.
- **CSRF y sesiones seguras:** cookies de sesión y CSRF con `HttpOnly`, `Secure` (activo en producción HTTPS) y `SameSite=Lax`. Configurar el header `X-CSRF-Token` automáticamente desde `htmx:configRequest` en un único script modular.

---

## 4. DataTables Server-Side, ECharts y PDFs

- **Tablas server-side (`AjaxDatatable`):** exponer endpoint JSON compatible con DataTables v2 (`draw`, `start`, `length`, `search[value]`, `order[...]`) respaldado por query SQL paginada e indexada (`pg_trgm` / `tsvector`), devolviendo badges y menús de acción consistentes sin queries N+1.
- **Gráficos:** usar **Apache ECharts** (licencia Apache 2.0) alimentado por endpoints JSON agregados desde SQL; no introducir librerías de gráficos con licencia comercial restrictiva.
- **Generación de PDFs desde HTML/CSS:** como Go no posee un equivalente nativo completo de CSS Paged Media tipo WeasyPrint, renderizar HTML con `templ` y delegar la conversión a PDF a un sidecar/servicio **Gotenberg** (Chromium headless) vía `multipart/form-data` con timeout acotado.
