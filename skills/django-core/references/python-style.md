# Estilo Python — Linter, Formato, Idioma y Memoización

## 1. Regla de idioma (obligatoria)

| Elemento | Idioma | Ejemplo |
|---|---|---|
| Prosa, documentación (`docs/`), comentarios (`#`, `//`, `/* */`), docstrings | **Español** | `# Evita re-disparar señales al actualizar el estado.` |
| Mensajes de commit, títulos/descripciones de PR | **Español** | `[FIX]: corrige cálculo de totales sin IVA` |
| Textos de interfaz (`_()`), `verbose_name`, `help_text`, mensajes de `ValidationError`, títulos del admin | **Español** | `_("El monto no puede ser negativo.")` |
| Valores de `choices` y estados de dominio | **Español** (`PascalCase`) | `"Borrador"`, `"Confirmada"`, `"Anulada"` |
| Identificadores de código: clases, modelos, campos, métodos, funciones, variables, archivos, rutas URL | **Inglés** | `class OrderItem`, `total_amount`, `order_items/` |

---

## 2. Linter y formateador: `ruff`

Todo proyecto usa **ruff** como linter y formateador oficial. Configuración estándar en `pyproject.toml`:

```toml
[tool.ruff]
line-length = 120
# Con py314 (inferido de requires-python) `ruff format` reescribe `except (A, B):`
# como `except A, B:` (PEP 758); se fija py313 para conservar paréntesis explícitos.
target-version = "py313"
exclude = ["**/migrations/*.py"]

[tool.ruff.format]
# Desde ruff 0.17 el formateador también reescribe bloques de código dentro de .md;
# los ejemplos de documentación son ilustrativos y no se formatean.
exclude = ["**/*.md"]

[tool.ruff.lint]
select = ["E", "F", "I", "B"]
ignore = []

[tool.ruff.lint.per-file-ignores]
"__init__.py" = ["F401"]        # re-exportaciones públicas permitidas
"**/factories/*.py" = ["F811"]  # redefinición de nombre permitida en factories
```

### Reglas activas

| Código | Qué controla |
|---|---|
| `E` | Errores de estilo (`pycodestyle`) |
| `F` | `Pyflakes` — imports sin usar, variables no definidas, redefiniciones (`F811`) |
| `I` | `isort` — orden y agrupación de imports |
| `B` | `flake8-bugbear` — errores comunes y malas prácticas |

### Comandos y sincronización

```bash
ruff check .
ruff check --fix .
ruff format .
ruff format --check .
```

- Ejecutar siempre antes de cerrar una tarea; no dejar errores sin corregir.
- La versión de ruff en `.pre-commit-config.yaml` (`rev`) **debe coincidir exactamente con la versión en `uv.lock`**: versiones distintas formatean distinto entre entorno local y CI. Al subir ruff, actualizar ambos y validar con `ruff format --check .`.
- Nunca silenciar `F811` fuera de `factories/*.py` (en archivos de test detecta clases anidadas duplicadas que sobreescriben silenciosamente a la primera).

### `# noqa` permitidos

| Código | Cuándo usar |
|---|---|
| `# noqa: BLE001` | `except Exception` en workers o management commands cuando el catch-all es intencional y se registra con `logger.exception` |
| `# noqa: S308` | `mark_safe(...)` exclusivamente cuando el HTML es generado internamente sin interpolar entrada de usuario |

---

## 3. Orden de imports (isort vía ruff)

Tres bloques separados por una línea en blanco, en este orden exacto:

```python
# 1. Librería estándar (stdlib)
import json
import logging
from typing import TYPE_CHECKING

# 2. Terceros (third-party)
from django.db import models
from rest_framework import serializers

# 3. Locales (proyecto)
from main.utils.formats import format_decimal
from orders.models import Order
```

Los imports bajo `TYPE_CHECKING` van inmediatamente después de los imports normales de la librería estándar:

```python
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from orders.models import Order
```

---

## 4. Docstrings y comentarios — explicar el «por qué»

Agregar docstring o comentario **solo cuando** la intención no sea evidente por el nombre o la firma: restricciones ocultas, invariantes no obvias, workarounds o efectos secundarios inesperados. Todo en **español**.

```python
# ❌ Redundante: el nombre ya dice lo que hace
def get_queryset(self):
    """Retorna el queryset."""
    ...

# ✅ Aporta el porqué no evidente
def sync_pending_embeddings(self) -> None:
    """
    Salto inteligente: solo vectoriza registros cuyo embedding sigue en None.
    Garantiza idempotencia; ejecutarlo más de una vez sobre el mismo registro es no-op.
    """
    ...
```

Para funciones cortas con comportamiento no obvio basta una sola línea:

```python
def paginate_items(items, first_page_limit, page_limit):
    """Divide la lista en páginas respetando el límite reducido de la primera; retorna al menos una página."""
    ...
```

### Citar el bug real cuando una guarda existe por un incidente en producción

Cuando un comportamiento no obvio corrige un bug real observado (y no una precaución especulativa), documentar la fecha y el síntoma concreto: `bug real, reportado AAAA-MM-DD: <síntoma>`. Eso evita que una refactorización futura «simplifique» la guarda y reintroduzca el problema.

