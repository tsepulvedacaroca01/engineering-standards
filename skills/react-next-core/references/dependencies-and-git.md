# Actualización Segura de Dependencias, Commits y Pull Requests

Runbook por tramos para actualizar Nx, Next.js, React, MUI, TypeScript (7.1 *side-by-side*), ESLint, Cypress, Bun y Node.js sin romper el workspace, junto con la convención de commits, ramas y PRs alineada 100 % con `django-core`.

---

## 1. Runbook de actualización de dependencias

> **Regla de oro:** nunca ejecutar `npx npm-check-updates -u` a ciegas. Un solo major incompatible (p. ej. TypeScript 7) puede romper la resolución del grafo de Nx y dejar el repositorio incompilable. Actualizar siempre **por tramos** y validar completamente entre cada tramo.

### Preparación

1. Crear rama dedicada desde la rama base limpia (`feature/update-packages-<n>`).
2. Inspeccionar actualizaciones sin escribir nada: `npx npm-check-updates`. Listar y clasificar todos los majors.
3. Confirmar línea base verde antes de tocar nada (`typecheck`, `lint`, `build`).
4. Antes de cada tramo, guardar snapshot local para rollback inmediato:
   ```bash
   mkdir -p /tmp/ncu-snap-1 && cp package.json bun.lock bunfig.toml tsconfig.base.json /tmp/ncu-snap-1/
   ```
   Si un tramo rompe: restaurar el snapshot, correr `bun install --frozen-lockfile` y documentar en el PR por qué quedó fuera.

### Orden de tramos

| Tramo | Comando / acción | Cuidados específicos |
|---|---|---|
| **1. Nx (`nx migrate`)** | `bunx nx migrate latest` → revisar `package.json` → `bun install` → `bunx nx migrate --run-migrations` | `@nx/next` suele arrastrar una versión nueva de `next`: si `next` debe quedar pineado, revertirlo en `package.json` antes de `bun install`. Revisar guías generadas en `tools/ai-migrations/` verificando con `grep` qué aplica; versionar `migrations.json` y las guías. |
| **2. Patch + minor** | `bunx npm-check-updates -u -t minor --reject <fijados> && bun install` | Excluir con `--reject` paquetes pineados o acoplados (ej. `pdfjs-dist` debe coincidir exactamente con la versión que declara `react-pdf`: verificar con `bun why pdfjs-dist` que exista una única copia). |
| **3. TypeScript** | `bun add -D @typescript/native@npm:typescript@<v7> typescript@npm:@typescript/typescript6@<v6>` | Mantener modo *side-by-side* hasta que `nx`, `typescript-eslint`, `ts-jest` y `ts-node` retiren la dependencia de la API JS de TS 6 (ver [`bun-and-typescript7.md`](bun-and-typescript7.md)). |
| **4. ESLint** | `bun add -D eslint@^<major>` | Revisar compatibilidad de peers y ejecutar la prueba de «ESLint realmente activo» (abajo). `eslint-config-next` y `next` pueden llevar versiones distintas si un patch corrige compatibilidad con ESLint. |
| **5. Otros majors (uno por uno)** | `bun add <pkg>@^<major>` | Leer CHANGELOG antes de subir (`react`, `next`, `@mui/*`, `framer-motion`, `cypress`, `react-joyride`, `bun`). Si se actualiza **Bun** o **Node.js** en local, actualizar también `oven/bun:X.Y.Z-alpine` y `node:X.Y.Z-alpine` en los `Dockerfile`, CI y `.nvmrc`. |

### Validación obligatoria tras cada tramo

```bash
bunx nx reset                                          # Limpiar caché de inferencia de Nx
bun run typecheck && bun run check:types               # TS 7.1 vía Nx + bun check
bunx nx run-many -t lint --skip-nx-cache               # Incluye reglas React Compiler
bun run build                                          # Build real de producción
bun run check:bundle && bun run check:perf             # Sin regresiones de peso ni reglas
bun run test:coverage                                  # Jest + trinquete de cobertura
bunx cypress verify && bun run test:e2e                # E2E contra next start
bunx nx run redux:component-test                       # Pruebas de componentes
```

### Verificaciones que `typecheck` y `build` NO cubren

1. **ESLint realmente activo:** tras subir `eslint` o `typescript-eslint`, crear un archivo temporal con violaciones conocidas (`import { Button } from '@mui/material'`, `ref.current = 1` en render, `toLocaleString()`), confirmar que `nx run <proyecto>:lint` falla reportándolas y borrar el archivo.
2. **Navegador real (obligatorio al subir `next`, `react`, `@mui/*` o `framer-motion`):** un bug de dev server con Turbopack y `next/dynamic` (`ssr: false`) puede dejar las pantallas atrapadas en el skeleton aunque `typecheck`, `lint` y `build` estén verdes. Levantar el dev server y verificar con Playwright que rutas públicas y autenticadas renderizan sin `MuiSkeleton`, sin errores de consola y con redirecciones intactas.
3. **Visor PDF y tours guiados:** abrir un documento PDF real en navegador (el worker de `pdfjs-dist` solo falla al abrir un archivo) y recorrer un tour si cambió `react-joyride`, React o MUI.
4. **Lockfile y `bunfig.toml`:** al actualizar dependencias con Bun, commitear siempre juntos `package.json`, `bun.lock` y (si cambió) `bunfig.toml` (en repos aún en `pnpm`, `pnpm-lock.yaml` y `pnpm-workspace.yaml`).
5. **Trampas conocidas de versiones:**
   - **Next 16.4+:** `agentRules: false` en `next.config.js` si el dev server intenta reescribir `AGENTS.md`.
   - **Cypress 15+:** usar `cypress/react` (no `cypress/react18`, eliminado) y preprocesador `webpack` + `swc-loader` si se retiró `baseUrl` (ver [`bun-and-typescript7.md`](bun-and-typescript7.md)).
   - **TS 6.x → TS 7.1 *side-by-side*:** migrar `moduleResolution: "bundler"`, quitar `baseUrl`, `ignoreDeprecations: "6.0"` y `esModuleInterop: false` antes de adoptar `@typescript/native` + `@typescript/typescript6`.

