# Protocolo de Revisión UX, Control de Acceso (RBAC) y Tours Guiados

Procedimiento obligatorio de verificación UX/UI en navegador real, reglas de lenguaje y accesibilidad,
control de acceso declarativo y sincronización JWT, y sistema de recorridos guiados con `react-joyride`.

---

## 1. Protocolo obligatorio de revisión UX (`ux-review`)

Se aplica a **todo cambio visible o interactivo** en tres momentos: **antes de construir** (diseñar
los 5 estados y leer la referencia correspondiente), **mientras se construye** (reglas de teclado,
accesibilidad, modo oscuro, móvil y lenguaje) y **antes de dar por terminado** (auditoría de diff +
navegador real + guardas).

### 1.1 Los cinco estados obligatorios de cualquier vista

Diseñarlos desde el inicio, nunca al final:
1. **Cargando:** esqueleto con alto reservado (CLS ≤ 0,1); en refetch, contenido atenuado (nunca
   volver a esqueleto). Overlays cerrados no se montan.
2. **Vacío:** dos mensajes distintos — *sin datos reales* (invita a crear o explica el origen) vs
   *sin resultados por filtros activos* (incluye botón «Limpiar filtros»).
3. **Error:** explica qué ocurrió y ofrece salida («Reintentar» / acción correctiva); el mensaje del
   servidor manda; nunca JSON crudo ni errores silenciosos (`await mutation()` siempre inspecciona
   resultado).
4. **Sin permiso:** el control/sección se oculta (nunca queda visible deshabilitado filtrando qué
   existe); la ruta responde 404 en el proxy/middleware y 403 en la API.
5. **Cupo o límite del plan alcanzado:** avisa antes de chocar y dice con palabras qué falta.

### 1.2 Lenguaje llano en español

- **Mayúscula solo inicial** (nunca Title Case): «Crear orden», no «Crear Orden».
- **Voz activa y segunda persona («tú»):** «Revisa los datos», «Elige un plan»; nunca «Se ha
  producido un error», jerga técnica ni nombres internos de campos del backend.
- **Botones específicos (verbo + objeto):** «Guardar cambios», «Eliminar etiqueta»; nunca «Aceptar» o
  «Continuar» sin contexto.
- **Puntuación y cifras:** puntos suspensivos Unicode `…` (no `...`) en «Cargando…», «Guardando…» y
  placeholders con ejemplo; comillas angulares `«…»`; cifras en números (`8 órdenes`) con
  `formatNumber`/`formatDecimal` y espacio duro (`10&nbsp;MB`); siempre `y` (nunca `&`).

### 1.3 Verificación obligatoria en navegador real (Playwright)

Compilar o pasar tests unitarios **no** valida la UX. Ejecutar la auditoría en un navegador real
(p. ej. script Playwright sobre la app local levantada) cubriendo la **matriz de 4 vistas + teclado**:

| Pasada | Viewport | Tema | Qué verificar visual y automáticamente |
|---|---|---|---|
| **1. Escritorio claro** | `1280×800` | Claro | Jerarquía visual, contraste ≥ 4,5:1 (3:1 texto grande), encabezados (`h1` único), `console.error`/4xx/5xx |
| **2. Escritorio oscuro** | `1280×800` | Oscuro (`color_mode=dark`) | Cero fondos claros/parches `grey.N`, bordes con `divider`, chips de color de usuario legibles |
| **3. Móvil claro** | `375×812` | Claro | Cero desborde horizontal, objetivos táctiles ≥ 44 px, `env(safe-area-inset-bottom)` en barras fijas |
| **4. Móvil oscuro** | `375×812` | Oscuro + `reduced-motion` | Sin animaciones activas en movimiento reducido, modales a pantalla completa, legibilidad |
| **5. Solo teclado** | Escritorio | — | `SkipLink` en primer Tab, foco visible (`:focus-visible`) nunca tapado por barra fija, `Enter`/`Espacio` activan, `Escape` cierra y devuelve el foco al trigger, arrastre con alternativa de teclado |

- Repetir la verificación con cada modal, drawer y menú desplegable abierto (`--click`) y probar datos
  extremos (nombre de 80+ caracteres, 0 resultados, 1 resultado, cifras grandes).
- Abrir e inspeccionar visualmente las capturas generadas; lo automático no reemplaza mirar. Si una
  pantalla exige backend no disponible en el entorno actual, declararlo explícitamente («no verificada
  en navegador») en vez de darla por aprobada.

### 1.4 Formato terso de hallazgos y guardas `check:ux`

Reportar revisiones agrupadas por severidad en formato `archivo:línea - problema → arreglo`:
- **Bloquea:** impide completar la tarea o engaña (control sin nombre accesible, trampa de foco,
  desborde horizontal en 375 px, texto ilegible en oscuro, acción irreversible sin confirmar, cálculo
  en cliente que contradice al servidor).
