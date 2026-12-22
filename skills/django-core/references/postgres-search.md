# Búsqueda en PostgreSQL (FTS, pgvector y Trigramas V2)

Esta guía cubre los **dos casos de uso canónicos** de búsqueda en PostgreSQL dentro del stack Django + DRF + `django-general-utils`. Elegir el mecanismo correcto evita escaneos secuenciales, fan-out por `JOIN` y caídas de latencia bajo concurrencia.

---

## Tabla de decisión: ¿qué caso aplica?

| Caso | Cuándo usarlo | Mecanismo | Ranking |
|---|---|---|---|
| **Caso A — FTS + semántico (tabla principal)** | Búsqueda de texto completo por palabras/raíces en español (descripciones, documentos, artículos) y/o similitud semántica con embeddings | `GeneratedField(SearchVector(..., config="spanish"))` + `GinIndex` + `PostgresSearchFilter` + `pgvector` (`HalfVectorField` + `HnswIndex`) | Sí (`SearchRank` / distancia coseno) |
| **Caso B — Parcial / trigrama (una o varias tablas)** | Buscador global (`?search=` / `AjaxDatatableView`) con coincidencias parciales, errores tipográficos, códigos, cruce de múltiples tablas sin fan-out o catálogos con códigos jerárquicos/OEM (ver § 6) | `search_queryset` / `search_related_queryset` (`.union()` por tabla) + `PostgresSearchV2Filter` + `GinIndex(opclasses=["gin_trgm_ops"])` | Sí en tabla única (`TrigramWordSimilarity` o tiers `Case`/`When`); sin ranking cross-tabla en `UNION` |

---

## Caso A — Full-Text Search (FTS) y embeddings semánticos (`pgvector`)

### 1. Full-Text Search con `GeneratedField` + `GinIndex`

Declarar un `GeneratedField` persistido físicamente en PostgreSQL (`db_persist=True`) junto con un `GinIndex`:

```python
from django.contrib.postgres.indexes import GinIndex
from django.contrib.postgres.search import SearchVector, SearchVectorField
from django.db import models
from django.db.models import GeneratedField
from django.utils.translation import gettext_lazy as _


class Opportunity(BaseV3):
    name = models.CharField(max_length=255)
    description = models.TextField(blank=True, default="")

    search_vector = GeneratedField(
        verbose_name=_("Vector de búsqueda"),
        help_text=_("Generado automáticamente desde name y description."),
        expression=(
            SearchVector("name", config="spanish", weight="A")
            + SearchVector("description", config="spanish", weight="B")
        ),
        output_field=SearchVectorField(),
        db_persist=True,  # obligatorio para que GinIndex funcione
        null=True,
        blank=True,
    )

    class Meta(BaseV3.Meta):
        indexes = [
            GinIndex(
                fields=["search_vector"],
                name="opportunity_search_gin_idx",
                fastupdate=True,
            ),
        ]
```

**Reglas de `GeneratedField`:**
- PostgreSQL actualiza la columna automáticamente en cada `INSERT`/`UPDATE`; **no dispara señales de Django**.
- Es implícitamente no editable: excluirlo de formularios y del admin (no ponerlo en `fields` editables).
- Para búsquedas sobre un solo campo, omitir `weight` y usar `SearchVector("description", config="spanish")`.

### 2. Búsqueda semántica con `pgvector` (`HalfVectorField` + `HnswIndex`)

Para similitud semántica con embeddings, declarar `HalfVectorField` (media precisión — mitad de espacio en disco y RAM que `VectorField`) con `editable=False` y un índice `HnswIndex`:

```python
from pgvector.django import HalfVectorField, HnswIndex


class Opportunity(BaseV3):
    description_embedding = HalfVectorField(
        verbose_name=_("Embedding de descripción"),
        help_text=_("Vector semántico generado desde la descripción."),
        dimensions=1536,  # 1536 para texto largo; 512 para nombres cortos
        null=True,
        blank=True,
        default=None,
        editable=False,
    )

    class Meta(BaseV3.Meta):
        indexes = [
            HnswIndex(
                name="opportunity_desc_hnsw_idx",
                fields=["description_embedding"],
                m=16,
                ef_construction=64,
                opclasses=["halfvec_cosine_ops"],
            ),
        ]
```

**Convenciones de dimensiones:**
- `1536`: textos largos (descripciones extensas, chunks de documentos, bases de conocimiento).
- `512`: textos cortos (nombres de productos, ítems de catálogo).

