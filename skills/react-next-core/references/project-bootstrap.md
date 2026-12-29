# Inicialización de un Nuevo Proyecto Nx + Next.js + MUI + Docker

Guía paso a paso para arrancar un frontend limpio alineado con `react-next-core` y `react-mui-ui`, integrando librerías compartidas tipo `react-general-utils` y evitando las trampas habituales de Nx, TypeScript, MUI, Next.js y Docker.

---

## 1. Matriz de decisión inicial

| Dimensión | Decisión estándar | Qué implica desde el día 1 |
|---|---|---|
| **Router de Next.js** | **Pages Router** | Dual-file (`apps/<app>/pages/` + `libs/pages/src/`), `next-redux-wrapper`, `nuqs/adapters/next/pages`, `proxy.ts`. |
| **Tenancy** | **Single-tenant** vs **Multi-tenant** | Multi-tenant exige `NEXT_PUBLIC_ROOT_DOMAIN` obligatorio en build-time, `proxy.ts` con detección de subdominio, `robots.txt`/`sitemap.xml` por host y cookies sin `Domain` compartido. |
| **Gestor de paquetes** | **Bun 1.5+** (`bun.lock`, `bunfig.toml`, `trustedDependencies`) | `"cli": { "packageManager": "bun" }` en `nx.json`, `minimumReleaseAge = 86400` en `bunfig.toml` y `.nvmrc` con Node LTS (`24.24.0`). Ver [`bun-and-typescript7.md`](bun-and-typescript7.md). |
| **Librería compartida** | **`@<ORG>/react-general-utils`** (opcional) | Subpath exports ESM+CJS+`.d.ts`, sin barrels; requiere `transpilePackages` si entrega JSX/MUI o estilos y autenticación BuildKit `--mount=type=secret,id=npmrc`. |
| **Despliegue** | **Cloud Run (GCP)** o **Proxmox (Nginx+Brotli)** | Ambos usan `BUILD_STANDALONE=true` (`output: 'standalone'`); en Proxmox fijar `compress: false`. |

---

## 2. Paso a paso de creación del workspace

### Paso 1 — Crear workspace Nx + Next.js y las 6 librerías

```bash
bunx create-nx-workspace@latest mi-proyecto \
  --preset=next --appName=web --style=none --packageManager=bun --nxCloud=skip

cd mi-proyecto
# Generar las 6 librerías estándar (ajustar bundler/unitTestRunner según versión de Nx)
bunx nx g @nx/react:lib libs/components/commons --name=components-commons --unitTestRunner=none
bunx nx g @nx/react:lib libs/components/components --name=components-components --unitTestRunner=jest
bunx nx g @nx/react:lib libs/pages --name=pages --unitTestRunner=jest
bunx nx g @nx/react:lib libs/redux --name=redux --unitTestRunner=none
bunx nx g @nx/js:lib libs/services --name=services --unitTestRunner=none
bunx nx g @nx/js:lib libs/utils --name=utils --unitTestRunner=jest
```

> Eliminar los `index.ts` barrel autogenerados en las librerías de UI y código fuente (incompatible con `no-barrel-files`).

### Paso 2 — Configurar `tsconfig.base.json` y aliases

```json
{
  "compileOnSave": false,
  "compilerOptions": {
    "rootDir": ".",
    "sourceMap": true,
    "declaration": false,
    "moduleResolution": "bundler",
    "esModuleInterop": true,
    "target": "es2022",
    "module": "esnext",
    "lib": ["es2022", "dom", "dom.iterable"],
    "skipLibCheck": true,
    "skipDefaultLibCheck": true,
    "paths": {
      "@components-commons/*": ["./libs/components/commons/src/*"],
      "@components/*": ["./libs/components/components/src/*"],
      "@pages/*": ["./libs/pages/src/*"],
      "@redux/*": ["./libs/redux/src/*"],
      "@services/*": ["./libs/services/src/*"],
      "@utils/*": ["./libs/utils/src/*"]
    }
  },
  "exclude": ["node_modules", "tmp"]
}
```

