# Modales, Confirmaciones y Drawers

Sistema unificado de overlays apilables basado en Redux para modales (`Dialog`) y paneles laterales
(`Drawer`), con manejo de cambios sin guardar, confirmaciones destructivas y carga diferida.

---

## 1. Arquitectura de pila LIFO en Redux

Modales y drawers operan en slices independientes (`modal` y `drawer`) con el mismo ciclo de vida
LIFO y montaje perezoso en un portal global (`GlobalOverlays`, cargado con `next/dynamic`, `ssr: false`
solo cuando `orderComponents.length > 0`):

```text
openModal(<EntityModal pk="123" />)
  └─ Redux: components[id] = { Component, open: true }
       └─ ModalPortal renderiza el componente
            └─ ModalTemplate lee open del store → MUI Dialog abre
                 └─ closeModal() → components[id].open = false
                      └─ Animación de salida → slotProps.transition.onExited → deleteModal()
```

- **Apilables:** abrir un modal desde dentro de otro lo apila encima; `closeModal()` cierra solo el
  último sin perder scroll ni estado del inferior.
- **Modales encadenados (creación → confirmación / exhibición de secreto único):** evitar el destello
  del modal anterior al cerrar; reemplazarlo atómicamente en Redux o transicionar dentro del mismo
  flujo en lugar de apilar ambos y desmontar el anterior visible por detrás.
- **Salir de la pila:** si un modal abre un panel global fuera de la pila, usar `closeAllModal()`.
- **Todo `<Link>` dentro de un modal debe cerrarlo al navegar** (los modales viven en Redux, no en el
  árbol de la ruta): cerrar en `onClick` solo si no es clic modificado (`!opensInNewTab(e)`), para que
  Ctrl/Cmd+clic abra en pestaña nueva sin cerrar el modal actual.
- **Ubicación obligatoria:** todos los modales y drawers genéricos viven en
  `libs/components/components/src/{modal,drawer}/<domain>/` (nunca dentro de `pages/`).
- **HOC exterior:** exportar siempre con `withModalActions(...)` o `withDrawerActions(...)` como
  wrapper externo; el llamador pasa solo props de dominio como JSX (`openModal(<EditItemModal pk={id} />)`).

---

## 2. Piezas estándar de un Modal

### 2.1 `ModalTemplate`

Wrapper obligatorio de todo modal (`@redux/reducers/modal/components/ModalTemplate`):

| Prop | Default | Función |
|---|---|---|
| `dialogProps` | `{ maxWidth: 'lg', fullWidth: true }` | Props de MUI `Dialog`. Bajo `sm`, todo modal salvo `maxWidth: 'xs'` pasa a `fullScreen` automáticamente: **nunca pasar `fullScreen: false`** (pasar `fullScreen: isFullscreen \|\| undefined`) |
| `isLoading` | `false` | Muestra `DialogSkeleton` (`form` para `xs`/`sm`, `detail` para `md`/`lg`) con la geometría del header para evitar saltos |
| `isDirty` | `false` | Activa guarda de cambios sin guardar (`useGuardedClose`) |
| `onClose` | `closeModal` | Callback al cerrar. Para impedir cierre durante un proceso crítico, pasar `dialogProps={{ onClose: undefined }}` |

`ModalTemplate` configura `disableEnforceFocus` para que notificaciones o alertas emergentes sobre el
diálogo puedan recibir foco sin conflicto.

**Tamaños estándar (siempre con `fullWidth: true`):**
- `'xs'`: `ConfirmModal`, confirmaciones cortas, selección simple tipo tarjeta (único que no pasa a
  pantalla completa en móvil).
- `'sm'`: formularios simples (1–3 campos, 1 columna).
- `'md'`: formularios medianos o modales resumen con listas acotadas.
- `'lg'`: detalles complejos, paneles laterales, tablas embebidas (`size="small"`, `stickyHeader`).

### 2.2 `ModalHeader` y `ModalFooter`

Nunca armar headers o footers con `DialogTitle`/`DialogActions`/`Avatar` manuales. **Todo modal lleva
ambos componentes** (incluso los de solo lectura, al menos con botón «Cerrar»).

- **`ModalHeader`:**
  - `icon`: ícono en caja cuadrada redondeada 36×36 (nunca `Avatar` circular).
  - `tone`: `'neutral' | 'danger' | 'warning' | 'success'` (deriva del tema, sin hex). Reservar
    `accentColor` solo para un color de dominio excepcional (tipo de archivo).
  - `title`, `titleLines` (corta títulos dinámicos largos con `ClampedText`, p. ej. `2` en móvil),
    `subtitle`, `chips` (pasados sueltos en fragmento, el header maneja el gap), `actions` (botones
    de ícono con `Tooltip` y `aria-label`), `gradient` (`true` solo en detalle/solo lectura; `false`
    en formularios), `children` (tabs o controles de búsqueda bajo el título).
  - Ya incluye su propio `<Divider />` inferior; no duplicarlo.
