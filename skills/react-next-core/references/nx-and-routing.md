# Monorepo Nx, Routing Pages Router, Proxy y Navegación

Convenciones de estructura de librerías Nx, patrón de doble archivo en Next.js Pages Router, middleware/proxy multi-tenant (`proxy.ts`), rutas de sesión `/_auth/*`, navegación lógica (`BackLink`) y restauración de scroll.

---

## 1. Arquitectura de 6 librerías en Nx

```text
apps/
  <app>/                    # Next.js Pages Router (thin wrappers, proxy.ts, _app.tsx, _document.tsx)
  <app>-e2e/                # Cypress E2E
libs/
  components/commons/       # Átomos UI puros, sin lógica de negocio ni @redux (@components-commons/*)
  components/components/    # Layout, overlays, features compartidos entre >= 2 páginas (@components/*)
  pages/                    # Componentes de página y sub-componentes locales (@pages/*)
  redux/                    # Store, slices, RTK Query APIv1 y tipos de API (@redux/*)
  services/                 # Micro-i18n y servicios livianos (@services/*)
  utils/                    # Utilidades puras, tema, auth, SEO, navegación, errores (@utils/*)
```

### Reglas de límites entre módulos (`@nx/enforce-module-boundaries`)

1. **Dependencias unidireccionales:** `@components-commons/*` **nunca** importa `@redux/*` ni `@components/*` (crearía ciclos). `@components/*` **nunca** importa `@pages/*`.
2. **Dentro de `libs/components/components/src/**`:** usar siempre **imports relativos** para otros archivos de esa misma librería (`../../filters/RangeFilter`), nunca el alias `@components/*` (reservado para consumidores externos). Los aliases que cruzan librerías (`@components-commons/*`, `@redux/*`, `@utils/*`) sí se mantienen.
3. **Prohibido `await import('@components/…')` desde `apps/<app>/pages/**`:** los imports dinámicos en `getServerSideProps` solo pueden apuntar a `@pages/*`. Apuntar dinámicamente a `@components/*` hace que Nx marque la librería entera como *lazy-loaded* y dispare decenas de errores `Static imports of lazy-loaded libraries are forbidden` al ejecutar `nx run <app>:lint`. Usar import estático arriba para constantes de `@components/*`.
4. **Shared vs page-local:**
   - Usado por 1 sola página → `libs/pages/src/<route>/components/` (nunca `_components/`, `__shared/` ni prefijos inventados).
   - Usado por ≥ 2 páginas → promover con `git mv` a `libs/components/components/src/<feature>/` + `<feature>/components/` (`tokens.ts`, `types.ts`). Misma regla para hooks orquestadores de UI.
   - Si un componente supera ~300 líneas, evaluar división; > 500 líneas, dividir en sub-componentes.
   - Los modales siempre viven en `libs/components/components/src/modal/<domain>/`, nunca en `pages/<route>/components/`.

---

## 2. Patrón dual-file de Next.js Pages Router

Cada pantalla consta de **dos archivos**:

1. **Wrapper de ruta (`apps/<app>/pages/<route>/index.tsx` o `[uuid].tsx`):** *thin wrapper* con `AppAsyncComponent` (carga dinámica con `ssr: false` y skeleton de carga) + `getServerSideProps` (o `getStaticProps` en páginas estáticas).
2. **Componente de página (`libs/pages/src/<route>/index.tsx`):** lógica e interfaz real, declarada con `function` nombrada y `export default`.

### Wrapper estándar (página interna sin pre-fetch SSR)

```tsx
// apps/web/pages/orders/index.tsx
import type { WithProps } from '@components/layout/utils/@types/WithProps';
import AppAsyncComponent from '@components/layout/utils/AppAsyncComponent';
import AppLoader from '@components-commons/loader/app-loader/AppLoader';
import { storeWrapper } from '@redux/store';

const OrdersPage = AppAsyncComponent(
  () => import('@pages/orders').then((mod) => mod.default),
  () => <AppLoader variantSkeleton="dashboard" />,
);

export const getServerSideProps = storeWrapper.getServerSideProps<WithProps>(
  () => async () => ({
    props: {
      SEO: { title: 'MiApp - Ventas · Órdenes' },
      appLoader: { variantSkeleton: 'dashboard' },
    },
  }),
);

export default OrdersPage;
```

### Wrapper de detalle con SSR (`[uuid].tsx`)

