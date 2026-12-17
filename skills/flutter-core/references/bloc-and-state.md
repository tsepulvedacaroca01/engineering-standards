# Gestión de Estado con BLoC, Cubit y ClientBloc

Arquitectura reactiva en 3 niveles, ciclo de vida `FetchStatus`, manejo de concurrencia, expiración de caché con recuperación pasiva y ciclo de sesión.

---

## 1. Tres tipos de gestores de estado

| Tipo | Ubicación | Patrón | Cuándo usarlo |
|---|---|---|---|
| **`ClientBloc`** | `lib/api/bloc/` | `AbstractClientBloc` + mixins `part of` | Toda petición o mutación HTTP contra la API REST |
| **BLoCs globales de dominio** | `lib/bloc/state/<nombre>/` | `Bloc<E, S>` directo (`bloc.dart`, `state.dart`, `events/event.dart`) | Estado transversal de toda la sesión (`user`, `navigation`, `permissions`, `location`) |
| **Cubits locales** | `lib/bloc/<page_name>/` | `Cubit<S>` directo (`cubit.dart` + `state.dart`) | Estado de interacción local + side-effects async no-HTTP (cámara, GPS puntual, Canvas, picking) |

### Criterio para crear o NO crear un Cubit de página

- **Crear un `Cubit` cuando la página/widget tiene:**
  - Estado de interacción complejo compartido entre sub-widgets (fotos seleccionadas, validaciones de escaneo, borradores locales).
  - Orquestación async fuera de HTTP (`image_picker`, `geolocator`, generación de bitmaps en `Canvas`) que sería imposible de testear dentro de un `State<Widget>`.
  - Un resultado de operación con múltiples variantes tipadas (`sealed class SubmitResult`).
- **NO crear un `Cubit` cuando:**
  - El estado es un toggle o filtro síncrono de UI (`_collapsed`, `_selectedStatusPk`, `_searchQuery`) → usar `State` + `setState()`.
  - Toda la lógica ya vive en `ClientBloc`.
- Un mismo widget puede combinar un `Cubit` para su pieza async y `setState()` para sus toggles síncronos.

---

## 2. `FetchStatus<T>` e historial de estados

`FetchStatus<T>` (`lib/api/utils/fetch.dart`) es una `sealed class` con 5 subtipos:

| Subtipo | Significado | Propiedades clave |
|---|---|---|
| `FetchInitialStatus<T>` | Sin actividad / caché expirado | `timeStamp` |
| `FetchPendingStatus<T>` | Request en vuelo | `extraData`, `pendingHistory` |
| `FetchFulfilledStatus<T>` | Respuesta exitosa | `data: T`, `queryParameters`, `extraData`, `fulfilledStatuses` |
| `FetchRejectedStatus<T>` | Error HTTP (`4xx`/`5xx`) | `statusCode`, `message` (legible), `extraData` |
| `FetchFailureStatus<T>` | Error de red / timeout / excepción | `error: Object`, `extraData` |

- **Paginación acumulada:** usar `state.getOrders.fulfilledStatuses` (`deleteHistory: false` por defecto) y limpiar con `deleteHistory: true` en pull-to-refresh o cambio de filtros.
- **Tracking por ítem en mutaciones simultáneas:** enviar `extraData: {'id': item.pk}` en el evento y comparar `state.deleteOrder.isPending && state.deleteOrder.lastPendingStatus?.extraData['id'] == item.pk`.

---

## 3. `ClientBloc` con auto-registro por mixin

Todos los archivos en `lib/api/bloc/events/*.dart` usan `part of '../bloc.dart';`.

