# Pirámide de Pruebas en 3 Capas (Jest + Cypress Component + Cypress E2E)

Cada comportamiento se prueba en **la capa más barata capaz de verificarlo**. No duplicar lógica pura en E2E ni montar pantallas completas para probar una función de formato.

---

## 1. Las tres capas

| Capa | Herramienta | Qué prueba | Ubicación | Comando | En CI |
|---|---|---|---|---|---|
| **1. Lógica pura** | Jest (`node`, sin DOM; `jsdom` solo si un editor/lienzo lo exige) | Funciones de `@utils/*`, decisiones puras de `@pages/*` (filtros, cálculos, permisos, saneo) | `<archivo>.spec.ts` **junto al módulo** | `bun run test` · `bun run test:coverage` · `bun run check:tests` | `validate` |
| **2. Componentes** | Cypress Component | Overlays del store (`Modal`, `Wizard`), inputs complejos, tooltips y widgets aislados sin backend | `libs/redux/cypress/component/` y `libs/components/components/cypress/component/` | `bunx nx run redux:component-test` | `e2e` (shard 1) |
| **3. Pantallas E2E** | Cypress E2E + mocks + `ssrMockServer` | Cada página renderiza completa, con sus modales, permisos y flujos, **sin backend** | `apps/<app>-e2e/src/e2e/` | `bun run test:e2e` · `bun run check:e2e` | `e2e` (4 shards) |

> **Regla de ejecución durante el desarrollo:** correr **solo los specs que escribiste o modificaste** y las guardas sobre tu diff (`--base=HEAD`). Las suites completas (`test:coverage`, suite E2E completa, `nx run-many -t lint,test`) se corren **una vez al cerrar todo el alcance**, antes del PR.

---

## 2. Capa 1: Jest y trinquete de cobertura

- **Módulo nuevo en `@utils/*` ⇒ `.spec.ts` en el mismo cambio:** `bun run check:tests` detecta módulos nuevos sin test (`--strict` falla; `--base=HEAD` antes de commitear).
- **Convenciones de specs:**
  - Un `describe` por función exportada; `it` descriptivos de comportamiento (no de implementación); `it.each` para tablas de casos borde.
  - Al corregir un bug, el título del `it` documenta el bug exacto.
  - Aserciones exactas (`toBe`, `toEqual`); prohibidos snapshots y `toBeTruthy` como única verificación.
  - Mocks solo en el borde (red, reloj `jest.useFakeTimers`/`setSystemTime`, `window`).
  - Zona horaria fijada en `jest.globalSetup.ts` (ej. `America/Santiago`) para resultados deterministas.
- **Trinquete de cobertura (`coverageThreshold`):**
  - `libs/utils/jest.config.ts` declara `collectCoverageFrom` sobre **todo `src/`** (sin esto Jest solo mide archivos importados por specs y reporta porcentajes falsos).
  - El umbral se fija justo debajo de la cobertura real y se corre en CI con `bun run test:coverage`. Al agregar pruebas, subir el umbral en el mismo cambio.
  - En `libs/pages`, Jest solo cubre lógica pura extraída (sin JSX); no fijar umbral global ahí.
- **Tests de coste de rendimiento:** afirmar **conteos** (renders, llamadas a parser/red) o un **cociente relativo** contra una línea base en la misma corrida — nunca umbrales absolutos en milisegundos (flaky bajo carga).
- **Paquetes solo-ESM (`jose`, etc.):** incluirlos en `transformIgnorePatterns` de `jest.config.ts` + `allowJs: true` en `tsconfig.spec.json`.
- **Specs DOM ligeros sin `@testing-library/react`:** cuando un proyecto no incluya `@testing-library/react`, los specs de componentes puntuales bajo `/** @jest-environment jsdom */` usan `createRoot` (`react-dom/client`) + `act` (`react`) con limpieza explícita del contenedor en `finally`.
- **Trampa TS5069 en `typecheck`:** `tsconfig.json` de una librería **no debe referenciar** `tsconfig.spec.json` si este no es `composite: true`; de lo contrario `tsc --build --emitDeclarationOnly` falla con `TS5069`.

