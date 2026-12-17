# Rendimiento, Profiling y Tamaño de App

Metodología reproducible para medir y diagnosticar cold start, jank de UI/raster, regresiones automatizadas en dispositivo físico y peso del artefacto final.

---

## 1. Cold start (tiempo de arranque)

### 1.1 Medición real en Android con `adb`

Medir siempre sobre un APK `--profile` standalone de arquitectura `arm64` (nunca sobre `flutter run`, cuyo VM service/debugger añade overhead):

```sh
flutter build apk --profile --target-platform android-arm64
adb install -r build/app/outputs/flutter-apk/app-profile.apk
```

1. **Regla de warm-up ART (4–5+ aperturas):** en hardware modesto (Android 11), las primeras 2–3 ejecuciones tras `adb install` muestran `TotalTime` hasta **2× más lento** mientras ART compila el código caliente. Hacer 4–5 ciclos sin reinstalar antes de registrar el número estable:
   ```sh
   adb shell am force-stop <applicationId>
   adb shell am start -W <applicationId>/.MainActivity
   ```
2. Verificar `LaunchState: COLD` en la salida (si falta `force-stop`, mide warm/hot start). Reportar `TotalTime` (no `WaitTime`).

### 1.2 Diagnosticar dónde se va el arranque

- **No confiar en `timeAfterFrameworkInitMicros` de `flutter run --profile --trace-startup` en dispositivos físicos:** `flutter run` usa un path de arranque distinto al lanzamiento normal de usuario y puede atribuir segundos de carga nativa al framework Dart.
- **Técnica confiable en dispositivo físico:** instrumentar temporalmente `main.dart` con `print('COLDSTART <etiqueta>: ${DateTime.now().toIso8601String()}')` al inicio de `main()`, tras `await`s relevantes, antes de `runApp()` y dentro de `WidgetsBinding.instance.addPostFrameCallback` en el primer `build()`. Capturar en paralelo `adb logcat -v time` durante `am start -W` para comparar `ActivityManager Start proc` → `main_start` (carga de clases y registro de plugins nativos en `GeneratedPluginRegistrant`) vs `main_start` → `first_frame_painted` (código Dart propio). Revertir la instrumentación al terminar.
- **iOS:** verificar flujo oficial con Xcode Instruments (template *App Launch*); no inventar flags inexistentes de `flutter`.
- **Producción:** `firebase_performance` (requiere custom traces para pantallas Flutter individuales porque toda la app vive en una sola `Activity`/`ViewController`) o `sentry_flutter` (`SentryFlutter.init()` antes de inicializar `WidgetsFlutterBinding`).

---

## 2. Diagnosticar jank / renderización lenta

**Regla obligatoria:** **nunca diagnosticar jank en modo `debug`** (JIT + asserts distorsionan ambos threads). Usar siempre `flutter run --profile` sobre un **dispositivo físico**.

- **Presupuesto por frame:** `16 ms` a `60 fps`, `8 ms` a `120 fps`.
- **`PerformanceOverlay`** (tecla `P` en consola de `flutter run --profile`, o temporalmente `showPerformanceOverlay: true`): gráfico superior = **raster/GPU**; inferior = **UI/Dart**. Si ambos están rojos, empezar por UI thread.
- **DevTools → Performance:**
  - Usar *Frame Analysis* en frames rojos.
  - Activar *Enhance tracing* (*Track Widget Builds*, *Layouts*, *Paints*) o *More debugging options* (desactivar clips/opacity/`saveLayer`) solo para encontrar el culpable — **apagarlos antes de medir el número final**.
- **Causas típicas a revisar:**
  - `BlocBuilder` sin `buildWhen` acotado a un único campo.
  - Constructores sin `const`.
  - Listas largas con `Column`/`ListView(children: ...)` en vez de `ListView.builder` / `SliverList.builder`.
  - Falta de `RepaintBoundary` alrededor de animaciones/mapas aislables (no abusar: cada uno crea una capa GPU).
  - Parseo JSON masivo síncrono bloqueando UI thread → mover a `compute()` **solo tras confirmar en el timeline** que el parseo es el cuello de botella (serializar entre isolates también tiene costo).

---

## 3. Suite automatizada (`integration_test/performance/`)