```dart
// lib/api/bloc/events/order.dart
part of '../bloc.dart';

class GetOrders extends GetClientEvent {
  GetOrders({super.deleteHistory, super.queryParameters});
}

class UpdateOrder extends MutationClientEvent {
  UpdateOrder({required this.id, required this.body, super.deleteHistory, super.extraData});
  final String id;
  final Map<String, dynamic> body;
}

mixin ClientOrder on AbstractClientBloc {
  @override
  void _registerEvents() {
    super._registerEvents(); // OBLIGATORIO para encadenar mixins
    on<GetOrders>(_getOrders, transformer: restartable());
    on<UpdateOrder>(_updateOrder);
  }

  // GET /api/v1/orders/
  Future<void> _getOrders(GetOrders event, Emitter<ClientState> emit) async {
    emit(state.copyWith(getOrders: state.getOrders.pending(deleteHistory: event.deleteHistory)));

    try {
      final response = await client.orders(queryParameters: event.queryParameters);
      final data = response.data as Map<String, dynamic>;
      final items = (data['results'] as List)
          .map((e) => OrderListItem.fromJson(e as Map<String, dynamic>))
          .toList();

      emit(state.copyWith(
        getOrders: state.getOrders.fulfilled(
          data: PaginationResponse.fromJson(json: data, results: items),
          queryParameters: event.queryParameters,
        ),
      ));
      _scheduleCacheExpiry(
        'getOrders',
        (s) => s.copyWith(getOrders: const FetchInitialStatus<PaginationResponse<OrderListItem>>()),
      );
    } on DioException catch (e) {
      emit(state.copyWith(
        getOrders: state.getOrders.rejected(
          statusCode: e.response?.statusCode,
          message: e.readableMessage(),
        ),
      ));

      rethrow;
    } catch (e) {
      emit(state.copyWith(getOrders: state.getOrders.failure(error: e)));

      rethrow;
    }
  }
}
```

### Checklist al agregar un recurso API nuevo

1. **Modelo(s)** en `lib/api/models/<app>/` (`@JsonSerializable(fieldRename: FieldRename.snake)`, `Equatable`, tipos contextuales con `kQueryFields` + `asQueryParam()`). Regenerar con `dart run build_runner build --delete-conflicting-outputs`.
2. **Cliente** en `lib/api/client/services/<recurso>.dart` (`mixin <Recurso>Client on AbstractClient`). Registrar `part` y `with` en `client.dart`.
3. **Eventos + Mixin** en `lib/api/bloc/events/<recurso>.dart`. Registrar `part` y `with` en `bloc.dart`.
4. **`ClientState`** en `lib/api/bloc/state.dart`: agregar campo `FetchStatus<T>`, constructor, `props` y `copyWith`.

### Convención de nombrado semántico vs verbo HTTP

El nombre del evento refleja la **intención semántica**, no necesariamente el verbo HTTP de una `@action` del backend:
- Si un `@action` `POST /api/v1/inventory/products/{pk}/assign-barcode/` actualiza un campo del recurso, el evento se nombra `UpdateProduct` (`updateProduct`), no `PostAssignBarcode`.
- Si la acción solo recibe JSON plano (`{'barcode': value}`), enviar JSON plano (`dio.post(..., data: body)`); reservar `FormData` para endpoints que suben archivos o geopuntos.

---

## 4. Trampas reales y reglas críticas de `ClientBloc`

1. **Nunca usar `e.message` de `DioException`:** es un mensaje técnico en inglés para debug. Llamar siempre `e.readableMessage()` (con `fallback:` opcional en flujos como login).
2. **Un mismo endpoint con dos contextos de query → dos eventos y dos campos separados:** si dos pantallas consultan el mismo endpoint con parámetros distintos (p. ej. catálogo completo de estados vs solo estados activos para móvil), no compartir campo en `ClientState`. El guard `isInitial` de la pantalla B nunca dispararía su query si la pantalla A ya dejó el campo en `Fulfilled`. Incorporar el filtro fijo en el constructor del evento específico.
3. **Condiciones de carrera (`bloc_concurrency`):**
   - `flutter_bloc` procesa eventos del mismo tipo **concurrentemente** por defecto; dos requests rápidas pueden invertirse y la respuesta vieja pisa a la nueva.
   - Usar **`transformer: restartable()`** en todo evento `GetClientEvent` cuya nueva invocación reemplaza la query anterior (`GetOrders`, `GetTasks`).
   - Usar **`transformer: sequential()`** en eventos `GetClientEvent` disparados en bucle para **acumular** en `fulfilledHistory` (como cargar rutas una por una): `restartable()` cancelaría las anteriores y el modo concurrente pisa `deleteHistory`.
   - **Nunca** poner `restartable()` en mutaciones (`MutationClientEvent`).