### 3. Trampa crítica: `ORDER BY` por distancia + `HnswIndex` oculta filas `NULL`

Un índice `HnswIndex` **no almacena vectores `NULL`**. Si una consulta ordena por distancia coseno desnuda (`ORDER BY description_embedding <=> %s`), PostgreSQL puede elegir recorrer el índice HNSW (decisión que depende de las estadísticas de la tabla y cambia de forma intermitente). Cuando lo hace, **toda fila con vector `NULL` desaparece del resultado**, aunque el `WHERE` la hubiera aceptado por otro brazo de un `OR` (por ejemplo, `Q(distance__lt=threshold) | Q(pk__in=matched_by_lines)`).

**Regla:**
- En una búsqueda pura de vecinos más cercanos, filtrar explícitamente `embedding__isnull=False`.
- En una búsqueda híbrida o con `OR` que deba incluir filas sin embedding, ordenar **siempre** con `Coalesce(distance, Value(2.0))` (la distancia coseno máxima es `2.0`, por lo que los `NULL` quedan al final y el planificador no usa el índice HNSW para recortar resultados):

```python
from django.db.models import Q, Value
from django.db.models.functions import Coalesce
from pgvector.django import CosineDistance

qs = (
    Opportunity.objects.annotate(
        distance=CosineDistance("description_embedding", query_vector),
    )
    .filter(Q(distance__lt=0.35) | Q(pk__in=matched_pks))
    .order_by(Coalesce("distance", Value(2.0)))
)
```

> **Test de regresión obligatorio:** para reproducir este bug de forma determinista en pytest (sin depender de las estadísticas de la tabla), forzar el uso del índice dentro de una transacción con `cursor.execute("SET LOCAL enable_seqscan = off")`.

### 4. Persistencia de embeddings sin re-disparar señales

Guardar siempre el vector mediante `QuerySet.update()` y nunca con `instance.save()`, para evitar bucles infinitos con señales `post_save`:

```python
def save_embedding(instance: Opportunity, vector: list[float]) -> None:
    """Persiste el vector semántico sin disparar señales ni full_clean()."""
    instance.description_embedding = vector
    Opportunity.objects.filter(pk=instance.pk).update(description_embedding=vector)
```

### 5. `PostgresSearchFilter` en ViewSets DRF (FTS + filtros)

En ViewSets DRF que combinan filtros, búsqueda y ordenamiento, respetar siempre el orden de `filter_backends`:

```python
from django_general_utils.utils.drf.filters import (
    BackendFilter,
    OrderingFilter,
    PostgresSearchFilter,
)

class OpportunityViewSet(mixins.ListModelMixin, GenericViewSet):
    filter_backends = [BackendFilter, PostgresSearchFilter, OrderingFilter]
    # Filtros planos primero → búsqueda en medio → OrderingFilter siempre al final
```

---

## Caso B — Búsqueda parcial y trigramas multi-tabla sin fan-out (V2)

### Por qué NO usar el motor V1 (`PostgresSearch` clásico) en código nuevo

El motor V1 anota `TrigramSimilarity`, `TrigramWordSimilarity`, `icontains` e `istartswith` como columnas calculadas sobre **todas** las filas y luego filtra por `Greatest(...)`. En producción esto genera tres problemas severos (caso real medido sobre ~26.000 filas con `JOIN` a 4 tablas: **70–100 s** en V1 → **~450 ms** en V2):

1. **Sin índice usable:** el filtro final cae sobre una columna `rank` calculada, impidiendo que PostgreSQL use un `GinIndex`.
2. **Cómputo duplicado/triplicado:** reutilizar la misma lista en `search_trigram_fields`, `search_icontains_fields` y `search_fields_bonus_rank_startswith` evalúa cada campo hasta tres veces por fila.
3. **`OR` entre tablas unidas por `JOIN`:** PostgreSQL no puede anclar un `OR` cross-tabla a un único índice y materializa el `JOIN` completo antes de filtrar; si alguna relación es `1→N`, además multiplica filas (fan-out) en toda búsqueda.

### 1. Elegir entre `search_queryset` y `search_related_queryset`

Ambos helpers viven en `main/utils/search.py`. La pregunta decisiva es:

> **¿Todos los campos buscables pertenecen a una sola tabla?**

