# Formularios: Formik, Yup y Mapeo de Errores DRF

Convenciones para construir formularios predecibles, accesibles y rápidos con `withFormik`, validación con Yup, limpieza de valores vacíos, foco automático de errores y mapeo de respuestas `400` de Django REST Framework.

---

## 1. Regla base: `withFormik` HOC y orden obligatorio

En formularios de creación/edición gestionados con Formik se usa **`withFormik` como HOC** (no `useFormik` ni Zod). Para edición directa de registros existentes donde aplica autoguardado sin botón «Guardar», usar el patrón `useAutosave` (ver skill `react-mui-ui`).

### Orden del chain de HOCs (obligatorio)

```tsx
export default withRouter(                 // 1. Más externo: entrega router a todo el chain
  withModalActions(                        // 2. Acciones de overlays (sin estado)
    withOrderEntry(                        // 3. (Solo edición) Selector acotado de la caché para mapPropsToValues
      withAPIv1Order(                      // 4. Acciones RTK Query (connect(null, ...))
        withFormik<Props, OrderUpdateType>({
          enableReinitialize: true,
          validationSchema: orderSchema,
          mapPropsToValues: ({ order }) => ({
            name: order?.name ?? '',
            code: order?.code ?? '',
            customer: order?.customer?.pk ?? '',
            notes: order?.notes ?? '',
          }),
          handleSubmit: async (values, actions) => { /* ... */ },
        })(OrderFormPage),                 // 5. Componente más interno
      ),
    ),
  ),
);
```

- **Selector reactivo acotado en edición:**
  ```tsx
  const withOrderEntry = connect(
    (state: RootState, { router: { query: { uuid } } }: { router: NextRouter }) => ({
      order: v1OrderEndpoints.getOrder.select({ pk: uuid as string })(state).data,
    }),
  );
  ```
- **Destructuring inline:** tanto el componente como `mapPropsToValues` y `handleSubmit` destructuran `{ router: { push, query: { uuid } } }` en su firma.

---

## 2. Esquemas de validación con Yup

- Toda regla de negocio de entrada del cliente vive en `validationSchema` (Yup), con mensajes claros en **español** que indiquen qué corregir y el formato esperado.
- Definir el esquema como constante de módulo (o fábrica pura si depende de props), nunca recrear `yup.object(...)` sin necesidad en cada render.
- Si el backend valida un formato concreto (ej. `SlugField`, longitud máxima, rango numérico), replicar exactamente la misma regex y poner la explicación en el `helperText` del campo **antes** de que el usuario envíe.

```typescript
import * as yup from 'yup';

export const ORDER_FORM_SCHEMA = yup.object({
  name: yup
    .string()
    .trim()
    .max(150, 'Máximo 150 caracteres.')
    .required('Ingresa el nombre de la orden.'),
  slug: yup
    .string()
    .trim()
    .matches(/^[-a-zA-Z0-9_]+$/, 'Usa solo letras sin tilde, números, - o _, sin espacios.')
    .required('Ingresa la clave.'),
  customer: yup.string().required('Selecciona un cliente.'),
  email: yup
    .string()
    .trim()
    .email('Ingresa un correo electrónico válido.')
    .nullable(),
  amount: yup
    .number()
    .typeError('Ingresa un monto numérico.')
    .min(0, 'El monto no puede ser negativo.')
    .nullable(),
  has_discount: yup.boolean(),
  discount_percent: yup.number().when('has_discount', {
    is: true,
    then: (schema) =>
      schema.min(1, 'Mínimo 1 %.').max(100, 'Máximo 100 %.').required('Ingresa el porcentaje de descuento.'),
    otherwise: (schema) => schema.nullable(),
  }),
});
```

---

## 3. Inputs conectados, props estables y `cleanDeepEmptyValues`

### Integración con `@components-commons/inputs/*`

