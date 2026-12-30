# Tablas Avanzadas (`AdvancedTable`) y Sistema de Filtros

Estándar completo para construir listados paginados, filtrables, ordenables, seleccionables y
reordenables con Material UI v9, `nuqs` y RTK Query. Toda tabla administrativa nueva **debe** usar
`AdvancedTable` + `TableFilterBar` (nunca tablas o filtros ad-hoc).

---

## 1. Arquitectura de una página de listado

Estructura vertical fija dentro de un `Stack spacing={3}`:

1. **Header de página (dos líneas exactas):** `Typography variant="h4" component="h1"` en negrita +
   subtítulo `body2` en `sx={{ color: 'primary.main', fontWeight: 600 }}` (módulo o migaja `A · B`),
   y CTA principal a la derecha envuelto en `<PermissionGate>`.
2. **Franja de resumen (`ListOverviewStrip`, opcional):** cifras agregadas de la lista **con los
   mismos filtros activos**, alimentadas por un endpoint `overview` con su propio permiso. Las cifras
   que equivalen a un filtro son clicables (`<button>`, `aria-pressed`, alternan el filtro en la URL).
3. **Tarjeta de tabla (`Paper`):** `elevation={0}`, `borderRadius: 3`, `border: '1px solid'`,
   `borderColor: 'divider'` y **`overflow: 'clip'`** (no `hidden`: `hidden` rompe `stickyHeader` contra
   el scroll de la página). Hijos en orden:
   - `ContextNote` («Cómo leer esta tabla», colapsable y persistida por `storageKey`).
   - Contenedor de `TableFilterBar` (`px: 2.5, pt: 2, pb: 1.5, borderBottom`).
   - `ActiveFilterChips` (chips removibles de filtros aplicados + «Limpiar todo»).
   - `BulkActionBar` (cuando hay selección múltiple activa).
   - `TableResultsBar` (conteo con `aria-live="polite"` + `TableColumnsMenu` + `TableOrdering`).
   - `AdvancedTable` (o `SortableDndTable`).

---

## 2. `AdvancedTable` — contrato y reglas de columnas

Firma genérica: `AdvancedTable<T extends { pk: string | number }>`. El tipo `T` se deriva con
`PickFromSchema` desde un `FieldSelector` constante (`ENTITY_LIST_FIELDS as const satisfies FieldSelector<EntityType>`).

### Props clave

| Prop | Default | Regla de uso |
|---|---|---|
| `serverSide` | `false` | `true` en todo listado paginado por backend |
| `disableTopPagination` | `false` | Siempre `true` (paginación solo al pie) |
| `totalRows` | — | `data?.count ?? 0` (total real del backend, nunca `results.length`) |
| `isLoading` | `false` | Pasar **`isQueryNavigating(isFetching, currentData)`** (ver § 3) |
| `isError` / `onRetry` | `false` | Obligatorio en toda tabla con query: muestra `TableErrorState` + «Reintentar» |
| `noRecordsElement` | `<NoRecords />` | Siempre condicional: con filtros activos → «Limpiar filtros»; sin filtros → estado vacío propio |
| `stickyHeader` / `stickyActions` | `true` / `true` | Encabezado fijo bajo `TOP_BAR_HEIGHT`; columna `actions` fija a la derecha con fondo opaco heredado |
| `stickyLeadingColumns` | `0` | Ancla las N columnas identificadoras a la izquierda solo si la tabla desborda horizontalmente |
| `striped` | `true` | Zebra con `action.hover`; `getRowProps` con color propio siempre tiene prioridad |
| `renderExpandedRow` / `isRowExpanded` | — | Panel desplegable controlado con `useExpandableRow` (columna `expand` primera, `width: 44`) |

### Distribución de anchos, truncado y columnas normalizadas

1. **Duplicar `cellProps` en columnas fijas:** declarar exactamente el mismo `width` y `align` tanto
   en `headers[n].cellProps` (`<th>`) como en `renderRow[id].cellProps` (`<td>`). Omitirlo en uno
   rompe el reparto de `table-layout: auto`.
