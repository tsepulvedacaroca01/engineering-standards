# Integración con Google Maps

## Principio de carga local

Google Maps **nunca se carga globalmente** en `admin.html`. Solo se incluye en las páginas concretas que usan mapa o autocomplete mediante `{% block extra_scripts %}` (con `loading=async` y `defer`), leyendo la clave desde el context processor `{{ ENV.GOOGLE_MAPS_API_KEY }}`.

---

## Patrón 1 — Places Autocomplete (formularios de dirección)

### 1. Carga del script en `complete.html`

```html
{% block extra_scripts %}
<script
    src="https://maps.googleapis.com/maps/api/js?key={{ ENV.GOOGLE_MAPS_API_KEY }}&libraries=places,maps,marker&callback=_gmapsReady&loading=async"
    defer
></script>
{% endblock %}
```

### 2. Coordinación asíncrona con `MyApp[View].init()`

El script de Google Maps puede terminar antes o después de `$(document).ready`. Coordinar ambos caminos con dos variables de módulo:

```javascript
let _mapsReady = false;
let _currentContent = null;

window._gmapsReady = function () {
    _mapsReady = true;
    if (_currentContent) _initAllAddressForms(_currentContent);
};

Object.assign(MyApp, {
    'ClientCreateView': {
        init: function (content) {
            _currentContent = content;
            if (_mapsReady) _initAllAddressForms(content);
        },
        destroy: function (content) {
            _currentContent = null;
        },
    },
});
```

### 3. Autocomplete con restricción de país y coordenadas

Usar un `<input>` visible (no ligado directamente al modelo) para buscar direcciones y poblar inputs ocultos con `lat`, `lng` y componentes de dirección:

```javascript
function _initAddressForm(container) {
    const inputEl = container.find('[data-address-search]')[0];
    if (!inputEl || inputEl._autocomplete) return;

    const autocomplete = new google.maps.places.Autocomplete(inputEl, {
        componentRestrictions: { country: 'cl' },  // ajustar ISO si el proyecto opera en otro país
        fields: ['address_components', 'geometry', 'formatted_address'],
    });
    inputEl._autocomplete = autocomplete;

    autocomplete.addListener('place_changed', function () {
        const place = autocomplete.getPlace();
        if (!place.geometry) return;

        const lat = place.geometry.location.lat();
        const lng = place.geometry.location.lng();

        container.find('[name$="-lat"]').val(lat);
        container.find('[name$="-lng"]').val(lng);

        (place.address_components || []).forEach(function (comp) {
            if (comp.types.includes('route')) {
                container.find('[name$="-street"]').val(comp.long_name);
            }
            if (comp.types.includes('street_number')) {
                container.find('[name$="-number"]').val(comp.long_name);
            }
        });
    });
}
```

- En el backend (PostGIS), reconstruir siempre el `PointField` con el orden **(longitud, latitud)**: `Point(float(lng), float(lat), srid=4326)`.

### 4. Child forms de direcciones con HTMX

Usar un target dedicado `#address-form-child` (evita colisiones con `#form-child` si el formulario maneja otros hijos) y remover ítems siempre con `.htmx-remove-child` + `slideUp(200)`:

```html
<button
    type="button"
    hx-get="{% url '<app>_<model>_address_child_form' %}"
    hx-target="#address-form-child"
    hx-swap="beforeend"
    class="btn btn-sm btn-primary"
>
    <i class="fa-solid fa-plus me-1"></i>Agregar dirección
</button>
<div id="address-form-child"></div>
```

---

## Patrón 2 — Mapa multi-marcador + click abre modal HTMX

Para mostrar múltiples puntos de solo lectura (despachos, rutas, posiciones de usuarios) y abrir el modal estándar de detalle al hacer clic en un marcador.

### 1. Script sin `places`

```html
{% block extra_scripts %}
<script
    src="https://maps.googleapis.com/maps/api/js?key={{ ENV.GOOGLE_MAPS_API_KEY }}&libraries=maps,marker&callback=_moduleGmapsReady&loading=async"
    defer
></script>
{% endblock %}
```

