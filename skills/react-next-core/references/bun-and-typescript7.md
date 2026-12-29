# Bun 1.5+ y TypeScript 7.1 *side-by-side* en Monorepos Nx 24+

Patrón oficial para adoptar **Bun 1.5+** como gestor de paquetes/ejecutor de scripts y **TypeScript 7.1** (compilador nativo en Go) en modo *side-by-side* con `@typescript/typescript6` dentro de un monorepo **Nx 24+ + Next.js (Pages Router) + React 19 + ESLint 10 + Jest + Cypress**, sin romper plugins que todavía consumen la API JS clásica de TypeScript.

---

## 1. Bun 1.5+ en monorepos Nx 24+

### Archivos estándar del workspace

| Archivo | Propósito |
|---|---|
| `bun.lock` | Lockfile JSONC v2 determinista (reemplaza `pnpm-lock.yaml`). |
| `bunfig.toml` | Endurecimiento *supply-chain*: `minimumReleaseAge = 86400` (cooldown de 24 h) y `minimumReleaseAgeExcludes` para hotfixes urgentes. |
| `package.json` → `trustedDependencies` | Lista blanca mínima de paquetes nativos autorizados a ejecutar *postinstall* (`@parcel/watcher`, `@swc/core`, `core-js-pure`, `cypress`, `esbuild`, `nx`, `sharp`, `unrs-resolver`, etc.). |
| `nx.json` → `"cli": { "packageManager": "bun" }` | Declara Bun como gestor del workspace para `nx migrate`, `nx graph` y generadores. |
| `.gitignore` | Ignorar `*.bun-check.tsbuildinfo` (caché incremental de `bun check`). |
| `.nvmrc` | Versión LTS exacta de Node.js usada por CI, Dockerfiles y `nvm use` (p. ej. `24.24.0`). |

Ejemplo mínimo de `bunfig.toml`:

```toml
# Cooldown de supply-chain de 24 h antes de aceptar nuevas versiones publicadas
[install]
minimumReleaseAge = 86400
minimumReleaseAgeExcludes = []
```

### Migración segura desde `pnpm`

1. Ejecutar **`bun pm migrate`** primero para convertir `pnpm-lock.yaml` → `bun.lock` **preservando versiones exactas** (evita que una instalación limpia suba dependencias con rangos `^`).
2. Ejecutar `bun install --frozen-lockfile` y verificar que `bun.lock` no tenga diffs inesperados.
3. Añadir `"cli": { "packageManager": "bun" }` en `nx.json`, `bunfig.toml`, `trustedDependencies` en `package.json` y `*.bun-check.tsbuildinfo` en `.gitignore`.
4. Retirar `pnpm-lock.yaml`, `pnpm-workspace.yaml` y `.npmrc` solo cuando CI, Dockerfiles y scripts locales ya usen Bun.
5. Actualizar la imagen base de CI y Docker (`oven-sh/setup-bun@v2` en GitHub Actions y `oven/bun:X.Y.Z-alpine` en `Dockerfile`).

### Qué reemplaza Bun 1.5 y qué mantener

| Capacidad | Herramienta recomendada | Motivo |
|---|---|---|
| Instalación y lockfile | **Bun (`bun install --frozen-lockfile`)** | Reemplaza `pnpm install`; instalación y caché mucho más rápidos. |
| Scripts y binarios locales | **Bun (`bun run`, `bunx`)** | Reemplaza `pnpm run` / `pnpm exec` con menor arranque. |
| Chequeo rápido de tipos (dev) | **Bun (`bun check -p apps/web/tsconfig.json`)** | Embebe TypeScript 7 nativo con caché incremental (`*.bun-check.tsbuildinfo`). |
| Typecheck del monorepo (CI) | **Nx + TS 7.1 (`bun run typecheck`)** | Invoca `node_modules/.bin/tsc` (`@typescript/native`) en todos los proyectos. |
| Tests unitarios | **Mantener Jest** | `bun test` carece de paridad completa con `jest.isolateModules`, `jsdom`/`setupFiles` y `moduleNameMapper` de Nx. |
| Build de producción Next.js | **Mantener `next build` (Turbopack/Webpack)** | Next.js gestiona SSR/standalone, code-splitting y su propio chequeo de tipos. |
| Linting del monorepo | **Mantener `nx lint` / ESLint 10** | `bun lint` carga plugins JS como `@nx/eslint-plugin` → `ts-api-utils` que aún requieren la API JS clásica. |

> **Runtime de producción:** mantener **`node:<lts>-alpine`** en la etapa `runner` del `Dockerfile`. Bun se utiliza en instalación, tooling y compilación; no es necesario en el contenedor final.

---

## 2. TypeScript 7.1+ nativo en modo *side-by-side* (patrón oficial Nx 24)

### Por qué aún no se reemplaza `typescript` directamente

El ecosistema JS alrededor de Nx todavía importa la API programática clásica de TypeScript en tiempo de ejecución:

