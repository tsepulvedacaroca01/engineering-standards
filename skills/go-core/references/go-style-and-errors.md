# Estilo Go, Paquetes, Linters y Manejo de Errores

> Referencia de [`go-core`](../SKILL.md). Cubre estilo idiomático Go `1.24+`, reglas de idioma, diseño de paquetes e interfaces, `.golangci.yml`, manejo de errores y uso disciplinado de `context.Context`.

---

## 1. Reglas de idioma y comentarios

- **Documentación, comentarios de código (`//`, `/* */`), logs orientados al equipo y textos visibles al usuario:** **100 % en español**.
- **Identificadores de código:** 100 % en **inglés** (`OrderService`, `CreateOrder`, `ErrOrderNotFound`, `internal/order/service.go`).
- **Godoc en español:** todo símbolo exportado público o de servicio crítico lleva comentario `// <Nombre> ...` iniciando con su identificador exacto:
  ```go
  // OrderService coordina la creación y validación de órdenes de compra.
  type OrderService struct { ... }
  ```
- **Comentar el porqué, no el qué:** explicar invariantes, decisiones de concurrencia, locks o límites de plataforma (ej. cuotas de conexiones de BD o timeouts externos).

---

## 2. Convenciones de paquetes e interfaces

1. **Nombres de paquete cortos, singulares y sin guiones bajos:** `order`, `billing`, `auth`, `httpkit`. Prohibido crear paquetes genéricos `utils`, `common`, `helpers` o `models`.
2. **Interfaces pequeñas en el consumidor:**
   - El paquete de negocio define solo los métodos que necesita (ej. `type orderRepository interface { FindByID(ctx context.Context, id uuid.UUID) (Order, error) }`).
   - El paquete implementador (`postgres` o `repo`) retorna el **struct concreto** (`*OrderRepository`), no una interfaz (*accept interfaces, return structs*).
3. **Constructores explícitos:** `func NewOrderService(repo orderRepository, clock Clock) *OrderService`. Validar dependencias requeridas (no `nil`) cuando puedan provocar `nil pointer dereference` en runtime.
4. **Cero estado mutable global:** nunca usar `init()` para abrir conexiones a BD, leer secretos o registrar clientes HTTP; ni variables globales para el tenant o usuario actual.

---

## 3. Manejo de errores y RFC 9457

- **Sentinel errors del dominio:** definir errores nombrados `Err<Condición>` en `domain.go` para que el handler HTTP los traduzca sin inspeccionar strings:
  ```go
  var (
      ErrNotFound         = errors.New("recurso no encontrado")
      ErrConflict         = errors.New("conflicto de estado o unicidad")
      ErrForbidden        = errors.New("acceso denegado")
      ErrValidation       = errors.New("datos inválidos")
      ErrExternalUpstream = errors.New("fallo en servicio externo")
  )
  ```
- **Envolver siempre con `%w` y contexto de acción:**
  ```go
  order, err := s.repo.FindByID(ctx, id)
  if err != nil {
      return Order{}, fmt.Errorf("getting order %s: %w", id, err)
  }
  ```
- **Inspección segura:** usar siempre `errors.Is(err, ErrNotFound)` y `errors.As(err, &pgErr)`, jamás comparar `err.Error() == ...`.
- **Traducción HTTP (RFC 9457 Problem Details con `huma/v2`):** mapear `ErrNotFound` → `404`, `ErrConflict` → `409`, `ErrValidation` → `422`/`400`, `ErrForbidden` → `403`, y errores internos desconocidos → `500` registrando la causa completa en `slog.ErrorContext` sin filtrar detalles internos ni stack traces al cliente.
- **No `log-and-return` duplicado:** un error o se maneja/registra en la frontera (handler, worker, job) o se envuelve y retorna hacia arriba; evitar imprimir la misma traza en 4 capas distintas.

---

## 4. Disciplina de `context.Context`

- Siempre como **primer parámetro**: `ctx context.Context` (nunca guardado dentro de un struct).
- Usar `context.WithoutCancel(ctx)` **solo** si una tarea post-respuesta explícitamente autorizada (y acotada en timeout) debe sobrevivir al cierre de la petición HTTP — preferir encolar en Cloud Tasks o patrón Outbox antes que goroutines sueltas post-response.
- Propagar valores de request (tenant, `userID`, `requestID`) mediante claves tipadas privadas (`type ctxKey int`) con helpers explícitos `tenant.FromContext(ctx)`, nunca claves `string` crudas.
- Respetar `ctx.Done()` en loops largos, reintentos y lecturas por lotes.

---

## 5. Linter estándar (`.golangci.yml`)

Configuración base recomendada para todo repositorio Go (`golangci-lint` v2+):

```yaml
version: "2"
run:
  timeout: 3m
linters:
  enable:
    - errcheck       # Evita ignorar errores silenciosamente
    - errorlint      # Exige errors.Is/As y %w correcto
    - govet          # Chequeos estándar (incluye shadow si se configura)
    - staticcheck    # Análisis estático avanzado
    - unused         # Código y tipos muertos
    - ineffassign    # Asignaciones sin uso
    - revive         # Reglas idiomáticas Go y nombres de paquete
    - bodyclose      # Garantiza resp.Body.Close() en clientes HTTP
    - sqlclosecheck  # Garantiza cierre de filas/sentencias SQL
    - contextcheck   # Detecta pérdida de propagación de context.Context
    - noctx          # Obliga usar http.NewRequestWithContext
    - gosec          # Reglas básicas de seguridad (TLS, timeouts, SQLi)
    - exhaustive     # Verifica switches sobre enums/tipos cerrados
formatters:
  enable:
    - gofmt
    - goimports
```

Comando obligatorio antes de cerrar cualquier tarea:
```bash
golangci-lint run ./... && go vet ./...
```
