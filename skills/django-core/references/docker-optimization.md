# Construcción Optimizada de Docker (Local, Producción Cloud Run y Proxmox)

> Convención transversal para construir imágenes Docker pequeñas, rápidas de compilar (máximo aprovechamiento de caché BuildKit), seguras y eficientes en RAM/CPU en los tres entornos habituales: **desarrollo local**, **producción en Cloud Run (GCP)** y **servidores propios / Proxmox**.

---

## 1. `.dockerignore` obligatorio (primera línea de eficiencia)

Un `.dockerignore` incompleto envía cientos de MB al daemon, filtra secretos a la imagen y rompe el caché de capas cada vez que editas un archivo `.md` o corres tests.

```dockerignore
# Control de versiones, IDEs y documentación (editar docs nunca debe invalidar el build)
.git
.github
.idea
.vscode
.cursor
docs
*.md
AGENTS.md
CLAUDE.md

# Entornos locales, secretos y archivos temporales
.venv
venv/
.env
.env.*
secrets/
*.log
*.sql
*.sql.gz
*.dump

# Cachés y artefactos de tests/lint
__pycache__/
*.pyc
*.pyo
.pytest_cache
.ruff_cache
.coverage
htmlcov/
pytest-coverage.txt
pytest.xml

# Archivos generados en runtime
media/
static_root/

# Docker/Compose de otros entornos (no necesarios en la imagen HTTP)
docker/dev
docker/staging
docker/proxmox
docker/production/clamav-scanner
docker-compose*.yml
cloudbuild.yaml
# Si otro Dockerfile compilado desde la raíz copia un script puntual:
# !docker/proxmox/app-nginx/install-brotli.sh
```

> **Regla Cloud Build (`.gcloudignore`):** además de `.dockerignore`, definir `.gcloudignore` con las mismas exclusiones (pero **conservando** `!cloudbuild.yaml`, `!.dockerignore` y `!docker/production/app-django/Dockerfile`) para que `gcloud builds submit .` no suba `.git`, `docs/`, dumps de dev ni cachés. Verificable con `gcloud meta list-files-for-upload`.
>
> **Regla fixtures:** si una data migration vieja usó fixtures en `<app>/fixtures/migrations` ya aplicadas en producción, pueden excluirse en `.dockerignore` documentando cómo restaurarlas si se levanta una BD desde cero.

---

## 2. Anatomía del `Dockerfile` multi-stage de producción

Separar las capas por **frecuencia de cambio** (sistema → dependencias Python → estáticos → código), aislar herramientas pesadas (Node/MJML, Playwright/Chromium) en targets separados y separar paquetes de test/lint (`pytest*`, `ruff`, `freezegun`, `django-extensions`) en `[dependency-groups].dev` para que `--no-dev` los excluya de producción.

