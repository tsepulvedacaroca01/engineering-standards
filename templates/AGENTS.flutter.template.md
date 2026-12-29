# AGENTS.md — <Nombre del Proyecto Flutter>

> **Regla de tamaño:** mantener este archivo **< 12 KB** (nunca superar 24 KB para evitar truncamiento en Antigravity). No agregar `@`-imports masivos hacia `docs/`.

## 1. Perfiles de arquitectura activos

Este proyecto sigue las convenciones centralizadas de **`engineering-standards`** (perfil `flutter` en `.agents/skills.json`):
- **Obligatorio:** `flutter-core`
- **Perfil UI/UX:** `flutter-ui` *(Material 3, modo oscuro, ergonomía táctil, usabilidad, accesibilidad, `AppShell`, formularios `flutter_form_builder`, tours `showcaseview`, escáneres, mapas — sustituir por `flutter-library` si este repo es una librería compartida)*
- **Skills externas recomendadas (cargadas por perfil):** `ui-ux-pro-max`, `ux-heuristics`, `flutter-animations`, `flutter-adaptive-ui`

> Para inicializar en tu máquina: `./install.sh --scoped`, `./install.sh --install-external flutter` y `./install.sh --init-project <ruta> --profile flutter`.

## 2. Identidad del proyecto

- **Dominio:** <1–2 líneas explicando qué resuelve la app móvil y quiénes la usan>
- **Tipo:** <App móvil Flutter (Android / iOS) · Multi-tenant / Single-tenant>
- **Stack:** Flutter `<3.x>` (FVM `.fvmrc`), Dart `<3.x>`, `flutter_bloc` + `bloc_concurrency`, `dio`, `json_serializable`, `flutter_form_builder`, `alchemist`, `mocktail`
- **Targets mínimos:** Android `minSdk <30>` (Android 11+), iOS `<14+>`
- **Rama base de PRs:** `<main | stable>`
- **Pantallas y BLoCs reales:**
  - Páginas (`lib/pages/`): `<login>`, `<home/list>`, `<detail>`, `<profile>`
  - BLoCs globales (`lib/bloc/state/`): `<user>`, `<navigation>`, `<permissions>`, `<location>` + `ClientBloc` (`lib/api/bloc/`)
  - Cubits locales (`lib/bloc/`): `<detail_cubit>`, `<form_cubit>` *(no asumir módulos fuera de esta lista)*
- **Backend hermano:** `<nombre-repo-backend>` (`/api/v1/`) *(en apps 100 % offline-first, omitir `ClientBloc`/`dio` y documentar la capa `lib/data/` con `Drift` + `DAOs` + `Repositories`)*

## 3. Overrides y excepciones locales

*(Listar únicamente donde este proyecto difiere temporal o permanentemente de `engineering-standards`. Borrar ítems que no apliquen.)*

- **URL de desarrollo (`.env`):** `BASE_SERVICE_URL=http://10.0.2.2:8000` en emulador Android (`http://<IP-LAN>:8000` en celular físico).
- **Hardware específico:** `<ej. Scanner físico IME con HardwareBarcodeScannerListener | GoogleMap en tab Mapa>`
- **Permisos especiales:** `<ej. locationAlways en Android 11+ redirige a Configuración; photos + storage combinados>`

## 4. Comandos frecuentes

```bash
# Instalar dependencias (con FVM si aplica)
fvm flutter pub get

# Regenerar código (*.g.dart: @JsonSerializable / Drift)
fvm dart run build_runner build --delete-conflicting-outputs

# Análisis estático y formato
fvm dart analyze
fvm dart format --output=none --set-exit-if-changed .

# Suite completa de tests (unit + bloc + widget + golden)
fvm flutter test

# Loop rápido sin goldens / regenerar goldens tras cambio visual intencional
fvm flutter test --exclude-tags golden
fvm flutter test test/golden/ --update-goldens

# Test de rendimiento en dispositivo físico (--no-dds obligatorio)
fvm flutter drive --driver=test_driver/perf_driver.dart \
  --target=integration_test/performance/<flujo>_test.dart --profile --no-dds
```

## 5. Mapa de documentación de negocio (lectura dirigida)

| Necesitas entender... | Leer |
|---|---|
| Visión general, dominio, inventario de pantallas/endpoints y deuda técnica | `docs/00-project.md` |
| Flujos de negocio, máquinas de estado y reglas vistas desde móvil | `docs/domain/<tema>.md` |
| Contratos API, multi-tenancy y tour keys compartidas con el backend hermano | `docs/integrations/<backend>.md` |
| Bugs conocidos, quirks intencionales y deuda técnica activa | `docs/debt.md` |
| Releases, firmas Android/iOS, profiling en dispositivos y runbooks | `docs/ops/` |

## 6. Reglas de mantenimiento del repositorio

- Toda nueva lógica pura, Cubit o regla de negocio incluye su test en `test/unit/` o `test/bloc/` en la misma tarea.
- Toda página nueva (`lib/pages/`) y tarjeta de lista agrega su golden test en `test/golden/` (y el `BlocListener` de recuperación de caché si lee `ClientBloc` con `cacheDuration`).
- Toda pantalla nueva con lista paginada larga o mapa pesado agrega su test en `integration_test/performance/` con `semanticsEnabled: false`.
- Al modificar contratos API o estados de negocio, actualizar `docs/00-project.md` o `docs/domain/` **en el mismo commit**.
- Nunca editar `*.g.dart` manualmente, ni leer/imprimir/commitear secretos en `.env`.
- Nunca ejecutar `git commit`, `git push` ni abrir PRs sin pedido explícito del usuario.
