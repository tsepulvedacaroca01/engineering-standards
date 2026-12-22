---
name: flutter-core
description: >-
  Estándar unificado de desarrollo móvil con Flutter y Dart 3 (FVM, flutter_bloc + bloc_concurrency,
  ClientBloc con mixins auto-registrados, FetchStatus, caché con expiración y recuperación pasiva,
  dio con DioInterceptor y refresh single-flight, login multi-tenant en dos pasos, QueryFields con
  tipos contextuales, persistencia local Drift/SharedPreferences para apps offline-first,
  isolates de background, permisos Android 11+, pirámide de tests en 5 capas
  incluyendo goldens alchemist y performance tests, profiling de arranque/jank/APK y bootstrap).
  Usar siempre que se cree, edite, depure, pruebe o inicialice un proyecto o módulo Flutter.
---

# flutter-core — Estándar Unificado de Flutter y Dart 3

Guía transversal para aplicaciones móviles Flutter (`Dart 3`, `FVM`, `material_ui` en Flutter 3.50+) construidas sobre arquitectura `BLoC`/`Cubit`, tanto clientes HTTP (`dio` + `QueryFields`) como apps offline-first (`Drift`), y pruebas en 5 capas.

## Reglas no negociables

1. **Idioma:** Toda la prosa, documentación, comentarios de código (`//`, `///`), mensajes de commit, PRs, errores legibles al usuario y textos visibles de UI van en **español**. Todos los identificadores de código (clases, métodos, campos, rutas de archivo, endpoints y claves JSON) van en **inglés**.
2. **Estructura y separación en 3 ejes:** Organizar `lib/` en `pages/`, `widgets/`, `layout/`, `bloc/state/` (globales), `bloc/<page>/` (locales) y `api/` (`bloc/`, `client/`, `models/<app>/`, `utils/`). Cuando un archivo crezca, decidir por separado: extraer secciones visuales a `lib/widgets/<owner>/` (`_buildX()` > ~150 líneas), extraer solo la lógica async/no-trivial a un `Cubit`, y genericizar átomos repetidos a la raíz de `lib/widgets/`. **Nunca** poner un `Scaffold` dentro de `lib/widgets/`.
3. **BLoC, `ClientBloc` y caché (`cacheDuration`):** `ClientBloc` usa patrón `AbstractClientBloc` + mixins auto-registrados (`super._registerEvents()`). Todo `GetClientEvent` usa `transformer: restartable()` (`bloc_concurrency`) salvo flujos acumulativos (`sequential()`); las mutaciones no llevan transformer. Un campo de `ClientState` por contexto de query (nunca compartir un campo con filtros distintos). Toda página que lea un campo GET con `cacheDuration` (tabs y `Navigator.push`) **debe** incluir el `BlocListener` de recuperación pasiva (`_becameInitial`). Resetear `ClientBloc`, `NavigationBloc` y tracking al cerrar sesión desde `AppShell.dispose()` (nunca desde el listener de auth).
4. **Capa HTTP (`dio`) y `QueryFields`:** Los métodos en `lib/api/client/services/` devuelven `Future<Response<T>>` sin parsear; el parseo ocurre en el handler BLoC. Todo GET declara `QueryFields` en su tipo contextual (`<Entity>ListItem.asQueryParam()`), nunca constantes sueltas ni modelos con todo nullable. En `catch (DioException e)`, usar siempre `e.readableMessage()` (nunca `e.message`). Rutas siempre relativas al `baseUrl` y con trailing slash.
5. **Sesión, refresh y multi-tenancy:** `DioInterceptor` es el único punto para inyectar `Authorization` y refrescar tokens vencidos (`401` + `code: 'token_not_valid'`) vía `TokenRefresher` single-flight (con su propio `Dio` sin interceptor) + `SessionExpiredNotifier`. En apps multi-tenant, resolver el dominio por email en 2 pasos (`resolve-tenant` → `TenantConfig.useDomain` → login). `RestoreSession` por URL no pasa por el interceptor.
6. **Android 11+ (API 30+) e isolates en segundo plano:** Verificar siempre plugins dependientes del SDK contra API 30 (`Permission.photos` es no-op en API ≤ 32; combinar con `Permission.storage` y declarar ambos en `AndroidManifest.xml`). En isolates sin `BuildContext`, llamar `BackgroundLocator.initialize()` antes de registrar, restaurar `TenantConfig.restore()` e invocar `Client()` directo; nunca silenciar excepciones con `catch (_) {}` sin loguear durante diagnóstico (`adb logcat`).
7. **Pirámide de tests en 5 capas:** Unit test obligatorio para funciones puras, enums exhaustivos (cubriendo todos los valores del backend) y reglas de negocio extraídas. `bloc_test` obligatorio para BLoCs/Cubits con lógica (mockeando `Client`/wrappers DI, con `errors:` si hay `rethrow`). Golden test (`alchemist`, `pageDeviceScenarios`) obligatorio para toda página nueva y tarjeta de lista. Performance test (`integration_test/performance/`) obligatorio para listas largas o mapas, siempre con `semanticsEnabled: false`.
8. **Rendimiento medido (no especulativo):** Nunca medir arranque, jank o tamaño en modo `debug`. En cold start en dispositivo físico tras `adb install`, medir tras 4–5+ aperturas (`am force-stop` + `am start -W`) y no confiar en `timeAfterFrameworkInitMicros` de `--trace-startup`. Toda optimización aplica un experimento de control cambiando una variable a la vez y revierte si no mejora la métrica.
9. **Paquetes, generación de código y secretos:** Nunca editar manualmente `*.g.dart`; regenerar con `fvm dart run build_runner build --delete-conflicting-outputs`. Leer variables de entorno con `dotenv.get('KEY')` (nunca `dotenv.env['KEY'] as String`). Prohibido leer, imprimir o commitear `.env` reales.
10. **Control de cambios y trabajo cross-stack:** Commits `[TIPO]: descripción` en español, sin `Co-Authored-By` de IA, y nunca hacer `git commit`/`git push` sin pedido explícito del usuario. Toda actualización a `engineering-standards` o a las skills globales instaladas requiere **aprobación explícita del usuario**; el agente de turno puede recomendar actualizaciones cuando detecte patrones reutilizables o desfases. Para diseño UI/formularios/tours/mapas activar `flutter-ui`; para librerías compartidas activar `flutter-library`; para alinear contratos con backend o web hermana activar `django-core`, `go-core` o `react-next-core`.

