# GCP, Servidores Web, Async sin Redis, Estáticos y Deploy

Esta guía define los estándares de infraestructura y ejecución en Google Cloud Platform (Cloud Run, Cloud Tasks, Cloud Run Jobs, Cloud Scheduler, Cloud SQL, Secret Manager, GCS y Artifact Registry).

---

## 1. Servidor web: Gunicorn WSGI vs Daphne ASGI

### Regla condicional

| Arquitectura del proyecto | Servidor estándar | Por qué |
|---|---|---|
| **100 % HTTP síncrono** (REST API sin WebSockets, o monolito HTMX sin Channels) — **default** | **Gunicorn (WSGI)** con workers síncronos (`--workers N`) | Bajo ASGI (Daphne), Django ejecuta toda vista síncrona dentro de `sync_to_async(thread_sensitive=True)`, lo que serializa todas las requests en **un único hilo por proceso**. Síntoma real medido en Cloud Run: CPU al 40–45 % con p95/p99 de 15–25 s. Con Gunicorn (procesos independientes), el paralelismo real entre cores redujo p50 de 1.100 ms a 490 ms y máx de 7.200 ms a 1.500 ms. |
| **WebSockets delegados a gateway dedicado** (p. ej. Go + PostgreSQL `LISTEN/NOTIFY` sin Redis) | **Gunicorn (WSGI)** con `--worker-class gthread` y `CONN_MAX_AGE = 0` | Django vuelve a atender 100 % HTTP sin carga de sockets largos. Dimensionar exactamente **`max_instances × workers × threads <= max_connections`** de la BD para no agotar conexiones. |
| **WebSockets / Django Channels servidos por Django** (`CHANNEL_LAYERS` + `consumers.py` + `websocket_urlpatterns`) | **Daphne (ASGI)** | Gunicorn WSGI no sirve WebSockets. Si bajo carga HTTP aparece el síntoma de cola de un solo hilo, separar en **dos servicios** (recomendación oficial de Channels): Gunicorn para HTTP y Daphne solo para `/ws/...`. No separar sin medir primero. |

> **Paridad estricta del comando del servidor:** mantener exactamente el mismo comando Gunicorn WSGI (sin referencias heredadas a ASGI/Daphne/Uvicorn) en `Dockerfile`, scripts de despliegue y `docker-compose.production.yml` cuando Django no sirva WebSockets directamente.

### Dimensionamiento en Cloud Run y `CONN_MAX_AGE`

- **`--concurrency` vs `GUNICORN_WORKERS`:** cada worker síncrono atiende una request a la vez. Mantener `--concurrency` cercano al número de workers (ratio ~2:1 para absorber I/O wait; ej. `--cpu=2`, `GUNICORN_WORKERS=4`, `--concurrency=8` para API; `--cpu=1`, `GUNICORN_WORKERS=2` para worker de Cloud Tasks).
- **`CONN_MAX_AGE` (condicional según límites de Cloud SQL):**
  - **`CONN_MAX_AGE = 0`** cuando la instancia Cloud SQL tiene `max_connections` apretado compartido entre API, worker y jobs (ej. `db-g1-small` con `max_connections = 80`), evitando que conexiones ociosas agoten el cupo.
  - **`CONN_MAX_AGE = 60`** cuando se ha verificado margen real con `SHOW max_connections;` y `cloudsql.googleapis.com/database/postgresql/num_backends`, eliminando el overhead de handshake por request bajo concurrencia.
  - Activar siempre **`CONN_HEALTH_CHECKS = True`** (Cloud Run desasigna CPU entre requests y una conexión persistente puede cortarse por timeout).
  - **Nunca** subir `CONN_MAX_AGE` ni la concurrencia de una cola sin verificar `max_connections` y CPU de la BD.

---

## 2. Tareas asíncronas en GCP sin Redis (`GOOGLE_ENABLE_SERVICES`)

El estándar en GCP es **Cloud Tasks + Cloud Run Jobs sin Redis** (Celery/Redis solo se mantiene en proyectos legacy existentes). Sin Redis, `CACHES` usa `LocMemCache` (por proceso) y todo estado que deban compartir múltiples instancias vive en PostgreSQL.

### Interruptor maestro y `dispatch_or_run()`

```python
# main/settings.py
GOOGLE_ENABLE_SERVICES = os.getenv("GOOGLE_ENABLE_SERVICES", False) == "True"
```

