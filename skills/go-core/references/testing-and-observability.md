# Testing, Benchmarks y Observabilidad (`slog` + OpenTelemetry)

> Referencia de [`go-core`](../SKILL.md). Cubre pruebas unitarias table-driven, detector de carreras `-race`, `testcontainers-go`, profiling, logging estructurado para Cloud Logging y tracing distribuido.

---

## 1. Pirámide de pruebas y `go test -race`

- **Unit tests junto al código (`<archivo>_test.go`):** rápidos, sin red ni BD real, usando *fakes* o mocks mínimos de las interfaces del consumidor.
- **Table-driven tests idiomáticos:** usar `t.Run(tc.name, func(t *testing.T) { ... })` y `t.Parallel()` en tests puros sin estado compartido.
- **Tiempo determinista:** inyectar interfaz `type Clock interface { Now() time.Time }` (con `FakeClock` en tests) para testear vencimientos, zonas horarias (`America/Santiago`), períodos de gracia y reintentos sin `time.Sleep`.
- **Guarda de red:** los tests unitarios e integración jamás salen a internet. Usar `httptest.NewServer` para simular APIs externas (pasarelas, portales, IA).
- **Regla de ejecución:**
  ```bash
  # Durante desarrollo (paquete puntual)
  go test -race -v ./internal/order/...

  # Al cerrar alcance (suite completa)
  go test -race -count=1 ./...
  ```

---

## 2. Tests de protocolo/HTTP/WS y de integración PostgreSQL

- **Handlers HTTP y WebSocket:** levantar un servidor real efímero con `httptest.NewServer(handler)` y conectar clientes HTTP o WebSocket reales (`coder/websocket`) contra puertos locales, inyectando interfaces pequeñas (`TenantResolver`, `RequestAuthenticator`, `AccessChecker`, `OutboxStore`).
- **Tests de integración con PostgreSQL (`//go:build integration`):**
  - Aislarlos detrás de la etiqueta `//go:build integration` leyendo `TEST_DATABASE_URL` (saltando limpiamente con `t.Skip` cuando no está definida, o usando `testcontainers-go` con la imagen real de producción `postgis/postgis:17-3.5`).
  - Validar consultas SQL reales contra el esquema generado por Django/migraciones: `SET LOCAL search_path`, existencia de tablas/columnas en esquema tenant vs `public`, consultas a outbox y roundtrip real `LISTEN/NOTIFY`.
  - Ejecutar cada caso dentro de un schema temporal o transacción revertida al finalizar (`t.Cleanup`) para mantener aislamiento total incluso en paralelo.
  - Verificar **N+1 y número de queries** contando ejecuciones en un `pgx.QueryTracer` de pruebas (homólogo de `assert_constant_queries` en Django).

---

## 3. Migración de tests Django → Go (matriz de paridad obligatoria)

Cuando se extrae una vista, worker o gateway WebSocket desde Django a Go, no basta con verificar el *happy path*: todo test de contrato/paridad de Django cuyo comportamiento pasa a ser ejecutado por Go **debe tener su homólogo en Go** antes de retirar o desviar tráfico:

| Categoría Django | Qué migrar a `*_test.go` en Go |
|---|---|
| **Middleware JWT / Auth** | Token en header `Authorization: Bearer` y query param `?token=`, precedencia del header sobre query, header no-Bearer sin fallback, token repetido (último valor), prefix inválido, `Bearer` malformado/vacío, token expirado/inválido, `refresh` rechazado, claims restringidos (p. ej. soporte) rechazados, usuario sin claim `user_id`, usuario inactivo/eliminado (tanto por header como por query) y usuario reactivado. |
| **Resolución de Tenant (`Host`)** | Subdominio en `customers_domain`, limpieza de puerto (`:8000`), insensibilidad a mayúsculas/espacios, rechazo de host desconocido (`ErrTenantNotFound`), `USE_X_FORWARDED_HOST=False` (ignorar `X-Forwarded-Host`). |
| **Protocolo WebSocket / DCRF** | Rechazo pre-handshake (`401`/`403`) antes de `Accept`, aislamiento cross-tenant (`client_id` / `tenant_schema`), fan-out multi-pestaña preservando el `request_id` de cada cliente, limpieza de registros al desconectar, resiliencia ante acciones desconocidas o JSON inválido sin tirar la conexión. |
| **RBAC / Scoping de datos** | Permisos por acción y filtrado de URLs/campos visibles (`SEG-*`), deduplicación de consultas cuando el usuario tiene múltiples pestañas, rechazo de recursos inexistentes o en otro schema (`public` vs tenant). |
| **Healthchecks y resiliencia** | `GET /healthz` (`200`), `GET /readyz` (`200` sano / `503` si cae BD o listener `LISTEN`), recuperación de panics con `500` y reporte de errores sin detener goroutines. |

---

## 4. Normalización en CI y `pre-commit`

Todo repositorio con módulo Go (p. ej. `services/go/`) normaliza su verificación automática junto a Python/JS:

