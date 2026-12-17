# Captura Centralizada de Errores Multi-Cliente

Patrón para centralizar errores técnicos de backend (Django/workers/jobs y servicios Go), frontend web (SPA) y
clientes auxiliares (extensión de navegador/móvil) dentro del mismo módulo interno de alertas
operativas (`ops_alerts`), sin bloquear al usuario ni perder eventos en transacciones revertidas.

---

## 1. Arquitectura de un solo embudo

```text
Backend Django (API, panel, jobs)   Backend Go (HTTP/WS/worker)       Frontend / Extensión
got_request_exception + log ERROR    recover() + Reporter (canal 64)   error / unhandledrejection / 5xx
 │ huella + tope 1/min por instancia  │ huella + 1/min + HMAC + OIDC    │ JWT / X-Error-Report-Token
 │ evento saneado EN MEMORIA          │                                  ▼
 ▼                                    │                     POST /api/v1/ops-alerts/client-errors/
 Cola asíncrona (Cloud Tasks) ◄───────┘ (o HTTP POST firmado directo al worker en dev/Proxmox)
 ▼
Worker view firmado HMAC (`ops_alerts/error-events/record/`, idempotente por `event_id`)
 ▼
report_event ─► OperationalAlert (incidente) + AlertEvent (ocurrencia) ─► correo / resumen / panel
```

### Regla crítica: nunca escribir en BD dentro del request que falla

Con `ATOMIC_REQUESTS=True`, cualquier escritura a BD dentro de una petición que termina en excepción
se pierde con el rollback, y cualquier hook `transaction.on_commit(...)` se descarta.
- El capturador construye y sanea el evento **en memoria** sin tocar la BD.
- Despacha directo a la cola asíncrona (p. ej. Cloud Tasks) con **timeout corto** (~500 ms), sin
  reintentos automáticos en el productor, y absorbiendo cualquier error de envío (dejando una línea
  JSON de respaldo en el log estructurado).
- **Latencia de la cola:** ubicar la cola en la región más cercana al cómputo y medir p50/p95 real
  en producción antes de habilitarla.
- En procesos efímeros con CPU desasignada al terminar el request (ej. Cloud Run `--min-instances=0`),
  evitar hilos en background que puedan congelarse tras enviar la respuesta.

---

## 2. Captura en backend Django

- **Enganches:** conectar `got_request_exception` y un handler de logging `ERROR` en `AppConfig.ready()`
  controlados por kill-switch (`OPS_ERROR_CAPTURE_ENABLED`, apagado por defecto en despliegues
  iniciales).
- **Trampa de `logging.lastResort`:** instalar un handler en el logger raíz desactiva el comportamiento
  por defecto de `logging.lastResort`. Implementar un `LastResortFallbackHandler` que emita a stderr
  solo cuando ningún otro handler de la cadena procesó el registro, evitando duplicar logs o inundar
  producción con 404s. Ningún handler debe lanzar excepciones (`handleError`).
- **Exclusiones obligatorias:**
  - Nunca capturar errores que no son fallos técnicos propios (`Http404`, `PermissionDenied`,
    `SuspiciousOperation`, `DisallowedHost`, `BadRequest`, `CancelledError`, `ConnectionResetError`,
    `BrokenPipeError`).
  - Guarda de reentrancia (evitar bucles infinitos) y exclusión de loggers propios (`ops_alerts`,
    `django.security`, `django.server`).
  - **Nunca evaluar un usuario `SimpleLazyObject` no cargado:** consultar la BD dentro de una
    transacción abortada lanzaría `TransactionManagementError`. Leer el usuario solo si ya está en
    memoria.
- **Tope por huella e instancia (`claim()`):** antes de armar/sanear trazas pesadas, verificar en
  memoria un límite de **1 envío por minuto por huella e instancia**; las repeticiones solo
  incrementan un contador (~130 µs) que viaja en el siguiente envío.

---

## 3. Endpoint de ingesta para clientes externos

