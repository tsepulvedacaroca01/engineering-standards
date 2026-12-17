# Workspaces Dart/Flutter, Contratos DI, Testing y Dry-Run en Consumidores

Guía operativa para estructurar, probar, versionar y distribuir librerías compartidas Dart/Flutter con Dart Pub Workspaces sin acoplamiento de negocio ni regresiones en aplicaciones consumidoras.

---

## 1. Estructura recomendada con Dart Pub Workspaces

Usar **Dart Pub Workspaces** (`sdk: ^3.6.0+`) para resolver dependencias de todos los paquetes del monorepo con un único `pubspec.lock` en la raíz:

```text
flutter-general-utils/
├── pubspec.yaml                      # workspace: [packages/*]
├── analysis_options.yaml             # Reglas compartidas estrictas
├── packages/
│   ├── core_utils/                   # Dart puro (cero dependencia de Flutter SDK)
│   │   ├── lib/
│   │   │   ├── fetch.dart            # FetchStatus<T>
│   │   │   ├── query_fields.dart     # QueryFields + .asQueryParam()
│   │   │   ├── pagination.dart       # PaginationResponse<T> + Links
│   │   │   └── src/                  # Implementación privada
│   │   ├── test/
│   │   └── pubspec.yaml              # resolution: workspace
│   ├── dio_bloc_kit/                 # Dio + flutter_bloc + bloc_concurrency
│   │   ├── lib/
│   │   │   ├── client.dart           # AbstractClient, DioInterceptor, TokenRefresher, TenantConfig
│   │   │   ├── errors.dart           # DioExceptionMessage.readableMessage()
│   │   │   ├── form_data.dart        # FormDataX
│   │   │   ├── client_bloc.dart      # AbstractClientBloc + _scheduleCacheExpiry
│   │   │   └── src/
│   │   └── pubspec.yaml
│   ├── flutter_ui_kit/               # Primitivas Material 3 (sin plugins pesados)
│   │   ├── lib/
│   │   │   ├── shimmer.dart          # applyShimmer() + SkeletonBox
│   │   │   ├── lists.dart            # InfiniteScroll, SearchFilterField, StatusFilterBar, GroupSectionHeader, ListResultCount
│   │   │   ├── cards.dart            # SectionCard, DetailRow, NumberBadge
│   │   │   ├── html_text.dart        # HtmlText (flutter_html)
│   │   │   ├── scanner_listener.dart # HardwareBarcodeScannerListener
│   │   │   └── src/
│   │   └── pubspec.yaml
│   └── flutter_tour_kit/             # Paquete opt-in (aisla dependencia de showcaseview)
│       ├── lib/
│       │   ├── tour.dart             # PageTourMixin, TourReplayRequester, shouldAutoStartTour
│       │   └── src/
│       └── pubspec.yaml
└── .github/workflows/ci.yml          # format + analyze + dart/flutter test por paquete
```

### `pubspec.yaml` raíz vs paquetes

```yaml
# pubspec.yaml (raíz del monorepo)
name: flutter_general_utils_workspace
publish_to: none
environment:
  sdk: ^3.12.0
workspace:
  - packages/core_utils
  - packages/dio_bloc_kit
  - packages/flutter_ui_kit
  - packages/flutter_tour_kit
```

```yaml
# packages/core_utils/pubspec.yaml
name: core_utils
version: 0.1.0
resolution: workspace
environment:
  sdk: ^3.12.0
dependencies:
  equatable: ^2.0.7
dev_dependencies:
  test: ^1.25.0
```

---

## 2. Visibilidad, entrypoints e inversión de dependencias

### Reglas de exportación

- **Todo lo interno va en `lib/src/`:** ninguna aplicación consumidora debe importar `package:<pkg>/src/...`.
- **Entrypoints granulares en `lib/`:** exponer archivos pequeños por dominio (`fetch.dart`, `query_fields.dart`, `shimmer.dart`) con `export 'src/...';` (usando `show`/`hide` explícitos cuando convenga). Evitar un único barrel gigante que arrastre `dio`, `flutter_html` o `showcaseview` a quien solo usa `FetchStatus`.

