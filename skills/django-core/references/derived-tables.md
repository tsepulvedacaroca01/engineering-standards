# Tablas Derivadas, Instantáneas y Reportes Pre-calculados

Guía para diseñar lecturas analíticas pesadas (reportes que agrupan o unen tablas de cientos de miles o millones de filas) sin bloquear requests HTTP ni depender de Redis.

---

## 1. Regla fundamental

**Una cifra pesada no se calcula dentro de la request HTTP.** Cuando un reporte agrega tablas grandes, se combinan **dos herramientas complementarias**:

| Herramienta | Qué es | Qué problema resuelve |
|---|---|---|
| **Tabla derivada** | Tabla compacta con la fuente ya agrupada en un grano estable, reescrita por un sync batch | Reduce el costo de **filtros arbitrarios no precalentados** |
| **Instantánea (Snapshot)** | Resultado final de cada acción del reporte persistido en PostgreSQL (JSON tipado), precalentado por un job | Esconde el costo para las **ventanas y filtros habituales** (presets y consultas recientes) |

Usar solo una no alcanza: solo instantáneas deja lentos los filtros nuevos; solo tablas derivadas deja cada ventana fría recomputando agregaciones en la request.

---

## 2. Cómo diseñar una tabla derivada

### 1. Modelo plano (`models.Model`, NO `BaseV3`)

Una tabla derivada que un sync reconstruye no necesita auditoría, `FieldTracker`, `simple_history` ni soft-delete. Las ~10 columnas extra de `BaseV3` triplican el volumen leído por PostgreSQL.

- Heredar de `models.Model` plano (excepción explícita a la regla de `BaseV3`).
- **Denormalizar columnas de filtro del padre** (fecha, tipo, región, moneda, tenant) para evitar unir nuevamente con la tabla fuente masiva.
- Guardar **solo las filas elegibles** para el reporte (ej. registros públicos o activos).
- Definir una **restricción única sobre el grano** (`UniqueConstraint` con `nulls_distinct=False` si alguna dimensión admite `NULL` legítimo) y un **índice sobre el eje de fecha**.

### 2. Las cifras deben ser aditivas (sumables)

- Si cada fila representa un grano que el reporte puede re-agregar con `SUM` / `COUNT` sobre cualquier combinación de filtros, la tabla derivada es candidata válida.
- Si una métrica requiere `COUNT(DISTINCT ...)` a través de grupos que la tabla ya colapsó, **no es sumable**: validar matemáticamente contra la consulta viva antes de diseñar el modelo.

### 3. Mantenimiento por sync batch, NUNCA por signals

- Un paso dedicado dentro del servicio de sync (ej. `sync_derived_tables`) en **una sola transacción**: lee el estado actual, calcula el estado deseado y **escribe solo el diff** (crear / actualizar / borrar).
- **Idempotente:** una segunda ejecución sin cambios escribe 0 filas.
- **Respeta `--dry-run`** y registra contadores (`created`, `updated`, `deleted`) en el modelo de auditoría de corridas (`*SyncRun`).
- **Nunca usar signals `post_save`/`post_delete` por fila:** cada alta masiva pagaría recálculos continuos y los `bulk_create`/`QuerySet.update()` las omitirían.

### ⚠️ Trampa de memoria en syncs grandes: generadores por lote, nunca listas de instancias

Incidente real: tras una carga mensual grande (~202k registros), materializar listas completas de instancias ORM dentro de una única transacción superó los 4 GiB de un Cloud Run Job, el job murió por OOM, hizo rollback y repitió el mismo backlog fallido 3 días seguidos.

- Guardar en memoria **solo las claves** de lo que hay que crear o actualizar.
- Pasar **generadores** a la función `write_rows` para construir e insertar/actualizar instancias en bloques de `BATCH_SIZE` (medido: bajó el pico de memoria en carga completa de 1.102 MB a 757 MB, igual que una corrida sin cambios).

### 4. Desfase explícito y estado visible (nunca mostrar `0` falso)

