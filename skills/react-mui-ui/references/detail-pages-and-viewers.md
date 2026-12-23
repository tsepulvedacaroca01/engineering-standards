# Páginas de Detalle, Visores de Documentos y Gráficos

Patrones de arquitectura para fichas de entidad, páginas de edición tipo formulario, espacios de
colaboración, previsualización perezosa de archivos y gráficos adaptativos al modo oscuro.

---

## 1. Páginas de detalle vs páginas de edición (`form-page`)

### 1.1 Estructura de archivos y thin wrapper SSR

Usar siempre carpeta con `[uuid]/index.tsx` (sin segmentos intermedios artificiales como `detalles/`):

```text
apps/<app>/pages/<domain>/[uuid]/index.tsx   ← thin wrapper Next.js (getServerSideProps + SEO)
libs/pages/src/<domain>/[uuid]/index.tsx     ← componente real de detalle
libs/pages/src/<domain>/[uuid]/types.ts      ← FieldSelector + tipo si el componente es pesado/compartido
```

- **Thin wrapper SSR:** rechaza peticiones `HEAD` (`notFound: true`), importa dinámicamente
  `ENTITY_DETAIL_FIELDS` (desde `./types` si el componente es grande o compartido entre rutas),
  despacha `endpoint.initiate({ pk, params: { query: ENTITY_DETAIL_FIELDS } })` en el store SSR y
  devuelve `{ notFound: true }` ante cualquier error (`404`/`403`). Carga el componente real con
  `AppAsyncComponent` y `variantSkeleton: 'dashboard'` (o uno específico del dominio).
- **`FieldSelector`:** declarar siempre con `as const satisfies FieldSelector<EntityType>` y tipar el
  resultado con `PickFromSchema`. Especificar sub-campos explícitos en toda relación anidada
  (`{ customer: ['pk', 'name'] }`); incluir `'tab'` si usa `TabLayout`.

### 1.2 Componentes de layout de detalle

| Componente | Responsabilidad | Reglas clave |
|---|---|---|
| `TabLayout` | Wrapper de ficha con panel de actividad (Notas, Archivos, Discusión, Actividad) | Escritorio: split 3/4 + 1/4 al abrir actividad. Móvil: swap animado y **siempre abre en `'detail'`** (`defaultView="tabs"` aplica solo en escritorio; `isMobile` con `noSsr: true`) |
| `DetailLayout` | Contenedor de pestañas con `Paper` propio y montaje **solo de la pestaña activa** | Soporta modo controlado por URL (`activeTabId`/`onTabChange` con `nuqs`), `action` por pestaña y `contentMaxHeight` para uso en modales o filas expandibles |
| `TabWorkspace` | Espacio colaborativo estilo índice lateral de carpeta (Notas, Archivos, Discusión, Actividad) | Para fichas que ya viven dentro de un tab; envuelto en `LazyMotionMax`, cuenta totales reutilizando caché RTK Query y ajusta scroll con `TOP_BAR_HEIGHT` respetando `prefers-reduced-motion` |
| `SectionCard` | Tarjeta con título `h2`, `action` opcional a la derecha y soporte de foco por ancla | Con `useSectionFocus` + `id` + `focusable` + `highlighted` hace scroll suave, enfoca sin saltar (`tabIndex={-1}`, `preventScroll`) y resalta brevemente con `opacity` |
| `InfoRow` | Fila semántica ícono + etiqueta + valor | Separar filas con `<Divider />`; usar `'—'` como fallback cuando un dato no existe |
| `BackLink` | Enlace «Volver a …» lógico al origen real de navegación | Es un `<Link>` real (Ctrl+clic funciona); en clic simple usa `router.back()` si coincide y restaura scroll; sin origen cae a `fallbackHref`. Emparejar siempre con `usePageLabel(title, entityKind)` en cada ficha |
| `SectionErrorState` | Error acotado a una sección independiente con botón «Reintentar» | Una consulta fallida **nunca** se renderiza como «sin datos» |

**Reglas de composición en fichas:**
- Header card: `Paper elevation={0}` (`borderRadius: 3`, `borderColor: 'divider'`), código/título,
  chips de estado y metadatos de auditoría.
