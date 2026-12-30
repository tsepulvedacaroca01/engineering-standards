# Inputs Formik Memoizados y Patrón de Autoguardado

Guía de ingeniería para construir formularios de creación/edición sin degradación por tecla usando
el catálogo de inputs Formik + MUI y para implementar edición inline mediante `useAutosave`.

---

## 1. Arquitectura de inputs y rendimiento por tecla

Cada pulsación dispara ~2 renders de `<Formik>` (valor + validación) con un objeto de contexto
nuevo. Para que solo se redibuje el campo editado y no toda la pantalla:

1. **Hook `useFormikField` (y `useFormikTextField` para texto):** lee **un único campo** del
   contexto y devuelve primitivas (`currentValue`, `error`, `currentHelperText`) más callbacks
   estables (`handleChange`, `setFieldValue`, `clearStatusError`), sin clonar `values`.
2. **Elemento MUI detrás de `React.memo`:** cada input del catálogo envuelve el control MUI en
   `React.memo` y solo le pasa primitivas y handlers de `useCallback`. Los valores por defecto de
   props compuestas (`slotProps`, `renderInput`) son **constantes de módulo** (nunca `= {}` inline).
3. **Props estables desde el llamador (obligatorio):** escribir `slotProps={{ ... }}`,
   `textFieldProps={{ ... }}`, `options={[...]}` o `getOptions={(d) => ...}` inline en JSX crea una
   referencia nueva en cada render y anula el `memo`. Extraerlos a constantes de módulo o `useCallback`/`useMemo`.
4. **Secciones `memo` en formularios grandes:** dividir páginas extensas en sub-componentes `memo`
   que no reciban `values` por prop (los campos ya leen su slice del contexto).

```tsx
import TextField from '@components-commons/inputs/TextField';

const NAME_SLOT_PROPS = { htmlInput: { maxLength: 120 } } as const;

function CustomerNameField() {
  return <TextField id="name" label="Nombre" required fullWidth slotProps={NAME_SLOT_PROPS} />;
}
```

---

## 2. Reglas transversales de formularios

- **`withFormik` activo por defecto (`true`):** vincula el input vía `id` (soporta dot-notation
  como `addresses.0.city`). Usar `withFormik={false}` solo fuera de Formik (p. ej. popovers de
  filtro); el prop `error` + `helperText` funciona también con `withFormik={false}`.
- **Inputs presentacionales sin `withFormik`:** componentes simples `{ value, onChange }` (como
  `ColorPickerField`) se conectan explícitamente con `value={values.color}` y
  `onChange={(v) => setFieldValue('color', v)}`.
- **Campos obligatorios visibles antes de enviar:**
  - Pasar `required` en cada campo obligatorio según el esquema Yup (`textFieldProps={{ required: true }}`
    en constante de módulo para `Autocomplete`).
  - Colocar `<RequiredFieldsNote />` («Los campos marcados con * son obligatorios.») al inicio del
    formulario cuando exista al menos un campo obligatorio.
  - Declarar `noValidate` en todo `<form>` (incluido en `ModalForm`) para evitar globos nativos del
    navegador que tapan los mensajes de Formik.
  - Explicar el formato esperado en `helperText` antes del envío y validarlo con el mismo mensaje en Yup.
- **Foco y anuncio de errores (`FormErrorFocus`):** incluir `<FormErrorFocus />` una vez dentro del
  `<form>` (ya incluido en `ModalForm`). Al fallar validación Yup o recibir un HTTP 400 (`status.errors`),
  mueve el foco al primer `[aria-invalid="true"]` en orden visual y anuncia el conteo en una región
  `role="status"`. Nunca bloquear el pegado (`onPaste` con `preventDefault` prohibido).
- **Accesibilidad básica en inputs:** `autoComplete` semántico en datos personales (`email`, `tel`,
  `new-password`) y `"off"` en códigos/búsquedas; `spellCheck={false}` en correos, códigos e
  identificadores; `FormControlLabel` para que la etiqueta de checkboxes/radios/switches sea clicable.
- **Layout:** formularios de página completa en `Grid container spacing={3}` de 2 columnas
  (`size={{ xs: 12, md: 6 }}`) en escritorio y 1 en móvil; formularios dentro de modales siempre en
  **1 columna** (`size={{ xs: 12 }}`).
