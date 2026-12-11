# Vistas, Formularios y Checklist de Módulo CRUD

## MRO de mixins y permisos (deny-by-default)

`PermissionRequiredMixin` va **siempre primero** en el MRO y usa `validate_permission = True` por defecto (deny-by-default). Toda vista declara explícitamente `permission_required = [...]`; solo se establece `validate_permission = False` cuando la vista es intencionalmente pública para cualquier usuario autenticado (solo login).

```python
# ListView (usa HtmxTemplateMixin si sirve partial reutilizable)
class ItemListView(PermissionRequiredMixin, HtmxTemplateMixin, TemplateView):
    permission_required = ['ADM']
    template_name = '<app>/item/list/complete.html'
    htmx_template_name = '<app>/item/list/partial.html'


# CreateView / UpdateView — PROHIBIDO usar HtmxTemplateMixin
class ItemCreateView(PermissionRequiredMixin, CreateView):
    model = Item
    permission_required = ['ADM']
    form_class = ItemForm
    template_name = '<app>/item/create/complete.html'
    success_url = reverse_lazy('<app>_item_list')


class ItemUpdateView(PermissionRequiredMixin, UpdateView):
    model = Item
    permission_required = ['ADM']
    form_class = ItemUpdateForm
    template_name = '<app>/item/update/complete.html'
    success_url = reverse_lazy('<app>_item_list')
```

> **Regla estricta:** `CreateView` y `UpdateView` **nunca** heredan de `HtmxTemplateMixin` ni tienen `partial.html`. Siempre se abren con `<a href>` (full page load), envían por POST nativo, redirigen con `HttpResponseRedirect` y declaran `data-module="ItemCreateView"` / `data-module="ItemUpdateView"` en `complete.html`.

---

## Child forms (formsets inline con HTMX)

### Extracción de prefijos con `rsplit('-', 1)[0]`

Django nombra los inputs con prefijo como `<prefix>-<field>`. Cuando los registros usan UUIDs como PK (`BaseV3`), el prefijo suele contener guiones. Cortar por el primer guión (`key.split('-')[0]`) trunca el UUID y provoca un HTTP 500. Usar siempre el helper del proyecto (`child_prefix_POST()` / `get_prefix_form`), que recorta por el **último** guión (`rsplit('-', 1)[0]`) preservando el orden del DOM.

### `CreateView` con child forms y guardián mínimo

```python
class OrderCreateView(PermissionRequiredMixin, CreateView):
    model = Order
    permission_required = ['ADM']
    form_class = OrderForm
    template_name = '<app>/order/create/complete.html'
    success_url = reverse_lazy('<app>_order_list')
    child_prefix = 'child-'

    def get_child_forms(self):
        if self.request.method == 'POST':
            return [
                OrderItemForm(self.request.POST, self.request.FILES, prefix=p)
                for p in self.child_prefix_POST()
            ]
        return [OrderItemForm(prefix=f'{self.child_prefix}1')]

    def get_context_data(self, **kwargs):
        context = super().get_context_data(**kwargs)
        context['child_forms'] = self.get_child_forms()
        return context

    def form_valid(self, form):
        context = self.get_context_data()
        child_forms = context['child_forms']

        if not child_forms:
            messages.error(self.request, 'Debe haber al menos un ítem.')
            return self.render_to_response(context)

        if not all(cf.is_valid() for cf in child_forms):
            return self.render_to_response(context | {'child_forms': child_forms})

        self.object = form.save()
        for cf in child_forms:
            child = cf.save(commit=False)
            child.order = self.object
            child.save()

        messages.success(self.request, f'<b>{self.object}</b> creado correctamente.')
        return HttpResponseRedirect(self.get_success_url())
```

### `UpdateView` con mapeo PK → instancia y soporte de eliminación

El `UpdateView` mapea cada instancia existente por PK (`{{ form.prefix }}-pk` en `child_form.html`), evitando errores de desfase cuando el usuario borra filas intermedias:

```python
class OrderUpdateView(PermissionRequiredMixin, UpdateView):
    model = Order
    permission_required = ['ADM']
    form_class = OrderUpdateForm
    template_name = '<app>/order/update/complete.html'
    success_url = reverse_lazy('<app>_order_list')
    child_prefix = 'child-'

    def get_child_forms(self):
        existing = {str(c.pk): c for c in self.object.items.order_by('created_at')}

        if self.request.method == 'POST':
            return [
                OrderItemForm(
                    self.request.POST,
                    self.request.FILES,
                    instance=existing.get(self.request.POST.get(f'{prefix}-pk')),
                    prefix=prefix,
                )
                for prefix in self.child_prefix_POST()
            ]

        return [
            OrderItemForm(instance=obj, prefix=f'{self.child_prefix}{i + 1}')
            for i, obj in enumerate(existing.values())
        ] or [OrderItemForm(prefix=f'{self.child_prefix}1')]

    def form_valid(self, form):
        context = self.get_context_data()
        child_forms = context['child_forms']

        if not child_forms:
            messages.error(self.request, 'Debe haber al menos un ítem.')
            return self.render_to_response(context)

        if not all(cf.is_valid() for cf in child_forms):
            return self.render_to_response(context | {'child_forms': child_forms})

        try:
            self.object = form.save()
        except ValidationError as exc:
            for field, errors in exc.error_dict.items():
                form.add_error(field if field in form.fields else None, errors)
            return self.form_invalid(form)

        submitted_pks = {
            self.request.POST.get(f'{cf.prefix}-pk')
            for cf in child_forms
            if self.request.POST.get(f'{cf.prefix}-pk')
        }
        self.object.items.exclude(pk__in=submitted_pks).delete()

        for cf in child_forms:
            child = cf.save(commit=False)
            child.order = self.object
            child.save()

        messages.success(self.request, f'<b>{self.object}</b> actualizado correctamente.')
        return HttpResponseRedirect(self.get_success_url())
```

### Vista HTMX para agregar un child form

```python
class OrderChildFormView(PermissionRequiredMixin, View):
    permission_required = ['ADM']

    def get(self, request, *args, **kwargs):
        prefix = f'child-{int(timezone.now().timestamp())}'
        return TemplateResponse(
            request,
            '<app>/order/create/child_form.html',
            {'form': OrderItemForm(prefix=prefix)},
        )
```

---

## Formularios y renderizado con `django_bootstrap5`

Si create y update comparten exactamente los mismos campos, definir un único `ModelForm` y re-exportarlo para update:

```python
# <app>/forms/item/create.py
class ItemForm(ModelForm):
    class Meta:
        model = Item
        fields = ('name', 'description')

# <app>/forms/item/update.py
from <app>.forms.item.create import ItemForm as ItemUpdateForm
```

### Reglas de template

- `<form action="" method="post" novalidate>` (`novalidate` delega la validación al servidor y `django_bootstrap5` muestra los errores por campo).
- Contenedor `<div class="row g-3">`; footer de acciones con `d-flex justify-content-between mt-4` ("Volver" a la izquierda, "Guardar" a la derecha).
- Usar `addon_before` con íconos FontAwesome solo cuando aporta contexto visual claro (usuario, email, contraseña).
- **Campos que NO se renderizan con `{% bootstrap_field %}` solo:**
  - `ForeignKey` / `ManyToManyField` → `<select>` manual + Select2 AJAX (ver [select2.md](select2.md)).
  - `ResizedImageField` → `{% include 'partials/image_dropzone.html' with field=form.image %}`.
  - `RichTextField` → `{% bootstrap_field %}` + inicialización manual de CKEditor en `init(content)` (o `<script>` inline en modales).

---

## Formularios con imagen (Dropzone.js)

Todo `<form>` que suba archivos lleva `enctype="multipart/form-data"`. `Dropzone.autoDiscover = false` siempre antes de instanciar. Guardar la instancia en `el._dz` para destruirla limpiamente en `destroy()`.

### Variante 1 — Imagen única (`ResizedImageField`)

```html
{# create/complete.html #}
{% include 'partials/image_dropzone.html' with field=form.image %}

{# update/complete.html #}
{% include 'partials/image_dropzone.html' with field=form.image current_image=object.image.url %}
```

```javascript
function _initDropzone(content) {
    Dropzone.autoDiscover = false;
    content.find('[data-image-dropzone]').each(function () {
        const el = this;
        if (el._dz) return;

        const inputName = el.getAttribute('data-image-dropzone');
        const currentImage = el.getAttribute('data-current-image') || null;
        const input = document.getElementById('id_' + inputName);

        el._dz = new Dropzone(el, {
            url: '/',
            autoProcessQueue: false,
            maxFiles: 1,
            acceptedFiles: 'image/*',
            maxFilesize: 5,
            addRemoveLinks: true,
            dictRemoveFile: 'Quitar',
            dictFileTooBig: 'El archivo es demasiado grande. Máximo: 5 MB.',
            dictInvalidFileType: 'Solo se permiten imágenes.',
            dictMaxFilesExceeded: 'Solo se puede subir una imagen.',
            dictDefaultMessage: '<i class="fa-solid fa-cloud-arrow-up fa-2x text-muted d-block mb-2"></i>Arrastra una imagen o <strong>haz clic para seleccionar</strong><br><small class="text-muted">JPG · PNG · WEBP — máx 5 MB</small>',
            thumbnailWidth: 120,
            thumbnailHeight: 120,
        });

        const dz = el._dz;
        let mockFile = null;

        if (currentImage) {
            mockFile = { name: 'imagen-actual.webp', size: 1, type: 'image/webp', accepted: true, status: Dropzone.SUCCESS };
            dz.emit('addedfile', mockFile);
            dz.emit('thumbnail', mockFile, currentImage);
            dz.emit('complete', mockFile);
            // Fix Dropzone 5.4.0: emit('addedfile') no añade el mock a dz.files
            dz.files.push(mockFile);
        }

        dz.on('maxfilesexceeded', function (file) {
            this.removeAllFiles();
            this.addFile(file);
        });

        dz.on('addedfile', function (file) {
            if (file === mockFile) return;
            mockFile = null;
            const dt = new DataTransfer();
            dt.items.add(file);
            input.files = dt.files;
        });

        dz.on('removedfile', function () {
            input.files = new DataTransfer().files;
        });
    });
}

function _destroyDropzone(content) {
    content.find('[data-image-dropzone]').each(function () {
        if (this._dz) {
            this._dz.destroy();
            delete this._dz;
        }
    });
}
```

