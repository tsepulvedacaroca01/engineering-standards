# Integraciones, MCP, OAuth 2.1, Tokens M2M y Webhooks Seguros

Estándar de diseño y seguridad para exponer APIs de integración M2M, servidores MCP, flujos
OAuth 2.1 + PKCE, webhooks salientes, idempotencia HTTP y auditoría en plataformas SaaS multi-tenant.

---

## 1. Evaluación continua de funcionalidades nuevas

Toda funcionalidad nueva en el backend **debe evaluarse explícitamente** antes de cerrar el diseño
para decidir qué puntos de integración aplica:

| Dimensión | Qué decidir | Regla obligatoria |
|---|---|---|
| **MCP (solo lectura)** | ¿Expone *tools*, *resources* o *prompts* útiles para agentes? | Las herramientas MCP son **solo lectura**; toda mutación real ocurre siempre vía API REST autenticada. |
| **Catálogo OpenAPI de integración** | ¿Debe aparecer en el esquema filtrado M2M/integraciones? | Exigir etiquetas legibles en español y test de paridad contra la lista blanca de módulos permitidos. |
| **Webhooks salientes** | ¿Representa un evento de negocio relevante para suscriptores? | Encolar siempre vía `transaction.on_commit(...)` y construir el payload de forma *lazy* (solo si existen suscripciones activas para ese evento y tenant). |
| **Feature flag compartido** | ¿Es una capacidad modular por plan o contrato? | Declarar un flag explícito en tenant compartido entre backend (404 si apagado) y frontend (ver [multitenancy.md](multitenancy.md) § 6). |

### 1.1 Respuestas MCP informativas y enlaces canónicos del tenant

Toda herramienta MCP de solo lectura debe optimizar la utilidad para el usuario final y evitar que
el agente derive a sitios externos como enlace principal:

- **Enlace prioritario del tenant (`app_url` / `<plataforma>_url`):** enriquecer las respuestas en
  lote (1 query batch por tipo de entidad, sin N+1 y dentro del bloque read-only) con la URL directa
  de la aplicación construida con el **dominio primario real del tenant** (siempre `https://` fuera
  de desarrollo local).
- **Enlace externo solo como referencia secundaria:** cuando exista un registro originado en un
  portal o sistema externo, devolver su URL bajo una clave secundaria explícita (`external_url` /
  `url_portal_externo`), nunca reemplazando al enlace propio de la aplicación.
- **Códigos de referencia y contexto completo:** incluir siempre el código de referencia de negocio
  (`reference_code` de la entidad general, aplicable a todos sus subtipos) junto con los metadatos
  esenciales (tipo, origen/canal, contraparte, estado, fechas clave y montos cuando apliquen).
- **Instrucciones en `initialize`:** reforzar en `instructions` del handshake MCP la URL base del
  espacio de trabajo del tenant, la prioridad del enlace propio y la obligación de citar siempre el
  código de referencia.

---

## 2. Titularidad de tokens personales, políticas por tenant y gestión

### 2.1 Propiedad de tokens y alcance de `*_manage_all`

- **Rotación exclusiva del titular:** `rotate` exige estrictamente `token.user_id == request.user.pk`. Ningún administrador puede rotar un token personal ajeno ni recibir el secreto en claro de otro usuario.
- **Permiso administrativo `*_manage_all` (solo contención y auditoría):** permite listar/auditar tokens del tenant, revocarlos o aplicar medidas de contención (p. ej. `allow_ai=False`). **Nunca** permite ampliar alcances (`scopes`), modificar listas de IPs permitidas, subir cuotas ni leer/obtener el secreto en claro.
- **Notificación obligatoria al titular:** cada vez que un administrador revoque o restrinja el token de otro usuario, disparar una notificación explícita al titular indicando el cambio y motivo.

### 2.2 Política por tenant y concurrencia

- **Expiración obligatoria por defecto:** `allow_no_expiration = False` en la política del tenant. Solo tenants autorizados explícitamente pueden emitir tokens sin vencimiento.
- **Límites concurrentes protegidos con advisory locks:** serializar mediante `pg_advisory_xact_lock` por clave determinista `(tenant_id, user_id)` o `(tenant_id, metric, period)` tanto el **cupo máximo de tokens activos por usuario** como los **topes mensuales de consumo de IA**, evitando condiciones de carrera entre peticiones simultáneas.

### 2.3 Endpoints de gestión y Django Admin