Los tests de rendimiento viven en `integration_test/performance/<flujo>_test.dart` y comparten un único driver genérico `test_driver/perf_driver.dart` que exporta `<reportKey>.timeline_summary.json` y `<reportKey>.timeline.json` a `build/`.

### Invariantes obligatorios

1. **`semanticsEnabled: false` en cada `testWidgets(...)`:** el valor por defecto (`true`) mantiene activo el árbol completo de accesibilidad durante todo el test, gastando tanto tiempo de CPU como `LAYOUT` e inflando el jank medido entre **30 % y 45 %** frente a un usuario sin lector de pantalla.
   ```dart
   testWidgets(
     'scroll de la lista no pierde frames',
     semanticsEnabled: false,
     (tester) async {
       await tester.pumpWidget(/* página con 60+ items mockeados */);
       await binding.traceAction(() async {
         await tester.scrollUntilVisible(itemFinder, 500.0, scrollable: listFinder);
       }, reportKey: 'orders_scroll_timeline');
     },
   );
   ```
2. **`--no-dds` obligatorio en `flutter drive`:** sin este flag, DDS retiene la conexión al VM service y `binding.traceAction` falla con `Bad state: Failed to connect to VM Service`.
   ```sh
   fvm flutter drive \
     --driver=test_driver/perf_driver.dart \
     --target=integration_test/performance/orders_scroll_test.dart \
     --profile \
     --no-dds
   ```
3. **Reportar conteos y peores frames, nunca solo promedios:** reportar `missed_frame_build_budget_count`, `missed_frame_rasterizer_budget_count`, `worst_frame_build_time_millis` y `worst_frame_rasterizer_time_millis`. Un promedio bajo oculta picos visibles al usuario.
4. **Mocks sin red ni paginación accidental en tests de scroll puro:** configurar `numPages: 1` y `links: Links()` para aislar el costo de renderizado; si se prueba paginación bajo fling agresivo, stubbear el evento en `MockClientBloc` y hacer `expect` explícito sobre la cantidad de páginas acumuladas.
5. **Perfil gama baja y caveat de emulador:** validar contra dispositivo físico de gama baja/media (Android 11) además de gama alta. Si se usa un AVD Android 11 con `-gpu swiftshader_indirect`, recordar que renderiza 100 % por software y exagera el costo de raster (útil para detectar pantallas sensibles a GPU, nunca como predicción literal). Confirmar en hardware real antes de reescribir código.
6. **Caveat de `PlatformView` (`GoogleMap`):** gran parte del render nativo ocurre fuera del timeline Flutter, por lo que `frame_count` será bajo (~3–4 frames); no comparar esos conteos 1:1 con tests de scroll.
7. **Wireless debugging (`adb`) en tests largos:** si un test largo falla por `Service connection disposed` / `HttpException`, usar cable USB.

---

## 4. Tamaño de instalación (APK / AAB / IPA)

```sh
flutter build apk --analyze-size --target-platform android-arm64
flutter build appbundle --analyze-size --target-platform android-arm64
flutter build ios --analyze-size
```

- El archivo `apk-code-size-analysis_NN.json` se escribe en `~/.flutter-devtools/` (no en `build/`). Importarlo en DevTools → **App Size** (*Analysis* o *Diff* entre builds).
- Mantener un baseline en `.github/apk_size_baseline.json` cuando se monitoree crecimiento en CI.

---

## 5. Ciclo de investigación y qué NO hacer

1. Acotar pantalla/interacción concreta → 2. Reproducir en dispositivo físico en `--profile` → 3. Capturar timeline → 4. Revisar *Frame Analysis* / *Track Widget Builds* → 5. Aplicar **un solo cambio** (experimento de control) → 6. Volver a medir idéntico → 7. Si no mejoró, **revertir** (`git checkout --`) en vez de dejar fixes especulativos → 8. Documentar números antes/después en `docs/` del proyecto.

**Prohibido:** omitir `semanticsEnabled: false`; medir en `debug`; reportar números de emulador como finales; medir cold start sin `am force-stop` o justo tras `adb install`; dejar `showPerformanceOverlay` o `debugPrintRebuildDirtyWidgets` commiteados; mover trabajo a `compute()` sin evidencia previa.
