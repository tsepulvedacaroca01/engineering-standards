# Reportes Jerárquicos (Drill-Down) y Exportación a Excel

Patrón reutilizable para reportes analíticos tipo árbol con expansión por demanda vía AJAX (Nivel 1 → Nivel 2 → Nivel N), tarjetas KPI, fila TOTAL, freeze panes estilo Excel y descarga a Excel con la misma agrupación.

---

## Estructura de archivos

```text
<app>/
    views/<report>/
        tree.py                          # TemplateView raíz (Nivel 1) + Views AJAX (Niveles 2+)
    templates/<report>/
        tree.html                        # Tabla jerárquica + JS de expand/collapse y freeze panes
    paths/views/<report>.py              # URLs de raíz y cada nivel AJAX
    serializers/v1/<report>/
        download.py                      # Serializer de exportación Excel con la misma agrupación
    viewsets/v1/<report>.py              # @action específica por estructura de reporte
    utils/views/<report>/functions.py    # Agregación y cálculo compartido (fuente única de verdad)
    utils/serializers/<report>/functions.py  # Helpers de estilos/columnas Excel compartidos
```

---

## 1. Backend: raíz server-side + niveles AJAX

- **Nivel 1 (raíz):** se renderiza server-side en `TemplateView.get_context_data()`, evitando un viaje AJAX inicial innecesario.
- **Niveles 2+:** cada nivel es una vista independiente `PermissionRequiredMixin, View` que recibe los filtros activos y claves del padre vía query params y responde `JsonResponse` (o fragmento HTML) con las filas hijas.
- **Lógica de agregación en `utils/views/<report>/functions.py`:** al ser agregación de solo lectura, vive en `utils/views/` (no en `services/`). Si dos reportes reagrupan la misma data con jerarquías distintas, ambos importan del mismo módulo `utils/views/` y `utils/serializers/` — nunca se importan helpers de un `tree.py` hermano.
- **Consistencia de conteos y totales:**
  - El badge "N hijos" de un nodo debe provenir del **mismo helper de agregación** que renderiza el nivel hijo (nunca un `.count()` crudo distinto de las filas que realmente se muestran).
  - Las tarjetas KPI superiores y la fila TOTAL deben calcularse desde **una sola función/estructura** para que jamás muestren cifras divergentes.
  - Nunca sumar totales de nivel superior fusionando antes diccionarios hijos por nombre/etiqueta que puedan colisionar entre ramas — sumar directamente las series por rama (`sum_all(*dicts)`).

---

## 2. Frontend: tabla jerárquica, "Expandir todo" y freeze panes

### Estructura del árbol (sin DataTables)

Usar una `<table>` simple controlada con jQuery:
- Cada fila lleva `data-tree-level="N"`.
- El botón `.tree-toggle` vive **dentro de la celda de etiqueta** (con la indentación del nivel), no en una columna separada sin indentar.
- Un único handler delegado `$(document).on('click', '.tree-toggle', ...)` despacha según `btn.data('fetch')`.
- Al expandir: `tr.after(html)`. Al colapsar: recorrer `tr.next('tr')` removiendo mientras `data-tree-level` sea mayor al nivel colapsado.
- **"Expandir todo":** hacer que `expandRow(tr)` devuelva una `Promise`; `expandAllRows()` recorre nivel por nivel ejecutando `Promise.all(...)` en paralelo sobre todas las filas con `.tree-toggle` de cada nivel hasta que el nuevo nivel no tenga nodos expandibles.

### Freeze panes estilo Excel — reglas críticas

1. **Columnas congeladas con `table-layout: fixed`:** declarar `table-layout: fixed` en `#treeTable` y un **`width` explícito en TODAS las columnas** (fijas y de datos). Nunca medir anchos de columna dinámicamente en JS (`getBoundingClientRect()`): con anchos fijos CSS, el offset `left` de cada columna congelada es estático y exacto.
2. **Fila TOTAL primero en `<tbody>`, sticky en `<td>` (nunca en `<tr>`):** colocar la fila TOTAL como primera fila del `<tbody>` para mantenerla siempre visible bajo `thead` (`top: var(--tree-header-h)`). Aplicar `position: sticky` sobre **todos sus `<td>`**, nunca sobre el `<tr>` (mezclar sticky de `<tr>` y `<td>` rompe el offset horizontal).
3. **Filas padre "activas" congeladas (`recomputeStickyGroups`):** al hacer scroll (con throttle `requestAnimationFrame`), calcular nivel por nivel qué fila expandida cruzó el umbral superior (acotando hijos con `$active.nextUntil(stopSelectors)`), fijando sus `<td>` con `position: sticky` y `top` acumulado. Reinvocar `recomputeStickyGroups()` tras cualquier expand/collapse/resize.
4. **Dos carriles de `z-index` + `isolation: isolate`:**
   - Columnas fijas (1..K): rango alto `30–60` (`thead` 60/50, TOTAL 45, filas activas 40→31, fila normal 30).
   - Columnas desplazables (K+1..) de filas fijadas (TOTAL / activas): rango bajo `19–21`, siempre por debajo de las columnas fijas.
   - Declarar `isolation: isolate` en el contenedor con `overflow: auto` para que el `z-index` interno nunca tape el topbar del layout.
