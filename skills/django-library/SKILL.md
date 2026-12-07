---
name: django-library
description: >
  Estándares para desarrollar, probar, mantener y publicar librerías Python/Django instalables y
  reutilizables (modelos abstractos, mixins, constraints, utilidades DRF y management commands)
  gestionadas con `uv`. Cubre gobernanza de cotas de versión sobre consumidores, shims PEP 562,
  higiene de monkey-patches/metaclases para Python 3.13+/3.14 y Django 5+/6+, tests en SQLite en
  memoria con modelos descartables, matriz multi-versión y dry-run en contenedores consumidores.
  Activar al trabajar en cualquier paquete o librería Django compartida entre proyectos.
---

# Librerías Python/Django Reutilizables

Guía de ingeniería para paquetes Django instalables consumidos por múltiples proyectos (vía git o
registro interno) y gestionados con `uv` (`pyproject.toml` + `uv.lock`).

> **Convención de idioma:** toda la documentación, comentarios, docstrings, commits y PRs se
> escriben en **español**. Los identificadores de código (módulos, clases, funciones, variables y
> nombres de archivos) se escriben en **inglés**.

---

## Referencia detallada

| Área | Referencia | Cuándo consultarla |
|---|---|---|
| **Testing y compatibilidad** | [references/testing-and-compat.md](references/testing-and-compat.md) | Bootstrap manual de Django sin `pytest-django`, modelos descartables en SQLite con `schema_editor()`, `app_label='auth'` vs `'tests'`, matriz multi-Python/Django, PEP 562, ruido en `uv.lock` y dry-run dentro de imágenes consumidoras |

---

## 1. Principios de una librería Django (vs proyecto de aplicación)

1. **Solo componentes abstractos y utilidades:** todos los modelos base declaran `Meta.abstract = True`.
   La librería nunca contiene modelos de negocio concretos, serializers de dominio ni vistas con
   reglas específicas de un cliente.
2. **Dependencias explícitas en `pyproject.toml`:** todo paquete importado directamente por el
   código de runtime (p. ej. `numpy` usado en campos vectoriales) debe declararse en
   `[project.dependencies]`. Con `uv`, depender de transitivas implícitas rompe instalaciones limpias.
   Separar dependencias de prueba y lint en `[dependency-groups]` (`test`, `lint`, `dev`).
3. **Frontera PostgreSQL vs SQLite:** cuando la librería soporta PostgreSQL en producción (p. ej.
   `pg_advisory_xact_lock`, `ArrayField`, FTS) pero ejecuta tests unitarios en SQLite en memoria:
   - Desactivar limpiamente rutas exclusivas de Postgres cuando `connection.vendor != "postgresql"`.
   - Documentar explícitamente qué lógica solo se valida en construcción de QuerySet/branching en
     la librería y requiere validación SQL real en proyectos consumidores.
4. **No aplicar convenciones exclusivas de apps consumidoras:** no introducir `pytest-django`,
   `factory_boy` ni `DJANGO_SETTINGS_MODULE` de proyecto si la librería no posee modelos concretos.

---

## 2. Compatibilidad hacia atrás y ciclo de vida de API pública

### 2.1 Shims de deprecación con PEP 562 (`__getattr__`)

Al renombrar o mover una clase o función pública, **nunca** crear un alias plano
(`OldName = NewName`): no permite emitir advertencias de uso.
- Mover la implementación al módulo nuevo y conservar en el módulo anterior un `__getattr__(name)`
  (PEP 562) respaldado por un helper compartido (`deprecated_alias(target, old_path, new_path)`) que
  emite `DeprecationWarning` en cada acceso y devuelve la **misma identidad de objeto**
  (`OldName is NewName`), lanzando `AttributeError` para nombres desconocidos.
- Dentro de la propia librería (imports locales o pruebas nuevas), usar siempre el nombre nuevo
  para no disparar `DeprecationWarning` internos.

### 2.2 Higiene de monkey-patches, metaclases y constraints (Python 3.13+/3.14, Django 5+/6+)