- **`ModalFooter`:**
  - Solo lectura: `<ModalFooter onClose={closeModal} />` (botón «Cerrar»).
  - Formulario: `submitsForm` (`type="submit"` nativo del `<ModalForm>`), `submitLabel` (verbo +
    objeto, nunca «Aceptar»), `isSubmitting`.
  - Navegación a ficha completa: `submitHref="/orders/123"` + `closeLabel="Cerrar"` (se renderiza como
    `<Link>` con soporte Ctrl+clic y cierra al navegar).
  - Acción puntual sin `<form>`: `onSubmit={handleRetry}`.
  - Transparencia: `summary` a la izquierda explicando consecuencias o conteos («Se notificará a 3
    usuarios»); `submitDisabled` + `submitTooltip` cuando esté bloqueado.

### 2.3 `ModalForm`, `ModalFormError` y `useGuardedClose` (`isDirty`)

```tsx
<ModalTemplate isDirty={dirty} dialogProps={{ maxWidth: 'sm', fullWidth: true }}>
  <ModalHeader icon={<LabelIcon fontSize="small" />} title="Nueva etiqueta" onClose={closeModal} />
  <ModalForm onSubmit={handleSubmit}>
    <DialogContent sx={{ pt: 2.5, pb: 1.5 }}>
      <ModalFormError />
      <Grid container spacing={3} sx={{ pt: 0.5 }}>
        <Grid size={{ xs: 12 }}>
          <TextField id="name" label="Nombre" required fullWidth />
        </Grid>
      </Grid>
    </DialogContent>
    <ModalFooter
      onClose={closeModal}
      submitsForm
      submitLabel="Crear etiqueta"
      isSubmitting={isSubmitting}
    />
  </ModalForm>
</ModalTemplate>
```

- `ModalForm` envuelve cuerpo + footer en `<form noValidate>` e incluye `FormErrorFocus` (foco al
  primer `[aria-invalid="true"]` y anuncio accesible al fallar envío). Enter envía de forma nativa.
- `ModalFormError` pinta arriba errores globales (`__all__`, 403, 500); los errores de campo 400 se
  pintan bajo cada input vía `setStatus({ errors })`.
- **Layout en modal:** **siempre 1 columna** (`Grid size={{ xs: 12 }}`); nunca 2 columnas en un modal.
- **Guarda `isDirty` (`useGuardedClose`):** cuando `isDirty === true`, el clic en backdrop y `Escape`
  se bloquean; pulsar `✕` o «Cancelar» abre un `Popover` anclado «¿Descartar los cambios? — Seguir
  editando / Descartar» (popover y no segundo modal, porque `closeModal()` opera sobre el tope de la
  pila). Un guardado exitoso cierra directo con `closeModal()`.
- **Trampa en modales de edición:** hidratar Formik desde datos asíncronos usando
  **`resetForm({ values })`**, nunca `setValues`: `setValues` deja `initialValues` vacío y marca
  `dirty = true` al abrir (disparando falsos positivos de la guarda).

---

## 3. Patrones de edición optimizada, resumen y confirmaciones

### 3.1 Modal de edición sin GET redundante

1. Aceptar `entity?` opcional (fila ya disponible en la tabla) + `pk?`. Ejecutar la query solo si
   falta la entidad (`skip: !pk || Boolean(entityProp)`).
2. Poblar el formulario en `useEffect` con `resetForm({ values })` (solo campos editables).
3. En `handleSubmit` (fuera del árbol React, sin hooks), resolver el registro desde caché con
   `endpoint.select({ pk, params })(getStoreState())` — **nunca** conectar todo el store Redux con
   `connect((state) => ({ currentStore: state }))`.
4. Enviar con helper unificado `submitModalMutation({ run, setStatus, successTitle, onSuccess: closeModal })`:
   sin preguntar «¿Guardar?» en ediciones normales, sin `SweetAlert` apilado sobre el diálogo.

### 3.2 Confirmaciones destructivas (`ConfirmModal`) vs acciones reversibles

