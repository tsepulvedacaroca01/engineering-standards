# Inicialización de un Nuevo Proyecto Django + Docker

> Guía paso a paso para arrancar un proyecto Django limpio alineado con `engineering-standards`, eligiendo el perfil adecuado (API vs Monolito, Multi-tenant vs Single-tenant) y evitando las complicaciones más frecuentes al configurar Docker, `uv` y `django-general-utils`.

---

## 1. Matriz de decisión inicial (antes de escribir código)

| Dimensión | Opción A | Opción B | Qué implica |
|---|---|---|---|
| **Arquitectura** | **API 100%** (SPA/móvil) | **Monolito** (Django + HTMX + Bootstrap) | API → `django-core` + `django-api-saas`. Monolito → `django-core` + `django-monolith`. |
| **Tenancy** | **Single-tenant** (1 esquema `public`) | **Multi-tenant** (`django-tenants`) | Multi-tenant exige `django-tenants` desde la **primera migración** (`SHARED_APPS` vs `TENANT_APPS`, `Client` + `Domain`, `USE_X_FORWARDED_HOST = False`). Migrar de single a multi-tenant después es muy costoso. |
| **Servidor** | **Gunicorn WSGI** (por defecto) | **Daphne ASGI** | Usar **Gunicorn WSGI** salvo que el proyecto requiera WebSockets/Channels. Daphne degrada vistas síncronas (`sync_to_async(thread_sensitive=True)`). |
| **Permisos** | **`HasRolePermission`** (por `{basename}_{action}`) | **`ChoiceArrayField`** (`User.permissions`) | `HasRolePermission` para APIs/SaaS; `ChoiceArrayField` + `PermissionRequiredMixin` para monolitos internos; `django-tenant-users` solo si un mismo usuario pertenece a múltiples tenants. |
| **Base de modelos** | **`BaseV3`** (`django-general-utils`) | — | Obligatoria para todos los modelos de dominio nuevos (PK `uuid7`, `id` secuencial, `id_as_code` columna real, `FieldTracker`). Nunca iniciar un proyecto nuevo con `BaseModel` (soft-delete) ni `BaseV2`. |

---

## 2. Estructura inicial del repositorio

```text
<mi-proyecto>/
├── AGENTS.md                        # <= 12 KB (copiar desde templates/AGENTS.template.md)
├── CLAUDE.md                        # 1 línea: @AGENTS.md
├── pyproject.toml                   # uv + ruff + coverage + django-general-utils
├── uv.lock
├── .python-version                  # ej. 3.14
├── pytest.ini
├── conftest.py                      # Hook pg_trgm en template1 + fixtures globales
├── .pre-commit-config.yaml
├── .env.template                    # Solo nombres de variables, NUNCA valores secretos
├── docker-compose.dev.yml
├── docker/
│   ├── dev/
│   │   ├── app-django/Dockerfile
│   │   └── app-postgis/.gitkeep     # carpeta para dump.sql.gz opcional (gitignored)
│   └── production/
│       └── Dockerfile               # Multi-stage: builder-python, system-base, static-build, runner
├── scripts/
│   ├── check_django_migrations.py
│   └── check_app_docs.py
├── main/                            # Settings, URLs, WSGI/ASGI, utils transversales
├── authentication/                  # AUTH_USER_MODEL = "authentication.User"
└── docs/
    ├── 00-project.md
    ├── apps/README.md
    ├── domain/
    ├── integrations/
    ├── debt.md
    └── ops/runbooks/
```

---

## 3. `pyproject.toml`, `uv` y `django-general-utils`

### Configuración mínima estándar

```toml
[project]
name = "mi-proyecto"
version = "0.1.0"
requires-python = ">=3.14"
dependencies = [
    "django>=6.1,<6.2",
    "djangorestframework>=3.16.1",
    "drf-spectacular>=0.29.0",
    "psycopg[binary]>=3.2",
    "gunicorn>=23.0.0",
    "django-general-utils==1.0.0",
]

[dependency-groups]
dev = [
    "pytest>=9.0.0",
    "pytest-django>=4.11.0",
    "pytest-factoryboy>=2.8.0",
    "pytest-xdist>=3.8.0",
    "factory-boy>=3.3.0",
    "faker>=38.0.0",
    "freezegun>=1.5.5",
    "ruff>=0.17.6",
]

[tool.uv.sources]
django-general-utils = { git = "https://github.com/<ORG>/django-general-utils.git", rev = "main" }

[tool.ruff]
line-length = 120
target-version = "py313"
exclude = ["**/migrations/*.py"]

[tool.ruff.lint]
select = ["E", "F", "I", "B"]
ignore = []

[tool.ruff.lint.per-file-ignores]
"__init__.py" = ["F401"]
"**/factories/*.py" = ["F811"]

[tool.ruff.format]
exclude = ["**/*.md"]
```

