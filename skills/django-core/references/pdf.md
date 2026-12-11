# Generación de PDFs con WeasyPrint

Motor estándar: **WeasyPrint** (`django-weasyprint`, motor Pango/Cairo). **No usar `wkhtmltopdf`.** JavaScript **no se ejecuta** durante el renderizado.

El núcleo de diseño (template standalone, CSS base, paginación manual, formateo de números, `?preview=1`) es idéntico en todos los proyectos, y se acopla mediante dos adaptadores según la arquitectura del proyecto:
- **Adaptador API (DRF / SPA):** función pura `render_<entidad>_pdf` en `<app>/utils/<entidad>/` (nunca un Service).
- **Adaptador Monolito (HTMX / DataTables):** `WeasyTemplateResponseMixin` + `TemplateView`.

---

## 1. Núcleo compartido WeasyPrint

### Reglas del template (`<entidad>_pdf.html`)

| Regla | Detalle |
|---|---|
| **Standalone** | **Nunca usar `{% extends %}`.** Es un documento HTML completo (`<!DOCTYPE html>`). |
| **Sin JavaScript** | No incluir `<script>` — WeasyPrint no ejecuta JS. |
| **CSS base** | Importar siempre `static/pdf/css/base.css` primero (`{% static 'pdf/css/base.css' %}`). Sobrescribir variables `:root` o reglas puntuales en un `<style>` inline posterior, nunca editando `base.css` por documento. |
| **Sin prefijos `-webkit-`** | WeasyPrint usa CSS estándar (`linear-gradient`, `print-color-adjust: exact`, `@page`, `var()`, `flex`/`grid`). |
| **Paginación manual** | Iterar sobre `pages` (`page.page` 0-based). Bloque de cabecera de info solo en `{% if page.page == 0 %}`; totales y firmas solo en `{% if forloop.counter == pages|length %}`; salto de página con `{% if not forloop.last %}<div class="new-page"></div>{% endif %}` (`.new-page { page-break-before: always; }`). |
| **Números formateados (Babel)** | **Nunca** renderizar `int`/`float`/`Decimal` crudos ni usar `django.utils.formats.number_format`. Para campos del modelo usar `instance.get_<campo>_format_decimal` / `get_<campo>_format_currency`; para valores calculados en Python usar `format_decimal(valor)` de `django_general_utils.utils.formats` antes de pasar al contexto. |
| **Imágenes y estáticos** | Usar siempre `{% static %}`; `DjangoURLFetcher()` resuelve estáticos y media correctamente (incluidos estáticos con hash de `ManifestStaticFilesStorage`). |
| **Sin lógica de datos** | Toda agregación o transformación de ítems ocurre en Python antes de renderizar el template. |

### Template base de referencia

```html
{% load static %}
{% load i18n %}
<!DOCTYPE html>
<html lang="es">
<head>
    <meta charset="utf-8">
    <title>{{ title }}</title>
    <link rel="stylesheet" href="{% static 'pdf/css/base.css' %}">
    <style>
        /* Sobrescribir variables del tema si el documento lo requiere */
        /* :root { --pdf-primary: #2563eb; } */
    </style>
</head>
<body>

{% for page in pages %}
<div class="pdf-page">
    {% if page.page == 0 %}
    <table class="pdf-info-table">
        <thead>
            <tr>
                <th>
                    <span class="pdf-lbl">{% trans 'Código' %}</span>
                    <span class="pdf-val">{{ instance.id_as_code }}</span>
                </th>
                <th>
                    <span class="pdf-lbl">{% trans 'Empresa' %}</span>
                    <span class="pdf-val">{{ instance.company.name }}</span>
                </th>
            </tr>
        </thead>
    </table>
    {% endif %}

    <table class="pdf-items-table">
        <thead>
            <tr>
                <th class="th-left">{% trans 'Código' %}</th>
                <th class="th-left">{% trans 'Descripción' %}</th>
                <th>{% trans 'Cantidad' %}</th>
                <th>{% trans 'Precio' %}</th>
            </tr>
        </thead>
        <tbody>
        {% for item in page.items %}
            <tr class="{% cycle '' 'row-even' %}">
                <td class="td-code">{{ item.code }}</td>
                <td class="td-name">{{ item.name }}</td>
                <td class="td-center">{{ item.quantity }}</td>
                <td class="td-right">{{ item.unit_price }}</td>
            </tr>
        {% endfor %}
        </tbody>
        {% if forloop.counter == pages|length %}
        <tfoot>
            <tr>
                <td colspan="3" class="td-total-label">{% trans 'Total' %}:</td>
                <td class="td-total-value">{{ total }}</td>
            </tr>
        </tfoot>
        {% endif %}
    </table>

    <div class="pdf-page-num">
        {% trans 'Página' %} {{ forloop.counter }} {% trans 'de' %} {{ pages|length }}
    </div>
    <div class="pdf-footer-bar"></div>
</div>
{% if not forloop.last %}<div class="new-page"></div>{% endif %}
{% endfor %}

</body>
</html>
```