```tsx
// apps/web/pages/orders/[uuid].tsx
import type { WithProps } from '@components/layout/utils/@types/WithProps';
import AppAsyncComponent from '@components/layout/utils/AppAsyncComponent';
import AppLoader from '@components-commons/loader/app-loader/AppLoader';
import { v1OrderEndpoints } from '@redux/api/v1/orders/order';
import { storeWrapper } from '@redux/store';
import { getFailedFetchResult } from '@utils/billing/getFailedFetchResult';

const OrderDetailPage = AppAsyncComponent(
  () => import('@pages/orders/[uuid]').then((mod) => mod.default),
  () => <AppLoader variantSkeleton="dashboard" />,
);

export const getServerSideProps = storeWrapper.getServerSideProps<WithProps>(
  (store) => async ({ req, query: { uuid } }) => {
    if (req.method === 'HEAD') return { notFound: true };

    const { ORDER_DETAIL_FIELDS } = await import('@pages/orders/[uuid]');
    const { isError, error } = await store.dispatch(
      v1OrderEndpoints.getOrder.initiate({
        pk: uuid as string,
        params: { query: ORDER_DETAIL_FIELDS },
      }),
    );

    // 404/red → notFound; 403 de cuenta restringida → redirect 307
    if (isError) return getFailedFetchResult(error);

    return {
      props: {
        SEO: { title: 'MiApp - Ventas · Detalle de orden' },
        appLoader: { variantSkeleton: 'dashboard' },
      },
    };
  },
);

export default OrderDetailPage;
```

### Reglas de rutas dinámicas y acceso al router

- **Segmento dinámico siempre `[uuid]`:** nunca `[pk]` ni `[id]`. Única excepción: natural keys reales no numéricos (`[slug]`, `[username]`). Cuando un natural key puede contener caracteres especiales (`@`, `+`, ej. correo como username), siempre codificar en el `href` con `encodeURIComponent` y pasar el valor **decodificado** a los endpoints que vuelven a codificarlo.
- **Traducción en la llamada al API:** leer `query: { uuid }` y pasar `{ pk: uuid as string }` al endpoint.
- **Acceso al router en páginas vía HOC `withRouter`:** no usar `useRouter()` en páginas. Destructurar siempre inline en la firma:
  ```tsx
  function OrderEditPage({ router: { push, query: { uuid } } }: PageProps) { ... }
  export default withRouter(withAPIv1Order(withFormik<PageProps, OrderUpdateType>({ ... })(OrderEditPage)));
  ```
  `withRouter` va siempre como wrapper **más externo** para que `mapPropsToValues` y `handleSubmit` de Formik reciban `router` en `props`.
- **Enlaces declarativos:** botones/iconos que navegan usan `<Link href="…">` de `@components-commons/link/Link`, nunca `onClick={() => push(...)}`.
- **Query params reactivos con `nuqs` (`NuqsAdapter` en `_app.tsx`):** usar `useQueryStates` con `queryParsers` constantes de módulo (`parseAsString`, `parseAsInteger`, etc.) en el cuerpo del componente. `router.query` queda solo para segmentos dinámicos (`[uuid]`) o callbacks de Formik fuera del cuerpo de hooks.
- **Páginas que reciben tokens de un solo uso (confirmación, recuperación de contraseña):** **nunca** usan SSR ni parámetros de ruta (`[token]`). Next serializa `query`/params en `<script id="__NEXT_DATA__">` (exponiendo el token en HTML y DOM). Usar página estática (`getStaticProps`) sin params, leer el token desde `#fragment` en cliente, limpiar la URL (`history.replaceState`) y enviarlo únicamente en el cuerpo de un `POST`. Si existen URLs heredadas con el token en path, servir una página puente estática desde `proxy.ts` (nunca un redirect 3xx de Next, que copia el `Location` en el cuerpo de la respuesta).

---

## 3. `proxy.ts` (Middleware Next.js) y rutas `/_auth/*`

En Next.js 16+, `apps/<app>/proxy.ts` actúa como proxy/middleware de borde antes de renderizar cualquier ruta.

### Responsabilidades de `proxy.ts`

1. **Resolución de host y multi-tenancy:**
   - Compara `hostname` contra `NEXT_PUBLIC_ROOT_DOMAIN` (en local, fallback `*.localhost`).
   - Dominio raíz (`ejemplo.cl` / `www.ejemplo.cl`): solo rutas públicas (landing, planes, registro, legales); rutas privadas o `/acceder` dan 404. En producción redirige apex → `www` con `308`.
   - Subdominio de tenant (`acme.ejemplo.cl`): verifica existencia/estado del tenant con prueba de control fail-open (`getTenantState`, caché acotada) y bloquea indexación (`X-Robots-Tag: noindex, nofollow`).