2. **Reparto de ancho:**
   - Izquierda: identificador reconocible por el usuario (enlace negrita con `Tooltip`; omitir códigos
     internos que el usuario no usa fuera de la tabla; si aplica código externo, usar `CodeText` con
     `width: 130`).
   - Centro: columnas de datos variables sin `width` fijo (si hay ≥ 2 repartiendo espacio, dar
     `sx: { width: '100%' }` a ambas). Para una columna elástica que cede al encoger:
     `NAME_CELL_SX` (`width: '100%', minWidth: 'calc(9ch + 32px)', maxWidth: 0`) + `TruncatedText`.
   - Derecha (fijas en este orden): Estado (`ActiveStatusDot` / `StatusDot`, `width: 110`), Fecha
     (`RelativeDate` o `dateFormatShort` con `tabular-nums`, `width: 120`), Acciones (`actions`,
     `width: 96` para 1–2 botones o `120` para 3).
3. **Truncado en celdas (`maxWidth` en px, nunca `%`):** bajo `table-layout: auto`, `maxWidth: '100%'`
   no acota el ancho y aplasta columnas vecinas con `wordBreak`. Usar `noWrap` + `maxWidth` en píxeles
   fijos + `Tooltip` (o `TruncatedText`).
4. **Ayuda por columna (`help`):** toda columna cuyo cálculo o significado no sea obvio declara `help`
   en `headers[n]` (renderiza `HeaderHelp` con texto completo y claro).
5. **Números y fechas:** `fontVariantNumeric: 'tabular-nums'`; fechas cortas en celda y fecha completa
   en `Tooltip`; contadores que abren detalle server-side son `<button>` solo cuando `count > 0`.
6. **Tamaño de página persistido:** usar `usePersistedPageSize(storageKey, fallback, allowed)` como
   default del param `page_size` en `nuqs` (la URL sigue mandando).
7. **Orden de columnas (`TableColumnsMenu` + `useColumnPreferences`):** botones accesibles subir/bajar
   por teclado, guardado en `localStorage`; las columnas fijas (identidad, acciones) no se mueven.

---

## 3. Estados de carga: `isLoading` vs `isFetching` vs `isQueryNavigating`

**Regla:** nunca conectar `isFetching` directo a skeletons u overlays de tabla (un refetch en
background por invalidación de tags desde otra mutación haría parpadear toda la tabla). Tampoco
inventar fórmulas caseras como `!isLoading && isFetching`.

```tsx
import isQueryNavigating from '@redux/utils/isQueryNavigating';

const { data, isLoading, isFetching, isError, currentData, refetch } = useGetOrdersQuery(queryArgs);
const isNavigating = isQueryNavigating(isFetching, currentData);
```

- **Tabla simple (sin overlay propio):** `<AdvancedTable isLoading={isNavigating} ... />` (cubre tanto
  la primera carga como cambios de página/filtro, ignorando refetches de fondo).
- **Tabla con barra superior + overlay:** mostrar `<LinearProgress />` con `isLoading || isNavigating`,
  atenuar el contenedor (`opacity: isNavigating ? 0.55 : 1`) y pasar `isLoading={isLoading}` a la tabla
  para que solo la primera carga pinte esqueletos y las navegaciones atenúen el contenido existente.

---

## 4. `RowActions`, `BulkActionBar` y `SortableDndTable`

### 4.1 `RowActions` (máximo 3 botones por fila)

Nunca construir `Tooltip > IconButton > Icon` a mano en una celda ni envolver toda la columna en un
solo `PermissionGate`. Usar `<RowActions rowLabel={row.name} items={[...]} />`:

- Con **≤ 3 acciones visibles:** muestra cada una como `RowActionButton`.
- Con **≥ 4 acciones visibles:** muestra las **2 marcadas `primary: true`** como botones + menú
  «Más acciones» (`⋮`) agrupado con **todas** las acciones (`delete` siempre al final).