| Aspecto | `search_queryset` | `search_related_queryset` |
|---|---|---|
| Cuándo usar | Campos propios del modelo, o vía FK hacia **una sola** tabla relacionada | Campos repartidos en **2 o más** tablas relacionadas distintas |
| Mecanismo | Un único `Q()` con `OR` (trigram + `icontains`) + ranking por `TrigramWordSimilarity` | Un grupo independiente por tabla, subconsultas de `pk` combinadas con `.union()` |
| Ranking por relevancia | Sí (`-order_rank`) | No (preserva el orden del queryset base; rankear cross-tabla destruiría el rendimiento) |

#### `search_queryset` (una sola tabla)

```python
from main.utils.search import search_queryset


class ProductAjaxDatatableView(PermissionRequiredMixin, AjaxDatatableView):
    model = Product

    def filter_queryset_all_columns(self, search_value, queryset):
        return search_queryset(
            queryset,
            search_terms=search_value,
            trigram_fields=["name", "full_code"],
            icontains_fields=["external_codes"],
        )
```

Internamente filtra con `__trigram_similar` / `__trigram_word_similar` y aplica fallback automático a `__icontains` cuando `len(search_terms) <= 3` (la matemática de trigramas pierde efectividad con términos muy cortos).

#### `search_related_queryset` (múltiples tablas sin fan-out)

```python
from main.utils.search import search_related_queryset


class SaleAjaxDatatableView(PermissionRequiredMixin, AjaxDatatableView):
    model = Sale

    def filter_queryset_all_columns(self, search_value, queryset):
        return search_related_queryset(
            queryset,
            search_terms=search_value,
            groups=[
                {"trigram_fields": ["id_as_code"], "icontains_fields": ["id"]},
                {"trigram_fields": ["user__first_name", "user__last_name"]},
                {"trigram_fields": ["cart__client__business_name", "cart__client__dni"]},
                {
                    "trigram_fields": [
                        "sale_products__product__name",
                        "sale_products__product__full_code",
                        "sale_products__product__description",
                    ]
                },
            ],
        )
```

**Reglas críticas de `search_related_queryset`:**
- **Agrupar estrictamente por tabla:** todos los campos de un mismo `group` deben pertenecer a la **misma** tabla relacionada (PostgreSQL combina `OR` intra-tabla con `BitmapOr` sobre índices GIN). Mezclar dos tablas en un mismo grupo reintroduce el problema de V1.
- **`.order_by()` limpio en cada rama:** cada subconsulta debe ejecutarse como `queryset.filter(group_filter).order_by().values("pk")` antes del `.union()`. Sin `.order_by()` vacío, cada rama hereda `Meta.ordering` y ordena todas sus filas antes de la unión (trabajo desperdiciado; el orden final lo aplica `queryset.filter(pk__in=matched_pks)`).

### 2. Qué va en `trigram_fields` vs `icontains_fields`

Los lookups `__trigram_similar` y `__trigram_word_similar` **solo existen en `CharField` y `TextField`** (incluye `RichTextField`). Poner otro tipo de campo en `trigram_fields` lanza `FieldError` en tiempo de búsqueda.

| Tipo de campo | Ejemplo | Dónde declararlo |
|---|---|---|
| `CharField` / `TextField` / `RichTextField` | `name`, `full_code`, `description` | `trigram_fields` |
| `id_as_code` (`BaseV3`) | `id_as_code` (columna `CharField` real, no `queryable_property`) | `trigram_fields` |
| `IntegerField` / `PositiveBigIntegerField` (incluye `.id` de `BaseV3`) | `id`, `number`, `quantity` | `icontains_fields` |
| `ArrayField` | `external_codes` | `icontains_fields` |

> Un `GinIndex(opclasses=["gin_trgm_ops"])` en una columna de texto acelera tanto `__trigram_*` como `__icontains` (`ILIKE`).

### 3. Índices GIN trigram y migraciones

Todo campo en `trigram_fields` requiere su índice GIN para lograr la aceleración real (sin él funciona, pero hace `Seq Scan`):

```python
from django.contrib.postgres.indexes import GinIndex


class Product(BaseV3):
    class Meta(BaseV3.Meta):
        indexes = [
            GinIndex(
                fields=["name"],
                name="product_name_trgm",  # <= 30 caracteres y único en el proyecto
                opclasses=["gin_trgm_ops"],
            ),
        ]
```

