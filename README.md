# engineering-standards

Fuente única de verdad con las convenciones de arquitectura, patrones técnicos y estándares de ingeniería **Backend (Django + Go)**, **Arquitectura Híbrida/Migración**, **Frontend (Nx + Next.js + React + MUI)** y **Mobile (Flutter + Dart 3)** para desarrollo asistido por agentes de IA (**Codex, Gemini/Antigravity, Claude Code, Cursor** y cualquier agente compatible con Agent Skills).

**Principios centrales:**
1. **Arquitectura compartida en un solo repo:** las convenciones técnicas viven únicamente aquí en forma de skills con carga progresiva (`references/`).
2. **Negocio propio por proyecto:** el modelo de negocio, los flujos de dominio y la operación viven en el `docs/` de cada repositorio.
3. **Cross-stack sin fricción:** al instalarse globalmente, cualquier desarrollador o agente trabajando en Django puede activar `go-core`/`django-go-hybrid`, `react-next-core`/`react-mui-ui` o `flutter-core`/`flutter-ui` al tocar servicios Go, el frontend web o la app móvil hermana (y viceversa).

---

## Skills incluidas (15 skills)

### Backend — Django

| Skill | Perfil | Cuándo se usa |
|---|---|---|
| [`django-core`](skills/django-core/SKILL.md) | **Obligatorio** | Todos los proyectos Django: estilo Python/Ruff, modelos `BaseV3`, serializers, viewsets, servicios, señales, helpers, admin, tests/factories, búsqueda Postgres, eager loading, Excel (`polars+xlsxwriter+COPY` + guía de migración), PDF (WeasyPrint), tablas derivadas, Docker optimizado (local/Cloud Run/Proxmox), GCP/deploy, inicialización, commands, git/PRs y dependencias. |
| [`django-api-saas`](skills/django-api-saas/SKILL.md) | **Aditivo (API/SaaS)** | APIs 100%, multi-tenant (`django-tenants`), `HasRolePermission`, WebSockets/Daphne, `/panel/` interno con CSP + ECharts, captura de errores, integraciones MCP/M2M, OAuth 2.1 + PKCE, webhooks anti-SSRF, idempotencia y contratos E2E. |
| [`django-monolith`](skills/django-monolith/SKILL.md) | **Aditivo (Monolito)** | Monolitos Django + HTMX: templates, ciclo de vida JS (`MyApp`), DataTables, vistas/forms/CRUD, modales, CSS/theming + responsive + entity badges, Select2, sidebar, status register, Google Maps, Driver.js tours, reportes jerárquicos y permisos monolito. |
| [`django-library`](skills/django-library/SKILL.md) | **Aditivo (Librería)** | Librerías Python/Django reutilizables como `django-general-utils` (tests SQLite in-memory, matriz de compatibilidad Python/Django, shims PEP 562, dry-run en consumidores). |

### Backend — Go e Híbrido Django + Go

| Skill | Perfil | Cuándo se usa |
|---|---|---|
| [`go-core`](skills/go-core/SKILL.md) | **Obligatorio (Go)** | Todos los proyectos o servicios Go: estilo/errores RFC 9457, monolito modular (`cmd/{api,worker,ws,cli}`), `chi` + `huma/v2`, JWT/RBAC, `pgx/v5` + `sqlc`, `UUIDv7` + secuencias, `errgroup`, Cloud Tasks, Cobra Jobs, `go test -race`/`testcontainers`, `slog`/OTel, Docker `distroless` y GCP/Proxmox. |
| [`go-backend-patterns`](skills/go-backend-patterns/SKILL.md) | **Aditivo (Go SaaS/SSR/ETL)** | Multi-tenancy por schema (`SET LOCAL search_path`), WebSockets (`coder/websocket`) + `LISTEN/NOTIFY` sin Redis, SSR (`templ` + HTMX + `embed.FS` + CSP) y streaming ETL/Excel (`excelize`)/ClamAV/GCS/Gemini. |
| [`django-go-hybrid`](skills/django-go-hybrid/SKILL.md) | **Aditivo (Híbrido/Migración)** | Evaluar ROI de Go en proyectos Django, diseñar arquitecturas híbridas (WS Gateway, Workers Cloud Tasks I/O, Jobs ETL), tabla homóloga Django → Go y playbook de migración progresiva en 6 fases. |

### Frontend — Nx + Next.js + React + MUI