---

## 3. Capa 2: Cypress Component

- **Dónde ubicar cada spec:**
  - Componentes de `libs/redux` o `libs/components/commons` → `libs/redux/cypress/component/`.
  - Componentes de `libs/components/components` → `libs/components/components/cypress/component/` (importando por ruta relativa). **Nunca** importar `@components/*` desde `libs/redux/cypress/`: crea un ciclo `components-components ↔ redux` que rompe `@nx/enforce-module-boundaries`.
- `libs/redux/cypress.config.ts` incluye ambas rutas en `specPattern` y `libs/redux/project.json` declara `cache: false` en `component-test` (Nx no rastrea entradas externas a `libs/redux`).
- **Webpack + `next/router` en component tests:** alias `resolve.alias['next/dist/compiled/gzip-size'] = false` para silenciar `Can't resolve 'fs'/'stream'/'zlib'` de branches solo-Node.
- **Wayland sin Xvfb en local:** si Electron falla con `cy.screenshot() timed out` (transiciones CSS congeladas), correr con Chromium headless (`--headless --browser <ruta-chromium>`) o `xvfb-run`.

---

## 4. Capa 3: Cypress E2E sin backend

### Qué garantiza cada spec

1. HTTP 200 (sin 404 por permisos ni crash de `getServerSideProps`), `<title>` y encabezado esperados.
2. Cero `MuiSkeleton` restantes (todos los datos cargaron).
3. **Cero peticiones a la API sin mock** (navegador **y** SSR): un catch-all responde 501 y el `afterEach` global falla listando cada endpoint faltante.
4. **Cero `console.error`** (detecta errores de hidratación, `key`s y React). Solo tests de ErrorBoundary llaman a `cy.allowConsoleErrors()` para ese caso puntual.
5. **Un test por modal/drawer** alcanzable desde la pantalla (o integrado en el test de flujo del modal si asierta su título al abrir).

### Los 4 pilares de la infraestructura E2E

1. **Sesión real con JWT firmado (`cy.loginAs` + `signSession`):**
   - Una task de Node (`plugins/signSession.ts`) firma cookies `access`/`refresh` reales con `JWT_SECRET` (el mismo que valida `proxy.ts`), comprimiendo el claim `permissions` con `deflate-raw` + `base64url` (un array plano supera el límite de 4 KB por cookie).
   - `cy.loginAs({ permissions, claims })` mantiene sincronizados el claim JWT y el mock de `users/me/` (si divergen, el front dispara `/_auth/refresh` y rompe el spec).
   - `cy.loginAs()` registra automáticamente los mocks del shell (`support/mocks/session.ts`); cada spec solo declara los endpoints propios de su pantalla.
2. **Mocks de navegador (`cy.mockApi`):**
   - Casa por pathname (ignora query string); literales siempre ganan a comodines `*`; el último registro gana.
   - `respond: (params) => body` permite respuestas dinámicas dependientes de query params o mutaciones previas.
   - Archivos binarios se sirven como `fixture: 'files/sample.pdf,null'`.
3. **Mocks SSR (`plugins/ssrMockServer.ts` con `mockttp` en `:8000`):**
   - `getServerSideProps` corre en Node y `cy.intercept` no lo ve. Todo endpoint invocado desde SSR se registra con `{ path, fixture, ssr: true }`.
   - Requiere puerto `:8000` libre (si hay un Django local corriendo en `:8000`, el runner debe fallar con mensaje claro sin matar procesos ajenos).
4. **Entorno determinista:**
   - `chromeWebSecurity: true` (el preset de Nx lo apaga y Chrome deja de enviar `Origin`, haciendo fallar el guard CSRF de `/_auth/*`).
   - WebSockets reemplazados por stub inerte (`window.__e2eSockets`).
   - Error reporting desactivado por defecto bajo Cypress (activable por spec con `window.__e2eErrorReporting = true`).
   - Correr siempre contra **build de producción (`next start`)**, nunca solo contra `next dev`: es ~35–40 % más rápido, iguala CI y destapa condiciones de carrera reales.