- **Cambios sin guardar:** en formularios de página con botón «Guardar», usar `useUnsavedChangesGuard`
  y deshabilitar «Guardar» sin cambios con un `Tooltip` que explique el motivo. Eliminar campos
  opcionales vacíos (ej. contraseña nueva) antes de enviar el payload.

---

## 3. Catálogo de inputs estándar

| Componente | Uso | Notas clave |
|---|---|---|
| `TextField` | Texto estándar | `slotProps={{ htmlInput: { maxLength } }}` constante |
| `TextNumberField` | Montos, cantidades, porcentajes, topes/cuotas (`react-number-format`) | Aplicar máscara numérica con separador de miles en todo campo numérico entero (`thousandSeparator: '.'`, `decimalScale: 0`, `decimalSeparator: ','`, `prefix`) en constante de módulo. Normalizar valores decimales de API (ej. `"1000000.00"` → `"1000000"`) antes de inicializar el estado |
| `TextMaskField` | Teléfonos y códigos con patrón (`react-imask`) | No usar para identificadores fiscales con dígito verificador |
| `RutField` | Identificador fiscal chileno (RUT/RUN) | Máscara en vivo `12.345.678-5` sin salto de cursor; guarda valor **canónico** `12345678-K` en Formik; soporta pegar con/sin formato, `rutSchema()` en Yup, `inputMode="text"` (tecla `K`), modo `soft` opcional |
| `UrlSearchField` | Buscador de listado ligado a URL (`nuqs`) | No usa Formik; buffer local + debounce (300 ms o adaptativo) + Enter/limpiar |
| `Autocomplete` | Select local (enums, listas cortas) | `options`, `getOptionLabel`, `isOptionEqualToValue` estables |
| `AutocompleteServerSide` | Select remoto con scroll infinito (RTK Query infinite) | Debounce 750 ms (`?search=`), `getOptions`/`getOptionLabel` y `filter` estables. Para búsquedas rápidas por código/identificador usar `<Autocomplete>` con `useDebounce(350)` + query lazy (mín. 2 caracteres, spinner de carga y `freeSolo` si aplica) |
| `Checkbox` / `MultipleCheckbox` / `Switch` / `RadioGroup` | Booleanos y selección en lista | `RadioGroup` exige `getOptionLabel` y `getOptionValue`; `MultipleCheckbox` usa filas `memo`. En selectores de permisos/alcances con «Seleccionar todos», exigir confirmación previa y colapsar por defecto explicaciones largas de opciones sensibles (ej. consumo de IA) |
| `DatePicker` / `DateTimePicker` / `TimePicker` | Fechas y horas (`@mui/x-date-pickers`) | Dentro de popovers o drawers usar **`LazyDatePicker`** (~140 KB fuera del chunk inicial) |
| `SingleDropZone` / `MultipleDropZone` | Subida de archivos | Para múltiples archivos integrados a Formik, gestionar el array con `useFormikField` + `useDropzone` en un componente `memo` sin estado interno paralelo |
| `Quill` | Editor de texto enriquecido (WYSIWYG) | Cargar con `next/dynamic` (`ssr: false`) fuera de pantallas críticas |
| `ColorPickerField` | Paleta de color + selector nativo | Presentacional `{ value, onChange }`, conectar con `setFieldValue` |

---

## 4. Patrón de autoguardado (`useAutosave`) y paneles dinámicos

- **Paneles de resultado/simulación o banners de estado:** envolver su aparición y cierre con
  `<Collapse in={open} unmountOnExit>` para evitar saltos bruscos de layout y permitir cerrarlos con
  control explícito (`onClose`). Los registros de ejemplo dentro de una simulación deben enlazar al
  detalle real en nueva pestaña (`target="_blank" rel="noopener noreferrer"`).

Al **editar un registro existente** con campos o filas independientes, usar autoguardado en lugar de
multiplicar botones «Guardar». **No usarlo** en formularios de creación ni cuando exista validación
cruzada compleja entre varios campos (ahí rige Formik + submit explícito).

### 4.1 Contrato del hook y del indicador visual