---

## 5. `cacheDuration` y recuperación pasiva obligatoria

`ClientBloc` recibe `cacheDuration` inyectable (por defecto `Duration(minutes: 3)`, `null` desactiva). Al finalizar con éxito un handler GET, `_scheduleCacheExpiry(key, resetFn)` programa un `Timer` único por `key` (cancelando cualquier timer previo de esa `key`) que despacha el evento interno `_ExpireCache`. `ResetClient` y `close()` cancelan todos los timers activos.

> **Trampa crítica — la expiración es pasiva:** `_ExpireCache` devuelve el campo a `FetchInitialStatus`, pero **no** vuelve a pedir datos. Si el usuario permanece en una página de tab o en una página de detalle (`Navigator.push`) más de `cacheDuration`, `initState()` no vuelve a correr y la UI queda atrapada en el spinner (o borra marcadores en un mapa).

**Regla obligatoria:** Toda página que lea uno o más campos GET de `ClientBloc` con `cacheDuration` debe declarar un `BlocListener` por campo:

```dart
bool _becameInitial(FetchStatus<dynamic> previous, FetchStatus<dynamic> current) =>
    previous is! FetchInitialStatus && current is FetchInitialStatus;

// En build():
BlocListener<ClientBloc, ClientState>(
  listenWhen: (p, c) => _becameInitial(p.getOrders, c.getOrders),
  listener: (context, state) {
    if (state.getOrders is FetchInitialStatus) {
      _clientBloc.add(GetOrders(queryParameters: _queryParams));
    }
  },
  child: Scaffold(...),
)
```

---

## 6. Ciclo de sesión: `RestoreSession` y reset en `AppShell.dispose()`

### Restauración al arrancar (`flutter_native_splash`)

1. En `main()`: `FlutterNativeSplash.preserve(widgetsBinding: widgetsBinding);`, cargar `.env` y restaurar dominio `await TenantConfig.restore();`.
2. Disparar `UserBloc()..add(RestoreSession())`.
3. En el árbol raíz: `BlocListener<UserBloc, UserState>` con `listenWhen: (p, c) => p.sessionStatus.isPending && !c.sessionStatus.isPending` llama `FlutterNativeSplash.remove()`.
4. `BlocBuilder<UserBloc, UserState>` con `buildWhen: (p, c) => p.isAuthenticated != c.isAuthenticated` alterna `AppShell` vs `LoginPage`.

> **Advertencia sobre `RestoreSession`:** si el endpoint de verificación valida el token en la URL (`GET .../users/access/{token}/`) en lugar del header `Authorization`, no pasa por `DioInterceptor` ni por `TokenRefresher`. Documentar explícitamente si un token expirado al reabrir la app dispara refresh o redirige al login.

### Reset de BLoCs al cerrar sesión

Los BLoCs globales viven en `MultiBlocProvider` por encima del flujo de autenticación, por lo que sobreviven al logout. Para evitar fugas de datos entre sesiones:
- Disparar `ResetClient()`, `NavigationReset()` y `LocationTrackingStopped()` desde **`AppShell.dispose()`**, **nunca** desde el listener de `isAuthenticated` en `main.dart` (en plena transición de salida, resetear `NavigationBloc` puede remontar un tab como el mapa y disparar requests ya sin token).
- **Nunca usar `context.read()` dentro de `dispose()`** (el `Element` ya está `defunct` y la búsqueda falla silenciosamente en release). Cachear las referencias a los BLoCs en `didChangeDependencies()` y usarlas en `dispose()`.
- `PermissionBloc` **no** se resetea en logout (los permisos pertenecen al dispositivo).
