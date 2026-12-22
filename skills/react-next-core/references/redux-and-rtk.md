# Redux Toolkit, RTK Query y Capa de Datos

Convenciones para `APIv1`, selección de campos (`FieldSelector` / `PickFromSchema`), normalización de paginación, `axiosBaseQuery`, manejo de errores DRF, separación de estado global vs local y reglas de rendimiento del store.

---

## 1. Arquitectura de `libs/redux/`

```text
libs/redux/src/
  api/
    v1/
      index.ts                  # Única instancia APIv1 (createApi + tagTypes centralizados)
      <domain>/<entity>.ts      # Endpoints con APIv1.injectEndpoints + HOC withAPIv1<Entity>
    @types/
      requests.ts               # ParamsFilterType<T>
      responses.ts              # PaginationType<T>, PaginationOrderType<T>, JWTPayloadType
      <domain>/<Entity>.ts      # EntityType, EntityCreateType, EntityUpdateType + colores de enums
    base-query/
      axios.ts                  # axiosBaseQuery (Bearer, refresh 401, FieldSelector, multipart, blob)
  reducers/
    <slice>/
      reducer.ts                # createSlice
      connected.ts              # with<Slice>Actions (default) y with<Slice> (solo si lee estado)
  utils/
    api.ts                      # transformResponse
    handleErrors.ts             # isFetchBaseQueryError, getErrorDetail, getMutationErrorMessage
    getStoreState.ts            # Lectura puntual de caché sin suscripción
    isQueryNavigating.ts        # Distingue navegación real de refetch en background
    deferHydrateNotifications.ts# Enhancer para evitar warnings de HYDRATE en render
  store.ts                      # makeStore, storeWrapper (next-redux-wrapper), RootState, AppDispatch
```

- **Única instancia `APIv1`:** no crear múltiples `createApi` ni usar `createAsyncThunk` para peticiones HTTP cubiertas por RTK Query.
- **Un store por request/pestaña (`makeStore`):** no exportar un singleton global del store. `window.store` solo se instancia bajo Cypress (`'Cypress' in window`) para pruebas de componentes.
- **Prohibido `redux-persist`:** no se persiste el store de Redux en `localStorage`/`sessionStorage`. La caché de RTK Query es efímera por sesión/navegación (hidratada desde SSR vía `next-redux-wrapper` + `HYDRATE`); las preferencias ligeras de UI (tema, consentimiento, pila de navegación) usan cookies o `sessionStorage` dedicados con utilidades puras en `@utils/*`. Evita bugs de hidratación SSR, esquemas obsoletos en clientes y fuga de datos entre tenants.

---

## 2. `FieldSelector` y `PickFromSchema`

Toda query de listado o detalle sobre un modelo con relaciones **debe** declarar los campos exactos a pedir al backend (`DynamicFieldsMixin` en Django). `FieldSelector`/`PickFromSchema` viven en la **capa de UI** (`libs/pages/**`, `libs/components/**`), nunca en `libs/redux/`.

```typescript
// libs/utils/src/@types/Query.ts
type UnionToIntersection<U> = (U extends any ? (k: U) => void : never) extends (k: infer I) => void ? I : never;
type UnwrapArray<T> = NonNullable<T> extends (infer U)[] ? U : NonNullable<T>;

export type FieldSelector<T> = (
  | keyof T
  | { [K in keyof T]?: FieldSelector<UnwrapArray<T[K]>> }
)[];
```

### Declaración obligatoria con `as const satisfies`

```typescript
import type { OrderType } from '@redux/api/@types/orders/Order';
import type { FieldSelector, PickFromSchema } from '@utils/@types/Query';

// Siempre especificar sub-campos en relaciones anidadas (evita payloads pesados y joins innecesarios)
export const ORDER_LIST_FIELDS = [
  'pk',
  'id_as_code',
  'status',
  'total_amount',
  'created_at',
  { customer: ['pk', 'name'] },
  { items: ['pk', 'quantity', { product: ['name', 'sku'] }] },
] as const satisfies FieldSelector<OrderType>;

export type OrderRowType = PickFromSchema<OrderType, (typeof ORDER_LIST_FIELDS)[number]>;
```