Las librerías con metaclases o parches sobre internals de Django son el primer punto de ruptura al
subir de versión. Reglas obligatorias aprendidas en actualizaciones reales:

| Zona crítica | Regla obligatoria |
|---|---|
| **Monkey-patches sobre métodos de Django** (ej. `Model.from_db`) | Nunca fijar la firma posicional original: reenviar siempre `*args, **kwargs` para absorber nuevos argumentos keyword-only (como `fetch_mode` en Django 6.1). |
| **Metaclases que evalúan anotaciones** (Python 3.14+) | Python 3.14 evalúa anotaciones de forma diferida con el namespace de la clase visible (una anotación `-> uuid.UUID` puede colisionar con un campo `uuid` del modelo). Capturar `(NameError, TypeError, AttributeError)` al inspeccionar anotaciones y añadir test de regresión. |
| **`functools.partialmethod`** (Python 3.13+) | Pasar siempre la función sin ligar (`type(self).method`), nunca un método ligado (`self.method`), que falla con *multiple values for argument*. |
| **Constraints Python-only y `SchemaEditor`** (Django 5+) | Si una constraint no genera DDL real, `create_sql()` debe devolver un no-op SQL válido (p. ej. `'SELECT 1'`) en vez de `None`: Django 5+ en tablas con columnas parametrizadas (`GeneratedField`/`db_default`) agrega `create_sql()` a `deferred_sql` sin filtrar por truthiness y falla con `syntax error at or near "None"`. |
| **Constraints Python-only y `exclude`** | Respetar `exclude` en `validate(..., exclude=None)` únicamente mediante un parámetro opt-in `fields=[...]` (intersección precisa, igual que `UniqueConstraint`). Nunca saltar la validación solo porque `exclude` sea no vacío: todo `ModelForm` excluye campos del framework (`id`, `created_by`, etc.). |
| **Agregados con `template` custom** (Django 6+) | Incluir siempre `%(filter)s` en el template y cubrir con un test que pase `filter=Q(...)`. |
| **Interruptores de rendimiento** | Todo parche de optimización no trivial (ej. tracker rápido o skip de checks redundantes en insert) debe exponer un flag en `settings` (ej. `FAST_FIELD_TRACKER = True`) para permitir rollback sin cambiar código en los consumidores. |

---

## 3. Gobernanza de versiones y publicación a consumidores

1. **La cota superior de Django de la librería manda sobre todos los consumidores:** si
   `pyproject.toml` fija `Django<6.1`, ningún proyecto consumidor puede subir a 6.1 aunque su propio
   código sea compatible. Subir la cota es una decisión **de la librería** y ocurre **antes** de
   actualizar los consumidores.
2. **Los cambios no se propagan solos:** los consumidores que fijan commits/tags en `uv.lock` no
   reciben correcciones ni cotas nuevas hasta actualizar su lock (`uv lock -P <libreria>`).
3. **Flujo de actualización y release:**
   - Trabajar en un `git worktree` dedicado y ejecutar la línea base de tests antes de tocar código.
   - Subir cotas y correr `uv lock --upgrade` (revisar `git diff uv.lock`).
   - Validar en matriz multi-Python/Django y ejecutar un **dry-run dentro de una imagen Docker
     consumidora** antes de publicar (ver [references/testing-and-compat.md](references/testing-and-compat.md)).
   - En el mensaje de commit/PR/release, indicar explícitamente qué proyectos consumidores se
     benefician y el comando exacto para adoptar el cambio (`uv lock -P <libreria>`).

---

## 4. Calidad de código y bugs heredados

- **Lint acotado al cambio:** si el código heredado de la librería aún no está limpio bajo `ruff`,
  no refactorizar archivos no relacionados de paso; exigir `ruff check` limpio únicamente sobre los
  archivos creados o modificados.
- **Bugs preexistentes confirmados:** cuando se agregan tests de caracterización y se descubre un
  bug preexistente fuera del alcance pedido, documentarlo explícitamente (con test que fije el
  comportamiento actual y nota en docs) y corregir solo cuando el mantenedor lo solicite para no
  introducir cambios de comportamiento inesperados en consumidores.
