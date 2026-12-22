---
name: django-api-saas
description: >
  Patrones de arquitectura y seguridad para plataformas SaaS multi-tenant en Django/DRF:
  aislamiento por schema (`django-tenants` y variante `django-tenant-users` con feature flags),
  control de acceso por roles y scoping de querysets, WebSockets con Django Channels/Daphne,
  panel interno staff-only (Django + HTMX + DataTables + CSP + IAP), captura centralizada de
  errores multi-cliente, integraciones MCP/M2M, OAuth 2.1 + PKCE, webhooks anti-SSRF, idempotencia
  y contrato de fixtures E2E con frontends hermanos. Activar al construir, extender o auditar APIs
  SaaS multi-tenant en Django.
---

# Django API SaaS (Multi-tenant, Roles, Sockets, Panel y Operaciones)

Guía de estándares para plataformas SaaS B2B en Django + DRF con aislamiento multi-tenant por schema
PostgreSQL, API REST/WebSocket, panel interno de operaciones y frontends desacoplados.

> **Convención de idioma:** toda la documentación, comentarios, docstrings, mensajes de usuario,
> commits y PRs se escriben en **español**. Los identificadores de código (clases, funciones,
> variables, campos, URLs y nombres de archivos) se escriben en **inglés**.

---

## Mapa de referencias

Consultar la referencia específica antes de tocar cualquiera de estas áreas:

| Área | Referencia | Cuándo consultarla |
|---|---|---|
| **Multi-tenancy** | [references/multitenancy.md](references/multitenancy.md) | `SHARED_APPS`/`TENANT_APPS`, helpers de tenant, `USE_X_FORWARDED_HOST=False`, FKs y borrados cross-schema, variante `django-tenant-users` y feature flags por tenant |
| **Roles y scoping** | [references/roles-and-scoping.md](references/roles-and-scoping.md) | `HasRolePermission`, `endpoint_registry`, `for_rol`/`editable_by`/`AuthorPrivateQuerySet`, FKs de escritura, `@action` públicas (`authentication_classes=[]`) y auditoría de escrituras |
| **WebSockets** | [references/sockets.md](references/sockets.md) | Daphne ASGI, `TokenAuthMiddlewareSocket`, `JsonSafeAsyncAPIConsumer`, `to_json_safe`, `tenant_context`, gotcha `post_init` en `.groups`, M2M e `InMemoryChannelLayer` |
| **Panel interno** | [references/internal-panel.md](references/internal-panel.md) | `/panel/` staff-only (Django + HTMX + Bootstrap 5), `PanelAjaxDatatableView`, CSP estricto sin handlers inline, Apache ECharts, paleta por script y exposición con IAP + Cloud Armor |
| **Captura de errores** | [references/error-capture.md](references/error-capture.md) | Captura centralizada multi-cliente (backend, SPA, extensión), worker firmado con HMAC, sanitización server-side, presupuestos de incidentes y retención |
| **Integraciones, MCP, OAuth 2.1 y Webhooks** | [references/integrations-mcp-oauth-webhooks.md](references/integrations-mcp-oauth-webhooks.md) | Evaluación continua (MCP solo lectura, catálogo OpenAPI, webhooks *lazy*, feature flag), titularidad de tokens, OAuth 2.1 + PKCE `S256`, `PROXY_HOPS`, anti-SSRF/DNS Rebinding, `Idempotency-Key` y auditoría `401` |
| **Contrato E2E** | [references/e2e-fixtures-contract.md](references/e2e-fixtures-contract.md) | Sincronización de respuestas API con fixtures E2E de frontends hermanos, `manifest.json`, anonimización y checklist de PR |

---

## Principios transversales

1. **Todo recurso es un ViewSet explícito:** combinar `mixins.*ModelMixin` + `GenericViewSet` con
   `http_method_names` acotado; nunca `ModelViewSet`. Reservar `@action` para métricas, acciones de
   estado o descargas — nunca para listados de entidades.
2. **Aislamiento de tenant por defecto:**
   - Modelos de negocio de cliente viven en `TENANT_APPS`; el schema activo aísla los datos.
   - Modelos en `SHARED_APPS` con datos por cliente filtran siempre con `.for_tenant()` antes de
     `.for_rol(user)`, incluidos sus modelos hijos.
   - Nunca leer `connection.tenant` directo en viewsets o lógica de negocio: usar los helpers
     canónicos (`get_current_client()`, `get_current_schema_name()`, `get_current_platform_url()`).
   - Validar pertenencia del usuario al tenant en **cada** request (JWT HTTP y handshake WebSocket),
     no solo al iniciar sesión.
3. **Permisos y datos acotados en todas las capas:**
   - Un permiso en el menú o frontend no protege la API.
   - Ningún campo FK en un serializer de escritura puede usar `Model.objects.all()` si el destino
     tiene scoping por tenant o rol.
4. **Cifras derivadas en el servidor:** porcentajes, coberturas, variaciones y banderas de umbral
   salen calculados del backend (`null` sobre base cero, nunca `0`); el frontend solo formatea.
5. **Escritura segura con `ATOMIC_REQUESTS=True`:** si una petición que va a fallar necesita
   registrar algo (intento de login fallido, auditoría o error técnico), responder sin lanzar
   excepción, aislar con savepoint controlado o despachar fuera de `on_commit` (p. ej. Cloud Task).
6. **Toda funcionalidad operativa trae su mantenedor en `/panel/`** en el mismo cambio (nunca
   deferir al admin de Django, que en producción no se expone).

---

## Checklist: agregar una app nueva en SaaS multi-tenant

Olvidar un paso produce 404, permisos inexistentes en roles o tablas faltantes en producción:

- [ ] **Schema:** clasificar en `SHARED_APPS` o `TENANT_APPS`. Un modelo de tenant puede tener FK
  a uno compartido (siempre que no lo reconstruya un sync), nunca al revés.
- [ ] **Rutas:** registrar `path("<app-con-guiones>/", include("<app>.paths.v1"))` en `main/api/v1.py`
  (y consolidar `websocket_urlpatterns` si expone sockets).
- [ ] **Permisos:** registrar `"<app>.paths.v1"` en `_PATH_MODULES` del `endpoint_registry` (o
  declarar `exclude_action_permission = ["__all__"]` si es estrictamente personal).
- [ ] **Auditoría de escrituras:** agregar frases descriptivas para todo endpoint `POST`/`PATCH`/`PUT`/`DELETE`
  en el registro de descripciones de auditoría.
- [ ] **Señales:** conectar `register_model_signals(self.name)` en `AppConfig.ready()`.
- [ ] **Panel interno:** agregar vistas en `<app>/views/panel/`, rutas en `<app>/paths/panel.py` e
  ítem de sidebar si requiere gestión interna.
- [ ] **Evaluación de integraciones:** decidir explícitamente si expone herramientas solo lectura en MCP, entra en catálogo OpenAPI filtrado (etiquetas en español + test de lista blanca), emite eventos webhook *lazy* vía `transaction.on_commit` o requiere feature flag compartido back/front.
- [ ] **Tests y migraciones:** registrar factories en `<app>/tests/conftest.py`, añadir rutas al test
  de esquema OpenAPI (`--fail-on-warn`) y verificar `python manage.py makemigrations --check --dry-run`.
- [ ] **Despliegue:** apps de tenant requieren `migrate_schemas` completo (sin `--shared`); actualizar
  fixtures E2E del frontend hermano si cambia el contrato de la API.