### Paginación manual (`paginate_<entidad>_items`)

La primera página tiene menor capacidad porque el bloque de información del encabezado consume espacio vertical. Si no existe bloque de info en página 0, usar el mismo límite en ambos parámetros.

```python
"""Helpers de paginación para documentos PDF."""

from typing import Any

ITEMS_FIRST_PAGE = 12
ITEMS_PER_PAGE = 18


def paginate_items(
    items: list[Any],
    first_page_limit: int = ITEMS_FIRST_PAGE,
    page_limit: int = ITEMS_PER_PAGE,
) -> list[dict]:
    """
    Divide una lista plana de ítems en páginas para el PDF.

    Siempre devuelve al menos una página (incluso si items está vacío) para que
    el template renderice el encabezado del documento.
    """
    if not items:
        return [{"page": 0, "items": []}]

    pages: list[dict] = []
    offset, page_index = 0, 0
    while offset < len(items):
        limit = first_page_limit if page_index == 0 else page_limit
        pages.append({"page": page_index, "items": items[offset : offset + limit]})
        offset += limit
        page_index += 1
    return pages
```

### Preview inline vs descarga (`?preview=1`)

| Parámetro | `Content-Disposition` | Comportamiento |
|---|---|---|
| Sin `?preview=1` | `attachment; filename="..."` | Descarga directa del archivo |
| `?preview=1` | `inline; filename="..."` | Previsualización en pestaña del navegador |

---

## 2. Adaptador A — API / DRF (función pura en `utils/<entidad>/`)

### Por qué un renderer PDF NUNCA es un Service

Un renderer PDF es un **pipeline de lectura puro**: transforma datos persistidos en HTML y luego a bytes PDF. No coordina escrituras cross-model, no llama APIs remotas ni despacha tareas asíncronas. Por eso vive siempre como **función en `<app>/utils/<entidad>/pdf_render.py`**, nunca como `XService` en `services/`. Si una descarga debe además registrar un evento o estado en BD, esa escritura vive en el modelo o en un servicio separado que el `@action` orquesta junto al render.

### Estructura de archivos

```text
<app>/
  utils/<entidad>/
    pdf_render.py           ← render_<entidad>_pdf() + helpers privados
    pdf_pagination.py       ← ITEMS_FIRST_PAGE, ITEMS_PER_PAGE, paginate_<entidad>_items()
    # Si el renderer crece (ej. block-driven): dividir por cohesión dentro del mismo paquete
    # pdf_blocks.py         ← emisores por tipo de bloque
    # pdf_preview.py        ← objetos sintéticos para preview sin BD
  templates/<app>/
    <entidad>_pdf.html      ← template standalone
  viewsets/v1/
    <modelo>.py             ← @action pdf
```

### Función `render_<entidad>_pdf`

```python
"""Helpers para renderizar PDFs de <entidad>."""

from __future__ import annotations

from typing import TYPE_CHECKING

from django.http import HttpRequest, HttpResponse
from django.template.loader import render_to_string
from django_general_utils.utils.formats import format_decimal
from django_weasyprint.utils import DjangoURLFetcher
from weasyprint import HTML

from <app>.utils.<entidad>.pdf_pagination import (
    ITEMS_FIRST_PAGE,
    ITEMS_PER_PAGE,
    paginate_items,
)

if TYPE_CHECKING:
    from <app>.models import MiModelo


def render_mi_modelo_pdf(instance: MiModelo, request: HttpRequest) -> HttpResponse:
    """
    Genera la respuesta PDF para una instancia de MiModelo.

    Soporta `?preview=1` para servir inline; por defecto devuelve attachment.
    """
    items, totals = _build_line_items(instance)
    pages = paginate_items(items, ITEMS_FIRST_PAGE, ITEMS_PER_PAGE)

    context = {
        "instance": instance,
        "pages": pages,
        "title": instance.id_as_code,
        "total": totals["total"],
    }

    html_string = render_to_string(
        "<app>/<entidad>_pdf.html",
        context,
        request=request,  # obligatorio para {% static %} y {% url %}
    )
    pdf_bytes = HTML(
        string=html_string,
        base_url=request.build_absolute_uri("/"),
        url_fetcher=DjangoURLFetcher(),
    ).write_pdf()

    disposition = "inline" if request.GET.get("preview") == "1" else "attachment"
    filename = f"Documento {instance.id_as_code}.pdf"

    response = HttpResponse(pdf_bytes, content_type="application/pdf")
    response["Content-Disposition"] = f'{disposition}; filename="{filename}"'
    return response


def _build_line_items(instance: MiModelo) -> tuple[list[dict], dict]:
    """Prepara dicts planos con números ya formateados para el template."""
    items = [
        {
            "code": row["id_as_code"],
            "name": row["name"],
            "quantity": format_decimal(row["quantity"]),
            "unit_price": format_decimal(row["unit_price"]),
        }
        for row in instance.items.select_properties("total_price").values(
            "id_as_code", "name", "quantity", "unit_price", "total_price"
        )
    ]
    totals = {"total": format_decimal(instance.total_price)}
    return items, totals
```

