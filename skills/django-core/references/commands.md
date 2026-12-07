# Management Commands — Guía de Implementación

Convenciones para escribir management commands seguros, idempotentes, multi-tenant y resilientes a timeouts o APIs externas inestables.

---

## 1. Estructura base

Todo comando hereda de `BaseCommand`. `handle()` solo valida opciones y despacha a métodos privados (`_handle_<modo>`); **nunca contiene lógica de negocio directa**.

```python
import logging

from django.core.management.base import BaseCommand

logger = logging.getLogger(__name__)


class Command(BaseCommand):
    help = "Descripción concisa del propósito y modos de operación del comando."

    def add_arguments(self, parser):
        parser.add_argument(
            "--item-pk",
            dest="item_pk",
            default=None,
            help="PK de un registro específico. Omitir para modo batch.",
        )
        parser.add_argument(
            "--dry-run",
            action="store_true",
            help="Simula la ejecución sin modificar datos.",
        )

    def handle(self, *args, **options):
        item_pk = options.get("item_pk")
        if item_pk:
            self._handle_single(item_pk, dry_run=options["dry_run"])
        else:
            self._handle_batch(dry_run=options["dry_run"])

    def _handle_single(self, item_pk: str, *, dry_run: bool) -> None: ...
    def _handle_batch(self, *, dry_run: bool) -> None: ...
```

**Reglas estructurales:**
- `logger = logging.getLogger(__name__)` siempre a nivel de módulo.
- **Imports diferidos** de modelos y services dentro de los métodos (evita imports circulares en arranque y asegura el schema correcto en multi-tenant).
- La lógica de negocio no trivial vive en un `services/` con un método `run()` que retorna un resultado estructurado (`to_dict()`), no inline en el comando.

### Convenciones de salida (`stdout` / `stderr`)

| Uso | Método |
|---|---|
| Progreso / informativo | `self.stdout.write("mensaje")` |
| Resultado exitoso | `self.stdout.write(self.style.SUCCESS("mensaje"))` |
| Advertencia no fatal | `self.stdout.write(self.style.WARNING("mensaje"))` |
| Error fatal / ítems fallidos | `self.stderr.write(self.style.ERROR("mensaje"))` |

Usar `logger.info`/`warning`/`exception` durante el procesamiento por ítem y reservar `self.stdout`/`stderr` para el progreso general y el resumen final.

---

## 2. Procesamiento batch e idempotencia

### Batch con `iterator()` y recolección de errores

```python
def _handle_batch(self) -> None:
    from miapp.models import MiModelo

    items = MiModelo.objects.filter(processed_at__isnull=True)
    total = items.count()
    self.stdout.write(f"Items a procesar: {total}")

    errors: list[dict[str, str]] = []
    for index, item in enumerate(items.iterator(chunk_size=1000), start=1):
        try:
            logger.info("mi_command: processing pk=%s (%d/%d)", item.pk, index, total)
            item.process()
        except Exception as exc:  # noqa: BLE001
            logger.warning("mi_command: error pk=%s (%d/%d) — %s", item.pk, index, total, exc)
            errors.append({"pk": str(item.pk), "error": str(exc)})

    if errors:
        self.stderr.write(self.style.ERROR(f"Finalizado con {len(errors)} error(es): {errors}"))
    else:
        self.stdout.write(self.style.SUCCESS(f"Completado — {total} procesados, 0 errores."))
```

- Usar siempre `queryset.iterator(chunk_size=1000)` para colecciones grandes.
- Nunca abortar el batch entero por un ítem fallido: registrar en `errors` y continuar.

### Seed commands idempotentes

Para comandos de seed (`create_data`, `create_client`, `seed_<entidad>`):
- Usar siempre `get_or_create(..., defaults={...})`, agrupando por entidad en métodos `_create_<entidad>()`.
- Reportar `"creado"` vs `"ya existe"` para visibilidad en re-ejecuciones.

---

## 3. Multi-tenancy (`schema_context` vs `tenant_context`)

1. **Operaciones sobre schema `public`:** envolver en `with schema_context("public"):`.
   - **Seguridad `django-tenants` ≥ 4.0.6:** crear, mover o borrar un `Client` o `Domain` solo está permitido desde `public` o desde el schema del propio tenant (desde otro tenant lanza `PermissionDenied`, cerrando GHSA-rmj3-rwfx-x6r2). Envolver cualquier operación administrativa en `schema_context(get_public_schema_name())`.