Usar siempre `dispatch_or_run()` (`main/utils/google_cloud/dispatch.py`) en modelos, viewsets y señales (nunca reimplementar `if settings.GOOGLE_ENABLE_SERVICES:` a mano):

```python
from django.urls import reverse_lazy
from main.utils.google_cloud.dispatch import dispatch_or_run


def dispatch_mi_tarea(instance) -> None:
    dispatch_or_run(
        queue_name="mi-queue",
        target_url=f"{reverse_lazy('mi_worker_endpoint')}",
        payload={"pk": str(instance.pk)},
        label=f"dispatch_mi_tarea pk={instance.pk}",
        local_fn=lambda: ejecutar_mi_tarea(instance.pk),
    )
```

| Parámetro | Comportamiento cuando `GOOGLE_ENABLE_SERVICES=False` |
|---|---|
| Con `local_fn=<callable>` (**Variante A**, default) | Ejecuta `local_fn()` en línea (dev y tests ejecutan la lógica real sin red) |
| Sin `local_fn` (**Variante C**, señales pesadas) | No ejecuta nada (solo `logger.debug`) — evita scraping o emails automáticos al guardar en tests |
| `force_local=True` | Ejecuta `local_fn()` incluso con `GOOGLE_ENABLE_SERVICES=True` — usado dentro del propio worker para evitar bucle worker → worker |

> **Reuso del cliente gRPC:** `trigger_cloud_task` y `trigger_job_task` deben reutilizar un `tasks_v2.CloudTasksClient()` cacheado por proceso con `@functools.lru_cache` (es thread-safe; instanciarlo por request paga canal gRPC + credenciales cada vez).
>
> **Gotcha de settings diferidas:** si `trigger_cloud.py` se importa de forma diferida solo dentro de `GOOGLE_ENABLE_SERVICES=True`, las variables `GOOGLE_CLOUD_PROJECT_ID`, `GOOGLE_CLOUD_QUEUE_LOCATION`, `GOOGLE_CLOUD_JOB_LOCATION`, `GOOGLE_CLOUD_SERVICE_ACCOUNT_EMAIL` y `GOOGLE_CLOUD_RUN_WORKER_URL` no se validan en dev/tests. Confirmar que las cinco existan en `main/settings.py` antes del primer despliegue en GCP.

### ⚠️ Incidente crítico: encolar SIEMPRE dentro de `transaction.on_commit`

Con `ATOMIC_REQUESTS = True` en producción, encolar un Cloud Task de forma síncrona **dentro** de una transacción abierta provoca una carrera real: el worker HTTP (otro proceso, otra conexión) puede recibir la tarea antes de que la transacción haga commit, obtener `DoesNotExist` (404) y perder la tarea.

- **Regla:** `dispatch_or_run()` envuelve `trigger_cloud_task(...)` dentro de **`transaction.on_commit(...)`**. (Si no hay transacción abierta —como en workers con `@transaction.non_atomic_requests`— se ejecuta de inmediato.)
- **Excepción única:** un worker de captura de errores encola **sin** `on_commit` porque la request que falló hace rollback y descartaría el callback.
- **Lock de idempotencia:** liberar el lock ante **cualquier respuesta distinta de 2xx** (no solo `>= 500`), para que un 404 legítimo tampoco bloquee reintentos.
- **En pytest:** los tests que verifican llamadas a `trigger_cloud_task` deben usar `with django_capture_on_commit_callbacks(execute=True):`.

### `trigger_cloud_task` vs `trigger_job_task`

- **`trigger_cloud_task`:** envía un `POST` autenticado con OIDC a un endpoint HTTP de un Cloud Run *Service* (worker view). Ideal para tareas unitarias cortas (<10 min), colas con rate limiting y reintentos automáticos.
- **`trigger_job_task`:** invoca la API `:run` de un Cloud Run *Job* con `container_args=["manage.py", "<comando>"]` para ejecuciones batch aisladas y largas. (Para crons simples, Cloud Scheduler puede llamar `:run` directo sin pasar por Cloud Tasks.)

---

## 3. Worker Views (receptores HTTP de Cloud Tasks)

Los worker views son **function-based views Django puras**, montadas **fuera de `/api/v1/`** (en `main/urls_public.py`) para evitar conflictos con JWT de DRF (Cloud Tasks autentica vía OIDC).