### Re-tipado seguro de `data` al consumir hooks con `query`

RTK Query tipa el retorno del hook con el modelo completo (`OrderType`). Siempre restringir `data` al tipo derivado:

```typescript
// Lista: undefined pertenece al tipo destino → cast directo sin `unknown`
const {
  data: orders = undefined as PaginationOrderType<OrderRowType> | undefined,
  isFetching,
  currentData,
} = useGetOrdersQuery({ page, page_size, query: ORDER_LIST_FIELDS });

// Detalle con SSR garantizado: DetailType no incluye undefined → cast con `unknown`
const { data: order = undefined as unknown as OrderDetailType } = useGetOrderQuery(
  { pk: uuid as string, params: { query: ORDER_DETAIL_FIELDS } },
  { skip: !uuid },
);
```

> **Relaciones tipadas con `Pick` estático:** si un campo nuevo se agrega a `ItemType` y debe consultarse desde `OrderType.items: Pick<ItemType, …>[]`, actualizar en orden: (1) el `Pick` en `Order.ts`, (2) el `FieldSelector` de la página y (3) el `FieldSelector` local de cualquier sub-componente que derive sus props.

### `isQueryNavigating`: cero parpadeos en revalidaciones

Nunca usar `isFetching` directo para skeletons, spinners u overlays de tabla (se dispara en cada revalidación de background por invalidación de tags). Usar:

```typescript
// libs/redux/src/utils/isQueryNavigating.ts
export default function isQueryNavigating(isFetching: boolean, currentData: unknown): boolean {
  return isFetching && currentData === undefined;
}
```

- **Flujos sensibles al parámetro actual y permisos:** en pantallas como consentimiento OAuth, consumir siempre `currentData` (nunca `data` cacheado) para evitar mostrar resultados de una solicitud previa. Cuando falte permiso de lectura, pasar `{ skip: !canRead }` al hook RTK Query para no disparar respuestas `403` innecesarias.

---

## 3. Estructura de endpoints, `transformResponse` y tags

### `transformResponse` y `PaginationOrderType`

```typescript
// libs/redux/src/utils/api.ts
export const transformResponse = <T extends { pk: PK }, PK extends string = string>(
  response: PaginationType<T, PK>,
): PaginationOrderType<T, PK> => ({
  ...response,
  order: response.results.map((item) => item.pk),
  results_reduce: response.results.reduce((acc, curr) => {
    acc[curr.pk] = curr;
    return acc;
  }, {} as Record<PK, T>),
});
```

### Archivo estándar de endpoints (`libs/redux/src/api/v1/<domain>/<entity>.ts`)