```python
# ❌ Explica una cautela genérica, sin indicar si realmente ocurrió
# El comprobante previo puede quedar guardado si se reutiliza el registro.

# ✅ Ancla empírica clara
# `order.receipt_payload` sobrevive cuando la orden se reabre para un segundo
# intento; sin validar la fecha, la señal trataba cualquier ejecución posterior
# como envío real (bug real, reportado 2026-08-12: el panel mostraba "Firmado"
# durante un instante y luego perdía el estado).
```

---

## 5. Reglas de líneas en blanco (legibilidad)

Estas reglas complementan a `ruff format` y aplican a todo código nuevo o modificado.

### Regla 1 — Línea en blanco ANTES de bloques de control y `return`

Dejar siempre una línea en blanco **antes** de `if`, `for`, `while`, `try`, `with` y `return`, **salvo que**:

- Sea la primera instrucción del cuerpo de la función o método (justo después de `def ...:` o del docstring).
- La línea anterior termine en `:` (apertura de bloque: `if ...:`, `else:`, `elif ...:`, `try:`, `except ...:`, `with ...:`, `for ...:`).
- Ya exista una línea en blanco antes.
- La línea anterior sea un decorador (`@...`).
- Esté dentro de una comprehension o expresión entre brackets (`[...]`, `(...)`, `{...}`).

**No** agregar línea en blanco antes de `elif`, `else`, `except` ni `finally`: son continuaciones del bloque anterior.

### Regla 2 — Línea en blanco DESPUÉS del fin de un bloque

Cuando un bloque termina y la siguiente sentencia vuelve a un nivel de indentación menor, dejar una línea en blanco entre ambos, **salvo que** la siguiente línea sea `elif`, `else`, `except` o `finally`.

### Ejemplo canónico

```python
def dispatch_order_sync(instance) -> None:
    if not settings.GOOGLE_ENABLE_SERVICES:
        sync_order_locally(instance.pk)
        return None

    try:
        trigger_cloud_task(
            queue_name="order-sync",
            target_url=f"{reverse_lazy('order_sync_worker')}",
            payload={"pk": str(instance.pk)},
        )
    except Exception as exc:  # noqa: BLE001
        logger.exception("dispatch_order_sync: error al encolar — %s", exc)

    return None
```

### Tabla rápida de excepciones

| Situación | ¿Línea en blanco? | Motivo |
|---|---|---|
| `if` como primera línea tras `def ...:` o docstring | No | Primera instrucción del cuerpo |
| `elif:` / `else:` / `except:` / `finally:` | No antes | Continuación del bloque anterior |
| `return` como primera línea dentro de un `if:` | No | La línea previa termina en `:` |
| `for` dentro de `[x for x in items]` | No | Expresión dentro de brackets |
| Ya hay una línea en blanco | No duplicar | Ya cumple la regla |

---

## 6. Memoización: `@cached_property` obligatorio, `@lru_cache` prohibido en métodos de instancia

No memoizar manualmente con atributos mutables (`self._current_order = None` seteado en `get()` o `__init__()`). Usar `django.utils.functional.cached_property` o `functools.lru_cache` según el alcance:

| Necesidad | Herramienta | Regla |
|---|---|---|
| Evitar recalcular o re-consultar dentro del ciclo de vida de **una instancia** (vista, modelo, serializer, servicio) — típicamente una request | `@cached_property` | **Obligatorio** para todo valor ligado a `self` |
| Memoizar una función **pura** sin estado ni dependencia de BD/request (mismo input → mismo output) | `@functools.lru_cache` | Solo sobre funciones sueltas de módulo o `@staticmethod` |

```python
# ❌ Prohibido: cache manual en atributo de instancia
def get(self, request, *args, **kwargs):
    self._current_order = Order.objects.filter(user=request.user).first()
    ...

# ❌ PROHIBIDO: @lru_cache en método de instancia
class OrderViewSet(GenericViewSet):
    @lru_cache(maxsize=32)
    def get_active_order(self):  # Fuga de memoria + datos obsoletos entre requests
        return Order.objects.filter(user=self.request.user).first()

# ✅ Correcto: @cached_property ligado al ciclo de vida de la instancia
from django.utils.functional import cached_property


class OrderViewSet(GenericViewSet):
    @cached_property
    def current_order(self):
        return Order.objects.filter(user=self.request.user).first()
```

### Por qué `@lru_cache` en métodos de instancia está terminantemente prohibido

1. **Fuga de memoria (memory leak):** el caché de `lru_cache` vive a nivel de **proceso** y guarda la tupla de argumentos `(self, ...)`, reteniendo referencias fuertes a cada instancia de vista, serializer o modelo indefinidamente (impidiendo que el GC las libere).
2. **Datos obsoletos entre requests:** si el cálculo depende de BD, usuario o tenant, el caché a nivel de proceso devuelve resultados antiguos a requests posteriores.

Si el código heredado aún usa atributos manuales `self._algo`, migrarlo a `@cached_property` cuando se toque ese archivo.
