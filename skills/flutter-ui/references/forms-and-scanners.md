# Formularios (`flutter_form_builder`) y Escáneres (Cámara + Hardware IME)

Estándares de captura de datos mediante formularios validados y escaneo de códigos QR/barras tanto por cámara como por lectores físicos integrados.

---

## 1. Formularios con `flutter_form_builder`

Usar `flutter_form_builder`, `form_builder_extra_fields` y `form_builder_validators`.

### Invariantes de estructura y submit

- Usar siempre `GlobalKey<FormBuilderState>()` (nunca `GlobalKey<FormState>()`).
- Validar y guardar valores en un paso con `_formKey.currentState?.saveAndValidate() ?? false`.
- Leer valores solo después de validar vía `_formKey.currentState!.value['field_name']`.
- Extraer el envío a un método `_submit()`, nunca inline en `onPressed`.
- Deshabilitar todos los campos (`enabled: !isPending`) y el botón de envío (`onPressed: isPending ? null : _submit`) mientras la mutación esté en `pending`.
- Todos los `errorText` de validadores van en **español** usando `FormBuilderValidators.compose([...])`.

### Layout adaptativo para formularios

Envolver en `LayoutBuilder` + `SingleChildScrollView` + `ConstrainedBox` para evitar estiramiento en tablets y evitar overflows al abrir el teclado en teléfonos pequeños:

```dart
LayoutBuilder(
  builder: (context, constraints) {
    final isLargeScreen = constraints.maxWidth > 600;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420), // 420 auth/simples, 600 multi-sección
          child: isLargeScreen
              ? Card(
                  elevation: 4,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  child: Padding(
                    padding: const EdgeInsets.all(40),
                    child: _buildForm(isPending: isPending),
                  ),
                )
              : _buildForm(isPending: isPending),
        ),
      ),
    );
  },
)
```

- Para campos de contraseña: toggle `_obscurePassword` con `suffixIcon`, `textInputAction: TextInputAction.done` y `onSubmitted: (_) => _submit()`.
- Para formularios de edición: usar `initialValue` en `FormBuilder` o por campo.

---

## 2. Escaneo con cámara — `QrScannerPage` (`mobile_scanner`)

`QrScannerPage` es el único widget de escaneo por cámara de la aplicación:

- **Sin `formats:` restrictivo:** `MobileScannerController()` sin `formats:` detecta simultáneamente códigos **QR y simbologías 1D** (EAN-13, UPC-A, Code128, etc.). No crear un segundo widget de cámara solo para códigos de barra.
- **Contrato de navegación:** retorna el `rawValue` como `String?` mediante `Navigator.pop`:
  ```dart
  final code = await Navigator.of(context).push<String>(
    QrScannerPage.pageRoute(title: 'Escanear código'),
  );
  ```
- **Tres estrategias según el caso de uso del caller:**
  1. **Match en memoria:** cuando el universo de códigos válidos ya está cargado en el estado local (p. ej. ítems de una orden de picking) → resolución síncrona sin llamada HTTP.
  2. **Búsqueda en catálogo API:** cuando el código puede ser cualquier producto del inventario → disparar `GetProducts(queryParameters: {'search': code, ...})` y esperar resultado en el stream.
  3. **Asignación directa:** cuando la pantalla busca asociar el código leído a un registro → volcar el string directo al campo editable.

---

## 3. Lector físico enterprise — `HardwareBarcodeScannerListener`

Muchos dispositivos rugged/enterprise con lector integrado (o modo *keyboard wedge*) **no emiten `KeyEvent`s reales**: inyectan el código escaneado directamente en el **canal IME** del `TextField` enfocado (igual que un teclado/autocompletado).

### Arquitectura obligatoria del listener

Para capturar lecturas sin mostrar el teclado virtual ni causar saltos de scroll, `HardwareBarcodeScannerListener` implementa 4 reglas aprendidas de bugs reales en dispositivos:

1. **Vivir en un `OverlayEntry` (`rootOverlay: true`), nunca inline en el árbol de widgets:**
   - Un `TextField` invisible dentro de un `SingleChildScrollView` dispara `Scrollable.ensureVisible()` cada vez que recupera el foco, haciendo saltar la pantalla hacia arriba. Fuera del árbol scrollable (en `OverlayEntry` posicionado fuera de pantalla y envuelto en `Material(type: MaterialType.transparency)` + `Opacity(opacity: 0)`), no provoca scroll.
2. **`keyboardType: TextInputType.text` (default), NO `TextInputType.none`:**
   - Con `TextInputType.none`, Android no inicializa bien la conexión IME al abrir la pantalla y el primer escaneo se pierde en silencio hasta que el usuario toca otro input real.
3. **Ocultar teclado diferido con `addPostFrameCallback`:**
   - Al ganar foco el listener, invocar `SystemChannels.textInput.invokeMethod<void>('TextInput.hide')` **dentro** de `WidgetsBinding.instance.addPostFrameCallback` (si se llama síncrono en el focus listener, `EditableText` solicita mostrar el teclado después en el mismo frame y lo pisa).
4. **`Timer` inicial de foco (400 ms):**
   - Al abrir una pantalla con `SharedAxisTransition`, `autofocus: true` falla si corre antes de que termine la transición. Re-solicitar el foco tras ~400 ms mediante un `Timer` cancelable en `dispose()`.

### Regla crítica para cualquier pantalla que use `HardwareBarcodeScannerListener`

**Todo widget o interacción que robe el foco** dentro de esa pantalla (otro `TextField`, un `DropdownButtonFormField`, un diálogo modal `showDialog`, o regresar de `QrScannerPage`) **debe devolver el foco explícitamente al listener al finalizar**:

```dart
final _scannerKey = GlobalKey<HardwareBarcodeScannerListenerState>();

// Tras cerrar un diálogo, dropdown, cámara o terminar de editar notas:
_scannerKey.currentState?.requestFocus();
```

Sin esta llamada explícita, el siguiente escaneo con el gatillo físico se pierde en silencio o se escribe dentro del último campo tocado.