### Variante 2 — Imágenes múltiples (modelo hijo)

> **Regla estricta:** el contenedor `<div class="dz-zone dz-zone--multi"></div>` **debe ir vacío**. El texto/ícono de placeholder va exclusivamente en `dictDefaultMessage` desde JS. Nunca insertar un `<div class="dz-zone__message">` interno porque bloquea los clics del selector de archivos incluso con `pointer-events: none`.

```html
<div id="item-dropzone-multi" class="dz-zone dz-zone--multi"></div>
<input type="file" id="item-input-images" name="item_images" multiple accept="image/*" class="d-none">
```

```javascript
function _initMultiDropzone(content) {
    Dropzone.autoDiscover = false;
    const el = content.find('#item-dropzone-multi')[0];
    if (!el || el._dz) return;

    const input = document.getElementById('item-input-images');

    el._dz = new Dropzone(el, {
        url: '/',
        autoProcessQueue: false,
        maxFiles: 20,
        acceptedFiles: 'image/*',
        maxFilesize: 5,
        addRemoveLinks: true,
        uploadMultiple: true,
        dictRemoveFile: 'Quitar',
        dictFileTooBig: 'El archivo supera el límite de 5 MB.',
        dictInvalidFileType: 'Solo se permiten imágenes.',
        dictMaxFilesExceeded: 'Límite de 20 imágenes alcanzado.',
        dictDefaultMessage: '<i class="fa-solid fa-cloud-arrow-up fa-2x text-muted d-block mb-2"></i><span>Arrastra imágenes aquí o <strong>haz clic para seleccionar</strong></span><small class="d-block text-muted mt-1">JPG · PNG · WEBP — máx 5 MB por imagen</small>',
        thumbnailWidth: 100,
        thumbnailHeight: 100,
    });

    function syncInput() {
        const dt = new DataTransfer();
        el._dz.files.forEach(function (f) { dt.items.add(f); });
        input.files = dt.files;
    }

    el._dz.on('addedfile', syncInput);
    el._dz.on('removedfile', syncInput);
}
```

En `form_valid(self, form)`:

```python
for image_file in self.request.FILES.getlist('item_images'):
    ItemImage.objects.create(item=self.object, image=image_file)
```

---

## Manejo de `ValidationError` de signals y savepoints en `form_valid`

Toda vista que invoque `self.object.save()` manualmente en `form_valid` debe capturar `ValidationError` (emitido por `pre_save` o `CheckModelRelationConstraint`) y mapear cada error al campo correspondiente o a `None` si el campo no existe en `form.fields` (de lo contrario `form.add_error` lanza `ValueError` → HTTP 500):

```python
try:
    self.object.save()
except ValidationError as exc:
    for field, errors in exc.error_dict.items():
        form.add_error(field if field in form.fields else None, errors)
    return self.form_invalid(form)
```

Si `model.clean()` realiza escrituras en DB durante la validación del formulario (ej. desactivar un registro vigente anterior), envolver la validación en un savepoint (`with transaction.atomic():`) y marcar `transaction.set_rollback(True)` si el formulario resulta inválido — nunca revertir la transacción completa del request para no impedir el re-render del template.

---

## Caché intra-request: estrictamente `@cached_property`

Cuando una consulta costosa o un objeto padre se necesita en múltiples métodos de una misma vista (`get_queryset`, `get_context_data`, `form_valid`), usar **siempre `@cached_property`** (`django.utils.functional.cached_property` o `functools.cached_property`):

```python
from django.utils.functional import cached_property


class OrderDetailView(PermissionRequiredMixin, TemplateView):
    permission_required = ['ADM']

    @cached_property
    def current_order(self):
        return get_object_or_404(
            Order.objects.select_related('client', 'status'),
            pk=self.kwargs['pk'],
        )
```

