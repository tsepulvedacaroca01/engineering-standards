# Diseño Móvil, Usabilidad (UX) y Accesibilidad (a11y) en Flutter

Guía práctica para diseñar y auditar pantallas Flutter fáciles de escanear, cómodas con una mano, accesibles (WCAG AA) y coherentes con Material 3 y hábitos móviles reales.

---

## 1. Ergonomía táctil y zonas de alcance (*Thumb Zone*)

1. **Tamaño mínimo táctil:** todo control interactivo (`IconButton`, chips accionables, filas clicables, `InkWell`) debe ofrecer al menos **48×48 dp** (Android / Material 3) y **44×44 pt** (iOS). Usar `constraints: BoxConstraints(minWidth: 48, minHeight: 48)` o `MaterialTapTargetSize.padded` en vez de achicar el área táctil a 24–32 dp.
2. **Separación entre objetivos:** mantener al menos **8 dp** entre controles táctiles adyacentes para evitar toques accidentales (especialmente en acciones destructivas como *Eliminar* junto a *Editar*).
3. **Acciones principales al alcance del pulgar:**
   - Ubicar la navegación primaria (`NavigationBar`, máx. **3–5 destinos**) y el CTA principal o FAB en el tercio inferior.
   - Dejar en el `AppBar` solo acciones secundarias (búsqueda, configuración, filtros o menú contextual) y un título claro de 1 línea.
4. **Hojas inferiores sobre diálogos pesados:** preferir `showModalBottomSheet` (`AppPickerSheet`) para selecciones rápidas de 2–8 opciones y filtros; reservar `AlertDialog` para confirmaciones críticas/destructivas o inputs muy breves.

---

## 2. Jerarquía visual, densidad y carga cognitiva

