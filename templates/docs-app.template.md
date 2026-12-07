# `<app>`

> **Schema:** `<Shared | Tenant | Single-tenant>` · **Responsabilidad:** <una línea clara>

## Modelos

| Modelo | Base | Prefijo `id_as_code` | Propósito y reglas clave |
|---|---|---|---|
| `<Model>` | `BaseV3` | `<PRE->` | <qué representa> |

### FKs y relaciones cross-app
- **Salientes (`<app>` → otras apps):** `<Model.campo → otra_app.Modelo>`
- **Entrantes (otras apps → `<app>`):** `<otra_app.Modelo.campo → Model>`

## Reglas de negocio e invariantes

- <Regla 1: dónde se valida (`CheckModelRelationConstraint`, servicio, señal)>
- <Regla 2: estados / transiciones permitidas si aplica>

## Endpoints / Vistas / Comandos principales

- **API (`/api/v1/...`):** `<ViewSet / acciones clave>`
- **Vistas HTML / Panel (si aplica):** `<rutas>`
- **Servicios (`services/`):** `<servicios principales>`
- **Señales (`signals/`):** `<señales registradas en Meta.signals>`
- **Comandos / Workers (si aplica):** `<management commands / worker views>`

## Notas y deuda local

- <Particularidades no obvias o enlace a `docs/debt.md`>