```dockerfile
# syntax=docker/dockerfile:1.7

# -----------------------------------------------------------------------------
# ETAPA 1: Builder de Python (compiladores y headers solo viven aquí)
# -----------------------------------------------------------------------------
FROM python:3.14-slim-trixie AS builder-python

WORKDIR /app

# SIEMPRE fijar versión de uv (nunca `:latest`: cada release invalida el caché)
COPY --from=ghcr.io/astral-sh/uv:0.12.24 /uv /uvx /bin/

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    rm -f /etc/apt/apt.conf.d/docker-clean \
    && apt-get update && apt-get install -y --no-install-recommends \
           build-essential \
           libpq-dev \
           git \
           libffi-dev \
           libssl-dev \
           zlib1g-dev \
           libjpeg-dev \
           libwebp-dev

ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never \
    UV_PROJECT_ENVIRONMENT=/opt/venv

# Copiar solo lockfiles antes del código para maximizar cache hit
COPY pyproject.toml uv.lock ./
RUN --mount=type=cache,target=/root/.cache/uv \
    uv sync --frozen --no-dev --no-install-project

# -----------------------------------------------------------------------------
# ETAPA 2: Runtime del sistema (solo librerías compartidas, sin compiladores)
# -----------------------------------------------------------------------------
FROM python:3.14-slim-trixie AS system-base

WORKDIR /app

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    VIRTUAL_ENV=/opt/venv \
    PATH="/opt/venv/bin:$PATH" \
    XDG_CACHE_HOME=/tmp/.cache

# Al retirar `graphviz` / `xfonts-*` / `*-dev`, declarar explícitamente WeasyPrint (Pango + fontconfig + fuente TTF) y libwebp7
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    rm -f /etc/apt/apt.conf.d/docker-clean \
    && apt-get update && apt-get install -y --no-install-recommends \
           ca-certificates \
           libpq5 \
           gettext \
           gdal-bin \
           fontconfig \
           libpango-1.0-0 \
           libpangoft2-1.0-0 \
           libpangocairo-1.0-0 \
           libharfbuzz-subset0 \
           libwebp7 \
           fonts-dejavu-core \
    && mkdir -p /var/cache/fontconfig /tmp/.cache \
    && chmod -R 777 /var/cache/fontconfig /tmp/.cache \
    && fc-cache -f

# Usuario sin privilegios para runtime (chown /app evita PermissionError si alguna librería escribe logs en WORKDIR)
RUN groupadd --system app && useradd --system --gid app --home /app app && chown app:app /app

# -----------------------------------------------------------------------------
# ETAPA 2.bis: Estáticos con hash de contenido en build time
# -----------------------------------------------------------------------------
FROM system-base AS static-build

COPY --from=builder-python /opt/venv /opt/venv
COPY . .

# SECRET_KEY dummy solo para build (no se persiste como ENV ni firma nada real)
RUN SECRET_KEY=build-only-not-a-secret STATIC_HASHING=True \
    python manage.py collectstatic --noinput --ignore=*.map

# Target mínimo para exportar estáticos a GCS en Cloud Build sin bajar toda la imagen
FROM scratch AS static-export
COPY --from=static-build /app/static_root /

# -----------------------------------------------------------------------------
# ETAPA 3: Runner HTTP principal (imagen final liviana)
# -----------------------------------------------------------------------------
FROM system-base AS runner

COPY --from=builder-python /opt/venv /opt/venv
COPY --chown=app:app . .
COPY --from=static-build --chown=app:app /app/static_root /app/static_root

ENV STATIC_HASHING=True
USER app
EXPOSE 8000

# WSGI por defecto (sync). Cambiar a Daphne solo si el proyecto usa WebSockets.
CMD ["gunicorn", "main.wsgi:application", \
     "--bind", "0.0.0.0:8000", \
     "--workers", "2", \
     "--threads", "4", \
     "--worker-tmp-dir", "/dev/shm", \
     "--max-requests", "1000", \
     "--max-requests-jitter", "100", \
     "--timeout", "120", \
     "--access-logfile", "-"]
```

### Targets pesados opcionales (nunca en `runner`)
- **`runner-worker` (MJML / Node.js):** hereda de `system-base`, instala `curl` + Node + `mjml` en una sola capa **antes** de copiar `/opt/venv` y el código (`npm cache clean --force && apt-get purge -y curl`), con `--chown=app:app` y `USER app`.
- **`runner-browser` (Playwright / Chromium):** hereda de `system-base`, copia `/opt/venv`, corre `playwright install --with-deps chromium` con `PLAYWRIGHT_BROWSERS_PATH=/ms-playwright` + `chmod -R a+rX /ms-playwright` **antes** de `COPY --chown=app:app . .`, y corre con `USER app`. Solo se usa en Cloud Run Jobs dedicados.
- **`rm -f /etc/apt/apt.conf.d/docker-clean` antes de `apt-get`:** obligatorio cuando se usa `--mount=type=cache,target=/var/cache/apt` en Debian slim para que el hook de limpieza no vacíe la caché compartida; las banderas `--mount=...` van justo después de `RUN`.

