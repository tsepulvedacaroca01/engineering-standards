# Material UI v9, Sistema de Diseño y Modo Oscuro

Guía técnica para escribir estilos `sx`, layouts responsive, tipografía, foco, tooltips,
animaciones y soporte dual claro/oscuro en aplicaciones React 19 + Next.js + Material UI v9.

> Nota de versionado: Material UI pasó directamente de **v7 a v9** (no existe v8). Las APIs
> deprecadas en v6/v7 fueron **eliminadas** en v9.

---

## 1. Imports y reglas de compilación en MUI v9

1. **Imports por ruta obligatorios (`mui-path-imports`):**
   ```tsx
   // ✅ Correcto
   import AddIcon from '@mui/icons-material/Add';
   import Button from '@mui/material/Button';
   import type { TextFieldProps } from '@mui/material/TextField';
   import { alpha } from '@mui/material/styles';

   // ❌ Prohibido — rompe tree-shaking y falla en lint/build
   import { Button, TextField } from '@mui/material';
   import { Add } from '@mui/icons-material';
   ```
2. **Sin barrel files propios:** evitar archivos `index.ts` que reexporten componentes o utilidades;
   importar siempre el archivo concreto.
3. **Componentes como `function` con nombre:** facilita trazas en DevTools y evita exportar flechas
   anónimas por defecto. Usar `import type` para todos los tipos.
4. **Estilos con Emotion (`CacheProvider` + SSR sin duplicación en Turbopack):**
   - El tema es un objeto JS generado por `getTheme(mode)`, no variables CSS (`colorSchemes`/`cssVariables`/`theme.vars`), para que todas las llamadas a `alpha(theme.palette.*, n)` funcionen en ambos modos sin reescritura.
   - Con **React 19 + Next.js Turbopack + MUI v9**, Turbopack puede externalizar `@emotion/react` en `apps/<app>` (CJS) mientras `@mui/*` resuelve su versión ESM interna, dividiendo `EmotionCacheContext` en dos instancias y emitiendo decenas de `<style data-emotion>` dispersos en `<body>`. Para consolidar todo en `<head>` en SSR:
     - En `MyDocument.getInitialProps`, activar `cache.compat = true` en el caché de Emotion pasado a `renderPage`.
     - En `next.config.js`, incluir `transpilePackages: ['@emotion/react']` (dejando `@mui/*` fuera de `transpilePackages` por ser ESM nativo).

---

## 2. Tabla de migración y APIs vigentes en MUI v9

| Eliminado en v9 (no usar) | Patrón obligatorio en v9 |
|---|---|
| `InputProps`, `inputProps`, `InputLabelProps`, `SelectProps`, `FormHelperTextProps` | `slotProps={{ input, htmlInput, inputLabel, select, formHelperText }}` |
| `PaperProps`, `BackdropProps`, `TransitionProps`, `TransitionComponent` | `slotProps={{ paper, backdrop, transition }}`, `slots={{ transition }}` |
| `Autocomplete`: `ChipProps`, `ListboxProps`, `PaperComponent`, `PopperComponent`, `renderTags` | `slotProps={{ chip, listbox, paper, popper }}`, `slots`, `renderValue` |
| `<Grid item xs={12} sm={6}>` / `GridLegacy` | `<Grid size={{ xs: 12, sm: 6 }}>` (`offset`, `size="grow"`) |
| `Grid direction="column"` | `Stack` (Grid v2 no admite `column`/`column-reverse`) |
| Props de sistema en `Box`, `Typography`, `Stack`, `Grid`, `Link` (`<Box mt={2} color="…">`) | `sx={{ mt: 2, color: '…' }}` |
| `<Typography color="text.secondary">` / `color="primary.main"` / `color="divider"` | **`sx={{ color: 'text.secondary' }}`** (ver § 3) |
| `<Typography paragraph>` | `sx={{ mb: 2 }}` |
| `Hidden` | `sx={{ display: { xs: 'none', md: 'block' } }}` o `useMediaQuery` |
| `Dialog`/`Modal` `disableEscapeKeyDown` | `onClose(_e, reason)` filtrando `reason !== 'escapeKeyDown'` |
| Iconos `*Outline` (`HelpOutline`, `InfoOutline`, `DeleteOutline`…) | Homónimo `*Outlined` (`HelpOutlined`, `InfoOutlined`, `DeleteOutlined`…) |
| `MuiTouchRipple` en `theme.components` | `MuiButtonBase.styleOverrides.root['& .MuiTouchRipple-root']` |