1. **Una sola acción primaria por pantalla o vista:** usar `FilledButton` solo para la acción dominante; las secundarias usan `FilledButton.tonal`, `OutlinedButton` o `TextButton`. Nunca competir con dos botones sólidos de igual peso visual lado a lado.
2. **Escaneo rápido (*Don't Make Me Think*):**
   - Cada pantalla debe responder en **< 2 segundos**: *¿dónde estoy?*, *¿qué puedo hacer ahora?* y *¿qué sigue?*.
   - Limitar cada tarjeta de lista a **3–4 puntos de datos** (título, subtítulo/metadato, estado y acción). Si requiere más contexto, abrir una pantalla de detalle o bottom sheet dedicado en lugar de inflar la tarjeta.
   - Evitar *card-in-card* anidados con sombras repetidas; usar niveles tonales de Material 3 (`surface`, `surfaceContainerLow`, `surfaceContainerHigh`) y espaciado consistente en múltiplos de `4` (`8`, `12`, `16`, `24`).
3. **Divulgación progresiva:** mostrar primero el flujo principal y esconder configuración avanzada (filtros secundarios, opciones de modo, listas extensas) en chips compactos, secciones colapsables o pantallas/hojas dedicadas.
4. **Estabilidad espacial (cero saltos visuales):** reservar altura/ancho para skeletons (`.loading()`), banners de feedback y botones con spinner interno (`SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))`) para no desplazar controles al tocar.

---

## 3. Heurísticas de usabilidad aplicadas a apps móviles

Antes de dar por terminada una pantalla nueva o un rediseño, validar estos 8 puntos:

| Heurística | Qué verificar en Flutter |
|---|---|
| **Visibilidad del estado** | Toda operación > 200 ms muestra feedback inmediato (skeleton, progreso o estado deshabilitado en el botón). Guardar/eliminar confirma con `SnackBar` claro y accionable (con `Deshacer` cuando sea reversible). |
| **Lenguaje del usuario** | Etiquetas en español cotidiano orientado a la tarea (*Guardar cambios*, *Practicar ahora*, *Reintentar*), nunca jerga interna (*Submit*, *Payload*, *Sync token*, códigos crudos). |
| **Control y salida fácil** | Todo flujo multipaso, filtro o modal permite cancelar/volver sin pérdida inesperada; en cambios sin guardar, confirmar antes de descartar. |
| **Consistencia y estándares** | Misma acción = mismo icono, misma palabra y misma posición en toda la app (ej. si el botón dice *Guardar lista*, el toast dice *Lista guardada*). |
| **Prevención de errores** | Deshabilitar envío inválido o validar inline junto al campo; pedir confirmación explícita en acciones irreversibles usando el verbo real (*Eliminar lista*, no *Aceptar*). |
| **Reconocimiento antes que recuerdo** | Mostrar valores activos en chips/resúmenes visibles y persistir filtros/preferencias recientes en vez de forzar a reconfigurar cada sesión. |
| **Estados vacíos y de error útiles** | Ninguna pantalla vacía queda en blanco: explicar qué falta y ofrecer **1 CTA directo** para resolverlo (ej. *Limpiar filtros*, *Crear primera lista*, *Reintentar*). Nunca culpar al usuario ni mostrar errores genéricos sin salida. |
| **Coherencia en controles acoplados** | Cuando una preferencia fuerza un valor en otro control (ej. `SegmentedButton`), sincronizar ambos en el `Cubit`/`Bloc` y en `didUpdateWidget()` para que no existan estados contradictorios ni toques sin efecto. |

---

## 4. Microcopy UX en español

- **Voz activa y directa:** verbo en infinitivo o imperativo claro (*Agregar elemento*, *Filtrar por estado*, *Continuar*). Evitar fórmulas vagas (*Ok*, *Enviar*, *Aceptar*, *Procesar*).
- **Errores accionables junto al campo:** indicar **qué ocurrió** y **cómo corregirlo** en ≤ 2 líneas (*"Ingresa al menos 5 elementos para guardar la lista"* en lugar de *"Entrada inválida"*).
- **Mayúscula solo inicial** en títulos, botones y chips (*Lista personalizada*, no *LISTA PERSONALIZADA* ni *Lista Personalizada*).
- **Sin relleno ni disculpas innecesarias:** ir directo a la causa y acción (*"No se pudo cargar el catálogo. Revisa tu conexión e intenta de nuevo."*).

---

## 5. Accesibilidad (a11y) como código en Flutter

1. **Contraste WCAG AA obligatorio (claro y oscuro):**
   - Texto normal: contraste **≥ 4.5:1**; texto grande (`≥ 18 sp` o `14 sp` bold) e iconos de estado: **≥ 3:1**.
   - **Nunca comunicar estado solo con color:** acompañar siempre con icono y/o etiqueta textual (ej. éxito = color + ícono check + texto).
2. **Semántica para lectores de pantalla (TalkBack / VoiceOver):**
   - Todo `IconButton` y botón de solo ícono declara `tooltip:` (genera `Semantics` automático y ayuda visual en long-press).
   - Ocultar elementos puramente decorativos con `ExcludeSemantics` o omitiendo `semanticLabel`.
   - Agrupar tarjetas compuestas con `MergeSemantics` solo cuando la tarjeta completa es una unidad atómica (evitarlo en contenedores con múltiples acciones independientes).
   - Para anuncios dinámicos (ej. resultado de validación o respuesta), preferir `Semantics(container: true, liveRegion: true, child: ...)` frente a llamadas manuales frágiles.
3. **Escalado de texto del sistema (`MediaQuery.textScalerOf`):**
   - **Prohibido** fijar `textScaler: TextScaler.noScaling` globalmente ni encerrar textos en `SizedBox(height: ...)` rígidos que se recorten al subir el tamaño de fuente del sistema (1.3× – 2.0×).
   - Usar `Flexible`/`Expanded`, `Wrap` en filas de chips/botones y probar pantallas críticas con fuente aumentada.
4. **Movimiento reducido (`MediaQuery.disableAnimationsOf`):**
   - Consultar `MediaQuery.disableAnimationsOf(context)` antes de disparar animaciones decorativas (confeti, transiciones largas, rebotes repetitivos) y ofrecer una transición instantánea o de opacidad mínima cuando esté activo.
5. **Layout adaptativo por restricciones (`LayoutBuilder` / `MediaQuery.sizeOf`):**
   - Decidir layouts por `constraints.maxWidth` (Compact `< 600`, Medium `600–839`, Expanded `≥ 840`) y nunca por `Platform.isAndroid`/`Platform.isIOS` ni bloqueando orientación sin justificación explícita.
   - En pantallas anchas, limitar el ancho máximo de lectura/formularios (`ConstrainedBox(maxWidth: 640)` o `720`) para evitar líneas de texto de extremo a extremo.

---

## 6. Checklist rápido de auditoría UX antes de entregar

- [ ] ¿El CTA principal se entiende en < 2 s y es accesible con una mano?
- [ ] ¿Todos los botones/chips/íconos tienen área táctil ≥ 48×48 dp y `tooltip`/`Semantics`?
- [ ] ¿Funciona sin overflows en ancho `360 dp`, en modo oscuro y con texto escalado a `1.3×`?
- [ ] ¿Los estados vacío, cargando y error guían al siguiente paso con lenguaje claro?
- [ ] ¿Las animaciones respetan `MediaQuery.disableAnimationsOf(context)`?
- [ ] ¿Se verificó la interacción real o mediante widget/golden tests (`alchemist` en `360x800`, `414x896`, `768x1024`)?
