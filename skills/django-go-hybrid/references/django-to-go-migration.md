# Homólogo Completo Django → Go y Playbook de Migración

> Referencia de [`django-go-hybrid`](../SKILL.md). Tabla de equivalencias 1-a-1 para diseñar sistemas homólogos en Go o planificar migraciones progresivas sin big-bang.

---

## 1. Tabla Homóloga Completa (Django → Go)

| Capa / Funcionalidad | Estándar Django (`django-core` / `api-saas` / `monolith`) | Homólogo oficial Go (`go-core` / `go-backend-patterns`) | Mejora / Tradeoff principal |
|---|---|---|---|
| **Runtime & Server** | Python 3.13/3.14 + Gunicorn (WSGI) o Daphne (ASGI) | Go 1.24+ binario estático + `net/http` (`http.Server` con timeouts) | RAM `-75% a -90%`, cold start `<250 ms`, sin GIL. |
| **Routing & API REST** | `SimpleRouter` + `GenericViewSet` + `drf-spectacular` | `chi/v5` + `huma/v2` (OpenAPI 3.1 automático desde structs) | Validación tipada en compilación; más boilerplate que DRF en CRUD simple. |
| **Proyección dinámica** | `django-restql` (`?query={...}`) + `DeferUnrenderedColumns` | DTOs explícitos por endpoint o proyector AST/FieldMask acotado | Elimina magia dinámica; si un front usa `restql`, se debe adaptar o implementar parser. |
| **ORM, SQL & Filtros** | Django ORM + `AutoEagerLoadingMixin` + `django-filter` | `pgx/v5` + `sqlc` + `squirrel` (solo filtros dinámicos) | Cero N+1 oculto, `1–4` SQL por request; requiere escribir SQL explícito. |
| **Multi-tenancy** | `django-tenants` (`TenantMainMiddleware`, `schema_context`) | `Host` middleware + caché `Domain` + `SET LOCAL search_path` | `SET LOCAL` es seguro en rollbacks y compatible con PgBouncer. |
| **Modelo `BaseV3`** | PK `uuid7`, `id_as_code` (advisory lock), `FieldTracker`, soft-delete | `BaseEntity` struct + `uuid.NewV7()` + `SEQUENCE` nativa + Outbox | Elimina `full_clean` y locks por fila; las reglas de negocio pasan al servicio. |
| **Búsqueda Postgres** | `PostgresSearchFilter` (`tsvector`, `pg_trgm`) + `pgvector` | SQL directo con `GIN`/`pg_trgm` + `pgvector-go` (`HalfVector`) | Control exacto del plan HNSW/GIN sin sorpresas del ORM. |
| **Auth, JWT & RBAC** | `simplejwt` (HS256/ES256) + `HasRolePermission` (`operation_id`) | `golang-jwt/jwt/v5` + middleware RBAC por `OperationID` con caché | Verificación en microsegundos; lógica de acceso explícita por ruta. |
| **WebSockets** | `channels` + `djangochannelsrestframework` + Redis/`InMemory` | `coder/websocket` + Hub concurrente + `pg_notify`/`LISTEN` | Miles de sockets en `<64 MiB` y multi-réplica sin Redis. |
| **Panel / Monolito SSR** | Django Templates + HTMX + Bootstrap 5 + `AjaxDatatableView` | `a-h/templ` + HTMX + Bootstrap 5 + `embed.FS` + JSON endpoint | Templates tipados en compilación; menor productividad inicial que `ModelForm`. |
| **Caché & Throttling** | `LocMemCache` / `django-redis` + DRF Throttles | `x/time/rate` / `ristretto` (en memoria) o tabla Postgres para cuotas | Mismo criterio de cuotas persistentes en BD si no hay Redis. |
| **Tareas y Jobs** | `google-cloud-tasks` + `manage.py` commands | `cloud.google.com/go/cloudtasks` + binario único `spf13/cobra` | Un solo binario de ~25 MB ejecuta todos los Cloud Run Jobs. |
| **Excel & ETL** | `polars` + `COPY` + `xlsxwriter` (`constant_memory`) | `xuri/excelize/v2` (`StreamWriter`) + `pgx.CopyFrom` + `archive/zip` | Streaming constante en RAM sin pasar por Python ni archivos temporales en disco. |
| **PDF & Emails** | `WeasyPrint` + `django-mjml` (Node.js) + `anymail` (Brevo) | `templ` → Gotenberg (PDF) + MJML precompilado en build + Brevo HTTP | Elimina Node.js del worker; PDF CSS3 sigue requiriendo un motor browser/Gotenberg. |
| **IA & Documentos** | `google-genai` + `langchain-text-splitters` + `pymupdf` | `google.golang.org/genai` + splitter propio + `pdftotext`/sidecar | Paridad total en Gemini; extracción PDF compleja sigue mejor en Python (`pymupdf`). |
| **Tests & Linter** | `pytest` + `factory-boy` + `freezegun` + `ruff` | `go test -race` + `testcontainers-go` + `Clock` + `golangci-lint` | Compilación y suite con detector de carreras en segundos. |
| **Contenedores** | Python slim + `uv` + `apt` (`~1,5–2,5 GB`) | Multi-stage `CGO_ENABLED=0` + `distroless/static` (`~20–35 MB`) | Menor almacenamiento en Artifact Registry y despliegues más rápidos. |