**Cambios de comportamiento a vigilar en v9:**
- `ButtonBase` propaga el `click` de Enter/Espacio a ancestros.
- `Button component={Custom}` con un elemento que no es `<button>` requiere `nativeButton={false}`.
- `MenuItem` fuera de `Menu`/`MenuList` y `Tab` fuera de `Tabs` lanzan error en runtime.
- `TablePagination` formatea números por defecto; personalizar vía `labelDisplayedRows`.
- `ListItemIcon` tiene `min-width: 36px`; en `TextField select`, `InputLabel` se renderiza como `div`.
- **`Autocomplete` `renderInput` con `slotProps`:** al personalizar `slotProps={{ input: ... }}` propagar siempre `...params.slotProps` para conservar `params.slotProps.htmlInput` (`inputRef`) y evitar `TypeError: Cannot read properties of null (reading 'focus')`.
- **`TextField select` con opción «Todos»:** evitar `value=""` para opciones seleccionables explícitas; usar un sentinela (p. ej. `'all'`) y mapearlo a `null` al construir el payload.

---

## 3. Tipografía, contraste y `Typography` color en `sx`

En MUI v9, la prop `color` de `Typography` dejó de aceptar tokens de sistema y solo entiende nombres
de paleta planos (`primary`, `secondary`, `error`, `warning`, `info`, `success`, `inherit`) o
`textPrimary`/`textSecondary`/`textDisabled`. Pasar `color="text.secondary"` o `color="primary.main"`
se **descarta en silencio** y deja el texto en el color heredado.

- **Regla:** escribir siempre `sx={{ color: 'text.secondary' }}` (dentro de `sx` las claves de paleta
  llevan variante: `'error.main'`, nunca `'error'`). En componentes propios que reenvían `color` a
  `Typography` (`TruncatedText`, `ClampedText`), normalizarlo a `sx` mediante un helper (`toSxColor`).
- **Nunca usar `text.disabled` para texto legible** (etiquetas, metadatos, encabezados, «—»): da
  2,6:1 sobre blanco. Reservar `text.disabled` solo para controles deshabilitados o iconos decorativos;
  todo texto secundario legible usa `text.secondary` (≥ 4,5:1).
- **Texto ámbar legible:** usar `'warning.dark'`, no `'warning.main'` (~3,9:1 sobre claro).
- **Jerarquía de encabezados:** un único `h1` por pantalla (`Typography variant="h4" component="h1"`),
  títulos de sección como `h2`, sin saltos de nivel (`subtitle1`/`subtitle2` renderizan `h6` por
  defecto: pasar `component="h2"` o `"p"`).
- **Cifras y truncado:**
  - `fontVariantNumeric: 'tabular-nums'` en columnas de montos, fechas y contadores.
  - Todo `Typography noWrap` con dato dinámico lleva `Tooltip whenTruncated` o usa `TruncatedText`;
    texto multilínea legible usa `ClampedText` (`-webkit-line-clamp` nunca directamente en un flex item
    con `flex: 1`, envolverlo en un `Box` con `minWidth: 0`).

---

## 4. Layout (`sx`, `Stack`, `Grid`) y espaciado

```tsx
import Box from '@mui/material/Box';
import { alpha } from '@mui/material/styles';

function SurfacePanel({ isActive, children }: { isActive?: boolean; children: React.ReactNode }) {
  return (
    <Box
      sx={[
        (theme) => ({
          p: { xs: 1.5, md: 3 },
          borderRadius: 3,
          border: '1px solid',
          borderColor: 'divider',
          bgcolor: 'background.paper',
          minWidth: 0,
        }),
        isActive && ((theme) => ({ bgcolor: alpha(theme.palette.primary.main, 0.06) })),
      ]}
    >
      {children}
    </Box>
  );
}
```

