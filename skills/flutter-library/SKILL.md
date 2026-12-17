---
name: flutter-library
description: >
  Estándares para desarrollar, empaquetar, probar, mantener y publicar librerías compartidas de Dart
  y Flutter instalables entre múltiples aplicaciones (primitivas FetchStatus/QueryFields, kits de
  Dio/BLoC, widgets Material 3 reutilizables, escáneres y tours guiados) gestionadas con Dart Pub
  Workspaces. Cubre separación Dart puro vs Flutter UI, inversión de dependencias (TokenStore,
  BaseUrlProvider), gobernanza de cotas de SDK y paquetes sobre consumidores, entrypoints granulares,
  @Deprecated + SemVer, pruebas aisladas (dart test / flutter test / alchemist) y dry-run en apps
  consumidoras. Activar al trabajar en cualquier paquete o librería Dart/Flutter reutilizable.
---

# Librerías Dart / Flutter Reutilizables

Guía de ingeniería para paquetes compartidos (`<org>_flutter_utils` / `flutter-general-utils`) consumidos por múltiples aplicaciones Flutter vía Git tags, pub privado o path dentro de Dart Pub Workspaces.

> **Convención de idioma:** toda la documentación, comentarios, docstrings (`///`), commits y PRs se
> escriben en **español**. Los identificadores de código (paquetes, bibliotecas, clases, métodos,
> parámetros y rutas de archivo) se escriben en **inglés**.

---

## Referencia detallada

| Área | Referencia | Cuándo consultarla |
|---|---|---|
| **Workspaces, testing y publicación** | [references/packaging-and-testing.md](references/packaging-and-testing.md) | Monorepo con Dart Pub Workspaces (`core_utils`, `dio_bloc_kit`, `flutter_ui_kit`, `flutter_tour_kit`), `lib/src/` privado y entrypoints granulares, contratos de inyección (`TokenStore`, `BaseUrlProvider`), `dart test` vs `flutter test` + `alchemist`, tags SemVer y dry-run con `dependency_overrides` en apps consumidoras |

---

## 1. Principios de una librería Dart/Flutter (vs aplicación consumidora)

1. **Solo primitivas agnósticas de negocio:** la librería contiene infraestructura transversal (`FetchStatus`, `QueryFields`, `PaginationResponse`, `DioExceptionMessage`, `DioInterceptor`, `TokenRefresher`, átomos UI Material 3, `InfiniteScroll`, `HardwareBarcodeScannerListener`, `PageTourMixin`). **Nunca** contiene modelos de dominio concretos, copy específico de un producto, endpoints hardcodeados de una app ni `ClientState` concreto.
2. **Separar estrictamente Dart puro de Flutter UI y plugins nativos:**
   - El paquete núcleo (`core_utils`: `FetchStatus`, `QueryFields`, `PaginationResponse`, extensiones puras) **no importa `package:flutter/...`** ni depende del SDK Flutter; se compila y testea con `dart test` puro en segundos.
   - Los plugins pesados o ligados a permisos nativos (`google_maps_flutter`, `mobile_scanner`, `geolocator`, `background_locator_2`, `showcaseview`) nunca van en el núcleo: viven en paquetes opt-in dedicados (p. ej. `flutter_tour_kit`) o se resuelven mediante interfaces inyectables.
3. **Inversión de dependencias (cero acoplamiento a singletons de app):**
   - La librería **nunca** lee `dotenv.get(...)`, `SharedPreferences.getInstance()` directo sin contrato ni `UserBloc`/`ClientBloc` concretos.
   - Expone interfaces pequeñas (`TokenStore`, `TenantDomainStore`, `BaseUrlProvider`, `TourProgressClient`) que la aplicación consumidora implementa e inyecta al inicializar su cliente o shell.
4. **Entrypoints granulares en `lib/` + implementación privada en `lib/src/`:**
   - Colocar toda la implementación interna bajo `lib/src/` y exponer bibliotecas públicas focalizadas en `lib/<dominio>.dart` (`package:core_utils/fetch.dart`, `package:core_utils/query_fields.dart`) para que el consumidor importe solo lo que usa y ningún caller dependa de rutas `src/`.