```python
import json
import logging

from django.db import transaction
from django.http import JsonResponse
from django.views.decorators.csrf import csrf_exempt

logger = logging.getLogger(__name__)


@csrf_exempt
@transaction.non_atomic_requests  # usar cuando hace múltiples saves independientes o tareas largas
def sync_entity_by_code(request):
    """Cloud Tasks worker endpoint — procesa una entidad por código."""
    if request.method != "POST":
        return JsonResponse({"error": "Method not allowed"}, status=405)

    try:
        body: dict = json.loads(request.body)
    except (json.JSONDecodeError, ValueError) as exc:
        logger.warning("sync_entity_by_code: invalid JSON body — %s", exc)
        return JsonResponse({"error": "Invalid JSON body"}, status=400)

    code = str(body.get("code", "")).strip()
    tenant = str(body.get("tenant", "")).strip()
    if not code or not tenant:
        return JsonResponse({"error": "'code' and 'tenant' are required"}, status=400)

    logger.info("sync_entity_by_code: processing code=%s tenant=%s", code, tenant)

    try:
        from django_tenants.utils import tenant_context
        from customers.models import Client
        from miapp.models import MiModelo  # import diferido

        client = Client.objects.filter(schema_name=tenant).first()
        if client is None:
            return JsonResponse({"error": f"Tenant '{tenant}' not found"}, status=404)

        with tenant_context(client):
            if MiModelo.objects.filter(ref_code=code).exists():
                return JsonResponse({"success": "already exists"}, status=200)
            result = MiModelo.process_code(code)

        return JsonResponse(result.to_dict(), status=200)
    except Exception as exc:
        logger.exception("sync_entity_by_code: unhandled error code=%s tenant=%s", code, tenant)
        return JsonResponse({"error": str(exc)}, status=500)
```

### Reglas y gotchas de Worker Views

1. **Gotcha `reverse_lazy()` desde contexto de tenant:** los workers se montan en `main/urls_public.py`, pero si una señal o servicio que corre durante un request de tenant (`ROOT_URLCONF = main.urls`) construye `target_url` con `reverse_lazy(...)`, `<app>.urls` **también** debe incluirse en `main/urls.py` o lanzará `NoReverseMatch` en producción.
2. **Dos capas de dedupe (cuando una tarea "no corrió"):**
   - **Capa 1 — Nombre del task en Cloud Tasks:** sin `task_id` explícito, `trigger_cloud_task` hashea `target_url + payload`. Cloud Tasks recuerda nombres por **24 horas** (hasta 9 días en colas legacy) y descarta duplicados con `AlreadyExists` en silencio.
     - *Fan-out por entidad* (`{code}`, `{pk}`): dejar default (24 h); si se repite diariamente, incluir `run_date` en el payload.
     - *Cron recurrente con payload constante* (`{"tenant": X}`): pasar `dedupe_window_seconds=CRON_DEDUPE_WINDOW_SECONDS` (30 min).
     - *Señal repetible sobre misma fila*: pasar `dedupe_window_seconds=EVENT_DEDUPE_WINDOW_SECONDS` (60 s).
     - *Botón explícito del usuario*: pasar `force=True`, que inyecta un `force_id` aleatorio **en el payload** (cambiando tanto el nombre en Cloud Tasks como el hash del body en el worker).
   - **Capa 2 — Candado del worker (`cloud_task_idempotent`):** sin Redis usa `LocMemCache` (solo deduplica dentro de la misma instancia). Si se requiere idempotencia estricta entre réplicas sin Redis, usar un **constraint único en PostgreSQL** (o idempotencia por PK / `UPDATE ... WHERE status='En cola'`).
3. **`dispatch_deadline` (10 min default en Cloud Tasks):** si una tarea supera 10 min, Cloud Tasks la da por fallida y reintenta **mientras la primera sigue corriendo**. Para tareas largas, verificar una marca de corrida en progreso en PostgreSQL y responder `200` al reintento.
4. **Payload autosuficiente y status codes:** incluir en el payload cualquier dato que el worker no pueda re-derivar (sin secretos). Si un paso falla, responder **500** para que Cloud Tasks reintente (nunca `200` con warning). Excepción: un worker que reporta errores responde `200` siempre para no crear bucles infinitos de alertas, y valida firma HMAC en el cuerpo.
5. **Precalentado de VMs externas (ej. Selenoid):** en el dispatcher batch, llamar `ensure_*_running(wait=True)` **una sola vez antes** del fan-out; dentro de cada worker view individual usar `wait=False` y responder **503** si la VM aún está arrancando (fail-fast sin quemar CPU facturada esperando).
6. **Portales externos con límite por IP (403/429/503):** no reintentar dentro de la tarea; levantar `PortalBlockedError`, activar un disyuntor por proceso (enfriamiento de 300 s para 403, 60 s para 429/503), responder **503** y dejar que la cola espere con backoff largo (`--min-backoff=120s`, `--max-backoff=900s`, `--max-attempts=10`). Dimensionar `--max-dispatches-per-second` según el presupuesto del portal, no del worker.