### Contratos de inyección de dependencias (sin acoplar `SharedPreferences`/`dotenv`)

En la app pueden usarse `TokenStorage` (`SharedPreferences`) y `dotenv.get('BASE_SERVICE_URL')`, pero **en la librería** esos mecanismos deben ser interfaces abstractas inyectadas:

```dart
abstract interface class TokenStore {
  Future<String?> getAccessToken();
  Future<String?> getRefreshToken();
  Future<void> saveTokens({required String access, required String refresh});
  Future<void> clear();
}

abstract interface class BaseUrlProvider {
  String get currentBaseUrl;
}
```

- La librería recibe `TokenStore` y `BaseUrlProvider` por constructor en `DioInterceptor` y `TokenRefresher`.
- La app consumidora provee la implementación concreta sobre `SharedPreferences` + `TenantConfig` (o almacenamiento seguro) sin modificar el código de la librería.
- Así también se testea `DioInterceptor` y `TokenRefresher` en memoria sin platform channels reales.

---

## 3. Estrategia de testing y calidad

| Tipo de paquete | Runner | Qué probar |
|---|---|---|
| `core_utils` (Dart puro) | `dart test` | `FetchStatus` (transiciones, `fulfilledStatuses`, `deleteHistory`), `QueryFields` anidado, `PaginationResponse`, extensiones de fecha/color/string |
| `dio_bloc_kit` | `flutter test` / `dart test` | `DioExceptionMessage` (DRF `detail`, `non_field_errors`, listas anidadas `[["msg"]]`), `TokenRefresher` single-flight con `Completer`, `AbstractClientBloc` (`restartable`/`sequential`/`cacheDuration`) |
| `flutter_ui_kit` | `flutter test` + `alchemist` | Widget tests de debounce (`SearchFilterField`), filtros (`StatusFilterBar`), focus recovery en `HardwareBarcodeScannerListener`, y goldens claro/oscuro (`applyShimmer` en M3) |
| `flutter_tour_kit` | `flutter test` | `shouldAutoStartTour`, `TourReplayRequester` (sin levantar overlays reales de `showcaseview`) |

### Comandos de verificación en CI

```sh
fvm dart format --output=none --set-exit-if-changed .
fvm dart analyze --fatal-infos
fvm dart test packages/core_utils
fvm flutter test packages/dio_bloc_kit packages/flutter_ui_kit packages/flutter_tour_kit
```

---

## 4. Distribución y protocolo obligatorio de dry-run en consumidores

### Formas de consumo soportadas

- **Vía Git monorepo (tag SemVer):**
  ```yaml
  dependencies:
    core_utils:
      git:
        url: git@github.com:<org>/flutter-general-utils.git
        path: packages/core_utils
        ref: v1.2.0
  ```
- **Vía registro pub privado (si aplica):** publicar cada paquete versionado con `dart pub publish` tras validar dependencias cruzadas.

### Dry-run obligatorio en app consumidora antes de etiquetar/publicar

Antes de crear un tag `vX.Y.Z` o publicar un cambio que altere firmas, `AbstractClientBloc`, `DioInterceptor` o widgets UI:

1. En una copia limpia de la aplicación consumidora real, apuntar temporalmente en su `pubspec.yaml` con `dependency_overrides`:
   ```yaml
   dependency_overrides:
     core_utils:
       path: ../flutter-general-utils/packages/core_utils
     flutter_ui_kit:
       path: ../flutter-general-utils/packages/flutter_ui_kit
   ```
2. Ejecutar dentro del consumidor:
   ```sh
   fvm flutter pub get
   fvm dart analyze
   fvm flutter test
   ```
3. Confirmar que no aparecen errores de tipos, conflictos de versiones de `flutter_bloc`/`dio`/`equatable`, ni regresiones en golden tests.
4. **Revertir `dependency_overrides` y `pubspec.lock` en el consumidor** antes de cerrar el dry-run (nunca commitear `dependency_overrides` apuntando a rutas locales).
5. Etiquetar `vX.Y.Z` en la librería y actualizar el consumidor con `fvm flutter pub upgrade <paquete>`.