## Estructura estándar de un proyecto Flutter

```text
<proyecto-flutter>/
├── lib/
│   ├── main.dart                     # MultiBlocProvider raíz, routing auth, splash
│   ├── layout/shell.dart             # AppShell, AppBar compartido, navegación por tabs
│   ├── pages/                        # Pantallas completas (Scaffold propio, pageRoute())
│   ├── widgets/                      # Átomos compartidos en raíz + <owner>/ por página/widget
│   ├── bloc/
│   │   ├── state/<nombre>/           # BLoCs globales de sesión/dominio (user, navigation, permissions, location)
│   │   └── <page_name>/              # Cubits locales de página (cubit.dart + state.dart)
│   ├── api/
│   │   ├── bloc/                     # ClientBloc (bloc.dart, state.dart, events/*.dart)
│   │   ├── client/                   # AbstractClient, Client, interceptor, refresher, tenant, services/
│   │   ├── models/<app>/             # @JsonSerializable agrupados por app backend + raíz compartida
│   │   └── utils/                    # FetchStatus, QueryFields, PaginationResponse, FormDataX, DioExceptionMessage
│   ├── data/                         # (Apps offline-first) db/, models/, repositories/ (Drift)
│   ├── services/                     # Wrappers inyectables para plugins nativos (TTS, audio, sensores)
│   └── utils/                        # Theme, storages, extensions/, infinite_scroll, tour/
├── test/
│   ├── flutter_test_config.dart      # Config global Alchemist (theme + platformGoldensConfig off)
│   ├── helpers/                      # mocks.dart, pump_widget.dart, golden_devices.dart
│   ├── unit/                         # Espejo de lib/ para funciones puras, enums y reglas
│   ├── bloc/                         # Espejo de lib/ para BLoCs/Cubits y ClientBloc
│   ├── widget/                       # Tests de widgets y recuperación de caché
│   └── golden/                       # Golden tests + goldens/ci/*.png
├── integration_test/performance/     # Timelines reales en dispositivo (semanticsEnabled: false)
├── test_driver/perf_driver.dart      # Exporta TimelineSummary a build/
└── AGENTS.md / CLAUDE.md             # CLAUDE.md de 1 línea: @AGENTS.md
```

