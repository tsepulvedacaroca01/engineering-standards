# Servicios — Arquitectura, Transacciones, Concurrencia y Trazabilidad

Los servicios encapsulan lógica de negocio que coordina múltiples modelos, integra APIs externas, itera tenants u orquesta flujos multi-paso donde un fallo parcial dejaría datos inconsistentes.

## 1. Cuándo usar un servicio

| Señal | Dónde va |
|---|---|
| Validaciones de negocio, constraints, `queryable_property`, lookups simples del mismo modelo | Modelo |
| Coordinación entre modelos de distintas apps | Servicio (`<app>/services/`) |
| Llamadas a APIs externas (IA, pasarelas de pago, ERP, scrapers) | Servicio |
| Flujo multi-paso que exige atomicidad o rollback coordinado | Servicio |
| Iteración de tenants (`tenant_context` / `schema_context`) | Servicio o función |
| Heurísticas puras sin ORM ni red (chunking, normalización, parsers) | `utils/<entidad>/` (importadas por el servicio) |
| Thin dispatch hacia Cloud Tasks (`dispatch_*`) | Método del modelo o señal (delega al servicio o worker) |

### Estructura de archivos

```text
<app>/
  services/
    __init__.py                  # re-exports públicos
    <entidad>.py                 # servicio principal
    <entidad>_<aspecto>.py       # dividir cuando una entidad coordina subflujos independientes
```

---

## 2. Patrones: Clase (stateful) vs Función (stateless)

| Forma | Naming | Cuándo usar |
|---|---|---|
| **Clase — Variante A (Flow)** | `XService` con método público único (`run`, `execute`, `process`) | Una sola operación compleja que recibe configuración o queryset en `__init__`. |
| **Clase — Variante B (Namespace)** | `XService` con varios métodos públicos (`create` + `update`, `start` + `finish`) | Operaciones relacionadas sobre la misma entidad que comparten estado o helpers privados (`_...`). |
| **Función stateless** | `run_<verbo>_<entidad>` o `<verbo>_<entidad>` | Operación sin estado compartido entre llamadas. |

### Variante A — Flow + Resultado estructurado (`@dataclass`)

```python
from dataclasses import dataclass, field
from typing import Any

from django.db import transaction


@dataclass
class SyncOrdersResult:
    total: int = 0
    processed: int = 0
    errors: list[dict[str, Any]] = field(default_factory=list)

    def to_dict(self) -> dict[str, Any]:
        return {
            "total": self.total,
            "processed": self.processed,
            "errors": self.errors,
        }


class OrderSyncService:
    """Orquesta la sincronización y validación de órdenes pendientes."""

    def __init__(self, order_queryset=None, threshold: float = 0.30) -> None:
        self._order_queryset = order_queryset
        self._threshold = threshold

    @transaction.atomic
    def run(self) -> SyncOrdersResult:
        from orders.models import Order

        qs = self._order_queryset if self._order_queryset is not None else Order.objects.active()
        result = SyncOrdersResult()

        for order in qs.select_related("customer"):
            self._process_order(order, result)

        return result

    def _process_order(self, order, result: SyncOrdersResult) -> None:
        ...
```

### Variante B — Namespace

```python
from django.db import transaction


class DocumentUploadService:
    """Agrupa creación y reemplazo de archivos reutilizando la inferencia de metadatos."""

    def __init__(self, user, file_obj) -> None:
        self.user = user
        self.file_obj = file_obj

    def _infer_file_name(self, file_name: str = "") -> str:
        return file_name or self.file_obj.name

    @transaction.atomic
    def create(self, file_name: str = ""):
        from documents.models import DocumentFile

        obj = DocumentFile(
            file=self.file_obj,
            file_name=self._infer_file_name(file_name),
            uploaded_by=self.user,
        )
        obj.full_clean()
        obj.save()

        return obj

    @transaction.atomic
    def update(self, instance, file_name: str = ""):
        instance.file = self.file_obj
        instance.file_name = self._infer_file_name(file_name)
        instance.full_clean()
        instance.save()

        return instance
```

### Reglas comunes obligatorias

- **`__init__` liviano:** solo almacena parámetros y carga configuración mínima.
- **Helpers internos con prefijo `_`:** si un helper puro se comparte entre ≥ 2 servicios de la app, extraerlo sin `_` a `<app>/utils/services/<modulo>.py`.
- **Siempre `obj.full_clean()` antes de `obj.save()`** al crear o actualizar modelos dentro de un servicio (nunca solo `save()`).
- **Retorno explícito y tipado:** retornar la instancia, una tupla pequeña o un `@dataclass` cuando haya múltiples valores. **Nunca** retornar dicts crudos ni `None` silencioso en un método público con efectos.
- **Imports de modelos de otras apps siempre diferidos** (dentro del método o función) para evitar imports circulares. Los de la misma app pueden ir a nivel de módulo si no hay ciclo.
- **Contadores acumulados:** al agregar un campo nuevo a un `@dataclass` de resultado que se agrega por lotes, sumarlo en todos los acumuladores parciales y cubrirlo con test.

