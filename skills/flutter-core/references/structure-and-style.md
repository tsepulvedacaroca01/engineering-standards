# Estructura de Proyecto y Estilo de Código Dart/Flutter

Convenciones de organización de `lib/`, criterios de extracción y reglas de estilo verificables en el código Dart/Flutter.

---

## 1. Organización y reglas por carpeta

```text
lib/
├── main.dart                  # Punto de entrada, MultiBlocProvider, routing raíz
├── layout/                    # Scaffolds estructurales (AppShell, AppBar compartido)
├── pages/                     # Pantallas completas — una por tab o ruta
├── widgets/                   # Átomos compartidos en raíz + subcarpetas <owner>/
├── bloc/
│   ├── state/<nombre>/        # BLoCs globales de sesión/dominio
│   └── <page_name>/           # Cubits locales de página o widget complejo
└── api/
    ├── bloc/                  # ClientBloc + state.dart + events/<recurso>.dart
    ├── client/                # AbstractClient, Client, interceptor, refresher, services/
    ├── models/<app>/          # Modelos @JsonSerializable agrupados por app backend
    └── utils/                 # FetchStatus, QueryFields, PaginationResponse, FormDataX
```

### `lib/pages/` y `static Route<T> pageRoute()`

- Cada página tiene su propio `Scaffold` (sin `appBar` si vive dentro de `AppShell`).
- Nunca exporta sub-widgets reutilizables: van en `lib/widgets/`.
- Toda página abierta con `Navigator.of(context).push(...)` expone un `pageRoute()` estático con `PageRouteBuilder` + `SharedAxisTransitionType.horizontal` (nunca `MaterialPageRoute` directo):

```dart
class OrderDetailPage extends StatefulWidget {
  const OrderDetailPage({super.key, required this.pk});

  final String pk;

  static Route<void> pageRoute(String pk) {
    return PageRouteBuilder<void>(
      pageBuilder: (context, animation, secondaryAnimation) =>
          OrderDetailPage(pk: pk),
      transitionsBuilder: (context, animation, secondaryAnimation, child) =>
          SharedAxisTransition(
            animation: animation,
            secondaryAnimation: secondaryAnimation,
            transitionType: SharedAxisTransitionType.horizontal,
            child: child,
          ),
    );
  }

  @override
  State<OrderDetailPage> createState() => _OrderDetailPageState();
}
```

### `lib/widgets/`

- Un archivo por componente/modelo (ej. `order_card.dart`).
- Widgets de tarjetas en listas paginadas top-level incluyen constructor `const ItemCard.loading({super.key})`.
- **Nunca tienen su propio `Scaffold`**: un `Scaffold` anidado dentro de otro `Scaffold` rompe el posicionamiento de `PlatformView` nativos (como controles de mapas).
- Los widgets ligados a un modelo reciben datos por parámetro sin acceder a BLoCs. Excepción explícita: widgets compuestos propios de una vista (`MapView`, `OrderInfoCard`) pueden escuchar un BLoC global con `BlocBuilder`, pero delegan acciones mutantes al caller mediante callbacks explícitos.

### `lib/layout/` y `SafeArea`

- `AppShell` gestiona el `AppBar` compartido, ocultándolo por índice con un `Set<int>` (`_kTabsWithoutAppBar`).
- **Reglas de `SafeArea`:**
  - Pantallas raíz sin `AppShell` ni `AppBar` (`LoginPage`, `PermissionPage`): **sí** envuelven su `body` en `SafeArea`.
  - Tabs dentro de `AppShell` con `AppBar`: **no** necesitan `SafeArea` superior (el `AppBar` ya consume `padding.top`).
  - Tabs sin `AppBar` (`MapPage`): envuelven en `SafeArea` solo la capa que toca el borde superior.
  - Contenido de `showModalBottomSheet`/`showDialog`: usar `SafeArea(top: false, ...)` cuando el sheet no ocupa la parte superior.

### `lib/api/models/`

- Subcarpeta por app backend (`authentication/`, `inventory/`, `orders/`, etc.).
- Modelos transversales compartidos entre módulos (p. ej. `location.dart` GeoJSON) viven en la raíz `lib/api/models/`.
- Los archivos `*.g.dart` son generados — **nunca editarlos manualmente**.

---

## 2. Cómo separar código — 3 decisiones independientes

Evaluar cada eje por separado antes de refactorizar:

