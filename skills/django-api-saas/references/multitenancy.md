# Multi-tenancy en PostgreSQL (`django-tenants` y variantes)

Guía de aislamiento multi-tenant por schema PostgreSQL. Cubre el patrón estándar con `django-tenants`
y dos variantes frecuentes: gestión de membresías por tenant con `django-tenant-users` y feature
flags explícitos por tenant.

---

## 1. Arquitectura de schemas: `SHARED_APPS` vs `TENANT_APPS`

Cada cliente (`Client`) posee su propio schema en PostgreSQL. El schema `public` es obligatorio y
aloja los modelos de plataforma.

| Capa | Dónde se registra | Qué aloja |
|---|---|---|
| `public` (compartido) | `SHARED_APPS` | `customers` (`Client`, `Domain`), `authentication.User`, sesiones, planes/suscripciones, configuración global, alertas operativas, catálogos compartidos |
| Schema de tenant | `TENANT_APPS` | Datos de negocio aislados del cliente (órdenes, productos, documentos, notas, tareas, plantillas) |

**Reglas estructurales:**
- La app que define `AUTH_USER_MODEL` va **solo en `SHARED_APPS`**, nunca en `TENANT_APPS`. Duplicar
  la tabla de usuarios en cada schema genera `IntegrityError` intermitentes en FKs (`created_by`,
  `owner`) según el `search_path` activo.
- Un modelo de `TENANT_APPS` puede tener FK hacia un modelo de `SHARED_APPS` estable; **nunca** un
  modelo compartido puede tener FK hacia un modelo de tenant.
- Los modelos en `SHARED_APPS` que almacenan datos pertenecientes a clientes específicos (p. ej.
  notificaciones, solicitudes de IA o documentos compartidos/privados) deben etiquetarse con una FK
  opcional a `Client` y exponer `.for_tenant()` en su QuerySet.
- En producción, desplegar migraciones de apps de tenant con `migrate_schemas` **sin** `--shared`.

---

## 2. Resolución por `Host` y `USE_X_FORWARDED_HOST = False`

`TenantMainMiddleware` (primero en `MIDDLEWARE`) resuelve el tenant buscando el `Host` de la
petición en la tabla `Domain`. Un host sin fila `Domain` responde **404**.

> **Regla de seguridad crítica:** fijar `USE_X_FORWARDED_HOST = False` cuando el balanceador de
> carga no sobreescribe `X-Forwarded-Host`. Con `True`, un cliente externo puede enviar una cabecera
> `X-Forwarded-Host: otro-tenant.ejemplo.com` y elegir el tenant objetivo de la petición.

- Todo host nuevo que deba llegar a Django (p. ej. dominio del panel interno o URL del worker)
  requiere dos piezas: su fila `Domain` (asociada al tenant correspondiente o a `public`) y su regla
  en el URL map del balanceador.
- Validar pertenencia del usuario al tenant resuelto en **cada petición autenticada** (JWT HTTP y
  WebSocket), no solo en login/refresh. Un token válido emitido para el tenant A nunca debe servir
  en el host del tenant B (responder `401`, o tratar como anónimo en WebSockets).

---

## 3. Helpers canónicos de contexto de tenant

Nunca acceder a `connection.tenant` directamente en viewsets, serializers o servicios de negocio.
Centralizar el acceso en `main/utils/tenant/` con guardas defensivos para el schema `public` y
conexiones sin tenant:

| Helper | Retorno | Uso |
|---|---|---|
| `get_current_client()` | Instancia `Client` activa o `None` si el schema es `public` o no está disponible | ViewSets, servicios y señales que requieren asociar o validar el tenant activo |
| `get_current_schema_name()` | `str` con el `schema_name` (incluye `"public"`) o `None` | Primitiva de bajo nivel cuando el llamador distingue explícitamente `"public"` |
| `get_current_platform_url()` | URL del dominio primario con esquema (`https://...`) o `""` | Enlaces en correos, notificaciones y callbacks |

`connection.tenant` directo se reserva únicamente para utilidades internas de bajo nivel (como
middlewares o señales de infraestructura) donde las dependencias diferidas ya están controladas.

### `tenant_context` vs `schema_context` en scripts y shell

- Usar siempre **`tenant_context(client)`** (pasando la instancia real `Client`) cuando el código
  llama a `.for_tenant()`, `.for_rol()` o helpers que inspeccionan `Client`.
- `schema_context("mi_schema")` asigna un `FakeTenant` sin PK real; cualquier consulta que filtre
  por `client=get_current_client()` falla con `Field 'id' expected a number but got <FakeTenant>`.
- Reservar `schema_context("public")` para operaciones explícitas sobre el schema público.

### Modelos compartidos con datos por tenant (`for_tenant()`)