### `@action` en el ViewSet DRF

```python
from django.utils.translation import gettext_lazy as _
from drf_spectacular.utils import OpenApiParameter, extend_schema
from rest_framework.decorators import action

from <app>.utils.<entidad>.pdf_render import render_mi_modelo_pdf


class MiModeloViewSet(mixins.RetrieveModelMixin, GenericViewSet):
    @extend_schema(
        summary=_("Descargar PDF"),
        parameters=[
            OpenApiParameter(
                name="preview",
                location=OpenApiParameter.QUERY,
                description="Si es '1', sirve el PDF inline en el navegador.",
                required=False,
            ),
        ],
        responses={200: {"type": "string", "format": "binary"}},
    )
    @action(detail=True, methods=["get"], url_path="pdf")
    def pdf(self, request, *args, **kwargs):
        instance = self.get_object()
        return render_mi_modelo_pdf(instance, request)
```

> Para múltiples tipos de documento sobre el mismo recurso, usar `url_path=r"pdf/(?P<doc_type>[^/.]+)"` documentando `doc_type` como `OpenApiParameter.PATH` con `enum=...`.

---

## 3. Adaptador B — Monolito / HTMX (`WeasyTemplateResponseMixin + TemplateView`)

### Estructura de archivos

```text
<app>/
  views/<modelo>/pdf.py         ← <Modelo>PdfView
  paths/views/<modelo>.py       ← path("pdf/<uuid:pk>/", ..., name="<app>_<modelo>_pdf")
  templates/<modelo>/
    pdf_<tipo>.html             ← template standalone
```

### Vista basada en clases (`views/<modelo>/pdf.py`)

```python
from django.shortcuts import get_object_or_404
from django.utils.translation import gettext_lazy as _
from django.views.generic import TemplateView
from django_weasyprint.views import WeasyTemplateResponseMixin

from main.utils.views.permission import PermissionRequiredMixin
from <app>.models import MiModelo

_ITEMS_FIRST_PAGE = 10
_ITEMS_PER_PAGE = 18


class MiModeloPdfView(
    PermissionRequiredMixin,
    WeasyTemplateResponseMixin,
    TemplateView,
):
    template_name = "<app>/<modelo>/pdf_<tipo>.html"
    permission_required = ["ADM"]
    content_type = "application/pdf"
    _pdf_filename = "documento.pdf"

    @property
    def pdf_attachment(self) -> bool:
        """True → descarga directa; False → preview inline (?preview=1)."""
        return self.request.GET.get("preview") != "1"

    def get_pdf_filename(self) -> str:
        return self._pdf_filename

    def get_context_data(self, pk, **kwargs):
        # SIEMPRE pk=pk (nunca id=pk: en BaseV3 id es entero y la PK es UUID)
        instance = get_object_or_404(MiModelo, pk=pk)
        self._pdf_filename = _("Documento %s.pdf") % instance.id_as_code

        raw_items = list(instance.items.order_by("created_at"))
        pages = paginate_items(raw_items, _ITEMS_FIRST_PAGE, _ITEMS_PER_PAGE)

        return super().get_context_data(
            title=instance.id_as_code,
            instance=instance,
            pages=pages,
            **kwargs,
        )
```

### Botón en `AjaxDatatableView`

```python
def render_pdf_action(self, instance) -> str:
    return (
        f'<a href="{reverse_lazy("<app>_<modelo>_pdf", kwargs={"pk": instance.pk})}?preview=1" '
        f'target="_blank" class="btn btn-danger btn-sm" '
        f'data-bs-toggle="tooltip" data-bs-title="{_("Ver documento PDF")}">'
        f'<i class="fa-solid fa-file-pdf fa-fw"></i></a>'
    )
```

