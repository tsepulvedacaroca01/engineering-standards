# Catálogo de Paquetes, Actualización de Dependencias y Git

Stack estándar de dependencias Flutter/Dart, reglas de uso por paquete, ciclo seguro de actualización y convenciones de commits y Pull Requests.

---

## 1. Paquetes aprobados de producción (`dependencies`)

| Paquete | Uso estándar y regla obligatoria |
|---|---|
| `flutter_bloc` | Gestión de estado (`Bloc` para eventos HTTP/dominio global, `Cubit` para orquestación local async no-HTTP). Nunca `Cubit` para llamadas API. |
| `bloc_concurrency` | `restartable()` para GETs reemplazables, `sequential()` para GETs acumulativos en `ClientBloc`. |
| `equatable` | Igualdad estructural en modelos API y estados BLoC (`EquatableMixin`). Incluir **todos** los campos en `props`. |
| `dio` | Cliente HTTP único vía `AbstractClient`. Métodos de servicio devuelven `Future<Response<T>>`; errores siempre vía `e.readableMessage()`. |
| `flutter_dotenv` | Variables de `.env`. Usar `dotenv.get('KEY')` (lanza error descriptivo si falta), nunca `dotenv.env['KEY'] as String`. |
| `json_annotation` | `@JsonSerializable(fieldRename: FieldRename.snake)` en modelos API. Usar `@JsonKey` solo cuando difiera de `snake_case`. |
| `shared_preferences` | Almacenamiento clave-valor ligero (tokens, dominio del tenant, preferencias de sesión). No usar para datos estructurados grandes. |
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
| `build_runner` + `json_serializable` | Generación de `*.g.dart` (`dart run build_runner build --delete-conflicting-outputs`) |
| `bloc_test` | `blocTest`, `MockBloc`, `whenListen` |
| `mocktail` | Mocks sin generación de código (`test/helpers/mocks.dart`) |
| `alchemist` | Golden tests multi-dispositivo determinísticos en CI |

---

## 3. Pinning con FVM y actualización segura de dependencias

- **FVM (`.fvmrc`):** fijar la versión exacta de Flutter por repositorio para evitar diferencias entre desarrolladores y CI. Usar `fvm flutter ...` y `fvm dart ...` cuando el proyecto use FVM.
- **Proceso de actualización por tramos (nunca todo a ciegas):**
  1. Verificar estado actual: `fvm flutter pub outdated` y revisar changelogs de breaking changes.
  2. Actualizar en **tramos lógicos** (1: utilidades/lints; 2: `flutter_bloc`/`dio`/`equatable`/`json_serializable`; 3: plugins nativos Android/iOS como `geolocator`, `mobile_scanner`, `permission_handler`, `google_maps_flutter`).
  3. Regenerar código si cambió `json_serializable`/`build_runner`:
     `fvm dart run build_runner build --delete-conflicting-outputs`.
  4. Revisar cambios nativos requeridos en `android/app/build.gradle*` (AGP, Kotlin, `minSdk`, `compileSdk`) y `ios/Podfile` / `Info.plist`.
  5. Verificar:
     - `fvm dart analyze` (0 errores/warnings nuevos)
     - `fvm flutter test` (suite completa, incluidos goldens)
     - Build real de verificación (`fvm flutter build apk --debug` o `--profile`) y prueba manual en dispositivo Android 11+ si se tocaron plugins de permisos/cámara/ubicación.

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