---

## 4. Cloud Run Jobs y Cloud Scheduler

- **Nombres:** Job `<proyecto>-<accion>-job`; Scheduler `<job>-scheduler-trigger`; reemplazos preservados para rollback llevan prefijo `deprecated-` (Cloud Run/Scheduler no permiten renombrar: crear copia, comparar parámetros, borrar original).
- **Schedulers nuevos siempre nacen PAUSADOS:** crear y pausar inmediatamente; ejecutar una corrida manual con `--dry-run` y una corrida controlada antes de ejecutar `gcloud scheduler jobs resume`.
- **`gcloud run jobs execute --args`:** reemplaza la lista completa de argumentos solo para esa ejecución (repetir `manage.py,<cmd>,...`). Rechaza tokens repetidos; si un argumento contiene comas, cambiar el delimitador con `--args="^@^manage.py@cmd@--ids=a,b"`.
- **Salida de red (`--vpc-egress`):**
  - Servicios/jobs que llaman a proveedores con whitelist de IP (ej. Brevo): `--network=default --subnet=default --vpc-egress=all-traffic` tras un Cloud NAT con IP estática reservada.
  - Jobs que necesitan IP dinámica (ej. reputación WAF/reCAPTCHA): `private-ranges-only`.
- **Ventanas sin solape:** escalonar scrapers, syncs de tablas derivadas, precalentado y purgas para que no compitan por CPU de Cloud SQL ni por presupuesto de portales externos.
- **Descarga selectiva a Go (arquitectura híbrida):** si las colas Cloud Tasks están dominadas por espera I/O externa (`10–30 s` por request) o un Cloud Run Job excede `2–4 GiB` de RAM por estructuras Python en memoria (ETL CSV/ZIP, tablas derivadas), evaluar derivar esa cola o job específico a un worker/CLI en Go (`~25 MB`, `pgxpool` acotado) manteniendo a Django como dueño único de migraciones — ver skills `django-go-hybrid` y `go-core`.

---

## 5. Estáticos con hash de contenido, Docker y Deploy

### Estáticos (`HashedStaticStorage` + GCS + Cloud CDN)

- **`static/` solo guarda lo que algo carga** (`{% static %}`, `static()`, `@import`/`url()` en CSS, o rutas dinámicas de librerías como CKEditor). Vigilar que `.gitignore` (reglas `build/` y `lib/`) no ignore archivos dentro de `static/`.
- **Plantillas:** desde Django 4.1, `cached.Loader` viene activo automáticamente si `OPTIONS` no declara `loaders` a mano — no configurarlo manualmente.
- **`HashedStaticStorage`** (`ManifestStaticFilesStorage` con `manifest_strict = False` y `hashed_name` tolerante a referencias rotas de temas de terceros): activado vía `STATIC_HASHING=True` en la etapa `static-build` del Dockerfile y fijado con `ENV STATIC_HASHING=True` en las imágenes de runtime. Así cada revisión de Cloud Run lee su propio `staticfiles.json` local (sin llamar a GCS en runtime) y los rollbacks son 100 % consistentes.
- **Publicación en `cloudbuild.yaml`:** exportar `static_root/` desde una etapa `static-export` (`FROM scratch`) y subir a `gs://$_STATIC_BUCKET/static` con `gcloud storage rsync --recursive --checksums-only` **sin `--delete`** (nunca borrar hasheados de revisiones previas ni de emails enviados):
  1. Hasheados (`nombre.<12 hex>.<ext>`): `Cache-Control: public, max-age=31536000, immutable`.
  2. Sin hash (copias base, plugins): `Cache-Control: public, max-age=3600`.
  3. Excluir `staticfiles.json`.
  - **Las imágenes esperan a `upload-static`:** nunca existe una imagen publicada sin sus estáticos en el bucket.
  - **Nunca poner reglas de ciclo de vida por `age` en el bucket público** (borraría archivos sin cambios aún referenciados por el manifest activo y podría afectar `media/`). En cambio, el bucket temporal de fuentes de Cloud Build (`*_cloudbuild/source/`) sí lleva lifecycle `Delete` a los 7 días.
  - **Cloud CDN:** configurar `CACHE_ALL_STATIC` con `clientTtl=31536000`, `maxTtl=31536000` y `defaultTtl=3600` (el default de CDN sobreescribe `max-age` a 3600).
  - **Trampas Cloud Build / rsync:** escapar `$` literal como `$$` en `cloudbuild.yaml`; `gcloud storage rsync --exclude` rechaza clases `[^...]` y grupos anidados dentro de `(?!...)` → usar `\w+` y probar siempre con `--dry-run`.