### 2. Endpoint JSON ligero

Consumir únicamente coordenadas y metadatos mínimos — nunca HTML ni objetos completos:
- **Vista `View` + `JsonResponse`** si no requiere filtros/versionado DRF.
- **DRF `ListModelMixin` + `pagination_class = None`** si ya existe serializer versionado (el mapa necesita **todos** los puntos de una vez).

Con `PointField(geography=True)`: en Python `location.y` es latitud y `location.x` es longitud; en GeoJSON `item.location.coordinates` llega como `[lng, lat]`.

### 3. Inicialización, diccionario de marcadores y `htmx.ajax()`

Un `google.maps.Marker` no es un nodo DOM procesable por `hx-get`. Para abrir el modal manteniendo el ciclo completo (loading Swal, `modal-stack.js`, stacking de capas), invocar **`htmx.ajax()`** — nunca `fetch()` para HTML:

```javascript
let _moduleMapsReady = false;
let _moduleContent = null;
let _moduleMap = null;
const _moduleMarkers = {};  // pk -> google.maps.Marker

window._moduleGmapsReady = function () {
    _moduleMapsReady = true;
    if (_moduleContent) _initModuleMap(_moduleContent);
};

function _openItemDetailModal(pk) {
    htmx.ajax('GET', '/<app>/<model>/modal/detail/' + pk + '/', {
        target: '#modal-container',
        swap: 'innerHTML',
    });
}

function _initModuleMap(content) {
    if (!_moduleMapsReady || typeof google === 'undefined') return;

    const mapEl = document.getElementById('module-map');
    if (!mapEl || mapEl._gmap) return;  // guard contra doble inicialización

    _moduleMap = new google.maps.Map(mapEl, {
        center: { lat: -33.4727879, lng: -70.6298313 },  // centro por defecto
        zoom: 11,
        mapTypeControl: false,
        streetViewControl: false,
        fullscreenControl: true,
    });
    mapEl._gmap = _moduleMap;

    fetch(mapEl.dataset.markersUrl)
        .then(function (r) { return r.json(); })
        .then(function (items) {
            items.forEach(function (item) {
                const coords = item.location.coordinates;  // [lng, lat]
                const marker = new google.maps.Marker({
                    position: { lat: coords[1], lng: coords[0] },
                    map: _moduleMap,
                    title: item.label || '',
                });
                marker.addListener('click', function () {
                    _openItemDetailModal(item.pk);
                });
                _moduleMarkers[item.pk] = marker;
            });
        });
}
```

### 4. Botón "Ir al mapa" desde una fila de DataTable

Cuando la misma página combina tabla + mapa, renderizar un `<button>` en la tabla con `data-pk`, `data-lat` y `data-lng` (siempre usando `.pk`) que haga scroll suave al mapa, centre en el marcador y reutilice el listener del marcador:

```python
def render_goto_map_action(self, obj) -> str:
    return (
        f'<button type="button" class="btn btn-primary btn-sm btn-goto-map"'
        f' data-pk="{obj.pk}" data-lat="{obj.location.y}" data-lng="{obj.location.x}"'
        f' data-bs-toggle="tooltip" data-bs-placement="top" data-bs-title="Ir al mapa">'
        f'<i class="fa-solid fa-fw fa-map-location-dot"></i></button>'
    )
```

```javascript
content.on('click', '.btn-goto-map', function () {
    const btn = $(this);
    const marker = _moduleMarkers[btn.data('pk')];

    document.getElementById('module-map').closest('.card').scrollIntoView({ behavior: 'smooth', block: 'center' });
    _moduleMap.panTo({ lat: parseFloat(btn.data('lat')), lng: parseFloat(btn.data('lng')) });
    _moduleMap.setZoom(15);
    if (marker) google.maps.event.trigger(marker, 'click');
});
```
