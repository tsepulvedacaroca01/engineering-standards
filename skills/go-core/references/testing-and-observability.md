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

## 2. Tests de integración con PostgreSQL (`testcontainers-go`)

- Para validar queries `sqlc`, migraciones, constraints, `pgvector` y `SET LOCAL search_path`:
  - Usar `testcontainers-go` con la imagen real de producción (`postgis/postgis:17-3.5` o imagen con `pgvector`) o el contenedor Postgres dev aislado en base `test_*`.
  - Ejecutar cada caso dentro de un schema temporal o transacción revertida al finalizar (`t.Cleanup`) para mantener aislamiento total incluso en paralelo.
  - Verificar **N+1 y número de queries** contando ejecuciones en un `pgx.QueryTracer` de pruebas (homólogo de `assert_constant_queries` en Django).

---

## 3. Benchmarks y Profiling (`pprof`)

- Antes de optimizar por intuición, escribir un benchmark reproducible:
  ```bash
  go test -bench=BenchmarkSyncBatch -benchmem -cpuprofile=cpu.out -memprofile=mem.out ./internal/quote/...
  go tool pprof -http=:8081 mem.out
  ```
- Vigilar `B/op` y `allocs/op`: en rutas calientes (ETL CSV, JSON masivo, WebSocket broadcast), reducir asignaciones mediante `bytes.Buffer` reutilizables, `bufio.Scanner`, `slices.Grow` o streaming directo a `io.Writer`.

---

## 4. Logging estructurado (`log/slog`) para Cloud Logging

Configurar `slog.NewJSONHandler(os.Stdout, ...)` alineando las claves al formato nativo de Google Cloud Logging:

- `level` → renombrar clave a `severity` (`DEBUG`, `INFO`, `WARNING`, `ERROR`).
- `msg` → renombrar clave a `message`.
- Incluir `logging.googleapis.com/trace` (`projects/<project>/traces/<traceID>`) cuando haya span activo de OpenTelemetry para correlacionar logs y trazas en Cloud Run.
- **Higiene de logs:** nunca loguear JWTs, contraseñas, API keys ni PII sensible completo. En jobs largos reportar progreso por porcentajes o lotes (ej. cada 5 % o 1.000 filas), evitando inundar Cloud Logging.

---

## 5. OpenTelemetry y Health Checks

- **Tracing:** inicializar `go.opentelemetry.io/otel` con exportador GCP Cloud Trace (muestreo configurable, ej. `TraceIDRatioBased(0.2)` en servicios con alto volumen) e instrumentación automática de `net/http` (`otelhttp`) y `pgx` (`otelpgx`).
- **Health Checks obligatorios:**
  - `GET /healthz`: responde `200 OK` inmediato (liveness; no consulta BD para no reiniciar instancias sanas por un pico momentáneo de SQL).
  - `GET /readyz`: ejecuta `pool.Ping(ctx)` con timeout corto (ej. 2 s) para readiness del balanceador o arranque de contenedores.
