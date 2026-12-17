# WebSockets y Tiempo Real (`coder/websocket` + `LISTEN/NOTIFY`)

> Referencia de [`go-backend-patterns`](../SKILL.md). Define la arquitectura de un gateway WebSocket en Go sin dependencia obligatoria de Redis usando PostgreSQL `LISTEN/NOTIFY`.

---

## 1. Librería y diseño del Gateway (`cmd/ws`)

- Usar `github.com/coder/websocket` (soporte nativo de `context.Context`, backpressure, cierre limpio RFC 6455 y cero dependencias externas pesadas).
- Separar el gateway en su propio servicio (`cmd/ws/main.go`) detrás del balanceador (`/ws/*`), independiente de la API REST para evitar que conexiones largas saturen la concurrencia HTTP síncrona.

---

## 2. Handshake, Autenticación JWT y Multi-Tenancy

Al recibir la petición HTTP de upgrade:

1. Resolver el tenant desde el header `Host` (rechazar `404` si no existe).
2. Extraer el JWT desde `Authorization: Bearer <token>` o query param (`?token=...`, solo cuando el navegador cliente no permita headers en `WebSocket`).
3. Validar firma JWT (`HS256`/`ES256`), expiración, usuario activo, tenant activo y pertenencia `user ↔ tenant`.
4. **Regla de seguridad para acceso de soporte:** rechazar tokens marcados con claim de sesión de soporte temporal (`support_access`) si el socket empuja tokens frescos o datos personales de sesión.
5. Aceptar el upgrade (`websocket.Accept`) validando `OriginPatterns` explícitos (nunca `InsecureSkipVerify: true` en producción).

---

## 3. Hub en memoria y ciclo de vida de cada conexión

- Organizar clientes en un `Hub` concurrente protegido por `sync.RWMutex` o sharded maps indexados por:
  - `tenantSchema` (broadcast a todo un cliente),
  - `(tenantSchema, userID)` (notificaciones privadas de usuario),
  - `roomID` (ej. sala de ejecución/chat específico).
- **Lector y escritor separados por conexión:**
  - Un goroutine lee mensajes/pongs con `conn.Read(ctx)` y un timeout de inactividad; otro goroutine consume de un **canal acotado** (`chan []byte`, ej. buffer de 32–64 mensajes) para escribir con `writeTimeout` (5–10 s).
  - **Protección contra clientes lentos:** si el buffer del cliente se llena, descartar/cerrar esa conexión lenta en lugar de bloquear al resto del Hub.
  - Enviar `Ping` periódico (ej. cada `30–45 s`) para detectar conexiones muertas detrás de proxies/balanceadores y respetar el límite máximo de sesión si el balanceador corta a N segundos.

---

## 4. Broadcast multi-réplica sin Redis (`LISTEN/NOTIFY`)

Cuando el backend corre en múltiples instancias (Cloud Run con `max-instances > 1`) sin Redis/Memorystore:

1. **Publicación (desde Django o desde servicios Go):**
   Al confirmar una transacción (`transaction.on_commit()` en Django o después de `tx.Commit()` en Go), emitir un evento liviano:
   ```sql
   SELECT pg_notify('realtime_events', '{"tenant":"acme","user_id":"...","topic":"notification","payload":{...}}');
   ```
   *(Recordar que el límite de payload de `pg_notify` en PostgreSQL es `8000 bytes`: enviar eventos compactos o IDs de entidad para que el cliente haga fetch REST si el objeto es grande.)*
2. **Suscripción en `cmd/ws`:**
   - Abrir **1 única conexión dedicada** por instancia Go (`pgx.Connect`, **fuera de `pgxpool`** para que no quede retenida ni sujeta a reciclaje de pool).
   - Ejecutar `LISTEN realtime_events` y esperar notificaciones en un loop con `conn.WaitForNotification(ctx)`.
   - Implementar reconexión automática con backoff exponencial si Postgres reinicia o corta la conexión idle, manteniendo `keepalive` TCP.
3. **Adaptador opcional Redis Pub/Sub:** definir una interfaz pequeña `EventBus` para que, si en el futuro se habilita Redis/Memorystore por volumen masivo (`>10k` eventos/s), el cambio de backend sea transparente.
