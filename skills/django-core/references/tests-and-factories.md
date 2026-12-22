# Tests y Factories — `pytest`, Enforcers, Velocidad y Factory Boy

## 1. Configuración, ejecución y guardas de entorno

- `pytest.ini`: `python_files = tests/*.py`, `addopts = --no-migrations`, ejecución paralela con `pytest -n 6`.
- **Cadencia de ejecución:** durante el desarrollo correr **solo** los archivos o clases escritos/modificados (`pytest <ruta> -k <expr>`). La suite completa (`pytest -n 6`) se ejecuta **una sola vez al final** del alcance antes del PR.
- **`--no-migrations` no valida migraciones:** la base de test se construye desde los modelos. Después de cualquier `makemigrations`, correr siempre `python manage.py migrate` y verificar con `showmigrations`.
- **Guarda de BD local (`pytest_sessionstart`):** el `conftest.py` raíz aborta si `DB_DEFAULT_HOST` apunta a un host remoto (solo permite `localhost`, `127.0.0.1`, `::1` o contenedor Postgres local del compose; override explícito `PYTEST_ALLOW_REMOTE_DB=1`).
- **Guarda de red (`main/utils/tests/network_guard.py`):** bloquea al instante cualquier conexión DNS/socket fuera de loopback y red de compose (`PYTEST_ALLOW_NETWORK=1` solo a propósito). Si un test tropieza con la guarda, falta mockear el cliente en el borde — nunca desactivar la guarda.
- **Todo test que toque la base lleva `@pytest.mark.django_db`:** sin esa marca en ningún test de la corrida, las fixtures de sesión `autouse` pueden escribir en la base de desarrollo. Para tests puros sin ORM, correr con `pytest --noconftest <archivos>`.
- **Tests en `git worktree` y Docker temporal:** nunca ejecutar `docker compose run` desde la carpeta de un worktree (recrea el contenedor Postgres y pierde el volumen de datos de dev); correr desde el árbol principal con `--no-deps -v /ruta/worktree:/app`. Si por cualquier motivo se levantan o construyen imágenes/contenedores/volúmenes Docker paralelos a los del usuario, detenerlos y eliminarlos al terminar (`docker compose -p <proyecto-temp> down --rmi local -v` o `docker rm -f` + `docker rmi`) para no acumular disco.

---

## 2. Convenciones obligatorias verificadas automáticamente (`conventions.py`)

Un test transversal (`main/utils/tests/conventions.py`) **rompe la suite** si un archivo o test nuevo incumple cualquiera de estas reglas:

1. **Sin prefijo `test_` en nombres de archivos:** usar `tests/models/order.py`, `tests/viewsets/order.py`, `tests/services/order_sync.py`.
2. **Todos los métodos/funciones de test anotados `-> None` y con `return None` explícito.**
3. **Todo test afirma algo (`assert` o `pytest.raises`):** un «no debe lanzar» se escribe `assert fn() is None` o comprobando el estado resultante.
4. **Máximo 1.500 líneas por archivo de tests:** partir por clase interna en archivos temáticos (`order.py`, `order_properties.py`, `order_querysets.py`), nunca por número; verificar antes y después con `pytest --collect-only -q`.
5. **No duplicar nombres de clases anidadas:** dos `class TestProperties` dentro de la misma clase externa hacen que la segunda sobreescriba a la primera en silencio (`ruff` lo alerta con `F811`; nunca silenciarlo fuera de `factories/*.py`).

---

## 3. Cadena de fixtures globales y multi-tenancy

Definidos en `conftest.py` raíz / `main/utils/tests/fixtures.py`:

- `_tenant` (session): crea los schemas `"test"` y `"test2"` de forma idempotente.
- `_activate_tenant` (function, autouse): activa `"test"` antes de cada test con `django_db` y restaura `public` al salir.
- `mock_user_create` (session, autouse): mantiene `GlobalRequest(user=superuser)` activo para que `BaseV3` rellene `created_by`/`updated_by`.
- `request_factory`: `_AuthRequestFactory` con `.get()/.post()/.patch()/.delete()`; `auth_user=None` para anónimo.
- `login`: `(APIClient, User)` con JWT (requiere `register(UserFactory)` en `conftest.py` de la app).
- `render`: fuerza `.render()` en `TemplateResponse` / respuestas binarias PDF.
- `assert_constant_queries(call, grow, *, rows=9)`: guardia N+1 (ver § 6).
- `assert_num_queries(n)` y `count_queries(call)` / `queries_without_search_path(...)`: cuentan queries excluyendo `SET search_path`.