| Skill | Perfil | Cuándo se usa |
|---|---|---|
| [`react-next-core`](skills/react-next-core/SKILL.md) | **Obligatorio** | Todos los frontends Nx + Next.js: Pages Router dual-file, Bun 1.5, TypeScript 7.1 *side-by-side*, `proxy.ts`, `/_auth/*`, RTK Query (`FieldSelector`, `axiosBaseQuery`), Formik (`withFormik`), ESLint (`no-barrel-files`, `mui-path-imports`), Jest + Cypress 3 capas y sharding, presupuestos de rendimiento (`LazyMotion`), Docker standalone endurecido + Cloud Run/BuildKit/Secret Manager, error reporting, SEO, inicialización y git/PRs. |
| [`react-mui-ui`](skills/react-mui-ui/SKILL.md) | **Aditivo (UI/UX)** | MUI v9, dark mode WCAG (`check:colors`), `AdvancedTable` + `TableFilterBar` + `FilterDrawer`, modales/drawers globales, suite de inputs Formik+MUI + `useAutosave`, `DetailLayout`, visores lazy de documentos (PDF/DOCX/Excel), protocolo `ux-review` (Playwright 4-matrix), `<PermissionGate>` y tours guiados. |
| [`react-library`](skills/react-library/SKILL.md) | **Aditivo (Librería)** | Librerías compartidas React/TS/MUI estilo `react-general-utils` (monorepo `pnpm`, `tsup` ESM+CJS+`.d.ts`, subpath exports sin barrels, `typesVersions`, `peerDependencies`, GitHub Packages con `ignore-scripts=true` y dry-run en consumidores). |

### Mobile — Flutter + Dart 3

| Skill | Perfil | Cuándo se usa |
|---|---|---|
| [`flutter-core`](skills/flutter-core/SKILL.md) | **Obligatorio** | Todas las apps Flutter: estructura `lib/` y estilo Dart, `flutter_bloc` + `bloc_concurrency`, `ClientBloc` con mixins, `FetchStatus` + `cacheDuration` con recuperación pasiva, `dio` + refresh single-flight, login multi-tenant, `QueryFields`, persistencia local `Drift`/`SharedPreferences` offline-first, FVM, Android 11+/isolates, tests en 5 capas (incluidos goldens `alchemist`), profiling y bootstrap. |
| [`flutter-ui`](skills/flutter-ui/SKILL.md) | **Aditivo (UI/UX)** | Material 3 y dark mode WCAG (`applyShimmer`, contenedores semánticos), ergonomía móvil/usabilidad/a11y (`ux-usability-and-a11y.md`), `AppShell` + `SafeArea`, listas paginadas (`InfiniteScroll`, filtros, `.loading()`), `AppPickerSheet`/`RadioGroup`, `flutter_form_builder`, `animations`, tours `showcaseview`, `HtmlText`, escáneres y `GoogleMap`. |
| [`flutter-library`](skills/flutter-library/SKILL.md) | **Aditivo (Librería)** | Librerías compartidas Dart/Flutter en Dart Pub Workspaces (separación Dart puro vs Flutter UI, inversión de dependencias `TokenStore`/`BaseUrlProvider`, entrypoints granulares en `lib/` + `lib/src/`, `@Deprecated` + SemVer, tests aislados y dry-run en apps consumidoras). |

### Utilitarias transversales

| Skill | Perfil | Cuándo se usa |
|---|---|---|
| [`docx-user-manual`](skills/docx-user-manual/SKILL.md) | **Utilitaria** | Pipeline reproducible Pandoc → DOCX → PDF (LibreOffice) para manuales de usuario sin duplicación de imágenes ni saltos rotos. |
| [`dev-planning`](skills/dev-planning/SKILL.md) | **Utilitaria** | Metodología de planificación, estimación con IA (factor 0,6×), etapas ≤ 2 semanas y registro de decisiones `D#`. |

---

## Instalación y sincronización en equipo

Cuando se actualiza este repositorio, **todos los proyectos (Django, Go, React y Flutter) absorben el cambio sin duplicar docs ni abrir PRs de sincronización**.

### Opción A — Clon Git + instalación selectiva por perfil (recomendada)

Para evitar saturar el presupuesto de contexto cargando stacks que el repositorio actual no utiliza (por ejemplo, skills de Django y Go al abrir una app Flutter), `./install.sh` opera por defecto en modo **`--scoped`**:

```bash
git clone https://github.com/tsepulvedacaroca01/engineering-standards.git ~/Proyectos/engineering-standards
cd ~/Proyectos/engineering-standards

# 1. Instalar copias físicas en ~/.agents/standards-store/ y dejar en global solo las utilitarias
./install.sh --scoped                  # añade --all-agents si usas Codex/Cursor

# 2. (Opcional) Instalar skills externas curadas para el stack en standards-store/external-skills/
./install.sh --install-external flutter   # o react | all

# 3. Activar el perfil del stack en cada repositorio (crea .agents/skills.json + .agents/skills/ gitignored)
./install.sh --init-project ~/Proyectos/<mi-app> --profile flutter
./install.sh --init-project ~/Proyectos/<mi-app>   # tras clonar un repo que ya tiene .agents/skills.json
./install.sh --list-profiles              # lista los perfiles disponibles
```

