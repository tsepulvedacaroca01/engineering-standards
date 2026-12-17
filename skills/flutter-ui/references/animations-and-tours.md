# Animaciones (`animations`) y Tours Guiados (`showcaseview`)

Estándares de transiciones Material Motion y arquitectura centralizada de onboarding guiado (`PageTourMixin`).

---

## 1. Transiciones con `package:animations`

| Transición | Uso recomendado | Regla clave |
|---|---|---|
| `FadeThroughTransition` | Cambio entre tabs de `AppShell` | Envolver hijo en `KeyedSubtree(key: ValueKey(selectedIndex))` dentro de `PageTransitionSwitcher` |
| `SharedAxisTransition` | Flujos secuenciales / jerárquicos (login ↔ shell, `pageRoute()`) | Usar `.scaled` para login ↔ home y `.horizontal` para `Navigator.push`; pasar `reverse: true` al retroceder |
| `FadeScaleTransition` | Entrada inicial de página o tarjeta con datos reales | Colocar **fuera** de `BlocBuilder` para animar solo al montar, nunca en cada rebuild |
| `OpenContainer` | Tarjeta que se expande a pantalla completa | Reemplaza `InkWell` con `openBuilder` |

---

## 2. Tours guiados con `showcaseview` (`PageTourMixin`)

El sistema de tours móviles complementa al backend (`UserTourProgress` con `tour_key` bajo namespace `mobile.<PageName>`) usando `ShowcaseView.register(scope: ...)`.

### Diferencia de producto vs web

- En móvil, el tour se **auto-inicia** la primera vez que el usuario entra a cada pantalla (si `tourKey` no figura en `getTourProgress` ni como `'Completado'` ni como `'Omitido'`) y puede repetirse manualmente desde una sección centralizada en `ProfilePage` (`ToursCard`).
- `showcaseview` distingue nativamente `onFinish` (`'Completado'`) de `onDismiss` (`'Omitido'`), sin heurísticas por índice.

### Trampas reales resueltas en `PageTourMixin`

1. **`scope: tourKey` es obligatorio en cada widget `Showcase`:**
   - Nunca confiar en el scope implícito (`ShowcaseView.instance.getScope()`): al coexistir `mobile.Shell` (`AppShell`) montado todo el tiempo junto con el scope del tab activo, el orden en que `Scaffold` infla `body` antes que `bottomNavigationBar` provoca que los `Showcase` del shell queden registrados bajo el scope del tab activo, rompiendo el replay posterior sin errores visibles.
2. **Fijar `backgroundColor` y `textStyle` explícitos en `didChangeDependencies()` (bug dark mode M3):**
   - El botón por defecto de `showcaseview` usa `theme.primaryColor` (campo legacy de Material 2, no `colorScheme.primary`), que en `AppTheme.dark` con `useMaterial3: true` resuelve casi negro dejando ilegible el texto `onPrimary`.
   - Configurar `globalTooltipActions` (`previous`, `next`, `skip`) en `didChangeDependencies()` fijando explícitamente `colorScheme.primary` y `colorScheme.onPrimary`.
   - Incluir siempre la acción **Saltar** (`TooltipDefaultActionType.skip` → `dismiss()`) para no obligar al usuario a tocar el fondo múltiples veces.
3. **Nunca apuntar un `Showcase` a una fila dinámica de una lista paginada:**
   - Envolver el contenedor de la lista o la barra superior; el primer ítem puede no existir aún cuando arranca el tour.
4. **`dispose()` defensivo para golden tests multi-dispositivo:**
   - `pageDeviceScenarios()` monta varias réplicas simultáneas del mismo tab compartiendo `tourKey`. Si `dispose()` busca por nombre (`ShowcaseView.getNamed(tourKey)`), la segunda réplica falla con `Exception: No ShowcaseView registered for scope ...`.
   - **Fix obligatorio:** guardar la instancia retornada por `final view = ShowcaseView.register(...)` y llamar `view.unregister()` dentro de `try/catch` en `dispose()`.

### Repetir un tour (`TourReplayRequester`)

- **Shell (`mobile.Shell`):** como `AppShell` no se remonta al navegar, desde `ProfilePage` invocar `context.findAncestorStateOfType<PageTourMixin<AppShell>>()?.restartTour()`.
- **Tour de la propia página actual:** llamar `restartTour()` directo.
- **Otro tab:** registrar el pedido en `TourReplayRequester.instance.request(key)` y despachar `NavigationTabSelected(index)`. Al montarse la página destino, `_maybeDecideTour` consume `TourReplayRequester.instance.consume(tourKey)` y arranca el tour ignorando si ya fue visto.

### Checklist para agregar un tour a una pantalla nueva

1. Registrar la constante `mobile.<PageName>` en `TourKeys` y documentarla en el repo backend hermano si mantiene inventario de `tour_key`.
2. Añadir `with PageTourMixin<MiPage>` al `State` e implementar `tourKey` y `tourStepKeys`.
3. Declarar un `GlobalKey` de instancia por paso y envolver cada target con `Showcase(key: ..., scope: tourKey, title: ..., description: ..., child: ...)`.
4. Agregar la entrada de replay en `ToursCard` / mapeo de tabs en `ProfilePage` si corresponde a un tab principal.
5. Cubrir la lógica pura (`shouldAutoStartTour`, `TourReplayRequester`) con unit tests y el routing de replay con widget test — no intentar unit-testear overlays reales de `showcaseview`.
