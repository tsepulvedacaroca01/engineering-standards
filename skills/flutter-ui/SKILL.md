---
name: flutter-ui
description: >-
  Estándares UI/UX Flutter + M3: dark mode WCAG, usabilidad, accesibilidad, listas, filtros,
  formularios, animaciones, tours, escáneres y mapas. Activar al diseñar o mejorar pantallas Flutter.
---

# Estándares de UI/UX en Flutter + Material 3

Guía de ingeniería para construir interfaces móviles consistentes, adaptativas a modo claro/oscuro, sin overflows y verificadas con golden tests multi-dispositivo.

> **Convención de idioma:** toda la prosa, comentarios, textos visibles de UI, mensajes de validación y commits se escriben en **español**. Todos los identificadores de código (clases, widgets, props, rutas y archivos) se escriben en **inglés**.

---

## Mapa de referencias

Consultar la referencia específica **antes** de escribir o modificar una pantalla o widget:

| Área | Referencia | Cuándo consultarla |
|---|---|---|
| **Diseño UX, usabilidad y a11y** | [references/ux-usability-and-a11y.md](references/ux-usability-and-a11y.md) | Ergonomía táctil (*thumb zone*, 48×48 dp), jerarquía visual y densidad, 8 heurísticas móviles, microcopy en español, contraste WCAG AA, `Semantics`/`tooltip`, `textScaler`, `disableAnimationsOf`, layout adaptativo |
| **Widgets, listas y theming** | [references/widgets-lists-and-theming.md](references/widgets-lists-and-theming.md) | `AppTheme` M3, `applyShimmer()` en dark mode, contraste WCAG en contenedores semánticos, `AppShell` + `SafeArea`, acceso seguro a BLoC, `InfiniteScroll`, `RefreshIndicator`, `SearchFilterField` + `StatusFilterBar` + `GroupSectionHeader`, `.loading()`, `AppPickerSheet`, `RadioGroup<T>`, `HtmlText` |
| **Formularios y escáneres** | [references/forms-and-scanners.md](references/forms-and-scanners.md) | `flutter_form_builder` + validadores, layout adaptativo (`420`/`600`), cámara unificada QR/1D (`QrScannerPage`), lector físico enterprise (`HardwareBarcodeScannerListener` en `OverlayEntry` + devolución de foco) |
| **Animaciones y tours** | [references/animations-and-tours.md](references/animations-and-tours.md) | `FadeThroughTransition`, `SharedAxisTransition`, `FadeScaleTransition`, `OpenContainer`, `PageTourMixin` (`showcaseview`), `scope: tourKey` obligatorio, `colorScheme.primary`, `dispose()` defensivo |
| **Mapas y geoespacial** | [references/maps-and-geospatial.md](references/maps-and-geospatial.md) | Mapa reutilizable en 3 capas (orquestador, funciones puras `geometry.dart`, `IconsCubit`), `PolylinePoints.decodePolyline`, `SafeArea` solo en `GoogleMap`, conflicto de gestos en `BottomSheet` |

---

## Invariantes no negociables de UI/UX Flutter

1. **Material 3 y modo oscuro desde el diseño:**
   - Usar tokens de `Theme.of(context).colorScheme` (`surfaceContainerHigh`, `surfaceContainerHighest`, `onSurface.withValues(alpha: ...)`).
   - **Prohibido** hardcodear `Colors.grey.shadeXXX` en skeletons o shimmers (se ven blancos sobre fondo oscuro).
   - **Prohibido** depender de `ThemeData.primaryColor` legacy en paquetes externos (p. ej. `showcaseview`); fijar `colorScheme.primary` y `colorScheme.onPrimary` explícitos.
2. **`Scaffold` exclusivo de páginas y shell:**
   - Solo `lib/pages/` y `lib/layout/shell.dart` crean `Scaffold`. Un widget en `lib/widgets/` **nunca** incluye su propio `Scaffold` (causa bugs reales de posicionamiento en `PlatformView` como `GoogleMap`).
3. **Acceso seguro a BLoCs desde widgets:**
   - Inicializar referencias en `initState()`, nunca como field initializer con `context.read()`.
   - Nunca llamar `context.read()`/`context.watch()` en `dispose()`; cachear la referencia en `didChangeDependencies()`.
   - Cada `BlocBuilder` observa **un solo campo** vía `buildWhen` y usa `switch` exhaustivo sobre `FetchStatus<T>`.
4. **Catálogo estándar sobre primitivas improvisadas:**

| Necesidad | Usar siempre | Prohibido |
|---|---|---|
| Formularios y validación | `FormBuilder` (`GlobalKey<FormBuilderState>`) + `form_builder_validators` | `Form` crudo + `TextFormField` con controladores dispersos |
| Navegación `Navigator.push` | `MiPagina.pageRoute(...)` con `SharedAxisTransitionType.horizontal` | `MaterialPageRoute` directo sin transición estándar |
| Contenido HTML / CKEditor | `HtmlText` (`flutter_html`) | `Text(...)` directo (muestra etiquetas `<p>` literales) |
| Skeleton de tarjeta en lista | Constructor `const ItemCard.loading()` + `applyShimmer()` | Skeletons inline en la página o `Colors.grey` fijos |
| Búsqueda y filtros de lista | `SearchFilterField` + `StatusFilterBar` + `GroupSectionHeader` | Debounce manual en cada página o duplicar barras |
| Escaneo con cámara (QR/1D) | `QrScannerPage.pageRoute()` (`mobile_scanner` sin `formats:` restrictivo) | Crear escáneres paralelos por pantalla |
| Escaneo físico enterprise | `HardwareBarcodeScannerListener` (`OverlayEntry` + `requestFocus()`) | `Focus.onKeyEvent` o `TextField` inline dentro de scroll |
| Bottom sheets de selección | `AppPickerSheet` + `RadioGroup<T>` | Duplicar chrome de bottom sheet o `groupValue`/`onChanged` deprecados en `RadioListTile` |
| Tours guiados | `PageTourMixin<T>` con `scope: tourKey` explícito | `Showcase` sin `scope:` o apuntando a filas dinámicas |

5. **Usabilidad y accesibilidad desde el diseño:**
   - Respetar área táctil mínima (`48×48 dp`), `tooltip:` en todo `IconButton`, una sola acción primaria por vista, estados vacíos/error con CTA accionable, escalado de texto sin recortes (`textScaler`) y movimiento reducido (`MediaQuery.disableAnimationsOf(context)`).
6. **Verificación visual y de interacción obligatoria:**
   - Toda página nueva y toda tarjeta de lista con texto variable o `.loading()` debe incluir golden test multi-dispositivo (`360x800`, `414x896`, `768x1024`) con `alchemist` (`pageDeviceScenarios` para páginas, `deviceScenarios` para widgets sueltos).
   - Todo formulario en pantalla pequeña debe envolverse en `SingleChildScrollView` para evitar overflow al abrir el teclado.
   - Toda pantalla que use `HardwareBarcodeScannerListener` debe devolverle el foco explícitamente (`requestFocus()`) después de interactuar con otros inputs, dropdowns, diálogos o cámara.