### Trampas de fixtures y multi-tenancy

- **No mutar `connection.tenant` en memoria sin restaurarlo:** el tenant de sesión se comparte por worker de xdist; cambiar campos (ej. suscripción/plan) contamina aleatoriamente tests posteriores del mismo worker. Restaurar desde copia (no `refresh_from_db()` si hubo `needs_rollback`).
- **Crear `Domain` o borrar otro `Client`:** hacerlo dentro de `schema_context(get_public_schema_name())` (`django-tenants >= 4.0.6` lanza `PermissionDenied` desde un schema tenant).
- **Integraciones externas activadas por env:** apagarlas globalmente con fixture `autouse` en `conftest.py`, nunca por test individual.
- **`conftest.py` por app:** registrar factories propias y cross-app (incluida `UserFactory` si se usa `login` o `request_factory`) con `pytest_factoryboy.register(...)`; nunca importar factories directo en los tests ni crear datos globales en `conftest.py`.
- **`database_sync_to_async` (Channels):** parchear `channels.db.close_old_connections` para evitar `InterfaceError: connection already closed` dentro de la transacción del test.
- **Ids estables con `pytest -n` (xdist):** pasar `pytest.param(..., id="nombre-estable")` cuando un parámetro tiene `repr` no determinista (bytes de zip con timestamp, UUIDs, sets).
- **Respuestas `FileResponse` bajo `GlobalRequestMiddleware`:** en tests que llamen endpoints streaming (`FileResponse`), consumir el stream (`b"".join(response.streaming_content)`); si no se consume, `streaming_content_wrapper` no termina y no ejecuta `global_request.reset()`, dejando en memoria el usuario de ese test para tests posteriores tras el rollback (`ForeignKeyViolation` en `created_by_id`).

---

## 4. Estructura de clases anidadas por capa

`@pytest.mark.django_db` va **solo en la clase raíz**. Incluir únicamente las clases internas que apliquen (nunca clases vacías). Si un concepto acumula **3+ tests**, agruparlo en una sub-clase `Test<Concepto>`.

```text
tests/
  conftest.py
  models/<modelo>.py         Test<Modelo>Model
    TestFactories              creación válida, defaults, overrides
    TestConstraints            ValidationError (NO IntegrityError) + caso positivo de unicidad compuesta
    TestProperties             @queryable_property vía select_properties(), @property, @cached_property
    TestMethods                __str__ (test_str_returns_...) y métodos de negocio
    TestSignals                efecto real en BD (mock solo para efectos externos)
    TestQuerySets              inclusión y exclusión con la misma PK
    TestUseCases               flujos multi-paso con refresh_from_db()
  serializers/<modelo>.py    Test<Modelo>Serializer
    test_serialization         1 test concreto: pk, id_as_code, campos de negocio y anidados
    TestValidate / TestGetters / TestCreate / TestUpdate
  services/<servicio>.py     Test<Servicio> (o Test<Funcion>)
    Test<MetodoPublico>        ramas lógicas, errores externos, QueryCount si aplica
  viewsets/<modelo>.py       Test<Modelo>ViewSet (bindings _LIST_VIEW = ... a nivel de módulo)
    TestList / TestRetrieve / TestCreate / TestPartialUpdate / TestDestroy
    TestActions > Test<Accion>
    TestQueryCount             assert_constant_queries contra DB real
```

---

## 5. Patrones y trampas en tests por capa

