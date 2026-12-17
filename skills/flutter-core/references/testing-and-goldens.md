# Pirámide de Tests en 5 Capas y Golden Tests (`alchemist`)

Estrategia de pruebas replicable y económica en tokens: qué testear en cada capa, inyección de dependencias para plugins estáticos, race conditions con `Completer`, recuperación de caché y golden tests multi-dispositivo.

---

## 1. Pirámide de 5 capas y obligatoriedad

| Capa | Herramienta | Cuándo es obligatorio |
|---|---|---|
| **1. Unit** | `flutter_test` | Toda función pura, extensión, parseo, mapeo exhaustivo de enum o regla de negocio extraída |
| **2. Bloc/Cubit** | `bloc_test` + `mocktail` | Todo BLoC/Cubit con lógica de negocio o handlers HTTP (`ClientBloc`, `UserBloc`, Cubits de página) |
| **3. Widget** | `flutter_test` (`testWidgets`) | Widgets con estado visual distinto (`.loading()`, debounce) y **toda página con recuperación pasiva de caché** |
| **4. Golden** | `alchemist` | **Toda página nueva** (`lib/pages/`) y toda tarjeta/fila de lista con texto de ancho variable o `.loading()` |
| **5. Performance** | `integration_test` + `flutter_driver` | Listas paginadas de volumen real (60+ ítems) o pantallas con render pesado (`GoogleMap`) — ver `performance-and-profiling.md` |

### Estructura espejo de `test/`

```text
test/
├── flutter_test_config.dart          # AlchemistConfig global (theme + platformGoldensConfig off)
├── helpers/
│   ├── mocks.dart                    # Todos los Mock*/Fake* de mocktail y MockBloc en un solo archivo
│   ├── pump_widget.dart              # Wrapper MaterialApp + Theme + Scaffold para widget tests
│   └── golden_devices.dart           # kGoldenDevices, deviceScenarios() y pageDeviceScenarios()
├── unit/<ruta_espejo_lib>_test.dart
├── bloc/<ruta_espejo_lib>_test.dart
├── widget/<widget_o_page>_test.dart
└── golden/
    ├── goldens/ci/*.png              # Imágenes de referencia commiteadas
    └── <widget_o_page>_golden_test.dart
```

- **Regla de mocks:** declarar todos los `Mock*` en `test/helpers/mocks.dart` (incluyendo `registerFallbackValue` en `setUpAll` cuando `any()` requiera tipos como `FormData` o eventos). Nunca duplicar clases mock por archivo.

---

## 2. Unit tests: exhaustividad y reglas puras

- **Nunca envolver funciones puras en mocks ni en Cubits.**
- **Enums contra todos los valores del backend:** cubrir explícitamente cada valor de `status.type` en un mapa de casos para evitar que un `_ => defaultCase` silencioso clasifique mal un estado nuevo.
- **Reglas de negocio extraídas:** una regla de edición (ej. "editable solo si ruta `'En curso'` y despacho `'En proceso'`") debe vivir como función top-level pura que reciba los modelos ya resueltos, nunca privada dentro de un `State<Widget>`. Testear **todas** las combinaciones de fallo, no solo el caso feliz.

---

## 3. Bloc/Cubit tests (`bloc_test` + `mocktail`)

### Plugins estáticos y platform channels

- Mocktail no puede mockear métodos estáticos (`Geolocator.getCurrentPosition()`, `BackgroundLocator.registerLocationUpdate()`). Envolverlos en clases delgadas inyectables (`LocationService`, `BackgroundLocationTracker`) con instancia real por defecto en el constructor del BLoC/Cubit.
- Si un handler BLoC suscribe directamente un stream de platform channel (`Geolocator.getPositionStream()`), invocar `TestWidgetsFlutterBinding.ensureInitialized();` al inicio de `main()` del test, o lanzará `Binding has not yet been initialized` de forma asíncrona.
- En BLoCs donde `close()` también invoca `tracker.stop()` (mismo método que un evento de parada), verificar en el `blocTest` del evento `.called(greaterThanOrEqualTo(1))` y validar la llamada única de `close()` en un `test()` aislado.

### `ClientBloc`: mockear `Client`, `rethrow` y condiciones de carrera

- Inyectar `MockClient` en `ClientBloc(client: client)` (no mockear `Dio`: la interfaz estable del bloque son los métodos de `Client`).
- Como los handlers de `ClientBloc` hacen `rethrow` tras emitir `rejected`/`failure`, declarar `errors: () => [isA<DioException>()]` en `blocTest`.
- **Race conditions (`restartable()` / `sequential()`):** `blocTest` no permite controlar manualmente el orden en que resuelven dos peticiones en vuelo. Usar `test()` normal con un `Completer<Response<Map<String, dynamic>>>` para retener la petición 1 ("vieja"), disparar la petición 2 ("nueva") y resolver el `Completer` después. **Escribir el test primero sin `transformer:` y verlo fallar** antes de activar `restartable()`/`sequential()`.
- **`cacheDuration`:** usar duración inyectada en milisegundos (`cacheDuration: const Duration(milliseconds: 30)`) + `Future.delayed`, nunca esperar los 3 minutos reales.

