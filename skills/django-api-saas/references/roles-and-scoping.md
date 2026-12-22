# Roles, Permisos, Scoping de Querysets y Auditoría de Escrituras

Guía para diseñar autorización granular por rol, aislamiento de registros por visibilidad/autoría,
acciones públicas seguras y trazabilidad de escrituras en APIs DRF multi-tenant.

---

## 1. Control de permisos por rol (`HasRolePermission` + `endpoint_registry`)

### Activación y `subject`

Agregar `HasRolePermission` en `permission_classes` **siempre después** de `IsAuthenticated`.
Evalúa `{basename}_{action}` contra los permisos activos asignados a los `Role` del usuario (los
superusuarios pasan sin consultar la BD).

```python
from drf_spectacular.utils import extend_schema, extend_schema_view
from rest_framework import mixins, permissions, viewsets

@extend_schema(tags=["Órdenes"])  # siempre ENCIMA de @extend_schema_view -> subject = "Órdenes"
@extend_schema_view(
    list=extend_schema(summary="Listar órdenes"),
    retrieve=extend_schema(summary="Obtener orden"),
    partial_update=extend_schema(summary="Actualizar orden"),
)
class OrderViewSet(
    mixins.ListModelMixin,
    mixins.RetrieveModelMixin,
    mixins.UpdateModelMixin,
    viewsets.GenericViewSet,
):
    permission_classes = [permissions.IsAuthenticated, HasRolePermission]
    http_method_names = ["get", "patch"]
```

- `@extend_schema(tags=[...])` va **siempre encima** de `@extend_schema_view(...)`. Su primer tag
  define el `subject` con el que se agrupan los permisos en el editor de roles.
- Toda app nueva con endpoints protegidos por rol debe agregar `"<app>.paths.v1"` a `_PATH_MODULES`
  del `endpoint_registry`; si falta, sus acciones nunca aparecen como permisos asignables.

### Exclusiones de permisos (`exclude_action_permission`)

| Declaración | Registro de permisos asignables | En runtime (`HasRolePermission`) |
|---|---|---|
| Sin `exclude_action_permission` | Registra todas las acciones | Valida permiso en todas |
| `exclude_action_permission = ["list", "retrieve"]` | Excluye esas acciones | Omite el check de rol (mantiene `IsAuthenticated`) |
| `exclude_action_permission = ["__all__"]` | Excluye el ViewSet completo | Omite el check de rol en todo el ViewSet |

### Presupuesto de permisos en JWT (`shared_action_permissions`)

El access token viaja en cookie/header y tiene un presupuesto de tamaño acotado. Al agregar acciones
auxiliares (`retrieve`, `overview`, `rotate`, `revoke`, `deliveries`, etc.), **no** crear permisos
independientes innecesarios:
- Mapear cada acción auxiliar a su permiso base mediante `shared_action_permissions` (y excluir las
  estrictamente personales o de lectura sin rol vía `exclude_action_permission`).
- Validar en herramientas internas y servidores MCP contra los **códigos reales registrados** en
  `endpoint_registry`, nunca contra cadenas de permiso asumidas o duplicadas.

### Migraciones de otorgamiento automático al agregar acciones nuevas

Cuando se agrega una acción nueva ligada a una pantalla ya existente (p. ej. `overview` o métricas
de detalle en un ViewSet con `HasRolePermission`):
- Asignar un `summary` claro en `@extend_schema` (es la etiqueta visible en el editor de roles).
- Declarar el par `"<basename>_<nueva_accion>": "<basename>_<accion_base>"` en el mapa de grants y
  crear una **migración de datos idempotente** que otorgue el permiso nuevo a todo rol que ya posea
  el permiso base, evitando que los usuarios pierdan acceso al desplegar.

---

## 2. Scoping de querysets: `for_rol`, `editable_by` y datos personales/privados

### 2.1 Patrón base: `for_rol(user)` y `for_tenant()`

Delegar siempre el alcance al QuerySet del modelo, nunca escribir filtros de permisos inline en el
ViewSet:

```python
def get_queryset(self):
    # Modelo en TENANT_APPS:
    return Order.objects.for_rol(self.request.user)

    # Modelo en SHARED_APPS con datos por cliente:
    return SharedDocument.objects.for_tenant().for_rol(self.request.user)
```

- **No agregar `.distinct()` por defecto:** una cadena de FKs a-uno nunca duplica filas. Agregar
  `.distinct()` innecesariamente obliga a PostgreSQL a materializar y ordenar antes de aplicar
  `LIMIT` (y al combinarse con anotaciones/paginación degrada `.count()` a subqueries sin `LIMIT`).
  Aplicar `.distinct()` solo en el backend de filtro específico que atraviesa una relación a-muchos.