---

## 3. Reglas por entorno

### A. Desarrollo local (`docker-compose.dev.yml`)
- **Venv fuera de `/app` y sin `COPY . .`:** `UV_PROJECT_ENVIRONMENT=/opt/venv` + omitir `COPY . .` en el `Dockerfile` dev cuando `docker-compose.dev.yml` monta `.:/app` evita reconstrucciones y capas de GB por cambios de código; usar `uv sync --frozen --no-install-project` (con grupo `dev`) y versión fija de `uv` igual que en producción.
- **Permisos de archivos:** usar `user: "${UID:-1000}:${GID:-1000}"` en el servicio Django para que `makemigrations`, `ruff` y scripts no creen archivos propiedad de `root`.
- **Inicialización de BD y salud:** montar el **directorio completo** `./docker/dev/app-postgis:/docker-entrypoint-initdb.d` (incluir `.gitkeep` si la carpeta no tiene `Dockerfile` para que exista tras clonar), añadir `shm_size: 256m` y `healthcheck` (`pg_isready`) en PostGIS, y depender con `condition: service_healthy`.
- **Dump comprimido estándar (`dump.sql.gz`) sin edición manual:** el entrypoint oficial de Postgres/PostGIS ejecuta `*.sql.gz` de forma nativa (`gunzip -c "$f" | psql -v ON_ERROR_STOP=1`) solo al inicializar un datadir vacío (ignora `.gitkeep` y `Dockerfile`). Montar la carpeta completa permite arrancar sin dump local y oculta `10_postgis.sh`, evitando colisiones con esquemas/extensiones cuando se restaura un `dump.sql.gz` (`--no-owner --no-privileges` evita errores de roles); si se arranca **sin** dump en un proyecto PostGIS, la primera migración (o `CREATE EXTENSION IF NOT EXISTS postgis;`) crea la extensión:
  ```bash
  # Desde contenedor Docker local / servidor
  docker compose -f docker-compose.dev.yml exec -T <servicio-db> \
    pg_dump -U postgres -d default --no-owner --no-privileges \
    | gzip > docker/dev/app-postgis/dump.sql.gz

  # Desde Postgres remoto / túnel SSH directo
  pg_dump -h <HOST> -p 5432 -U <USUARIO> -d <BD> --no-owner --no-privileges \
    | gzip > docker/dev/app-postgis/dump.sql.gz
  ```
  - **Higiene obligatoria:** excluir `*.sql` y `*.sql.gz` en `.gitignore` y `.dockerignore`, y mantener **como máximo un archivo** de dump en `docker/dev/app-postgis/` (borrar cualquier `dump.sql` previo para que no se ejecuten ambos). Recordar que `/docker-entrypoint-initdb.d/` solo corre cuando el datadir inicia vacío; para re-importar un dump nuevo, ejecutar `docker compose -f docker-compose.dev.yml down -v` antes de `up -d`.
- **Imágenes de BD:** usar `postgis/postgis:17-3.5` (con `platform: linux/amd64` si el equipo mezcla Apple Silicon y Linux x86_64).
- **No medir rendimiento en `runserver` ni con `DEBUG=True`:** levanta el target de producción (`gunicorn`/`daphne` + `DEBUG=False`) para benchmarks o pruebas Locust.
- **Limpieza obligatoria de Docker paralelo/temporal:** siempre que se construyan imágenes o levanten contenedores/redes/volúmenes paralelos a los del usuario (worktrees, ejecuciones aisladas de tests, builds de verificación o dry-runs), detenerlos y eliminarlos al concluir (`docker compose -p <proyecto-temp> down --rmi local -v` o `docker rm -f` + `docker rmi`) sin tocar los contenedores o imágenes principales del usuario.

