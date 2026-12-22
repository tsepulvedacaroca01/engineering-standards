---
name: go-core
description: >-
  Estándar unificado de backend en Go (Go 1.24+, net/http, chi + huma/v2 OpenAPI 3.1, pgx/v5 + sqlc,
  UUIDv7, concurrencia con errgroup, Cloud Tasks, Cloud Run Jobs con Cobra, slog/OpenTelemetry,
  tests con go test -race y testcontainers, Docker distroless y despliegue en GCP/Proxmox).
  Usar siempre que se cree, edite, depure, revise o inicialice un proyecto o servicio backend en Go.
---

# go-core — Estándar Unificado de Backend Go

Guía transversal para servicios, APIs REST, workers, CLIs y monolitos modulares escritos en Go (`1.24+`). Complementa las convenciones generales de Go con las decisiones arquitectónicas, operativas y de despliegue en GCP/Proxmox del equipo.

## Reglas no negociables

1. **Idioma:** Toda la prosa, documentación, comentarios de código (`//`, `/* */`), mensajes de commit, PRs y textos visibles al usuario van en **español**. Todos los identificadores de código (paquetes, structs, interfaces, funciones, campos, variables, nombres de archivos y rutas URL) van en **inglés**.
2. **`context.Context` explícito y cero estado global:** Toda función de I/O, BD, HTTP o servicio recibe `ctx context.Context` como primer parámetro. Nunca almacenar requests o conexiones en variables globales o de paquete.
3. **Manejo explícito de errores:** Envolver errores con contexto (`fmt.Errorf("creating order: %w", err)`), usar `errors.Is`/`errors.As` y sentinel errors del dominio. Prohibido ignorar errores con `_` en rutas críticas o usar `panic` para control de flujo (solo aceptable en `main` antes de servir tráfico si falla configuración crítica).
4. **PostgreSQL (`pgx/v5` + `sqlc`) y protección de conexiones:** Configurar siempre `pgxpool` acotado (`MaxConns`, `MinConns`, `HealthCheckPeriod`, `MaxConnLifetime`). **Prohibido retener una transacción o conexión de BD abierta durante llamadas HTTP externas, IA o almacenamiento**; hacer I/O externo primero y abrir la transacción solo para persistir.
5. **Inyección de dependencias explícita:** Construir repositorios, servicios, clientes HTTP y relojes (`Clock`) explícitamente en `cmd/<app>/main.go` (sin frameworks de reflexión mágica ni contenedores DI globales). Definir interfaces pequeñas en el paquete **consumidor**, no en el productor.
6. **Servidor HTTP seguro y apagado limpio:** Configurar siempre `ReadHeaderTimeout`, `ReadTimeout`, `WriteTimeout` e `IdleTimeout` en `http.Server`, además de *graceful shutdown* con `signal.NotifyContext(ctx, syscall.SIGINT, syscall.SIGTERM)`.
7. **Concurrencia acotada:** Toda goroutine debe tener dueño claro, canal de término o `errgroup` ligado a `ctx`. Nunca lanzar goroutines `go fn()` descontroladas en handlers HTTP ni loops sin `SetLimit(N)`.
8. **Calidad, tests, paridad y captura de errores:** Todo código debe pasar `go vet ./...`, `go test -race -count=1 ./...` y `golangci-lint run`, integrados en CI y `pre-commit` acotado. Al migrar lógica desde Django, migrar también su matriz de paridad de tests (auth, tenant `Host`, RBAC, fan-out). Todo servicio HTTP/WS/worker en Go debe reportar panics y errores técnicos inesperados al embudo centralizado de alertas operativas (`internal/platform/opsalerts/`).
9. **Docker y despliegue optimizado:** Usar builds multi-stage con `CGO_ENABLED=0`, cachés BuildKit de módulos/build y runtime mínimo (`distroless/static:nonroot`, imagen `~20–35 MB`). Nunca leer ni imprimir secretos reales; en GCP se inyectan vía Secret Manager con versión fija (`--clear-env-vars` + `--set-secrets`).
10. **Control de cambios, Docker temporal y trabajo cross-stack:** Nunca ejecutar `git commit`, `git push` ni abrir PRs sin pedido explícito del usuario. Toda actualización a `engineering-standards` o a las skills globales instaladas requiere **aprobación explícita del usuario**; el agente de turno puede recomendar actualizaciones cuando detecte patrones reutilizables o desfases. Limpiar contenedores/imágenes/volúmenes Docker temporales al finalizar (`docker compose -p <tmp> down --rmi local -v`). Para arquitecturas híbridas o migraciones desde Django, activar `django-go-hybrid` (y `django-core` si se toca código Python); para multi-tenancy, WebSockets, SSR `templ+HTMX` o ETL streaming, activar `go-backend-patterns`; para frontend hermano, activar `react-next-core`; para app móvil Flutter hermana, activar `flutter-core` y `flutter-ui`.

