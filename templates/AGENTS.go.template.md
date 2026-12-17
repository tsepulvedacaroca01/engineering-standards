# AGENTS.md — <Nombre del Proyecto Go>

> **Regla de tamaño:** mantener este archivo **< 12 KB** (nunca superar 24 KB para evitar truncamiento en Antigravity). No agregar `@`-imports masivos hacia `docs/`.

## 1. Perfiles de arquitectura activos

Este proyecto sigue las convenciones centralizadas de **`engineering-standards`**:
- **Obligatorio:** `go-core`
- **Perfil:** `go-backend-patterns` *(para multi-tenancy, WebSockets, SSR `templ+HTMX` o ETL streaming — omitir si no aplica)*
- **Híbrido (si convive con Django):** `django-go-hybrid`

> Si falta alguna skill en tu máquina, instala/actualiza `engineering-standards` una sola vez (`./install.sh` o `engineering-standards-sync`).

## 2. Identidad del proyecto

- **Dominio:** <1–2 líneas explicando qué resuelve el proyecto>
- **Tipo:** <API REST (`chi + huma/v2`) / Gateway WS / Worker / Monolito `templ + HTMX`> · <Multi-tenant (schemas Postgres) / Single-tenant>
- **Stack:** Go `1.24+`, `pgx/v5` + `sqlc`, PostgreSQL 17 + PostGIS/pgvector, `golangci-lint`, Docker `distroless`
- **Binarios (`cmd/`):** `<api>`, `<worker>`, `<ws>`, `<cli>`
- **Rama base de PRs:** `<stable | main>`
- **Módulos reales (`internal/`):** `<platform>`, `<module1>`, `<module2>` *(no asumir módulos fuera de esta lista)*

## 3. Overrides y excepciones locales

*(Listar únicamente donde este proyecto difiere temporal o permanentemente de `engineering-standards`. Si no hay overrides, borrar ítems innecesarios.)*

- **Base de datos / pool:** `<ej. MaxConns=8 por instancia sobre max_connections=80>`
- **Infra específica:** `<ej. Cloud Run sin Redis usando LISTEN/NOTIFY | Proxmox detrás de Nginx>`

## 4. Comandos frecuentes

```bash
# Levantar entorno local (DB + servicios)
docker compose -f docker-compose.dev.yml up -d

# Tests con detector de carreras
go test -race -count=1 ./...

# Linter y chequeo estático
golangci-lint run ./... && go vet ./...

# Regenerar código SQL tipado
sqlc generate

# Migraciones (solo en proyectos 100 % Go; en híbridos migra Django)
go run ./cmd/cli migrate up
```

## 5. Mapa de documentación de negocio (lectura dirigida)

| Necesitas entender... | Leer |
|---|---|
| Visión general, dominio, stack, auth/roles e infra | `docs/00-project.md` |
| Índice de módulos y dependencias | `docs/apps/README.md` |
| Reglas de negocio y endpoints de un módulo | `docs/apps/<modulo>.md` |
| Flujos transversales | `docs/domain/<tema>.md` |
| Integraciones externas y contratos con repos hermanos | `docs/integrations/<integracion>.md` |
| Bugs conocidos, quirks intencionales y deuda técnica activa | `docs/debt.md` |
| Secretos, staging, costos, alertas y runbooks | `docs/ops/` |

## 6. Reglas de mantenimiento del repositorio

- Al modificar un módulo, actualizar `docs/apps/<modulo>.md` **en el mismo commit**.
- Al tocar migraciones, `.env.template`, Dockerfile o scripts de deploy, actualizar el runbook en `docs/ops/runbooks/` **en el mismo commit**.
- Antes de "corregir" un comportamiento extraño del negocio, revisar `docs/debt.md`.
- Nunca imprimir, copiar ni adjuntar valores reales de secretos (`.env`, `.env.staging`, `.env.production`).
- Nunca ejecutar `git commit`, `git push` ni abrir PRs sin pedido explícito del usuario.