- Cada ítem declara su catálogo de ícono estándar (`quickView`, `open`, `edit`, `delete`, `duplicate`,
  `download`, `enable`, `disable`, `history`, etc.), su `permissions` propio (Ver/Vista rápida nunca
  gateados si la fila ya es visible), `disabled` + `disabledReason` (tooltip en `<span>`) y `href`
  (usa `<Link>`, nunca `router.push`).
- Los tooltips de la columna de acciones usan `placement="left"` para no desbordar el borde derecho.

### 4.2 Selección múltiple y `BulkActionBar`

- Estado con `useRowSelection(max)` (sobrevive al cambio de página y respeta el tope del servidor,
  p. ej. 100 filas).
- Columna inicial de casillas con `RowSelectCell` (`ROW_SELECT_CELL_PROPS`).
- `BulkActionBar` bajo los filtros: muestra «N elementos seleccionados», acciones gateadas
  **individualmente** por su permiso (`item_bulk_update`, `item_bulk_destroy`), «Seleccionar página» y
  «Quitar selección». Las acciones en bloque aplican la misma auditoría que las de fila y reportan
  cuántas filas se actualizaron y cuántas se omitieron.

### 4.3 Tabla reordenable (`SortableDndTable`)

- Usar `SortableDndTable` (basada en `PointerSensor` **y** `KeyboardSensor` con anuncios accesibles
  en español).
- **Sin `TableOrdering`:** una tabla con orden manual no ofrece dropdown de ordenamiento (competiría
  con el drag); `TableResultsBar` muestra solo el conteo.
- Pasar `disableDrag={hasActiveFilters}` y `disableDragReason="Limpia los filtros para reordenar"`
  para impedir reordenar sobre un subconjunto filtrado.

---

## 5. `TableFilterBar`, `FilterDrawer` y primitivas de filtro

### 5.1 Comportamiento de `TableFilterBar`

- **Escritorio (`≥ sm`):** una única fila siempre. Orden: `search` (`TableSearchField` / `UrlSearchField`)
  → `mainFilters` por orden de prioridad → `booleanFilters` → botón «Más filtros» (recibe por
  `ResizeObserver` lo que no cupo + `moreFilters`) → `filtersTrailingSlot` y «Limpiar filtros».
- **Teléfono (`< sm`):** `search` + botón «Filtros (n)» que abre `FilterDrawer` inferior con título,
  chip «N aplicados», «Restablecer» y botón inferior «Ver N resultados» (solo cierra).
- **Aplicación inmediata:** todo filtro aplica a la URL al cambiar, sin botón global «Aplicar».
- **Conteo automático:** todo trigger `ToggleButton` declara `selected={hasValue}` (`aria-pressed`);
  la barra cuenta los aplicados automáticamente más `moreFilters.count`.
- **Modo `drawer={{ inlineFilters: true }}`:** vía `useFilterPlacement() === 'drawer'`, los filtros se
  renderizan en línea dentro de `FilterDrawerSection` usando `FilterChipGroup` (`segmented` / `chips`
  / `grid`), `FilterSwitch` o `FilterDrawerSlot` (para filtros largos con buscador).

### 5.2 Clasificación de filtros (5 tipos) y primitivas

| Tipo | Fuente | Buscador | Primitiva / Patrón |
|---|---|---|---|
| **1. Rango** | Dos extremos (fecha/monto) | No | `DateRangeFilter`, `AmountRangeFilter` (rechazar rangos invertidos inline sin intercambiar extremos; usar `LazyDatePicker`) |
| **2. Enum chico (≤ 4)** | Constante TS | No | `SingleChoiceFilter` / `MultiChoiceFilter` (opción «Todos» primero en selección única) |
| **3. Enum grande (> 4)** | Constante TS | Sí (local, `useMemo`, sin debounce) | `SingleChoiceFilter` / `MultiChoiceFilter` + `TextField withFormik={false}` |
| **4. Lista precargada** | API acotada (< ~150 ítems), 1 fetch al montar | Sí (local con `foldText`, sin debounce) | `FieldSelector` obligatorio; skeletons con `isLoading` |
| **5. Server-side lazy** | API que crece con el negocio | Sí (remoto, debounce 350 ms) | `useServerSidePagedList` (`skip: !open`, `page_size: 10` fijo, scroll pagination) + query secundaria por `pk` (`skip: !value \|\| open`) para resolver label inicial desde URL |