## Estructura estándar de un proyecto Go (Monolito Modular)

```text
<proyecto-go>/
├── cmd/
│   ├── api/main.go               # API REST (+ panel SSR opcional)
│   ├── worker/main.go            # Receptor HTTP de colas (Cloud Tasks / webhooks)
│   ├── ws/main.go                # Gateway WebSocket dedicado (si aplica)
│   └── cli/main.go               # Binario Cobra para Cloud Run Jobs y migraciones
├── internal/
│   ├── platform/                 # Infraestructura transversal (sin lógica de negocio)
│   │   ├── config/               # Carga y validación estricta de env vars
│   │   ├── db/                   # pgxpool, TxManager, migrador, LISTEN/NOTIFY
│   │   ├── auth/                 # JWT (HS256/ES256), RBAC por operation_id
│   │   ├── httpkit/              # Middlewares (CORS, Gzip, CSP, RequestID, Audit, RateLimit)
│   │   ├── gcp/                  # GCS, Cloud Tasks, Cloud Run, Secret Manager
│   │   └── observability/        # slog JSON (Cloud Logging) + OpenTelemetry
│   ├── <dominio>/                # Módulo de negocio autocontenido (ej. order, billing, quote)
│   │   ├── domain.go             # Entidades, sentinel errors y reglas puras
│   │   ├── service.go            # Casos de uso y orquestación transaccional
│   │   ├── handler.go            # Endpoints HTTP/Huma y DTOs de request/response
│   │   ├── queries.sql           # Queries SQL fuente para sqlc
│   │   ├── sqlc/                 # Código generado por sqlc (no editar a mano)
│   │   └── service_test.go       # Tests unitarios y de integración
├── migrations/                   # Migraciones SQL explícitas (goose / atlas)
├── scripts/                      # Deploy, env_secrets, checks de CI
├── docker/                       # Dockerfile multi-stage + compose dev/prod
├── sqlc.yaml
├── .golangci.yml
├── go.mod
└── AGENTS.md
```

## Convenciones de nombres rápidas

| Elemento | Convención | Ejemplo |
|---|---|---|
| Paquetes | `lowercase`, corto, singular, sin `_` ni `utils` | `order`, `billing`, `httpkit` |
| Archivos | `snake_case.go` (inglés) | `order_service.go`, `pg_repo.go` |
| Tipos, structs e interfaces | `PascalCase` / `camelCase` según visibilidad | `OrderService`, `clockReader` |
| Acrónimos | Consistencia total en mayúsculas/minúsculas | `UserID`, `HTTPClient`, `xmlParser` |
| Sentinel errors | `Err<Condición>` | `ErrOrderNotFound`, `ErrInsufficientStock` |
| Rutas URL REST | `kebab-case` (inglés) | `/api/v1/order-items/{id}` |
| Estados / valores de dominio | Español cuando son visibles al negocio (paridad con APIs/UIs) | `"Borrador"`, `"Confirmada"` |

## Mapa de referencias (`references/`)

Antes de implementar o revisar cualquier área, leer la referencia correspondiente:

| Si la tarea involucra... | Leer archivo |
|---|---|
| Estilo Go, paquetes, `.golangci.yml`, errores `%w`/RFC 9457, `context.Context` | [references/go-style-and-errors.md](references/go-style-and-errors.md) |
| Estructura modular, wiring en `main.go`, `Config` fail-fast, bootstrap de proyecto nuevo | [references/project-layout-and-bootstrap.md](references/project-layout-and-bootstrap.md) |
| `chi`, `huma/v2` OpenAPI 3.1, `http.Server`, JWT `simplejwt`, RBAC, middlewares | [references/http-api-and-auth.md](references/http-api-and-auth.md) |
| `pgxpool`, `sqlc`, transacciones, `CopyFrom`, `UUIDv7`, secuencias, `pgvector`, PostGIS, migraciones | [references/postgres-pgx-sqlc.md](references/postgres-pgx-sqlc.md) |
| Goroutines, `errgroup`, worker pools, `http.Client`, backoff, Cloud Tasks, `cobra` CLI | [references/concurrency-and-workers.md](references/concurrency-and-workers.md) |
| Tests table-driven, paridad Django→Go, `-race`, `testcontainers-go`, `slog`, captura `opsalerts` | [references/testing-and-observability.md](references/testing-and-observability.md) |
| Dockerfile `distroless`, Cloud Run services/jobs, Cloud SQL socket, Secret Manager, Proxmox | [references/docker-and-gcp-deploy.md](references/docker-and-gcp-deploy.md) |
