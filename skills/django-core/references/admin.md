# Django Admin — Convenciones y Patrones

## 1. Estructura y registro

Un archivo por modelo bajo `<app>/admin/<modelo>.py`, re-exportado en `<app>/admin/__init__.py`. Usar siempre el decorador `@admin.register(Model)`:

```python
# orders/admin/order.py
from django.contrib import admin

from orders.models import Order


@admin.register(Order)
class OrderAdmin(admin.ModelAdmin):
    list_display = ("id_as_code", "reference_code", "status", "is_active", "created_at")
    list_select_related = ("status", "customer", "created_by")
    date_hierarchy = "created_at"
    search_fields = ("pk", "id_as_code", "reference_code", "customer__name")
    autocomplete_fields = ("customer", "status")
    readonly_fields = (
        "id_as_code",
        "created_at",
        "updated_at",
        "stopped_at",
        "created_by",
        "updated_by",
    )
    fieldsets = (
        (
            None,
            {
                "fields": (
                    "id_as_code",
                    "reference_code",
                    "customer",
                    "status",
                    "is_active",
                )
            },
        ),
        (
            "Auditoría",
            {
                "classes": ("collapse",),
                "fields": (
                    "created_at",
                    "updated_at",
                    "stopped_at",
                    "created_by",
                    "updated_by",
                ),
            },
        ),
    )
```

---

## 2. Reglas obligatorias para todo `ModelAdmin`

- **`readonly_fields` con campos `BaseV3`:** incluir siempre `"id_as_code"`, `"created_at"`, `"updated_at"`, `"stopped_at"`, `"created_by"`, `"updated_by"`.
- **Fieldset `"Auditoría"` colapsable al final:** obligatorio en todos los admins con vista de detalle.
- **Títulos de fieldsets en español plano, SIN `gettext_lazy` (`_()`):** el admin es una herramienta interna y no requiere traducción (`"Auditoría"`, `"Búsqueda Inteligente"`, etc.).
- **`search_fields` siempre inicia con `("pk", "id_as_code")`:** agregar después campos propios o por relación `__` (`"customer__tax_id"`).
- **`list_select_related` obligatorio** cuando `list_display` muestra campos de FKs (evita N+1 en el listado).
- **`date_hierarchy = "created_at"`** en modelos con historial temporal.
- **`autocomplete_fields`** para FKs hacia modelos con alto volumen (el admin destino debe declarar `search_fields`).
- **`filter_horizontal`** para relaciones `ManyToManyField`.
- **Agrupar campos en la misma fila:** usar tupla anidada dentro de `"fields"` (ej. `("color", "color_preview")`).
- **Fieldsets técnicos:** pueden incluir `"description"` en español explicando el bloque, siempre con `"classes": ("collapse",)`.

---

## 3. Permisos de protección y modelos de solo lectura

### Modelos de audit trail / historial (creados automáticamente por señales)

Deshabilitar alta y edición manual:

```python
@admin.register(OrderStatusHistory)
class OrderStatusHistoryAdmin(admin.ModelAdmin):
    date_hierarchy = "created_at"
    list_select_related = ("order", "from_status", "to_status")
    readonly_fields = (
        "id_as_code",
        "order",
        "from_status",
        "to_status",
        "created_at",
        "updated_at",
        "created_by",
        "updated_by",
    )

    def has_add_permission(self, request):
        # El historial se genera automáticamente por señal; no se crea manualmente.
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        # Obligatorio en tablas append-only de auditoría o entregas de webhooks.
        return False
```

- **Credenciales y tokens:** en cualquier admin de tokens API/MCP/OAuth, excluir siempre `token_hash` (y todo material secreto) tanto de `fields`/`fieldsets` como de `readonly_fields` y `list_display`.

### Modelos protegidos del sistema (`has_delete_permission`)

Para catálogos o estados protegidos (ej. subclases de `SystemProtectedStatusModel` con `is_system=True`), ocultar la eliminación en el admin mediante `has_delete_permission` además de la validación irrevocable en `Model.delete()`:

```python
@admin.register(OrderStatus)
class OrderStatusAdmin(admin.ModelAdmin):
    def has_delete_permission(self, request, obj=None):
        if obj is not None and obj.is_system:
            return False

        return super().has_delete_permission(request, obj=obj)
```

> El campo `is_system` se expone únicamente en el admin de Django (nunca en `ModelForm`s de la aplicación).

---

## 4. Inlines de solo lectura

```python
class OrderStatusHistoryInline(admin.TabularInline):
    """Inline de solo lectura que muestra el historial cronológico de estados."""

    model = OrderStatusHistory
    extra = 0
    can_delete = False
    show_change_link = False
    fields = ("id_as_code", "from_status", "to_status", "created_by", "created_at")
    readonly_fields = ("id_as_code", "from_status", "to_status", "created_by", "created_at")
    ordering = ("created_at",)

    def has_add_permission(self, request, obj=None):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        # Obligatorio en tablas append-only de auditoría o entregas de webhooks.
        return False
```