```typescript
const APIv1Order = APIv1.injectEndpoints({
  overrideExisting: false,
  endpoints: (build) => ({
    getOrders: build.query<PaginationOrderType<OrderType>, ParamsFilterType<OrderType>>({
      query: (params = {}) => ({ url: 'api/v1/orders/orders/', method: 'GET', params }),
      transformResponse,
      providesTags: (result, error) =>
        !error && result
          // Usar siempre `id` (nunca `pk`) para que RTK Query haga match granular
          ? [...result.results.map(({ pk }) => ({ type: 'Order' as const, id: pk })), { type: 'Order', id: 'LIST' }, 'Order']
          : ['Order'],
    }),
    getOrder: build.query<OrderType, { pk: string; params?: ParamsFilterType<OrderType> }>({
      query: ({ pk, params = {} }) => ({ url: `api/v1/orders/orders/${pk}/`, method: 'GET', params }),
      providesTags: (result, error) =>
        !error && result ? [{ type: 'Order' as const, id: result.pk }, 'Order'] : ['Order'],
    }),
    createOrder: build.mutation<OrderType, OrderCreateType>({
      query: (body) => ({ url: 'api/v1/orders/orders/', method: 'POST', body }),
      invalidatesTags: (_, error) => (error ? [] : [{ type: 'Order', id: 'LIST' }]),
    }),
    updateOrder: build.mutation<OrderType, { pk: string; body: OrderUpdateType }>({
      query: ({ pk, body }) => ({ url: `api/v1/orders/orders/${pk}/`, method: 'PATCH', body }),
      invalidatesTags: (_, error, { pk }) =>
        error ? [] : [{ type: 'Order', id: pk }, { type: 'Order', id: 'LIST' }],
    }),
  }),
});

export const { useGetOrdersQuery, useGetOrderQuery, useCreateOrderMutation, useUpdateOrderMutation, endpoints: v1OrderEndpoints } = APIv1Order;

// `null` obligatorio: el HOC solo entrega acciones, nunca mapea el estado completo
export const withAPIv1Order = connect(null, {
  getOrders: v1OrderEndpoints.getOrders.initiate,
  getOrder: v1OrderEndpoints.getOrder.initiate,
  createOrder: v1OrderEndpoints.createOrder.initiate,
  updateOrder: v1OrderEndpoints.updateOrder.initiate,
});
export type WithAPIv1OrderProps = ConnectedProps<typeof withAPIv1Order>;
```

- **Registro de tags:** todo tag nuevo se declara en el array único `tagTypes` de `libs/redux/src/api/v1/index.ts`; no dejar tags huérfanos.
- **Invalidación quirúrgica:** preferir tags por instancia (`{ type, id: pk }`) o por contenedor (`{ type, id: 'LIST' }`, `{ type, id: 'thread-<pk>' }`) en vez del string plano cuando la mutación solo afecta una vista, y usar `updateQueryData`/`upsertQueryData` en autoguardados para evitar GET redundantes.
- **Infinite queries:** para `AutocompleteServerSide`, declarar `getInf<Entities>` con `build.infiniteQuery` (`initialPageParam: 1`, `getNextPageParam` usando `lastPage.num_pages`).
- **Cifras derivadas:** porcentajes, variaciones y flags llegan calculados desde el backend (`number | null`; `null` = sin base, nunca `0`). El frontend solo formatea.
- **Tipos de dominio (`@types/<domain>/<Entity>.ts`):**
  - Entidades de negocio con ciclo de vida incluyen los 7 atributos base (`is_active`, `is_stopped`, `created_at`, `updated_at`, `stopped_at`, `created_by`, `updated_by` con un alias local `UserSummary`). Lookups/catálogos simples omiten los que el backend no expone.
  - FKs en `CreateType`/`UpdateType` siempre son `string` (pk), nunca el objeto anidado.
  - Colores de discriminadores/enums cerrados se exportan como constantes en el mismo archivo de tipos (`ORDER_STATUS_COLORS` / `_BG_COLORS`), nunca duplicados inline en componentes.

---

## 4. Fábrica `axiosBaseQuery`

`libs/redux/src/api/base-query/axios.ts` centraliza el contrato HTTP con Django/DRF:

1. **Resolución de baseURL:** en cliente usa `resolveServiceBaseUrl()`; en SSR reconstruye `protocol://host` desde `x-forwarded-host` / `x-forwarded-proto` de `ctx.req.headers`.
2. **Autenticación:** el token `access` viaja **solo** en `Authorization: Bearer <access>` (nunca en query string).
3. **Serialización de `params`:**
   - `customParams.query` se serializa con `queryToString()` (formato esperado por `DynamicFieldsMixin`).
   - En JSON/GET usa `paramsSerializer: { indexes: true }`, generando `?status__in[0]=A&status__in[1]=B` (formato requerido por `BackendFilter` en Django). Pasar siempre arrays nativos, nunca unir con comas.