- **`sx` como array** para estilos condicionales (`sx={[base, cond && override]}`); evitar `styled`
  salvo para primitivas reutilizables del design system.
- **`Stack` vs margen propio:** `<Stack spacing={N}>` aplica márgenes a hijos y pisa `ml: 'auto'` o
  márgenes negativos. Usar `useFlexGap` (`<Stack direction="row" spacing={1} useFlexGap sx={{ flexWrap: 'wrap' }}>`)
  en filas con wrap o cuando algún hijo necesite margen propio.
- **Contenedores angostos (drawers, modales, 375 px):** las filas llevan `flexWrap: 'wrap'` y los
  hijos flex con texto truncado llevan `minWidth: 0`.
- **Responsive sin parpadeo SSR:** para mostrar/ocultar usar `display` responsive en `sx`. Si hace
  falta lógica condicional JS (p. ej. modo móvil en un modal), usar `useMediaQuery(theme.breakpoints.down('sm'), { noSsr: true })`.
- **Elementos `fixed`:** montarlos vía `createPortal(..., document.body)` cuando puedan quedar
  dentro de un ancestro con `transform` (animaciones).

---

## 5. Modo oscuro: arquitectura SSR, transición y reglas de color

### 5.1 Arquitectura sin destello (FOUC) y View Transitions

1. **Preferencia por navegador (cookies host-only, `SameSite=Lax`, 1 año):**
   - `color_mode`: `'light' | 'dark' | 'system'`.
   - `color_scheme`: último `prefers-color-scheme` detectado para que la siguiente request SSR bajo
     `'system'` ya pinte el modo correcto.
2. **SSR (`_document.tsx`):** lee las cookies de la request y escribe en `<html>` el atributo
   `data-color-mode`, `color-scheme` y la clase de gráficos (`highcharts-light`/`highcharts-dark`),
   pasando `initialColorMode` al proveedor. El primer pintado ya tiene el tema final.
3. **Cliente (`ColorModeProvider`):** elige entre las instancias cacheadas `getTheme('light')` y
   `getTheme('dark')` con `useSyncExternalStore` (sin `setState` en efectos) y monta
   `<CssBaseline enableColorScheme />`. Páginas de marketing con colores de marca fijos declaran
   `forcedColorMode: 'light'`.
4. **Transición suave (~250 ms) solo al alternar modo:** usar la **View Transitions API**
   (`document.startViewTransition(() => flushSync(applyChange))`) marcando
   `html[data-color-mode-transition]`. Desactivar si `prefers-reduced-motion: reduce`, pestaña oculta
   o página con `forcedColorMode`. Nunca usar `* { transition: background-color, color }` (bloquea
   miles de nodos, rompe ripples de MUI y no alcanza canvas/SVG).

### 5.2 Diseño de paleta y reglas obligatorias de color

- **`<color>.dark` significa «tono legible de texto» en ambos modos:** en oscuro, todas las variantes
  `dark` (`warning.dark`, `success.dark`, `error.dark`, `info.dark`) deben alcanzar ≥ 4,5:1 sobre
  `background.paper`.
- **`primary.contrastText` en vez de `'#fff'`:** en oscuro el azul primario suele ser claro y exige
  texto oscuro (`contrastText`), nunca blanco fijo.
- **Equivalencias prohibidas (`grey.N` y literales):**
  - `grey.50` → `'background.default'`
  - `grey.100` → `'action.hover'`
  - `grey.200` → `'action.selected'`
  - `grey.300` → `'action.disabledBackground'`
  - `'white'` / `'#fff'` de fondo → `'background.paper'`
  - Borde gris → `'divider'`
- **Colores dinámicos de datos** (estados, etiquetas, categorías elegidas por el usuario): se guardan
  en su hex original y se pintan siempre con helpers WCAG (`@utils/mui/readableColor`):