## Convenciones de nombres rápidas

| Elemento | Convención | Ejemplo |
|---|---|---|
| Archivos | `snake_case.dart` (inglés) | `order_list_item.dart`, `qr_scanner_page.dart` |
| Ruta de página pushed | `static Route<T> pageRoute(...)` | `OrderDetailPage.pageRoute(pk)` |
| GET lista / detalle | `Get<Recursos>` / `Get<Recurso>` | `GetOrders`, `getOrders`, `orders()` |
| POST / PUT / PATCH / DELETE | `CreateX` / `ReplaceX` / `UpdateX` / `DeleteX` | `UpdateOrder`, `updateOrder`, `updateOrder()` |
| Tipos contextuales API | `<Entity>ListItem` / `<Entity>MapItem` / `<Entity>` | `OrderListItem.kQueryFields` |

## Mapa de referencias (`references/`)

Antes de implementar o revisar cualquier área, leer la referencia correspondiente:

| Si la tarea involucra... | Leer archivo |
|---|---|
| Estructura de `lib/`, `pageRoute()`, separación en 3 ejes, blanks de control, trailing commas, `.loading()`, estilo Dart e imports | [references/structure-and-style.md](references/structure-and-style.md) |
| `ClientBloc`, `FetchStatus`, BLoCs globales vs Cubits, `restartable()`/`sequential()`, `cacheDuration` + recuperación pasiva, `RestoreSession`, reset al logout | [references/bloc-and-state.md](references/bloc-and-state.md) |
| `AbstractClient`/`Client`, `QueryFields`, tipos contextuales, `PaginationResponse`, `FormDataX`, `readableMessage()`, `DioInterceptor`, `TokenRefresher`, multi-tenant | [references/api-client-and-auth.md](references/api-client-and-auth.md) |
| Apps offline-first con `Drift` (`AppDatabase`, migraciones, `PRAGMA foreign_keys`, DAOs, seeder `DoUpdate`), `SettingsCubit` sobre `SharedPreferences` y wrappers inyectables para audio/TTS | [references/local-storage-and-drift.md](references/local-storage-and-drift.md) |
| Android 11+ (API 30+), flujo guiado `PermissionBloc`, `photos` vs `storage`, tracking GPS foreground/background, isolates y `adb logcat` | [references/platform-permissions-and-background.md](references/platform-permissions-and-background.md) |
| Pirámide de 5 capas, `test/helpers/`, unit tests de reglas/enums, `bloc_test` + `Completer`, widget tests de caché, goldens `alchemist` | [references/testing-and-goldens.md](references/testing-and-goldens.md) |
| Cold start (`am start -W` + ART warm-up), jank en DevTools `--profile`, `integration_test/performance/` (`semanticsEnabled: false`, `--no-dds`), `--analyze-size` | [references/performance-and-profiling.md](references/performance-and-profiling.md) |
| Catálogo de paquetes aprobados, FVM (actualización de Flutter, Android Studio, VS Code/Antigravity), dependencias, commits `[TIPO]: desc` y PRs | [references/packages-and-git.md](references/packages-and-git.md) |
| Bootstrap paso a paso de un proyecto Flutter nuevo alineado con `engineering-standards` | [references/project-bootstrap.md](references/project-bootstrap.md) |
