---
name: react-next-core
description: >-
  Estándar React + Next.js (Pages Router, Nx, RTK Query, Formik/Yup, TS 7.1, Bun): rutas, auth
  multi-tenant, API, ESLint, Jest/Cypress y Docker. Usar en frontend React/Next.js.
---

# react-next-core — Estándar Unificado de Frontend React + Next.js

Guía transversal para frontends construidos sobre **monorepo Nx 24+ + Next.js (Pages Router) + React 19 + TypeScript 7.1 (*side-by-side*) + Redux Toolkit (RTK Query) + Formik/Yup + Bun 1.5+**, con soporte opcional de librerías compartidas estilo `react-general-utils`.

## Reglas no negociables

1. **Idioma:** Toda la prosa, documentación, comentarios de código (`//`, `/* */`), mensajes de commit, PRs y textos visibles de UI van en **español**. Todos los identificadores de código (componentes, tipos TS, hooks, funciones, nombres de archivo y rutas internas/API) van en **inglés** (salvo rutas públicas orientadas al usuario final en español cuando el dominio lo requiera).
2. **Arquitectura Nx de 6 librerías y patrón dual-file:** `apps/<app>/pages/` contiene únicamente *thin wrappers* (`AppAsyncComponent` + `getServerSideProps`); el contenido real vive en `libs/pages/src/`. Imports entre librerías estrictamente por alias (`@pages/*`, `@components/*`, `@components-commons/*`, `@redux/*`, `@services/*`, `@utils/*`), jamás rutas relativas cruzadas. Prohibido `await import('@components/…')` desde `apps/<app>/pages/` (rompe `@nx/enforce-module-boundaries` en toda la app).
3. **Routing, sesión y seguridad:** Segmentos dinámicos siempre `[uuid]` (nunca `[pk]`/`[id]`, salvo natural keys reales). Acceso al router en páginas vía HOC `withRouter` con destructuring inline en la firma; query params reactivos con `useQueryStates` (`nuqs`). Rutas de sesión en `/_auth/*` (reescritas a `/api/auth/*`; `/api/*` pertenece al backend en el balanceador). Páginas que reciben tokens de un solo uso jamás usan SSR ni parámetros de ruta (son estáticas y leen `#fragment` en cliente).
4. **Estado y RTK Query:** Una sola instancia `APIv1` + `injectEndpoints` + `axiosBaseQuery`. Toda query de listado/detalle con relaciones usa `FieldSelector<T>` (`as const satisfies`) y deriva tipos con `PickFromSchema`. Nunca `connect((state) => ({ currentStore: state }))`; usar `with<X>Actions` (`connect(null, …)`) por defecto y `getStoreState()` en handlers. Prohibido `redux-persist`. Loading UI usa `isQueryNavigating(isFetching, currentData)`, nunca `isFetching` a secas.
5. **Formularios (Formik + Yup):** En formularios de creación/edición con Formik, usar `withFormik` con orden estricto `withRouter → withAPIv1… → withFormik → Componente`, inputs con `withFormik={true}` por defecto, `<form noValidate>`, `RequiredFieldsNote` y `FormErrorFocus`. Pasar siempre props estables (constantes de módulo o `useCallback`) para no romper `React.memo`.
6. **ESLint y rendimiento:** Prohibidos barrel files (`no-barrel-files`), imports raíz de MUI (`mui-path-imports`), `motion.*` (usar `m.*` con `LazyMotion`), `sweetalert2` directo (usar fachada lazy) e `i18next` (usar micro-traductor propio). Respetar `eslint-plugin-react-hooks@7` (React Compiler) validando siempre con `bun run eslint` / `nx run <proyecto>:lint`. Toda optimización mide antes y después (`perf:bundle`/`perf:audit`).
7. **Pruebas en 3 capas:** Lógica pura en Jest (`<archivo>.spec.ts` junto al módulo, con trinquete de cobertura); componentes del store/UI en Cypress component; pantallas y modales en Cypress E2E sin backend (`cy.mockApi` + `ssrMockServer` en `:8000` + JWT firmado). Pantalla nueva o modal nuevo ⇒ spec en el mismo cambio (`check:e2e`). Durante el desarrollo correr solo los tests afectados; suites completas solo al cerrar el alcance.
8. **Docker, build-time vs runtime, limpieza y secretos:** Build multi-stage `BUILD_STANDALONE=true` con `--excludeTaskDependencies`, **Bun** pineado (`oven/bun:X.Y.Z-alpine`), `bunfig.toml` (`minimumReleaseAge = 86400`), `USER node` + `NODE_OPTIONS="--max-old-space-size=384"` (en límites de `512Mi`), exclusión obligatoria de `.env*` en `.dockerignore` y `--provenance=false`. `NEXT_PUBLIC_*` se incrustan en compilación (nunca dejar `NEXT_PUBLIC_ROOT_DOMAIN` vacío en producción); secretos de runtime únicamente en Secret Manager vía `env-secrets.mjs`. Nunca leer, imprimir ni commitear valores secretos. Si se construyen imágenes o levantan contenedores/volúmenes Docker paralelos a los del usuario (worktrees, E2E/Jest en contenedor, dry-runs), detenerlos y eliminarlos al finalizar sin tocar los del usuario.
9. **Control de cambios y documentación:** Commits `[TIPO]: descripción` en español, sin trailer `Co-Authored-By` de IA, con pathspecs (nunca `git add -A`) y solo cuando el usuario lo solicita explícitamente. Toda actualización a `engineering-standards` o a las skills globales instaladas requiere **aprobación explícita del usuario**; el agente de turno puede recomendar actualizaciones cuando detecte patrones reutilizables o desfases. Toda convención o gotcha descubierto se documenta en `docs/` del proyecto en el mismo cambio.
10. **Trabajo cross-stack (frontend ↔ backend Django ↔ mobile):** Cuando desde un repositorio frontend necesites revisar, diseñar o modificar el backend Django hermano (endpoints, serializers, `FieldSelector`/campos dinámicos, permisos `operation_id`, cookies/JWT o fixtures E2E), **debes activar `django-core` y `django-api-saas` (o `django-monolith`)** en lugar de inferir convenciones del backend. Para diseño UI/MUI, tablas, modales y `ux-review`, activar también `react-mui-ui`; si convive con una app móvil Flutter hermana, activar `flutter-core` y `flutter-ui`.