> **Sobre `moduleResolution`:** en proyectos nuevos usar **`"bundler"`** (y omitir `baseUrl`, prefijando los `paths` con `./`). Esto habilita el tipado nativo de `exports` subpaths en `package.json` (`next-seo/pages`, `@<ORG>/react-general-utils/*`) sin necesidad de `// @ts-ignore` ni `ignoreDeprecations: "6.0"`, dejando el proyecto listo para TypeScript 7. Si heredas un repo antiguo con `moduleResolution: "node"`, ver `typesVersions` en la skill `react-library`.

### Paso 3 — Instalar dependencias base y librería compartida

```bash
# Runtime principal
bun add next react react-dom \
  @mui/material @mui/icons-material @mui/system @mui/x-date-pickers \
  @emotion/react @emotion/styled @emotion/cache \
  @reduxjs/toolkit react-redux redux next-redux-wrapper \
  axios cookies-next dayjs formik yup framer-motion jose multipart-object next-seo nuqs \
  sweetalert2 sweetalert2-react-content

# Tooling, TS 7.1 side-by-side, lint y testing
bun add -D @typescript/native@npm:typescript@7.1.2 typescript@npm:@typescript/typescript6@6.0.2 \
  @types/react @types/react-dom @types/node \
  eslint eslint-config-next @next/eslint-plugin-next typescript-eslint \
  eslint-plugin-mui-path-imports eslint-plugin-no-barrel-files \
  eslint-plugin-simple-import-sort eslint-plugin-unused-imports \
  eslint-plugin-react eslint-plugin-react-hooks \
  jest ts-jest @types/jest cypress mockttp playwright-core @svgr/webpack husky
```

#### Integración de `@<ORG>/react-general-utils`

1. **Canal recomendado (tarballs `.tgz` en GitHub Releases, sin tokens):** instalar la URL del release público en `package.json` (100 % compatible con `bun install --frozen-lockfile` y Docker/Cloud Build sin secretos).
2. **Canal alternativo (GitHub Packages):** configurar `@<ORG>:registry=https://npm.pkg.github.com` y el PAT `read:packages` únicamente en `~/.npmrc` (jamás commitear tokens) e instalar con `bun add @<ORG>/react-general-utils`.
3. Agregar el paquete a `transpilePackages` en `apps/web/next.config.js` si expone componentes React/MUI o estilos ESM que Next deba transpilar junto con MUI.

### Paso 4 — Configurar `apps/web/next.config.js`

Puntos obligatorios en `next.config.js`:
- **Guard de build standalone:** lanzar error si `process.env.BUILD_STANDALONE === 'true'` y falta `NEXT_PUBLIC_ROOT_DOMAIN`.
- `output: process.env.BUILD_STANDALONE === 'true' ? 'standalone' : undefined`.
- `reactStrictMode: true`, `images: { unoptimized: true }`, `productionBrowserSourceMaps: process.env.PERF_SOURCEMAPS === 'true'`.
- `transpilePackages`: incluir `@mui/material`, `@mui/icons-material`, `@mui/system`, `@mui/x-date-pickers` y `@<ORG>/react-general-utils` (si se usa).
- `modularizeImports` (con `preventFullImport: true` para `@mui/material`, `@mui/icons-material`, `lodash`) + `experimental.optimizePackageImports`.
- `rewrites()`: `/_auth/:path*` → `/api/auth/:path*` y `/favicon.ico` → `/favicon/favicon.ico`.
- `headers()`: `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer` + `Cache-Control: no-store` en rutas con tokens, y caché de 1 día en `/logos|favicon|images/*`.
- `turbopack.root: path.join(__dirname, '../../')` (imprescindible en monorepo Nx para resolver módulos desde la raíz) + regla `*.svg` con `@svgr/webpack`.

### Paso 5 — Configurar `_app.tsx`, `_document.tsx` y `proxy.ts`

1. **`_document.tsx`:** `<html lang="es-CL">`, integración SSR de Emotion (`createEmotionServer` + `createEmotionCache`) y lectura de cookie `color_mode` para evitar parpadeo de tema oscuro.
2. **`_app.tsx`:** cadena de providers `CacheProvider → ColorModeProvider → Provider (storeWrapper.useWrappedStore) → LocalizationProvider (AdapterDayjs, es) → Head (mergeSeo) → NuqsAdapter → LazyMotion (domAnimation) → ErrorReportingInstaller → AppProvider → GlobalOverlays + NavigationOriginTracker + ScrollRestorationTracker + GlobalErrorBoundary → Component`.
3. **`proxy.ts`:** verificación JWT (`jose`), multi-tenant, `ROUTE_PERMISSION_RULES`, `X-Robots-Tag` y redirecciones públicas.
4. **Rutas de sesión (`pages/api/auth/{session,refresh,logout}.ts`):** accesibles solo vía `/_auth/*`, validación same-origin CSRF y escritura de cookies con `getSessionCookieOptions` (`refresh` HttpOnly).