- Grid de secciones: `<Grid container spacing={3}>` con bloques `size={{ xs: 12, md: 6 }}`; **ocultar**
  secciones condicionales sin datos en lugar de pintar tarjetas vacías.
- Navegación anterior/siguiente desde una lista: guardar el contexto de la página origen en
  `sessionStorage` y reemplazar la entrada del historial al pulsar `‹` / `›` para que `BackLink` siga
  volviendo a la lista con sus filtros.

### 1.3 Persistencia en URL de pestañas y sub-pestañas (`nuqs`)

Para que recargar la página (F5) o compartir un enlace conserve exactamente la vista visual:

- **Obligatorio en toda pestaña navegable:** todo `<Tabs>`, `DetailLayout`, sub-pestaña de tarjeta
  (p. ej. origen de auditoría, modo de guía, sección de configuración) y conmutador de vista
  (`Detalle` / `Agrupado`) debe sincronizar su valor en query params con `nuqs` (nunca solo en
  `React.useState`).
- **Limpieza de parámetros secundarios:** al cambiar la pestaña principal, limpiar los parámetros
  pertenecientes a las demás pestañas en la misma llamada `setParams` (pasando `null` a sus claves)
  para mantener URLs limpias y compartibles.
- **Pestañas sujetas a permisos asíncronos:** mientras cargan los permisos del servidor, no
  sobrescribir el query param solicitado por la URL; pasar `value={false}` a `<Tabs>` y renderizar
  un esqueleto hasta confirmar si el usuario tiene acceso (recién entonces aplicar fallback a la
  pestaña por defecto si no tiene permiso).

### 1.4 Página de edición tipo formulario (`form-page`)

Para entidades administrativas sin panel de actividad (`tab`), **no** usar `TabLayout`:
- Layout: `Stack spacing={3}` → header propio (`BackLink variant="button"` + título `h4` + chip de
  estado + breadcrumb) → `Grid container spacing={3}` con formulario en `size={{ xs: 12, lg: 8 }}` y
  panel lateral de Resumen + botones «Guardar cambios» / «Cancelar» en `size={{ xs: 12, lg: 4 }}`.
- Thin wrapper usa `variantSkeleton: 'form-page'`.
- `HOC chain`: `withRouter → connect(selector de una sola entrada de caché) → withAPIv1Entity → withFormik`.
  Nunca suscribir el store completo; `mapPropsToValues` lee esa entrada para hidratar Formik.

---

## 2. Visores perezosos de documentos (PDF, Word, Excel, Imagen, Texto)

### 2.1 Arquitectura y aislamiento de fallos

Cada formato expone un wrapper delgado (`PDFViewer`, `DocxViewer`, `ExcelViewer`, `ImageViewer`,
`TextViewer`) y comparte primitivas de `document-viewer/`:

```tsx
// Patrón obligatorio en cada XxxViewer.tsx: ErrorBoundary POR FUERA de next/dynamic
const Impl = dynamic(() => import('./_PDFViewerImpl'), {
  ssr: false,
  loading: () => <ViewerLoadingState kind="pdf" stage="Preparando el visor…" />,
});

function PDFViewer(props: PDFViewerProps) {
  return (
    <ViewerErrorBoundary kind="pdf" resetKey={props.file} file={props.file}>
      <Impl {...props} />
    </ViewerErrorBoundary>
  );
}
```

- **Por qué `ViewerErrorBoundary` envuelve a `next/dynamic`:** atrapa tanto crashes de render/worker
  como fallos al descargar el chunk tras un deploy. Se reinicia automáticamente al cambiar `resetKey`.
- **Un error de visor nunca tumba la página ni el modal:**
  - En `react-pdf` v11+, pasar **siempre `<Document suspense={false}>`** y declarar `options` como
    **constante de módulo** (un objeto nuevo por render recarga el archivo completo).
  - Reemplazar `onPassword` por estado de error accionable («Protegido con contraseña: descárgalo»)
    en vez del `window.prompt` por defecto.
- **Tipo de archivo:** resolver con `getPreviewKind(url, name)` mirando **URL primero y nombre como
  respaldo** (en archivos importados el nombre puede omitir extensión). Mantener `getPreviewKind`
  desacoplado de los visores para no arrastrar `pdfjs`/`xlsx` al bundle de listados.

### 2.2 Estados explícitos y diagnóstico unificado

