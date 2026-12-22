# Catálogo de Paquetes, Actualización de Dependencias y Git

Stack estándar de dependencias Flutter/Dart, reglas de uso por paquete, ciclo seguro de actualización y convenciones de commits y Pull Requests.

---

## 1. Paquetes aprobados de producción (`dependencies`)

| Paquete | Uso estándar y regla obligatoria |
|---|---|
| `flutter_bloc` | Gestión de estado (`Bloc` para eventos HTTP o dominio global complejo; `Cubit` para orquestación local async no-HTTP o estado global simple como `SettingsCubit`). Nunca `Cubit` para llamadas API. |
| `bloc_concurrency` | `restartable()` para GETs reemplazables, `sequential()` para GETs acumulativos en `ClientBloc`. |
| `equatable` | Igualdad estructural en modelos API y estados BLoC (`EquatableMixin`). Incluir **todos** los campos en `props`. |
| `dio` | Cliente HTTP único vía `AbstractClient`. Métodos de servicio devuelven `Future<Response<T>>`; errores siempre vía `e.readableMessage()`. |
| `flutter_dotenv` | Variables de `.env`. Usar `dotenv.get('KEY')` (lanza error descriptivo si falta), nunca `dotenv.env['KEY'] as String`. |
| `json_annotation` | `@JsonSerializable(fieldRename: FieldRename.snake)` en modelos API. Usar `@JsonKey` solo cuando difiera de `snake_case`. |
| `shared_preferences` | Almacenamiento clave-valor ligero (tokens, dominio del tenant, preferencias de sesión, filtros persistidos). No usar para datos estructurados grandes. |
| `material_ui` | Paquete Material 3 desacoplado oficialmente desde Flutter 3.47+ (congelado en 3.44, legacy deprecado en 3.50+; `import 'package:material_ui/material_ui.dart';`). Usar `RadioGroup<T>` (Flutter 3.35+ / `material_ui`) en lugar de propiedades deprecadas de `RadioListTile`. |
| `drift` + `drift_flutter` | Persistencia relacional local tipada para apps offline-first (`PRAGMA foreign_keys = ON`, migraciones incrementales, tests con `NativeDatabase.memory()`). |
| `flutter_tts` / `audioplayers` | Audio y síntesis de voz encapsulados detrás de interfaces mínimas (`TtsSpeaker`, `SoundPlayer`) para inyectar fakes en tests. |
| `shimmer` | Skeletons vía `widget.applyShimmer()` usando tokens M3 (`surfaceContainerHigh`/`surfaceContainerHighest`), nunca grises fijos. |
| `flutter_html` | Envuelto en `HtmlText` para campos rich-text/CKEditor del backend; prohibido mostrar HTML crudo con `Text()`. |
| `animations` | `FadeThroughTransition`, `SharedAxisTransition`, `FadeScaleTransition`, `OpenContainer`. |
| `flutter_form_builder` + `form_builder_extra_fields` + `form_builder_validators` | Todos los formularios (`GlobalKey<FormBuilderState>`, `saveAndValidate()`, mensajes de error en español). |
| `flutter_polyline_points` | **Solo** método estático `PolylinePoints.decodePolyline(encoded)` para polilíneas ya calculadas por backend (OSRM). No instanciar con API key. |
| `showcaseview` | Tours guiados encapsulados en `PageTourMixin` (`scope: tourKey` explícito en cada `Showcase`). |
| `mobile_scanner` | Escaneo unificado QR + 1D vía `QrScannerPage` reutilizable. |
| `permission_handler` / `geolocator` / `image_picker` / `google_maps_flutter` | Envolver llamadas estáticas críticas en servicios inyectables para poder testear con `mocktail`. |
| `meta` | Declarar explícitamente en `dependencies` si el código de producción usa anotaciones como `@visibleForTesting`. |

### Regla `dependencies` vs `dev_dependencies`

