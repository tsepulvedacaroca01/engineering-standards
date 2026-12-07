# Sistema de Permisos en Monolito

Sistema de control de acceso basado en **códigos planos de permiso** almacenados en `User.permissions` (`ChoiceArrayField` sobre PostgreSQL `ArrayField`), con semántica **OR** uniforme en todas las capas: el acceso se concede si el usuario posee **al menos uno** de los códigos requeridos.

> **Migración obligatoria:** aunque `ChoiceArrayField` valida los `choices` en Django y no crea un constraint SQL en base de datos, modificar la tupla `PERMISSIONS` altera el estado migrado del campo. Ejecutar siempre `makemigrations` + `migrate` al agregar, quitar o renombrar un código.

---

## Las 4 capas de control de acceso

Un mismo código suele aplicarse en múltiples capas. **Todas deben usar exactamente la misma lista de códigos** (idealmente compartida desde una constante) para que la UI, las páginas y los endpoints nunca diverjan.

### Capa 1 — Vistas Django (`PermissionRequiredMixin`)

Ubicación habitual: `main/utils/views/permission.py`. **Siempre primero en el MRO.**

- **`validate_permission = True` por defecto (deny-by-default):** toda vista protegida debe declarar explícitamente `permission_required = [...]`. Si la lista queda vacía o el usuario no tiene ninguno de los códigos, se rechaza el acceso (redirige con mensaje de error o devuelve 403 en peticiones AJAX/HTMX).
- Establecer `validate_permission = False` **únicamente** en vistas intencionalmente abiertas a cualquier usuario autenticado (ej. perfil propio o catálogos globales), documentando el motivo.

```python
REPORT_PERMISSIONS = ['ADM', 'FIN', 'FINANCIAL_REPORT']


class FinancialReportView(PermissionRequiredMixin, TemplateView):
    permission_required = REPORT_PERMISSIONS
    template_name = 'finance/report/tree.html'
```

### Capa 2 — Templates y Sidebar (`permission_is_in`)

Filtro de template en `authentication/templatetags/permission_is_in.py` con la misma semántica OR:

```html
{% if request|permission_is_in:'ADM,FIN,FINANCIAL_REPORT' %}
    <li>
        <a href="{% url 'finance_report_tree' %}">Reporte Financiero</a>
    </li>
{% endif %}
```

> **Cuidado en sidebars de 2 capas:** un mismo módulo se gatea en el **riel** (`sidebar.html`), en el **contenedor de paneles** (`sidebar_panels.html`) y en el **partial de la sección** (`sidebar/<app>.html`). Al modificar códigos de un módulo, actualizar los tres puntos a la vez para evitar un ícono visible con panel vacío (o viceversa).

### Capa 3 — Endpoints DRF (`HasPermissionCode`)

Para ViewSets y `@action`s DRF, instanciar `HasPermissionCode` dentro de `get_permissions()` bifurcando por `self.action` y usando exactamente los mismos códigos que la vista/botón equivalente:

```python
from rest_framework import permissions
from main.utils.views.permission import HasPermissionCode


class FinancialReportViewSet(GenericViewSet):
    def get_permissions(self):
        if self.action == 'download_financial_lines':
            return [
                permissions.IsAuthenticated(),
                HasPermissionCode(('ADM', 'FIN', 'FINANCIAL_REPORT')),
            ]
        return super().get_permissions()
```

### Capa 4 — Seguridad a nivel de fila (Row-Level Security)

Cuando una misma vista o endpoint muestra subconjuntos de filas según permisos granulares del usuario (ej. unidades de negocio o sucursales), definir un mapa `{valor: codigo_permiso}` y un helper `allowed_<entities>_for_user(user) -> set` con bypass para el código maestro (`ADM`):

```python
UNIT_PERMISSION_CODES = {
    'UNIT_A': 'UNIT_A_ACCESS',
    'UNIT_B': 'UNIT_B_ACCESS',
}


def allowed_units_for_user(user) -> set[str]:
    if user is None or not user.is_authenticated:
        return set()
    if 'ADM' in user.permissions:
        return set(UNIT_PERMISSION_CODES)
    return {
        unit for unit, code in UNIT_PERMISSION_CODES.items()
        if code in user.permissions
    }
```

#### Reglas estrictas de seguridad por fila

1. **Filtrar antes de agregar:** aplicar `allowed_*_for_user(request.user)` **antes** de calcular tarjetas KPI o filas TOTAL — nunca reutilizar totales pre-calculados sin filtrar.
2. **Defensa en profundidad en vistas AJAX intermedias:** cada endpoint AJAX de drill-down o detalle debe validar explícitamente el query param recibido contra `allowed_*_for_user(request.user)` (nunca confiar en que el nivel raíz ocultó el botón).
3. **Revalidar en `@action`s de descarga puntual:** para exportaciones de listas, pasar `request.user` en el contexto del serializer para filtrar filas; para exportaciones que apuntan a **un objeto específico** por query param (ej. `?unit=X`), agregar el guard explícito:

```python
if unit not in allowed_units_for_user(request.user):
    raise PermissionDenied()
```

4. **Decisión explícita de acceso a página:** definir claramente si los códigos de fila también se incluyen en `permission_required` / `HasPermissionCode` (para que un usuario con solo un código de unidad pueda abrir el reporte) o si solo acotan datos dentro de una página ya habilitada por otro permiso.

---

## Playbook para agregar un nuevo código de permiso

1. Agregar la tupla `(code, _('Descripción'))` al grupo semántico correspondiente en `authentication/utils/models/user/choices_field/permission.py`. Usar prefijo/sufijo claro si el nombre corto es ambiguo.
2. Ejecutar `makemigrations authentication` y `migrate`.
3. Verificar que los formularios de creación/edición de usuarios usen la unión completa `PERMISSIONS` (no una sub-tupla parcial) para que el nuevo código sea asignable desde la UI.
4. Determinar qué capas (1 a 4) aplican y aplicar la misma lista de códigos en todas ellas.
5. Si el código compite o complementa un permiso amplio existente (ej. `FINANCIAL_REPORT` junto a `FIN`), conservar ambos en el check OR (`'ADM,FIN,FINANCIAL_REPORT'`) para no bloquear usuarios existentes.
6. Si modifica un gate de sidebar de 2 capas, actualizar riel, panel y partial simultáneamente.
7. Escribir tests que verifiquen: usuario con código maestro (`ADM`), usuario con el código específico (acceso permitido), usuario autenticado sin el código (rechazado) y, si hay seguridad por fila, intento de acceso directo a un valor no permitido en AJAX/export (HTTP 403).