**Reglas obligatorias de índice y migración:**
1. **Nombre ≤ 30 caracteres** (`Index.max_name_length` de Django) y **único globalmente** en todo el proyecto. Convención: `<modelo_abreviado>_<campo>_trgm`.
2. **Dependencia obligatoria a la migración de `TrigramExtension()`:** toda migración que agregue un `GinIndex(opclasses=["gin_trgm_ops"])` debe declarar en `dependencies` la migración del proyecto que instala `pg_trgm` (por ejemplo `("authentication", "0002_install_trigram")`). Sin ella, `migrate` falla en entornos limpios con:
   ```text
   ProgrammingError: operator class "gin_trgm_ops" does not exist for access method "gin"
   ```
3. **Tests con `--no-migrations`:** cuando `pytest` corre con `--no-migrations`, se salta el grafo de migraciones (incluida `TrigramExtension()`). Para evitar el mismo `ProgrammingError`, instalar `CREATE EXTENSION IF NOT EXISTS pg_trgm;` en `template1` desde `conftest.py::pytest_sessionstart` antes de crear la base de test.
4. **No agregar índices a modelos legacy** en retirada: dejarlos sin índice o quitar el campo de la búsqueda con aprobación del negocio.

### 4. DRF: `PostgresSearchV2Filter`

En ViewSets DRF usar el wrapper del proyecto `PostgresSearchV2Filter` (en `main/utils/drf/filters.py`), que delega en `search_queryset`:

```python
from main.utils.drf.filters import PostgresSearchV2Filter


class ProductViewSet(mixins.ListModelMixin, GenericViewSet):
    queryset = Product.objects.all()
    filter_backends = [BackendFilter, PostgresSearchV2Filter, OrderingFilter]
    search_trigram_fields = ["name", "full_code"]
    search_icontains_fields = ["external_codes"]
```

**Dos trampas críticas en DRF:**
- **NO usar `search_version = "V2"` nativo de `PostgresSearchFilter`** si existen campos no-trigram (`ArrayField`, enteros): llama directo al motor V2 de la librería sin fallback `icontains` y lanza `FieldError` al buscar.
- **Atributo correcto: `search_trigram_fields`, NUNCA `search_fields`.** `search_fields` pertenece a `rest_framework.filters.SearchFilter`. Si un ViewSet declara `search_fields` usando `PostgresSearchFilter` o `PostgresSearchV2Filter`, la búsqueda queda como un **no-op silencioso** sin error.

### 5. Eliminar `.distinct()` residuales tras migrar a V2

Las vistas migradas desde V1 solían llevar `.distinct()` en `filter_queryset` para paliar el fan-out de `JOIN`s. Como `search_queryset` y `search_related_queryset` ya no duplican filas, dejar ese `.distinct()` obliga a que el `COUNT(*)` de paginación ejecute `SELECT COUNT(*) FROM (SELECT DISTINCT ...)` en **cada** página (caso real medido: **430 ms de 927 ms totales** en una tabla de 47k filas sin búsqueda).

Verificar antes de retirarlo:

```python
# Deben coincidir sin búsqueda y con una búsqueda amplia
assert qs.count() == qs.distinct().count()
assert qs_searched.count() == qs_searched.distinct().count()
```

### 6. Búsqueda jerárquica por código de catálogo (sin dilución por promedio)

En catálogos de productos donde coexisten códigos jerárquicos cortos y hermanos más largos con el mismo prefijo (ej. `10.02.100` frente a `10.02.1003`), códigos de barras y códigos externos/OEM en `ArrayField`:

- **Problema de promedios planos (`sum / fields_to_sum`) y sumas trigram:** dividir entre campos evaluados o sumar similitudes de nombre/OEM hace que un código hermano más largo o un registro con más columnas no nulas obtenga mayor puntaje que la coincidencia exacta.
- **Solución — jerarquía estricta por niveles (`Case`/`When`) + desempate por longitud:**
  1. Clasificar en un `IntegerField` (`search_match_tier`) de mayor a menor prioridad: código exacto (`100`) → código de barras exacto (`95`) → código externo exacto (`90`) → prefijo de código (`85`) → código contiene (`80`) → externo contiene (`75`) → barras contiene (`72`) → nombre empieza con (`65`) → nombre contiene (`60`) → coincidencia de todos los términos entre nombre/marca/código (`55`) → marca (`45`) → similitud trigram difusa (`20`).
  2. Anotar un `search_tiebreaker` (`FloatField`) y ordenar en forma descendente conjunta: `order_by("-search_match_tier", "-search_tiebreaker", code_field, "name")`. Para los niveles de código (`>= 72`), usar `-Cast(Length(code_field), FloatField())` (al ordenar descendente, los códigos más cortos quedan primero); para texto/difuso, usar la suma de `TrigramSimilarity` + `TrigramWordSimilarity` (mayor similitud primero).