```ts
const { status, scheduleSave, flush, cancel, saveNow } = useAutosave<Payload>(
  onSave,          // (value: Payload) => Promise<boolean>
  900,             // debounceMs (default AUTOSAVE_DEBOUNCE_MS)
  2400,            // resetAfterMs: vuelve de 'saved'/'error' a 'idle'
);
```

- **`<AutosaveStatusLabel status={status} />`:** renderiza `null` en `idle`, y texto + ícono en
  `saving` («Guardando…»), `saved` («Guardado») y `error` («No se pudo guardar») dentro de una
  región accesible (`aria-live="polite"`). Colocarlo junto al título de sección o etiqueta del campo,
  **nunca** oculto dentro de un `Tooltip`.
- **No envolver los métodos internos con `useCallback` + `useEffectEvent`:** el debounce se implementa
  con `setTimeout`/`useRef` puros para respetar las reglas del React Compiler / `eslint-plugin-react-hooks`.
- **Seguridad al desmontar:** el cleanup del efecto dispara `onSave` si quedaba un valor pendiente en
  el timer (al navegar o colapsar una sección sin `blur`, no se pierde lo tecleado).

### 4.2 Disparador según tipo de control

| Tipo de control | Estrategia |
|---|---|
| Texto libre / `textarea` / numérico | `scheduleSave(payload)` en `onChange` + `flush()` en `onBlur` (no agendar valores inválidos) |
| Select / `Autocomplete` / `Checkbox` / `Switch` | `saveNow(payload)` inmediato en `onChange`, sin debounce; si el servidor rechaza, revertir el valor y mostrar el error |
| Fila de tabla inline («Editar» → «Listo») | Botón «Listo» llama `flush()` y colapsa la fila; `onEditSave` devuelve `Promise<boolean>` |
| Celda independiente en tabla | Un sub-componente por celda que hace `PATCH` únicamente de su campo |

### 4.3 Construir el payload sin leer estado atrasado (`buildFields`)

Cuando el endpoint espera varios campos juntos en un mismo `PATCH`, construir el payload mezclando el
estado actual con un override del valor recién tecleado:

```tsx
const buildPayload = (overrides: Partial<{ quantity: string; price: string }>) => ({
  quantity: Number.parseInt(overrides.quantity ?? quantity, 10) || 1,
  price: Number.parseFloat(overrides.price ?? price) || 0,
});

// En onChange:
setQuantity(nextValue);
scheduleSave(buildPayload({ quantity: nextValue }));
```

### 4.4 Evitar pisar la escritura con el refetch propio (`useEffectEvent`)

Cuando un campo mantiene `useState` local y un `useEffect` resincroniza desde props del servidor
(RTK Query tras invalidar el tag del registro), existen dos bugs clásicos:
1. El refetch del propio `PATCH` trae un valor más viejo que lo que el usuario siguió escribiendo y
   borra caracteres.
2. Si se agrega `status` a las dependencias del `useEffect`, la transición `saving → saved` ocurre
   **antes** de que llegue el refetch y provoca un parpadeo al valor anterior.

**Solución obligatoria:** leer `status` fresco dentro de `React.useEffectEvent` sin incluirlo en el
array de dependencias:

```tsx
const applyServerSync = React.useEffectEvent((nextServerValue: string) => {
  if (status === 'saving') return;
  setLocalValue(nextServerValue);
});

React.useEffect(() => {
  const timerId = setTimeout(() => applyServerSync(serverValue), 0);
  return () => clearTimeout(timerId);
}, [entityVersion, serverValue]); // status NO va en dependencias
```

- Si un componente tiene **múltiples campos con `useAutosave` independientes**, declarar un efecto de
  resync por campo, cada uno gateado por su propio `status`.
- **Trampas adicionales en pantallas con varios grupos autoguardados:**
  - Usar `isLoading` (nunca `isFetching`) para el esqueleto inicial; con `isFetching`, cada `PATCH`
    desmontaría el formulario.
  - Serializar peticiones en vuelo (cola de promesas) cuando un cambio rápido puede cruzar dos `PATCH`.
  - Al cambiar de pestaña dentro de la pantalla, llamar `flush()` antes del cambio y etiquetar el
    trabajo con el `pk` de la entidad origen.
  - En editores `contentEditable` no controlados, usar patrón *seed-once* + registro de flush en el
    store (los `pointerdown` desmontan antes de disparar `blur`).
