# Rendimiento, Presupuestos de Bundle y ESLint

Reglas estáticas de ESLint (incluyendo React Compiler), arquitectura de carga diferida (`LazyMotion`, imports dinámicos, micro-i18n, fachada SweetAlert), presupuestos de bundle en CI y protocolo de medición runtime con Playwright.

> **Regla de oro:** no se optimiza a ojo. Todo cambio por rendimiento exige medición **antes y después** (`perf:bundle` / `perf:audit`) y registro del resultado en `docs/performance.md`.

---

## 1. Reglas críticas de ESLint (Flat Config `eslint.config.mjs`)

| Plugin / Regla | Qué exige | Por qué |
|---|---|---|
| `no-barrel-files/no-barrel-files` | **Prohibido** crear `index.ts` que re-exporte múltiples módulos | Los barrels destruyen el tree-shaking, inflan el primer load y ralentizan Turbopack/Jest |
| `mui-path-imports/mui-path-imports` | `import Button from '@mui/material/Button'` ✅ — `import { Button } from '@mui/material'` ❌ | Reduce el tiempo de compilación y evita arrastrar el paquete completo |
| `simple-import-sort/imports` y `exports` | Orden determinista por grupos (externos, aliases, relativos) | Elimina conflictos de merge en imports y mantiene orden uniforme |
| `unused-imports/no-unused-imports` y `no-unused-vars` | Fuente única (apagar `no-unused-vars` base y `@typescript-eslint/no-unused-vars`), ignora `^_` | Autofix de imports muertos sin reportes duplicados |
| `@typescript-eslint/consistent-type-imports` | `import type { Foo }` obligatorio para tipos puros | Garantiza borrado limpio en transpilación SWC/Turbopack |
| `react/function-component-definition` | `function MyComponent()` nombrada, no arrow functions en export default | Mejores stack traces, DevTools legibles y consistencia |
| `no-console` | `['error', { allow: ['warn', 'error'] }]` | Cero `console.log` en código productivo |
| `no-restricted-syntax` (`RESTRICTED_SYNTAX`) | Prohíbe `toLocaleString()` sin locale (usar `@utils/number/formatNumber`), `@mui/material/Tooltip` directo (usar wrapper propio) y `dayjs().valueOf()` para ejes UTC | Evita bugs de locale del navegador, tooltips inaccesibles y desfases de zona horaria. Re-aplicar después de `nx.configs['flat/react']` en cada lib (ese preset resetea `no-restricted-syntax`) |

### Reglas de React Compiler (`eslint-plugin-react-hooks@7` + React 19)

> **Atención:** las reglas nuevas de `eslint-plugin-react-hooks@7` **solo corren con `pnpm run eslint` o `nx run <proyecto>:lint`**, no con `npx eslint <archivo>` suelto (resuelven un config distinto). Validar siempre con el comando real.

1. **`react-hooks/set-state-in-effect`:** prohibido invocar directamente dentro de `useEffect` una función que llame `setState` (incluso tras `await`). Solución: encadenar `.then((data) => { if (!cancelled) setState(data); })` con callback inline anónimo sobre la promesa.
2. **`react-hooks/refs`:** prohibido leer/escribir `ref.current` durante el render o pasar a `useMemo` una función que toque un ref. Para mantener la última versión de un callback sin reiniciar efectos, usar `React.useEffectEvent(fn)` (React 19 estable) en vez del patrón antiguo `useRef` + `useEffect`.
3. **`react-hooks/preserve-manual-memoization`:** las deps de `useCallback`/`useMemo` deben coincidir con lo que infiere el compilador. Si un callback usa `useEffectEvent`, no envolverlo en `useCallback` salvo que un hijo memoizado exija identidad referencial.

---

## 2. Arquitectura de bundle: lo que no se usa al arrancar no se descarga

Todo lo que vive en `_app.tsx`, layout, topbar o sidebar se descarga en **todas** las páginas.

### Animaciones: `LazyMotion` asíncrono + `m.*` (nunca `motion.*`)

