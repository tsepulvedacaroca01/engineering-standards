# Captura de Errores en Cliente y SEO Multi-Tenant

Arquitectura de reporte de errores del navegador hacia el backend (`ops-alerts`), saneo estricto de PII, transporte no bloqueante con `keepalive`, y estándar completo de SEO multi-tenant, consentimiento de analítica (GTM), `robots.txt` y `sitemap.xml`.

---

## 1. Captura de errores del cliente (`@utils/error-reporting/*`)

Sistema *best-effort*: jamás bloquea la UI, jamás lanza excepciones propias, jamás imprime en consola (`console.error` rompe los E2E) y jamás depende de que el backend responda.

### División eager vs lazy (impacto mínimo en el primer load)

- **Eager (~3 KB gzip en `_app.tsx`):** `reporter.ts` (fachada), `ignore.ts` (filtros de ruido), `rateLimit.ts`, `breadcrumbs.ts` (anillo de las últimas 30 migas en memoria sin sanear), `routePattern.ts`, `installBrowserCapture.ts`, `ErrorReportingInstaller`, `GlobalErrorBoundary`, `pages/_error.tsx` y el gancho en `axiosBaseQuery`.
- **Lazy (chunk separado, descargado solo al ocurrir el primer evento válido):** `reporterCore.ts` → `sanitize.ts`, `buildEvent.ts`, `transport.ts`, `accessToken.ts`.
  - Los `import()` dinámicos son **relativos dentro de `libs/utils`** (`./reporterCore`), nunca `@utils/...` desde otra librería (evita que `@nx/enforce-module-boundaries` marque toda `utils` como lazy).
  - Si un evento llega mientras el chunk se descarga, se encadena en la misma promesa conservando el orden.

### Qué se captura y qué se ignora

| `kind` | Origen | Regla |
|---|---|---|
| `exception` | `window.addEventListener('error')` | Errores no capturados en handlers, timers o scripts |
| `unhandled_rejection` | `window.addEventListener('unhandledrejection')` | Promesas rechazadas sin `catch` (si no es `Error`, solo copia claves, nunca valores) |
| `render_error` | `GlobalErrorBoundary` + `pages/_error.tsx` | Crashes de render con pantalla de recuperación («Algo salió mal» + «Recargar») |
| `http_error` | `axiosBaseQuery` | Solo **5xx** y **errores de red**; **nunca 4xx** ni `ERR_CANCELED` |

- **Migas (`breadcrumbs`, máx. 30):** `navigation` (`{ from, to }` con patrón de ruta), `click` (solo `tag`, `id`, `data-testid`; **nunca texto visible**), `http` (método, patrón de endpoint `/api/v1/orders/:id/`, status, duración; **nunca cuerpos ni headers**).
- **Ruido ignorado antes de bajar el chunk:** `ResizeObserver loop…`, `Script error.` sin stack, extensiones del navegador (`chrome-extension://`, `moz-extension://`), `AbortError`/`CanceledError`, errores del propio reporter y llamadas al endpoint de ingesta (evita bucles).
- **Límites locales:** 1 evento por huella local por minuto + tope global de 20 eventos/minuto.
- **No-op bajo Cypress:** si `'Cypress' in window` y no está activado explícitamente `window.__e2eErrorReporting = true`, el reporter no hace nada.

### Saneo de PII (defensa en profundidad + corpus de canarios)