**Reglas transversales de filtros:**
- Al cerrar cualquier `Popover` de filtro, limpiar siempre el texto de búsqueda local.
- En filtros tipo 5, mostrar `CircularProgress` en el `endAdornment` con `isFetching`, y skeletons
  solo cuando `options.length === 0` (evita parpadeo al refinar búsqueda).
- En `MultiChoiceFilter`, el trigger resume `Primera opción +N` y envía parámetros repetidos en URL.
- **Etiquetas legibles en español obligatorias:** en filtros, opciones de selección y chips activos (`ActiveFilterChips`), mostrar siempre etiquetas comprensibles en español — nunca claves internas de módulos, rutas o enums crudos.

---

## 6. Estado de URL con `nuqs`, ordenamiento y `check:tables`

```tsx
const queryParsers = {
  search: parseAsString.withDefault(''),
  page: parseAsInteger.withDefault(1),
  page_size: parseAsInteger.withDefault(10),
  status: parseAsString.withDefault('' as OrderStatus | ''),
  is_favorite: parseAsBoolean.withDefault(false), // booleanos siempre parten en false
  created_at__gte: parseAsString.withDefault(''), // rangos: dos keys separadas
  created_at__lte: parseAsString.withDefault(''),
  ordering: parseAsString.withDefault('-created_at'),
};
```

- **Declarar `queryParsers` fuera del componente** (constante de módulo). Los nombres coinciden 1:1
  con los query params que acepta `filter_fields`/`ordering_fields` del backend.
- **Tablas dentro de pestañas también viven en URL:** nunca usar `useState` para filtros, orden,
  página o modo de vista (`Detalle` / `Agrupado`) dentro de una pestaña; al cambiar la pestaña
  contenedora, limpiar sus parámetros secundarios en la misma llamada `setParams`.
- **Todo cambio de filtro u ordenamiento resetea `page: 1`** en la misma llamada `setParams`.
- **No enviar valores vacíos al API:** usar spread condicional `...(params.status ? { status: params.status } : {})`.
- **`hasActiveFilters`:** incluye todos los filtros (incluidos booleanos con default `false`), excluye
  `ordering` (preferencia de vista, aunque `handleClearFilters` sí lo resetea).
- **Sorting en encabezado vs `TableOrdering`:** compartir un único parámetro `ordering` en URL y
  traducir el signo `-` si el componente de tabla y el backend usan convenciones inversas.
- **Guarda automática (`bun run check:tables`):** verifica `ContextNote`, `help` en columnas,
  `≤ 3` botones en `RowActions`, `ListOverviewStrip` en listas con filtros y ausencia de `Metric`
  suelto como resumen de lista. Toda exención legítima se registra con motivo en la configuración del
  script (exenciones obsoletas fallan).

### 6.1 Cifras clicables con affordance visual (`CountLink`)

- Todo número interactivo dentro de una tabla o tarjeta (que abre un modal de detalle o navega a un
  listado filtrado) debe renderizarse dentro de una **píldora tintada** (`inline-flex`, `borderRadius: 1.5`,
  `border: 1px solid`, fondo `alpha(accent, isDark ? 0.16 : 0.08)`, borde `alpha(accent, isDark ? 0.35 : 0.22)`
  y contraste reforzado en `:hover` y `:focus-visible`).
- Mantener el valor **`0` como texto plano secundario** sin fondo ni enlace, ya que no hay registros detrás.
- Cuando la prop `sx` del componente se define como función `(theme) => ({ ... })`, **nunca** hacer
  spread (`{ ...pillSx }`) porque descarta la función en tiempo de ejecución; devolver siempre la
  función completa desde un helper parametrizado (`getPillSx(color, isButton)`).
