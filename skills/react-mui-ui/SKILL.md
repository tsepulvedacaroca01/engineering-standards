---
name: react-mui-ui
description: >
  Estándares de ingeniería de interfaz para aplicaciones React 19 + Next.js + Material UI v9:
  imports por ruta, slots/slotProps, Grid v2, modo oscuro desde el diseño con contraste WCAG y
  cookies SSR, tablas avanzadas (AdvancedTable, filtros con nuqs, acciones de fila y en bloque),
  modales y drawers apilables en Redux, inputs Formik memoizados y autoguardado, páginas de detalle,
  visores perezosos de documentos, Highcharts adaptativo, control de acceso (RBAC), tours guiados
  y protocolo obligatorio de verificación UX en navegador real. Activar al crear, modificar o
  revisar cualquier pantalla, componente MUI, estilo sx, tabla, filtro, modal, drawer o formulario.
---

# Estándares de UI/UX en React + Material UI v9

Guía de ingeniería para construir y auditar interfaces accesibles, rápidas y consistentes en
aplicaciones empresariales React + Material UI v9.

> **Convención de idioma:** toda la documentación, comentarios, docstrings, textos visibles de la
> interfaz, commits y PRs se escriben en **español** (mayúscula solo inicial, tuteo, voz activa).
> Los identificadores de código (archivos, componentes, props, hooks y tipos) se escriben en **inglés**.

---

## Mapa de referencias

Consultar la referencia específica **antes** de escribir código nuevo o modificar una pantalla:

| Área | Referencia | Cuándo consultarla |
|---|---|---|
| **MUI v9 y modo oscuro** | [references/mui-v9-and-dark-mode.md](references/mui-v9-and-dark-mode.md) | Imports por ruta, `slots`/`slotProps`, `Grid` v2, color de `Typography` en `sx`, tokens y `readableColor`, SSR sin destello, `Tooltip`/`HelpHint`, animaciones `m.*`, `check:colors` |
| **Tablas y filtros** | [references/advanced-table-and-filters.md](references/advanced-table-and-filters.md) | `AdvancedTable`, `TableFilterBar`, `FilterDrawer`, `SortableDndTable`, `RowActions`, `BulkActionBar`, 5 tipos de filtro, `nuqs`, `isQueryNavigating`, `check:tables` |
| **Modales y drawers** | [references/modals-and-drawers.md](references/modals-and-drawers.md) | Pila LIFO en Redux, `ModalTemplate`, `ModalHeader`/`Footer`/`Form`, `ConfirmModal`, `useGuardedClose`, `DrawerTemplate`, `SweetAlert` perezoso, `check:modals` |
| **Formularios y autoguardado** | [references/form-inputs-and-autosave.md](references/form-inputs-and-autosave.md) | Catálogo de inputs Formik (`React.memo` + props estables), `RutField`, `LazyDatePicker`, `AutocompleteServerSide`, `FormErrorFocus`, `useAutosave` + `useEffectEvent` |
| **Detalle, visores y gráficos** | [references/detail-pages-and-viewers.md](references/detail-pages-and-viewers.md) | `DetailLayout`, `TabLayout`, `SectionCard`, `InfoRow`, `BackLink`, `TabWorkspace`, edición `form-page`, visores PDF/DOCX/Excel/Imagen/Texto, Highcharts oscuro |
| **Revisión UX, RBAC y tours** | [references/ux-review-and-rbac.md](references/ux-review-and-rbac.md) | Matriz 4 vistas (claro/oscuro × 1280/375), teclado, `check:ux`, `<PermissionGate>`, `usePermissions`, sincronía Redux ↔ JWT, UI de integraciones y consentimiento OAuth 2.1, tours `react-joyride` y `check:tours` |

---

## Invariantes no negociables de UI/UX

1. **Una interfaz no termina cuando compila:** termina cuando funciona completa con teclado, en
   375 px sin desborde horizontal, en claro y oscuro, con datos extremos y con los cinco estados
   (*cargando*, *vacío con/sin filtros*, *error con salida*, *sin permiso*, *cupo/límite lleno*).
2. **MUI v9 estricto:**
   - Imports siempre por ruta (`@mui/material/Button`, `@mui/icons-material/Add`); nunca barrel
     imports de `@mui/material` ni barrel files propios (`index.ts` que reexportan).
   - Sin APIs eliminadas en v9: usar `slots`/`slotProps` y `<Grid size={{ xs: 12, md: 6 }}>`.
   - El color de `<Typography>` va **siempre en `sx`** (`sx={{ color: 'text.secondary' }}`); la
     prop `color="text.secondary"` se descarta en silencio en v9. Nunca usar `text.disabled` para
     texto legible (2,6:1); usar `text.secondary`.