El backend vuelve a sanear todo, pero el navegador sanea **antes** de emitir red (`@utils/error-reporting/sanitize`):
1. **Por clave (case-insensitive):** `password`, `secret`, `token`, `authorization`, `cookie`, `apikey`, `jwt`, `refresh`, `csrf`, `session`, `credential`, `signature`, `private`, `cvv`, `pin`, `rut`, `dni`, `key`, `auth`, `card`, `access`, `otp` → `[Filtrado]`.
2. **Por valor en todo string (mensaje, stack, migas, URL):** JWT (`eyJ…`), `Bearer`/`Basic`, headers `Cookie`/`Set-Cookie`, pares `clave=valor` sensibles, credenciales en URL, tarjetas (Luhn), RUT/IDs nacionales, correos (`m***@dominio.cl`), tokens opacos/hex largos y **todo valor de query string** fuera de una lista blanca (`page`, `page_size`, `limit`, `offset`, `ordering`, `tab`, `status`, `type`, `sort`).
3. **Decodificación por segmento en URL:** decodificar cada segmento (`decodeURIComponent`) antes de sanear (un correo codificado en `/users/edit/ana%40ejemplo.cl` debe quedar enmascarado).
4. **Compatibilidad regex:** prohibido usar *lookbehind* (`(?<=...)`), rompe Safari < 16.4 y falla al parsear el bundle.
5. **Corpus de canarios (`canaries.ts` + `sanitize.spec.ts`):** suite Jest con secretos sintéticos (JWT, tarjetas, correos, tokens, entradas hostiles de 12 KB para descartar ReDoS) que verifica que ninguno aparece en la salida. Todo patrón sensible nuevo se agrega primero al corpus.

### Transporte no bloqueante (`transport.ts`)

- `enqueue()` solo inserta en una cola en memoria (tope 50 eventos) y retorna de inmediato sin esperar red.
- Envío en `requestIdleCallback` (timeout 2 s, fallback `setTimeout` en Safari) en lotes de ≤ 10 eventos / ≤ 30 KB autenticado (≤ 5 eventos / ≤ 15 KB anónimo); cada evento acotado a ≤ 12 KB recortando primero migas antiguas y luego stack.
- **`fetch` con `keepalive: true`** y `AbortController` de 3 s + timeout de respaldo, `credentials: 'omit'`, `Authorization: Bearer <access>` (solo si al JWT le quedan > 30 s de vida; si responde `401`, reintenta 1 vez sin `Authorization`).
- **Nunca usar `APIv1`/`axiosBaseQuery`** (evita loops y refreshes de sesión) ni **`navigator.sendBeacon`** (no permite header `Authorization`).
- Al disparar `pagehide` o `visibilitychange === 'hidden'`, vacía la cola con un único intento `keepalive`.
- `release` proviene de `NEXT_PUBLIC_APP_VERSION` (SHA corto del commit horneado en el `Dockerfile`).

---

## 2. SEO multi-tenant, consentimiento y rastreadores

En plataformas multi-tenant, **solo el dominio raíz de producción** (`https://www.ejemplo.cl`) se indexa. Todo subdominio de tenant (`acme.ejemplo.cl`), staging y desarrollo quedan bloqueados a buscadores.

### Política por host

| Host | Indexación | `X-Robots-Tag` (desde `proxy.ts`) | `robots.txt` | `sitemap.xml` |
|---|---|---|---|---|
| **Raíz producción** (`www.ejemplo.cl`) | Solo rutas en `INDEXABLE_PATHS` (`/`, `/planes`, legales) | Ausente en `INDEXABLE_PATHS`; `noindex, nofollow` en el resto (`/registro`, `/acceder`, avisos) | `Allow: /` + `Disallow:` de `/api/`, `/_auth/`, `/registro`, `/acceder` + `Sitemap:` | Solo `INDEXABLE_PATHS` con canonical absoluto |
| **Apex producción** (`ejemplo.cl`) | Redirect `308` → `https://www.ejemplo.cl` | — | — | — |
| **Tenant** (`acme.ejemplo.cl`) | **Nunca** | `noindex, nofollow` en **toda** respuesta | `User-agent: *` / `Disallow: /` | `404` |
| **Staging / local / preview** | **Nunca** | `noindex, nofollow` en **toda** respuesta | `User-agent: *` / `Disallow: /` | `404` |

