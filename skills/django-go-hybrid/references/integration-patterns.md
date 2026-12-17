# Patrones de Integración Híbrida Django + Go

> Referencia de [`django-go-hybrid`](../SKILL.md). Detalla los 4 patrones productivos de convivencia sobre la misma infraestructura y base PostgreSQL.

---

## 1. Topología de convivencia recomendada

```text
                    ┌────────────────────────────────────────┐
                    │  Load Balancer (GCP URL Map / Nginx)   │
                    └──────────┬─────────────────┬───────────┘
                               │                 │
             /api/v1/*, /panel/*                 /ws/* (o /api/v1/heavy-read/*)
                               │                 │
                               ▼                 ▼
                  ┌──────────────────┐   ┌──────────────────┐
                  │  Django Service  │   │  Go API / WS     │
                  │  (dueño schema)  │   │  (~25MB, 256MiB) │
                  └────────┬─────────┘   └────────┬─────────┘
                           │                      │
      Cloud Tasks (emails/IA)        Cloud Tasks (I/O externo)
             │                                    │
             ▼                                    ▼
  ┌───────────────────────┐            ┌──────────────────────┐
  │  Django Worker        │            │  Go Worker           │
  │  (dominio + PDF/mail) │            │  (pgxpool acotado)   │
  └──────────┬────────────┘            └──────────┬───────────┘
             │                                    │
             └───────────────┬────────────────────┘
                             ▼
             ┌──────────────────────────────┐
             │  PostgreSQL + PostGIS/vector │ ◄── Go CLI Jobs (ETL/Batch)
             └──────────────────────────────┘
```

---

## 2. Los 4 patrones productivos

### Patrón A — Reverse Proxy / Strangler Fig (URL Map o Nginx)
- El balanceador enruta prefijos concretos a Go sin cambios en el frontend ni en clientes externos.
- **Auth compartida:** Django firma JWT (preferir **ES256** o HS256 compartido vía Secret Manager). Go verifica firma y vigencia en memoria y consulta el estado activo/membresía del usuario en PostgreSQL (con caché corta TTL 30–60 s si aplica).
- **Multi-tenancy compartido:** ambos servicios leen `Host` (`USE_X_FORWARDED_HOST=False`), consultan `customers_domain` y activan el schema del tenant (`SET LOCAL search_path` en Go).

### Patrón B — WebSocket Gateway en Go + PostgreSQL `LISTEN/NOTIFY`
- **En Django (`transaction.on_commit`):**
  ```python
  import json
  from django.db import connection, transaction

  def publish_ws_event(tenant_schema: str, user_id: str, topic: str, payload: dict) -> None:
      message = json.dumps({"tenant": tenant_schema, "user_id": user_id, "topic": topic, "payload": payload})
      def _notify() -> None:
          with connection.cursor() as cursor:
              cursor.execute("SELECT pg_notify('realtime_events', %s)", [message])
      transaction.on_commit(_notify)
  ```
- **En Go (`cmd/ws`):** mantiene **1 conexión `LISTEN`** dedicada (fuera de `pgxpool`) y distribuye el evento por el Hub en memoria hacia todas las conexiones activas del `(tenant, user_id)`.
- **Regla:** mantener el payload `< 7.5 KB`; si la entidad es pesada, enviar solo `{event, entity_id}` para que el cliente refresque vía REST/RTK Query.

### Patrón C — Cloud Tasks dedicadas hacia Go Worker
- Django continúa como orquestador de negocio: llama a `cloudtasks.create_task` apuntando a la URL interna de `worker-go` (misma autenticación OIDC que `worker-django`).
- `worker-go` ejecuta las llamadas HTTP externas (sin tomar conexión DB), procesa el payload y abre `pgxpool` únicamente durante la escritura final.
- Si tras persistir se requiere disparar lógica compleja que aún vive en Django (ej. recálculo de reglas de negocio o envío de correo con plantillas Django), Go invoca un webhook interno firmado hacia Django o inserta en una **tabla Outbox**.

### Patrón D — Cloud Run Jobs ETL en Go compartiendo PostgreSQL
- Los jobs nocturnos o de carga pesada corren como subcomandos de un binario Go (`cmd/cli`), escribiendo mediante `pgx.CopyFrom` + `ON CONFLICT` sobre tablas derivadas o tablas de ingesta.
- **Validación en CI:** antes de mergear migraciones Django que toquen tablas leídas/escritas por Go, correr un paso de CI que vuelque el esquema SQL actualizado de Postgres y ejecute `sqlc vet` / tests de integración Go para detectar columnas renombradas o tipos incompatibles al instante.

---

## 3. Convivencia con `BaseV3`, Señales y Encriptación

- **`UUIDv7` y `id_as_code`:** si Go inserta filas en tablas creadas por `BaseV3`, no reimplementar locks Python. Acordar en migración Django una **secuencia PostgreSQL** compartida para esa tabla (o dejar que Go inserte en tablas staging/derivadas sin `id_as_code`).
- **Campos encriptados (`EncryptedTextField`):** evitar que Go necesite leer secretos encriptados con Fernet de Django; si es indispensable (ej. credenciales de portal en worker Go), replicar la derivación exacta (`PBKDF2`/`SHA256` sobre `SECRET_KEY + SALT_KEY` → Fernet AES-CBC-HMAC) o migrar el campo a un formato neutro (AES-256-GCM con key-ID).
- **Por qué no CGo (`cffi`/`ctypes`):** mezclar el runtime/GC de Go dentro de procesos Python con `fork()` (Gunicorn) provoca bloqueos silenciosos y builds frágiles. Mantener la frontera por red/cola/BD.