- **Check de administrador:** usar `user.is_superuser` (built-in de Django), no propiedades custom
  duplicadas.

### 2.2 Ver todo en el tenant, modificar solo lo propio (`editable_by`)

Para recursos visibles por todo el equipo del tenant pero modificables solo por su dueño (p. ej.
borradores, cotizaciones o plantillas):

1. `for_rol(user)`: visibilidad (`none()` si anónimo, `all()` si autenticado; el acceso al endpoint
   lo controla `HasRolePermission`).
2. `editable_by(user)`: `for_rol(user)` filtrado al propietario (con bypass para `is_superuser`).
   Se usa en `get_queryset()` cuando `self.action in WRITE_ACTIONS` (`partial_update`, `destroy`,
   acciones `POST` mutadoras). Un registro visible pero ajeno responde **404** (no 403).
3. **Creación de hijos sobre padre ajeno:** validar en el serializer (`validate_<parent>`) que el
   padre pertenezca a `editable_by(user)`, respondiendo **400**.
4. **Señal para el frontend:** exponer un booleano de solo lectura `is_editable` en el serializer del
   padre para que la UI muestre u oculte controles sin replicar la regla de negocio.

### 2.3 Datos personales vs registros privados en espacio compartido

| Tipo | Modelo y QuerySet | Bypass superuser | Permisos |
|---|---|---|---|
| **Personales** (etiquetas, filtros guardados, preferencias, seguimientos) | FK `user` (`CASCADE`). `for_rol(user)` filtra `user=user` siempre | **No** (propiedad personal, no permiso) | `exclude_action_permission = ["__all__"]`. El `user` se asigna en `serializer.create()` desde `request.user`, nunca desde el body |
| **Identidad de sesión** (`users/me/`) | `@action` sin PK en la URL sobre un ViewSet con roles | N/A (`request.user`) | Incluir la acción en `exclude_action_permission` y dejarla con `IsAuthenticated` en `get_permissions()`. Nunca pasar tokens en la URL |
| **Privados en espacio compartido** (`is_private`) | Heredar de `AuthorPrivateQuerySet`: `for_rol(user)` = `Q(is_private=False) \| Q(created_by=user)`; `editable_by(user)` = solo `created_by=user` | **No** | Acciones de escritura usan `editable_by` (404 en ajenos). Modelos hijos heredan la visibilidad en su propio `for_rol` y validan acceso en `validate_<parent>` |

Reutilizar `AuthorPrivateQuerySet` en vez de repetir el `Q(...)` en cada modelo con `is_private`.

---

## 3. Regla de auditoría: FKs de escritura y pertenencia al tenant

Brechas reales frecuentes que todo PR con serializers o viewsets debe evitar:

1. **Nunca usar `Model.objects.all()` en un campo FK de un serializer de escritura** cuando el
   modelo destino tiene `for_rol()` / `for_tenant()` o pertenece a un tenant. Asignar el queryset
   acotado en `get_fields()` usando `request.user` (mismo alcance que el listado de ese recurso) y
   cubrir con un test que el PK de otro tenant o no visible sea rechazado.
2. **Validar pertenencia al tenant en cada petición:** el backend de autenticación JWT (y el
   handshake WebSocket) debe verificar que `request.user` pertenece al tenant activo en cada llamada.
3. **Evitar pruebas de subcadena con tuplas de un elemento:** escribir `self.action == "current"` o
   `self.action in ("current",)` — nunca `self.action in ("current")` (compara substring en `str`).
4. **Acciones de escritura en catálogos abiertos en lectura:** si un listado queda en `IsAuthenticated`
   para alimentar selectores, agregar `HasRolePermission` explícitamente a `create`/`update`/`partial_update`
   en `get_permissions()`.

---

## 4. Acciones públicas o con token propio dentro de un ViewSet autenticado

### 4.1 Acción pública puntual (`AllowAny` + `authentication_classes=[]`)

Cuando una sola acción dentro de un ViewSet autenticado debe ser consumida sin sesión (p. ej.
descarga con token firmado, callback de extensión o webhook), declararla en el propio `@action`:

```python
@action(
    detail=True,
    methods=["post"],
    url_path="report-step",
    permission_classes=[permissions.AllowAny],
    authentication_classes=[],  # OBLIGATORIO en métodos no seguros
)
def report_step(self, request, *args, **kwargs):
    # Validación explícita obligatoria (p. ej. firma criptográfica / TimestampSigner)
    ...
```