- Paquetes usados solo para generar datos falsos de test o demos (p. ej. `flutter_lorem`) viven **exclusivamente en `dev_dependencies`**, nunca en `dependencies` de producción.

---

## 2. Paquetes aprobados de desarrollo (`dev_dependencies`)

| Paquete | Propósito |
|---|---|
| `flutter_test` / `integration_test` / `flutter_driver` | Tests unitarios, widget y timelines de rendimiento en dispositivo |
| `flutter_lints` | Reglas de análisis estático base en `analysis_options.yaml` |
| `build_runner` + `json_serializable` + `drift_dev` | Generación de `*.g.dart` (`fvm dart run build_runner build --delete-conflicting-outputs`) |
| `bloc_test` | `blocTest`, `MockBloc`, `whenListen` |
| `mocktail` | Mocks sin generación de código (`test/helpers/mocks.dart`) |
| `alchemist` | Golden tests multi-dispositivo determinísticos en CI |

---

## 3. FVM: flujo diario, actualización de Flutter, IDEs y dependencias

### 3.1 Flujo base con FVM (`.fvmrc` vs `.fvm/`)

- **`.fvmrc` (versionado en Git):** fija la versión exacta de Flutter por repositorio (`{"flutter": "<version>"}`) para evitar diferencias entre desarrolladores y CI.
- **`.fvm/` (ignorado en `.gitignore`):** contiene el symlink local `.fvm/flutter_sdk` hacia la caché instalada de FVM. Nunca commitear `.fvm/`.
- **Al clonar un proyecto existente:**
  ```sh
  fvm install          # descarga la versión de .fvmrc y crea .fvm/flutter_sdk
  fvm flutter pub get
  ```
- **En terminal, scripts y agentes:** usar siempre `fvm flutter ...` y `fvm dart ...` (no confiar en el SDK global del `PATH`).

### 3.2 Cómo actualizar la versión de Flutter con FVM

1. Consultar versiones estables disponibles:
   ```sh
   fvm releases
   ```
2. Fijar la versión exacta en `.fvmrc` (evitar dejar `"stable"` flotante):
   ```sh
   fvm use <nueva-version>          # o `fvm use stable --pin` para fijar la última estable
   ```
3. Revisar si `environment.sdk` en `pubspec.yaml` requiere actualización, auditar paquetes y actualizarlos por tramos según § 3.4 (evitar `fvm flutter pub upgrade` masivo a ciegas si hay saltos importantes):
   ```sh
   fvm flutter pub outdated
   ```
4. Limpiar artefactos previos y reinstalar dependencias:
   ```sh
   fvm flutter clean && fvm flutter pub get
   # En macOS/iOS, actualizar Pods también:
   # cd ios && pod install --repo-update && cd ..
   ```
5. Regenerar archivos `*.g.dart`:
   ```sh
   fvm dart run build_runner build --delete-conflicting-outputs
   ```
6. Revisar compatibilidad nativa si hubo salto de versión mayor/menor (`android/settings.gradle*`, `android/app/build.gradle*` — AGP, Gradle, Kotlin, `compileSdk` — e `ios/Podfile`).
7. Verificar antes de cerrar el cambio:
   - `fvm dart analyze`
   - `fvm flutter test` (incluidos goldens; regenerar solo si un cambio intencional del SDK alteró el renderizado)
   - Build real (`fvm flutter build apk --debug` o `--profile`)
8. Versionar `.fvmrc`, `pubspec.yaml`, `pubspec.lock` y ajustes nativos (nunca `.fvm/`).

### 3.3 Configuración de IDEs con FVM

#### VS Code y Antigravity

Ambos comparten la configuración por workspace en `.vscode/settings.json` y la extensión oficial de Dart/Flutter:

```json
{
  "dart.flutterSdkPath": ".fvm/flutter_sdk",
  "search.exclude": {
    "**/.fvm": true
  },
  "files.watcherExclude": {
    "**/.fvm": true
  }
}
```

