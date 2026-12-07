# Helpers Privados y Organización de `utils/`

Esta guía combina dos reglas complementarias:
1. **Regla de los 3 ejes** para decidir cuándo un método o función `_privado` se queda donde está y cuándo se extrae.
2. **Catálogo transversal de directorios `utils/`** para ubicar cada helper extraído en el lugar predecible de la app.

---

## 1. La regla de los 3 ejes para métodos y funciones con prefijo `_`

El prefijo `_` tiene un único significado válido: *«privado de esta clase o archivo; no forma parte de su interfaz pública»*. **Nunca** se usa en una función de módulo que otro archivo importa.

Antes de escribir `def _algo(...)`, responder estas tres preguntas **en orden**:

1. **Eje 1 — ¿Es una pregunta de dominio?** (una query tipo «dame el registro activo», una regla de negocio o un cálculo que otro archivo, vista, test, admin o shell podría necesitar).
2. **Eje 2 — ¿Está duplicada (o casi duplicada) entre ≥ 2 archivos del mismo layer** (dos vistas, dos serializers, dos viewsets, dos servicios) o entre ≥ 2 clases del mismo archivo?
3. **Eje 3 — ¿Es un paso interno o glue de UN solo dueño?** (pasos internos de `Service.run()`, fases de `Command.handle()`, formato de respuesta de varias `@action` de una misma clase `ViewSet`, mecánica de escritura anidada de un solo serializer).

Solo el **Eje 3** justifica dejar la función como `_privada` en la clase o archivo actual. Los ejes 1 y 2 obligan a extraerla, pero a **destinos distintos**:

| Eje que aplica | Destino obligatorio | Regla de visibilidad |
|---|---|---|
| **Eje 1 — Dominio** | **Modelo** (QuerySet/Manager, `queryable_property`, constraint) o **Service** — **nunca** a `utils/<layer>/` | Pública en el modelo o servicio |
| **Eje 2 — Duplicado en el layer** | Función de módulo en `<app>/utils/<capa>/...` (o del mismo archivo si la usan ≥ 2 clases ahí) | **Sin prefijo `_`** (es parte de la interfaz del módulo) |
| **Eje 3 — Dueño único** | Se queda como `self._metodo()` o `_funcion()` en el mismo archivo | Con prefijo `_` |

### El contraste clave: el número de llamadas internas NO es la señal

Que un método privado se llame 9 veces dentro de su propia clase **no** implica que deba extraerse:

- `_build_report_response(self, ...)` llamado por 9 `@action` del mismo `ReportViewSet` decide *cómo esa clase arma su `Response`* → **Eje 3** → se queda privado en el ViewSet.
- `_get_active_order(self)` que ejecuta `Order.objects.filter(is_active=True, owner=user).first()` y cuya misma consulta se repite en vistas HTML o en otro ViewSet responde *una pregunta de dominio* → **Eje 1** → la consulta se mueve a `Order.objects.active_for_user(user)` (`OrderQuerySet`); en el ViewSet solo queda el glue HTTP (ej. lanzar `ValidationError` si es `None`) y el `select_related(...)` específico de esa vista.

### Aplicación por tipo de archivo

| Capa / Archivo | Eje 3 (se queda `_privado`) | Eje 2 (a `utils/<capa>/`, sin `_`) | Eje 1 (al modelo o service) |
|---|---|---|---|
| **Modelo** | Helper interno usado solo en `save()`/`__str__` | Expresión ORM compartida → `utils/models/<modelo>/functions.py` o mixin | Ya está en su sitio |
| **Service** | Pasos internos de una corrida `.run()` | Helper puro compartido por ≥ 2 servicios → `<app>/utils/services/<modulo>.py` | Query/invariante del modelo → QuerySet / `queryable_property` / constraint |
| **View (HTML / Panel)** | Glue exclusivo de una vista (`@staticmethod _algo` en la clase; **sin funciones sueltas** en `views/panel/`) | Compartido por ≥ 2 vistas → `<app>/utils/views/<modulo>.py` | Query o regla de negocio → modelo / service |
| **ViewSet (DRF)** | Glue compartido solo entre `@action`s de esa clase | Compartido por ≥ 2 viewsets o acciones complejas → `<app>/utils/viewsets/<recurso>/functions.py` | Query o regla de negocio → modelo / service |
| **Serializer** | Escritura anidada propia (`_set_items`) o `@staticmethod build_<seccion>` de un reporte exclusivo | Transformaciones/builders reusados por ≥ 2 serializers → `<app>/utils/serializers/<recurso>/functions.py` | Expresión ORM pura sin `request` → `queryable_property` |
| **AjaxDatatableView** | Métodos del contrato (`customize_row`, `get_column_defs`) | Precomputaciones compartidas por ≥ 2 tablas → `<app>/utils/views/<modulo>.py` | Regla de negocio transversal → modelo / service |
| **Management command** | Pasos internos de `handle()` (`_handle_*`, `_sync_*`) | Casi nunca aplica; si aplica → `<app>/utils/commands/<modulo>.py` | Regla reutilizable fuera del command → modelo / service |

