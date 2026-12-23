# Widgets Reactivos, Listas, Filtros y Theming Material 3

Patrones de UI para consumir BLoCs sin rebuilds innecesarios, construir listas paginadas con filtros/esqueletos y mantener soporte consistente de modo claro/oscuro.

---

## 1. `AppTheme` Material 3 y Shimmer seguro en dark mode

Usar `ColorScheme.fromSeed(...)` para `AppTheme.light` y `AppTheme.dark`.

- **Regla de skeletons:** nunca usar `Colors.grey.shadeXXX` en cajas skeleton ni en `Shimmer.fromColors` (se ven blancos sobre fondo oscuro porque `ShaderMask` pinta con `baseColor`/`highlightColor`).
- Usar tokens M3 garantizados en ambos temas:
  ```dart
  extension ShimmerEffect on Widget {
    Widget applyShimmer({bool enable = true, Color? baseColor, Color? highlightColor}) {
      if (!enable) return this;

      return Builder(
        builder: (context) {
          final cs = Theme.of(context).colorScheme;

          return Shimmer.fromColors(
            baseColor: baseColor ?? cs.surfaceContainerHigh,
            highlightColor: highlightColor ?? cs.surfaceContainerHighest,
            enabled: enable,
            child: this,
          );
        },
      );
    }
  }
  ```
- Las cajas internas (`SkeletonBox`) usan `cs.onSurface.withValues(alpha: 0.12)`.
- **Contraste WCAG en contenedores semánticos propios:** cuando una app define colores de estado fijos (p. ej. `successContainer` / `warningContainer` pastel), exponerlos junto con su par de alto contraste (`onSuccessContainer` / `onWarningContainer`) mediante un `ThemeExtension` para que tema claro y oscuro los declaren siempre juntos. **Prohibido** pintar texto con el color acento brillante (p. ej. ámbar `#F59E0B`) sobre su propio fondo pastel (falla WCAG AA 4.5:1 y se vuelve ilegible en modo oscuro).

---

## 2. Acceso seguro a BLoC en `State`

1. **Inicializar en `initState()`:** nunca `late final _bloc = context.read<ClientBloc>();` como field initializer.
2. **En `dispose()`, cachear en `didChangeDependencies()`:** cuando `dispose()` necesite despachar un evento a un BLoC ancestro, **nunca** llamar `context.read()` dentro de `dispose()` (el `Element` ya está `defunct` tras `super.unmount()` y falla en silencio en release).
   ```dart
   late final LocationBloc _locationBloc;

   @override
   void didChangeDependencies() {
     super.didChangeDependencies();
     _locationBloc = context.read<LocationBloc>();
   }

   @override
   void dispose() {
     _locationBloc.add(const LocationTrackingStopped());
     super.dispose();
   }
   ```
3. **Un campo por `BlocBuilder`:** usar `buildWhen: (p, c) => p.getOrders != c.getOrders` y `switch` exhaustivo sobre `FetchStatus<T>`.
4. **Efectos secundarios:** usar `BlocListener` (o `BlocConsumer`) para `SnackBar`, `showDialog` y navegación, nunca dentro de `builder:`.
5. **Pattern matching Dart 3:** extraer datos de `FetchFulfilledStatus` de forma segura con `if (state.getOrders case FetchFulfilledStatus<PaginationResponse<OrderListItem>>(:final data, :final queryParameters))`.
6. **Sincronización de preferencias en `StatefulWidget` (`didUpdateWidget` + `SegmentedButton`):**
   - Cuando una pantalla o subvista copia props derivadas de un `Cubit`/`Bloc` a estado local en `initState()`, implementar siempre `didUpdateWidget()` para resincronizarlas si el padre reconstruye con nuevos valores y recargar preferencias al regresar de rutas hijas (`Navigator.push(...).then(...)`).
   - En preferencias acopladas con `SegmentedButton` (donde tocar el segmento ya seleccionado no dispara `onSelectionChanged`), mantener la coherencia bidireccional en el `Cubit`: si activar un modo fuerza implícitamente un valor del `SegmentedButton`, actualizar ambos valores juntos; y si el usuario elige otro segmento incompatible, restablecer el modo conflictivo automáticamente.

---

## 3. Tabs, `AutomaticKeepAliveClientMixin` y guard `isInitial`

- Declarar `with AutomaticKeepAliveClientMixin` (`wantKeepAlive => true` y `super.build(context);`) en páginas de tabs.
- **Realidad de `PageTransitionSwitcher`:** cuando `AppShell` alterna tabs mediante `PageTransitionSwitcher` + `KeyedSubtree(key: ValueKey(selectedIndex))`, Flutter **desmonta y remonta** la página al cambiar de tab (`AutomaticKeepAliveClientMixin` solo mantiene vivo dentro de `IndexedStack`/`TabBarView`/`PageView`).
- Por eso el guard `if (_clientBloc.state.getOrders.isInitial)` en `initState()` es la protección real contra recargas innecesarias al volver a un tab, **siempre** combinado con:
  - `transformer: restartable()` en `ClientBloc` (protege contra remounts rápidos).
  - `BlocListener` con `_becameInitial` para recuperación pasiva tras expirar `cacheDuration` si el usuario no cambia de tab.