Todo visor informa cada etapa en español llano en vez de un skeleton genérico:
1. **Preparando el visor** (descarga del chunk).
2. **Descargando el archivo** (`useFileDownload`: `ReadableStream` con `AbortController`, progreso
   throttled a 100 ms, barra determinada con bytes/% si hay `Content-Length` o indeterminada). Pasados
   8 s (`SLOW_AFTER_MS`), ofrecer descarga directa.
3. **Procesando** (antes de trabajo síncrono pesado en Word/Excel, ceder con `nextPaint()` para pintar
   la etapa).
4. **Error (`ViewerErrorState`):** diagnóstico único compartido (`missing`, `forbidden`, `offline`,
   `unavailable`, `unreadable`). Ofrecer «Reintentar» **solo** si puede resolver (red/5xx), nunca en
   archivos corruptos o protegidos. Si `issue === 'missing'` (404/410), **ocultar** «Descargar archivo».

### 2.3 Rendimiento por formato y requisitos de servidor

- **PDF:** `LazyPage` con `IntersectionObserver` (margen ~1.200 px) que **desmonta** canvas lejanos
  conservando su alto real medido (`originalWidth/Height`, placeholder estático sin cientos de
  `Skeleton` animados); `disableAutoFetch: true` para carga por rangos HTTP (`Accept-Ranges: bytes`,
  `206 Partial Content`); ajuste al ancho por defecto con tope `FIT_MAX = 1.6` y búsqueda `Ctrl+F`
  sobre `getTextContent()` sin dibujar páginas.
- **Word (`docx-preview`):** `content-visibility: auto` + `contain-intrinsic-size` por hoja; búsqueda
  `Ctrl+F` no destructiva con CSS Custom Highlight API (`CSS.highlights`) donde exista soporte.
- **Excel (`xlsx`):** `sheetRows: MAX_ROWS + 1` (ej. 500 filas, 40 columnas), `dense: true`,
  `raw: false` + `dateNF`, parseo `useMemo` solo de la hoja activa y render incremental por lotes de
  100 filas con centinela `IntersectionObserver`.
- **Imagen / Texto:** zoom hasta 400 % / decodificación UTF-8 con fallback Latin-1 (tope 5.000 líneas).
- **CORS del bucket:** para carga por rangos y porcentaje real, el almacenamiento debe exponer
  `Access-Control-Expose-Headers: Accept-Ranges, Content-Range, Content-Length`.
- **Modal de previsualización:** el documento siempre va primero; en móvil (`< sm`) pantalla completa,
  título con `titleLines={2}`, barra compacta y panel lateral opcional cerrado por defecto bajo `md`.

---

## 3. Gráficos (`Highcharts`) con soporte automático de modo oscuro

Nunca importar `highcharts` directo en páginas; usar el wrapper `@components-commons/highcharts/Highcharts`
cargado perezosamente con `next/dynamic` (`ssr: false`):

1. **Clases CSS controladas por la app:** `_document.tsx` y `ColorModeProvider` colocan
   `highcharts-light` o `highcharts-dark` en `<html>` (nunca depender del `prefers-color-scheme`
   interno de Highcharts).
2. **Tipografía del tema (`applyThemeTextDefaults`):** antes de instanciar el gráfico, sincronizar
   `Highcharts.setOptions(...)` con `theme.palette.text.primary` / `text.secondary` a `12px` para ejes,
   títulos, leyendas y `noData` (evita el gris claro ilegible por defecto de Highcharts).
3. **Adaptación de colores (`adaptChartOptionsToMode`):** en modo oscuro convierte `borderColor`/`lineColor`
   blancos al color de `background.paper` y aclara cualquier serie bajo 3:1 hasta alcanzar contraste
   gráfico WCAG (`ensureContrast`).
4. **Remontado limpio al cambiar modo:** pasar `key={theme.palette.mode}` a `<HighchartsReact />` y
   configurar `lang` en español (`thousandsSep: '.'`, `decimalPoint: ','`, meses/días y textos de
   exportación).
5. **Gráficos SVG propios o mapas de calor MUI:** usar `ensureContrast(color, paper, 3)` para trazos y
   helpers de tema para celdas; en vistas imprimibles ejecutar `chart.reflow()` en `beforeprint`.
