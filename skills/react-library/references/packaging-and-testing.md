# Empaquetado, Testing, Publicación Segura y Dry-Run en Consumidores

Guía operativa para compilar, tipar, probar y publicar paquetes compartidos de React/TypeScript/MUI
(`@<org>/*`) en monorepos `pnpm`, garantizando compatibilidad entre consumidores y seguridad en la
cadena de suministro.

---

## 1. Estructura de monorepo `pnpm` y build con `tsup`

Estructura recomendada para una librería multi-entrada (o monorepo de paquetes bajo `packages/`):

```text
packages/ui-utils/
├── src/
│   ├── hooks/
│   │   ├── useAutosave.ts
│   │   └── useAutosave.spec.ts
│   ├── mui/
│   │   ├── readableColor.ts
│   │   └── readableColor.spec.ts
│   └── number/
│       ├── formatNumber.ts
│       └── formatNumber.spec.ts
├── tsup.config.ts
├── tsconfig.json
├── jest.config.ts
└── package.json
```

### Configuración base de `tsup.config.ts`

Emitir formato dual **ESM + CJS** más declaraciones `.d.ts`, preservando cada subpath como entrada
independiente (compatible con `no-barrel-files` y tree-shaking real):

```ts
import { defineConfig } from 'tsup';

export default defineConfig({
  entry: {
    'hooks/useAutosave': 'src/hooks/useAutosave.ts',
    'mui/readableColor': 'src/mui/readableColor.ts',
    'number/formatNumber': 'src/number/formatNumber.ts',
  },
  format: ['esm', 'cjs'],
  dts: true,
  sourcemap: true,
  clean: true,
  splitting: true,
  treeshake: true,
  // Nunca empaquetar peers ni librerías de UI dentro del artefacto final
  external: [
    'react',
    'react-dom',
    'next',
    /^@mui\/.*/,
    /^@emotion\/.*/,
    'formik',
  ],
});
```

- **Regla de entradas explícitas:** no usar `src/index.ts` como único punto de entrada que reexporte
  todo el paquete. Si existe un módulo de cliente con hooks o componentes MUI, añadir el banner
  `'use client';` únicamente en los entrypoints que lo necesiten (o separar `tsup` en dos configs:
  `pure` sin banner y `client` con `banner: { js: "'use client';" }`).
- **Artefactos publicados:** declarar `"files": ["dist", "README.md"]` en `package.json` para no
  incluir tests, fixtures ni configuraciones locales en el tarball.

---

## 2. Subpath `exports` y `typesVersions` para `moduleResolution: "node"`

Muchos consumidores modernos usan `moduleResolution: "bundler"` o `"node16"` (leen `exports`),
mientras que repositorios Next.js/Nx más antiguos siguen usando `moduleResolution: "node"` (ignoran
`exports` y resuelven tipos mediante `typesVersions`). Declarar **ambos** de forma sincronizada:

```json
{
  "name": "@<org>/react-utils",
  "version": "1.4.0",
  "sideEffects": false,
  "files": ["dist"],
  "exports": {
    "./hooks/useAutosave": {
      "types": "./dist/hooks/useAutosave.d.ts",
      "import": "./dist/hooks/useAutosave.mjs",
      "require": "./dist/hooks/useAutosave.js"
    },
    "./mui/readableColor": {
      "types": "./dist/mui/readableColor.d.ts",
      "import": "./dist/mui/readableColor.mjs",
      "require": "./dist/mui/readableColor.js"
    },
    "./number/formatNumber": {
      "types": "./dist/number/formatNumber.d.ts",
      "import": "./dist/number/formatNumber.mjs",
      "require": "./dist/number/formatNumber.js"
    }
  },
  "typesVersions": {
    "*": {
      "hooks/useAutosave": ["dist/hooks/useAutosave.d.ts"],
      "mui/readableColor": ["dist/mui/readableColor.d.ts"],
      "number/formatNumber": ["dist/number/formatNumber.d.ts"]
    }
  }
}
```

**Reglas obligatorias de `exports`:**
1. **`"types"` siempre va primero** en cada objeto condicional de `exports`: TypeScript evalúa las
   condiciones en orden y deja de buscar al primer match.
2. **Validar coherencia en CI:** agregar un script ligero (o `publint` / `@arethetypeswrong/cli`)
   que compruebe tras `pnpm build` que cada clave de `exports` tiene su entrada gemela en
   `typesVersions`, que todos los archivos apuntados existen en `dist/` y que ningún consumidor
   recibe tipos rotos bajo `node`, `node16` ni `bundler`.
3. **Respetar `no-barrel-files` en consumidores:** al documentar imports del paquete, mostrar siempre
   el subpath exacto (`import { readableColor } from '@<org>/react-utils/mui/readableColor'`).

---