---

## 4. Listas paginadas: `InfiniteScroll`, `RefreshIndicator` y `.loading()`

### `InfiniteScroll` (`lib/utils/infinite_scroll.dart`)

Extiende `ScrollController` con umbral (`minPercentageToCall = 70`) y throttle (`500 ms`):

```dart
_scrollController = InfiniteScroll(
  canCallNextPage: () => _clientBloc.state.getOrders is FetchFulfilledStatus,
  onLoadMore: (_) {
    if (_clientBloc.state.getOrders
        case FetchFulfilledStatus<PaginationResponse<OrderListItem>>(
          :final data,
          :final queryParameters,
        )) {
      if (!data.hasNextPage) return;

      _clientBloc.add(GetOrders(queryParameters: {
        ...queryParameters,
        'page': data.nextPage,
        ...OrderListItem.asQueryParam(),
      }));
    }
  },
);
```

- Acumular páginas en la UI: `state.getOrders.fulfilledStatuses.expand((s) => s.data.results).toList()`.
- Pull-to-refresh: despachar evento con `deleteHistory: true` y esperar `await _clientBloc.stream.firstWhere((s) => s.getOrders is! FetchPendingStatus)`.

### Constructor `.loading()` + `FadeScaleTransition`

Las tarjetas de listas paginadas top-level declaran un constructor `const ItemCard.loading({super.key})` que renderiza su propio skeleton con `.applyShimmer()`, mientras que la variante normal anima una sola vez con `FadeScaleTransition` (sin animar el skeleton).

---

## 5. Listas con filtros, búsqueda y grupos colapsables

Combinar todos los filtros desde un único getter `_queryParams` usado por `initState`, `_setFilter`, `_setSearch`, `onRefresh` y `_retryLoad`:

```dart
static const _initialQueryParams = {'page_size': 20, 'page': 1};

String? _selectedStatusPk;
String? _searchText;

Map<String, dynamic> get _queryParams => {
      ..._initialQueryParams,
      ...OrderListItem.asQueryParam(),
      if (_selectedStatusPk != null) 'status': _selectedStatusPk,
      if (_searchText != null) 'search': _searchText,
    };
```

- **`SearchFilterField`:** componente controlado (`value`, `onChanged`) con debounce interno de 400 ms que sincroniza si el caller limpia filtros (`_clearFilters()`).
- **`StatusFilterBar` + `GroupSectionHeader`:**
  - Los grupos activos inician expandidos y los terminales colapsados (`_collapsed`), pero **todos** los grupos de estado son colapsables por el usuario.
  - Cuando `_selectedStatusPk != null` (hay un solo grupo visible), deshabilitar `isCollapsible` y forzar expandido **sin mutar `_collapsed`**, preservando así el estado previo del usuario al limpiar el filtro.
- **Persistencia de filtros, presets y selección múltiple en catálogos:**
  - Persistir filtros y ordenamiento del catálogo en `SharedPreferences` (idealmente vía `SettingsCubit`) para que no se pierdan al salir y volver.
  - Ofrecer chips de **presets rápidos** (1 toque) y un botón compacto **`Restablecer`** siempre que existan filtros distintos al estado por defecto.
  - Cuando el catálogo permita lanzar acciones o sesiones en lote sobre los ítems filtrados, habilitar **selección múltiple** (botón en `AppBar` o *long-press*) y pedir confirmación (o acotar a un subconjunto) si la selección supera un umbral cómodo (p. ej. > 15 ítems).
- **Inputs de códigos, identificadores o práctica de idiomas:** desactivar `autocorrect: false`, `enableSuggestions: false`, fijar `textCapitalization: TextCapitalization.none` y usar `autofocus: true` cuando sea el foco principal de la pantalla para evitar que el teclado altere o anticipe la entrada.

---

## 6. Átomos compartidos, bottom sheets y `HtmlText`

- **Átomos transversales en `lib/widgets/`:** `SectionCard`, `DetailRow` (con `valueWidget` opcional), `SkeletonBox`, `NumberBadge`, `ListResultCount`, `GroupSectionHeader`, `StatusFilterBar`, `SearchFilterField`, `TenantLogo`, `AppPickerSheet`.
- **Bottom sheets reutilizables (`AppPickerSheet`) y `RadioGroup<T>`:** compartir el chrome (`drag handle`, título, descripción opcional, `SafeArea(top: false)`, `SingleChildScrollView` y fila de acciones) en `lib/widgets/app_picker_sheet.dart` en lugar de duplicarlo por página. En Flutter 3.35+ y `material_ui` (Flutter 3.47+/3.50+), envolver `RadioListTile<T>` dentro de `RadioGroup<T>(groupValue: ..., onChanged: ...)` en vez de usar `groupValue`/`onChanged` deprecados en cada fila.
- **Campos CKEditor / HTML del backend:** usar siempre `HtmlText` (`flutter_html` envuelto reseteando márgenes de `<p>` y aplicando `bodySmall` del tema), nunca `Text(...)` directo, ya que un mismo campo puede llegar como texto plano o HTML según el registro.
