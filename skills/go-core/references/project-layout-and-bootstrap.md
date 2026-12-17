# Estructura Modular, Wiring y Bootstrap de Proyecto Go

> Referencia de [`go-core`](../SKILL.md). Define la organización del monolito modular, la configuración *fail-fast* al arranque y la guía para inicializar proyectos 100 % Go desde cero.

---

## 1. Monolito modular con múltiples binarios (`cmd/`)

En Go un mismo repositorio puede compilar binarios especializados y livianos compartiendo el dominio (`internal/`):

- `cmd/api/main.go`: servidor HTTP REST (`/api/v1/*`) y opcionalmente panel SSR (`/panel/*`).
- `cmd/worker/main.go`: receptor HTTP interno para tareas asíncronas (Cloud Tasks, webhooks, procesamiento I/O).
- `cmd/ws/main.go`: gateway WebSocket dedicado (cuando existe tiempo real, ver `go-backend-patterns`).
- `cmd/cli/main.go`: CLI único con `spf13/cobra` que agrupa Cloud Run Jobs, tareas administrativas y runner de migraciones.

Separar binarios **no** implica crear microservicios prematuros ni repositorios separados: comparten `go.mod`, tipos de dominio y `sqlc`, pero se despliegan y escalan independientemente en Cloud Run.

---

## 2. Configuración *fail-fast* (`internal/platform/config`)

- Toda configuración entra por variables de entorno leídas **una sola vez al arranque** en `config.Load() (Config, error)`.
- Prohibido llamar `os.Getenv(...)` disperso dentro de handlers o servicios.
- **Guardia de secretos en producción:** igual que en Django, si `Env == "production"` (o `GoogleEnableServices == true`), nunca permitir valores fallback inseguros para `JWTSecret`, claves de firma o encriptación (`errors.New("JWT_SECRET requerido en producción")`).
- **Nunca imprimir secretos en logs:** implementar `func (c Config) LogValue() slog.Value` (interfaz `slog.LogValuer`) redactando campos sensibles (`***`).

```go
// Load carga y valida la configuración requerida antes de abrir tráfico.
func Load() (Config, error) {
	cfg := Config{
		Env:        getEnv("APP_ENV", "development"),
		Port:       getEnv("PORT", "8000"),
		DBHost:     os.Getenv("DB_DEFAULT_HOST"),
		DBMaxConns: getEnvInt32("DB_MAX_CONNS", 10),
	}
	if cfg.Env == "production" && len(cfg.JWTSecret) < 32 {
		return Config{}, errors.New("JWT_SECRET inválido o ausente en producción")
	}
	return cfg, nil
}
```

---

## 3. Wiring explícito en `main.go` y *Graceful Shutdown*

1. Cargar `config.Load()`; si falla, salir con código distinto de `0` inmediatamente.
2. Inicializar `slog` JSON y OpenTelemetry (con `defer shutdown(ctx)`).
3. Abrir `pgxpool` con ping inicial (`ctx` con timeout de 5 s).
4. Instanciar repositorios, servicios, clientes externos y handlers pasando sus interfaces explícitas.
5. Levantar `http.Server` en goroutine y esperar `signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)`.
6. Al recibir señal, ejecutar `srv.Shutdown(shutdownCtx)` con timeout (ej. 15–25 s, menor al límite de Cloud Run) y cerrar `pgxpool.Close()`.

---

## 4. Bootstrap de un proyecto nuevo 100 % Go

Pasos mínimos al iniciar un repositorio Go desde cero:

1. **Módulo y toolchain (`go.mod`):**
   ```text
   module github.com/<org>/<mi-proyecto-go>

   go 1.24.0
   ```
2. **Herramientas de desarrollo (`Makefile` o `Taskfile.yml`):**
   - `make test`: `go test -race -count=1 ./...`
   - `make lint`: `golangci-lint run ./...`
   - `make sqlc`: `sqlc generate`
   - `make migrate-up`: `go run ./cmd/cli migrate up`
3. **Entorno local (`docker-compose.dev.yml`):**
   - Servicio app Go (hot reload opcional con `air`, puerto `8000`).
   - Servicio PostgreSQL 17 + PostGIS + `pgvector` (`shm_size: 256m`, `healthcheck` con `pg_isready`, puerto local aislado si convive con otros proyectos).
4. **Archivos raíz obligatorios:**
   - `.gitignore` (ignorar `bin/`, `tmp/`, `.env`, `coverage.out`).
   - `.dockerignore` (excluir `.git/`, `docs/`, `*_test.go`, archivos temporales y binarios locales).
   - `.env.template` (solo nombres y valores de desarrollo; jamás secretos reales).
   - `AGENTS.md` basado en `templates/AGENTS.go.template.md` (< 12 KB) + `CLAUDE.md` con `@AGENTS.md`.
   - `docs/00-project.md` describiendo dominio, módulos, infra y decisiones propias.