- **Irreversible** (eliminar, envío externo): usar `useConfirmModal()` + `toConfirmResult(successTitle)`:
  ```tsx
  const confirm = useConfirmModal();

  confirm({
    tone: 'danger',
    title: 'Eliminar categoría',
    description: (
      <>
        La categoría <strong>{row.name}</strong> se eliminará de forma permanente. Esta acción no se
        puede deshacer.
      </>
    ),
    confirmLabel: 'Eliminar categoría',
    onConfirm: () => deleteCategory(row.pk).then(toConfirmResult('Categoría eliminada')),
  });
  ```
  - `description` es siempre un `ReactNode` (React escapa nombres de usuario; nunca HTML crudo).
  - Mientras `onConfirm` corre, bloquea backdrop, `Escape`, `✕` y «Cancelar». Si falla (`{ error }`),
    el diálogo permanece abierto mostrando el error inline para reintentar.
  - Para acciones de muy alto impacto, exigir `typeToConfirm: row.name`.
- **Reversible** (activar/desactivar, archivar, favorito): aplicar al instante sin confirmación usando
  `applyReversibleAction({ run, successTitle, undo })` que muestra toast con botón «Deshacer» (5 s).
- **`SweetAlert` (fachada perezosa):** prohibido con `showCancelButton` para confirmar. Se reserva
  únicamente para toasts (`SweetSuccessToast`, `SweetErrorToast`), errores bloqueantes fuera de modal
  (`SweetAlertError400`/`500`) y loaders multi-paso. Nunca importar `sweetalert2` directo en el bundle
  inicial.

### 3.3 Modal resumen de entidad con página de detalle

Cuando una entidad ya tiene ficha propia y necesita vista rápida desde un listado:
- Reutilizar el mismo `DetailLayout` con un subconjunto recortado de pestañas (p. ej. 2 tabs) y listas
  planas reducidas (`page_size: 5`, sin buscador, filtros ni paginación).
- Compartir el bloque de métricas vía flag (p. ej. `hideIdentity` porque `ModalHeader` muestra la
  identidad) y cerrar con `<ModalFooter closeLabel="Cerrar" submitHref="/items/123" submitLabel="Ver ficha completa" />`.
- Si el modal embebe una `AdvancedTable` o timeline paginado, usar `isQueryNavigating(isFetching, currentData)`
  con estado local `page`/`rowsPerPage` (un modal no posee URL propia).

---

## 4. Sistema de Drawers (`DrawerTemplate`)

Replica la arquitectura LIFO de modales en un slice separado: `openDrawer(<OrderActivityDrawer pk={id} />, 'right')`
(`side`: `'left' | 'right'`, default `'right'`).

```tsx
function OrderDrawer({ pk, drawerActions: { closeDrawer } }: OrderDrawerProps) {
  return (
    <DrawerTemplate isLoading={isLoading}>
      <ModalHeader icon={<ReceiptIcon fontSize="small" />} title="Detalle de orden" onClose={closeDrawer} gradient />
      <Box sx={{ flex: 1, overflowY: 'auto', overflowX: 'hidden', overscrollBehavior: 'contain', p: 2.5 }}>
        {/* Contenido scrollable independiente */}
      </Box>
      <ModalFooter onClose={closeDrawer} />
    </DrawerTemplate>
  );
}

export default withDrawerActions(OrderDrawer);
```

- **Reutilizar `ModalHeader` y `ModalFooter`:** no crear variantes duplicadas `DrawerHeader`/`DrawerFooter`.
- **Body con `Box` (`flex: 1, overflowY: 'auto'`), nunca `DialogContent`:** un `Drawer` ocupa toda la
  altura del viewport y necesita que el cuerpo crezca para fijar el footer al borde inferior.
- **Ancho por defecto:** `{ xs: '100vw', sm: 400, md: 480 }`. Para formularios extensos o listas
  complejas, ajustar con `drawerProps={{ slotProps: { paper: { sx: { width: { md: 720 } } } } }}`.
- **Drawers singleton de layout:** reservar estado dedicado fuera de la pila solo para paneles únicos
  globales de la app (ej. carrito o centro de tareas); todo drawer por entidad usa `openDrawer`.

---

## 5. Guarda automática (`pnpm run check:modals`)

Falla si detecta:
1. `<ModalTemplate>` fuera de `src/modal/` o sin `<ModalHeader>` / `<ModalFooter>`.
2. `<DialogTitle>`, `<DialogActions>` o `<Avatar>` usados a mano dentro de un modal.
3. Un `Dialog` de MUI suelto fuera de un allowlist explícito y justificado.
4. Cualquier `SweetAlert` con `showCancelButton`.
5. Un modal con `withFormik` que no envuelve cuerpo + footer en `<ModalForm>` + `submitsForm`.
6. Props deprecadas de color manual (`iconColor`/`iconBgColor`) en vez de `tone`.