> **Por qué `authentication_classes=[]` es obligatorio en `POST`/`PATCH`/`PUT`/`DELETE`:**
> `AllowAny` solo omite la *autorización*; DRF sigue ejecutando `DEFAULT_AUTHENTICATION_CLASSES`.
> Si `SessionAuthentication` está activa y el cliente hereda una cookie de sesión del navegador (p.
> ej. una extensión con `host_permissions`), DRF ejecuta `enforce_csrf()`, valida `Origin` contra
> `CSRF_TRUSTED_ORIGINS` y responde **403 CSRF Failed** antes de llegar a la acción. Con
> `authentication_classes=[]`, DRF no intenta autenticar por sesión y delega toda la seguridad en
> la validación explícita del token.

### 4.2 Variante con usuario real vía token en cabecera (`BaseAuthentication`)

Si un cliente sin sesión (p. ej. extensión o agente) necesita atribución de autoría (`created_by`,
límites por usuario):
- Implementar una subclase de `BaseAuthentication` que lea el token desde una cabecera dedicada
  (nunca en query string, que queda en logs), verifique firma + alcance (p. ej. `pk` de la URL,
  tenant, corrida activa con nonce rotatorio) y devuelva el usuario real activo.
- Declarar `authentication_classes=[CustomTokenAuthentication]` y `permission_classes=[IsAuthenticated]`
  en la acción (y excluirla de `HasRolePermission` con `exclude_action_permission`).
- Como no usa `SessionAuthentication`, no dispara `enforce_csrf()`. Si el frontend también la llama,
  registrar la cabecera personalizada en `CORS_ALLOW_HEADERS`.

### 4.3 Variante de feed por URL (clientes que no envían cabeceras, ej. `.ics`)

Cuando un cliente externo no puede enviar cabeceras ni cookies y requiere una extensión en la ruta
(p. ej. `calendar/<token>.ics`):
- Montar fuera del router con `re_path` y `ViewSet.as_view({"get": "feed"}, permission_classes=[AllowAny], authentication_classes=[], throttle_classes=[...])`.
- Guardar el token de alta entropía **solo como hash**, soportar revocación/rotación, revalidar en
  cada lectura que el dueño y su tenant sigan activos/autorizados, y responder el mismo **404** con
  `Cache-Control: no-store` ante cualquier negativa.

### 4.4 Gotchas de testing para acciones con overrides

- `ViewSet.as_view({"post": "mi_accion"})` **ignora** los `permission_classes`/`authentication_classes`
  del decorador `@action` (el router es quien los pasa como `initkwargs`). Pasarlos explícitamente en
  `as_view(...)` al testear sin router.
- `APIRequestFactory()` trae `enforce_csrf_checks=False` por defecto, ocultando el bug de
  `SessionAuthentication`. Para tests de regresión de CSRF usar `APIRequestFactory(enforce_csrf_checks=True)`.

---

## 5. Auditoría legible de acciones de escritura

Cuando existe acceso remoto de soporte o auditoría visible para el cliente final, **nunca** mostrar
métodos HTTP y URLs crudas al usuario; traducir cada ruta de escritura a una frase clara en español.

### Mecanismo recomendado

1. **Middleware de auditoría** fuera de la transacción de la vista: registra toda petición de
   escritura (`POST`, `PUT`, `PATCH`, `DELETE`), incluyendo las rechazadas (4xx/5xx), guardando
   `method`, `path`, `view_name` (nombre resuelto de URL) y `status_code`.
2. **Registro de descripciones (`describe_action`)** indexado por `view_name`:
   - `ACTION_PHRASES`: frases específicas para acciones custom (p. ej. `"v1:order-publish"` →
     `"Publicó una orden"`).
   - `RESOURCE_NOUNS`: sustantivo en español por recurso para rutas CRUD `-list`/`-detail` combinado
     con el verbo del método (`POST` «Creó», `PATCH`/`PUT` «Modificó», `DELETE` «Eliminó»).
   - No derivar del `verbose_name` del modelo si está en inglés o es demasiado técnico.
   - Respuestas con código `>= 400`: prefijar como intento fallido («Intentó modificar..., pero no se
     aplicó»).
3. **Test obligatorio de cobertura de rutas:** una prueba automática recorre todas las rutas `v1:`
   que aceptan métodos de escritura (incluidas acciones con token propio) y falla si alguna carece
   de frase registrada.
4. **Guardas de seguridad en sesiones de soporte/suplantación:**
   - Tokens de vida corta (p. ej. 60 min), **no renovables** en el endpoint de refresh y rechazados
     por el middleware WebSocket.
   - Revalidar en cada request que la sesión de soporte siga activa y autorizada.
   - Bloquear (`403` auditado) todo `DELETE` y escrituras sensibles (usuarios, roles/permisos,
     credenciales externas, tickets de autorización, notificaciones o rotación de tokens secretos).
   - Prohibir suplantación sobre cuentas `is_staff` o `is_superuser`.