### Fixtures como contrato con el backend

- Ubicación espejo del backend: `fixtures/<app>/<resource>/<action>.json`, con `fixtures/manifest.json` registrando la petición origen (o motivo `handmade`).
- **Anonimización obligatoria:** correos `@e2e.ejemplo.test`, nombres genéricos, sin tokens ni datos reales de clientes; listas recortadas (p. ej. 3 filas, salvo catálogos completos como permisos).
- Scripts de contrato:
  - `node scripts/e2e-capture-fixture.mjs <ruta> <fixture>`: captura, recorta, anonimiza y registra en `manifest.json`.
  - `bun run e2e:fixtures:check`: contra backend local, compara forma (claves y tipos) de cada fixture contra la respuesta real.
  - `bun run check:e2e`: verifica cobertura 100 % de páginas (toda página tiene spec), tope de casos por spec (trinquete anti-bloat), y cero fixtures faltantes o huérfanas.

### Reglas anti-flakiness en Cypress

1. Leer DOM con consultas que reintentan (`cy.get(...).should(($els) => ...)`), nunca `.then(...).should(...)`.
2. Cero `cy.wait(<ms>)` en specs: esperar por aliases (`@alias`) o aserciones DOM. Si un drag-and-drop (`@dnd-kit`) exige pausa de 60 ms tras `pointerup`, encapsularla en el helper `dragTo`.
3. Mockear también los `GET` de la pantalla destino al navegar tras guardar.
4. En formularios con autoguardado o listas refrescadas tras `PATCH`, usar mocks con estado en memoria (`respond`) para que el refetch refleje el cambio guardado.
5. No encadenar `.and('be.visible')` después de `have.attr` (cambia el sujeto al string del atributo).
6. Esperar el fin de animaciones de entrada (`transform: none`) antes de medir coordenadas con `getBoundingClientRect`.

---

## 5. Sharding en 4 shards y workflow de CI

Para mantener el CI rápido (~3–4 min por shard), `scripts/e2e-shards.mjs` reparte los specs en `N` shards (4 por defecto) usando pesos reales medidos en `e2e-weights.json` (algoritmo *longest-processing-time first*: ordena del más lento al más rápido y asigna al shard más liviano; fallback `casos × 0,6 s` para specs nuevos). Es 100 % determinista sin coordinación entre runners.

### Estructura estándar de `.github/workflows/CI_pull_request.yml`

- **Setup común (Node + Bun):** `actions/setup-node` leyendo `.nvmrc` (`24.24.0`) + `oven-sh/setup-bun@v2` (`bun-version: 1.5.0`).
- **Job `validate`:**
  1. `bun install --frozen-lockfile`
  2. `bun run typecheck`
  3. `bun run eslint`
  4. `bun run build`
  5. `bun run check:bundle`
  6. `bun run check:perf`
  7. `bun run test:coverage`
- **Job `e2e-shard` (matrix `shard: [1, 2, 3, 4]`, `fail-fast: false`):**
  - Variables clave: `NEXT_PUBLIC_ROOT_DOMAIN=localhost:3000`, `JWT_SECRET` de dev, cachés SSR de servidor en `0` (`PLAN_ACCESS_CACHE_TTL_MS=0`, `PUBLIC_PLANS_CACHE_TTL_MS=0`), cache de `~/.cache/Cypress`.
  - Solo en `shard == 1`: `bun run check:e2e` y `bunx nx run redux:component-test --browser=chrome`.
  - En todos los shards: `bun run build` + `cypress run --browser chrome --env webServerCommand="nx run <app>:start" --spec "$(node ../../scripts/e2e-shards.mjs ${shard}/4)"`.
  - Sube `screenshots` como artefacto solo en `failure()`.
- **Job `e2e` (agregador `needs: e2e-shard`, `if: always()`):** unifica el estado de los 4 shards en un único check requerido para protección de rama.
