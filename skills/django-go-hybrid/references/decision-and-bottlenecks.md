# Diagnóstico de Cuellos de Botella y Matriz de Decisión (Django vs Go)

> Referencia de [`django-go-hybrid`](../SKILL.md). Guía para decidir con evidencia medida cuándo mantener Django, cuándo introducir Go en arquitectura híbrida y cuándo iniciar un proyecto 100 % en Go.

---

## 1. Diagnóstico obligatorio antes de introducir Go

Todo proyecto Django que evalúe incorporar Go debe responder primero **dónde está el cuello de botella real**:

1. **¿Es la base de datos (CPU, IOPS, falta de índices, `N+1`, `COUNT(*)` o `SET search_path`)?**
   - Medir `EXPLAIN ANALYZE`, `pg_stat_activity`, `num_backends` y utilización de CPU en Cloud SQL.
   - Si la BD está al 90–100 % de CPU por queries lentas, **Go no resuelve el problema** (solo acelerará el envío de más queries y puede agravar la saturación). Resolver primero índices, SQL plano, `TENANT_LIMIT_SET_CALLS` o tamaño de instancia.
2. **¿Es memoria / CPU de aplicación Python o concurrencia limitada?**
   - Señales típicas donde Go aporta mejora inmediata (`5–10x` en RAM y `4–10x` en concurrencia):
     - Jobs batch que requieren `4–8 GiB` de RAM por mantener diccionarios/estructuras Python de cientos de miles de filas.
     - Workers WSGI/ASGI (`concurrency=6–8`, `2 GiB` RAM) saturados esperando respuestas de APIs externas lentas (`10–30 s` por tarea).
     - WebSockets manteniendo vivas instancias pesadas de `2 GiB` todo el día y consumiendo cupos HTTP de la API.
     - Monolito Gunicorn WSGI síncrono con pocos workers bloqueados por exportaciones o proxies I/O largos.
3. **¿Es un job de baja frecuencia acoplado al dominio?**
   - Jobs batch que corren **1–2 veces al día en `< 1 min`**, cuyo trabajo efectivo es SQL o unas pocas llamadas HTTP y que comparten reglas críticas de negocio con Django (facturación, redondeos `Decimal`, congelamiento o alertas operativas), **se mantienen en Django**: extraerlos a Go solo ahorraría segundos de arranque (centavos al mes) a cambio de duplicar reglas y abrir riesgo de divergencia silenciosa.

---

## 2. Escenarios por perfil de proyecto Django

### Perfil A — SaaS API Multi-tenant + ASGI + Workers I/O + ETL masivo
- **Veredicto:** **Alto candidato a arquitectura híbrida progresiva.**
- **Orden recomendado de extracción por ROI:**
  1. **WebSocket Gateway Go (`cmd/ws`):** libera instancias ASGI de la API, evita 503 por concurrencia HTTP y habilita broadcast multi-réplica vía `LISTEN/NOTIFY` sin pagar Redis/Memorystore.
  2. **Jobs Batch/ETL Go (`cmd/cli`):** reemplaza comandos de sincronización masiva, parseo ZIP/CSV de cientos de MB, tablas derivadas y purga paralela de buckets.
  3. **Worker HTTP I/O-bound (`cmd/worker`):** absorbe tareas de Cloud Tasks de alto tiempo de espera externo manteniendo un `pgxpool` pequeño para las escrituras breves.
  4. **Endpoints de lectura analítica (opcional):** solo si tras optimizar SQL la serialización DRF sigue dominando el p95.

### Perfil B — Monolito Server-Rendered (Gunicorn WSGI + HTMX + DataTables)
- **Veredicto:** **Mantener en Django por defecto** si el gasto en Cloud Run es bajo frente a Cloud SQL y las descargas pesadas ya usan `COPY + Polars + xlsxwriter` (`constant_memory`).
- **Cuándo sí justifica extraer piezas a Go en un monolito:**
  - Cuando exportaciones masivas (>50–100k filas) o proxies de documentos/APIs externas (>5–10 s) bloquean workers síncronos de Gunicorn bajo concurrencia alta (`502/503` o escalado costoso).
  - Cuando jobs diarios/mensuales sobre tablas históricas de millones de filas superan los límites de memoria o timeout de Python.
  - Cuando se incorpore tiempo real (notificaciones live o dashboards streaming) sin querer migrar todo el monolito de Gunicorn WSGI a Daphne ASGI.

---

## 3. Cuándo iniciar un proyecto **100 % en Go** desde el día 1

Elegir el stack completo Go (`go-core` + `go-backend-patterns`) en proyectos nuevos cuando se cumpla la mayoría de estas condiciones:

- Alta concurrencia esperada, baja latencia estricta (`p95 < 50 ms`), streaming/WebSockets centrales o ingesta ETL intensa desde el inicio.
- Dominio bien acotado donde no se necesita el ecosistema de admin automático de Django ni librerías Python exclusivas (`WeasyPrint` complejo, `playwright-stealth`, ecosistema científico/ML Python).
- Prioridad en costo operativo mínimo en Cloud Run (contenedores de ~25 MB, cold starts <250 ms, `128–256 MiB` RAM).

Elegir **Django** desde el día 1 (con puerta abierta a híbrido Go) cuando la prioridad es velocidad de entrega de reglas de negocio complejas, CRUDs extensos, formularios HTMX/DataTables o integraciones Python-first.
