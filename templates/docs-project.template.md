# Visión General del Proyecto — <Nombre del Proyecto>

> Documento propio del proyecto. Describe **qué resuelve**, su arquitectura concreta, apps, autenticación/permisos e infraestructura. Las convenciones técnicas transversales viven en `django-standards`.

## 1. Dominio y propósito

- **Problema de negocio:** <descripción clara en 2–4 líneas>
- **Usuarios / actores:** <roles principales>
- **Repositorios hermanos (si aplica):** `<frontend>`, `<extensión>`, `<app móvil>`

## 2. Stack y versiones activas

| Componente | Versión / Tecnología | Notas |
|---|---|---|
| Python | `3.14` | `.python-version` |
| Django / DRF | `6.1` / `3.16` | Techo controlado por `django-general-utils` |
| Base de datos | PostgreSQL 17 + PostGIS (+ `pgvector` si aplica) | `ATOMIC_REQUESTS = True`, `CONN_MAX_AGE = <0\|60>` |
| Servidor HTTP | `<Gunicorn WSGI \| Daphne ASGI>` | — |
| Tareas asíncronas | `<Cloud Tasks \| Cloud Run Jobs \| Celery>` | `GOOGLE_ENABLE_SERVICES` |
| Multi-tenancy | `<Single-tenant \| django-tenants>` | — |

## 3. Mapa de aplicaciones

| App | Schema | Responsabilidad | Ficha |
|---|---|---|---|
| `authentication` | Shared / Public | Usuarios, autenticación y permisos | `docs/apps/authentication.md` |
| `<app>` | `<Shared \| Tenant>` | `<responsabilidad>` | `docs/apps/<app>.md` |

## 4. Autenticación, roles y permisos

- **Modelo de usuario:** `authentication.User`
- **Mecanismo de permisos:** `<HasRolePermission | ChoiceArrayField | django-tenant-users>`
- **Reglas de aislamiento / scoping:** <descripción breve>

## 5. Decisiones propias de infraestructura

- **Despliegue:** <Cloud Run / Docker / Proxmox>
- **Secretos y ambientes:** ver `docs/ops/env-secrets.md` y `docs/ops/staging.md`
- **Servicios externos clave:** ver `docs/integrations/`