---

## 3. Transacciones y `transaction.on_commit`

Los proyectos usan `ATOMIC_REQUESTS = True`: cada request HTTP corre dentro de una transacción. En ese contexto, `@transaction.atomic` crea un **savepoint**; en contextos no-HTTP (management commands, workers, tests), abre una transacción completa.

### Cuándo usar `@transaction.atomic`

1. **Usar** si el método realiza **múltiples writes** y puede invocarse fuera de HTTP (commands, workers, señales).
2. **Usar** si el caller HTTP necesita capturar un error del servicio sin revertir el resto del request (savepoint explícito).
3. **Omitir** si el servicio solo corre dentro de vistas HTTP y hace un único write atómico.

### `transaction.on_commit` obligatorio para tareas asíncronas

Toda llamada a `dispatch_or_run` o `trigger_cloud_task` dentro de una transacción debe envolverse en `transaction.on_commit(...)` para que el worker (que llega en otro proceso) nunca intente leer filas aún no confirmadas:

```python
@transaction.atomic
def create_payment(self, ...):
    payment = Payment(...)
    payment.full_clean()
    payment.save()

    transaction.on_commit(
        lambda: dispatch_or_run(
            queue_name="payment-charge",
            target_url=f"{settings.BASE_URL}/payments/worker/charge/",
            payload={"payment_id": str(payment.pk)},
            label=f"Payment.charge(pk={payment.pk})",
        )
    )

    return payment
```

---

## 4. Concurrencia externa (`ThreadPoolExecutor`) — nunca ORM en hilos

Para paralelizar llamadas bloqueantes a APIs externas independientes, `ThreadPoolExecutor` es válido **si y solo si cada worker ejecuta únicamente red/CPU pura, sin tocar el ORM**.

Con `ATOMIC_REQUESTS = True` (y en tests con `@pytest.mark.django_db`), las filas creadas en la transacción abierta del hilo llamador son invisibles para la conexión separada de un hilo worker (`DoesNotExist` o violaciones de FK intermitentes).

**Patrón obligatorio:**
1. Resolver todo el acceso al ORM (configuración, IDs, registros padre) en el hilo principal **antes** del pool.
2. Enviar a los workers únicamente la llamada externa pura con datos ya materializados en memoria.
3. Persistir resultados y auditoría de vuelta en el hilo principal cuando termina el pool.

---

## 5. Patrones recurrentes de negocio

### Ingesta idempotente desde clientes externos

Cuando un cliente externo (extensión, webhook, sincronizador) puede reenviar los mismos datos repetidamente:
- **Buscar por clave natural** (no `create()` ciego) para crear o actualizar; reemplazar hijos en bloque pasando siempre una **lista** a `bulk_create()` (en Django 6 un generador no inserta nada en silencio).
- **Huella de contenido (SHA-256):** guardar el hash del payload normalizado en el JSON de la entidad; si llega idéntico, responder `unchanged` y **no escribir** (evita mover `updated_at`, señales, embeddings y alertas en vano). Deduplicar adjuntos por SHA-256 y por clave declarada previamente.
- **Seguridad en archivos subidos:** validar tamaño, tipo real (magic bytes), antivirus y saneamiento de nombre conservando la extensión al truncar nombres largos.
- **Conteo del servidor:** el resultado reportado al usuario sale de lo que contó el servidor (`IngestResult`), nunca de lo que informó el cliente.

### Dos fuentes para la misma entidad (propiedad por origen)

Cuando dos orígenes distintos escriben la misma entidad con claves incompatibles (ej. API en tiempo real vs archivo mensual):
- Cada origen marca sus filas con una constante compartida; el **modelo** responde qué fuente ya aportó datos (`has_items_from_api()` / `has_items_from_csv()`).
- Guardas **simétricas**: gana la primera fuente que aporta detalle real; la segunda actualiza campos del padre pero omite las hijas y contabiliza lo omitido en el `Result`.

### Avisos dependientes del tiempo sin repetición (marca de período)

Para alertas tipo «lleva N días sin actividad»:
- Definir el inicio del período en el modelo/QuerySet (último evento exitoso o `created_at`) para que un registro recién creado no dispare aviso.
- Persistir en la entidad el inicio ya notificado (`inactivity_notified_since`) y notificar solo cuando el inicio actual difiere.
- Escribir la marca **solo si el aviso llegó a algún destinatario**, usando `QuerySet.update()` (sin señales, sin fila de `simple_history`, sin mover `updated_at`).

### Reporte estructurado de errores externos y vistas previas sin mutar BD