| Helper | Uso | Comportamiento en modo oscuro |
|---|---|---|
| `readableColor(t, hex)` | Texto, ícono, borde, punto | Mezcla hacia blanco hasta ≥ 4,5:1 sobre `background.paper` |
| `tintColor(t, hex, alpha)` | Fondo suave teñido | Tinte sobre el color legible con opacidad ajustada |
| `softChipColors(t, hex, lightBg?)` | `{ color, bgcolor, borderColor }` para chips | Texto legible + tinte suave (descarta pasteles claros) |
| `pastelBackground(t, pastel, hex)` | Reemplazo de fondos pastel fijos | Convierte el pastel en tinte de `hex` |
| `ensureContrast(hex, bg, ratio)` | SVG, canvas, gráficos fuera de `sx` | Garantiza contraste mínimo (3:1 gráficos, 4,5:1 texto) |

- **Overlays/atenuados sobre la página** (tours, spotlights): usar un helper dedicado
  (`getSpotlightDim(theme, opacity)`): en claro puede teñirse con el tono oscuro de marca; en oscuro
  debe usar negro (un `primary.dark` claro velaría la pantalla).
- **CSS global (`*.css`):** seleccionar por `html[data-color-mode='dark']`, **nunca** por
  `@media (prefers-color-scheme: dark)` (eso seguiría al SO aunque el usuario eligiera modo claro).
- **Excepciones justificadas** (bloques de código oscuros, paneles de marca con degradado propio):
  declarar `// keep-color: <motivo>` en la misma línea.
- **Guarda automática:** `bun run check:colors -- --base=HEAD` detecta hex, `rgb()`/`rgba()` no
  sombra, `white`/`black` y `grey.N` nuevos en el diff.

---

## 6. Foco global, Tooltips y Animaciones

### 6.1 Anillo de foco accesible y SkipLink

- Configurar globalmente en `theme.ts` (`MuiButtonBase.styleOverrides.root`): en `.Mui-focusVisible`,
  dibujar `outline: '2px solid'` con `primary.main` y `outlineOffset: 2px` (`-2px` en `MenuItem`,
  `ListItemButton` y `Tab`). Todo control interactivo hereda el anillo al usar `ButtonBase`/`Button`/`IconButton`.
- Todo shell con barra superior o menú lateral monta `<SkipLink />` (primer Tab) apuntando a
  `<main id="main-content" tabIndex={-1}>`. Toda barra fija declara `scroll-margin-top`/`scroll-padding-bottom`
  para que el foco con Tab nunca quede oculto debajo.

### 6.2 Tooltip y HelpHint unificados

- **Prohibido importar `@mui/material/Tooltip`** (regla ESLint `no-restricted-syntax`) o usar el
  atributo nativo `title=""`. Usar siempre los wrappers internos (`@components-commons/tooltips/Tooltip`
  y `HelpHint`):
  - Defaults consistentes: `placement="top"`, `arrow`, `enterDelay={350}`, `enterNextDelay={100}`,
    `leaveDelay={200}`, `maxWidth={320}`, portal a `document.body` (nunca `disablePortal`).
  - Seleccionable/copiable, se cierra con `Escape`, soporta `whenTruncated` para textos con `noWrap`.
  - Botón con texto visible lleva `describeChild` (`aria-describedby`) para no sobrescribir su nombre;
    `IconButton` sin texto usa el tooltip como nombre accesible.
  - Botón `disabled` va envuelto en `<span>` (`display: 'block'` si es `fullWidth`).
  - Nunca colocar información imprescindible ni contenido interactivo dentro de un tooltip.

### 6.3 Animaciones y movimiento reducido

- Usar `m.*` de `framer-motion` (con `LazyMotion` en el root de la app) y primitivas compartidas
  (`FadeIn`, `Stagger`, `StepTransition`, `useReducedMotionSafe`); prohibido importar `motion.*`.
- Animar únicamente `transform` y `opacity`. Nunca `transition: all` ni animar `width`/`height`/`margin`.
- Respetar siempre `prefers-reduced-motion: reduce`; en páginas públicas SSR ningún bloque debe
  arrancar invisible sin JS.