4. **Multipart condicional:** cuando `contentType: 'multipart/form-data'`, convierte el payload con `multipart-object` (`toFormData(values, { separator: 'mixedDot' })`) y usa `paramsSerializer: { indexes: null }`. En mutations con archivos opcionales, fijar `contentType` solo si hay archivo.
5. **Descargas binarias (`responseType: 'blob'`):** usar siempre RTK Query (`axiosBaseQuery` con `responseType: 'blob'`) para toda descarga autenticada, **nunca `fetch` manual**. Si un endpoint de descarga falla (401/400/500), decodificar el `Blob` de error a JSON antes de evaluar `code === 'token_not_valid'` o retornar `error.data`.
6. **Refresco automático ante 401 (`code === 'token_not_valid'`):**
   - **Trampa crítica:** nunca decidir SSR vs navegador con `if (ctx)`: `next-redux-wrapper` construye el store del navegador con `ctx = {}` (truthy). Usar siempre **`typeof window === 'undefined'`**.
   - **Navegador:** llama a `refreshAccessToken()` (`/_auth/refresh`, con single-flight + Web Lock entre pestañas; la cookie `refresh` es HttpOnly).
   - **SSR:** llama directo a `POST api/v1/authentication/login/refresh/` con la cookie de `ctx.req` y actualiza ambas cookies en la respuesta.
7. **Ganchos transversales:** registra migas y reporta 5xx/errores de red a `trackHttpCall` (nunca 4xx ni cancelados) y detecta 403 `plan_access_only` despachando la acción global + redirección.

---

## 5. `handleErrors` y mensajes accionables

```typescript
// libs/redux/src/utils/handleErrors.ts
isFetchBaseQueryError(error)        // Type guard: objeto no nulo con propiedad 'status'
isErrorWithMessage(error)           // Type guard: objeto con 'message: string'
getErrorDetail(error, fallback)     // Lee error.data?.detail o devuelve fallback en español
getMutationErrorMessage(error)      // Prioridad: __all__ → detail → 403 → primer error de campo (400) → genérico
```

- Nunca mostrar códigos HTTP crudos (`Error 400`) ni el `code` de máquina al usuario.
- En formularios con status `400`, mapear `error.data` a `setStatus({ errors: ... })` (ver [formik-and-validation.md](formik-and-validation.md)).

---

## 6. Slices de Redux vs estado local y rendimiento del store

| Tipo de estado | Dónde vive | Ejemplo |
|---|---|---|
| Datos del servidor / caché HTTP | **RTK Query (`APIv1`)** | Listados, detalles, permisos del usuario, suscripción |
| Overlays y estado global cross-página | **Redux slice** (`reducers/`) | Modales, drawers, visor de medios, sesión (`authentication`), tours |
| Filtros compartibles / paginación / tabs | **URL (`nuqs`)** | `?search=…&page=2&status=Activo` |
| Input en escritura / estado efímero de UI | **Estado local (`useState`)** | Texto de `UrlSearchField`, popovers, secciones colapsables |

### Reglas de suscripción (anti re-render)

- **`with<X>Actions` por defecto:** `withModalActions`, `withDrawerActions`, `withTourActions` usan `connect(null, mapDispatchToProps)`. Solo los pocos componentes contenedores que realmente leen el slice (`GlobalOverlays`, `Modal`, `DrawerPortal`) usan `withModal`/`withDrawer`.
- **Lectura en handlers:** inyectar `getStoreState` en `mapDispatchToProps` y leer `v1OrderEndpoints.getOrder.select(args)(getStoreState())` sin suscribirse.
- **Lectura reactiva en `mapPropsToValues`:** usar un `connect` acotado que seleccione **solo esa entrada** de la caché, nunca el store completo.
- **Enhancer `deferHydrateNotifications`:** `next-redux-wrapper` despacha `HYDRATE` dentro del render de `App`; este enhancer aplica el estado de inmediato pero difiere el aviso a suscriptores en una microtarea para evitar errores de React (`Cannot update a component while rendering a different component`).
