# AGENTS.md — <Nombre del Proyecto>

> **Regla de tamaño:** mantener este archivo **< 12 KB** (nunca superar 24 KB para evitar truncamiento en Antigravity). No agregar `@`-imports masivos hacia `docs/`.

## 1. Perfiles de arquitectura activos

Este proyecto sigue las convenciones centralizadas de **`engineering-standards`**:
- **Obligatorio:** `django-core`
- **Perfil:** `django-api-saas` *(o `django-monolith`; agregar `django-go-hybrid` + `go-core` si existen servicios Go híbridos)*

> Si falta alguna skill en tu máquina, instala/actualiza `engineering-standards` una sola vez (`./install.sh` o `engineering-standards-sync`).

## 2. Identidad del proyecto

- **Dominio:** <1–2 líneas explicando qué resuelve el proyecto>
- **Tipo:** <API 100% / Monolito HTMX> · <Multi-tenant (`django-tenants`) / Single-tenant>
- **Stack:** Python `<3.14>`, Django `<6.1>`, DRF `<3.16>`, PostgreSQL/PostGIS, `uv`, `ruff`, `pytest`, `django-general-utils`
- **Rama base de PRs:** `<stable | main>`
- **Apps reales del proyecto:** `<app1>`, `<app2>`, `<app3>`, `main` *(no asumir apps fuera de esta lista)*

## 3. Overrides y excepciones locales

*(Listar únicamente donde este proyecto difiere temporal o permanentemente de `engineering-standards`. Si no hay overrides, borrar ítems innecesarios.)*

- **Tema frontend (si es monolito):** `<Cuba / W3crm / Mofi>` — CSS en `<ruta>`
- **Base de modelos en transición:** `<ej. app X todavía en BaseModel — ver docs/debt.md>`
- **Infra específica:** `<ej. Gunicorn WSGI + CONN_MAX_AGE=60 | Daphne ASGI + CONN_MAX_AGE=0>`

## 4. Comandos frecuentes

```bash
# Levantar entorno local
docker compose -f docker-compose.dev.yml up -d

# Tests rápidos (solo archivo/clase modificada durante desarrollo)
docker compose -f docker-compose.dev.yml exec app-django-<proyecto>-dev pytest <ruta/test.py>

# Suite completa (una sola vez antes de PR)
docker compose -f docker-compose.dev.yml exec app-django-<proyecto>-dev pytest -n 6

# Linter y formato
ruff check . && ruff format --check .

# Validar migraciones
docker compose -f docker-compose.dev.yml exec app-django-<proyecto>-dev python manage.py makemigrations --check --dry-run

# Exportar dump comprimido estándar (mantener solo un dump en docker/dev/app-postgis/)
docker compose -f docker-compose.dev.yml exec -T app-postgis-<proyecto>-dev \
  pg_dump -U postgres -d default --no-owner --no-privileges \
  | gzip > docker/dev/app-postgis/dump.sql.gz
```

## 5. Mapa de documentación de negocio (lectura dirigida)

| Necesitas entender... | Leer |
|---|---|
| Visión general, dominio, stack, auth/roles e infra | `docs/00-project.md` |
| Índice de apps, flujo principal y grafo de FKs cross-app | `docs/apps/README.md` |
| Modelos, reglas y endpoints de una app específica | `docs/apps/<app>.md` |
| Flujos transversales multi-app | `docs/domain/<tema>.md` |
| Integraciones externas y contratos con repos hermanos | `docs/integrations/<integracion>.md` |
| Bugs conocidos, quirks intencionales y deuda técnica activa | `docs/debt.md` |
| Secretos, staging, costos, alertas, auditorías y runbooks | `docs/ops/` |

## 6. Reglas de mantenimiento del repositorio

- Al modificar una app, actualizar `docs/apps/<app>.md` **en el mismo commit**.
- Al tocar migraciones, `.env.template`, Dockerfile o scripts de deploy, actualizar el runbook en `docs/ops/runbooks/` **en el mismo commit**.
- Antes de "corregir" un comportamiento extraño del negocio, revisar `docs/debt.md`.
- Nunca imprimir, copiar ni adjuntar valores reales de secretos (`.env`, `.env.staging`, `.env.production`).