## 3. Gobernanza de `peerDependencies` (MUI v7 vs v9, React 19, Next 16)

Declarar los rangos con precisión y marcar como opcionales (`peerDependenciesMeta`) los peers que
solo usan algunos subpaths:

```json
{
  "peerDependencies": {
    "react": "^18.3.0 || ^19.0.0",
    "react-dom": "^18.3.0 || ^19.0.0",
    "@mui/material": "^7.0.0 || ^9.0.0",
    "@mui/icons-material": "^7.0.0 || ^9.0.0",
    "@emotion/react": "^11.11.0",
    "@emotion/styled": "^11.11.0",
    "next": "^15.0.0 || ^16.0.0"
  },
  "peerDependenciesMeta": {
    "@mui/material": { "optional": true },
    "@mui/icons-material": { "optional": true },
    "@emotion/react": { "optional": true },
    "@emotion/styled": { "optional": true },
    "next": { "optional": true }
  }
}
```

- **Por qué `peerDependenciesMeta.optional = true`:** permite que un consumidor que solo usa
  `@<org>/react-utils/number/formatNumber` instale el paquete sin advertencias de peers ausentes de
  MUI o Next.js.
- **Frontera MUI v7 vs v9:**
  - Recordar que no existe MUI v8 (`^7.0.0 || ^9.0.0`, nunca `>=7`).
  - Mientras la librería soporte ambas ramas simultáneamente, prohibir en ella APIs eliminadas en v9
    (`PaperProps`, `InputProps`, `GridLegacy`, `<Typography color="text.secondary">`, iconos
    `*Outline`) y APIs exclusivas de v9 no presentes en v7.
  - Cuando la librería necesite características exclusivas de MUI v9, cortar un `major` nuevo con
    `"@mui/material": "^9.0.0"` y mantener la rama anterior solo para parches críticos mientras haya
    consumidores en v7.
- **React 19 y Next 16:** probar tipos y tests contra `@types/react` 19 y Next 16 (Pages y App
  Router). Evitar depender de internals de Next; las integraciones con router/cookies deben vivir en
  subpaths aislados (`./next/*`).

---

## 4. Testing unitario en Jest y ejecución determinista en Docker

### 4.1 Jest por tipo de módulo

- **Utilidades puras** (formato, fechas, colores WCAG, validación): entorno `node` por defecto (más
  rápido y determinista).
- **Hooks y componentes React/MUI:** declarar `@jest-environment jsdom` en el docblock del spec (o
  proyecto Jest separado) y probar con `@testing-library/react` + `@testing-library/user-event`
  envolviendo en `<ThemeProvider theme={...}>` en **modo claro y oscuro**.
- **Tests de contrato del paquete:** incluir al menos un test que verifique que cada subpath
  exportado compila y resuelve correctamente sin arrastrar dependencias inesperadas.

### 4.2 Ejecución en Docker y prevención de ruido en `pnpm-lock.yaml`

Para ejecutar pruebas reproducibles sin contaminar `node_modules` del host:

```dockerfile
FROM node:24-slim AS test
WORKDIR /usr/src/app
RUN corepack enable

# Instalar en directorio inmutable y respetar endurecimiento supply-chain
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml .npmrc ./
COPY packages/ui-utils/package.json ./packages/ui-utils/
RUN pnpm install --frozen-lockfile --ignore-scripts

COPY . .
CMD ["pnpm", "test"]
```

- **`node_modules` fuera del bind mount:** al montar el código local con `-v "$PWD":/usr/src/app`,
  preservar `/usr/src/app/node_modules` como volumen anónimo (`-v /usr/src/app/node_modules`) para
  que el `node_modules` del host no pise el del contenedor ni falle por binarios de distinta
  plataforma.
- **Verificar `git status` al terminar:** nunca commitear cambios accidentales en `pnpm-lock.yaml`
  generados por ejecuciones ad-hoc; regenerar el lock conscientemente solo cuando cambie
  `package.json`.

---

## 5. Seguridad supply-chain y publicación en GitHub Packages

### 5.1 Endurecimiento obligatorio (`.npmrc` y `ignore-scripts=true`)

Todo repositorio de librería y aplicación consumidora declara en su `.npmrc` versionado:

```ini
ignore-scripts=true
@<org>:registry=https://npm.pkg.github.com
```

- **Nunca guardar tokens (`_authToken`) en `.npmrc` versionado** ni pasarlos por `ARG` / `ENV` en
  un `Dockerfile` (quedan grabados en `docker history` y capas intermedias).
- Con `ignore-scripts=true`, se bloquea la ejecución automática de scripts de ciclo de vida
  (`preinstall`/`postinstall`) de dependencias transitivas mientras existen credenciales en CI.

### 5.2 Instalación y publicación con Docker BuildKit secrets

