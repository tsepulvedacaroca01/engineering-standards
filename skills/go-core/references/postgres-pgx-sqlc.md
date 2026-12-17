# PostgreSQL con `pgx/v5`, `sqlc`, `pgvector` y Migraciones

> Referencia de [`go-core`](../SKILL.md). Cubre pooling seguro, `sqlc`, manejo de transacciones, cargas masivas `COPY`, UUIDv7/secuencias, tipos numéricos exactos, búsqueda vectorial/trigramas y migraciones.

---

## 1. Pooling (`pgxpool`) y protección de la base de datos

El recurso más escaso en arquitecturas Cloud SQL pequeñas/medianas es la CPU y el número de conexiones de PostgreSQL (`max_connections`), **no** la RAM del servicio Go.

- Usar siempre `github.com/jackc/pgx/v5/pgxpool`.
- **Dimensionar `MaxConns` conscientemente:** si Cloud SQL tiene `max_connections = 80` y existen API, workers y jobs en paralelo, fijar `MaxConns` conservador por servicio (ej. `4–8` en workers, `8–15` en API) calculando `(MaxConns × max_instances) < 70% max_connections`.
- **Parámetros recomendados:**
  ```go
  cfg.MaxConns = dbMaxConns
  cfg.MinConns = 1 // O 0 en servicios serverless con scale-to-zero frecuente
  cfg.MaxConnLifetime = 30 * time.Minute
  cfg.MaxConnIdleTime = 5 * time.Minute
  cfg.HealthCheckPeriod = 30 * time.Second
  ```
- **Regla de oro anti-saturación:** nunca mantener una transacción (`pgx.Tx`) abierta mientras se ejecutan llamadas HTTP externas, IA (Gemini), envío de correos o lectura/subida de archivos a GCS. Patrón obligatorio:
  1. Validar entrada / leer datos mínimos y **cerrar TX**.
  2. Ejecutar I/O externo (portal, IA, GCS).
  3. Abrir nueva TX corta (milisegundos) para guardar resultado / estado.

---

## 2. `sqlc` + SQL explícito (sin ORMs pesados)

- Preferir **`sqlc`** para el 90 % de las queries: genera código Go tipado en compilación desde `.sql` validados contra las migraciones reales.
- **Consultas dinámicas (filtros complejos o listados multi-criterio):** usar un query builder ligero (`Masterminds/squirrel` con `PlaceholderFormat(squirrel.Dollar)`) o SQL parametrizado con filtros opcionales en `sqlc` (`WHERE (@status::text = '' OR status = @status)`), **jamás** concatenar strings en SQL.
- **Prevención de N+1 por diseño:** usar `JOIN`s, `CTE`s y `json_agg` / `ARRAY_AGG` en SQL para traer entidades y relaciones en **1–2 roundtrips** en lugar de lazy loading.
- **Paginación sin `COUNT(*)` pesado:** en tablas grandes usar `LIMIT $1 + 1` (para saber si hay página siguiente) o `COUNT(*) OVER()` solo cuando la UI exija el total exacto y los filtros estén indexados.

---

## 3. Transacciones, `UUIDv7`, Secuencias y Cargas Masivas (`COPY`)

- **`TxManager` explícito:** encapsular `BeginTx` + `defer tx.Rollback(ctx)` + `tx.Commit(ctx)` en un helper compartido que permita propagar la TX dentro del `ctx` (o pasar el `Querier` transaccional `q.WithTx(tx)` al repositorio).
- **PKs `UUIDv7`:** generar el UUIDv7 en Go (`uuid.NewV7()`) antes del `INSERT` (orden temporal amigable para índices B-Tree de Postgres, sin depender de `SELECT 1` previo de existencia).
- **Códigos legibles (`id_as_code`):** usar **secuencias nativas de PostgreSQL** (`CREATE SEQUENCE ...` + `LPAD(nextval(...)::text, 6, '0')` o trigger/default) en lugar de `pg_advisory_xact_lock` + `SELECT MAX(id)` por tabla — elimina contención y deadlocks bajo inserción paralela.
- **Cargas masivas (`pgx.CopyFrom`):** para ETLs o importaciones (> 500 filas), crear tabla `TEMP TABLE ... ON COMMIT DROP`, cargar vía `tx.CopyFrom(...)` (protocolo binario de Postgres) y hacer `INSERT INTO destino ... ON CONFLICT (...) DO UPDATE SET ...` en una sola sentencia SQL.

---

## 4. Finanzas, PostGIS y `pgvector`

- **Dinero, precios y porcentajes:** prohibido usar `float64` para cálculos monetarios o tributarios (IVA, UF, totales). Usar `github.com/shopspring/decimal` mapeado a `NUMERIC(18, 6)` en PostgreSQL.
- **Búsqueda léxica y trigramas:** aprovechar `tsvector` (`GIN`) y `pg_trgm` (`%` / `word_similarity` con índices GIN `gin_trgm_ops`) directamente en `.sql` de `sqlc`.
- **Vectores (`pgvector`):** usar `github.com/pgvector/pgvector-go` (`pgvector.HalfVector` para columnas `halfvec(512)`/`halfvec(1536)`) con operador coseno `<=>` y `ORDER BY embedding <=> $1 LIMIT $2` para que PostgreSQL utilice el índice **HNSW** (evitar filtros previos que invaliden el plan HNSW sin probar `EXPLAIN ANALYZE`).
- **Geoespacial (PostGIS):** `github.com/twpayne/go-geom` o `ST_AsGeoJSON` / `ST_MakePoint` directo en SQL.

---

## 5. Migraciones SQL (`goose` o `atlas`)

- Toda migración es SQL explícito versionado en `migrations/` (`0001_initial.sql`), con sección `-- +goose Up` y `-- +goose Down` (o estrategia forward-only segura).
- En proyectos **100 % Go**, el binario `cli migrate up` ejecuta las migraciones antes de desplegar servicios.
- En proyectos **híbridos Django + Go**, **Django conserva el ownership exclusivo de las migraciones**; Go jamás modifica el esquema directamente (ver `django-go-hybrid`).
- Índices grandes en producción siempre con `CREATE INDEX CONCURRENTLY IF NOT EXISTS` (fuera de transacción en `goose`: `-- +goose NO TRANSACTION`).