`POST /api/v1/ops-alerts/client-errors/` recibe `{"events": [...]}` (1–10 eventos autenticados; 1–5
anónimos) y responde **202 sin cuerpo** (encola el lote en una sola tarea).

| Modo | Credencial | Comportamiento | Gravedad máx. |
|---|---|---|---|
| **SPA con sesión** | `Authorization: Bearer <JWT>` | Un JWT vencido o inválido **degrada a anónimo** (nunca 401: no perder el error por sesión expirada). Un JWT de otro tenant también degrada a anónimo | Según regla |
| **Extensión / cliente auxiliar** | Header dedicado (`X-Error-Report-Token`, firmado, ~6 h, atado a usuario + tenant, emitido vía endpoint `/token/`) | Identifica al usuario sin exponer sesión completa | Según regla |
| **Anónimo** (pre-login) | Ninguna; valida `Origin` contra CORS permitidos (controlable con `OPS_ERROR_INGEST_ALLOW_ANON`) | `anonymous=true` | **Media** (nunca escala) |

**Reglas de seguridad del endpoint:**
1. **El servidor fija la autoridad:** usuario, tenant (`Host`), entorno y huella los calcula el
   servidor; todo valor enviado por el cliente para esos campos se ignora. Validar reloj del cliente
   (fuera de `[ahora - 24 h, ahora + 5 min]` usar hora del servidor).
2. **Pre-chequeo de tamaño:** verificar `Content-Length` antes de leer el cuerpo (<= 32 KB
   autenticado, <= 16 KB anónimo; rechazar cuerpos sin `Content-Length` con **413**).
3. **Throttles dedicados e independientes:** reemplazar `throttle_classes` globales por throttles
   propios (p. ej. 60/min por usuario, 10/min por IP) para que un navegador en bucle nunca agote la
   cuota normal de la API del usuario.
4. **IP real detrás de proxies:** nunca confiar en la primera entrada de `X-Forwarded-For` (la
   controla el cliente). Extraer la IP a `OPS_ERROR_PROXY_HOPS` posiciones desde el **final** de la
   cabecera, verificado contra logs reales de producción. No persistir la IP, usarla solo como clave
   de throttle.
5. **Tolerancia a payloads hostiles:** eventos malformados (`kind` inválido, números infinitos, tipos
   erróneos) se limpian o descartan individualmente sin generar un 500 que dispare una alerta Alta.
6. **Sin permiso de rol:** no usar `HasRolePermission` (cualquier usuario puede reportar un fallo).

---

## 3.bis Captura desde servicios satélite en Go (`Backend Go`)

Cuando la plataforma opera servicios Go satélite (gateway WebSocket, workers o APIs), sus panics y fallos internos graves ingresan al **mismo embudo** bajo `origin = "Backend Go"` (slug `go`, gravedad inicial **Alta** y escalada por volumen igual que `Backend Django`), evitando crear tablas o paneles paralelos:

- **Transporte sin dependencias circulares:** Go no escribe directo en `OperationalAlert`/`AlertEvent` ni pasa por el endpoint de navegador. Construye el sobre en memoria (`internal/platform/opsalerts/`), aplica sanitización defensiva, deduce huella sin número de línea (`backend_fingerprint`), deduplica `1/min` en memoria, imprime respaldo JSON `ops_alerts_event` en `slog` y envía `POST` asíncrono con timeout corto (`<= 2 s`) directo al worker endpoint firmado (`ops_alerts/error-events/record/`).
- **Autenticación y firma HMAC:**
  - En Cloud Run (worker privado `--no-allow-unauthenticated`), el transporte Go solicita un token OIDC al Metadata Server (`audience` = URL base del worker) con caché corta.
  - La firma del lote replica exactamente `django.utils.crypto.salted_hmac("ops_alerts.error_events", f"{issued_at}:{canonical_json}", secret=SECRET_KEY)` usando JSON canónico (`sort_keys=True`, separadores `(",", ":")` y `ensure_ascii=True` con escape `\uXXXX` para caracteres no-ASCII).
- **Kill-switch compartido:** respeta `OPS_ERROR_CAPTURE_ENABLED` vía Secret Manager sin desplegar código.