En modelos que viven en `SHARED_APPS` pero mezclan registros públicos y privados por cliente:
- Aplicar `.for_tenant()` **antes** de `.for_rol(user)`.
- **Modelos hijos** de una entidad compartida con `client`: también deben filtrar por tenant. En
  tablas grandes, preferir un anti-join contra las pocas entidades privadas de otros tenants
  (`exclude(parent__in=other_tenants_parent_pks())`) en lugar de un `OR` con `JOIN` sobre `parent__client`
  que degrada millones de filas.

---

## 4. Claves foráneas cross-schema y borrado de modelos compartidos

Cuando modelos de `TENANT_APPS` referencian con FK a un modelo de `SHARED_APPS` (p. ej. un `Item`
de tenant apuntando a un `CatalogEntry` compartido), ocurren tres trampas graves en PostgreSQL:

### 4.1 Borrado puntual desde `public` falla en el collector

Al ejecutar `.delete()` sobre un modelo compartido, el collector de Django inspecciona todas las
relaciones inversas (`CASCADE`/`SET_NULL`), incluyendo las tablas de `TENANT_APPS`. Si el `search_path`
está en `public`, esas tablas no existen y PostgreSQL lanza `ProgrammingError: relation "<tabla_tenant>" does not exist`.

- **Regla:** ejecutar borrados puntuales dentro de `schema_context(<tenant>)` para que el
  `search_path` incluya `<tenant>, public`.
- El collector solo inspecciona el **tenant activo**. Si la fila compartida está referenciada desde
  varios tenants, limpiar cada tenant iterando `get_tenant_model()` antes de borrar el registro
  compartido, o el `DELETE` fallará por violación de FK en otros schemas.

### 4.2 Borrado masivo de modelos compartidos desde un job en `public`

Cuando un proceso de purga masiva borra miles de filas compartidas referenciadas por tenants, usar
el patrón **proteger primero + borrado crudo verificado**:

1. **Proteger primero:** recorrer `get_tenant_model()` con `tenant_context(tenant)` para recolectar
   los PKs referenciados activamente y excluirlos del lote a borrar. Si un tenant no se puede leer,
   **abortar la corrida** (nunca borrar sin certeza). Si un schema aún no tiene las tablas migradas
   (`connection.introspection.table_names()`), interpretarlo como «sin referencias que proteger».
2. **Borrado crudo en orden** dentro de `transaction.atomic()`: eliminar hijos compartidos con
   `queryset._raw_delete(using=...)` (`CASCADE` manual), limpiar relaciones `SET_NULL` con
   `.update(fk=None)` y borrar finalmente el padre. Aplica solo a modelos sin necesidad de señales
   ni historial por fila.
3. **Verificación explícita de constraints:** las FKs de Django son `DEFERRABLE INITIALLY DEFERRED`.
   Llamar a `connection.check_constraints()` dentro del bloque `atomic()` para que cualquier
   `IntegrityError` salte en el punto controlado y no al hacer `COMMIT`.
4. **Test de clasificación de relaciones:** mantener un test automático que introspecte todos los
   modelos de tenant con FK al modelo compartido; si alguien agrega una nueva relación, la suite
   falla hasta declararla explícitamente como protegida o descartable.

### 4.3 Nunca apuntar con FK a filas que un sync reconstruye (clave natural)

Un modelo de tenant **nunca** debe tener FK a una tabla compartida que un comando de sincronización
borra y reconstruye en `public`:
- El `DELETE` del sync fallará en el collector aunque el tenant tenga cero filas, o destruirá datos
  del tenant por `CASCADE`/`SET_NULL`.
- **Solución:** almacenar la **clave natural normalizada** (p. ej. código o nombre normalizado
  `lower(trim(value))`) en lugar de una FK. Validar exclusión mutua con constraint si convive con
  otra FK estable, normalizar en el serializer al escribir y filtrar, y resolver el PK vigente en
  tiempo de lectura si hace falta enlazarlo.

---

## 5. Variante: `django-tenant-users` (identidad global + permisos por tenant)

Cuando una misma persona (mismo `email`) puede pertenecer a múltiples tenants con distintos roles en
cada uno, se agrega `django-tenant-users` sobre `django-tenants`.

### Configuración de apps

- `authentication` (que define `AUTH_USER_MODEL`) va **solo en `SHARED_APPS`**.
- `django.contrib.contenttypes`, `django.contrib.auth` y `tenant_users.permissions` van
  **dual-listados** en `SHARED_APPS` **y** `TENANT_APPS` a propósito: cada tenant mantiene su propia
  tabla `UserTenantPermissions`, `Group` y `Permission`.
- `django.contrib.admin` va **solo en `SHARED_APPS`** (para gestionar `Client`/`Domain` en `public`).

### Modelo `User` y creación en dos pasos

`User` hereda de `tenant_users.tenants.models.UserProfile` (`USERNAME_FIELD = "email"`, sin
`username`). `is_staff` e `is_superuser` **no son columnas**: son propiedades resueltas contra
`UserTenantPermissions` del tenant activo en `connection`.