- Montar `<LazyMotion features={loadDomAnimation}>` **una sola vez en `_app.tsx`**, rodeando el layout completo.
- Cargar `domAnimation` de forma diferida desde la librería compartida (`domAnimationFeatures.ts` reexporta `domAnimation`; `loadDomAnimation.ts` hace `() => import('./domAnimationFeatures').then((mod) => mod.domAnimation)`). En monorepo Nx con `@nx/enforce-module-boundaries`, mantener `import('./...')` dentro de `@components-commons/*` evita el error de límite de módulos al importar dinámicamente desde `apps/<app>`.
- Usar siempre `m.div`, `m.span`, etc. (`import { m } from 'framer-motion'`). `motion.*` arrastra todas las features (~50 KB extra) al bundle compartido.
- Si una pantalla puntual requiere `layout`, `layoutId` o `drag`, envolver solo esa pantalla en `<LazyMotionMax>` (carga `domMax` de forma diferida al montar esa pantalla).

### Separación de shell público vs. autenticado (`LazyAuthenticatedShell`)

En apps multi-tenant con páginas públicas de aterrizaje/precios/registro (que marcan `layoutProps: { disabled: true }` en `getStaticProps`/`getServerSideProps`), **no cargar en `_app.tsx` el shell autenticado ni dependencias de workspace**:
- Mover `SidebarLayout`, `LocalizationProvider` + `AdapterDayjs` + locales de `dayjs`, `NuqsAdapter`, `preloadSweetAlerts()`, trackers de navegación y paneles globales autenticados a un componente `AuthenticatedShell` cargado vía `next/dynamic(() => import('./AuthenticatedShell'), { ssr: false })` **solo** cuando `!pageProps?.layoutProps?.disabled`.
- Las rutas públicas solo reciben `CacheProvider` + tema + `LazyMotion` + `CssBaseline` + `<Component />` (+ banner de consentimiento/footer público), reduciendo drásticamente el JS del primer pintado en móvil y desktop.

### Imports dinámicos obligatorios (`next/dynamic` / `import()`)

Mover fuera del primer load todo lo que solo aparece tras una interacción del usuario:
- Modales, drawers, visores de documentos (PDF/DOCX/Excel), editores rich-text (Tiptap/Quill), gráficos (Highcharts/ECharts), recorridos guiados y popovers de filtros con `@mui/x-date-pickers` (`LazyDatePicker`, ~140 KB).
- Overlays cerrados **no se montan** (`GlobalOverlays` monta solo lo abierto; drawers pesados usan `unmountOnExit`).
- Esqueletos de carga divididos por variante en lugar de un único archivo gigante con todas las variantes.
- No registrar locales o paquetes MUI no usados en `theme.ts` ni en `modularizeImports`/`optimizePackageImports` (por ejemplo, quitar `@mui/x-data-grid` y `dataGridEsES` si el proyecto usa una tabla propia).

### Evitar `sweetalert2` eager: fachada lazy

Nunca importar `sweetalert2` ni `sweetalert2-react-content` desde componentes de carga inicial (~74 KB). Exponer una fachada lazy en `@components-commons/sweet-alert/*` que importe `sweetalert2` bajo demanda en `.fire()` y haga `preloadSweetAlerts()` en `requestIdleCallback` desde `AuthenticatedShell` (no en páginas públicas).

### Evitar `i18next` / `react-i18next`: micro-traductor `createTranslator`

Cuando la aplicación maneja un único idioma o catálogos livianos con interpolación `{{clave}}`, reemplazar `i18next` + `react-i18next` (~50 KB en el primer load) por un micro-traductor puro de ~40 líneas en `@services/locales` (o provisto por `react-general-utils`):

```typescript
// libs/services/src/locales/createTranslator.ts
type Dict = Record<string, unknown>;
type Interpolation = Record<string, unknown>;

export function createTranslator(dictionary: Dict, language = 'es-CL') {
  function lookup(key: string): unknown {
    let node: unknown = dictionary;
    for (const part of key.split('.')) {
      node = node !== null && typeof node === 'object' ? (node as Dict)[part] : undefined;
    }
    return node;
  }

  function exists(key: string): boolean {
    return typeof lookup(key) === 'string';
  }

  function t(key: string, params: Interpolation = {}): string {
    const value = lookup(key);
    if (typeof value !== 'string') return key;
    return value.replace(/\{\{\s*(\w+)\s*\}\}/g, (_m, name: string) => String(params[name] ?? ''));
  }

  const i18n = { t, exists, language };
  const useTranslation = () => ({ t, i18n });
  return { t, exists, i18n, useTranslation };
}
```

> Fechas y números nunca se formatean en el traductor: siempre con funciones puras de `@utils/number/*` y `@utils/date-format/*`.

---

## 3. Reglas de runtime, renders y assets

