# Convención Select2

## Regla general: FK y M2M siempre usan Select2 AJAX

Todo campo `ForeignKey` o `ManyToManyField` en un `ModelForm` debe renderizarse con Select2 AJAX server-side — nunca como un `<select>` poblado por Django con toda la tabla en memoria. Para listas pequeñas y fijas (`choices` estáticos) alcanza un `<select>` estándar.

---

## Patrón de queryset en el `ModelForm`

El formulario restringe el queryset según el estado del request para mantener la validación server-side sin cargar toda la tabla:

```python
class ItemForm(ModelForm):
    class Meta:
        model = Item
        fields = ('category', 'companies')

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)

        # ForeignKey
        if self.data:
            pk = self.data.get('category')
            self.fields['category'].queryset = (
                Category.objects.filter(pk=pk, is_active=True) if pk
                else Category.objects.none()
            )
        elif self.instance.pk:
            self.fields['category'].queryset = Category.objects.filter(
                pk=self.instance.category_id
            )
        else:
            self.fields['category'].queryset = Category.objects.none()

        # ManyToManyField
        if self.data:
            pks = self.data.getlist('companies')
            self.fields['companies'].queryset = (
                Company.objects.filter(pk__in=pks, is_active=True) if pks
                else Company.objects.none()
            )
        elif self.instance.pk:
            self.fields['companies'].queryset = self.instance.companies.all()
        else:
            self.fields['companies'].queryset = Company.objects.none()
```

---

## Patrón de template y ubicación del código JS

Nunca usar `{% bootstrap_field %}` para campos FK/M2M con Select2 AJAX. Renderizar el `<select>` manualmente con `class="d-none"` (para evitar parpadeo o campo duplicado) y mostrar las opciones del queryset restringido (valor actual en edición o valor enviado tras error):

```html
<div class="mb-3">
    <label for="id_category" class="form-label">
        {{ form.category.label }}{% if form.category.field.required %} <span class="text-danger">*</span>{% endif %}
    </label>
    <select name="category" id="id_category"
            class="d-none{% if form.category.errors %} is-invalid{% endif %}"
            style="width:100%;">
        <option value=""></option>
        {% for obj in form.category.field.queryset %}
            <option value="{{ obj.pk }}" selected>{{ obj.name }}</option>
        {% endfor %}
    </select>
    {% if form.category.errors %}
        <div class="invalid-feedback d-block">
            {% for error in form.category.errors %}{{ error }}{% endfor %}
        </div>
    {% endif %}
</div>
```

Para M2M agregar el atributo `multiple` en el `<select>`.

### Dónde inicializar Select2

| Tipo de template | Cómo se carga | Dónde inicializar |
|---|---|---|
| `complete.html` (`create`/`update`) | Full page load (`<a href>`) | `static/js/my-app/<model>.js` → `init(content)` (corre en `$(document).ready`, cuando Select2 ya está cargado) |
| Partials / modales / child forms | HTMX swap | `<script>` inline al final del partial (las librerías globales ya están cargadas) |

---

## Helper `toSelect2Results` y paginación obligatoria (`page`)

`static/js/select2-utils.js` expone `toSelect2Results(data, textFn)`, que adapta tanto listas planas (`[...]`) como respuestas paginadas (`{ results, next/links.next }`) al formato `{ results, pagination: { more } }`.

> **Bug crítico evitado — enviar siempre `page: params.page || 1`:** si el endpoint DRF pagina y `data` no reenvía `page`, Select2 recibe `pagination.more: true` y pide infinitamente la página 1 en bucle al hacer scroll.

```javascript
$('#id_category').select2({
    dropdownParent: $('body'),
    width: '100%',
    placeholder: 'Seleccione...',
    allowClear: true,
    language: 'es',  // siempre obligatorio
    ajax: {
        url: '/api/v1/<app>/categories/',
        dataType: 'json',
        delay: 300,
        data: function (params) {
            return {
                search: params.term || '',
                page: params.page || 1,
            };
        },
        processResults: function (data) {
            return toSelect2Results(data, function (item) { return item.name; });
        },
    },
});
```

---

## `dropdownParent` y re-renders en modales o fragmentos HTMX (4 pasos obligatorios)

Cuando un Select2 usa `dropdownParent` fuera del contenedor swapeado por HTMX (ej. `dropdownParent: $('#htmx-modal')` mientras el swap ocurre en `#modal-x-form`, o `dropdownParent: $('body')` en un fragmento auto-refrescable como `#checkout-content`), los `.select2-dropdown` previos sobreviven al swap y generan campos visualmente duplicados.

**Aplicar siempre estos 4 pasos en todo modal o fragmento HTMX re-renderizable:**

1. Ocultar el `<select>` original con `class="d-none"` (persiste incluso tras `.select2('destroy')`).
2. Limpiar dropdowns huérfanos en `dropdownParent` antes de inicializar.
3. Destrucción defensiva comprobando `.data('select2')` con `try/catch` (nunca `.hasClass('select2-hidden-accessible')`).
4. Declarar `width: '100%'` explícitamente (con `d-none` el ancho computado inicial es `0`).

