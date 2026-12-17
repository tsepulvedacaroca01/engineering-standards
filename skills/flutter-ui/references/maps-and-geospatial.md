# Mapas Interactivos y Geometría (`google_maps_flutter`)

Arquitectura en 3 capas para vistas de mapa reutilizables, decodificación de polilíneas, manejo de `SafeArea` y conflictos de gestos.

---

## 1. Diseño del widget reutilizable (`MapView`)

Un widget de mapa reutilizable no debe acoplarse a un único evento de carga de datos:
- El **caller** decide el origen de las entidades (`routes`/`items`) y pasa la lista resuelta junto con un `LoadStatus` (para reflejar chips de carga o error de cabecera) y callbacks (`onRetryLoad`, `centerOnUser`).
- El widget de mapa gestiona internamente `GoogleMapController`, cámara (`_moveCameraToPosition`, `_fitBoundsToStops`), selección de parada y carga interna de detalles si aplica (ej. orden de paradas).

---

## 2. Separación en 3 capas

```text
lib/widgets/route_map_view.dart          # Orquestador — GoogleMapController, cámara, build()
lib/widgets/route_map_view/
  ├── models.dart                        # Tipos puros (MapEntry, RouteGroup, RouteStop, paleta)
  ├── geometry.dart                      # Funciones puras (computeRouteGroups, buildMarkers, buildPolylines)
  └── *.dart                             # Sub-widgets de presentación (panel, leyenda, chips)
lib/bloc/route_map/
  ├── cubit.dart                         # Cubit SOLO para generación/caché async de íconos Canvas
  └── state.dart
```

- **Funciones puras (`geometry.dart`):** calcular agrupación determinística (ordenada por `pk` para asignar colores estables entre rebuilds), marcadores y polilíneas sin depender de `BuildContext`, facilitando pruebas unitarias directas.
- **`Cubit` acotado a `dart:ui`/`Canvas`:** solo la generación asíncrona y caché de `BitmapDescriptor` numerados vive en un `Cubit`. El resto del estado interactivo síncrono (`_selectedStop`, `_isPanelExpanded`, `_searchQuery`, filtros de leyenda) se queda en `State` + `setState()`. Tampoco meter `GoogleMapController` dentro del `Cubit`.

---

## 3. Polilíneas: trazado real vs fallback

`PolylinePoints.decodePolyline(encoded)` (`flutter_polyline_points`) es un método **estático** que decodifica el *Google Encoded Polyline Algorithm Format* localmente, sin API key ni llamadas de red.

- **Con trazado real del backend (`decodeRoutePath(path).length >= 2`):** dibujar una única `Polyline` siguiendo las calles reales con flecha al final. No intentar segmentar un trazado OSRM simplificado por parada individual (no existe correspondencia 1:1 exacta con cada dirección).
- **Sin trazado (`path == null` o < 2 puntos):** fallback automático a segmentos rectos consecutivos entre paradas, cada tramo con su propia flecha de dirección.

---

## 4. Tres trampas reales de `GoogleMap` en Flutter

1. **Prohibido anidar `Scaffold` dentro del widget de mapa:**
   - El widget de mapa devuelve su `Stack` directamente. Si se envuelve en un `Scaffold` propio y luego una página de detalle (`RouteMapPage`) lo monta dentro de otro `Scaffold` con `AppBar`, el botón nativo "Mi ubicación" de `GoogleMap` se renderiza mal posicionado o cortado.
2. **`SafeArea` solo alrededor de `GoogleMap`, nunca del `Stack` completo:**
   - El botón nativo `myLocationButtonEnabled: true` ignora `MediaQuery`/`SafeArea` en páginas sin `AppBar` (como el tab "Mapa"), quedando oculto bajo la barra de estado.
   - Envolver **solo** el `GoogleMap` con `SafeArea(bottom: false, child: GoogleMap(...))` mientras los chips flotantes en el `Stack` suman `MediaQuery.of(context).padding.top + 12` manualmente (envolver todo el `Stack` duplicaría el padding del chip; en páginas con `AppBar`, `padding.top` ya es `0` y resulta un no-op seguro).
3. **Conflicto de gestos dentro de `showModalBottomSheet`:**
   - `GoogleMap` reclama el arrastre de un dedo para hacer pan (`scrollGesturesEnabled: true`) y `showModalBottomSheet` lo reclama para cerrar deslizando (`enableDrag: true`).
   - Si el mapa en el sheet es interactivo/pannable → pasar **`enableDrag: false`** al `showModalBottomSheet` (manteniendo botón de cierre explícito y `isDismissible: true`). Si fuera meramente decorativo → desactivar `scrollGesturesEnabled: false` en el `GoogleMap`.

---

## 5. Testing de pantallas con mapas

- Las funciones puras de `geometry.dart` y decodificación de polilíneas se cubren con **unit tests** sin mocks.
- Las pantallas con `GoogleMap` real no se cubren con golden tests en `flutter_test` (el `PlatformView` no dibuja tiles sin infraestructura fake compleja), sino mediante pruebas en **`integration_test/performance/`** sobre dispositivo físico (considerando que parte del costo de raster nativo ocurre fuera del timeline Flutter).