Cuando una operación dispara una API tributaria o de terceros propensa a rechazos por esquema o timeouts:
- **Parser estructurado (`ErrorReport` dataclass):** normalizar el cuerpo HTTP (JSON propio, dict `ModelState` ASP.NET, HTML o texto plano) y las excepciones de red (`ConnectTimeout` vs `ReadTimeout` vs `ConnectionError`) en un objeto uniforme `{title, summary, details, hint, status_code, raw_excerpt, retry_safe}`. Marcar `retry_safe=False` en `ReadTimeout` para advertir al usuario que consulte antes de reenviar (el servidor remoto pudo haber emitido el documento aunque la respuesta expirara).
- **Precedencia de hints contextuales:** evaluar reglas específicas (p. ej. validación de dirección/despacho) antes de tokens generales (`rut`/`auxiliar`/`cliente`) cuando un mismo mensaje contiene ambos términos.
- **Previsualización con homólogo de prueba en transacción revertida:** si el usuario necesita probar el envío antes de emitir un documento oficial, construir el payload con el tipo de documento de prueba explícitamente forzado (`force_test=True`) dentro de un `transaction.savepoint()`, ejecutar `transaction.savepoint_rollback(sid)` **antes** de invocar el cliente HTTP externo y nunca persistir el registro definitivo — garantizando BD, stock y reservas intactas ante éxito o error.

---

## 6. Trazabilidad con OpenTelemetry (`@trace_step`)

Cuando el proyecto inicializa OpenTelemetry en producción (`GOOGLE_ENABLE_SERVICES=True`), Django y psycopg2 ya generan spans automáticos por request y por query SQL. `@trace_step` (`main/utils/google_cloud/tracing.py`) agrega spans intermedios de dominio y actúa como **no-op seguro** en desarrollo y tests:

```python
from main.utils.google_cloud.tracing import trace_step


@trace_step(category="orders")
class OrderFulfillmentService:
    def run(self):  # span automático: "OrderFulfillmentService.run"
        self._reserve_stock()  # prefijo _: sin span individual
        ...
```

- En funciones individuales: `@trace_step(name="finalize_order", category="orders")`.
- Usar `category` por dominio (`"orders"`, `"billing"`, `"inventory"`), no por servicio.
- Aplicar solo en flujos multi-paso con costo medible; omitir en servicios de un único write.

---

## 7. Performance en servicios (N+1 y llamadas externas)

A diferencia de los ViewSets, aquí no existe `AutoEagerLoadingMixin`. Antes de dar un servicio por optimizado:
1. Revisar loops sobre colecciones en busca de accesos a FKs sin `select_related`/`prefetch_related`, queries por iteración (reemplazar con `in_bulk()` / dict previo), `save()` por iteración (reemplazar con `bulk_update`/`bulk_create`), `@property` ocultas o llamadas HTTP 1-a-1.
2. Si el queryset entra por parámetro (`order_queryset=None`), documentar en el docstring qué `select_related`/`prefetch_related` debe traer el caller; si el servicio arma su default, optimizarlo ahí.
3. Medir con `CaptureQueriesContext` (y `mock.call_count` para APIs externas) comparando **1 elemento vs N elementos (10)** y dejar el test de regresión ejecutado contra Postgres real.

## 8. Procesos IA por lotes y autoaprendizaje versionado

1. **Presupuesto global de llamadas IA en orquestadores multi-regla:** cuando un job evalúa múltiples configuraciones (`RuleConfig`) en la misma corrida, pasar un `remaining_ai_calls` compartido y decrementarlo tras cada línea. Verificar el tope **antes** de incrementar contadores (`total_evaluated`) o crear ítems de historial, para evitar filas falsas sin evaluación real. Persistir `total_ai_calls`, `total_input_tokens`, `total_output_tokens`, `total_tokens` y `started_at` (velocidad promedio).
2. **Re-evaluación masiva protegida:** ante pools grandes, exponer un endpoint de *preview* con cuota disponible, tokens estimados por llamada, última modificación de configuración/catálogo frente a la última corrida y estado de *cooldown* temporal (`reeval_cooldown`). Hacer cumplir el *cooldown* y el tope en el servidor (`trigger`), no solo en la UI.
3. **Autoaprendizaje IA versionado e inmutable:**
   - Configuración por `RuleConfig` con `is_enabled=False` por defecto: apagado, el prompt del sistema debe permanecer **carácter por carácter idéntico**.
   - Snapshots (`LearningVersion`) inmutables en actualización, con `UniqueConstraint` parcial (`is_current=True`), `diff_text` unificado, soporte para fijar una versión (`pinned_version`, rollback) y poda automática sobre `max_versions_kept` que protege siempre la vigente y la fijada.
   - Sanitizar entradas del usuario (PII, instrucciones de sistema/inyección) antes de persistir o inyectar; ofrecer modo estadístico de **0 tokens** como respaldo si falla la IA o se agota la cuota.
