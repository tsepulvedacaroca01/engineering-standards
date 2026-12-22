---
name: django-core
description: >-
  Estándar unificado de backend Django (DRF + django-general-utils + PostgreSQL) para desarrollo,
  revisión y mantenimiento de modelos BaseV3, serializers, viewsets, servicios, señales, helpers/utils,
  admin, tests y factories con pytest, estilo Python/Ruff, búsqueda en PostgreSQL, eager loading y
  rendimiento, exportaciones Excel/Polars y PDF, tablas derivadas, Cloud Tasks/Jobs/deploy en GCP,
  management commands, commits/PRs, actualización de dependencias, inicialización de nuevos proyectos
  Django + Docker y runbooks de salida a producción.
  Usar siempre que se cree, edite, depure o revise código backend Django o su documentación técnica.
---

# django-core — Estándar Unificado de Backend Django

Guía transversal para proyectos Django construidos sobre `django-general-utils` (`BaseV3`, `SignalRegister`, `DynamicFieldsMixin`, `LazyRefSerializerField`, `NestedPrimaryKeyRelatedField`, `AutoEagerLoadingMixin`, `BackendFilter`, `PostgresSearchFilter`).

## Reglas no negociables

1. **Idioma:** Toda la prosa, documentación, comentarios de código (`#`, `//`, `/* */`), docstrings, mensajes de commit, PRs, textos de UI (`_()`) y valores de choices de dominio van en **español**. Todos los identificadores de código (clases, modelos, campos, métodos, variables, nombres de archivos y rutas URL) van en **inglés**.
2. **Modelos (`BaseV3`):** Todos los modelos de negocio heredan de `BaseV3` y `class Meta(BaseV3.Meta)` (PK = `uuid` UUIDv7; `id_as_code` es `CharField` real, no `queryable_property`). Validaciones de negocio siempre en el modelo (`CheckModelRelationConstraint`, `CheckFlowStatusConstraint`, `UniqueConstraintV2`), nunca en el serializer. `verbose_name` y `help_text` obligatorios con `_()`.
3. **Serializers:** Heredan `DynamicFieldsMixin, serializers.ModelSerializer` bajo `serializers/v1/`. `LazyRefSerializerField` lleva `extra_kwargs={"fields": [...]}` **siempre inline** (nunca constantes `_USER_FIELDS` de módulo). `UserSerializer` expone `"pk"` (nunca `"id"`). Todo FK escribible filtra por rol/tenant (nunca `Model.objects.all()` si el recurso es acotado).
4. **ViewSets:** Siempre mixins explícitos + `GenericViewSet` (nunca `ModelViewSet` ni `APIView` para recursos CRUD). `http_method_names` explícito, `@extend_schema(tags=[...])` encima de `@extend_schema_view(...)`. `AutoEagerLoadingMixin` primero en la herencia; si sobreescribes `get_queryset()`, llama a `self.get_eager_queryset(Model.objects...)` sin `super().get_queryset()`. Nunca `.distinct()` en el queryset base.
5. **Servicios:** Coordinación entre apps, APIs externas, iteración de tenants o flujos multi-paso viven en `<app>/services/`. Imports de modelos de otras apps diferidos. Siempre `obj.full_clean()` antes de `obj.save()`. Retornar `@dataclass` o instancia (nunca dict crudo ni `None` silencioso en operaciones con efecto). Tareas asíncronas siempre vía `transaction.on_commit(...)`.
6. **Señales:** Declaradas en `Model.Meta.signals` con `SignalRegister` (nunca `@receiver`). En `AppConfig.ready()`, importar `register_model_signals` desde `django_general_utils.models.base` (**nunca** desde `.signals`, que ignora `BaseV3` en silencio). Nunca hacer un segundo `.save()` síncrono sobre la misma instancia dentro de `post_save`: usar `QuerySet.update()` o `transaction.on_commit` + re-fetch por `pk`.
7. **Estilo, Ruff y memoización:** `line-length = 120`, `select = ["E", "F", "I", "B"]`, `ignore = []`, `target-version = "py313"`, `[tool.ruff.format] exclude = ["**/*.md"]`. Memoización de instancia estrictamente con `@cached_property`; **prohibido `@lru_cache` en métodos de instancia**.
8. **Admin:** `@admin.register(Model)`, `readonly_fields` con campos `BaseV3`, fieldset `"Auditoría"` colapsable al final (texto plano en español, sin `_()`), `search_fields` empezando con `("pk", "id_as_code")`, y `has_delete_permission` en modelos protegidos.
9. **Tests y factories:** `pytest` con `--no-migrations`. Prohibido `django_get_or_create` en modelos `BaseV3` (sobreescribir `_create`). `skip_postgeneration_save = True` en factories con hooks `post_generation` sin mutación de campos propios. Todos los tests anotados `-> None` con `return None` explícito, archivos sin prefijo `test_`, máximo 1.500 líneas (`conventions.py`). Ningún test sale a internet (`network_guard.py`). Validar N+1 con `assert_constant_queries` contra DB real.
10. **Control de cambios, Docker temporal y secretos:** Nunca ejecutar `git commit`, `git push` ni abrir PRs sin pedido explícito del usuario. Toda actualización a `engineering-standards` o a las skills globales instaladas requiere **aprobación explícita del usuario**; el agente de turno puede recomendar actualizaciones cuando detecte patrones reutilizables o desfases. Nunca leer, imprimir ni versionar valores de secretos. Si durante worktrees, tests aislados o builds de verificación creas imágenes/contenedores/volúmenes Docker paralelos a los del usuario, detenerlos y eliminarlos al finalizar sin tocar los del usuario (`docker compose -p <tmp> down --rmi local -v`). Documentar todo patrón o gotcha descubierto en `docs/` del repositorio en el mismo cambio.
11. **Trabajo cross-stack (backend ↔ frontend ↔ mobile ↔ Go híbrido):** Si desde un proyecto Django necesitas revisar o modificar el frontend hermano (Next.js/MUI/RTK/E2E), activa las skills `react-next-core` y `react-mui-ui`. Si coordinas endpoints, `QueryFields`, multi-tenancy o tours con una app móvil Flutter hermana, activa `flutter-core` y `flutter-ui`. Si evalúas extraer WebSockets, workers I/O-bound o jobs ETL a Go (o planificar una migración Django → Go), activa `django-go-hybrid` y `go-core` (`engineering-standards`) en lugar de improvisar patrones.