2. **Verificación JWT (`jose`) y refresco:**
   - Verifica la cookie `access` (ES256 con `JWT_PUBLIC_KEY` o HS256 en desarrollo). Si expiró y existe `refresh`, refresca contra el backend con `singleFlight` (evita tormentas de refresh concurrentes) y reescribe ambas cookies.
   - Si no hay sesión válida en ruta protegida → redirect 307 a `/acceder?next=<ruta>`.
3. **RBAC por permiso (`ROUTE_PERMISSION_RULES`):**
   - Toda ruta nueva declara sus permisos en `navConfig.ts` (o `UNLISTED_ROUTE_PERMISSION_RULES` si no aparece en sidebar), de modo que `ROUTE_PERMISSION_RULES` se mantenga alineado 1:1.
   - Los permisos llegan comprimidos en el claim JWT (`deflate-raw` + `base64url`) y coinciden 1:1 con los `operation_id` del backend.
   - Sin permiso suficiente → **404** (nunca 403, evita enumeración de rutas).
4. **Cuenta restringida por plan (`plan_access_only`):**
   - Decide por claim JWT o por consulta en vivo cacheada por tenant (TTL corto, p. ej. 30 s, single-flight, timeout ≤ 800 ms, **fail-open**). Redirige 307 a `/cuenta-restringida` antes de pintar.

### Cookies de sesión y rewrite `/_auth/*`

| Cookie | Accesible por JS | Uso | Quién la escribe |
|---|---|---|---|
| `access` | Sí (`httpOnly: false`) | Header `Authorization: Bearer <token>` al API | Solo servidor vía `/_auth/*` o `proxy.ts` |
| `refresh` | **No (`httpOnly: true`)** | Renovar sesión desde el servidor | Solo servidor (`getSessionCookieOptions`) |

- **Prohibido crear API routes de Next bajo `/api/*`:** el balanceador HTTPS / Nginx enruta `/api/*` y `/ws/*` al backend Django.
- **Solución estándar:** las rutas de sesión viven físicamente en `pages/api/auth/*`, pero se consumen exclusivamente en `/_auth/*` mediante `rewrites()` en `next.config.js`:
  ```js
  async rewrites() {
    return [
      { source: '/_auth/:path*', destination: '/api/auth/:path*' },
      { source: '/favicon.ico', destination: '/favicon/favicon.ico' },
    ];
  }
  ```
- Las rutas `/_auth/*` validan mismo origen (protección CSRF con `Origin`/`Referer`) y escriben cookies con `getSessionCookieOptions` (`SameSite=Lax`, `Secure` en HTTPS, sin `Domain` compartido entre tenants).

---

## 4. `BackLink`, pila de origen y restauración de scroll

### Navegación lógica «Volver a …» (`BackLink`)

- **Regla:** nunca escribir un «Volver a Órdenes» estático. Usar siempre `<BackLink fallbackHref="/orders" />` (`pnpm run check:navigation` detecta textos manuales).
- `NavigationOriginTracker` (montado en `_app.tsx`) registra cada transición interna en `sessionStorage` (pila de ≤ 20 entradas). Se limpia al llegar a `/acceder` o al abrir desde barra de direcciones (estado de módulo para sobrevivir remounts de `_app.tsx`).
- **Toda página de detalle llama `usePageLabel(title, entityType)`:** permite que otras páginas muestren «Volver a la orden ORD-1042» al navegar entre entidades enlazadas.
- Si el clic en `BackLink` coincide con la entrada previa del historial del navegador (`canUseBack`), usa `router.back()` para no inflar el historial (`A → B → A → B`); Ctrl/clic central funcionan como `<Link>` normal.
- **Pasos dentro del mismo detalle** (anterior/siguiente, cambio de pestaña) usan `router.replace` / `<Link replace>` para no tapar el origen. Formularios `crear`/`editar`, login y páginas de error nunca se registran como origen.

### Restauración de scroll asíncrona (`ScrollRestorationTracker`)

- La opción `experimental.scrollRestoration` de Next.js restaura una sola vez al cambiar la ruta, antes de que una tabla/lista cargue sus filas por RTK Query (el documento es aún corto y la posición se pierde).
- `ScrollRestorationTracker` (en `_app.tsx`):
  1. Guarda `window.scrollY` por `path + query` en `routeChangeStart` (ignorando cambios `shallow`) y en `pagehide`.
  2. Distingue retorno del navegador mediante `Router.beforePopState` (un listener `popstate` propio llegaría después de `routeChangeStart`), y retorno desde `BackLink` mediante `requestScrollRestore()`.
  3. Al volver, espera con `restoreScrollWhenReady(position, isPageLoading)` hasta que no haya skeletons ni queries pendientes en Redux (`hasPendingQueries(store.getState())`) antes de aplicar el scroll. Ignora URLs con `#hash`.