1. **GitHub Actions (`.github/workflows/`):** job independiente `test-go` usando `actions/setup-go` con `go-version-file: services/go/go.mod`, ejecutando `go vet ./...` y `go test -race -count=1 ./...` (y `golangci-lint run` cuando corresponda) en cada PR.
2. **Hook `pre-commit`:** regla local acotada por ruta (`files: ^services/go/`, `pass_filenames: false`) que corre `go vet ./... && go test -race -count=1 ./...` únicamente cuando se modifican archivos en `services/go/`.

---

## 5. Benchmarks y Profiling (`pprof`)

- Antes de optimizar por intuición, escribir un benchmark reproducible:
  ```bash
  go test -bench=BenchmarkSyncBatch -benchmem -cpuprofile=cpu.out -memprofile=mem.out ./internal/order/...
  go tool pprof -http=:8081 mem.out
  ```
- Vigilar `B/op` y `allocs/op`: en rutas calientes (ETL CSV, JSON masivo, WebSocket broadcast), reducir asignaciones mediante `bytes.Buffer` reutilizables, `bufio.Scanner`, `slices.Grow` o streaming directo a `io.Writer`.

---

## 6. Logging estructurado (`log/slog`) para Cloud Logging

Configurar `slog.NewJSONHandler(os.Stdout, ...)` alineando las claves al formato nativo de Google Cloud Logging:

- `level` → renombrar clave a `severity` (`DEBUG`, `INFO`, `WARNING`, `ERROR`).
- `msg` → renombrar clave a `message`.
- Incluir `logging.googleapis.com/trace` (`projects/<gcp-project-id>/traces/<traceID>`) cuando haya span activo de OpenTelemetry para correlacionar logs y trazas en Cloud Run.
- **Higiene de logs:** nunca loguear JWTs, contraseñas, API keys ni PII sensible completo. En jobs largos reportar progreso por porcentajes o lotes (ej. cada 5 % o 1.000 filas), evitando inundar Cloud Logging.

---

## 7. Captura centralizada de errores Go hacia el panel interno (`ops_alerts`)

Los errores técnicos no recuperables de servicios Go (panics HTTP recuperados por middleware, fallos persistentes de `LISTEN/NOTIFY`, errores internos de BD en handlers/workers/dispatchers) se reportan al mismo módulo de alertas operativas descrito en [`django-api-saas/references/error-capture.md`](../../django-api-saas/references/error-capture.md), sin bloquear requests ni requerir conexión directa de escritura a `ops_alerts`:

- **Paquete estándar `internal/platform/opsalerts/`:**
  - **Middleware HTTP de `recover()`:** captura panics + `debug.Stack()`, extrae `trace_id` de `X-Cloud-Trace-Context`, responde `500` seguro y delega al `Reporter`.
  - **Reporter asíncrono no bloqueante:** canal acotado (ej. capacidad 64) consumido por una goroutine con dueño claro y `Close(ctx)` durante el *graceful shutdown* (si el buffer se llena, descarta registrando `slog.Warn`).
  - **Kill-switch y ventana 1/min por huella:** controlado por `OPS_ERROR_CAPTURE_ENABLED` (apagado por defecto). Calcula la huella normalizada en Go (`backend_fingerprint` sin números de línea) y deduplica en memoria 1 envío por minuto por huella (`1 + repeats`).
  - **Sanitización y log de respaldo:** redacta secretos (`password`, `token`, `secret`, `authorization`, `cookie`, `jwt`, `key`, credenciales en URLs, correos), limpia caracteres de control/NUL, acota tamaño y emite una línea JSON `ops_alerts_event` vía `slog.Warn` antes de enviar.
  - **Transporte firmado + OIDC:** envía lotes POST JSON al endpoint worker firmado con `salted_hmac("ops_alerts.error_events", ...)` reutilizando `SECRET_KEY` (canonical JSON con llaves ordenadas y `ensure_ascii=True`) y token OIDC del Metadata Server en Cloud Run (`GOOGLE_ENABLE_SERVICES=True`), o HTTP directo en dev/Proxmox.
  - **Lo que NUNCA se reporta:** errores esperados de cliente (`401`/`403`/`404`), JSON inválido del cliente, desconexiones WebSocket normales ni `context.Canceled` durante el apagado.

---

## 8. OpenTelemetry y Health Checks

- **Tracing:** inicializar `go.opentelemetry.io/otel` con exportador GCP Cloud Trace (muestreo configurable, ej. `TraceIDRatioBased(0.2)` en servicios con alto volumen) e instrumentación automática de `net/http` (`otelhttp`) y `pgx` (`otelpgx`).
- **Health Checks obligatorios:**
  - `GET /healthz`: responde `200 OK` inmediato (liveness; no consulta BD para no reiniciar instancias sanas por un pico momentáneo de SQL).
  - `GET /readyz`: ejecuta `pool.Ping(ctx)` y comprueba componentes críticos (`LISTEN` activo) con timeout corto (ej. 2–3 s) para readiness del balanceador o arranque de contenedores.