**Reglas obligatorias:**
1. **Crear y vincular son siempre dos pasos:** `User.objects.create(...)` solo crea la identidad
   global. Sin `tenant.add_user(user, is_superuser=..., is_staff=...)`, `TenantAccessMiddleware`
   responde **404** en el dominio del tenant.
2. **Nunca llamar `create_user()` / `create_superuser()` dentro de un tenant:** `UserProfileManager`
   exige `connection.schema_name == "public"` y lanza `SchemaError` si se llama en un schema de
   tenant. Dentro de vistas o servicios de tenant usar `User.objects.create(...)` +
   `set_password()` / `set_unusable_password()` + `connection.tenant.add_user(user)`.
3. **`Client` hereda de `TenantBase`:** requiere `owner` (FK obligatorio), pero `owner` **no otorga
   membresía** automáticamente — siempre llamar `client.add_user(owner, is_superuser=True, is_staff=True)`.
4. **Provisionamiento idempotente:** encapsular creación de tenant en un servicio (`provision_tenant()`)
   usado por CLI (`create_client`), panel de soporte y admin. Bootstrapear `public` una única vez
   con `create_public_tenant(...)`.
5. **Cuentas de integración:** siguen el mismo flujo (`set_unusable_password()` + `tenant.add_user(user)`).
6. **Django Admin:** deshabilitar `has_delete_permission` en `ClientAdmin`/`UserAdmin` (su `delete()`
   lanza `DeleteError` sin `force_drop=True`) y `has_add_permission` en `UserAdmin` y
   `UserTenantPermissionsAdmin` (evita desincronizar `user.tenants` y `UserTenantPermissions`).
7. **Sesiones de soporte cross-domain:** si el staff de `public` necesita ingresar temporalmente a un
   tenant, usar un modelo de auditoría inmutable (`SupportSession`) con token de un solo uso y vida
   corta (~60 s), membresía temporal revocable (`granted_membership=True`), banner de salida visible
   y comando periódico para cerrar sesiones abandonadas. Guardar `staff` en campo explícito (nunca
   confiar en `created_by` implícito fuera de un request HTTP).
8. **Tests:** bootstrapear `public` antes del tenant de pruebas y vincular al usuario de pruebas con
   `add_user()`. Cualquier test que instancie `ClientFactory()` debe ejecutar
   `connection.set_schema_to_public()` primero.

### Management commands por tenant

Usar los wrappers de `django-tenants` en vez de implementar `--schema` manualmente en cada comando:

```bash
python manage.py tenant_command seed_base_data --schema=acme
python manage.py all_tenants_command seed_base_data
```

---

## 6. Variante: Feature flags explícitos por tenant

Cuando módulos enteros son opcionales por plan o contrato, modelar cada capacidad como un
**`BooleanField` explícito** en `Client` (no un `JSONField` ni `ArrayField` genérico):

```python
class Client(TenantBase):
    # Convención obligatoria: <feature>_enabled, apagado por defecto
    external_sync_enabled = models.BooleanField(default=False)
```

Como `connection.tenant` ya está cargado en memoria en cada request, consultar el flag tiene **cero
queries adicionales**.

### Regla de visibilidad: `404`, nunca `403`

Una funcionalidad apagada para el tenant debe comportarse como inexistente (`Http404`), no como «sin
permiso» (evita filtrar qué módulos existen).

- **Vistas HTML (`TenantFeatureRequiredMixin`):** colocar **primero en el MRO**, antes de
  `PermissionRequiredMixin`, para evaluar el flag antes que login o permisos:

```python
class TenantFeatureRequiredMixin:
    tenant_feature_required = None

    def dispatch(self, request, *args, **kwargs):
        if not getattr(connection.tenant, self.tenant_feature_required, False):
            raise Http404
        return super().dispatch(request, *args, **kwargs)
```

- **Endpoints DRF (`TenantFeatureRequired`):** factory de permission class que levanta `Http404`:

```python
def TenantFeatureRequired(field_name):
    class _TenantFeatureRequired(permissions.BasePermission):
        def has_permission(self, request, view):
            if not getattr(connection.tenant, field_name, False):
                raise Http404
            return True
    return _TenantFeatureRequired
```

  Si una acción específica dentro de un ViewSet compartido depende del flag (p. ej. un webhook de
  integración), aplicarlo solo en `get_permissions()` para esa `self.action`, nunca al ViewSet entero.

- **Templates y sidebar:** exponer `connection.tenant` vía context processor (`{"TENANT": connection.tenant}`)
  y condicionar el menú con `{% if TENANT.<feature>_enabled %}`.
- **Límite de `urls.py`:** el ruteo de Django es estático por proceso; nunca condicionar `include()`
  por tenant. Las URLs permanecen registradas y el mixin/permission devuelve `404`.
- **Evaluación continua:** al diseñar cualquier funcionalidad nueva, evaluar explícitamente si
  requiere un feature flag compartido entre backend y frontend (ver [integrations-mcp-oauth-webhooks.md](integrations-mcp-oauth-webhooks.md) § 1).