### B. Producción en Cloud Run (GCP)
- **BuildKit + caché remoto en Cloud Build:** habilitar `DOCKER_BUILDKIT=1`, usar `--cache-from` / `--cache-to type=registry,mode=max` sobre Artifact Registry y máquina `E2_HIGHCPU_8`. En builds multi-target (`runner`, `runner-worker`, `runner-browser`), incluir `--cache-from type=registry,ref=$_IMAGE_REPO:buildcache-runner` también en los targets secundarios para reutilizar `builder-python` y `system-base` cuando sus cachés propios estén fríos.
- **`--provenance=false` obligatorio en `docker buildx build`:** evita manifiestos de atestación huérfanos que bloquean o confunden políticas de limpieza de Artifact Registry.
- **Estáticos fuera del runtime:** `collectstatic` corre en `static-build`, `static-export` sube los archivos a GCS (`gcloud storage rsync` **sin `--delete`**) y el contenedor solo lee el manifest local `staticfiles.json`.
- **Migraciones fuera del `CMD`:** `manage.py migrate` corre en un Cloud Run Job pre-deploy (nunca dentro del `CMD` del contenedor HTTP, donde N réplicas competirían por locks al arrancar).
- **Memoria en `/tmp`:** en Cloud Run `/tmp` es `tmpfs` (consume RAM del contenedor). Cuidar archivos temporales de Polars/Excel/WeasyPrint y borrarlos en bloques `try/finally` o `tempfile.TemporaryDirectory()`.
- **Prueba local contra Cloud SQL:** `gcr.io/cloud-sql-connectors/cloud-sql-proxy:2` es **distroless** (sin `sh` ni `ls`), por lo que no soporta `healthcheck` por comando; usar `depends_on: condition: service_started`.

### C. Servidores propios / Proxmox (`docker-compose.proxmox.yml`)
Diferencias clave respecto a Cloud Run cuando el despliegue vive en una VM / LXC de Proxmox con Nginx delante:

1. **Imagen inmutable (no montar `.:/app` en producción Proxmox):** compilar el código dentro de la imagen (`target: runner`) y montar volúmenes **únicamente** para datos persistentes (`media:/app/media`, `static_root:/app/static_root` compartido con Nginx en modo `:ro`, y volumen nombrado `pgdata:/var/lib/postgresql/data`).
2. **Migraciones como paso separado o servicio one-shot:** no mezclar `migrate && collectstatic && gunicorn` en el mismo `CMD` de arranque; ejecutar `docker compose run --rm app-django python manage.py migrate` (y `collectstatic` en el build o paso previo) durante el script de deploy para evitar reinicios lentos o carreras si hay más de un contenedor.
3. **Rotación de logs obligatoria (evita llenar el disco de la VM):**
   ```yaml
   logging:
     driver: "json-file"
     options:
       max-size: "20m"
       max-file: "5"
   ```
4. **Seguridad de red en Postgres/Redis:** nunca publicar `5432:5432` ni `6379:6379` hacia `0.0.0.0`; dejarlos en la red interna de Compose o, si hace falta acceso vía túnel SSH, enlazar exclusivamente a `127.0.0.1:5432:5432`.
5. **Recursos y memoria compartida (`shm_size`):**
   - En PostgreSQL, asignar `shm_size: 256m` (o `512m` según RAM de la VM) para evitar errores `No space left on device` en queries paralelas o `COPY`/joins grandes.
   - Definir `deploy.resources.limits.memory` o `mem_limit` en contenedores auxiliares (Celery, scraping, Playwright) para que un pico no dispare el OOM killer sobre PostgreSQL.
6. **Nginx delante de Django (y módulos Brotli compatibles):**
   - Si compilas `ngx_http_brotli` dinámico, mantén **la misma base libc** en builder y runtime (`nginx:<ver>` → `nginx:<ver>`; nunca builder Debian → runtime Alpine).
   - Servir `/static/` y `/media/` directamente desde Nginx (nunca desde Gunicorn/Daphne), **sin** `autoindex on` ni `error_log ... debug`, con caché largo para `/static/` (`Cache-Control: public, max-age=31536000, immutable`).
   - Configurar `client_max_body_size`, `proxy_read_timeout` coherente con `--timeout` y cabeceras WebSocket (`proxy_http_version 1.1`, `Upgrade`, `Connection`) si corre Daphne.
