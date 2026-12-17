# API HTTP, OpenAPI 3.1, Autenticación JWT y RBAC

> Referencia de [`go-core`](../SKILL.md). Define los estándares para servidores HTTP con `chi` + `huma/v2`, timeouts, JWT compatible, RBAC por `operation_id`, rate limiting y middlewares de seguridad.

---

## 1. Router y contrato OpenAPI (`chi` + `huma/v2`)

- **Router:** `go-chi/chi/v5` para composición de middlewares, subrouters (`/api/v1/`, `/panel/`, `/internal/worker/`) y rutas estándar.
- **Endpoints REST tipados:** `danielgtaylor/huma/v2` sobre `chi`. Genera automáticamente el esquema OpenAPI 3.1 (`/api/v1/schema/`) y documentación interactiva (habilitar Swagger/Docs solo cuando `DEBUG=True` o `APP_ENV=development`, igual que en Django).
- **DTOs explícitos y validación declarativa:** usar structs de entrada/salida separados de los structs de persistencia (`sqlc`), aprovechando tags `validate`/`minLength`/`maxLength`/`enum` de Huma y validación de negocio en la capa de servicio.
- **Paginación uniforme:** soportar `page` + `page_size` (con techo duro `MAX_PAGE_SIZE`, ej. 100) o cursor (`keyset pagination`) para listados extensos, evitando `COUNT(*)` costosos cuando el frontend acepte paginación aproximada o por cursor.

---

## 2. Configuración segura de `http.Server`

Nunca usar `http.ListenAndServe(addr, router)` directamente (no define timeouts y deja expuesto el servidor a *slowloris*). Usar siempre:

```go
srv := &http.Server{
	Addr:              ":" + cfg.Port,
	Handler:           router,
	ReadHeaderTimeout: 5 * time.Second,
	ReadTimeout:       30 * time.Second,
	WriteTimeout:      120 * time.Second, // Ajustar según timeout de Cloud Run
	IdleTimeout:       120 * time.Second,
	MaxHeaderBytes:    1 << 20,           // 1 MiB
}
```

- **Endpoints con streaming o descargas largas:** desactivar/extender deadline puntualmente con `http.NewResponseController(w).SetWriteDeadline(...)` en lugar de subir `WriteTimeout` global a valores extremos.

---

## 3. Autenticación JWT y compatibilidad cross-stack

Para servicios nuevos 100 % Go o servicios híbridos que conviven con Django (`simplejwt`):

- Librería estándar: `github.com/golang-jwt/jwt/v5`.
- Soportar **HS256** o **ES256** (llave pública ECDSA para verificación sin compartir clave privada de firma en microservicios lectores).
- **Validación estricta de claims:** verificar `exp`, `nbf`, `alg` explícito (`jwt.WithValidMethods([]string{"ES256"})`), y reclamos propios (`user_id`, `token_type == "access"`, rechazo de tokens temporales de soporte cuando el endpoint no los permita).
- **Validar en cada request** (o caché corta con invalidación) que el usuario sigue activo y pertenece al tenant del `Host` actual (nunca confiar solo en el token sin validar pertenencia multi-tenant).
- **Tokens opacos / descargas de un solo uso:** firmar con HMAC-SHA256 o persistir hash SHA-256 con expiración corta (`5–15 min`), evitando poner el JWT largo en query strings cuando pueda evitarse.

---

## 4. Autorización RBAC por `operation_id`

- Principio **deny-by-default**: toda ruta bajo `/api/v1/` exige autenticación y permiso explícito salvo rutas marcadas como públicas (`login`, `healthz`, webhooks firmados).
- Cada operación declara un `OperationID` estable en `kebab-case` o `snake_case` (alineado con `operation_id` del frontend si existe contrato compartido).
- El middleware de autorización consulta los permisos del rol del usuario (cargados desde BD o caché TTL corta en memoria invalidable) antes de invocar el servicio.
- **Scoping de fila (row-level):** el permiso de endpoint nunca reemplaza al filtro de propiedad/rol en SQL (`WHERE tenant_id = ...` / `WHERE owner_id = ...`).

---

## 5. Middlewares esenciales y orden

Orden recomendado de afuera hacia adentro en `chi`:

1. **Gzip/Compresión:** comprimir respuestas JSON/texto `>= 1 KB` (o desactivar vía env var si el balanceador/CDN ya comprime, ej. `GZIP_RESPONSES=False`).
2. **RealIP / Proxy hops:** extraer IP real desde `X-Forwarded-For` contando `PROXY_HOPS` desde el final (evita spoofing de cabecera para rate limiting y auditoría).
3. **RequestID + Access Log (`slog`):** inyectar `X-Request-Id` y registrar método, ruta, status, latencia y `user_id` (sin payloads ni tokens).
4. **Recoverer:** capturar `panic` inesperado, registrar traza en `slog.ErrorContext` / captura de errores y responder `500` RFC 9457 limpio.
5. **CORS:** lista explícita de orígenes/regex permitidos y cabeceras autorizadas (`Authorization`, `Content-Type`, cabeceras personalizadas).
6. **Security Headers & CSP:** `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, y `Content-Security-Policy` con `nonce` aleatorio por request en rutas HTML/panel.
7. **Rate Limiting:** `golang.org/x/time/rate` por IP/usuario en rutas sensibles (`login`, `signup`, ingesta de errores), recordando que en Cloud Run multi-instancia sin Redis los contadores en memoria son por réplica; cuotas críticas (ej. tokens IA por usuario) deben vivir en PostgreSQL.