- **Constraints en `BaseV3`:** `save()` ejecuta `full_clean()` antes del SQL; esperar `django.core.exceptions.ValidationError` (no `IntegrityError`). Los `assert` sobre `exc.value.message_dict` van dentro del bloque `with pytest.raises(...)`. Para probar una constraint de BD directamente usar `QuerySet.update()`, o `instance.save(full_clean=False)` si un `pre_save` debe correr antes.
- **View bindings y overrides de `@action`:** declarar `_LIST_VIEW = OrderViewSet.as_view({"get": "list"})` a nivel de módulo. Si un `@action` sobreescribe `permission_classes` / `authentication_classes`, repetirlos en `as_view(...)` (el router los inyecta, `as_view()` manual no). Para tests de regresión CSRF usar `APIRequestFactory(enforce_csrf_checks=True)`.
- **Acceso anónimo (401) centralizado:** un test genérico (`anonymous_access.py`) recorre todo `/api/v1/` verificando 401; no repetir `test_unauthenticated_*` por ViewSet. Toda ruta pública debe registrarse explícitamente en `PUBLIC_ROUTES`.
- **Esquema OpenAPI sin warnings (centralizado):** mantener un test automatizado que genere el esquema con `drf-spectacular` exigiendo **0 errores y 0 warnings** (equivalente a `--fail-on-warn`) y valide además que las rutas declaradas en listas de bloqueo o consumo de IA existan realmente en el esquema generado.
- **Query ORM después de un 400 vía excepción (`ATOMIC_REQUESTS`):** DRF llama `set_rollback()` sobre la transacción del test y rompe queries posteriores con `TransactionManagementError`. Envolver la llamada a la vista en `with transaction.atomic():` cuando el test consulte la BD después de recibir un 4xx.
- **UUID vs `str` en respuestas:** comparar siempre con `str(instance.pk)`.
- **Bypass de autouse mock al testear el servicio real:** guardar `_real_metodo = MiServicio.metodo` a nivel de módulo antes de que actúe el fixture `autouse`.
- **Target de `patch()` con imports diferidos:** parchear siempre en el módulo donde el servicio/función está **definido**, nunca en el management command o worker view que lo importa dentro de la función.
- **Archivos (`FileField`):** redirigir `settings.MEDIA_ROOT` y `settings.STORAGES["default"]` a `tmp_path` con `FileSystemStorage`; usar `SimpleUploadedFile` y leer `FileResponse` con `b"".join(response.streaming_content)`.
- **Throttles y límites:** limpiar caché con `cache.clear()` (`autouse`) y probar topes bajando la constante/rate vía `monkeypatch` en lugar de crear decenas de filas.
- **Datos personales y privados:** probar explícitamente que otro usuario **y** un superusuario no ven lo personal, que editar/borrar lo ajeno da 404 y que referenciar un objeto personal ajeno da 400.
- **Campos anidados y `?query=`:** probar explícitamente el `?query={pk,relacion{campo_nuevo}}` que solicita el frontend.
- **Tests de concurrencia real:** no usar `transaction=True` si el `flush` choca con FKs cross-schema; usar `@pytest.mark.django_db` + hilos con conexión propia verificando `connection.settings_dict["NAME"].startswith("test_")` y limpiando los datos creados.

---

## 6. Regresión de N+1 (`TestQueryCount`) y consultas con `assert_constant_queries`

No afirmar un número fijo de queries (frágil y dependiente de `TENANT_LIMIT_SET_CALLS`). Comprobar que el número de queries **no escala** entre 1 fila y N filas usando `assert_constant_queries`:

```python
@pytest.mark.django_db
class TestOrderViewSet:
    class TestQueryCount:
        def test_query_count_does_not_scale_with_rows(
            self, request_factory, order_factory, assert_constant_queries
        ) -> None:
            order_factory()

            response_one, response_many = assert_constant_queries(
                lambda: _LIST_VIEW(request_factory.get()),
                lambda: order_factory(),
            )

            assert response_one.status_code == 200
            assert response_many.data["count"] == 10

            return None
```

- Si una `queryable_property` suma sobre múltiples relaciones, crear datos simultáneos con conteos distintos en **todas** las relaciones y revisar `qs.explain()` para descartar `GroupAggregate` + fan-out antes de `Limit`.
- En listados con `queryable_property`, agregar test confirmando que ninguna query de `list()` sin filtros contiene `"SELECT DISTINCT"`.

---

## 7. Velocidad de la suite y cobertura

La suite debe mantenerse rápida (referencia: ~96 s para >12k casos con `-n 6`). Reglas obligatorias al escribir tests:

1. **El costo real son las filas guardadas:** cada `BaseV3.save()` ejecuta `full_clean`, lock de `id_as_code`, `OrderedModel` y `FieldTracker`. Crear solo las filas mínimas que prueban el caso (para un límite de 20 bastan 21 filas).
2. **`parametrize` solo si cambia el escenario/estado:** si solo varía el parámetro de lectura (`limit`, `ordering`, filtros) sobre los mismos datos, usar **un test, un dataset y un bucle** incluyendo el caso en el mensaje del `assert`.
3. **No multiplicar ejes irrelevantes:** confirmar que cada eje de una rejilla afecta realmente el código evaluado y afirmar la premisa.
4. **Cero red y cero esperas reales:** parchear `time.sleep`, reintentos y clientes externos. Todo test > 1 s debe justificarlo en su docstring.
5. **Hasher MD5 y `TENANT_LIMIT_SET_CALLS=True` en tests:** fijados en `pytest_configure`. No afirmar prefijos de hash PBKDF2 ni contar `SET search_path`.
6. **`freezegun`:** congelar una vez por test, no por cada iteración de una rejilla grande.
7. **Cobertura (`pyproject.toml` `[tool.coverage]`):** medir con `pytest -n 6 --cov` (omitiendo tests, migraciones y factories). En Python 3.14 con `--cov-context=test`, usar obligatoriamente `COVERAGE_CORE=ctrace`.

