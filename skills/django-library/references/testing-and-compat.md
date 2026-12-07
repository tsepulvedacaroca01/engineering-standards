# Testing, Compatibilidad Multi-Versión y Dry-Run en Consumidores

Guía operativa para probar librerías Django reutilizables de forma rápida, determinista y segura
antes de publicar cambios a proyectos consumidores.

---

## 1. Bootstrap manual de Django sobre SQLite en memoria

Las librerías reutilizables sin app de negocio concreta **no** requieren `pytest-django` ni un
`settings.py` de proyecto. Cada archivo en `tests/` (ubicado directamente bajo `tests/` si
`pytest.ini` define `python_files = tests/*.py`) configura Django al importarse:

```python
import os
import django
from django.conf import settings

if not settings.configured:
    settings.configure(
        BASE_DIR=os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
        DEBUG=True,
        SECRET_KEY="test-secret-key",
        DATABASES={"default": {"ENGINE": "django.db.backends.sqlite3", "NAME": ":memory:"}},
        INSTALLED_APPS=("django.contrib.auth", "django.contrib.contenttypes"),
        TIME_ZONE="UTC",
        USE_TZ=True,
        DEFAULT_AUTO_FIELD="django.db.models.AutoField",
    )
    django.setup()
```

> **Regla:** copiar el bloque idéntico en todos los archivos de test. Solo el primer archivo
> importado en cada worker de pytest aplica `settings.configure(...)`; divergencias entre archivos
> producen resultados dependientes del orden de ejecución.

---

## 2. Modelos concretos descartables y `connection.schema_editor()`

Como los modelos de la librería son abstractos (`Meta.abstract = True`) y no tienen migraciones,
cada archivo define modelos concretos descartables y crea/destruye sus tablas en
`setUpClass`/`tearDownClass`:

```python
import unittest
from django.core.management import call_command
from django.db import connection, models


class DummyItem(BaseV3):
    name = models.CharField(max_length=64, null=True, blank=True)

    class Meta:
        app_label = "tests"
        db_table = "test_dummy_item"


class DummyItemTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        # Necesario si el modelo base tiene FKs created_by/updated_by a auth.User
        call_command("migrate", "contenttypes", verbosity=0)
        call_command("migrate", "auth", verbosity=0)
        with connection.schema_editor() as schema_editor:
            schema_editor.create_model(DummyItem)

    @classmethod
    def tearDownClass(cls):
        with connection.schema_editor() as schema_editor:
            schema_editor.delete_model(DummyItem)
        super().tearDownClass()
```

### Cuándo usar `app_label = "auth"` en vez de `app_label = "tests"`

`app_label = "tests"` es una convención liviana sin `AppConfig` registrado, suficiente para modelos
aislados. Falla en **dos casos concretos**, donde se debe usar `app_label = "auth"` (o cualquier app
real presente en `INSTALLED_APPS`):

1. **Modelos con `django-simple-history` (`HistoricalRecords`):** resuelve
   `apps.app_configs[app_label]` al definir la clase; con `'tests'` lanza `KeyError: 'tests'`.
2. **Relaciones reversas resueltas por string en el ORM** (`Count("items")`, `.filter(items__x=...)`,
   `Prefetch("items", ...)`): Django construye el árbol de relaciones inversas mediante
   `apps.get_models()`, que **ignora silenciosamente** modelos sin `AppConfig` real y falla con
   `FieldError: Cannot resolve keyword '...'`.

### Testing de management commands y registro de señales

- **Management commands:** no ejecutar el comando completo contra el registro global de modelos
  (vería modelos descartables de otros archivos de test en el mismo proceso). Exponer funciones
  puras a nivel de módulo y testearlas directamente contra el modelo descartable del archivo. Si el
  comando realiza discovery de modelos en código de producción, usar `apps.all_models` si necesita
  incluir modelos sin `AppConfig`.
- **Introspección de tablas/columnas en Postgres:** al inspeccionar
  `connection.introspection.get_table_description(...)`, atrapar `django.db.Error` y llamar a
  `connection.close()` en la recuperación: en PostgreSQL, una query fallida deja la transacción en
  estado *aborted* y rompe todas las iteraciones siguientes del bucle.
- **Código que invoca `apps.get_app_config(app_name)`** (p. ej. registro automático de señales):
  parchear con `mock.patch("django.apps.apps.get_app_config", return_value=_FakeAppConfig([Model]))`
  en lugar de intentar registrar un `AppConfig` real.
- **Simular tablas sin columna migrada en SQLite:** recrear la tabla manualmente sin la columna en
  un helper de test; ni `ALTER TABLE ... DROP COLUMN` (falla con columnas indexadas en SQLite) ni
  `schema_editor.remove_field()` son siempre fiables en modelos compuestos.

---

## 3. Verificación de shims de deprecación PEP 562

Cuando un símbolo público se mantiene solo vía `__getattr__`:

```python
# mylib/utils/deprecation.py
import warnings


def deprecated_alias(target, old_path: str, new_path: str):
    warnings.warn(
        f"{old_path} está deprecado; usar {new_path} en su lugar.",
        DeprecationWarning,
        stacklevel=3,
    )
    return target
```

```python
# mylib/models/legacy_module.py
from mylib.models.base_v2 import BaseV2
from mylib.utils.deprecation import deprecated_alias


def __getattr__(name: str):
    if name == "LegacyBaseModel":
        return deprecated_alias(
            BaseV2,
            f"{__name__}.LegacyBaseModel",
            "mylib.models.base_v2.BaseV2",
        )
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")
```

**Tests obligatorios del shim:**
- Verificar identidad exacta (`LegacyBaseModel is BaseV2`) en cada import path soportado.
- Verificar emisión de advertencia con `self.assertWarns(DeprecationWarning)` (fuerza el filtro
  `always` incluso cuando `pytest.ini` tiene `filterwarnings = ignore::DeprecationWarning`).
- Verificar que un atributo inexistente lanza `AttributeError`.

---

## 4. Docker, `uv` y el ruido de plataforma en `uv.lock`

### Entorno virtual fuera del bind mount

En contenedores de desarrollo donde el repo se monta con `-v ./:/usr/src/app`, configurar
`UV_PROJECT_ENVIRONMENT=/opt/venv` en el `Dockerfile`. Si el venv viviera en `.venv/` dentro del
directorio del proyecto, el bind mount del host lo ocultaría.

### Trampa de `uv.lock` reescrito en Docker

Cualquier invocación `docker compose run ... uv run ...` puede reescribir `uv.lock` automáticamente
con markers de resolución específicos de la arquitectura/OS del contenedor, sin cambios reales en
`pyproject.toml`.

- **Regla:** inspeccionar siempre `git status` y `git diff uv.lock` después de correr comandos en
  Docker; si el único cambio es ruido de plataforma, ejecutar `git restore uv.lock` y **no
  commitearlo**.
- Tras modificar `pyproject.toml`, regenerar el lock conscientemente con `uv lock` y commitearlo
  (el `Dockerfile` usa `uv sync --frozen` y fallará si el lock queda desfasado).
- **Ejecución sin red:** usar `uv run --no-sync pytest ...` para correr contra `/opt/venv` ya
  construido sin intentar resolver `build-system.requires` contra PyPI.

---

## 5. Matriz multi-Python / multi-Django en Docker

Para validar todo el rango soportado sin construir múltiples imágenes, reutilizar la imagen de
desarrollo con un `UV_PROJECT_ENVIRONMENT` temporal por combinación:

```bash
for combo in "3.12:5.2" "3.13:6.0" "3.14:6.1"; do
  py=${combo%%:*}; dj=${combo##*:}
  docker run --rm -v "$PWD":/usr/src/app \
    -e UV_PROJECT_ENVIRONMENT=/tmp/venv_${py}_${dj} <imagen-libreria> \
    bash -c "uv run --python $py --group dev --with 'django==$dj.*' pytest -n 4 -q -p no:cacheprovider"
done
```

- Usar expansión POSIX `${combo%%:*}` / `${combo##*:}` (portable entre `bash` y `zsh`).
- Verificar que combinaciones con cotas antiguas (p. ej. Django 4.2 con librerías de historial
  recientes) no se mezclen con un lock incompatible; documentar explícitamente qué combinaciones
  fueron verificadas y cuáles quedaron fuera de la matriz.
- Al terminar, ejecutar `git restore uv.lock` si `uv run` tocó el archivo montado.

---

## 6. Dry-run dentro de una imagen Docker consumidora antes de publicar

Antes de hacer merge o publicar un bump de Django o un refactor crítico, validar la librería local
contra la suite real (y PostgreSQL real) de al menos un proyecto consumidor sin publicar commits:

```bash
docker run --rm -u root \
  -v <ruta-libreria>:/pkglib:ro \
  <imagen-consumidor> \
  sh -c "cp -r /pkglib /tmp/pkglib && rm -rf /tmp/pkglib/.git /tmp/pkglib/*.egg-info && \
         uv pip install --python /opt/venv/bin/python 'django==6.1.*' /tmp/pkglib && \
         python -m pytest -n 6 -q"
```

**Precauciones obligatorias:**
1. **Nunca montar sobre `/lib`:** en imágenes Debian/Ubuntu `/lib` es un symlink a `/usr/lib`;
   montar un volumen ahí rompe todos los binarios del contenedor. Usar una ruta neutra como
   `/pkglib:ro`.
2. Copiar a `/tmp/` y eliminar `.git` / `*.egg-info` antes de instalar para evitar contaminación del
   árbol de trabajo montado como solo lectura.
3. Si la suite del consumidor pasa en verde, publicar la librería y luego actualizar el consumidor
   con `uv lock -P <nombre-libreria> -P django`.