---

## 2. Catálogo transversal de directorios `utils/`

Esta estructura aplica a cualquier contexto (no solo a las 4 capas clásicas). Si un contexto nuevo aún no tiene subcarpeta en `<app>/utils/`, crearla siguiendo el mismo esquema:

```text
<app>/
  utils/
    constants.py                      # constantes de negocio compartidas en la app
    models/
      <modelo>/
        __init__.py
        manager.py                    # Manager custom (hereda BaseV2Manager)
        queryset.py                   # QuerySet custom (for_rol, active, métricas)
        validations.py                # funciones puras para CheckModelRelationConstraint
        functions.py                  # callables para default=/upload_to= y subqueries compartidas
        filter_backend.py             # FilterSerializer y subclases de BackendFilter
        choices_field/
          <campo>.py                  # FIELD_*, FLOW_*, UNIQUE_*, TYPE_DEFAULT_* (un archivo por campo)
    views/
      <modulo>.py                     # helpers compartidos entre ≥ 2 vistas HTML/HTMX/DataTables
    viewsets/
      <recurso>/
        functions.py                  # lógica de presentación/respuesta compartida entre viewsets/acciones
    serializers/
      <recurso>/
        functions.py                  # builders/formateadores compartidos entre ≥ 2 serializers
    services/
      <modulo>.py                     # helpers puros compartidos entre ≥ 2 servicios
    commands/
      <modulo>.py                     # apoyo reutilizado entre management commands
    signals/
      <modulo>.py                     # helpers específicos de callbacks de señales
    tasks/
      <modulo>.py                     # helpers de tareas asíncronas
    admin/
      <modulo>.py                     # helpers de renderizado/display compartidos en Django Admin
    drf/
      permissions.py                  # permisos DRF propios de la app
      throttles.py                    # throttles propios
    <entidad>/
      pdf_render.py                   # renderizado PDF / paginación / extracción pura
      extraction.py                   # heurísticas puras sin ORM ni llamadas externas
    <integracion>/                    # integraciones externas sin capa Django (ej. utils/erp/, utils/payments/)
      limits.py
      client.py
```

### Diferencia entre `utils/` y `services/`

- **`utils/`:** funciones puras o de apoyo acotadas a una capa, formato, cálculo derivado o transformación de datos, sin orquestar transacciones multi-modelo ni flujos de negocio con efectos secundarios complejos.
- **`services/`:** orquestación multi-modelo/cross-app, llamadas a APIs externas con persistencia, iteración de tenants o flujos multi-paso atómicos (ver [services.md](services.md)).

---

## 3. Reglas de estilo y antipatrones a evitar

- **Sin `_` en símbolos que cruzan archivos:** toda función pensada para importarse desde `utils/` lleva nombre público y descriptivo del resultado (`resolve_active_report`, `build_summary_rows`, no `get_data` ni `_helper`). Los sub-helpers usados **solo dentro** de ese mismo archivo de `utils/` sí pueden llevar `_`.
- **Imports diferidos** dentro de las funciones de `utils/` cuando importen modelos de otras apps.
- **No poner queries/reglas de dominio en `utils/views/` o `utils/viewsets/`:** `utils/<layer>/` decide *cómo armar la respuesta*, nunca *qué es verdad sobre los datos*.
- **No dejar queries duplicadas** en ≥ 2 archivos bajo la excusa de que cada uno tiene su método `_privado`: centralizar en el `QuerySet` del modelo.
- **No quitar `_` a un método in situ** para «hacerlo público y reusable»: un método sigue acoplado a `self`; extraerlo a función de módulo (Eje 2) o moverlo al modelo/servicio (Eje 1).
- **Consolidar antes de duplicar capas:** si la lógica compartida entre acciones de un ViewSet resulta idéntica a la que ya existe en `utils/views/`, reutilizar la función existente en lugar de duplicarla en `utils/viewsets/`.
