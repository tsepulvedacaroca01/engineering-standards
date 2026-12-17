# Cliente HTTP (`dio`), `QueryFields`, Auth y Multi-Tenancy

Estándares de la capa `lib/api/client/`, contratos de selección parcial de campos, manejo de errores DRF, refresh de tokens y flujo multi-tenant.

---

## 1. `AbstractClient` y `Client` modular

Todos los servicios HTTP viven en `lib/api/client/services/<recurso>.dart` como `part of '../client.dart'` y definen un `mixin <Recurso>Client on AbstractClient`.

```dart
abstract class AbstractClient {
  late final Dio dio = _buildDio();

  Dio _buildDio() {
    final instance = Dio(BaseOptions(
      baseUrl: TenantConfig.baseUrl,
      receiveTimeout: const Duration(seconds: 15),
      connectTimeout: const Duration(seconds: 15),
      sendTimeout: const Duration(seconds: 15),
      headers: {'Content-Type': 'application/json'},
    ));
    instance.interceptors.add(DioInterceptor(dio: instance));

    return instance;
  }
}

class Client extends AbstractClient with AuthClient, OrderClient, TenantClient {}
```

- **Regla de capa:** los métodos de servicio devuelven `Future<Response<T>>` crudo. El parseo `.fromJson()` ocurre en el handler BLoC, nunca en el cliente.
- **Rutas:** siempre relativas al `baseUrl` y siempre con trailing slash (`/api/v1/orders/`, `/api/v1/orders/$id/`).
- **Diferencia `PUT` vs `PATCH`:** `PUT` envía todos los campos (reemplazo completo); `PATCH` solo los campos modificados.

---

## 2. `QueryFields` y tipos contextuales obligatorios

Todo `GET` hacia el backend debe enviar el parámetro `query` especificando exactamente qué campos y relaciones requiere la pantalla:

```dart
// lib/api/utils/query_fields.dart
typedef QueryFields = List<Object>;

extension QueryFieldsExtension on QueryFields {
  Map<String, dynamic> asQueryParam() => {'query': _queryToString(this)};
}
```

Serializa `['pk', 'code', {'customer': ['pk', 'name']}]` → `{pk, code, customer{pk, name}}`.

### Regla: un tipo Dart por contexto de query

Nunca crear un único modelo gigante con todos los campos `nullable` (rompe las garantías de `json_serializable` y oculta campos faltantes). Por cada vista (lista, mapa, detalle), crear su propio tipo contextual con todos los campos requeridos y su propio `kQueryFields`:

```dart
@JsonSerializable(fieldRename: FieldRename.snake)
class OrderListItem extends Equatable {
  static const QueryFields kQueryFields = [
    'pk',
    'id_as_code',
    {'customer': ['pk', 'business_name']},
    {'address': ['pk', 'street', 'location']}, // GeoJSON se pide plano, no anidado
    {'status': ['pk', 'name', 'color', 'type']},
  ];

  static Map<String, dynamic> asQueryParam() => kQueryFields.asQueryParam();

  // Todos los campos requeridos salvo los explícitamente nullable en backend
  final String pk;
  final String idAsCode;
  final OrderCustomer customer;
  final OrderAddress? address;
  final OrderStatus status;
  // ...
}
```

- La UI simplemente hace `...OrderListItem.asQueryParam()` al despachar el evento.
- Reutilizar un modelo existente en una relación anidada **solo** si el subconjunto exacto de campos ya coincide.

---

## 3. Paginación, filtros convencionales y `FormDataX`

- **`PaginationResponse<T>` + `Links`:** `hasNextPage` se determina estrictamente por `links.next != null` (respetando la respuesta del servidor); `nextPage => page + 1`.
- **Filtros convencionales en GET lista:** usar parámetros estándar DRF (`status` con el `pk` del estado, `search` para texto libre) combinados desde un getter único en la página.
- **`FormDataX` (`lib/api/utils/form_data.dart`):**
  - `addField(key, value)`: agrega solo si `value != null`.
  - `addGeoPoint(key, lat, lon)`: serializa `{"type":"Point","coordinates":[$lon,$lat]}` como string JSON (requerido por GeoDjango).
  - `addFile(key, xfile)` y `addFiles(prefix, xfiles, suffix)`: genera claves anidadas DRF (`deliveries[0].images[0].image`).

---

## 4. Mensajes de error legibles (`DioExceptionMessage`)

**Prohibido mostrar `e.message` de `DioException` en la UI** (expone URLs y texto técnico en inglés). Usar la extensión `e.readableMessage({String? fallback})` con esta prioridad:

1. `data['detail']` (si es string no vacío).
2. `data['non_field_errors']` (unidos por espacio).
3. Aplanamiento recursivo de errores por campo DRF/Django (`{"field": ["msg"]}` o listas doblemente anidadas `{"product": [["msg"]]}` de `ValidationError` en señales) — sin exponer nombres `snake_case` técnicos.
4. Mensaje genérico en español por `statusCode` (`400`, `401`, `403`, `404`, `408`, `429`, `>= 500`) o por `DioExceptionType` (`connectionTimeout`, `sendTimeout`, `receiveTimeout`, `connectionError`).
5. `fallback` provisto por el caller o mensaje genérico por defecto.

---

## 5. `DioInterceptor`, `TokenRefresher` y `SessionExpiredNotifier`

```text
Request → DioInterceptor.onRequest (inyecta TenantConfig.baseUrl + Bearer token)
  ├── 2xx → respuesta normal
  └── 401 con data['code'] == 'token_not_valid' (y extra['isRetry'] != true)
        → TokenRefresher.instance.refresh()  [single-flight: _refreshing ??= ...]
            ├── éxito → guarda access + refresh rotados → reintenta con dio.fetch(retryOptions)
            └── fallo → SessionExpiredNotifier.instance.notify() → UserBloc despacha LogoutUser()
```

Invariantes críticos:
- **`TokenRefresher` usa su propia instancia `Dio()` sin `DioInterceptor`:** evita recursión infinita si el propio `/login/refresh/` devuelve `401`. Por eso también fija `baseUrl` manualmente con `TenantConfig.baseUrl` antes de llamar.
- **Single-flight (`Future<String?>? _refreshing`):** si varias peticiones paralelas fallan con `401` al mismo tiempo, todas esperan el mismo `Future` de refresh en vez de invalidarse entre sí cuando el backend tiene `ROTATE_REFRESH_TOKENS: True`.
- **Filtrar por `code == 'token_not_valid'`:** nunca disparar refresh ante un `401` genérico (como credenciales inválidas en el login).
- **`extra['isRetry'] = true`:** garantiza un único reintento por request.
- **`SessionExpiredNotifier`:** `StreamController<void>.broadcast()` desacoplado de `BuildContext`; `main.dart` se suscribe una sola vez y despacha `LogoutUser()`.

---

## 6. Multi-tenancy: resolución de dominio en 2 pasos

En arquitecturas por schema (`django-tenants` o equivalente por `Host`), `BASE_SERVICE_URL` en `.env` apunta a un host de *bootstrap*. El login se divide en dos pasos:

1. **Paso 1 (email):** `ResolveTenant(email)` → `POST /api/v1/authentication/users/resolve-tenant/` contra el host bootstrap (`AllowAny`). El backend devuelve `{domain, client: {name, logo_light, logo_dark, ...}}`.
2. La app persiste el dominio en `TenantStorage`, actualiza `TenantConfig.useDomain(domain)` (reemplaza solo el `host` del `Uri` bootstrap) y muestra la identidad del tenant en el paso 2.
3. **Paso 2 (contraseña):** `LoginUser(email, password)` ya viaja contra el dominio del tenant real porque `DioInterceptor.onRequest` asigna `options.baseUrl = TenantConfig.baseUrl` en **cada** request.
4. **Reset obligatorio:** tanto `LogoutUser` como `ResetTenantLookup` ("Cambiar email") deben ejecutar `TenantStorage.clear()` + `TenantConfig.reset()` para volver al host bootstrap.

### Setup de desarrollo local (emulador / celular físico)

- **Emulador Android:** `BASE_SERVICE_URL=http://10.0.2.2:8000` (`10.0.2.2` mapea al loopback del host).
- **Dispositivo físico (misma red):** `BASE_SERVICE_URL=http://<IP-LAN>:8000`.
- En el backend, incluir esos hosts en `ALLOWED_HOSTS` y registrar su `Domain` apuntando al tenant; la vista `resolve-tenant` debe preferir el `Host` entrante si ya pertenece al tenant del usuario para evitar redirigir a `<tenant>.localhost` inaccesible desde el dispositivo.

---

## 7. Llamadas fuera del ciclo BLoC (isolates de background)

El flujo estándar (`Widget → bloc.add(Evento) → Client`) requiere un árbol de widgets activo. En isolates aislados (callbacks de ubicación en background o push notifications):
- No crear eventos en `ClientBloc` ni depender de `BuildContext`.
- Inicializar `await TenantConfig.restore()` dentro del isolate (no comparte memoria estática con el isolate principal).
- Construir `Client()` directamente y llamar al método del mixin (`Client().updateDriverLocation(...)`): `DioInterceptor` leerá el token persistido en disco (`SharedPreferences`).