Inyectar las credenciales de GitHub Packages únicamente en tiempo de ejecución del paso que las
necesita mediante `--mount=type=secret,id=npmrc`:

```dockerfile
# syntax=docker/dockerfile:1.7
FROM node:24-slim AS deps
WORKDIR /app
RUN corepack enable

COPY package.json pnpm-lock.yaml .npmrc ./
RUN --mount=type=secret,id=npmrc,target=/root/.npmrc \
    pnpm install --frozen-lockfile --ignore-scripts
```

```bash
# Invocación en local o CI (el archivo temporal nunca entra al contexto de build)
docker build --secret id=npmrc,src="$HOME/.npmrc" -t <imagen-consumidor> .
```

### 5.3 Flujo de publicación en GitHub Packages (CI)

1. Confirmar `publishConfig` en `package.json`:
   ```json
   "publishConfig": {
     "registry": "https://npm.pkg.github.com",
     "access": "restricted"
   }
   ```
2. En el workflow de release (disparado por tag `vX.Y.Z` o release aprobado):
   - Instalar con `pnpm install --frozen-lockfile --ignore-scripts`.
   - Ejecutar `pnpm lint`, `pnpm typecheck`, `pnpm test`, `pnpm build` y verificación de `exports`/`typesVersions`.
   - Publicar con token efímero `GITHUB_TOKEN` (permiso mínimo `packages: write`) y
     `pnpm publish --no-git-checks --ignore-scripts`.

---

## 6. Dry-run en aplicaciones consumidoras antes de publicar

Antes de hacer merge de un `major`, un cambio de `exports` o un bump de `peerDependencies` (p. ej.
MUI v9 / React 19 / Next 16), validar el artefacto real empaquetado contra al menos una aplicación
consumidora **sin publicar** en GitHub Packages:

```bash
# 1. En la librería: compilar y generar el tarball exacto que recibiría el registro
pnpm build
TARBALL=$(pnpm pack --pack-destination /tmp | tail -n 1)

# 2. En una copia temporal o contenedor del consumidor (sin ensuciar git del consumidor):
docker run --rm \
  -v "$TARBALL":/pkg/lib.tgz:ro \
  <imagen-consumidor> \
  sh -c "pnpm add --ignore-scripts /pkg/lib.tgz && \
         pnpm run typecheck && \
         pnpm run lint && \
         pnpm run test && \
         pnpm run build"
```

**Qué valida este dry-run que los unit tests de la librería no ven:**
1. Que `"files"` incluye todo lo necesario en `dist/` (sin archivos olvidados).
2. Que `exports` y `typesVersions` resuelven todos los subpaths bajo el `tsconfig` real del
   consumidor (`moduleResolution: "node"` vs `"bundler"`).
3. Que el bundler del consumidor (Next.js / Webpack / Turbopack) no falla por directivas
   `'use client'`, imports CJS/ESM mixtos ni duplicación de React/Emotion/MUI.
4. Que los `peerDependencies` no generan advertencias inesperadas ni conflictos en el lockfile del consumidor (`bun.lock` / `pnpm-lock.yaml`).

Solo cuando el dry-run pasa en verde en los consumidores objetivo se etiqueta y publica la versión en
GitHub Packages, documentando en el release el comando exacto de adopción (`bun update @<org>/<pkg>` o `pnpm up @<org>/<pkg>`).

---

## Distribución Dual-Channel (GitHub Packages + Tarballs `.tgz` en GitHub Releases)

**Hallazgo práctico en Cloud Build / Docker / CI:** GitHub Packages (`npm.pkg.github.com`) exige token de autenticación (`read:packages`) **incluso para paquetes públicos**. Si un proyecto consumidor aún no tiene secretos npm configurados en Cloud Build o GitHub Actions, usar solo GitHub Packages añade fricción innecesaria.

**Solución recomendada en `.github/workflows/publish.yml` (doble canal en el mismo tag `vX.Y.Z`):**
1. **Canal A — GitHub Packages (`@<org>/<paquete>`):** para consumidores con `~/.npmrc` / BuildKit `--mount=type=secret,id=npmrc` y `bun update "@<org>/*"` (o `pnpm up "@<org>/*"`).
2. **Canal B — Tarballs `.tgz` adjuntos al GitHub Release público (`pnpm pack` + `gh release create`):**
   - URL directa: `https://github.com/<org>/<repo>/releases/download/vX.Y.Z/<paquete>-X.Y.Z.tgz`.
   - **Cero tokens** requeridos en local, Docker, Cloud Build o CI (idéntica ergonomía a `django-general-utils`).
   - Contiene `dist/` ya compilado → **100% compatible con `bun install --frozen-lockfile` (sin `trustedDependencies` extra) e `ignore-scripts=true` en `.npmrc`** con hash de integridad inmutable en `bun.lock` / `pnpm-lock.yaml`.