- **Autenticación interactiva estricta en gestión de tokens:** fijar `authentication_classes` explícito (solo sesión/JWT interactiva) en los ViewSets de creación, rotación, revocación y administración de tokens/webhooks. **Nunca** aceptar tokens API/M2M ni tokens MCP para gestionar credenciales.
- **Django Admin:**
  - Excluir siempre `token_hash` (y cualquier secreto o material criptográfico) del admin.
  - Fijar `has_add_permission = False`, `has_change_permission = False` y `has_delete_permission = False` en modelos *append-only* de auditoría y entregas de webhooks.

---

## 3. OAuth 2.1 + PKCE (`S256`)

Estándar para autorización delegada hacia clientes externos y agentes MCP:

1. **PKCE estricto:** exigir únicamente método `S256` (rechazar `plain`) y validar `code_challenge` con regex Base64URL estricto:
   ```python
   CODE_CHALLENGE_RE = re.compile(r"^[A-Za-z0-9\-_]{43,128}$")
   ```
2. **Coincidencia estricta de `resource` (RFC 8707):** validar que el parámetro `resource` solicitado en `/authorize` y `/token` coincida exactamente con la audiencia/recurso canónico configurado (sin normalizaciones permisivas ni comodines).
3. **`client_id` obligatorio en refresh:** rechazar `grant_type=refresh_token` si falta `client_id` o no coincide con el cliente al que se emitió el token.
4. **Rotación con `family_id` y detección de *replay*:**
   - Encadenar todos los refresh tokens derivados de un mismo grant mediante un `family_id`.
   - Ante cualquier reutilización (*replay*) de un refresh token ya consumido, o al revocar explícitamente un access token asociado, **revocar de inmediato toda la familia** (refresh tokens + access tokens activos).
5. **Tope absoluto de vida:** cuando la política del tenant no permita tokens sin vencimiento (`allow_no_expiration=False`), aplicar un vencimiento absoluto (`absolute_expires_at`) a la familia de tokens que ningún refresh puede extender.
6. **Revalidación de términos:** comprobar en cada rotación/refresh que el usuario mantiene aceptada la versión vigente de términos de uso/integración; si cambió, rechazar la renovación y exigir nuevo consentimiento.
7. **Rate-limit persistido en PostgreSQL:** aplicar limitación compartida entre réplicas en `/register`, `/token` y `/revoke` (sin depender de `LocMemCache`). Incluir siempre un bucket adicional **por tenant** cuando la IP cliente resuelta sea `None`.
8. **Paridad de discovery `.well-known`:** mantener alineados y cubiertos por test automatizado los metadatos expuestos en `/.well-known/oauth-protected-resource` y `/.well-known/oauth-authorization-server` (issuer, recurso, endpoints, `S256`, scopes soportados y métodos de autenticación).

---

## 4. Extracción canónica de IP cliente

Detrás de balanceadores o proxies inversos, **nunca** confiar ciegamente en `X-Forwarded-For` ni tomar el primer o último elemento sin contar saltos confiables:

```python
import ipaddress

def get_client_ip(request, *, proxy_hops: int) -> str | None:
    """Extrae la IP cliente válida según proxy_hops o retorna None si es inválida."""
    if proxy_hops <= 0:
        raw_ip = request.META.get("REMOTE_ADDR", "").strip()
    else:
        forwarded = [
            part.strip()
            for part in request.META.get("HTTP_X_FORWARDED_FOR", "").split(",")
            if part.strip()
        ]
        if len(forwarded) < proxy_hops:
            return None
        raw_ip = forwarded[-proxy_hops]

    try:
        return str(ipaddress.ip_address(raw_ip))
    except ValueError:
        return None
```

- Configurar `PROXY_HOPS` explícitamente por entorno según la topología real (ALB, Nginx, Cloud Run).
- Si la función devuelve `None`, degradar de forma segura (p. ej. rate-limit por tenant en lugar de compartir una clave `"unknown"` global).

---

## 5. Anti-SSRF y anti-DNS Rebinding en Webhooks salientes

Toda entrega HTTP hacia URLs registradas por el cliente debe aplicar las siguientes defensas:

1. **Validación estricta de IP (rechazar no globales y mapeadas IPv4-en-IPv6):**
   ```python
   def is_allowed_webhook_ip(raw_ip: str) -> bool:
       ip = ipaddress.ip_address(raw_ip)
       mapped = getattr(ip, "ipv4_mapped", None)
       if mapped is not None and not mapped.is_global:
           return False
       return ip.is_global
   ```
   - `not ip.is_global` bloquea automáticamente privadas RFC 1918, loopback, link-local/metadata (`169.254.169.254`), multicast, reservadas y **CGNAT (`100.64.0.0/10`)**.
