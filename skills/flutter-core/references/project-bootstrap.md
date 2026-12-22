# Bootstrap de un Nuevo Proyecto Flutter

Checklist paso a paso para inicializar una aplicación Flutter alineada desde el día 1 con `engineering-standards` (`flutter-core` + `flutter-ui`).

---

## 1. Versión de SDK, IDEs y archivos raíz

1. Crear el proyecto y fijar la versión exacta con FVM (versionando `.fvmrc` en Git):
   ```sh
   flutter create --org com.<org> <app_name>
   cd <app_name>
   fvm use <version_estable>          # o `fvm use stable --pin` para fijar la última estable
   ```
2. Configurar `.gitignore` asegurando excluir:
   - `.env` (mantener solo `.env.template` versionado con claves vacías/placeholder)
   - `.fvm/` (symlinks locales de FVM; `.fvmrc` sí se versiona)
   - `build/`, `.dart_tool/`, `coverage/`, `flutter_*.log`
3. Configurar el SDK de FVM en los IDEs:
   - **VS Code / Antigravity:** crear `.vscode/settings.json` con `"dart.flutterSdkPath": ".fvm/flutter_sdk"` y exclusiones de `**/.fvm` (ver `packages-and-git.md` § 3.3).
   - **Android Studio:** apuntar *Flutter SDK path* a `<proyecto>/.fvm/flutter_sdk` y excluir `.fvm` del indexado (ver `packages-and-git.md` § 3.3).
4. Configurar `analysis_options.yaml` sobre `package:flutter_lints/flutter.yaml` excluyendo `build/**`, `android/**`, `ios/**`, `web/**`, `linux/**`, `macos/**`, `windows/**` (y opcionalmente `**/*.g.dart` si es necesario).
5. Configurar `.env.template`:
   ```env
   BASE_SERVICE_URL=http://10.0.2.2:8000
   ```
   Agregar `- .env` en `pubspec.yaml > flutter > assets`.

---

## 2. Dependencias base (`pubspec.yaml`)

### Producción (`dependencies`)
- Estado y red: `flutter_bloc`, `bloc_concurrency`, `equatable`, `dio`, `json_annotation`, `meta`
- Utilidades y UI: `flutter_dotenv`, `shared_preferences`, `animations`, `shimmer`, `flutter_html` *(y `material_ui` en Flutter 3.47+/3.50+ como paquete Material 3 desacoplado)*
- Formularios: `flutter_form_builder`, `form_builder_extra_fields`, `form_builder_validators`
- **Apps offline-first:** sustituir `dio`/`json_serializable` por `drift` + `drift_flutter` (`dependencies`) y `drift_dev` (`dev_dependencies`); ver [local-storage-and-drift.md](local-storage-and-drift.md).
- Si se consumen librerías compartidas del equipo (`flutter-general-utils`): referenciar paquetes por `git` + `ref: vX.Y.Z` (o registro pub privado) y separar solo los kits necesarios (Dart puro vs UI).

### Desarrollo (`dev_dependencies`)
- `flutter_test`, `integration_test`, `flutter_driver` (SDK)
- `flutter_lints`, `build_runner`, `json_serializable`
- `bloc_test`, `mocktail`, `alchemist`

---

## 3. Esqueleto mínimo en `lib/`

Crear la estructura base antes de implementar el primer módulo de negocio:

```text
lib/
├── main.dart
├── layout/shell.dart
├── pages/
├── widgets/
│   ├── section_card.dart
│   ├── detail_row.dart
│   ├── skeleton_box.dart
│   └── status_filter_bar.dart
├── bloc/
│   └── state/
│       ├── user/              # bloc.dart, state.dart, events/{event.dart,auth.dart}
│       ├── navigation/        # bloc.dart, state.dart, events/event.dart
│       └── permissions/       # bloc.dart, state.dart, events/event.dart (si usa permisos nativos)
├── api/
│   ├── utils/
│   │   ├── fetch.dart                 # sealed class FetchStatus<T>
│   │   ├── query_fields.dart          # typedef QueryFields + .asQueryParam()
│   │   ├── pagination.dart            # PaginationResponse<T> + Links
│   │   ├── form_data.dart             # FormDataX
│   │   └── dio_exception_message.dart   # readableMessage()
│   ├── client/
│   │   ├── client.dart                # AbstractClient + Client
│   │   ├── interceptor.dart           # DioInterceptor (Bearer + refresh single-flight)
│   │   ├── token_refresher.dart       # TokenRefresher (Dio propio)
│   │   ├── session_expired_notifier.dart
│   │   ├── tenant_config.dart         # Si la app es multi-tenant
│   │   └── services/
│   ├── bloc/
│   │   ├── bloc.dart                  # AbstractClientBloc + cacheDuration + ClientBloc
│   │   ├── state.dart                 # ClientState
│   │   └── events/event.dart          # GetClientEvent, MutationClientEvent, ResetClient, _ExpireCache
│   └── models/
└── utils/
    ├── theme.dart                     # AppTheme.light / AppTheme.dark (Material 3)
    ├── token_storage.dart
    ├── tenant_storage.dart            # Si es multi-tenant
    ├── infinite_scroll.dart
    └── extensions/widget.dart         # applyShimmer() con surfaceContainerHigh/Highest
```

---

## 4. Esqueleto de tests y rendimiento

1. **`test/flutter_test_config.dart`:** configurar `AlchemistConfig(theme: AppTheme.light, platformGoldensConfig: const PlatformGoldensConfig(enabled: false))`.
2. **`test/helpers/mocks.dart`:** centralizar `MockClient`, `MockClientBloc`, `MockUserBloc`, `MockNavigationBloc`.
3. **`test/helpers/pump_widget.dart`:** helper `pumpTestWidget()` con `MaterialApp(theme: AppTheme.light, home: Scaffold(body: child))`.
4. **`test/helpers/golden_devices.dart`:** `kGoldenDevices` (`360x800`, `414x896`, `768x1024`), `deviceScenarios()` y `pageDeviceScenarios()`.
5. **`test_driver/perf_driver.dart` + `integration_test/performance/`:** copiar la base del driver genérico y crear el primer test de scroll con `semanticsEnabled: false`.

---

## 5. Documentación y verificación inicial

1. Crear `AGENTS.md` a partir de `templates/AGENTS.flutter.template.md` (< 12 KB) declarando `flutter-core` y `flutter-ui`.
2. Crear `CLAUDE.md` con una sola línea: `@AGENTS.md`.
3. Crear `docs/00-project.md`, `docs/domain/` (flujos/estados de negocio vistos desde móvil), `docs/integrations/` (contrato con el backend hermano) y `docs/debt.md`.
4. Verificar que todo arranque limpio:
   ```sh
   fvm flutter pub get
   fvm dart run build_runner build --delete-conflicting-outputs
   fvm dart analyze
   fvm flutter test
   ```