## Estructura estándar del monorepo Nx

```text
apps/
  <app>/                 # Next.js (Pages Router): pages/, proxy.ts, next.config.js, public/
  <app>-e2e/             # Suite Cypress E2E: src/e2e/, fixtures/, plugins/, support/
libs/
  components/commons/    # Componentes atómicos sin @redux (@components-commons/*)
  components/components/ # Layout, overlays, features cross-página (@components/*)
  pages/                 # Componentes de página y sub-componentes locales (@pages/*)
  redux/                 # Store, slices, APIv1 RTK Query y @types (@redux/*)
  services/              # Micro-i18n y servicios livianos (@services/*)
  utils/                 # Funciones puras, tema, auth, SEO, error-reporting (@utils/*)
scripts/                 # Guardas check:*, env-secrets.mjs, e2e-shards.mjs, perf/*
```

## Convenciones de nombres rápidas

| Elemento | Convención | Ejemplo |
|---|---|---|
| Componentes / páginas | `PascalCase` (inglés), `function declaration` | `OrdersListPage`, `OrderHeader` |
| Subcarpetas locales | `components/` (nunca `_components/`) | `libs/pages/src/orders/components/` |
| Segmento dinámico URL | Siempre `[uuid]` (salvo natural key real) | `apps/web/pages/orders/[uuid].tsx` |
| Endpoints RTK Query | `libs/redux/src/api/v1/<domain>/<entity>.ts` | `useGetOrdersQuery`, `withAPIv1Order` |
| Tipos de API | `<Entity>Type`, `<Entity>CreateType`, `<Entity>UpdateType` | `OrderType`, `OrderUpdateType` |
| Selectores de campos | `<ENTITY>_<SCOPE>_FIELDS` + `PickFromSchema` | `ORDER_LIST_FIELDS`, `OrderRowType` |

## Mapa de referencias (`references/`)

Antes de implementar o revisar cualquier área, leer la referencia correspondiente:

| Si la tarea involucra... | Leer archivo |
|---|---|
| Monorepo Nx de 6 libs, Pages Router dual-file, `proxy.ts`, `/_auth/*`, `BackLink`, `usePageLabel`, scroll restoration y `nuqs` | [references/nx-and-routing.md](references/nx-and-routing.md) |
| RTK Query, `FieldSelector`, `PickFromSchema`, `transformResponse`, `PaginationOrderType`, `axiosBaseQuery`, `handleErrors`, slices vs estado local y por qué no usar `redux-persist` | [references/redux-and-rtk.md](references/redux-and-rtk.md) |
| `withFormik` (orden de HOCs), esquemas Yup, `cleanDeepEmptyValues`, `FormErrorFocus`, `RequiredFieldsNote` y mapeo de errores 400 de DRF | [references/formik-and-validation.md](references/formik-and-validation.md) |
| Pirámide de pruebas en 3 capas (Jest + trinquete de cobertura, Cypress component, Cypress E2E con `ssrMockServer`, JWT firmado, 4 shards, `check:e2e`, CI) | [references/testing-and-e2e.md](references/testing-and-e2e.md) |
| ESLint (`no-barrel-files`, `mui-path-imports`, `simple-import-sort`, React Compiler), `LazyMotion` (`m.*`), imports dinámicos, micro-i18n `createTranslator`, presupuestos de bundle y `perf/audit.mjs` | [references/performance-and-eslint.md](references/performance-and-eslint.md) |
| Bun 1.5+ (`bun.lock`, `bunfig.toml`, `trustedDependencies`, migración desde `pnpm`) y TypeScript 7.1 *side-by-side* con `@typescript/typescript6` (Nx 24, `tsconfig` `bundler`, Cypress sin `baseUrl`, `bun check` vs `nx lint`) | [references/bun-and-typescript7.md](references/bun-and-typescript7.md) |
| Docker multi-stage standalone endurecido (`USER node`, `NODE_OPTIONS`, `.env*` fuera del contexto), Bun pineado, Cloud Build cache, Cloud Run + HTTPS LB, Secret Manager `env-secrets.mjs`, staging Cloud NAT y Proxmox Nginx+Brotli | [references/docker-and-gcp.md](references/docker-and-gcp.md) |
| Captura de errores del cliente (core lazy, saneo PII, canarios, `fetch keepalive`), SEO multi-tenant, GTM con consentimiento, `robots.txt` y `sitemap.xml` | [references/error-reporting-and-seo.md](references/error-reporting-and-seo.md) |
| Actualización segura de dependencias por tramos (Nx/Next/React/MUI/TS 7.1 *side-by-side*/ESLint/Cypress/Bun), commits `[TIPO]: desc` y PRs en 4 secciones alineados con `django-core` | [references/dependencies-and-git.md](references/dependencies-and-git.md) |
| Bootstrap paso a paso de un nuevo proyecto Nx + Next.js + MUI + Docker + `react-general-utils` (`transpilePackages`, `moduleResolution` y trampas comunes) | [references/project-bootstrap.md](references/project-bootstrap.md) |