- Todos los inputs atómicos (`TextField`, `TextNumberField`, `TextMaskField`, `Autocomplete`, `Checkbox`, `Switch`, `DatePicker`, etc.) activan `withFormik={true}` por defecto y se enlazan automáticamente por `id` (soporta paths anidados como `items.0.quantity`).
- Fuera de Formik (filtros, buscadores independientes), pasar explícitamente `withFormik={false}` + `value`/`onChange`.
- **Rendimiento por tecla:** los inputs envuelven su control MUI en `React.memo` y leen solo su campo vía `useFormikField`. Para no anular el `memo`:
  1. **Nunca pasar props nuevas en línea** (`textFieldProps={{ required: true }}`, `options={[...]}`, `getOptionLabel={(o) => o.name}`). Subirlas a constantes de módulo o `useCallback`/`useMemo`.
  2. **No leer el objeto `formik` completo** en render; partir formularios grandes en secciones `React.memo` que no reciban `values` ni `errors` completos.

### Sanitización del payload (`cleanDeepEmptyValues`)

Los formularios inicializan campos opcionales como `''` (evita warnings de inputs controlados/no controlados en React), pero DRF rechaza `""` en campos `DateField`, `DecimalField`, `URLField`, `UUIDField` o FKs nulables.

Antes de enviar a `POST`/`PATCH`, normalizar el payload con una función pura en `@utils/formik/cleanDeepEmptyValues` (con su `.spec.ts`):

```typescript
/**
 * Convierte strings vacíos o solo espacios en `null` (o los omite si se configura)
 * de forma recursiva, preservando instancias `File`, `Blob` y `Date`.
 */
export function cleanDeepEmptyValues<T>(value: T): T {
  if (value instanceof File || value instanceof Blob || value instanceof Date) return value;

  if (typeof value === 'string') {
    const trimmed = value.trim();
    return (trimmed === '' ? null : trimmed) as T;
  }

  if (Array.isArray(value)) {
    return value.map((item) => cleanDeepEmptyValues(item)) as T;
  }

  if (value !== null && typeof value === 'object') {
    const cleaned: Record<string, unknown> = {};
    for (const [key, val] of Object.entries(value)) {
      cleaned[key] = cleanDeepEmptyValues(val);
    }
    return cleaned as T;
  }

  return value;
}
```

> Evaluar campo por campo si un `CharField(blank=True, null=False)` en Django espera `""` en lugar de `null`: en ese caso preservar `""` explícitamente o pasar `emptyStringAsNull: false` para esos campos.

---

## 4. Accesibilidad obligatoria: `noValidate`, `RequiredFieldsNote` y `FormErrorFocus`

Todo formulario con campos obligatorios sigue cuatro reglas verificables en E2E:

1. **`<Box component="form" onSubmit={handleSubmit} noValidate>`:** `noValidate` es obligatorio en cuanto hay campos `required`; sin él, el navegador muestra globos nativos inconsistentes y bloquea la validación de Formik/Yup. (`ModalForm` ya lo incluye).
2. **`required` en cada campo obligatorio:** marca visualmente el asterisco de MUI (oculto al lector) y expone `aria-required`/`required` en el `<input>`. En `Autocomplete`, pasar una constante de módulo `const REQUIRED_TEXT_FIELD_PROPS = { required: true };`. Los opcionales nunca se marcan.
3. **`<RequiredFieldsNote />` arriba del formulario:** texto discreto `Los campos marcados con * son obligatorios.` (omitir solo si el formulario no tiene ningún campo obligatorio).
4. **`<FormErrorFocus />` como primer hijo del `<form>`:**
   - Al fallar Yup o al recibir errores de servidor en `status.errors`, espera a que cierre cualquier `SweetAlert` abierto (polling corto sobre `.swal2-container`), busca el primer campo inválido en orden visual (`input[aria-invalid="true"], textarea[aria-invalid="true"], [role="combobox"][aria-invalid="true"]`), lo enfoca (`preventScroll: true`), lo centra con `scrollIntoView` (respetando `prefers-reduced-motion`) y anuncia el conteo y nombre del primer campo en una región `role="status" aria-live="polite"`.
   - Solo reacciona cuando **llegan** errores nuevos; al escribir en un campo se limpia su error de servidor (`clearStatusError`) sin mover el foco.

