# Concurrencia, Clientes HTTP, Cloud Tasks y Cloud Run Jobs

> Referencia de [`go-core`](../SKILL.md). Cubre concurrencia segura con `errgroup`, clientes HTTP resilientes, receptores de Cloud Tasks y CLIs unificados con `cobra` para Cloud Run Jobs.

---

## 1. Reglas de concurrencia y `errgroup`

1. **Toda goroutine tiene dueño y tiempo de vida acotado:** jamás disparar `go func() { ... }()` dentro de un request HTTP sin esperar su término o sin un mecanismo supervisado de cancelación/drenado al hacer shutdown.
2. **Usar `golang.org/x/sync/errgroup` con límite de concurrencia:**
   ```go
   g, gCtx := errgroup.WithContext(ctx)
   g.SetLimit(8) // Tope estricto para no saturar API externa ni BD

   for _, item := range items {
       g.Go(func() error {
           return processItem(gCtx, item)
       })
   }
   if err := g.Wait(); err != nil {
       return fmt.Errorf("processing batch: %w", err)
   }
   ```
   *(En Go 1.22+, la variable `item` del loop `for range` tiene ámbito por iteración, pero evitar mutaciones compartidas sin mutex o canales.)*
3. **Proteger memoria y datos compartidos:** validar siempre con `go test -race ./...`. Preferir canales con dueño claro o `sync.Mutex` acotado a estructuras pequeñas sobre compartir punteros complejos.

---

## 2. Clientes HTTP salientes y resiliencia

Nunca usar `http.DefaultClient` (no tiene timeout y comparte transporte sin ajustar). Crear clientes configurados explícitamente:

```go
client := &http.Client{
	Timeout: 30 * time.Second,
	Transport: &http.Transport{
		MaxIdleConns:        100,
		MaxIdleConnsPerHost: 20,
		IdleConnTimeout:     90 * time.Second,
		TLSHandshakeTimeout: 10 * time.Second,
	},
}
```

- Construir peticiones siempre con `http.NewRequestWithContext(ctx, ...)` y cerrar `resp.Body` incondicionalmente (drenando hasta un tope si se desea reutilizar conexiones keep-alive).
- **Reintentos con backoff + jitter:** reintentar únicamente errores transitorios de red, `429` (respetando `Retry-After`) y `5xx` idempotentes, con tope máximo (ej. 3–4 intentos) y respetando `ctx.Done()`.
- **Separación I/O vs BD:** los servicios de scraping o integración externa descargan y parsean en memoria/streaming **sin** conexión de BD tomada; solo adquieren conexión de `pgxpool` al persistir.

---

## 3. Workers HTTP para Cloud Tasks (`cmd/worker`)

Patrón equivalente a las *Worker Views* de `django-core`:

- **Seguridad:** el servicio Cloud Run se despliega con `--no-allow-unauthenticated` e `--ingress=internal`. Además, verificar el token OIDC del header `Authorization: Bearer <token>` (`google.golang.org/api/idtoken`) validando audiencia e issuer (`https://accounts.google.com`) cuando `APP_ENV=production`.
- **Idempotencia:** Cloud Tasks garantiza entrega *at-least-once*. Cada endpoint de worker debe ser seguro ante reintentos (`INSERT ... ON CONFLICT`, verificación de estado previo o marca de agua).
- **Códigos HTTP explícitos:**
  - `200`/`204`: tarea completada o ya procesada (no reintentar).
  - `400`: payload malformado / permanente (no reintentar en la mayoría de colas, o registrar alerta operativa y responder `200` si reintentar no aporta).
  - `429`/`500`/`503`: fallo transitorio (Cloud Tasks aplica backoff y reintenta).
- **Encolado en paralelo:** al hacer fan-out de miles de tareas hacia Cloud Tasks (`cloud.google.com/go/cloudtasks/apiv2`), usar `errgroup.SetLimit(16)` con cliente gRPC reutilizado — reduce fan-outs de decenas de minutos a segundos.

---

## 4. Cloud Run Jobs con `spf13/cobra` (`cmd/cli`)

En lugar de compilar 20 imágenes distintas, compilar un **único binario CLI** (`cmd/cli`) con subcomandos por job:

- Flags obligatorios estándar para jobs operativos y de mantenimiento:
  - `--dry-run`: simula, calcula conteos y registra en log sin mutar datos ni enviar correos.
  - `--limit N`: acota volumen en pruebas y remediaciones.
  - `--budget-minutes N`: detiene el job ordenadamente antes del timeout de Cloud Run (`task-timeout`), preservando checkpoints resumibles.
  - `--tenant <slug>` (en multi-tenant): permite ejecutar/depurar un único tenant.
- Leer `CLOUD_RUN_TASK_INDEX` y `CLOUD_RUN_TASK_COUNT` cuando el job use paralelismo nativo (`--tasks=N`) para particionar trabajo determinísticamente (`WHERE mod(hashtext(id::text), $1) = $2`).
- **Mismo cuidado de salida:** salir con código `0` solo si todo el alcance (o los tenants permitidos con aislamiento explícito documentado) completó dentro de contrato; registrar resumen estructurado final (`processed`, `skipped`, `errors`, `duration_ms`).