---

## 2. Convención de Commits (100 % en español)

Formato obligatorio:

```text
[TIPO]: descripción breve en imperativo
```

| Tipo | Uso |
|---|---|
| `[INIT]` | Setup inicial del proyecto, scaffolding o bootstrap |
| `[ADD]` | Nueva funcionalidad, pantalla, endpoint, componente o lógica |
| `[IMPROVE]` | Mejora de un comportamiento existente sin cambiar su intención |
| `[UPDATE]` | Modifica un comportamiento existente o actualiza dependencias |
| `[REMOVE]` | Elimina funcionalidad, código, ruta o componente |
| `[REFACTOR]` | Reestructura interna sin cambiar comportamiento |
| `[FIX]` | Corrige un bug o regresión |
| `[TEST]` | Agrega o actualiza tests (Jest, Cypress component o E2E) |
| `[DEBUG]` | Ayudas temporales de depuración |
| `[HOTFIX]` | Corrección urgente en producción |
| `[SECURITY]` | Cambios de seguridad: auth, permisos, cookies, saneo |
| `[DOCS]` | Documentación en `docs/`, `AGENTS.md`, comentarios |
| `[STYLE]` | Formato o lint sin cambios de lógica |

### Reglas obligatorias de Git

1. **Un solo tipo por commit** y cambios atómicos; pantalla nueva/modificada lleva en el mismo commit su spec E2E, fixtures, doc y recorrido guiado (si aplica).
2. **A nombre del usuario y sin trailer `Co-Authored-By` de IA:** jamás añadir líneas de atribución de asistentes de IA (esta regla del repo prevalece siempre).
3. **Consentimiento explícito:** un agente de IA **solo** ejecuta `git commit`, `git push` o crea PRs cuando el usuario lo solicita expresamente en ese momento.
4. **Pathspecs explícitos, nunca `git add -A` ni `--no-verify`:** en worktrees compartidos, verificar `git status` antes de agregar archivos y nunca limpiar cambios ajenos con `git checkout -- .` / `git restore .`.
5. **Guardas previas a cada commit:** correr las guardas sobre el diff (`--base=HEAD`: `check:tests`, `check:ux`, `check:tours:changes`, etc.). Antes del PR, sin `--base`, más toda la suite de CI.
6. **Ramas:** `feature/<kebab-case>`, `fix/<kebab-case>` o `refactor/<kebab-case>` contra la rama base del repo (`stable` o `main`). Merge por **squash**. Nunca borrar ramas ni mergear a la rama base desde un agente.

---

## 3. Pull Requests — 4 secciones obligatorias en español

Idéntico a `django-core` para consistencia cross-stack entre repos hermanos.

### Título

```text
#<id>: <nombre-de-la-rama>
```

- `<id>`: ID de la tarea provisto por el usuario (nunca inventado). Sin prefijo `[ADD]`/`[FIX]` en el título del PR.

### Cuerpo (no renombrar ni omitir secciones)

```markdown
## Tarea

Tarea: [<nombre de la tarea>](https://app.clickup.com/t/<id>)

## Solución

<Resumen conciso con el qué y el porqué del cambio.>

- **<Pieza>** (`ruta/archivo.tsx`): qué cambia y por qué; cifras antes/después si aplica.
- **<Otra pieza>** (`ruta/otro.ts`): qué cambia y por qué.

<Indicar si se actualizaron fixtures E2E, presupuestos de bundle, dependencias o docs.>

## Test

- Suite automatizada: `<comandos ejecutados>` → `<N> passed, 0 failed` (lint, build, bundle, perf, Jest y E2E en verde).
- Pruebas manuales / navegador: <verificación en claro/oscuro, escritorio/móvil o capturas>.
- **No verificado:** <declarar explícitamente qué no se probó localmente; o "Todo lo relevante fue verificado">.

## Notas adicionales de despliegue

- **Variables de entorno nuevas:** `<NOMBRE_EXACTO>` (`env-secrets.mjs set <NOMBRE_EXACTO>` o `--build-arg` si es `NEXT_PUBLIC_*` — nunca valores secretos), o "Ninguna".
- **Build / Docker / caché:** <indicar si requiere `--rebuild` por cambio de `NEXT_PUBLIC_*`>, o "Ninguna".
- **Repos hermanos / orden de despliegue:** <enlazar PR del backend Django; recordar si el backend debe desplegar primero>, o "Ninguna".
```

> Si no hay notas operativas, escribir simplemente `Ninguna` en `## Notas adicionales de despliegue`. Para actualizar un PR abierto usar `gh pr edit <num> --body-file ...`, nunca cerrar y reabrir.