- **Defensa en profundidad en tenants:** mantener `Disallow: /` + `X-Robots-Tag: noindex, nofollow`. Además, usar una lista blanca literal `PRODUCTION_SITE_HOST` para que un deploy mal configurado nunca indexe staging o una URL `*.run.app`.
- **`robots.txt` y `sitemap.xml` como páginas de Next (`pages/robots.txt.ts`, `pages/sitemap.xml.ts`):** jamás bajo `/api/` (pertenece a Django); excluidos del matcher autenticado de `proxy.ts` para responder por `Host` sin sesión.

### Metadatos, canonical y JSON-LD

- **`next-seo.config.ts` + `mergeSeo(defaultSEO, SEO)` en `_app.tsx`:** nunca hacer spread superficial `{ ...defaultSEO, ...SEO }` (sobrescribe `openGraph` completo y duplica canonical). `mergeSeo` fusiona un nivel más profundo, aplica `titleTemplate` sin duplicar el nombre de marca y garantiza una sola etiqueta `canonical`, `og:image`, `description` y `title`.
- **Canonical:** siempre absoluto, sin query ni fragmento, sin `/` final salvo en la raíz (`/`).
- **Helper explícito por página pública:** toda ruta pública declara `SEO: seoFor(PUBLIC_PAGE_COPY.x)` (indexable) o `SEO: noindexSeo({ title })` (transaccional / token de un solo uso). `pnpm run check:seo` valida consistencia contra `INDEXABLE_PATHS` y verifica que `public/images/og-*.png` exista (1200×630, ≤ 150 KB).
- **SSR en páginas públicas con precios/catálogo (`/planes`):** usar `getServerSideProps` con fetcher cacheado en memoria por instancia (TTL 60 s, timeout 2 s, fallback stale 15 min, fail-open sin 500), sembrar RTK Query (`upsertQueryData`) para cero GET duplicados y responder `Cache-Control: public, s-maxage=60, stale-while-revalidate=300`.
- **JSON-LD (`application/ld+json`):** estructurar `Organization`, `FAQPage`, `SoftwareApplication`/`Offer` (siempre alimentado por el catálogo real, nunca precios hardcodeados) y `BreadcrumbList`; validado con `JSON.parse` en E2E.

### Google Tag Manager y banner de consentimiento

1. **Una única función de autorización (`shouldLoadAnalytics`):** exige (a) `NEXT_PUBLIC_GTM_ID` válido (`/^GTM-[A-Z0-9]{4,12}$/`), (b) host de producción raíz (**nunca** tenant ni staging), (c) ruta explícitamente permitida (ej. `/` y `/planes`; **jamás** `/registro`, `/recuperar-contrasena` ni rutas con tokens), y (d) consentimiento aceptado.
2. **Carga estrictamente opt-in:** GTM (`next/script`) **no se descarga ni ejecuta** hasta que la persona pulsa «Aceptar». Sin `<noscript>` iframe (ignoraría el consentimiento y el host).
3. **Chunk diferido:** si `NEXT_PUBLIC_GTM_ID` está vacío (dev, staging), el componente ni siquiera descarga el chunk del banner ni del script (0 KB en primer load).
4. **UX accesible y cero CLS del banner:**
   - Barra fija inferior de borde a borde (`position: fixed`), ubicada en el DOM justo tras el `SkipLink` (accesible por teclado antes del contenido, sin robar el foco, `section` nombrada y no modal).
   - Botones «Aceptar» y «Rechazar» con el **mismo peso visual** (≥ 44 px), más enlace a `/politica-privacidad`.
   - Publica su altura real en la variable CSS `--site-consent-height` (con `ResizeObserver`) para que el pie y elementos flotantes reserven espacio y nada quede tapado.
   - Guarda la elección en cookie propia de primera parte (`Max-Age=31536000`, `Path=/`, `SameSite=Lax`, `Secure` en HTTPS, sin `Domain` compartido) y expone «Preferencias de cookies» en el pie para revocarla.