---

## 4. Worker firmado con HMAC, modelo de datos y concurrencia

### Seguridad del worker (`ops_alerts/error-events/record/`)

- El productor firma el lote con **HMAC (`SECRET_KEY`)** cubriendo el payload completo **y**
  `issued_at`.
- El worker valida firma y vigencia máxima (p. ej. 6 horas: impide reenviar un lote capturado para
  resucitar datos ya purgados); responde `403` si falla.
- **Idempotencia:** la clave primaria de `AlertEvent` es el `event_id` del emisor. Un reintento de
  la cola no duplica ocurrencias.
- Responder `200` salvo cuerpo inválido (un fallo interno del worker nunca debe provocar reintentos
  infinitos).

### Modelo de datos (`public`, sin tenant obligatorio)

- **`OperationalAlert` (incidente):** agrupado por clave `err:<origen>[:anon]:<huella>`. Orígenes soportados: `Backend Django` (`backend`), `Backend Go` (`go`), `Front React` (`front`) y `Extensión Plasmo` (`extension`). Registra
  `origin`, `tenant_schema`/`tenant_name`, `exception_type`, `release`, `environment`,
  `users_affected`, `tenants_affected`, estado (`Abierta`, `Reconocida`, `Resuelta`, `Ignorada` —
  esta última sigue contando pero nunca notifica ni se reabre).
  - **Propiedad inmutable del primer tenant:** el último evento no reetiqueta `tenant_schema`/`tenant_name`
    (evita secuestrar incidentes ajenos); otros tenants incrementan `tenants_affected`.
  - Actualizar ocurrencias mediante `UPDATE` directo (evitar `full_clean` por evento).
- **`AlertEvent` (ocurrencia):** modelo plano `models.Model` (append-only, purga física, sin
  `BaseV3`/`simple_history`). Conservar la **primera** y las **últimas ~25** ocurrencias por
  incidente; el resto solo suma al contador.
- **Concurrencia al crear incidentes nuevos:** `select_for_update` no bloquea filas inexistentes.
  Usar un `pg_advisory_xact_lock` sobre el hash de la clave de deduplicación únicamente cuando el
  incidente abierto no existe todavía, y volver a buscar antes de insertar.

### Huella (fingerprint)

Calculada **siempre en el servidor**:
- **Backend:** tipo de excepción + últimos 3 frames propios (`archivo:función`, **sin número de
  línea**) + mensaje normalizado (sin UUIDs, IDs numéricos ni literales).
- **Frontend/cliente:** nombre + mensaje normalizado + ruta parametrizada (sin query ni fragmento);
  en errores HTTP, método + endpoint normalizado + status.

---

## 5. Sanitización server-side (defensa en profundidad)

El servidor **nunca** confía en la sanitización del cliente; todo evento (interno o externo) atraviesa
el sanitizador del servidor:

- **Redacción por clave (`[Filtrado]`):**
  - Coincidencia por subcadena: `password`, `token`, `authorization`, `cookie`, `secret`, `jwt`,
    `refresh`, `csrf`, `session`, `signature`, `clave`, `contraseña`, `pwd`.
  - Coincidencia por palabra completa (evita falsos positivos como `shipping`): `pin`, `rut`, `dni`,
    `key`, `auth`, `card`, `access`, `otp`, `sig`, `pass`.
- **Redacción por valor en texto libre:** JWTs, `Bearer`/`Basic`, `clave=valor` (incluyendo
  URL-encoded `%3D` y JSON escapado), cabeceras completas `Cookie:`/`Set-Cookie:`/`Authorization:`,
  credenciales embebidas en URLs, claves privadas, tarjetas (validadas con Luhn), identificadores
  nacionales, cadenas hex/opacas largas y correos enmascarados (`m***@dominio.com`).
