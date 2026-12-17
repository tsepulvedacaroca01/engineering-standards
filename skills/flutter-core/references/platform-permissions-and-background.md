# Permisos, Compatibilidad Android 11+ e Isolates en Segundo Plano

Reglas de plataforma para dispositivos reales Android 11+ (API 30+), flujo guiado de permisos y tracking en segundo plano sin fallos silenciosos.

---

## 1. Compatibilidad obligatoria con Android 11 (API 30+)

`minSdk` ≤ 30 es un target real de producción, no un caso teórico. Varios plugins nativos tienen comportamientos divergentes entre Android ≤ 12 (API ≤ 32) y Android 13+ (API 33+):
- Nunca validar un plugin de permisos, almacenamiento, notificaciones o background únicamente en un emulador moderno (API 35+).
- Ante cualquier duda sobre soporte por nivel de API, consultar la documentación vigente del paquete (p. ej. vía Context7) antes de implementar.

---

## 2. Flujo guiado de permisos (`PermissionBloc`)

1. **Nunca llamar `.request()` antes de mostrar contexto al usuario:** al arrancar la app (`main.dart`), construir el estado inicial de `PermissionBloc` usando únicamente `.status`. Si falta algún permiso requerido, mostrar `PermissionPage` explicando el motivo.
2. **Un toque = un diálogo del sistema:** calcular `nextMissing` en `PermissionDenied` en un orden determinístico (ej. `locationWhenInUse → locationAlways → photos → notification → camera`).
3. **Sincronía estricta enum ↔ UI:** el orden del enum `MissingPermission` / `nextMissing` debe coincidir **exactamente** con el orden visual de la lista de ítems en `PermissionPage`, para que el usuario no vea resaltado un permiso distinto al que se va a solicitar.
4. **Permiso `locationAlways` (Android 11+):** Android exige conceder primero `locationWhenInUse`, y desde API 30 pedir `locationAlways` no abre un diálogo popup sino que redirige a Ajustes del sistema. Mostrar siempre un `AlertDialog` explicativo previo antes de disparar la solicitud de `locationAlways`.

### Trampa crítica: `Permission.photos` vs `Permission.storage`

- En **Android ≤ 12 (API ≤ 32)**, `READ_MEDIA_IMAGES` no existe: `Permission.photos.status` es un **no-op fijo** que siempre devuelve `denied` y no muestra diálogo del SO.
- En **Android 13+ (API 33+)**, el espejo exacto ocurre con `Permission.storage` (siempre `denied`).

**Solución obligatoria:**
1. En `AndroidManifest.xml`, declarar **ambos**:
   ```xml
   <uses-permission android:name="android.permission.READ_MEDIA_IMAGES" />
   <uses-permission
       android:name="android.permission.READ_EXTERNAL_STORAGE"
       android:maxSdkVersion="32" />
   ```
2. En `PermissionBloc._checkAll()`, consultar ambos y combinar con `||`:
   ```dart
   final hasPhotos = await Permission.photos.isGranted || await Permission.storage.isGranted;
   ```
3. Al solicitar el paso de fotos, invocar `.request()` sobre ambos para cubrir cualquier versión sin detectar el nivel de SDK a mano.

---

## 3. Tracking de ubicación: Foreground vs Background Isolate

Separar claramente ambos flujos evita notificaciones duplicadas y batería desperdiciada:

| Aspecto | Stream Foreground (`Geolocator`) | Background Tracker (`background_locator_2`) |
|---|---|---|
| **Propósito** | Centrar el mapa en vivo cuando la app está abierta | Reportar ubicación periódica al backend (incluso minimizada/cerrada) |
| **Notificación** | **Sin** `foregroundNotificationConfig` | **Único** foreground service nativo (ej. `"Rastreando ruta"`) |
| **Destino HTTP** | Ninguno (solo actualiza `LocationState.position`) | `Client().updateDriverLocation(...)` desde su propio isolate |

### Trampas críticas del isolate de background

1. **`BackgroundLocator.initialize()` es obligatorio antes de `registerLocationUpdate()`:** sin él, el servicio nativo (`IsolateHolderService`) arranca pero no encuentra el *callback dispatcher handle* en `SharedPreferences`, registra `"Fatal: failed to find callback"` en `logcat` y aborta **antes** de ejecutar una sola línea de Dart.
2. **Registro de plugins en el `FlutterEngine` de background:** el engine secundario que levanta el callback no ejecuta el `MainActivity` normal; si el plugin de background no invoca `GeneratedPluginRegistrant` sobre ese engine, cualquier plugin con platform channel usado dentro del callback (como `shared_preferences` para leer el token o dominio) fallará con `MissingPluginException`.
3. **Memoria aislada en Dart:** las variables estáticas (`TenantConfig.baseUrl`, singletons en memoria) comienzan con valores por defecto dentro del isolate de background. Llamar `await TenantConfig.restore()` al inicio del callback antes de instanciar `Client()`.
4. **Prohibido `catch` silencioso durante diagnóstico:** los errores dentro del isolate de background no aparecen en la consola normal de `flutter run` si la app está minimizada o cerrada. Loguear errores con `debugPrint` / `Log.e` en código nativo e inspeccionar directamente con `adb logcat`.

---

## 4. Preferencias locales con alcance de sesión

Diferenciar claramente preferencias del **dispositivo** vs preferencias de **sesión**:
- **Alcance de sesión** (ej. `TokenStorage`, `TenantStorage`, `LocationSharingPreference`): persisten en `SharedPreferences` entre cierres/reaperturas de la app mientras el usuario siga autenticado, pero se limpian explícitamente al ejecutar `LogoutUser` para que la siguiente sesión (del mismo o distinto usuario) arranque limpia con los valores por defecto.
- **Alcance de dispositivo** (ej. tema claro/oscuro): se preservan entre sesiones.