```javascript
(function () {
    const modal = document.currentScript ? $(document.currentScript.closest('.modal')) : $('#htmx-modal');
    const dropdownParent = modal.length ? modal : $('body');

    // 1. Limpiar dropdowns huérfanos de renders anteriores
    dropdownParent.find('.select2-dropdown').remove();

    // 2. Destrucción defensiva
    ['#select-warehouse', '#id_location'].forEach(function (selector) {
        const $el = $(selector);
        if ($el.data('select2')) {
            try { $el.select2('destroy'); } catch (e) {}
        }
    });

    // 3. Inicializar con width y language explícitos
    $('#select-warehouse').select2({
        width: '100%',
        dropdownParent: dropdownParent,
        language: 'es',
        allowClear: true,
        placeholder: 'Seleccione...',
        // ...
    });
})();
```

---

## Select2 dentro de un SweetAlert

1. Escribir el markup en un `<template id="...">` del template Django (fuera del DOM activo, sin colisión de IDs) y pasarlo a `Swal.fire({ html: content.find('#...').html() })`.
2. Inicializar Select2 dentro de `didOpen(popup)` con `dropdownParent: $(popup)` (si queda en `<body>`, SweetAlert bloquea la escritura en el buscador), usando `<select class="d-none">` y `width: '100%'`.
3. Validar de forma síncrona en `preConfirm` (`Swal.showValidationMessage(...)` + `return false`) y ejecutar el `fetch()` en `.then(result => ...)`. No requiere destrucción manual al cerrarse el popup.

---

## Select2 en cascada (dependiente) y recarga tras errores POST

```javascript
// 1. El select dependiente inicia deshabilitado
$('#id_location').select2({ width: '100%', language: 'es', disabled: true, /* ajax */ });

// 2. Sincronizar estado sin disparar ciclos (usar namespace change.select2)
function syncLocationState() {
    const hasWarehouse = !!$('#select-warehouse').val();
    $('#id_location').prop('disabled', !hasWarehouse).trigger('change.select2');
}

// 3. Al cambiar el padre: limpiar hijo y actualizar estado
$('#select-warehouse').on('change', function () {
    $('#id_location').val(null).trigger('change');
    syncLocationState();
});

// 4. Incluir PK del padre y página en el AJAX del hijo
// data: function (params) {
//     return { search: params.term || '', page: params.page || 1, warehouse: $('#select-warehouse').val() || '' };
// }
```

**Restaurar selección tras POST con errores:** renderizar `<option value="{{ selected_location.pk }}" selected>...</option>` en el HTML del hijo y pre-cargar el padre en JS con `new Option(label, pk, true, true)` + `.trigger('change')` (escapando texto con `|escapejs`).

---

## Opciones enriquecidas con badges (`templateResult` / `templateSelection`)

Cuando elegir una opción depende de una métrica auxiliar (ej. stock disponible en cada ubicación), anotar la métrica en el endpoint DRF y extraer un helper reutilizable (`static/js/<widget>-select2.js`) que use `templateResult` / `templateSelection` para renderizar el badge (ej. verde si `> 0`, gris si `0`), leyendo los metadatos desde atributos `data-*` del `<select>` (ej. `data-product-pk="{{ product.pk }}"`).

---

## Destrucción, filtros en modales y CSS

- Al remover dinámicamente un fragmento con Select2 (ej. un child form), destruir antes con el patrón defensivo `if ($el.data('select2')) { try { $el.select2('destroy'); } catch (e) {} }`.
- **Inicialización idempotente (`initSelect`):** omitir elementos que ya tengan `$el.data('select2')` y fijar `width: '100%'` explícito (en modales cerrados o ocultos evita ancho inicial `0px`).
- **Filtros Select2 en modales Bootstrap sin `dropdownParent`:** cuando Select2 usa `dropdownParent: $('body')` sobre un modal Bootstrap (ej. `#downloadModal` con z-index en CSS `.select2-container--open { z-index: 10000 !important }`), agregar `data-bs-focus="false"` al `<div class="modal">` para que el focus-trap de Bootstrap 5 no bloquee la escritura en el campo de búsqueda del dropdown.
- **Eventos de cambio con Select2:** Select2 dispara eventos jQuery (`$(el).on('change', ...)`), **no** dispara `addEventListener('change', ...)` nativo del DOM. Al copiar o limpiar valores por código, usar `$(el).val(value).trigger('change.select2')`.
- **CSS homologado con `.form-select`:** `.select2-selection--single` y `.form-select` deben compartir la misma superficie (`--brand-surface`), borde (`--brand-border-strong`), altura (`2.5rem` / `2.25rem` para `.form-select-sm`) y anillo focus en `static/css/modules/brand.css` y `static/css/modules/base.css` (ver [css-and-theming.md](css-and-theming.md)).