2. **`tenant_context(tenant)` vs `schema_context(schema_name)`:** `schema_context` solo cambia `search_path` e instala un `FakeTenant`. Si cualquier código del tenant lee `get_current_client()`, `for_tenant()` o señales que estampan el `Client`, usar **siempre `tenant_context(tenant)`** con la instancia real de `Client`.
3. **Un schema roto no aborta a los demás:** al recorrer tenants (`exclude(schema_name__in=["public", "localhost"])`, aceptar `--tenant a,b` para acotar), envolver cada tenant en `try/except`, registrar con `logger.exception` + `stderr` y continuar con el resto; al final informar `"N tenant(s) con error"`.
4. **Encadenamiento documentado:** si un comando depende de haber corrido otro antes (ej. evaluar alertas después del sync de cifras), documentar orden y consecuencias en el runbook/checklist de producción.

```python
from django_tenants.utils import get_tenant_model, tenant_context


def _handle_all_tenants(self, tenant_filter: list[str] | None = None) -> None:
    TenantModel = get_tenant_model()
    qs = TenantModel.objects.exclude(schema_name__in=["public", "localhost"])
    if tenant_filter:
        qs = qs.filter(schema_name__in=tenant_filter)

    failed = 0
    for tenant in qs.iterator():
        try:
            with tenant_context(tenant):
                from miapp.services.processor import ProcessorService

                ProcessorService().run()
        except Exception:  # noqa: BLE001
            failed += 1
            logger.exception("mi_command: error en tenant=%s", tenant.schema_name)
            self.stderr.write(self.style.ERROR(f"Error en tenant '{tenant.schema_name}'"))

    if failed:
        self.stderr.write(self.style.ERROR(f"{failed} tenant(s) con error."))
```

---

## 4. `GOOGLE_ENABLE_SERVICES`, `--enqueue`, dedupe y round-robin

- **Variante A (fallback local + `--enqueue`):** por defecto ejecuta la lógica directo (útil en dev); con `--enqueue` verifica `settings.GOOGLE_ENABLE_SERVICES` (falla claro si es `False`) y despacha a Cloud Tasks.
- **Variante B (cloud-only):** cuando solo tiene sentido distribuir tareas en la nube; verifica `GOOGLE_ENABLE_SERVICES` al inicio de `handle()`.
- **Crons recurrentes con payload constante (`{"tenant": X}`):** Cloud Tasks recuerda nombres de tasks 24 h (ver [gcp-async-and-deploy.md](gcp-async-and-deploy.md)). Pasar `dedupe_window_seconds=CRON_DEDUPE_WINDOW_SECONDS` y exponer `--force` (rechazar `--force` si no se pasó `--enqueue`).
- **Fan-out por entidad (`{pk}`, `{code}`):** dejar el dedupe de 24 h por defecto; si se re-ejecuta cada noche sobre las mismas entidades, incluir `run_date` en el payload.
- **Round-robin entre colas:** cuando hay múltiples credenciales/colas (`queue_config[index % num_queues]`), capturar excepciones por ítem y reportar `enqueued/total`.

---

## 5. Jobs largos: sharding, checkpoints y dos niveles de skip

Un Cloud Run Job tiene `--task-timeout`. Si se corta con `maxRetries > 0`, reinicia desde cero salvo que sea reanudable.

### Sharding entre tasks de Cloud Run

```python
import os


def _task_shard() -> tuple[int, int]:
    return (
        int(os.environ.get("CLOUD_RUN_TASK_INDEX", 0)),
        int(os.environ.get("CLOUD_RUN_TASK_COUNT", 1)),
    )
```

- Repartir fuentes determinísticamente con `items[index::count]` o `zlib.crc32` (nunca `hash()`, que varía por proceso).
- Si se pasa un argumento explícito (ej. `--type X`), solo corre en `index == 0` y las demás tasks salen sin hacer nada (evita trabajo duplicado en ejecuciones manuales sobre jobs multi-task).

### Reanudación (checkpoints)

- Persistir avance cada `N` elementos con `Model.objects.filter(pk=...).update(...)` (evita `full_clean()` de `BaseV3.save()`).
- Retomar solo el mismo snapshot (misma URL dentro de una ventana `RESUME_WINDOW`), nunca un archivo nuevo.
- Contar ítems fallidos como avanzados tras loguearlos (evita bucles infinitos en reintentos).
- Upsert idempotente + flag `--no-resume`.

### Optimización de importaciones masivas

1. **Dos niveles de skip barato (con `--force` para ignorar ambos):**
   - *Nivel archivo:* guardar `ETag` + enviar `If-None-Match` (`304 Not Modified`) y comparar hash del contenido antes de procesar (solo registrar referencia cuando la corrida fue completa, sin `--limit` ni errores).
   - *Nivel unidad:* guardar una firma versionada del input en la fila (ej. `json["csv_sig"]`) y compararla **por lote con una sola consulta**, escribiendo la firma en la misma transacción que los datos.