### Paso 6 — Configurar ESLint, Jest, Cypress, Docker y documentación

1. **`eslint.config.mjs`:** copiar la configuración base (`no-barrel-files`, `mui-path-imports`, `simple-import-sort`, `unused-imports`, `consistent-type-imports`, `RESTRICTED_SYNTAX`). Recordar re-aplicar `RESTRICTED_SYNTAX` en los `eslint.config.mjs` de cada lib después de `nx.configs['flat/react']`.
2. **Jest:** crear `jest.config.ts` en `libs/utils` (con `collectCoverageFrom` sobre todo `src/` y `coverageThreshold` inicial) y `libs/pages`; no crear `jest.config.ts` vacío en `apps/web` (haría fallar `nx run-many -t test`).
3. **Cypress E2E:** configurar `apps/web-e2e` con `chromeWebSecurity: true`, `signSession`, `ssrMockServer` (`mockttp` en `:8000`), `cy.mockApi` con catch-all estricto y `scripts/check-e2e-coverage.mjs`.
4. **Docker + CI:** agregar `docker/production/app-react/Dockerfile`, `.dockerignore`, `cloudbuild.yaml`, `scripts/deploy.sh`, `scripts/env-secrets.mjs`, `.github/workflows/CI_pull_request.yml` y `apps/web/.env.template` (solo nombres/valores de dev).
5. **Documentación del repo:** crear `AGENTS.md` (≤ 12 KB declarando skills `react-next-core` y `react-mui-ui`), `CLAUDE.md` (`@AGENTS.md`) y `docs/00-project.md`.

---

## 3. Trampas frecuentes al iniciar un proyecto

| Trampa | Síntoma | Prevención / solución |
|---|---|---|
| **Referenciar `tsconfig.spec.json` en `tsconfig.json` de una lib** | `nx run-many -t typecheck` falla con `TS5069` o hasher de Nx falla con glob inválido `!node_modules/**/*` | Quitar la referencia al `tsconfig.spec.json` (y al de Cypress) del `tsconfig.json` de la lib. |
| **Falta `turbopack.root` en monorepo Nx** | Next/Turbopack no encuentra módulos instalados en la raíz del workspace | Declarar `turbopack: { root: path.join(__dirname, '../../') }` en `next.config.js`. |
| **Olvidar `transpilePackages` para MUI o librería interna** | `SyntaxError: Cannot use import statement outside a module` o error CSS en SSR | Incluir `@mui/*` y `@<ORG>/react-general-utils` en `transpilePackages`. |
| **`next-redux-wrapper` + `ctx` truthy en navegador** | Refresh 401 intenta leer cookie `refresh` (HttpOnly) desde el navegador y cierra la sesión | Distinguir SSR vs cliente con `typeof window === 'undefined'`, nunca `if (ctx)`. |
| **`styled-components` mezclado con Emotion** | Dependencias muertas o estilos duplicados en Turbopack | Usar exclusivamente **Emotion** (`@emotion/react` + `@emotion/styled`), el motor por defecto de MUI. |
| **`chromeWebSecurity: false` (default de Nx Cypress)** | `POST /_auth/session` responde `403` en E2E porque Chrome omite header `Origin` | Fijar explícitamente `chromeWebSecurity: true` en `cypress.config.ts`. |
| **Ejecutar `BUILD_STANDALONE=true` sin `NEXT_PUBLIC_ROOT_DOMAIN`** | Todos los tenants muestran la landing y `/acceder` da 404 | Mantener el guard hard-fail en `next.config.js` y pasar `_ROOT_DOMAIN` desde `deploy.sh`. |
| **Probar solo `bunx eslint archivo.tsx`** | Pasa en local y falla en CI por reglas de React Compiler o boundaries de Nx | Validar siempre con `bun run eslint` o `bunx nx run <proyecto>:lint`. |