- **Reglas técnicas obligatorias en esta arquitectura:**
  - **Normalización de códigos:** aceptar entrada sin separadores (`1002100` → `10.02.100`) o con guiones/espacios (`10-02-100`, `10 02 100`), y limpiar `-`, `.`, `/`, `_` y espacios sobre códigos externos.
  - **Tipos homogéneos en `Replace`:** al encadenar `Replace(Cast(F(...), TextField()), ...)` en Django, declarar explícitamente `output_field=TextField()` en cada `Value` y cada `Replace` para evitar `FieldError: Expression contains mixed types`.
  - **Delimitadores exactos en `ArrayField::text`:** al detectar coincidencia exacta de elemento mediante `iregex` sobre el array casteado a texto, escapar siempre el término con `re.escape(...)` (evita que `.` en códigos como `10.02.100` actúe como comodín o que `(`, `[`, `+` disparen `DataError` en PostgreSQL) y acotar estrictamente a `{`, `}`, `,` y `"` (`(^|[{",])...([}",]|$)`), **nunca** incluir espacio `' '` para no clasificar un prefijo de un código con espacios internos como coincidencia exacta.
  - **Acentos y trigramas:** cuando PostgreSQL no cuente con `UnaccentExtension()` (`unaccent`), normalizar tildes en Python (`unicodedata.normalize('NFKD', ...)`) combinando el término normalizado con el término original o con comparación normalizada en BD (ya que `ILIKE` no iguala texto acentuado en BD contra texto sin tilde). Limitar `trigram_similar` de códigos a entradas con formato de código numérico para no arrastrar ruido en códigos OEM alfanuméricos, y usar `trigram_strict_word_similar` (`<<%`) como complemento indexado por GIN.
  - **Ámbitos explícitos (`scope`) y punto único de verdad:** exponer ámbitos (`all`, `code`, `name`, `external`) desde un único servicio reutilizable en catálogo web, endpoint DRF/autocompletado y columnas buscables de `AjaxDatatableView` (p. ej. `rank_exact=True` en filtros de columna código). En el frontend de autocompletado, seleccionar el código único (`code`), no el nombre descriptivo.

---

## Checklist al implementar o migrar búsqueda

- [ ] Caso elegido según tabla de decisión: **Caso A** (FTS + semántico) o **Caso B** (trigrama parcial V2).
- [ ] **Caso A:** `GeneratedField(..., db_persist=True)` + `GinIndex`; en `pgvector`, `HalfVectorField(..., editable=False)` + `HnswIndex(opclasses=["halfvec_cosine_ops"])`.
- [ ] **Caso A (`pgvector`):** si hay `OR` con otra condición, ordenar por `Coalesce(distance, Value(2.0))` y cubrir con test usando `SET LOCAL enable_seqscan = off`; persistir vectores con `QuerySet.update()`.
- [ ] **Caso B:** campos de una tabla → `search_queryset`; 2+ tablas → `search_related_queryset` con `groups` agrupados estrictamente por tabla y `.order_by()` limpio por rama.
- [ ] **Caso B:** solo `CharField`/`TextField`/`RichTextField`/`id_as_code` en `trigram_fields`; enteros/`.id`/`ArrayField` en `icontains_fields`.
- [ ] **Caso B:** `GinIndex(opclasses=["gin_trgm_ops"])` con nombre ≤ 30 caracteres, único en el proyecto y migración dependiendo de `TrigramExtension()`.
- [ ] **Caso B (DRF):** usar `PostgresSearchV2Filter` + `search_trigram_fields` (nunca `search_fields`).
- [ ] **Catálogos con códigos jerárquicos / OEM:** usar ranking jerárquico estricto por niveles (`Case`/`When`) + desempate por longitud desde un servicio único compartido entre catálogo, DRF y `AjaxDatatableView`, con selección por código en autocompletado y ámbitos explícitos (`scope`) cuando corresponda.
- [ ] Revisar y quitar cualquier `.distinct()` residual innecesario tras migrar.
- [ ] Validar el impacto real bajo concurrencia y con `CaptureQueriesContext` (ver [eager-loading-and-perf.md](eager-loading-and-perf.md)).