2. **Reducir overhead ORM:** comparar campos antes de llamar `BaseV3.save()` (evita `full_clean()` innecesario). En importaciones grandes multi-tenant en `public`, acotar `TENANT_LIMIT_SET_CALLS = True` solo a la corrida (no activarlo global sin probar rollbacks).

---

## 6. APIs saturadas, feeds lentos y portales con bloqueo por IP

### Feeds lentos / APIs saturadas

- **Tamaño de página que responda** (no el máximo teórico) expuesto en `--page-size` con `choices`.
- **Reintentar cada página** con backoff y abortar visible si sigue fallando (nunca devolver una lista parcial en silencio).
- **Paralelismo acotado** (`ThreadPoolExecutor(max_workers=3..8)` solo para red — **nunca ORM dentro de hilos**).
- **Encolar mientras se lee** (no esperar a listar 400 páginas antes de encolar la primera): procesar por tramos del más nuevo al más antiguo, partir tramos si se alcanza el tope de resultados de la API, y persistir un `ListingCheckpoint` (ventana, prefijo contiguo de páginas, `next_slot_at` para pacing, latido de 10 min para evitar corridas solapadas, marca de agua). Exponer `--fresh`, `--no-checkpoint`, `--limit`, `--dry-run`.
- **Diagnóstico dedicado:** proveer `check_<fuente>_access` de solo lectura (con `--enqueue` para probar desde la red del worker).

### Navegador (Playwright) y portales que bloquean por IP

- Un solo navegador por job (`--tasks=1`), `--max-retries=0` y `--limit` ajustado al intervalo del scheduler.
- **Saltar y cortar sin pausas largas:** tras `N` elementos bloqueados seguidos (`--max-consecutive-blocks=2`), descartar sesión y terminar la corrida (las pausas largas queman presupuesto facturado y chocan contra rachas de bloqueo). Dejar elementos rechazados al final de la cola por varias horas.
- **Timeouts cortos por descarga**, persistir cada archivo apenas se baja e imprimir una línea por elemento.
- **Tratar el bloqueo total como estado** (`blocked` en checkpoint): evitar abrir el navegador en cada tick salvo una prueba barata periódica cada N horas que reabre el flujo cuando vuelve a pasar.

---

## 7. Comandos destructivos de desarrollo y mantenimiento

Para comandos que borran datos (ej. `delete_tenants` en dev o purgas):
- Comandos solo-dev se niegan a correr si `not (settings.DEBUG or getattr(settings, "TESTING", False))` y **nunca** entran al catálogo de jobs de producción.
- **Ensayo por defecto** (`--execute` / `--apply` requerido para modificar/borrar; `--yes` para omitir confirmación interactiva).
- Imprimir el **nombre de la base de datos conectada** y un resumen de candidatos antes de ejecutar.
- Una transacción por entidad/tenant; código de salida distinto de 0 si alguno falló.
- Al hacer `DROP SCHEMA` en multi-tenant: validar `max_locks_per_transaction >= 1024` y ejecutar `SET CONSTRAINTS ALL IMMEDIATE` antes del `DROP` para evitar errores de triggers diferidos.

---

## 8. Naming y Checklist

| Tipo | Patrón | Ejemplo |
|---|---|---|
| Sync externo / catálogo | `sync_<fuente_o_entidad>` | `sync_exchange_rates.py`, `sync_base_data.py` |
| Operación sobre modelo | `<modelo>_<verbo>` | `quote_run_embeddings.py` |
| Seed / setup | `create_<entidad>` / `seed_<entidad>` | `create_data.py`, `seed_templates.py` |
| Auditoría solo lectura | `audit_<entidad>` | `audit_template_documents.py` |
| Backfill / asignación | `backfill_<entidad>` / `assign_<entidad>` | `assign_default_roles.py` |
| Purga / retención | `purge_<entidad>` / `prune_<entidad>` | `prune_user_login_events.py` |
| Diagnóstico externo | `check_<fuente>_access` | `check_portal_access.py` |

- [ ] `help` claro; `handle()` solo despacha a `_handle_*` sin lógica directa.
- [ ] `logger = logging.getLogger(__name__)` a nivel de módulo; imports de modelos/services dentro de métodos.
- [ ] Batch usa `iterator(chunk_size=1000)` + recolección en `errors = []`.
- [ ] Seed idempotente (`get_or_create`); comandos de escritura/borrado con `--dry-run` / ensayo por defecto.
- [ ] Multi-tenant usa `tenant_context(tenant)` si se lee `Client`, `schema_context("public")` para ops compartidas, y `try/except` por tenant.
- [ ] Guard `GOOGLE_ENABLE_SERVICES` en `--enqueue`; crons recurrentes con `dedupe_window_seconds` + `--force`.
- [ ] Jobs largos soportan sharding (`CLOUD_RUN_TASK_INDEX`) y/o reanudación por checkpoint.