### Docker multi-stage y Artifact Registry

- Separar targets por peso/responsabilidad: `builder-python` → `runner` (API liviana), `runner-worker` (agrega Node/MJML si aplica), `runner-browser` (agrega Chromium solo para jobs con Playwright).
- **Orden de capas:** dependencias del SO y `uv` (versión fijada, nunca `latest`) primero; `uv sync` antes del código; `COPY . .` al final.
- **Gotcha `django-mjml`:** `AppConfig.ready()` valida el binario `mjml` al arrancar en **cualquier** proceso si `MJML_CHECK_CMD_ON_STARTUP=True`. Gatearlo con `os.getenv("IS_EMAIL_WORKER") == "True"`, seteado solo en el servicio worker.
- **BuildKit caché y `--provenance=false`:** usar `--cache-from/--cache-to type=registry,mode=max` (sin `mode=max`, no cachea `builder-python`) y **`--provenance=false`** (evita publicar índices OCI con manifests hijos sin tag que rompen las políticas de limpieza).
- **Política de limpieza de Artifact Registry:** conservar últimas N versiones (ej. 20) y borrar >30 días, con regla **`keep-job-images`** (`tagPrefixes: ["job-"]`) y tag móvil `job-<nombre>` aplicado por `deploy-jobs.sh` — los Cloud Run Jobs resuelven su tag en cada ejecución y fallan si su imagen fue purgada. **Nunca** agregar una regla "borrar sin tag".

### Reglas de Deploy seguro

1. **Desplegar siempre desde la rama base en un `git worktree` limpio** (nunca desde una rama de trabajo). Tag de imagen = SHA corto del commit (`<sha>-dirty-...` alerta cambios sin commitear).
2. **Orden estricto:** `check_env_drift.py` → backup on-demand de Cloud SQL (en paralelo con el build, abortar si falla; retener los últimos 3 `^pre-deploy`) → migraciones (`migrate_schemas`) → sync de datos base → deploy paralelo de API y Worker → deploy de jobs (`deploy-jobs.sh`).
3. **Canario:** soportar `--no-traffic` en `deploy.sh` para subir tráfico gradualmente (`--to-revisions=nueva=10,anterior=90`) y comparar tasa de errores/latencia contra la revisión anterior.
4. **Gotcha `gcloud run deploy`:** nunca combinar `--env-vars-file` con `--set-env-vars`/`--update-env-vars`/`--clear-env-vars` (son mutuamente excluyentes). Usar siempre `set -euo pipefail` para que un `| tee` no oculte fallos.

---

## 6. Variables de entorno en Secret Manager

Las variables de producción (y staging) **no viven en archivos `.env.production` locales**: cada variable es un secreto en Secret Manager (`env-<proyecto>-<NOMBRE>` o `env-<proyecto>-<entorno>-<NOMBRE>` cuando staging y prod comparten proyecto), montado por Cloud Run con `--set-secrets`. La aplicación sigue leyendo `os.getenv(...)` sin SDK de Secret Manager.

### Reglas clave