### Paquetes adicionales según perfil
- **Multi-tenant:** agregar `django-tenants>=4.0.0` (y `django-tenant-users` solo si un usuario participa en múltiples tenants).
- **WebSockets:** agregar `channels`, `daphne`, `djangochannelsrestframework` (y usar Daphne en lugar de Gunicorn).
- **Monolito HTMX:** agregar `django-htmx`, `django-bootstrap5`, `django-crispy-forms`, `crispy-bootstrap5`, `django-ajax-datatable`.
- **Exportación Excel:** agregar `polars>=1.0`, `xlsxwriter>=3.2` (y `openpyxl` solo si hay reportes complejos con logos/fórmulas).
- **PDF:** agregar `django-weasyprint`.
- **GCP:** agregar `google-cloud-tasks`, `google-cloud-storage`, `django-storages[google]`.

### Cómo actualizar `django-general-utils` sin sorpresas

1. `django-general-utils` mantiene versión fija `1.0.0` en `pyproject.toml`; la versión real es el commit pineado en `uv.lock`.
2. Para absorber cambios nuevos de `django-general-utils`:
   ```bash
   uv lock --upgrade-package django-general-utils
   uv sync --frozen
   ```
3. **Techo de Django:** nunca subir `Django` por encima del límite superior declarado en `django-general-utils/pyproject.toml` (`Django<6.2`). Si necesitas una versión mayor de Django, primero actualiza y prueba `django-general-utils` (ver `django-library`).
4. **Ruido multiplataforma en `uv.lock`:** ejecutar siempre `uv lock` desde el mismo entorno (Linux/Docker) para evitar diffs ruidosos en wheels de plataforma.

---

## 4. Docker (desarrollo y producción multi-stage)

### `docker-compose.dev.yml` (desarrollo local)

```yaml
name: mi-proyecto

services:
  app-django-dev:
    build:
      context: .
      dockerfile: ./docker/dev/app-django/Dockerfile
    command: bash -c "python manage.py runserver 0.0.0.0:8000"
    volumes:
      - .:/app
    ports:
      - "8000:8000"
    depends_on:
      app-postgis-dev:
        condition: service_healthy
    env_file:
      - .env
    user: "${UID:-1000}:${GID:-1000}"

  app-postgis-dev:
    image: postgis/postgis:17-3.5
    platform: linux/amd64
    shm_size: 256m
    environment:
      POSTGRES_DB: default
      POSTGRES_USER: postgres
      POSTGRES_PASSWORD: dev-only-password
    volumes:
      - ./docker/dev/app-postgis:/docker-entrypoint-initdb.d
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -h 127.0.0.1 -U postgres -d default"]
      interval: 5s
      timeout: 5s
      retries: 10
```

> Montar la **carpeta** `./docker/dev/app-postgis` (con `.gitkeep` si no tiene `Dockerfile`, nunca un archivo individual) permite que `docker compose up` funcione incluso cuando aún no existe ningún `dump.sql.gz` local y evita colisiones de `10_postgis.sh` al restaurar un `pg_dump` estándar. Excluir `*.sql` y `*.sql.gz` en `.gitignore` y `.dockerignore`.

```bash
# Generar dump comprimido estándar (sin edición manual; solo un archivo en la carpeta)
docker compose -f docker-compose.dev.yml exec -T app-postgis-dev \
  pg_dump -U postgres -d default --no-owner --no-privileges \
  | gzip > docker/dev/app-postgis/dump.sql.gz

# O desde Postgres remoto / túnel SSH directo
pg_dump -h <HOST> -p 5432 -U <USUARIO> -d <BD> --no-owner --no-privileges \
  | gzip > docker/dev/app-postgis/dump.sql.gz

# Para re-importar un dump nuevo sobre un volumen existente:
# docker compose -f docker-compose.dev.yml down -v && docker compose -f docker-compose.dev.yml up -d
```

### `docker/production/Dockerfile` (patrón multi-stage recomendado)

Principios obligatorios del Dockerfile de producción:
1. **Fijar versión de `uv`** (`COPY --from=ghcr.io/astral-sh/uv:0.12.24 /uv /uvx /bin/`): nunca usar `:latest`, porque cada release invalida el caché de `apt` y `uv sync`.
2. **Venv fuera de `/app`** (`ENV UV_PROJECT_ENVIRONMENT=/opt/venv`, `UV_COMPILE_BYTECODE=1`, `UV_LINK_MODE=copy`) para que el volumen `.:/app` en dev nunca pise el venv del contenedor.
3. **Separar etapas por frecuencia de cambio:**
   - `builder-python`: `apt` de compilación + `uv sync --frozen --no-dev --no-install-project`.
   - `system-base`: solo librerías runtime (`libpq5`, `gettext`, `gdal-bin`, `libfontconfig1`, etc.).
   - `static-build`: corre `SECRET_KEY=build-only-not-a-secret STATIC_HASHING=True python manage.py collectstatic --noinput --ignore=*.map`.
   - `static-export` (`FROM scratch`): copia `/app/static_root` para que Cloud Build lo exporte con `buildx --output type=local` y lo suba a GCS sin descargar toda la imagen.
   - `runner`: copia `/opt/venv`, el código y `/app/static_root`, y arranca `gunicorn` (o `daphne` si hay WebSockets).
   - Etapas pesadas opcionales (`runner-worker` con Node/MJML, `runner-browser` con Playwright/Chromium) **solo** como targets separados, nunca engordando el `runner` HTTP principal.