---

## 4. Checklist de PDF nuevo y rendimiento en producción

- [ ] Motor WeasyPrint (`django-weasyprint`); sin `wkhtmltopdf` ni `<script>`.
- [ ] Template standalone (sin `{% extends %}`), importa `static/pdf/css/base.css` primero, sin prefijos `-webkit-`.
- [ ] Paginación manual devolviendo siempre al menos 1 página; info en `page.page == 0`, totales/firmas en última página.
- [ ] Todos los números formateados con `get_<campo>_format_decimal` / `format_decimal()` (Babel), nunca crudos.
- [ ] Soporta `?preview=1` (`inline`) y descarga por defecto (`attachment` con `filename`).
- [ ] **Adaptador API:** función pura `render_<entidad>_pdf` en `utils/<entidad>/` (nunca Service), `render_to_string(..., request=request)`, fetcher local, `@extend_schema` con `format: binary`.
- [ ] **Adaptador Monolito:** orden de mixins `PermissionRequiredMixin, FastWeasyTemplateResponseMixin, TemplateView` (o subclase local equivalente), `get_object_or_404(..., pk=pk)`, botón DataTable con `?preview=1`, `target="_blank"` y `fa-fw`.

---

## 5. Optimización de rendimiento WeasyPrint en producción y consultas O(1)

El `DjangoURLFetcher` estándar de `django-weasyprint` **solo intercepta URLs `file://`**:

```python
if url.startswith('file:'):  # DjangoURLFetcher ignora https://cdn.miapp.cl/static/...
```

Cuando en producción/staging `STATIC_URL` apunta a un dominio CDN (`https://cdn.ejemplo.cl/static/`), `{% static %}` emite URLs HTTPS completas, causando **peticiones HTTPS externas por cada CSS, fuente y logo en cada PDF**.

### Pipeline optimizado obligatorio (`main/utils/pdf.py`)

1. **`CachedStaticURLFetcher(DjangoURLFetcher)`:**
   - Interceptar tanto `file://` como `http(s)://` cuyo host coincida con `settings.STATIC_URL` (o `localhost`/`127.0.0.1`/`testserver`) y cuya ruta empiece por el path de `STATIC_URL` (limpiando query strings `?v=...` vía `urlparse`).
   - Resolver en disco en orden seguro (verificando `candidate.is_relative_to(static_root)` contra path traversal): `Path(settings.STATIC_ROOT) / relative_path` (soporta archivos con hash de `HashedStaticStorage` sin depender del `@lru_cache` interno de `django_weasyprint`) → reverse-lookup sobre `hashed_files` → `staticfiles.finders.find()`.
   - Guardar `(bytes, content_type, file_url, mtime)` en una caché en memoria acotada (`threading.RLock`, máx ~128 entradas): hit directo sin disco en `DEBUG=False`, verificación por `mtime` en `DEBUG=True`, devolviendo siempre un `io.BytesIO(raw_bytes)` nuevo.
2. **Reutilización thread-local de `FontConfiguration` y `image_cache`:**
   - En lugar de instanciar `weasyprint.text.fonts.FontConfiguration()` en cada request, almacenar una instancia por hilo en `threading.local()`.
   - Pasar un `cache` acotado por hilo en `get_document()` (`self._options.setdefault('cache', ...)`) para evitar decodificar el logo repetidamente en procesos multithread (ej. Gunicorn `--threads`).
   - Sobrescribir `get_base_url()` para devolver `settings.WEASYPRINT_BASEURL` directamente sin llamar `request.build_absolute_uri('/')` si el setting ya está definido.
3. **Consultas O(1) antes del renderizado:**
   - Precargar instancia padre y relaciones (`select_related`, `prefetch_related`, `select_properties`).
   - Reemplazar llamadas por ítem dentro del bucle (ej. stock por ubicación, precios por cliente) por una única consulta batch antes de armar `raw_items`.
   - Unificar la hoja CSS del módulo (evitar que variantes de una misma guía apunten a rutas CSS duplicadas para maximizar hits de caché).
4. **Test obligatorio bajo `STATIC_URL` HTTPS:**
   - Verificar con `@override_settings(DEBUG=False, STATIC_URL='https://cdn.ejemplo.cl/static/')` y guardia de red activa que el PDF arranca en `%PDF-`, lee estáticos desde disco/caché sin tráfico externo y mantiene `CaptureQueriesContext` constante entre 1 y N ítems.