3. **Modo oscuro desde el primer borrador:** nunca «primero claro, luego oscuro». Usar tokens del
   tema (`background.paper`, `divider`, `action.hover`, `primary.contrastText`, `<color>.dark` para
   texto legible) y helpers (`readableColor`, `softChipColors`, `tintColor`) para colores de datos.
   Prohibidos los hex fijos, `'white'`, `'black'` y `grey.N` salvo excepción `// keep-color: <motivo>`.
4. **Componentes propios sobre MUI crudo:** usar el catálogo interno en vez de armar piezas a mano:

| Necesidad | Usar siempre | Prohibido |
|---|---|---|
| Tooltip y ayuda contextual | `Tooltip`, `HelpHint` (`HeaderHelp` en tablas) | `@mui/material/Tooltip`, atributo `title=""` |
| Inputs de formulario | Catálogo Formik (`TextField`, `TextNumberField`, `RutField`, `DatePicker`, `Autocomplete`, `Switch`…) | Inputs MUI crudos en formularios |
| Buscador de lista en URL | `TableSearchField` / `UrlSearchField` | `TextField` ligado directo a `setParams` en cada tecla |
| Modal y confirmación | `ModalTemplate` + `ModalHeader`/`Footer`/`Form`; `ConfirmModal` (`useConfirmModal`) | `Dialog`/`DialogTitle`/`DialogActions` sueltos; `SweetAlert` con `showCancelButton` |
| Drawer lateral | `DrawerTemplate` (`openDrawer`) + `ModalHeader`/`ModalFooter` | `Drawer` suelto fuera del stack |
| Tabla de datos | `AdvancedTable` + `TableFilterBar` + `RowActions` + `BulkActionBar` | `Table` armada a mano, `DataGrid` |
| Navegación y «Volver» | `Link` propio (Next), `BackLink` (`usePageLabel`) | `router.push` desde un botón, «Volver a X» fijo |
| Ediciones inline de registro | `useAutosave` + `AutosaveStatusLabel` | Botones «Guardar» sueltos por campo |
| Visores y gráficos | `PDFViewer`/`DocxViewer`/`ExcelViewer` (lazy) y `Highcharts` envuelto | Librerías pesadas en el bundle inicial |
| Animaciones | `m.*` (`LazyMotion`) y primitivas con `useReducedMotionSafe` | `motion.*`, `transition: all` |

5. **Honestidad y accesibilidad:**
   - Todo cálculo de negocio (totales, porcentajes, estados derivados) viene del servidor; el front
     solo formatea (`formatNumber`/`formatDecimal`, prohibidos `toLocaleString()`/`toFixed()`).
   - Nunca un botón `disabled` mudo: envolver en `<span>` dentro de `Tooltip` (o `submitTooltip`)
     explicando el motivo concreto.
   - Acciones **reversibles** (activar/desactivar, favorito) se aplican al instante con toast y
     «Deshacer»; acciones **irreversibles** (eliminar, envío externo) exigen `ConfirmModal` con
     consecuencias explícitas.
   - Todo `IconButton` tiene nombre accesible (`Tooltip` o `aria-label`); con texto visible usar
     `describeChild`. Nunca `onClick` en `Box`/`div`.
6. **Rendimiento y estabilidad visual (CLS ≤ 0,1):**
   - Reservar el alto con esqueletos antes de datos asíncronos; en refetch/paginación usar
     `isQueryNavigating(isFetching, currentData)` (nunca `isFetching` directo).
   - Carga diferida (`next/dynamic`, `ssr: false`) para todo lo pesado que no aparece en el primer
     pintado (pickers dentro de popovers, editores ricos, visores, gráficos, `SweetAlert`, tours).
   - Props estables en inputs (constantes de módulo / `useCallback`) para no romper `React.memo`.
7. **Persistencia en URL de pestañas y vistas de tabla (`nuqs`):**
   - Todo `<Tabs>`, `DetailLayout`, sub-pestaña, selector de modo (`Detalle` / `Agrupado`) y estado de
     filtros, orden y página de una tabla **debe** sincronizarse en la URL con `nuqs` (nunca solo en
     `useState`), para que recargar (F5) o compartir el enlace preserve exactamente la vista visual.
   - Al cambiar de pestaña principal, limpiar los query params secundarios de otras pestañas; mientras
     carguen los permisos de la pestaña pedida por URL, no sobrescribir el parámetro (`value={false}`
     + esqueleto hasta resolver permisos).

---

## Verificación antes de cerrar cualquier cambio de UI

```bash
# Guardas estáticas sobre el diff actual
pnpm run check:ux -- --base=HEAD
pnpm run check:colors -- --base=HEAD
pnpm run check:tables
pnpm run check:modals
pnpm run check:tours:changes -- --base=HEAD
pnpm run check:perf
```

Además de pasar lint, typecheck y guardas, toda pantalla nueva o modificada se verifica en
**navegador real** en la matriz de 4 vistas (`claro/oscuro × 1280/375`) más navegación completa
solo con teclado (ver [references/ux-review-and-rbac.md](references/ux-review-and-rbac.md)).