7. **Healthchecks reales:**
   - Postgres: `pg_isready -U ${POSTGRES_USER} -d ${POSTGRES_DB}` + `depends_on: condition: service_healthy`.
   - Django: endpoint liviano `/healthz/` (sin tocar sesiones ni templates) con `start_period: 20s`.

---

## 4. Dimensionamiento eficiente de Gunicorn vs Daphne

| Parámetro | Recomendación | Por qué |
|---|---|---|
| **Servidor** | **Gunicorn WSGI (`gthread`)** si es sync o si WebSockets van a un gateway dedicado (p. ej. Go + `LISTEN/NOTIFY`); **Daphne ASGI** solo si Django sirve WebSockets | Django envuelve vistas sync en ASGI con `thread_sensitive=True` (serializa el proceso). Mantener paridad exacta del comando en `Dockerfile`, scripts de despliegue y `docker-compose.production.yml`. |
| **`--workers`** | Cloud Run (1–2 vCPU): `2` (con `GUNICORN_WORKERS` por env). Proxmox (N vCPU): `min(2 * vCPU + 1, límite de RAM / ~250 MB)` | Cada worker duplica la memoria base de Python + Django; dimensionar primero por RAM y `max_connections` de Postgres. |
| **`--threads` y `CONN_MAX_AGE`** | `2`–`4` con `--worker-class gthread` y `CONN_MAX_AGE=0` cuando el techo de BD es ajustado o hay gateway WS dedicado | Aprovecha espera de I/O sin duplicar memoria; respetar **`max_instances × workers × threads <= max_connections`** de la BD. |
| **`--worker-tmp-dir /dev/shm`** | Siempre en Linux/Docker | Evita bloqueos del heartbeat de Gunicorn por latencia de disco en overlayfs. |
| **`--max-requests` + `--max-requests-jitter`** | `1000` + `100` | Recicla workers periódicamente mitigando fragmentación de memoria o fugas lentas de librerías C (Pillow, WeasyPrint, GDAL) sin reiniciar todos a la vez. |
| **`--preload`** | **Evitar** si hay conexiones DB/TLS abiertas al importar módulos | Preload puede compartir file descriptors de sockets entre forks si algún código inicializa clientes en import time. |

---

## 5. Checklist de verificación de eficiencia Docker

- [ ] `.dockerignore` excluye `.git`, `.venv`, `docs`, `*.md`, `media`, `static_root`, `.env*`, `secrets/`, `*.sql` y `*.sql.gz`.
- [ ] Versión de `uv` fijada en el `Dockerfile` (no `:latest`).
- [ ] `COPY pyproject.toml uv.lock` y `uv sync` ocurren **antes** de `COPY . .`.
- [ ] Imagen final basada en `slim`, sin `build-essential` ni headers `-dev`, corriendo como usuario no-root (`USER app`).
- [ ] Herramientas pesadas (MJML/Node, Chromium/Playwright) aisladas en targets separados (`runner-worker`, `runner-browser`).
- [ ] En Cloud Build: `--provenance=false` y caché de registry activo.
- [ ] Imágenes, contenedores y volúmenes Docker temporales/paralelos (worktrees, tests aislados, dry-runs) eliminados al finalizar la tarea.
- [ ] Paridad estricta del comando Gunicorn/Daphne entre `Dockerfile`, scripts de despliegue y `docker-compose.production.yml` (sin referencias heredadas a ASGI/Daphne si WebSockets van en gateway dedicado).
- [ ] En Proxmox: rotación de logs (`max-size`/`max-file`), Postgres sin puerto público `0.0.0.0`, volumen nombrado `pgdata`, `shm_size` configurado y `migrate` fuera del `CMD`.