---

## 2. Compatibilidad hacia atrás y ciclo de vida de API pública

### 2.1 Deprecaciones controladas sin romper consumidores

- Al renombrar, mover o reemplazar una clase, método o parámetro público:
  1. Mantener el símbolo anterior delegando al nuevo durante al menos un ciclo `minor`.
  2. Anotar con `@Deprecated('Usar <NuevoSimbolo> en su lugar. Se eliminará en vX.0.0.')` para que `dart analyze` avise automáticamente en los proyectos consumidores.
  3. Usar siempre el nuevo símbolo en la propia librería y en sus tests.
- **SemVer estricto:**
  - `patch`: correcciones internas sin cambiar firmas públicas ni rangos de SDK/dependencias.
  - `minor`: nuevos módulos/widgets, parámetros opcionales retrocompatibles o ampliación de cotas superiores.
  - `major`: eliminación de símbolos `@Deprecated`, cambios de firma/tipos en `FetchStatus`/`Client` o subida del piso mínimo de Dart/Flutter/`flutter_bloc`/`dio`.

### 2.2 Higiene entre versiones de Dart, Flutter y paquetes base

| Zona crítica | Regla obligatoria |
|---|---|
| **SDK Dart y Flutter (`environment`)** | Declarar el piso mínimo real (`sdk: ^3.x.0`, `flutter: '>=3.x.0'`) alineado con el consumidor más conservador (incluyendo soporte Android 11 / API 30 en wrappers nativos). |
| **`flutter_bloc` y `bloc_concurrency`** | No asumir eventos concretos de una app; exponer clases base abstractas (`AbstractClientBloc`, `GetClientEvent`, `MutationClientEvent`) compatibles con `bloc_concurrency`. |
| **Material 3 y `ColorScheme`** | Usar únicamente tokens actuales de `ColorScheme` (`surfaceContainerHigh`, `surfaceContainerHighest`, `onSurface.withValues(alpha: ...)`), nunca propiedades deprecadas de Material 2 (`background`, `withOpacity()`, `ThemeData.primaryColor`). |
| **`showcaseview` y overlays** | Aceptar callbacks/traducciones inyectables y fijar colores explícitos desde `ColorScheme` en `didChangeDependencies()`, sin asumir un `AppTheme` fijo. |

---

## 3. Gobernanza de versiones y publicación a consumidores

1. **La librería manda sobre las cotas de sus dependencias compartidas:** antes de subir `flutter_bloc`, `dio`, `flutter_form_builder`, `showcaseview` o el SDK de Dart/Flutter en una aplicación consumidora, validar compatibilidad y actualizar las cotas primero en la librería.
2. **Los cambios no se propagan solos:** los consumidores fijan tag Git o versión exacta en `pubspec.lock`; no reciben correcciones hasta actualizar su referencia y ejecutar `fvm flutter pub upgrade <paquete>`.
3. **Flujo obligatorio de cambio y release:**
   - Trabajar en rama o `git worktree` dedicado y pasar la línea base (`dart analyze --fatal-infos`, `dart format`, `dart test` / `flutter test`).
   - Validar los paquetes modificados con un **dry-run en al menos una aplicación consumidora** mediante `dependency_overrides` temporales (ver [references/packaging-and-testing.md](references/packaging-and-testing.md)), limpiando luego `dependency_overrides` antes de commitear.
   - Publicar mediante tag SemVer (`vX.Y.Z`) o registro privado documentando qué consumidores se benefician y qué migraciones requiere la versión.

---

## 4. Calidad de código y alcance de cambios

- **Análisis y formato estrictos:** exigir `dart analyze --fatal-infos` y `dart format --output=none --set-exit-if-changed .` limpios en todo archivo creado o modificado (si código legado tiene deuda previa, no refactorizar módulos ajenos de paso).
- **Bugs preexistentes confirmados:** documentarlos con un test de caracterización que fije el comportamiento actual antes de decidir si el fix es `patch` o un cambio `major` para consumidores.