```tsx
const REQUIRED_INPUT_PROPS = { required: true };

function CreateOrderPage({ handleSubmit, isSubmitting }: Props & FormikProps<OrderCreateType>) {
  return (
    <Box component="form" onSubmit={handleSubmit} noValidate>
      <FormErrorFocus />
      <Stack spacing={2.5}>
        <RequiredFieldsNote />
        <TextField id="name" label="Nombre de la orden" required fullWidth />
        <Autocomplete
          id="customer"
          label="Cliente"
          options={CUSTOMER_OPTIONS}
          textFieldProps={REQUIRED_INPUT_PROPS}
        />
        <Button type="submit" variant="contained" disabled={isSubmitting}>
          Crear orden
        </Button>
      </Stack>
    </Box>
  );
}
```

---

## 5. Mapeo de errores `400` de DRF en `handleSubmit`

DRF devuelve errores de validación en formatos específicos:
- Por campo plano: `{ "email": ["Ya existe un usuario con este correo."] }`
- Anidados / listas: `{ "items": [{ "quantity": ["Debe ser mayor a 0."] }] }`
- Globales del formulario: `{ "non_field_errors": ["..."] }` o `{ "__all__": ["..."] }`
- Error general con detalle: `{ "detail": "No se puede modificar una orden cerrada." }`

### Flujo estándar de `handleSubmit`

```tsx
handleSubmit: async (
  values,
  { setStatus, setSubmitting, props: { createOrder, router: { push } } },
) => {
  try {
    const payload = cleanDeepEmptyValues(values);
    const response = await createOrder(payload);

    if ('data' in response && response.data !== undefined) {
      SweetSuccessToast.fire({ title: 'Orden creada correctamente' });
      push(`/orders/${response.data.pk}`);
      return;
    }

    const { error } = response;

    if (!isFetchBaseQueryError(error)) {
      SweetAlert.fire({
        icon: 'error',
        title: 'No se pudo guardar',
        text: getMutationErrorMessage(error),
      });
      return;
    }

    if (error.status === 400 && error.data && typeof error.data === 'object') {
      // 1. Errores por campo → status.errors (los inputs con useFormikField los muestran bajo cada campo)
      setStatus({ errors: error.data });

      // 2. Si además hay error global (__all__ / non_field_errors / detail), mostrar aviso visible
      const globalMsg = error.data.__all__ ?? error.data.non_field_errors ?? error.data.detail;
      if (globalMsg) {
        const text = Array.isArray(globalMsg) ? globalMsg.join(' ') : String(globalMsg);
        SweetAlert.fire({ icon: 'error', title: 'Revisa los datos', text });
      }
      return;
    }

    SweetAlert.fire({
      icon: 'error',
      title: 'No se pudo completar la acción',
      text: getMutationErrorMessage(error),
    });
  } finally {
    setSubmitting(false);
  }
}
```

### Reglas del manejo de errores en formularios

1. **Usar `setStatus({ errors: error.data })` (no solo `setErrors`):** `setErrors` se sobrescribe en la siguiente validación de Yup; `status.errors` sobrevive hasta que el usuario edita ese campo concreto (`clearStatusError` en `useFormikField`).
2. **Conservar siempre lo escrito por el usuario:** jamás resetear el formulario ante un `400` o `500`.
3. **Siempre `finally { setSubmitting(false) }`:** evitar botones bloqueados permanentemente si la promesa rechaza o si ocurre una excepción inesperada.
4. **No usar `SweetAlert` con texto técnico crudo:** pasar siempre por `getMutationErrorMessage` / `getErrorDetail`.