- **Debe:** rompe accesibilidad o convención con salida (foco invisible, contraste insuficiente,
  estado vacío/error faltante, `disabled` mudo, hex fijo, Title Case).
- **Mejora:** pulido (`…`, `tabular-nums`, `textWrap: 'balance'`).

**Guarda estática (`bun run check:ux -- --base=HEAD`):** detecta en el diff `transition: all`,
`outline: none`, `onPaste` bloqueado, zoom bloqueado (`user-scalable=no`), `autoFocus` sin motivo,
`...` en copy, `tabIndex` positivo, `IconButton` sin nombre, `<img>` sin `width`/`height`, `onClick`
en elementos no interactivos y `<Typography color="text.secondary">`. Toda excepción válida requiere
comentario `// keep-ux: <motivo>`.

---

## 2. Control de acceso declarativo (`PermissionGate`, `usePermissions` y JWT)

### 2.1 Uso de `<PermissionGate>` vs `usePermissions`

- **`<PermissionGate permissions={[...]} mode="any | all" fallback={null}>`:** oculta o muestra
  bloques JSX según `authentication.user.permissions` (lookup `O(1)` vía `Set`; lista vacía siempre
  renderiza `children`).
- **`usePermissions(permissions, mode = 'any')`:** lógica fuera del JSX — condicionar queries RTK
  (`{ skip: !canViewOverview }`) para **no disparar 403 innecesarios**, o combinar rol + propiedad
  del registro (`canEdit && record.is_editable !== false`).
- **Reglas clave:**
  - Gatear cada acción **individualmente** (nunca un solo gate para botones con permisos distintos) e incluir los permisos de toda ruta nueva en `navConfig.ts` (o `UNLISTED_ROUTE_PERMISSION_RULES`).
  - Respetar RBAC granular en acciones de fila: ocultar o deshabilitar la rotación de tokens ajenos y cualquier acción sin permiso correspondiente.
  - Usar `{ skip: !canRead }` en hooks RTK Query cuando falte permiso de lectura para evitar respuestas `403` innecesarias.
  - Un elemento sin permiso se **oculta por completo** (no se deja visible deshabilitado).
  - La UI **no es** la barrera de seguridad: el backend valida permisos en cada endpoint (403/404).

### 2.2 Sincronía entre perfil Redux, claims del JWT y primer pintado

Los permisos existen en dos lugares: `authentication.user.permissions` (perfil en Redux) y el claim
`permissions` del JWT `access` (comprimido deflate-raw + base64url, leído por el middleware/proxy de
rutas).

1. **Dos señales separadas en auth:**
   - `permissionsReady`: se siembra en el primer efecto leyendo el claim del JWT y se reemplaza al
     llegar `GET users/me/`. La barra de navegación usa `permissionsReady` (con esqueletos mientras es
     `false`) y el contenido principal usa `visibility: hidden` hasta `permissionsReady` (sin
     desmontar hijos) para evitar saltos CLS sin retrasar chunks.
   - `isLogin`: indica que el perfil completo llegó (usado por avatar, tours y widgets dependientes
     del perfil). Nunca marcar `isLogin = true` desde el token.
2. **Reconciliación automática:** al llegar `users/me/`, comparar contra el claim del JWT; si difieren,
   invocar `POST /_auth/refresh` para re-emitir tokens con claims recalculados en servidor. Complementar
   con push WebSocket (pausando sockets cuando la pestaña lleva > 60 s oculta para reducir costos).
3. **Cookies de sesión seguras:** `access` (no HttpOnly, enviado siempre en `Authorization: Bearer`,
   nunca en URL) y `refresh` (**HttpOnly**, solo servidor); ambas escritas desde servidor como
   **host-only** (`Path=/`, `SameSite=Lax`, `Secure` en HTTPS, sin `Domain`). Proteger contra carreras
   de rotación con `singleFlight` en servidor y Web Locks (`navigator.locks`) entre pestañas. En
   clientes SSR/Next, detectar entorno servidor con `typeof window === 'undefined'`, nunca por `ctx`.

---

## 3. Tours guiados (`react-joyride`)

Recorridos paso a paso con `react-joyride` v3 (tooltip MUI propio adaptado a claro/oscuro) y progreso
persistido por usuario en backend (`tour_key`, `status`, `tour_version`, `last_step`).

- **Convención de clave (`tour_key`):** `<section>.<TourName>` (ej. `orders.OrderList`), compartida
  en la definición, el `<TourButton tourKey="..." />` y el registro perezoso `tourRegistry.ts`.
- **Carga perezosa doble:**
  - `TourRunner` importa `ActiveTour` (`react-joyride`) con `next/dynamic` (`ssr: false`) solo cuando
    el usuario inicia un tour (~40 KB fuera del bundle inicial).
  - Las definiciones por sección se cargan dinámicamente desde `tourRegistry.ts` al montar `TourButton`.