---

## 5. Checklist de `settings.py`, `pytest.ini` y `conftest.py`

### Settings base obligatorios
- **Guardia de `SECRET_KEY`:** fallar explícitamente en import si no existe `SECRET_KEY` cuando `DEBUG=False` y no se corre pytest.
- **Locale y zona horaria:** `LANGUAGE_CODE = "es-cl"`, `TIME_ZONE = "America/Santiago"`, `USE_TZ = True`.
- **Transacciones:** `ATOMIC_REQUESTS = True` en `DATABASES["default"]`.
- **Usuario custom desde el día 1:** `AUTH_USER_MODEL = "authentication.User"` **antes** de la primera migración.
- **Señales `BaseV3`:** en cada `apps.py`, registrar en `ready()` importando **obligatoriamente** desde `django_general_utils.models.base`:
  ```python
  from django_general_utils.models.base import register_model_signals
  ```
- **Multi-tenant (`django-tenants`):**
  - `DATABASE_ROUTERS = ("django_tenants.routers.TenantSyncRouter",)`
  - `USE_X_FORWARDED_HOST = False` (evita spoofing de tenant detrás de un ALB).
  - Helpers propios en `main/utils/tenant/` (`get_current_client()`, `get_current_schema_name()`).

### `pytest.ini` y `conftest.py`
```ini
[pytest]
DJANGO_SETTINGS_MODULE = main.settings
python_files = tests/*.py
addopts = --no-migrations
```

En `conftest.py` raíz:
1. **Guardia de host DB:** abortar inmediatamente si `DB_DEFAULT_HOST` no es local (`localhost`, `127.0.0.1`, contenedores `app-postgis-*` / `db-*`), evitando destruir una BD remota por error.
2. **Extensión `pg_trgm` en `template1`:** como se usa `--no-migrations`, ejecutar `CREATE EXTENSION IF NOT EXISTS pg_trgm;` en `template1` dentro de `pytest_sessionstart` para que todas las BD de test (incluso con `pytest -n`) hereden la extensión.
3. **`network_guard`:** bloquear sockets salientes a internet en tests unitarios para detectar llamadas no mockeadas.

---

## 6. Complicaciones frecuentes y cómo evitarlas

| Complicación | Causa raíz | Solución preventiva |
|---|---|---|
| Las señales en `Meta.signals` no se disparan en modelos `BaseV3` | Importar `register_model_signals` desde `django_general_utils.models.signals` en lugar de `.base` | Importar siempre `from django_general_utils.models.base import register_model_signals`. |
| `FieldError` o `IntegrityError` al crear tests con `--no-migrations` y trigramas | Falta `pg_trgm` en `template1` porque las migraciones de extensión no corren | Instalar `pg_trgm` en `template1` desde `conftest.py` (`pytest_sessionstart`). |
| `ValidationError` en factories con `django_get_or_create` | `BaseV3.save()` invoca `full_clean()` antes del `INSERT` (nunca llega a `IntegrityError`) | Nunca usar `django_get_or_create` en `BaseV3`; sobrescribir `_create` en la factory. |
| Lentitud o alto uso de RAM al cargar modelos con JSON/vectores grandes | `BaseV3` incluye `FieldTracker` sobre todos los campos por defecto | Sobrescribir `tracker = FieldTracker(fields=[...])` o excluir campos pesados. |
| `obj.pk is not None` devuelve `True` en instancias nuevas sin guardar | `BaseV3` asigna `uuid7` en `__init__` antes de persistir | Comprobar persistencia con `not obj._state.adding`, nunca con `obj.pk is not None`. |
| Pre-commit de migraciones falla al dividir un cambio en 2 commits | El modelo cambió sin su migración en el mismo commit | Modelo y migración van **siempre** en el mismo commit. |
| `AGENTS.md` truncado en Antigravity o sesiones lentas en Claude | `AGENTS.md` > 24 KB o `@`-imports masivos de `docs/` | Mantener `AGENTS.md` < 12 KB, `CLAUDE.md` = `@AGENTS.md`, y usar tabla de lectura dirigida. |
| Estáticos rotos durante un deploy en Cloud Run | Ejecutar `gcloud storage rsync --delete` borra hashes de revisiones activas | Nunca usar `--delete` ni lifecycle por edad en el bucket de estáticos con hash. |
| Desfase de `engineering-standards` en el equipo | Un desarrollador tiene un clon local viejo de las skills | Ejecutar `engineering-standards-sync` (o `npx skills update`) y habilitar `check_standards_sync.py`. |