- Documentar el desfase de frescura en el docstring del modelo y en la doc de la app.
- Exponer un endpoint de estado del último sync (`never_run`, `running`, `failed`, `empty`, `ready`) para que la UI muestre el estado real en lugar de un engañoso `0` o `"sin resultados"` cuando la tabla aún no se sincroniza.

### 5. Única fuente de verdad (sin fallback lento permanente)

- Una vez que producción haya corrido el primer sync, **no dejar un fallback permanente a la tabla fuente**. (Solo se admite un respaldo temporal durante el despliegue inicial anotado para borrarse inmediatamente después del primer sync.)
- Si un filtro concreto no puede responderse desde la tabla derivada (por diseño), ese filtro específico consulta la fuente explícitamente y se cubre con tests.

### 6. Orden obligatorio de jobs

```text
Cargas / Scrapers / Syncs de entrada
  → Sync de tablas derivadas
    → Precalentado de instantáneas (warm)
```

Ejecutar el precalentado antes que el sync congela cifras desactualizadas (o ceros) en las instantáneas.

---

## 3. Instantáneas (Snapshots) en PostgreSQL sin Redis

Cuando no se usa Redis (`CACHES` = `LocMemCache`, que vive por proceso y se vacía en cada cold-start de Cloud Run), **todo dato que deban compartir múltiples instancias vive en PostgreSQL**.

### Flujo de `cached_report(scope, name, compute, *extra)`

1. Busca en `LocMemCache` (rápido dentro del mismo proceso).
2. Busca en la tabla `*ReportSnapshot` en PostgreSQL.
3. Si expiró o no existe, ejecuta `compute()`, persiste el resultado y lo retorna.

**Reglas de diseño de instantáneas:**
- **Vigencias diferenciadas:** ~1 h para instantáneas generadas on-demand por una request; ~26 h para las generadas por el job nocturno de precalentado.
- **Serialización JSON con codec tipado (NUNCA `pickle`):** usar un codec JSON que preserve `Decimal`, `date`, `datetime` y `UUID`, ya que la capa de presentación puede realizar aritmética sobre ellos.
- **Normalización de clave (`report_key`):**
  - Ordenar listas de filtros en el `scope` (`?type=A&type=B` y `?type=B&type=A` producen la misma clave).
  - **Excluir `limit` de la clave** para rankings: calcular y guardar siempre `MAX_RANKING_LIMIT` y recortar en la vista (un top-10 es prefijo de un top-50).
  - Todo parámetro nuevo que cambie el cálculo **debe** entrar en la clave.
- **Función pura única compartida:** el cálculo crudo vive en un módulo `utils/models/<reporte>/reports.py`; tanto el ViewSet como el comando `warm` invocan exactamente la misma función.
- **Precalentado (`*_report_warm`):** correrlo cada madrugada (las ventanas móviles terminan en `"hoy"`, así que las claves rotan a medianoche) y después del sync de tablas derivadas. Precalentar presets del frontend (1/3/6/12 meses) + formas de ventanas móviles consultadas en los últimos 7 días (registradas en una tabla `*ReportUsage`), con tope y presupuesto de tiempo. **No precalentar rangos de fechas fijos.**
- **Sin `pg_advisory_xact_lock` anti-estampida:** cuando una misma request consulta varias claves en paralelo, adquirir locks por clave puede producir interbloqueos (deadlocks).
- **Aislamiento en tests:** usar una fixture que limpie/aísle `LocMemCache` en cada test.

---

## 4. Agregar una dimensión nueva a una tabla derivada con datos

Al añadir una nueva columna de desglose a una tabla derivada ya poblada:

1. **Columna no nula con valor `"unclassified"` distinto de `"none"`:** evita confundir histórico aún no reclasificado con filas donde la dimensión no aplica.
2. **Migración segura y reversible:** un `default` constante en PostgreSQL no reescribe la tabla; quitar la `UniqueConstraint` antigua y crear la nueva (incluyendo la columna) en la misma migración. La operación **reversa** debe consolidar/sumar filas que solo difieran en la nueva columna antes de restaurar la restricción anterior.
3. **Misma derivación que el resto del sistema:** reutilizar la lógica canónica en el `GROUP BY` del sync y medir con `EXPLAIN (ANALYZE)`.
4. **Reconstrucción explícita del histórico:** exponer un flag en el sync (ej. `--reclassify`) que solo actualice filas `"unclassified"` y **conserve filas cuya fuente ya fue purgada**.

---

## 5. Pruebas obligatorias y medición

Una tabla derivada **nunca puede cambiar una cifra**. Toda tabla derivada requiere cuatro verificaciones:

1. **Oráculo de equivalencia en tests:** la lógica antigua vive **en el test como oráculo** (no en producción). Probar sobre un escenario con múltiples dimensiones, monedas, nulos, ventanas vacías y filas excluidas, verificando igualdad en valor **y tipo** (`Decimal` vs `int`).
2. **Pruebas del sync:** creación de filas, montos, idempotencia (segunda corrida = 0 escrituras), borrado de obsoletos, `--dry-run` y contadores.
3. **Verificación de queries (`CaptureQueriesContext`):** confirmar que la vista lee la tabla derivada **sin tocar la tabla fuente masiva** (y que los filtros fuera de diseño sí siguen consultando la fuente).
4. **Diff byte a byte:** antes y después del cambio contra el endpoint real sobre el mismo conjunto de ventanas y filtros (salvo contadores dependientes del reloj).

> **Advertencia sobre mediciones locales:** la base de desarrollo suele ser varias veces más chica y tener mucho mayor cache hit ratio que producción (donde una query de 0,3 s en dev puede tardar 9 s). Cualquier consulta de diagnóstico sobre producción se hace exclusivamente en modo solo lectura (`default_transaction_read_only=on`, `statement_timeout`) con autorización explícita del usuario.

---

## 6. Tablas satélite 1:1 para normalización multimoneda y tipos de cambio

Cuando una entidad principal (`Order`, `Document`, `Item`) almacena campos pesados (`JSON`, vectores `pgvector` HNSW, índices GIN de texto) y necesita mostrar/filtrar/ordenar sus montos en múltiples monedas:

1. **Tabla satélite 1:1 en lugar de columnas mutables en la tabla padre:** evitar actualizar miles de filas de la tabla pesada cada día por variaciones de tipo de cambio. Guardar los montos normalizados (inicial/final o subtotal/total), moneda origen, fecha de referencia, tasas usadas y bandera `is_locked` en una tabla satélite compacta con índices B-tree parciales por moneda.
2. **Congelamiento explícito por ciclo de vida:**
   - Registros abiertos (`is_locked=False`): se refrescan diariamente en **una sola sentencia SQL `UPDATE ... FROM`** contra la tabla de tasas vigentes (idempotente).
   - Registros cerrados o terminales (`is_locked=True`): quedan congelados con la tasa de su fecha de cierre efectivo.
3. **Lectura autoritativa de tasas (sin caché positivo en memoria de proceso):**
   - **Nunca** cachear tasas exactas en `LocMemCache` cuando procesos de cobro/checkout comparan precios entre cotización y confirmación: una actualización SQL directa o desde otra instancia deja datos obsoletos y puede omitir cambios de precio.
   - Mantener **únicamente caché negativo** (fallos o feriados del proveedor externo) y memoización por request en memoria efímera; los endpoints de lectura **nunca** disparan llamadas HTTP síncronas al proveedor cambiario.
4. **Hardening de consultas y exportaciones:**
   - Validar estrictamente rangos numéricos en filtros (`is_finite()`, `>= 0` y cota superior acorde al `DecimalField`).
   - Aplicar `select_related` condicional sobre la tabla satélite (solo cuando la respuesta o el ordenamiento la necesitan).
   - Sanitizar los parámetros de moneda antes de volcarlos a la hoja `Filtros` de exportaciones Excel.