2. **Resolución DNS única + conexión directa a IP validada (anti-DNS Rebinding):**
   - Resolver el hostname **una sola vez**, validar **todas** las IPs devueltas y conectar directamente a la IP validada mediante un adaptador HTTP propio (p. ej. `HTTPAdapter` / pool TLS custom) que preserve la cabecera `Host` original y `server_hostname` (SNI/verificación de certificado TLS).
   - Nunca validar la URL en un paso y luego entregar el hostname crudo a `requests`/`httpx` (abre ventana de *rebinding*).
3. **Lectura acotada de respuesta:** abrir con `stream=True`, deshabilitar redirecciones automáticas (`allow_redirects=False`) y leer como máximo un límite estricto (p. ej. **4 KiB**) para prevenir agotamiento de memoria (OOM) por respuestas maliciosas.
4. **Despacho asíncrono y límites operativos:**
   - Encolar las entregas reales fuera de los hilos HTTP síncronos (p. ej. Cloud Task disparado vía `transaction.on_commit`).
   - Limitar la cantidad máxima de endpoints de webhook activos por tenant.
   - Aplicar rate-limit estricto al endpoint de prueba manual (`test` / `ping`).

---

## 6. Middleware de `Idempotency-Key` y auditoría de intentos `401`

### 6.1 `Idempotency-Key` seguro bajo concurrencia

- **Serialización concurrente:** adquirir `pg_advisory_xact_lock` sobre la clave `(tenant_id, user_or_token_id, idempotency_key)` y persistir un registro inicial en estado `in_progress`; si otra petición `POST` idéntica llega mientras está en curso, responder **`409 Conflict`**.
- **TTL explícito:** filtrar siempre la búsqueda por ventana de vigencia (`expires_at__gt=now`) y limpiar registros expirados con un job periódico.
- **Fingerprint completo:** hashear (SHA-256) el método, **`request.get_full_path()` completo sin truncar** y el hash del cuerpo; si la misma clave se reutiliza con distinta ruta o body, responder error de conflicto/validación.
- **Sin lectura ciega de body:** omitir la lectura/hasheo de `request.body` en `multipart/form-data` y en payloads por encima del límite configurado para no saturar RAM.
- **Cero doble consulta de token:** cuando el middleware y el autenticador DRF necesiten el mismo registro de token, cachearlo en un atributo privado del objeto `request` durante el ciclo de la petición.

### 6.2 Auditoría de intentos `401`

- Al rechazar un token API/MCP/OAuth con `401`, comprobar si su hash coincide con un registro existente del tenant activo (p. ej. token revocado, expirado o sin acceso a ese módulo) y registrar el evento de auditoría *append-only* con IP canónica, ruta y motivo interno, sin registrar nunca el valor en claro ni filtrar detalles al cliente externo.

---

## Checklist de integraciones seguras

- [ ] Feature evaluada en los 4 ejes: MCP solo lectura, catálogo OpenAPI filtrado (etiquetas en español + test de lista blanca), webhook *lazy* vía `on_commit` y feature flag compartido.
- [ ] `rotate` limitado al titular; `*_manage_all` limitado a auditoría/revocación/contención con notificación al titular.
- [ ] Gestión de credenciales protegida con `authentication_classes` interactivo explícito; `token_hash` excluido del admin y `has_delete_permission = False` en tablas *append-only*.
- [ ] `allow_no_expiration = False` por defecto; cupos de tokens y cuotas de IA serializados con `pg_advisory_xact_lock`.
- [ ] OAuth 2.1 valida PKCE `S256` por regex, `resource` (RFC 8707), `client_id` en refresh, `family_id` ante *replay*/revocación, tope absoluto, términos vigentes, rate-limit en PostgreSQL y paridad `.well-known`.
- [ ] IP cliente resuelta con `PROXY_HOPS` + `ipaddress.ip_address(...)`; webhooks validan `ip.is_global` + `ipv4_mapped`, conexión directa a IP con SNI/`Host`, `stream=True` acotado (4 KiB), sin redirecciones y envío asíncrono.
- [ ] `Idempotency-Key` con `pg_advisory_xact_lock`, estado `in_progress` (`409`), TTL, `get_full_path()` completo, exclusión de `multipart`/payloads grandes y auditoría de `401`.