## Estructura estándar de una app

```text
<app>/
  models/<modelo>.py
  serializers/v1/<modelo>.py          # o serializers/v1/<modelo>/<archivo>.py
  viewsets/v1/<modelo>.py
  paths/v1.py                         # SimpleRouter + websocket_urlpatterns
  services/<entidad>.py
  signals/<modelo>.py
  admin/<modelo>.py
  factories/<modelo>.py
  management/commands/<comando>.py
  tests/
    conftest.py
    models/<modelo>.py                # sin prefijo test_
    serializers/<modelo>.py
    services/<servicio>.py
    viewsets/<modelo>.py
  utils/
    models/<modelo>/
      manager.py
      queryset.py
      validations.py
      functions.py
      filter_backend.py
      choices_field/<campo>.py
    views/<modulo>.py
    viewsets/<recurso>/functions.py
    serializers/<recurso>/functions.py
```

## Convenciones de nombres rápidas

| Elemento | Convención | Ejemplo |
|---|---|---|
| Modelos / Clases | `PascalCase` (inglés) | `Order`, `OrderItem`, `OrderStatus` |
| Archivos y métodos | `snake_case` (inglés) | `order_item.py`, `for_rol(user)` |
| Rutas URL / router | `kebab-case` (inglés) | `router.register("order-items", ...)` |
| Prefijo de código | `_ID_AS_CODE_PREFIX_` | `"ORD-"`, `"INV-"` |
| Choices / Flujo | `FIELD_<NOMBRE>` / `FLOW_<NOMBRE>` | `FIELD_STATUSES`, `FLOW_STATUSES` |
| Valores de choices/estados | Español, `PascalCase` | `"Borrador"`, `"Confirmada"`, `"Cerrada"` |
| Nombres de constraints | `<app>.<Model>.<nombre>` | `"orders.Order.validate_total"` |

## Mapa de referencias (`references/`)

Antes de implementar o revisar cualquier área, leer la referencia correspondiente:

| Si la tarea involucra... | Leer archivo |
|---|---|
| Ruff, imports, docstrings, blank lines, `@cached_property` vs `@lru_cache`, reglas de idioma | [references/python-style.md](references/python-style.md) |
| `BaseV3`, PK UUIDv7, `id_as_code`, choices, migraciones de datos, constraints, `queryable_property`, managers/querysets, multi-tenant delete, `SystemProtectedStatusModel` | [references/models.md](references/models.md) |
| `DynamicFieldsMixin`, `LazyRefSerializerField` inline, `NestedPrimaryKeyRelatedField`, `UserSerializer` con `"pk"`, métricas, payloads externos, entrada no confiable, bulk update, upsert | [references/serializers.md](references/serializers.md) |
| Mixins + `GenericViewSet`, `BackendFilter`, `__in[i]`, `get_queryset`, `for_rol`/`editable_by`/privados, `@action`, `overview`, cifras derivadas, permisos `HasRolePermission`/`shared_action_permissions`, descargas, tokens y OpenAPI 0 warnings | [references/viewsets.md](references/viewsets.md) |
| Cuándo usar servicio, variantes Flow/Namespace/función, `@transaction.atomic`, `on_commit`, `ThreadPoolExecutor`, `@trace_step`, ingesta idempotente, performance de servicios | [references/services.md](references/services.md) |
| `SignalRegister`, `register_model_signals` desde `.base`, callbacks, guard clauses, delegación a servicios, `m2m_changed`, re-entrancia de `FieldTracker` en `post_save` | [references/signals.md](references/signals.md) |
| Regla de los 3 ejes para métodos `_privados` y catálogo transversal de directorios `utils/` | [references/helpers-and-utils.md](references/helpers-and-utils.md) |
| `@admin.register`, `readonly_fields`, fieldset `"Auditoría"`, audit trails, inlines, previews de color/vectores, `annotate`, `ArrayField`, `has_delete_permission` | [references/admin.md](references/admin.md) |
| `pytest`, fixtures globales, clases anidadas, `conventions.py`, `network_guard.py`, `assert_constant_queries`, velocidad de suite, `DjangoModelFactory` y prohibición de `django_get_or_create` | [references/tests-and-factories.md](references/tests-and-factories.md) |
| `PostgresSearchFilter` V1/V2, trigramas, búsqueda jerárquica por código de catálogo, `GeneratedField` + `SearchVectorField` + `GinIndex`, pgvector/HNSW y búsqueda híbrida | [references/postgres-search.md](references/postgres-search.md) |
| `AutoEagerLoadingMixin`, `DeferUnrenderedColumnsMixin`, `select_properties`, `.distinct()` + paginación, `EXPLAIN ANALYZE` y N+1 | [references/eager-loading-and-perf.md](references/eager-loading-and-perf.md) |
| Exportación masiva `.xlsx` (`polars` + `xlsxwriter`, hoja `Filtros`, nunca CSV) con `DownloadSerializer`, estilos de hoja y `FileResponse` | [references/excel.md](references/excel.md) |
| Migración y generación de Excel de alto rendimiento con Polars | [references/excel-migration-polars.md](references/excel-migration-polars.md) |
| Generación de PDF con WeasyPrint, paginación, templates standalone y `?preview=1` | [references/pdf.md](references/pdf.md) |
| Tablas derivadas (`models.Model` plano), instantáneas, sincronización idempotente y pruebas de equivalencia | [references/derived-tables.md](references/derived-tables.md) |
| Cloud Tasks (`dispatch_or_run`, worker views), Cloud Run Jobs/Schedulers, Secret Manager y despliegue en GCP | [references/gcp-async-and-deploy.md](references/gcp-async-and-deploy.md) |
| Management commands (`BaseCommand`, batch, multi-tenant, seed, `--dry-run`, `--force`, `GOOGLE_ENABLE_SERVICES`) | [references/commands.md](references/commands.md) |
| Convención de commits (`[FIX]`, `[ADD]`, ...), ramas, PRs y política de autoría | [references/git-commits-prs.md](references/git-commits-prs.md) |
| Actualización segura de dependencias, Python y Django (auditoría, grupos de riesgo, trampas de versión) | [references/dependencies-update.md](references/dependencies-update.md) |
| Inicializar un nuevo proyecto Django + Docker (`uv`, API vs Monolito, multi-tenant vs single-tenant, actualización de `django-general-utils`) | [references/project-bootstrap.md](references/project-bootstrap.md) |
| Construcción optimizada de Docker (multi-stage, BuildKit, `.dockerignore`, local, Cloud Run, Proxmox, Gunicorn vs Daphne) | [references/docker-optimization.md](references/docker-optimization.md) |
| Plantilla de runbook de salida a producción por rama | [references/release-runbook-template.md](references/release-runbook-template.md) |