- **Almacén local sin auto-discovery global:** `~/.agents/standards-store/{skills,profiles,external-skills}` contiene copias físicas reales (sin symlinks que rompan la frontera de protección de Antigravity) que **solo se cargan en los proyectos que activan su perfil**.
- **Compatibilidad JetBrains (PyCharm, WebStorm, Android Studio) + Antigravity + Claude/Codex/Cursor:** `--init-project` crea `.agents/skills.json` (versionable en Git para Antigravity), `.agents/.gitignore` (ignora `skills/`) y enlaza en `.agents/skills/` únicamente las skills del perfil activo (leído por IDEs JetBrains y agentes `agentskills.io`, deduplicado automáticamente por Antigravity y siempre al día al correr `engineering-standards-sync`).
- **Global mínimo:** en `~/.agents/skills/`, `~/.gemini/config/skills/` y `~/.claude/skills/` quedan solo las utilitarias transversales (`dev-planning`, `docx-user-manual`). Si trabajas en Claude Code por proyecto, puedes agregar `--with-claude-links` en `--init-project`.
- **Fallback global (cross-stack en una sola ventana):** si prefieres cargar las 15 skills en todos los repositorios a la vez, ejecuta `./install.sh --global`.

Sincronizar actualizaciones y verificar integridad (conserva automáticamente tu modo `scoped` o `global`):

```bash
engineering-standards-sync   # ejecuta git pull --ff-only y luego ./install.sh
./install.sh --check         # verifica store local, perfiles y ausencia de desfases
```

> **Gobernanza de actualizaciones:** toda actualización de `engineering-standards` o de la instalación global de skills (`./install.sh` / `engineering-standards-sync`) **debe ser aprobada explícitamente por el usuario**. El agente de turno **puede recomendar actualizaciones** cuando detecte patrones transversales reutilizables o desfases de instalación, esperando confirmación explícita antes de aplicarlas.

### Opción B — Vía `skills` CLI (compatible con `npx skills`)

```bash
npx skills add tsepulvedacaroca01/engineering-standards -g -y
# Actualizar más adelante:
npx skills update
```

### Aviso automático de actualizaciones en el equipo

Cada proyecto puede integrar `scripts/check_standards_sync.py` en `.pre-commit-config.yaml` o en `SessionStart`: verifica las skills instaladas y revisa `origin/main` como máximo 1 vez cada 24h (offline-safe, timeout 3s).

---

## Estructura estándar de negocio dentro de cada proyecto

```text
<proyecto>/
├── AGENTS.md                 # <= 12 KB (nunca > 24 KB). Declara perfiles, overrides y mapa a docs/
├── CLAUDE.md                 # 1 línea: @AGENTS.md
└── docs/
    ├── 00-project.md         # Dominio, stack/versiones, apps/módulos, auth/roles, infra propia
    ├── apps/                 # (Backend) 1 ficha por app/módulo + README.md con grafo de dependencias
    ├── domain/               # Flujos transversales de negocio
    ├── integrations/         # APIs externas y contratos con repos hermanos (back ↔ front ↔ mobile)
    ├── debt.md               # Bugs conocidos, quirks intencionales y deuda técnica ACTIVA
    ├── ops/                  # Secretos, staging, costos, alertas, audits/ y runbooks/
    └── client/               # (Opcional) Manuales de usuario, matrices cliente, reportes ejecutivos
```

### Combinación de perfiles por tipo de proyecto

| Tipo de proyecto | Perfil (`--profile`) | Skills activadas |
|---|---|---|
| SaaS API Django multi-tenant | `django-api-saas` | `django-core`, `django-api-saas`, utilitarias |
| Monolito Django + HTMX | `django-monolith` | `django-core`, `django-monolith`, utilitarias |
| Híbrido Django + Go / Migración | `django-go-hybrid` | `django-core`, `django-api-saas`, `django-go-hybrid`, `go-core`, `go-backend-patterns` |
| Backend 100 % Go (API / SaaS / Monolito) | `go` | `go-core`, `go-backend-patterns`, utilitarias |
| Librería Django compartida | `django-library` | `django-core`, `django-library` |
| Frontend Nx + Next.js + MUI | `react` | `react-next-core`, `react-mui-ui` + externas UX (`ui-ux-pro-max`, `ux-heuristics`) |
| Librería React/TS compartida | `react-library` | `react-next-core`, `react-mui-ui`, `react-library` |
| App móvil Flutter + BLoC | `flutter` | `flutter-core`, `flutter-ui` + externas UX (`ui-ux-pro-max`, `ux-heuristics`, `flutter-animations`, `flutter-adaptive-ui`) |
| Librería Dart/Flutter compartida | `flutter-library` | `flutter-core`, `flutter-ui`, `flutter-library` |
| Workspace multi-stack completo | `full-stack` | Todas las skills del store |

---

## Gobernanza, tests, MCPs y mantención

- **Suite de tests automatizados (`tests/test_standards.py`):** valida frontmatter (`description ≤ 200` chars), límites de líneas, enlaces a `references/`, perfiles JSON, `install.sh` (`--scoped`/`--global`/`--init-project`/`--check`/`--uninstall`) en un `HOME` aislado y guardia de privacidad:
  ```bash
  python3 -m unittest discover -s tests -v
  ```
- [MAINTENANCE.md](MAINTENANCE.md): presupuesto de tokens (anti-bloat), privacidad de repositorio público y criterios de admisión antes de abrir un PR aquí.
- [MCP_SETUP.md](MCP_SETUP.md): servidores MCP recomendados (`context7`, `playwright`, `context-mode`, Postgres dev) y matriz de configuración para **Codex, Gemini/Antigravity, Claude Code, Cursor** y otros agentes.