---

## 2. Playbook de Migración Progresiva (6 Fases)

Para migrar módulos desde Django hacia Go sin detener el negocio ni hacer reescrituras *big-bang* (coordinado con [`dev-planning`](../../dev-planning/SKILL.md) en etapas ≤ 2 semanas):

### Fase 1 — Baseline medido y criterios de aceptación
- Medir en staging antes de escribir código Go: latencia `p50`/`p95`, RSS pico de RAM, número de sentencias SQL, conexiones activas y costo diario en Cloud Run / Cloud SQL.
- Definir criterio cuantitativo de éxito (ej. *"bajar RAM de 8 GiB a ≤ 512 MiB manteniendo 0 diferencias en tablas derivadas"*).

### Fase 2 — Contrato compartido y cimientos Go
- Levantar esqueleto `go-core` (`config`, `pgxpool` acotado, `slog`/OTel, `auth` JWT compatible, middleware `Host` → tenant).
- Configurar CI para validar `sqlc` contra el esquema migrado por Django.

### Fase 3 — Implementación en paralelo + Oráculos de paridad
- Construir el endpoint/worker/job en Go sin redirigir tráfico de producción todavía.
- **Pruebas de equivalencia obligatorias:**
  - *APIs:* comparar JSON campo por campo, status codes y headers contra la respuesta de Django con las mismas fixtures.
  - *Excel/Archivos:* comparar hojas, encabezados, tipos de celda y multiconjunto de filas.
  - *Jobs ETL:* correr modo `--dry-run` o contra base copia comparando conteos e invariantes fila a fila.

### Fase 4 — Shadow / Canary en Staging
- Ejecutar ambos caminos en staging; en endpoints `GET` idempotentes se puede comparar tráfico espejo (*shadow traffic*).
- Validar bajo carga (Locust/k6) que `pgxpool` no incremente CPU ni conexiones activas en Cloud SQL.

### Fase 5 — Cutover gradual y Rollback instantáneo
- **Servicios HTTP/WS:** cambiar rutas progresivamente en el URL Map / Nginx o usar `--no-traffic` + `update-traffic` en Cloud Run (10 % → 50 % → 100 %).
- **Cloud Tasks / Jobs:** apuntar la cola o scheduler al worker/CLI Go manteniendo la versión Django lista para revertir en 1 comando sin tocar migraciones de BD.

### Fase 6 — Descomisionamiento
- Tras 7–14 días limpios en producción (logs sin 5xx ni alertas operativas), eliminar el endpoint/comando legado en Django, limpiar dependencias obsoletas y actualizar `docs/` del repositorio.