---

## 4. Widget tests y recuperación pasiva de caché

- Usar `pumpTestWidget(tester, child)` (`test/helpers/pump_widget.dart`) con el `AppTheme` real.
- Para widgets con `.loading()`, verificar ambos constructores (datos reales y `.loading()`).
- Para debounce con `Timer` (`SearchFilterField`), avanzar el reloj virtual con `await tester.pump(const Duration(milliseconds: 200))` en dos pasos para validar antes y después del umbral.

### Test obligatorio de recuperación de caché (`StreamController<ClientState>`)

Toda página con el `BlocListener` `_becameInitial` debe testear la expiración sin esperar `cacheDuration`:

```dart
final clientBloc = MockClientBloc();
final controller = StreamController<ClientState>();
addTearDown(controller.close);

final fulfilled = _fulfilledState(); // reutilizar la misma instancia (ver nota abajo)
whenListen(clientBloc, controller.stream, initialState: fulfilled);

await pumpTestWidget(
  tester,
  BlocProvider<ClientBloc>.value(value: clientBloc, child: const OrdersPage()),
);
await tester.pump();
verifyNever(() => clientBloc.add(any(that: isA<GetOrders>())));

controller.add(fulfilled.copyWith(getOrders: const FetchInitialStatus<PaginationResponse<OrderListItem>>()));
await tester.pump();

verify(() => clientBloc.add(any(that: isA<GetOrders>()))).called(1);
```

- **Matiz 1 (sin guard `isInitial` en `initState`):** si la página siempre refresca al montarse, hacer `verify(...).called(1)` primero para consumir la llamada inicial del mount antes de emitir el reset en `controller` y volver a verificar `.called(1)`.
- **Matiz 2 (`FetchStatus.timeStamp`):** cada llamada a `.fulfilled()` genera `DateTime.now().millisecondsSinceEpoch`. Si creas dos instancias distintas de `_fulfilledState()`, `Equatable` las considera diferentes y puede disparar un segundo `BlocListener` sobre el mismo campo. Guardar la instancia inicial en una variable y aplicar `.copyWith(...)`.

---

## 5. Golden tests con `alchemist`

### Configuración global (`test/flutter_test_config.dart`)

```dart
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  return AlchemistConfig.runWithConfig(
    config: AlchemistConfig(
      theme: AppTheme.light,
      platformGoldensConfig: const PlatformGoldensConfig(enabled: false),
    ),
    run: testMain,
  );
}
```

Los *CI goldens* oscurecen el texto (`obscureText: true`) por defecto para garantizar determinismo entre sistemas operativos sin depender de fuentes locales; ver rectángulos sólidos en los PNGs de `test/golden/goldens/ci/` es el comportamiento esperado.

### `deviceScenarios()` vs `pageDeviceScenarios()`

Definir `kGoldenDevices`: `360x800` (compacto), `414x896` (grande), `768x1024` (tablet).
- **`deviceScenarios()`** (fija ancho en `SizedBox`, alto libre + `MediaQuery.size`): usar **solo** para widgets sueltos (tarjetas, headers).
- **`pageDeviceScenarios()`** (fija `SizedBox.fromSize(size: device.size)`): **obligatorio para cualquier página con `Scaffold`**. Un `Scaffold` con `ListView`/`CustomScrollView` bajo alto infinito falla con `Null check operator used on a null value`, y un `Column` fijo ocultaría overflows verticales reales.

### Reglas prácticas en goldens

- **Mocks de estado:** usar `MockBloc` (`MockClientBloc`, `MockUserBloc`, `MockPermissionBloc`, `MockLocationBloc`) + `whenListen()` seedeando estados `FetchFulfilledStatus` directamente, sin levantar clientes HTTP reales.
- **Animaciones infinitas (shimmer):** `goldenTest` ejecuta `pumpAndSettle` por defecto y hace timeout con `.applyShimmer()`. Pasar `pumpBeforeTest: pumpOnce` en goldens de estados `.loading()`.
- **Modelos que colisionan con Flutter:** importar `models/.../route.dart` con alias (`as route_model`) para evitar conflicto con `MaterialPageRoute`/`Route<T>`.
- **Páginas no cubiertas:** pantallas cuyo cuerpo principal es un `PlatformView` nativo sin fake (como `GoogleMap` en `MapPage`) se cubren en `integration_test/performance/` en lugar de golden tests.

```sh
fvm flutter test test/golden/ --update-goldens   # regenerar PNGs tras cambio visual intencional (revisar diff!)
fvm flutter test --tags golden                   # solo goldens
fvm flutter test --exclude-tags golden           # unit + bloc + widget (loop rápido)
```