- **Credenciales y tokens:** en cualquier admin de tokens API/MCP/OAuth, excluir siempre `token_hash` (y todo material secreto) tanto de `fields`/`fieldsets` como de `readonly_fields` y `list_display`.

- Siempre `extra = 0` para no renderizar filas vacías.
- En audit trails: `can_delete = False`, `show_change_link = False` y `ordering = ("created_at",)`.

---

## 5. Conteos en `list_display` sin N+1 (`get_queryset` + `annotate`)

**Nunca** llamar `obj.related.count()` dentro de un método de `list_display`. Anotar en `get_queryset` con prefijo `_` y conectar `ordering` en `@admin.display`:

```python
def get_queryset(self, request):
    from django.db.models import Count

    return (
        super()
        .get_queryset(request)
        .annotate(_orders_count=Count("orders", distinct=True))
    )


@admin.display(description="Órdenes", ordering="_orders_count")
def orders_count(self, obj) -> int:
    return getattr(obj, "_orders_count", 0)
```

---

## 6. Métodos `@admin.display` y widgets especiales

### Previsualización de color (`color` hex)

- `colored_name`: para `list_display` y `list_display_links` (círculo de color + nombre con `format_html`, fallback `obj.color or "#6B7280"`).
- `color_preview`: para `readonly_fields` y el fieldset de detalle junto a `"color"` (`("color", "color_preview")`).

```python
from django.utils.html import format_html


@admin.display(description="Nombre", ordering="name")
def colored_name(self, obj) -> str:
    return format_html(
        '<span style="display:inline-block;width:12px;height:12px;border-radius:50%;'
        'background:{color};margin-right:6px;vertical-align:middle;"></span>{name}',
        color=obj.color or "#6B7280",
        name=obj.name,
    )


@admin.display(description="Vista previa")
def color_preview(self, obj) -> str:
    return format_html(
        '<div style="width:80px;height:30px;border-radius:4px;background:{color};'
        'border:1px solid #ccc;display:inline-block;"></div>&nbsp;<code>{color}</code>',
        color=obj.color or "#6B7280",
    )
```

### Indicadores booleanos, texto truncado y vectores/embeddings

- **Booleano con ícono ✓/✗:** `@admin.display(boolean=True, description="FTS generado")`.
- **Texto largo en listado:** `text_preview` truncado a 80 caracteres (`f"{text[:80]}…" if len(text) > 80 else text`).
- **Vectores (`HalfVectorField`/`VectorField`):** exponer `has_embedding` (`boolean=True`) en `list_display` y `embedding_preview` (primeros 8 floats + cantidad restante, con `mark_safe` + `# noqa: S308` solo sobre valores numéricos formateados) en `readonly_fields` dentro de un fieldset colapsado. No incluir el `GeneratedField` `search_vector` crudo en formularios.

### `ArrayField` con `CheckboxSelectMultiple`

Django no renderiza checkboxes para `ArrayField` por defecto. Sobreescribir el form del admin con `forms.MultipleChoiceField` (no `TypedMultipleChoiceField`), `widget=forms.CheckboxSelectMultiple`, `required=False` y `choices=FIELD_*` importado desde `choices_field/`:

```python
from django import forms


class CategoryAdminForm(forms.ModelForm):
    display_in = forms.MultipleChoiceField(
        choices=FIELD_DISPLAY_IN,
        widget=forms.CheckboxSelectMultiple,
        required=False,
        label="Mostrar en",
        help_text="Selecciona las secciones donde debe aparecer.",
    )

    class Meta:
        model = Category
        fields = "__all__"
```

---

## 7. Checklist de admin nuevo

- [ ] Registrado con `@admin.register(Model)` en `<app>/admin/<modelo>.py` y re-exportado en `admin/__init__.py`.
- [ ] `readonly_fields` incluye `id_as_code`, `created_at`, `updated_at`, `stopped_at`, `created_by`, `updated_by`.
- [ ] Fieldset `"Auditoría"` colapsable al final (título en español plano, sin `_()`).
- [ ] `search_fields` comienza con `("pk", "id_as_code")`.
- [ ] `list_select_related` cubre FKs mostradas en `list_display`.
- [ ] Conteos de relaciones anotados en `get_queryset` con prefijo `_`, nunca `.count()` por fila.
- [ ] Audit trails y modelos *append-only* de auditoría/entregas bloquean `has_add_permission`, `has_change_permission` y `has_delete_permission`; admins de tokens excluyen `token_hash`; modelos protegidos implementan `has_delete_permission`.
- [ ] Todos los inlines llevan `extra = 0`.