1. **¿Creció por widgets anidados?** (un `_buildX()` > ~150 líneas o la página no cabe cómodamente) → extraer secciones visuales a `lib/widgets/<page_name>/` (o `lib/widgets/<widget_name>/`). La página queda solo como orquestadora (`Scaffold`, `BlocBuilder`/`BlocListener`, callbacks). No aplica a pantallas pequeñas de una sola pieza.
2. **¿Tiene estado async o no-trivial?** → extraer a `Cubit` en `lib/bloc/<owner>/` **solo** las piezas con side-effects async no-HTTP (permisos del SO, `image_picker`, generación de íconos en `Canvas`) o resultados tipados complejos. Los toggles síncronos de presentación (`_collapsed`, `_selectedStatusPk`, `_searchQuery`) se quedan en `State` + `setState()`. Un mismo widget puede combinar ambos.
3. **¿Se repite 2–3 veces entre features?** → extraer un átomo compartido a la raíz de `lib/widgets/` (`SkeletonBox`, `NumberBadge`, `GroupSectionHeader`, `StatusFilterBar`, `SearchFilterField`, `SectionCard`, `DetailRow`), parametrizando dominio vía modelos/enums propios del caller.

---

## 3. Reglas de estilo Dart

### 3.1 Líneas en blanco alrededor de bloques de control

Aplica a métodos con flujo imperativo (handlers de BLoC, Cubits, utilidades y métodos de `State`), **no** a árboles declarativos de widgets (`return Widget(...)`) ni a modelos `@JsonSerializable`.

- **Antes** de `if`, `for`, `while`, `switch`, `try` y `return`: dejar 1 línea en blanco, **salvo** si es la primera instrucción tras `{` o `///`, si la línea previa termina en `{` (`else {`, `try {`, `catch (e) {`), si es continuación (`else`, `else if`, `on ... catch`, `catch`, `finally`), si es rama `case`/patrón dentro de `switch`, si sigue a `@override` o si está dentro de un literal de colección (`[...]`, `(...)`).
- **Después** del `}` de cierre de un bloque cuando la siguiente línea baja de nivel de indentación (salvo si sigue `else`, `catch`, `finally` o `}` del bloque padre).

```dart
Future<void> _getOrders(GetOrders event, Emitter<ClientState> emit) async {
  emit(state.copyWith(getOrders: state.getOrders.pending()));

  try {
    final response = await client.orders(queryParameters: event.queryParameters);
    final orders = (response.data['results'] as List)
        .map((e) => OrderListItem.fromJson(e as Map<String, dynamic>))
        .toList();

    if (orders.isEmpty) {
      emit(state.copyWith(getOrders: state.getOrders.fulfilled(
        queryParameters: event.queryParameters,
        data: PaginationResponse.fromJson(json: response.data, results: orders),
      )));

      return;
    }

    emit(state.copyWith(getOrders: state.getOrders.fulfilled(
      queryParameters: event.queryParameters,
      data: PaginationResponse.fromJson(json: response.data, results: orders),
    )));
  } on DioException catch (e) {
    emit(state.copyWith(getOrders: state.getOrders.rejected(
      statusCode: e.response?.statusCode,
      message: e.readableMessage(),
    )));

    rethrow;
  }
}
```

### 3.2 Trailing commas, `const`, longitud y separadores

- **Trailing commas:** obligatorias en llamadas, constructores y literales multilínea (reforzado por `dart format`).
- **`const`:** usar en todo constructor que lo admita (`prefer_const_constructors` en `flutter_lints`).
- **Longitud de línea:** 80 columnas (`dart format` por defecto).
- **Nombrado de archivos:** `snake_case.dart` siempre.
- **Separadores de sección (~80 columnas, en español):**
  - Con etiqueta para agrupar métodos/clases relacionadas:
    `// ── Eventos ──────────────────────────────────────────────────────────────────`
  - Sin etiqueta para separar clases privadas en un mismo archivo:
    `// ─────────────────────────────────────────────────────────────────────────────`

### 3.3 `_buildX()`, `.loading()`, comentarios HTTP, doc comments e imports

- **`_buildX()`:** reservar el prefijo para secciones o cuerpos completos (`_buildContent`, `_buildLoading`, `_buildFilterBar`). Helpers pequeños puntuales usan nombres descriptivos cortos (`_placeholder`).
- **Constructores `.loading()`:** solo en tarjetas de listas paginadas top-level (`OrderCard.loading()`), no en filas anidadas dentro de una página de detalle ya cargada (que usa un skeleton completo de página).
- **Comentario de verbo HTTP:** en `lib/api/bloc/events/*.dart`, cada handler con llamada de red lleva encima su ruta:
  ```dart
  // GET /api/v1/orders/
  Future<void> _getOrders(GetOrders event, Emitter<ClientState> emit) async { ... }
  ```
  No repetirlo en `lib/api/client/services/*.dart`.
- **Doc comments `///`:** reservarlos para tipos y utilidades transversales no obvias (`QueryFields`, `FormDataX`, modelos de mapa); evitar ruido en páginas o modelos simples.
- **Orden de imports (3 bloques separados por una línea en blanco, alfabetizados por ruta completa):**
  ```dart
  import 'dart:async';

  import 'package:dio/dio.dart';
  import 'package:equatable/equatable.dart';
  import 'package:flutter_bloc/flutter_bloc.dart';

  import 'package:my_app/api/client/client.dart';
  import 'package:my_app/api/models/authentication/user.dart';
  import 'package:my_app/utils/token_storage.dart';
  ```