- **Mensajes de BD:** enmascarar `Failing row contains (...)` y `Key (col)=(...)` de `IntegrityError`.
- **URLs, cabeceras y cuerpo:** parametrizar IDs en paths (`:id`), aplicar **lista blanca** en query
  params (`page`, `ordering`, `status`…) y cabeceras HTTP (nunca `Authorization`/`Cookie`), eliminar
  fragmentos y **nunca leer `request.POST`/body** ni guardar variables locales de frames.
- **Caracteres de control:** eliminar `NUL` (`\x00`), controles C0/C1, direccionales bidi y sustitutos
  Unicode en claves y valores (PostgreSQL rechaza `NUL` en `text`/`jsonb` y perdería el evento).
- **Prevención de ReDoS:** toda regex usa cuantificadores estrictamente acotados; validar en tests
  con entradas hostiles (ej. 16–32 KB repetitivos en < 100 ms) y corpus de «canarios» secretos que
  jamás pueden aparecer en el evento resultante.
- **Topes estructurales:** mensaje <= 2 KB, stacktrace <= 16 KB (conservando el final), breadcrumb
  <= 200 chars, máx. 30 breadcrumbs, 20 logs, profundidad 4, 50 claves por dict.

---

## 6. Gravedad, escalada y presupuestos de incidentes

| Evento | Gravedad inicial | Notificación |
|---|---|---|
| 5xx backend, error de job/command, log `ERROR` | **Alta** | Inmediata al abrir o escalar |
| Crash de render del frontend (`render_error`) | **Alta** | Inmediata al abrir o escalar |
| Errores sueltos del frontend/extensión o cualquier evento **anónimo** | **Media** | Resumen diario |
| **Regresión** (misma huella tras estado `Resuelta`) | Nuevo incidente, mínimo **Alta** | Inmediata |
| **Pico:** >= 5 usuarios distintos en 10 min (cualquier origen autenticado) **o** >= 20 ocurrencias generadas por el backend | Escala a **Crítica** (1 vez) | Inmediata |

- **Anti-abuso en picos:** el volumen de un cliente externo (SPA/extensión) nunca dispara escalada
  por volumen (una cuenta podría repetir 20 veces una huella); un incidente **anónimo** nunca escala
  por pico.
- **Presupuestos por hora (`_over_budget`):** aplicar tres límites independientes:
  1. Incidentes nuevos por hora y origen (`OPS_ERROR_NEW_ALERTS_PER_HOUR`).
  2. Cupo separado para anónimos (evita que un script externo agote el presupuesto autenticado).
  3. Cupo por usuario y hora (`OPS_ERROR_NEW_ALERTS_PER_USER_PER_HOUR`, respaldado por índice
     `(user_id, received_at)`).
  Al exceder un tope, dejar de crear incidentes individuales y acumular en una única alerta
  `error-flood` por origen y hora.

---

## 7. Retención, privacidad y operación

Mantener un comando idempotente en lotes (ej. `purge_ops_alerts`, lotes de 1000 filas, con
`--dry-run`, rechazando días `< 1`) ejecutado diariamente por scheduler:

| Dato | Retención recomendada | Motivo |
|---|---|---|
| `AlertEvent` (ocurrencias, trazas, breadcrumbs, correo usuario) | **30 días** | Minimiza exposición de datos personales |
| Copias de correos de alerta en el módulo de notificaciones | **30 días** | Evita que el historial de correos retenga alertas para siempre |
| `OperationalAlert` `Resuelta` / `Ignorada` | **180 días** desde última actividad | Histórico operativo acotado |
| `OperationalAlert` de errores capturados sin actividad | **180 días** sin importar estado | Evita acumulación infinita de incidentes huérfanos o fabricados |
| `OperationalAlert` abierta/reconocida de procesos de negocio | No se purga | Trabajo operativo activo |

- Incluir soporte `--tenant <schema>` para borrar ocurrencias/correos y anonimizar incidentes
  (cliente, título, mensaje, excepción, versión, contexto) ante baja de cliente o solicitud de
  eliminación de datos.
- **Apagado inmediato:** `OPS_ERROR_CAPTURE_ENABLED=False` desactiva captura, ingesta y worker sin
  desplegar código ni revertir migraciones.