- **Montaje solo dentro del shell autenticado (`TourHost`):** nunca en `_app`, para no mostrar avisos
  de bienvenida en `/login` o páginas públicas; al abandonar el layout se descarta cualquier tour activo.
- **Definición de pasos:** 5–7 pasos en orden de lectura, tuteo, primer paso centrado sin `target`,
  destinos exclusivamente por atributo literal `data-tour="id-estable"` (nunca IDs/clases ni filas
  dinámicas). Filtrar pasos antes de iniciar por `permissions` y `viewport` (`desktop` / `mobile`);
  si quedan < 2 pasos visibles, ocultar `TourButton`.
- **Comportamiento y tema:** `continuous`, `skipBeacon`; cerrar con `✕` o `Escape` guarda `Omitido`;
  completar guarda `Completado` y apaga el punto de «nuevo» (que reaparece si sube `version`). Usar
  `getSpotlightDim(theme, 0.55)` para que el overlay sea oscuro en ambos modos.
- **Mantenimiento obligatorio:** tocar una pantalla con `data-tour` obliga a revisar su tour en el
  mismo cambio y subir `version` si el cambio es material. Validar con `bun run check:tours` (cruza
  destinos, huérfanos, registro y botones) y `bun run check:tours:changes -- --base=HEAD`.

---

## 4. Integraciones y OAuth 2.1 seguro en UI

- **Guías de conexión sin tokens en chat:** en instructivos y pantallas de configuración para
  usuarios o agentes, **nunca** indicar que peguen tokens en un chat o prompt; recomendar siempre
  OAuth 2.1 o configuración en un archivo JSON local.
- **Pantallas de consentimiento OAuth 2.1:**
  - Usar **`currentData`** (nunca `data` cacheado) para evitar mostrar datos de una autorización
    previa mientras carga la solicitud actual.
  - Validar estrictamente el protocolo antes de llamar `window.location.assign(...)`, tanto en
    autorización como en denegación: permitir solo **`https:`** (o **`http:`** únicamente en
    `localhost` / `127.0.0.1`). **Jamás** redirigir usando `redirect_uri` crudo del query string.
  - Advertir explícitamente al usuario cuando el cliente OAuth fue registrado dinámicamente por un
    tercero.

---

## 5. Transparencia de consumo IA y control de reprocesos masivos

- **Costo explícito antes de ejecutar:** toda acción que invoque un LLM o genere embeddings nuevos
  debe advertir en el botón/pestaña/modal que **consume tokens de la cuota mensual** (mostrando uso
  actual, límite y estimación máxima aproximada). Las simulaciones que reutilizan vectores guardados
  o estadística deben etiquetarse claramente como **`0 tokens`**.
- **Controles de alcance y anti-repetición en pools grandes:**
  - Antes de reprocesar registros descartados, pedir siempre una vista previa fresca al abrir el
    modal (`refetchOnMountOrArgChange: true`) y mostrar la **última ejecución**, la **última
    modificación de configuración/catálogo**, un aviso destacado si no hubo cambios desde el último
    reproceso, selector de **tope de llamadas IA**, **ventana de fechas** y ventana de
    **enfriamiento (cooldown)** en servidor.
  - Cuando el botón de envío esté deshabilitado, explicar el motivo explícito (`disabledReason`)
    tanto en el pie del modal como en el tooltip (nunca dejar un botón deshabilitado mudo).
  - En pools masivos (ej. `> 500` registros), exigir checkbox de confirmación explícita del usuario.
- **Telemetría en vivo unificada y embudo explícito:**
  - Distinguir claramente en copy, modales y tooltips las etapas del embudo (**Evaluadas → Coinciden
    → Asignadas**).
  - Mostrar el gasto real de **tokens** tanto en vivo (sumando entrada/salida en la tarjeta desde el
    inicio de la corrida) como en el historial (columna ordenable, resumen agregado y exportación
    Excel).
  - Las tarjetas de seguimiento de corridas manuales y reprocesos deben mostrar fase, barra de
    progreso (determinada solo si se conoce el total), **llamadas IA reales vs tope (`X / Y`)**,
    **tokens consumidos** (con tooltip de entrada/salida) y **velocidad promedio**
    (`registros/seg`), asegurando en backend que el tope corte el bucle sin inflar contadores ni
    registrar ítems no evaluados.
- **Autoaprendizaje IA versionado y editable:** cuando el feedback del equipo retroalimenta el
  prompt, exponer un interruptor explícito (apagado por defecto) aclarando en UI y en el propio
  prompt su rol **complementario y no restrictivo** respecto al catálogo o reglas base; fijar un
  tope de versiones retenidas (p. ej. 10), usar unidades en español (**«caracteres»**, nunca
  `chars`), ofrecer snapshots inmutables con `diff`, opción de fijar/revertir/eliminar versiones
  previas y listado auditable de registros aprobados/rechazados con exclusión individual sin borrar
  historial.
