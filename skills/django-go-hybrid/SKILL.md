---
name: django-go-hybrid
description: >-
  Guía oficial de arquitectura híbrida Django + Go y migraciones progresivas Django → Go para mejorar
  rendimiento, concurrencia, uso de memoria y costos en Cloud Run / Proxmox. Cubre matriz de decisión
  ROI, patrones de integración (Strangler Fig por balanceador, WebSocket Gateway con LISTEN/NOTIFY,
  workers Cloud Tasks I/O-bound, jobs ETL batch), tabla homóloga completa Django → Go y playbook de
  migración en 6 fases. Activar al evaluar introducir Go en un proyecto Django, diseñar servicios
  híbridos o planificar una migración de Django a Go.
---

# django-go-hybrid — Arquitectura Híbrida Django + Go y Migración

Estándar transversal para combinar lo mejor de **Django** (productividad CRUD, ORM/migraciones, admin/panel HTMX) con **Go** (baja RAM, concurrencia I/O, streaming ETL, WebSockets masivos y cold starts mínimos), o planificar migraciones progresivas sin big-bang.

> **Trabajo coordinado:** al implementar el lado Go activar [`go-core`](../go-core/SKILL.md) (y [`go-backend-patterns`](../go-backend-patterns/SKILL.md) si usa multi-tenancy/WS/ETL/SSR); al tocar el lado Django mantener las reglas de [`django-core`](../django-core/SKILL.md) y [`django-api-saas`](../django-api-saas/SKILL.md) / [`django-monolith`](../django-monolith/SKILL.md).

---

## Reglas no negociables de convivencia híbrida

1. **Medir antes de extraer:** nunca mover un endpoint a Go por intuición. Si la saturación es CPU o locks de PostgreSQL, Go contra las mismas queries lentas no resolverá el problema — optimizar SQL/índices/queries primero (`EXPLAIN ANALYZE`, `eager-loading-and-perf.md`).
2. **Django es el dueño único del esquema y las migraciones:** mientras ambos runtimes compartan PostgreSQL, **solo Django** crea y ejecuta migraciones (`makemigrations`/`migrate_schemas`). Go valida sus queries (`sqlc`) en CI contra el esquema generado por Django.
3. **Techo duro de conexiones en `pgxpool`:** Go abre goroutines con costo casi nulo; acotar siempre `MaxConns` por instancia considerando `max_connections` compartidas con API/worker/jobs de Django, y **nunca** retener conexiones DB abiertas durante I/O externo.
4. **Respetar invariantes y efectos secundarios del ORM:** en modelos Django con validación de dominio, `UUIDv7` / `id_as_code` (`pg_advisory_xact_lock`), `FieldTracker` o señales (`SignalRegister`), Go solo debe:
   - escribir en **tablas derivadas/analíticas o staging** sin señales complejas, o
   - respetar exactamente los locks/secuencias e informar eventos por **tabla Outbox**, **`pg_notify`** o callback interno a Django.
5. **Contrato único de seguridad y tenant:** Go valida los mismos JWT (HS256/ES256, `exp`, usuario activo, rechazo de tokens restringidos) y resuelve el tenant por `Host` con `USE_X_FORWARDED_HOST=False` y **`SET LOCAL search_path`** en cada transacción.
6. **Cero CGo / FFI dentro del proceso Python:** no compilar librerías Go como `.so` para importarlas desde Django (`ctypes`/`cffi`). Go se integra como **servicio o binario independiente** (HTTP, cola o job). Si hace falta cómputo nativo *in-process*, usar Rust (`PyO3`/`maturin`, como `polars`).

---

## Matriz rápida de decisión (ROI)

| Tipo de carga / componente | ¿Mover a Go? | Patrón recomendado |
|---|---|---|
| WebSockets persistentes (cientos/miles de conexiones) | **Sí (ROI muy alto)** | Gateway `cmd/ws` + Postgres `LISTEN/NOTIFY` |
| Jobs ETL pesados en RAM (>1 GiB, CSV/ZIP grandes, tablas derivadas) | **Sí (ROI muy alto)** | CLI `cmd/cli` + `pgx.CopyFrom` + streaming |
| Workers Cloud Tasks I/O-bound (scraping HTTP, APIs lentas, purga GCS) | **Sí (ROI alto)** | Worker `cmd/worker` (`concurrency=40+`, pool DB pequeño) |
| Descargas Excel >50k filas en endpoints WSGI bloqueantes | **Evaluar si satura workers** | Sidecar Go streaming (`excelize`) detrás del balanceador |
| CRUDs estándar, aprobaciones, flujos de dominio complejo | **No** | Mantener en Django/DRF (`django-core`) |
| Panel interno HTMX / ERP server-rendered | **No** (salvo migración total) | Mantener en Django (`django-monolith` / `internal-panel`) |
| Scraping con navegador real anti-bot (Playwright/reCAPTCHA) | **No** | Mantener en Python (`playwright-stealth`) |
| Generación PDF CSS3 complejo (`WeasyPrint`) o Excel ya rápido (`Polars`) | **No** | Mantener en Django (o sidecar Gotenberg si se migra todo) |

---

## Mapa de referencias (`references/`)

| Si necesitas... | Leer archivo |
|---|---|
| Decidir qué extraer, diagnosticar cuellos de botella y elegir 100 % Go vs híbrido | [references/decision-and-bottlenecks.md](references/decision-and-bottlenecks.md) |
| Implementar los 4 patrones de integración, Auth/Tenant compartido y Outbox/Signals | [references/integration-patterns.md](references/integration-patterns.md) |
| Consultar el homólogo completo Django → Go y el playbook de migración en 6 fases | [references/django-to-go-migration.md](references/django-to-go-migration.md) |