1. **Guarda automatizada `pnpm run check:perf` (corre en CI):** verifica estáticamente cero `motion.*`, cero `i18next`, cero `sweetalert2` directo, cero `connect` del store completo (`currentStore`), cero `withModal`/`withDrawer` con estado fuera de la lista blanca, cero `setParams({ search: e.target.value })` por tecla (usar `UrlSearchField` con estado local + debounce), cero `ActionsComponent={() => ...}` inline en `TablePagination` (usar fábrica estable), `LazyDatePicker` en filtros y cero defaults `[]`/`{}` inline en inputs memoizados.
2. **Memoización con criterio:** no agregar `useMemo`/`useCallback`/`React.memo` por reflejo; aplicar solo ante re-renders medidos (tarjetas Kanban, filas de tabla, inputs Formik, sub-componentes de TopBar con estado propio).
3. **Commits en reposo = 0** y **CLS ≤ 0,1** (reservar altura final en skeletons; `<img>` con `width`/`height` explícitos).
4. **Build moderno y preloads SSR limpios:**
   - Definir `browserslist` moderno en `package.json` (`["chrome >= 111", "edge >= 111", "firefox >= 113", "safari >= 16.4", "ios_saf >= 16.4", "and_chr >= 111"]`) para eliminar polyfills heredados en bundles cliente.
   - Mantener los paquetes MUI v9 ESM nativos **fuera** de `transpilePackages` en `next.config.js` (acelera el build y evita recompilar código ya modularizado); dejar solo paquetes que requieran unificación CJS/ESM como `@emotion/react`.
   - En imágenes SSR bajo el pliegue (por ejemplo, wordmark del footer), marcar `loading="lazy"` en `<img>` para que React 19 / Next.js no emitan `<link rel="preload" as="image">` compitiendo con el LCP.
5. **Assets en `public/`:** peso máximo 150 KB por archivo (`pnpm run check:assets`), imágenes a ×3 del tamaño visible, jamás un SVG con raster base64 incrustado, `images.unoptimized: true` en `next.config.js` (evita carga CPU en Cloud Run) y `Cache-Control: public, max-age=86400, stale-while-revalidate=604800` para `/logos/*`, `/favicon/*`, `/images/*`.

---

## 4. Presupuestos de bundle (`route-bundle-stats.json`) y Playwright `perf/audit.mjs`

### Medición de bundle (`scripts/perf/bundle.mjs`)

- Lee `.next/diagnostics/route-bundle-stats.json` (generado por `next build`) y mide gzip/brotli del JS compartido y por ruta.
- `scripts/perf/bundle-budget.json` fija los límites máximos (KB gzip). `pnpm run check:bundle` falla en CI si se excede.
  - Si un cambio sube el bundle a propósito, justificar y ajustar el presupuesto en el mismo PR.
  - Si un cambio **baja** el bundle, ajustar el presupuesto hacia abajo en el mismo PR para no dejar holgura que oculte regresiones.
- Atribución por paquete (source maps opt-in, nunca publicados):
  ```bash
  pnpm run perf:build:maps
  pnpm run perf:bundle -- --packages
  ```

### Auditoría de runtime con Playwright (`scripts/perf/audit.mjs`)

| Qué medir | Modo correcto | Comando |
|---|---|---|
| JS total, TTFB/FCP/LCP/`ready`, TBT, CLS, peticiones duplicadas, DOM | **Build de producción (`next start` en `:3100`)** | `pnpm run perf:build` → `pnpm run perf:start` → `pnpm run perf:audit -- --prod --preset=all --runs=3` |
| Renders por componente (nombres sin minificar) | `next dev` (`:3000`) | `pnpm run perf:audit -- --components --routes=/orders --match='^(Connect\|WithFormik)'` |
| Latencia de escritura tecla a tecla | Producción con CPU throttled | `pnpm run perf:audit -- --prod --cpu=4 --type-selector='input[name="search"]' --type-text=ejemplo` |

- **Flujo obligatorio antes → después:** guardar `--json=tmp/perf/before.json`, aplicar el cambio, recompilar (usando `--skipNxCache` y matando solo el PID de `:3100`), correr con `--compare=tmp/perf/before.json` y reportar la tabla comparativa en el PR.
- **Trampa de `next dev`:** mide 5–10× peor y descarga ~15 MB de JS sin minificar; jamás usarlo para tiempos ni tamaño de bundle.