5. **Trampa de Bootstrap 5 con fondos:** `.table` pinta `background-color` en los `<td>`. Declarar siempre fondos opacos en `tr.tree-total > td` y en **cada nivel pinneable** (`tr.tree-level-N.tree-pinned > td`), para que las filas debajo no se transparenten al scrollear.
6. **Fila "vacía" (`Sin registros.`):** debe conservar exactamente la **misma grilla de `<td>` que las columnas congeladas** (`<td></td>`, `<td class="tree-indent-N">Sin registros.</td>`, `<td>—</td>`, `<td colspan="totalCols - 3"></td>`), iniciando el `colspan` recién en la primera columna no congelada. De lo contrario, el `nth-child` sticky la desplaza y superpone sobre la fila padre.
7. **Nivel terminal con muchas columnas propias:** no anidar una mini-`<table>` dentro de un `<td colspan>` intentando alinear columnas o cabeceras sticky (el sticky anidado invade el árbol exterior y los anchos no coinciden). Abrir en su lugar un **modal HTMX** con su propia tabla completa.

---

## 3. Variantes livianas

### Variante pivoteada + 1 solo nivel de drill-down

Para tablas pivoteadas (ej. Unidad × Mes) con un único nivel de desglose plano:
- Sin `data-tree-level` ni `recomputeStickyGroups`: cada fila lleva botón `+/-` → `GET` AJAX → `$row.after(html)` y `$row.nextAll('.subrow[data-parent="..."]').remove()`.
- Sticky simple en `thead th` y `td:first-child`.
- **No usar `table-layout: fixed`:** usar `table-layout: auto; width: auto; min-width: 100%` con `min-width` explícito en celdas numéricas (`white-space: nowrap`) para que los montos nunca se compriman ni se monten sobre columnas vecinas, delegando el ancho extra al scroll horizontal.

### Variante comparada (tablas colapsables + filtros pill)

- Para ocultar/expandir tablas completas sin AJAX, usar `collapse` nativo de Bootstrap (`data-bs-toggle="collapse"` + `data-bs-target="#..."` en el `.card-header`).
- **Pill de filtro con valor libre:** excluir su clase del auto-submit genérico de `.filter-pill-option`, mostrar un input numérico con botón "Aplicar" y validar siempre el valor en el servidor.
- **`.filter-actions` (Descargar / Limpiar):** aplicar `flex-basis: 100%; flex-wrap: wrap; justify-content: flex-end` + `border-top` para que los botones de acción vivan siempre en su propia fila ordenada sin huecos irregulares al envolver las pills.

---

## 4. Exportación a Excel y permisos por fila

- **Excel sincronizado:** crear una `@action` dedicada en el ViewSet por cada estructura de reporte (nunca elegir serializer por query param). En el frontend, descargar el blob usando `_showLoadingSwal()` + el helper global `_triggerDownload(blob, filename)` de `static/js/download-utils.js`.
- **Seguridad a nivel de fila (si aplica):** filtrar las entidades permitidas (`allowed_<entities>_for_user(request.user)`) **antes** de calcular KPIs y fila TOTAL, revalidar el parámetro en **cada** `AjaxView` de nivel intermedio y en cada `@action` de exportación (ver [permissions-monolith.md](permissions-monolith.md)).

---

## Checklist rápido

- [ ] Nivel 1 server-side; niveles 2+ como vistas AJAX independientes con `PermissionRequiredMixin`
- [ ] Agregación compartida en `utils/views/<report>/functions.py` (mismo cálculo para KPIs, TOTAL y conteos de hijos)
- [ ] Fondos aplicados a `> td` (TOTAL y cada `tr.tree-level-N.tree-pinned > td`)
- [ ] Freeze panes: `table-layout: fixed` + `width` en todas las columnas, TOTAL sticky en `<td>`, `isolation: isolate`, dos carriles de `z-index` y fila vacía con el mismo número de `<td>` congelados
- [ ] Descarga Excel en `@action` propia usando `_triggerDownload` global
- [ ] Si hay permisos por fila: filtro aplicado antes de totales + revalidación en vistas AJAX intermedias y exports