- Verificar en la barra de estado inferior que la versión activa de Flutter coincida con `.fvmrc`.
- Tras cambiar versión con `fvm use <nueva-version>`, ejecutar **Dart: Restart Analysis Server** (o **Developer: Reload Window**) para que el analizador recargue el SDK desde `.fvm/flutter_sdk`.
- En terminal integrada y comandos ejecutados por agentes, mantener el prefijo `fvm` (`fvm flutter`, `fvm dart`).

#### Android Studio / IntelliJ IDEA

1. Abrir **Settings / Preferences → Languages & Frameworks → Flutter** y fijar **Flutter SDK path** apuntando al symlink del proyecto: `<proyecto>/.fvm/flutter_sdk` (al usar el symlink en lugar de la ruta de versión fija, futuras actualizaciones con `fvm use` se reflejan automáticamente).
2. Confirmar en **Languages & Frameworks → Dart** que **Dart SDK path** apunte a `<proyecto>/.fvm/flutter_sdk/bin/cache/dart-sdk`.
3. Excluir `.fvm` del indexado (**Click derecho sobre `.fvm` → Mark Directory as → Excluded**, o en *Ignored Files and Folders* / `*.iml`) para evitar archivos duplicados en búsquedas y consumo extra de memoria.
4. Tras actualizar versión con `fvm use`, ejecutar **Pub get**, **Sync Project with Gradle Files** y reiniciar el **Dart Analysis Server** si persisten falsos positivos en caché.

### 3.4 Actualización segura de dependencias por tramos

- **Higiene previa antes de subir versiones:** auditar imports reales en `lib/` y `test/` para eliminar dependencias sin uso (p. ej. `uuid` o `cupertino_icons` en apps 100 % Material) antes de ejecutar upgrades mayores o migraciones de SDK.
- Actualizar en **tramos lógicos** (nunca todo a ciegas):
  1. Utilidades/lints (`flutter_lints`, `equatable`, `flutter_dotenv`).
  2. Estado, red, persistencia y generación (`flutter_bloc`, `bloc_concurrency`, `dio`, `drift`/`drift_dev`, `json_annotation`/`json_serializable`, `build_runner`).
  3. Plugins nativos Android/iOS (`geolocator`, `mobile_scanner`, `permission_handler`, `google_maps_flutter`).
- Tras cada tramo: regenerar `*.g.dart`, validar `android/app/build.gradle*` e `ios/Podfile`, correr `fvm dart analyze`, `fvm flutter test`, build real y probar en dispositivo Android 11+ si se tocaron permisos, cámara o ubicación.

---

## 4. Convenciones Git, Commits y Pull Requests

### Commits

- Idioma: **español**.
- Formato: `[TIPO]: descripción concisa en minúscula tras dos puntos` (o convención equivalente `[TIPO] ...` si el repo ya la usa; preferir `[TIPO]: ...` unificado).
- Tipos permitidos: `[ADD]`, `[FIX]`, `[UPDATE]`, `[REFACTOR]`, `[DOCS]`, `[TEST]`, `[CHORE]`.
- **Nunca** incluir trailers `Co-Authored-By:` de herramientas o agentes de IA.
- Usar `git add <pathspec>` explícito (nunca `git add -A` ni `git add .` para evitar subir `.env`, logs `flutter_*.log` o `build/`).
- **Nunca** ejecutar `git commit`, `git push` ni abrir PRs sin instrucción explícita del usuario.

### Pull Requests (4 secciones en español)

1. **Resumen:** qué cambia y por qué (problema de producto o bug resuelto).
2. **Cambios principales:** lista acotada de módulos/pantallas/BLoCs afectados.
3. **Verificación:** salida de `dart analyze`, `flutter test` (incluyendo goldens actualizados si aplica) y pruebas en dispositivo/emulador (indicando versión Android/iOS).
4. **Notas / Riesgos:** migraciones de `.env.template`, permisos nuevos en manifest/`Info.plist` o actualizaciones requeridas en el backend hermano.