- **Versión fija en cada despliegue (`NOMBRE=secreto:7`, nunca `:latest`):** garantiza que un rollback de revisión en Cloud Run restaure también los valores de entorno de esa revisión.
- **Nada en claro (`--clear-env-vars`):** un mismo nombre no puede coexistir como variable en claro y secreto (`gcloud` falla). Excepciones mínimas de configuración de imagen (ej. `IS_EMAIL_WORKER=True`, `GUNICORN_WORKERS=2`) se pasan con `--set-env-vars` (que reemplaza todo lo demás en claro) junto a `--set-secrets`.
- **Variables vacías:** Secret Manager rechaza payloads vacíos (`INVALID_ARGUMENT`). Una variable vacía no se guarda y el servicio la recibe ausente (el código debe usar `os.getenv("X", "")`).
- **Aislamiento de prefijos entre entornos:** validar que `list_secrets` de producción excluya prefijos de `staging-` (cubrir con test unitario).
- **`check_env_drift.py` obligatorio antes de desplegar:** compara Secret Manager contra el servicio vivo (`OK`, `NEW`, `CHANGED`, `LOST`, `PLAIN`) sin imprimir jamás un valor.
- **Ciclo de vida de una variable nueva:** agregarla en `.env.template` (con valor de desarrollo, **nunca** un secreto real — cubrir con test), en la doc de producción y en Secret Manager (`env_secrets.py set NOMBRE` leyendo por stdin). Destruir versiones viejas innecesarias tras confirmar el deploy (cada versión habilitada tiene costo), pero no la que fije una revisión de rollback.
- **Auditoría y denegación:** activar Data Access logs (`DATA_READ`) sobre Secret Manager excluyendo a la Service Account de Cloud Run, y aplicar política IAM Deny a nivel de organización (las denegaciones prevalecen incluso sobre `roles/owner`).
- **Reglas estrictas para código y agentes de IA:**
  - Los valores nunca viajan por `argv` (visibles en `ps`) ni se imprimen en logs, chats, commits, PRs o tests.
  - Los agentes de IA pueden correr `status`, `flags`, `check_env_drift.py` y `push` en dry-run, pero **nunca** `gcloud secrets versions access` ni adjuntar `.env.production`/`.env.staging` en contexto. Un secreto expuesto en git o en un chat **se rota** inmediatamente.

---

## 7. Seguridad Perimetral, Alertas, Staging y Control de Costos en GCP

Patrones transversales seguros (agnósticos de proyecto/cuenta) para operar Django en Google Cloud sin sorpresas de seguridad ni facturación:

- **Perímetro HTTP (Cloud Armor + IAP):**
  - Aplicar política **Cloud Armor** de rate limiting en producción (ej. 500 req/min por IP) y **allowlist de IP** estricta para staging.
  - Exponer paneles internos (`/panel/`) en un subdominio dedicado detrás de **GCP Identity-Aware Proxy (IAP)** + política Cloud Armor específica, nunca abiertos directamente al público ni reutilizando el mismo host del API si es evitable.
  - Mantener `USE_X_FORWARDED_HOST = False` detrás de GCP Application Load Balancer (no reescribe esa cabecera).
- **Respaldos y seguridad de despliegue:**
  - Ejecutar backup **on-demand de Cloud SQL** antes de aplicar migraciones destructivas o deploys mayores (retener últimos 3 backups `pre-deploy`).
  - Desplegar servicio HTTP y worker en paralelo solo cuando las migraciones ya pasaron y son backward-compatible.
- **Alertas mínimas en Cloud Monitoring (bajo costo):**
  - `job-failed`: fallo en Cloud Run Jobs críticos.
  - `db-cpu`: saturación sostenida de CPU en Cloud SQL (principal cuello de botella en instancias `db-g1-small`/`custom`).
  - `service-5xx`: tasa anómala de respuestas `5xx` en Cloud Run.
  - `email-failed` / alertas operacionales críticas (según el producto).
- **Entorno de staging seguro y económico:**
  - Base de datos propia **apagada por defecto** con auto-apagado (Cloud Scheduler) cuando no se usa.
  - Refresco desde datos **anonimizados** (nunca volcar datos sensibles reales sin anonimizar).
  - Guardia de correos (`StagingGuardEmailBackend`) que solo permite envío a dominios/direcciones explícitamente autorizadas, evitando enviar emails reales a clientes desde staging.
  - Prefijo de secretos diferenciado por ambiente (`env-<proyecto>-staging-*` vs `env-<proyecto>-prod-*`) validado por script antes de desplegar.
- **Higiene de costos:**
  - Política de limpieza en Artifact Registry conservando últimas N versiones y protegiendo tags `job-*` con regla `keep-job-images`.
  - Evitar Memorystore/Redis mientras `LocMemCache` + PostgreSQL cubran el caso de uso.
  - Servicios pesados de uso esporádico (ej. antivirus ClamAV, navegador Chromium) en servicios/jobs dedicados con **scale-to-zero**, nunca en el servicio HTTP principal.