---

## 8. Factories (`Factory Boy` + `BaseV3`)

Todas las factories viven en `<app>/factories/<modelo>.py` (re-exportadas en `factories/__init__.py`) y heredan de `DjangoModelFactory` de `django_general_utils.utils.factory.django`:

```python
import factory
from django_general_utils.utils.factory import Provider
from django_general_utils.utils.factory.django import DjangoModelFactory
from faker import Faker

fake = Faker()
fake.add_provider(Provider)


class OrderFactory(DjangoModelFactory):
    reference_code = factory.Sequence(lambda n: f"REF-{n:05d}")
    customer = factory.SubFactory("customers.factories.customer.CustomerFactory")
    notes = factory.LazyFunction(lambda: fake.sentence())
    is_active = True

    class Meta:
        model = "orders.Order"  # siempre como string "app.Modelo"
```

### Reglas estrictas de factories

1. **PROHIBIDO usar `Meta.django_get_or_create` en modelos `BaseV3`:** `django_get_or_create` de Factory Boy solo captura `IntegrityError` de la base de datos. Como `BaseV3.save()` invoca `full_clean()` **antes** del `INSERT`, cualquier campo `unique`, `OneToOneField` o `CheckModelRelationConstraint` (incluyendo filas creadas por señales en el `SubFactory`) lanza `ValidationError`, que `django_get_or_create` **no captura**. **Sobreescribir `_create` para buscar primero:**

```python
class OrderStatusFactory(DjangoModelFactory):
    type = factory.Iterator([value for value, _label in FIELD_TYPES])

    class Meta:
        model = "orders.OrderStatus"

    @classmethod
    def _create(cls, model_class, *args, **kwargs):
        # BaseV3 valida unicidad en full_clean() (ValidationError) antes del INSERT;
        # django_get_or_create solo captura IntegrityError, por eso se busca primero aquí.
        existing = model_class.objects.filter(type=kwargs.get("type")).first()

        if existing is not None:
            return existing

        return super()._create(model_class, *args, **kwargs)
```

2. **`skip_postgeneration_save = True` obligatorio (factory_boy 3.3+):** toda factory con hooks `@factory.post_generation` que solo ejecutan `.set()`/`.add()` o crean filas hijas (sin modificar campos propios de `self`) debe declarar `skip_postgeneration_save = True` en `Meta` para evitar un `save()` extra, señales duplicadas y `DeprecationWarning`. Si un hook sí modifica campos propios (ej. recorrer un flujo de estados paso a paso para respetar `CheckFlowStatusConstraint`), guardar explícitamente dentro del hook.
3. **`Sequence` vs `LazyFunction` vs `LazyAttribute`:**
   - `factory.Sequence`: campos únicos.
   - `factory.LazyFunction`: campos no únicos.
   - `factory.LazyAttribute`: valores dependientes de otro atributo de la misma factory.
   - `factory.SubFactory("<app>.factories.<archivo>.<Factory>")`: siempre como string path para evitar imports circulares.
   - `DjangoFile` (`django_general_utils.utils.factory.django`) para `FileField`/`ImageField`.
4. **Colisión por `OneToOneField` en tests:** cuando dos factories reciben `parent__user=user` sobre un `OneToOne`, crear el objeto intermedio una vez (`profile = profile_factory(user=user)`) y pasarlo a ambas.
5. **Hashear contraseñas y evitar colisiones en `_create`:** transformar `kwargs["password"] = make_password(...)` en `_create`; usar `create_batch()` y `to_dict(exclude=[...])` para payloads de test.
6. **Hooks `@factory.post_generation` que crean filas hijas (`with_products`, `with_subcategories`) siempre `default=False` y deterministas:** nunca crear `create_batch(random_int(...))` por defecto en cada instancia padre; si `extracted` es falso/`None` retornar `None`, y cuando se pida (`True` o `int`) usar un conteo fijo mínimo (`2`). Esto evita explosiones en cascada (ej. `Income` → `Request` → `Product` → `Category` creando cientos de filas por un solo test) y mantiene tiempos estables en `-n`.