- `nx` (`@nx/js`, `@nx/eslint`, `@nx/cypress`): invoca `ts.readConfigFile`.
- `typescript-eslint` (`ts-api-utils`): accede a flags internos como `TypeFlags.Intrinsic`.
- `ts-jest`: requiere el paquete `typescript` clásico junto con `@typescript/native`.
- `ts-node`: invoca `ts.sys.fileExists`.

### Configuración exacta en `devDependencies`

```json
{
  "devDependencies": {
    "@typescript/native": "npm:typescript@7.1.2",
    "typescript": "npm:@typescript/typescript6@6.0.2"
  }
}
```

- `@typescript/native` expone el binario nativo **`tsc`** (7.1.2) usado por `nx typecheck` y compilación de librerías.
- `typescript` (npm alias de `@typescript/typescript6@6.0.2`) expone **`tsc6`** y `require('typescript')` para Nx, `typescript-eslint`, `ts-jest`, `ts-node` y `next build` interno.
- **No configurar `"compiler": "tsgo"` en `nx.json`:** esa opción quedó deprecada en Nx 24.2 y se elimina en Nx 25.

### Prerrequisitos obligatorios en `tsconfig*.json` y código

1. **`tsconfig.base.json`:**
   - Usar `"moduleResolution": "bundler"` y `paths` relativos (`"./libs/..."`).
   - Retirar `"baseUrl": "."` e `"ignoreDeprecations": "6.0"`.
2. **`libs/*/tsconfig.json`:**
   - Retirar `"esModuleInterop": false`.
3. **`tsconfig.spec.json`, `apps/*-e2e/tsconfig.json` y `cypress/tsconfig.json`:**
   - Heredar `module: "esnext"` y `moduleResolution: "bundler"` (retirar `commonjs` / `node10`).
4. **Imports profundos incompatibles con `bundler`:**
   - Sustituir rutas internas de `dist/` o subarchivos privados por los subpaths públicos declarados en `exports` (p. ej. `@reduxjs/toolkit/dist/query` → `@reduxjs/toolkit/query`, `@mui/material/useAutocomplete/useAutocomplete` → `@mui/material/useAutocomplete`).
   - Retirar `// @ts-ignore` obsoletos sobre subpaths `exports` ya resueltos (p. ej. `next-seo/pages`).
5. **Tipado estricto de TS 7.1:**
   - `TS2883` en helpers exportados cuya firma infiere tipos no portables: anotar explícitamente `: void` o un tipo público exportado.
   - `TS18048` en posibles `undefined`: usar encadenamiento opcional (`?.`).

### Scripts recomendados en `package.json`

```json
{
  "scripts": {
    "typecheck": "NX_TUI=false nx run-many --target=typecheck --output-style=static",
    "check:types": "bun check -p apps/web/tsconfig.json"
  }
}
```

---

## 3. Trampas conocidas y criterios para retirar `@typescript/typescript6`

### Cypress E2E sin `baseUrl`

El preprocesador por defecto de Cypress usa `tsconfig-paths` v3, que **deja de resolver aliases (`@utils/*`)** al retirar `baseUrl` de `tsconfig.base.json`.

**Solución sin dependencias nuevas:** registrar un `file:preprocessor` liviano basado en `webpack` + `swc-loader` en `cypress.config.ts` que lea `compilerOptions.paths` desde `tsconfig.base.json` y los convierta a `resolve.alias`, cerrando el *watcher* con `watching?.close(() => {})`.

### ESLint y `bun lint --doctor`

Al validar con `bun lint --doctor`, retirar reglas muertas o no registradas en `eslint.config.mjs` (p. ej. `'@/object-curly-spacing'` o `'@/no-extra-semi'`). En ejecución normal, usar `bun run eslint` (`nx run-many --target=lint`) para conservar las reglas JS de React Compiler y `@nx/enforce-module-boundaries`.

### Impacto real en build y ejecución

- **`nx typecheck` y compilación de librerías:** aceleran ~5–6× con `tsc` nativo (7.1.2).
- **`next build` (con `--excludeTaskDependencies` en Docker):** el chequeo interno de Next.js aún resuelve `tsc6` vía `node_modules/typescript/package.json`.
- **Runtime de producción:** sin cambios de comportamiento en navegador ni servidor (`node:<lts>-alpine`, sin Bun en la imagen final).

### Cuándo retirar `@typescript/typescript6`

Eliminar el alias `typescript` → `@typescript/typescript6` y dejar únicamente TS 7+ cuando **todas** estas piezas publiquen soporte estable sin depender de la API JS legacy:

1. **Nx** (`@nx/js`, `@nx/eslint`, `@nx/cypress` — seguimiento en Nx 25+).
2. **`typescript-eslint`** (`ts-api-utils`).
3. **`ts-jest`** (o migrar pruebas unitarias a `@swc/jest`).
4. **`ts-node`** (o reemplazarlo por ejecución nativa de TS en Node/Bun/SWC).