> **Prohibido:**
> - **Nunca usar `@lru_cache` sobre métodos de vista o de instancia.** Retiene referencias fuertes a `self` a nivel de clase, arriesga fugas de memoria y confunde la semántica por-instancia.
> - **Nunca usar cachés ad-hoc con `hasattr(self, '_cache')`.** Es código verboso y poco explícito.

---

## Helpers de respuesta compartidos (`<app>/utils/views/<module>.py`)

Cuando ≥ 2 vistas del mismo módulo ensamblan exactamente la misma respuesta `TemplateResponse`, extraer una función libre sin prefijo `_` con firma `(request, main_object, ...)` en `<app>/utils/views/<module>.py`. No crear helpers para lógica usada por una sola vista.

---

## Formularios operativos con filas dinámicas hijo en O(1)

Cuando una vista `UpdateView` edita una entidad padre junto a múltiples formularios hijo (`inline`/dinámicos + líneas HTMX):

1. **Precarga en bloque (cero N+1 en `<select>` y `to_python`):** usar `PreloadedModelChoiceField` + `configure_preloaded_choice_field` cargando productos, ubicaciones y stock agregado en bloque (`in_bulk` / query agregada única) tanto en `GET` como en `POST` y en el endpoint HTMX `add-row`.
2. **Parsing seguro de UUID en `POST`:** toda reconstrucción o reordenamiento de filas enviadas debe validar PKs con `parse_uuid_pk(raw)` (`try/except ValueError`), **nunca** `.isdigit()` ni `default=0` (falla silenciosamente cuando los modelos heredan PK `uuid`). Ordenar por `(bucket, str(group_id), str(pk), is_extra)` para evitar comparar `UUID` con `int` o `str`.
3. **Validar antes de mutar:** ejecutar `is_valid()` sobre todos los formularios hijo (y verificar reglas de negocio/disponibilidad) **antes** de mutar estado en la entidad padre, liberar reservas o crear entidades derivadas; si ocurre un `ValidationError` al guardar dentro de `transaction.atomic()`, revertir con `transaction.savepoint_rollback(sid)`, refrescar `self.object` y re-renderizar `context | {...}` sin perder variables del contexto inicial (`instance`, resúmenes, totales).
4. **Feedback en vivo y barra de acciones estándar:** acompañar el listado de ítems con una barra de estado en vivo (totales seleccionados/pendientes, aviso de parcialidad si aplica, ubicaciones faltantes y botón `Restaurar cantidades`) y usar botones Bootstrap estándar del tema (`.btn-outline-secondary`, `.btn-outline-primary`, `.btn-primary`) en la barra de acciones.

---

## Checklist: crear un nuevo módulo CRUD

1. **Modelo:** `<app>/models/<model>.py` + exportar en `<app>/models/__init__.py`.
2. **Formularios:** `<app>/forms/<model>/create.py` y `update.py` (re-exportar si los campos son idénticos); aplicar patrón Select2 AJAX para todo FK/M2M.
3. **Vistas:** `<app>/views/<model>/` (`list.py` con `ListView` + `AjaxDatatableView`, `create.py`, `update.py`, `modal.py`, opcional `child_form.py`) + exportar en `__init__.py`. `PermissionRequiredMixin` primero y `permission_required` explícito en todas.
4. **URLs (`<app>/paths/views/<model>.py`):** usar siempre `<uuid:pk>` y registrar en `<app>/urls.py`:

| Nombre de URL | Path | Vista |
|---|---|---|
| `<app>_<model>_list` | `''` | `ItemListView` |
| `<app>_<model>_list_ajax` | `'ajax/'` | `ItemAjaxDatatableView` |
| `<app>_<model>_create` | `'create/'` | `ItemCreateView` |
| `<app>_<model>_update` | `'update/<uuid:pk>/'` | `ItemUpdateView` |
| `<app>_<model>_modal_detail` | `'modal/detail/<uuid:pk>/'` | `ItemModalView` |
| `<app>_<model>_modal_create` | `'modal/create/<uuid:pk>/'` | `ItemModalCreateView` |
| `<app>_<model>_child_form` | `'child-form/'` | `ItemChildFormView` |

5. **Templates:** `list/{complete,partial}.html`, `create/complete.html` (+ `child_form.html` si aplica), `update/complete.html`, `modal/detail.html`.
6. **JavaScript:** crear `static/js/my-app/<model>.js` registrando las vistas en `MyApp` y añadir el `<script>` en `templates/admin.html`.
7. **Sidebar:** añadir entrada en `templates/partials/sidebar/<app>.html` (y en riel/panel con el mismo gate `permission_is_in`).
8. **API ViewSet (opcional):** registrar en `<app>/paths/v1.py` solo si el recurso requiere consumo JSON (Select2 AJAX, `toggle-active`, `change-status`, descargas).
