# Actualización de Dependencias, Python y Django

Metodología probada para actualizar dependencias (`uv` + `uv.lock`), Django y Python minimizando regresiones silenciosas.

---

## 1. Principios

1. **Auditar antes de tocar:** medir primero qué se puede subir y qué tiene vulnerabilidades (`pip-audit`), luego decidir.
2. **Subir por grupos de riesgo y verificar tras cada grupo:** un `uv lock --upgrade` masivo oculta qué paquete introdujo un fallo. Parches y menores primero; saltos mayores de a uno (o en grupos chicos si son transitivos).
3. **"Seguro" no significa "lo más nuevo":** con cotas `>=` en `pyproject.toml`, un `--upgrade` ciego arrastra saltos mayores. Subir primero hasta lo último del mayor actual; decidir mayores con evidencia.
4. **Documentar cada retención:** todo paquete retenido lleva su cota superior en `pyproject.toml` con un comentario explicando el motivo.
5. **Los tests unitarios no alcanzan:** suelen correr con `--no-migrations`, servicios mockeados y sin servidor HTTP real. Cambios de Python/Django/drivers exigen probar imagen real, datos reales y servidor arriba.
6. **Nunca borrar datos en una actualización:** si al quitar una dependencia quedan tablas huérfanas, se limpian en un PR posterior aparte con respaldo y aprobación explícita.
7. **Declarar lo no verificado en el PR** (sección `## Test`); nunca darlo por probado.
8. **Cada test en rojo es información, no ruido:** clasificar si es del cambio, preexistente o intermitente antes de continuar.

---

## 2. Preparación de entorno aislado

- **No tocar contenedores ni puertos activos del usuario:** levantar red Docker propia (`deps-net`), Postgres propio (sin puerto publicado, usando `--network-alias` con el mismo host que el `.env` para respetar guardas anti-DB-remota de `conftest.py`) y servidor HTTP de pruebas en otro puerto (ej. `127.0.0.1:8765:8000`, nunca `8000`).
- **Línea base:** ejecutar la suite completa *antes* de tocar nada y registrar cantidad de tests, fallos preexistentes y warnings.
- **Si `uv` no está en el host:** copiarlo desde el contenedor (`docker cp <contenedor>:/bin/uv /tmp/uvbin`) y usar `UV_CACHE_DIR=/tmp/uvcache`.
- **Nunca montar volúmenes sobre `/lib`, `/usr` o `/bin`** en Debian (`/lib` es symlink a `/usr/lib` y rompe la ejecución del contenedor).

---

## 3. Diagnóstico

### 3.1 Qué se puede actualizar

```bash
uv lock --upgrade --dry-run > /tmp/uv_dry.txt 2>&1
```

Clasificar cada línea `Update pkg vA -> vB` en **mayor**, **menor**, **parche** y **altas/bajas** (ver Script A.1 abajo).

### 3.2 Auditoría de seguridad (`pip-audit`)

```bash
uv export --frozen --no-hashes --no-emit-project 2>/dev/null \
  | grep -v -E '^#|^-e|git\+' | grep '==' | sed 's/ ;.*//' | sort -u > /tmp/req.txt
# Deduplicar paquetes repetidos por markers (pip-audit aborta con duplicate requirements)
uv tool run pip-audit -r /tmp/req.txt --no-deps --disable-pip -f json -o /tmp/audit.json
```

Responder por cada aviso: **¿se corrige dentro de la versión mayor actual o exige un salto mayor?** Repetir al final para incluir la comparación antes/después en el PR.

### 3.3 Criterio de decisión

| Situación | Decisión |
|---|---|
| Parche o menor | Subir |
| Mayor requerido por vulnerabilidad | Subir + smoke test real de la librería |
| Mayor transitivo no importado directamente | Subir + verificar arranque y smoke test |
| Mayor directo usado en código propio | Leer changelog + `grep` de APIs usadas + subir de a uno |
| Cambio de contrato que rompe código/tests | **Retener** con cota + comentario en `pyproject.toml` |
| Librería propia/git con tope de versión (`<=`) | Levantar el tope **en su repo primero** (nunca forzar con `override` ciego) |

---

## 4. Orden de actualización por grupos

Usar `uv lock -P pkg` para subir paquetes específicos y `-P 'pkg<N'` para frenar un mayor:

1. **Menores y parches** (con tope en todos los mayores).
2. **Django** (solo).
3. **Multi-tenant** (`django-tenants`, solo — si el proyecto es multi-tenant).
4. **Mayores que corrigen avisos de seguridad** (`cryptography`, `pillow`, `weasyprint`, `lxml`...) con smoke test.
5. **Mayores directos** del ecosistema (`django-filter`, `djangorestframework`, `playwright`...) de a uno.
6. **Python** (§ 7).
7. **Eliminación de dependencias sin uso** (§ 8).

Al subir un mayor, actualizar también su cota inferior en `pyproject.toml` y comparar el lock contra el anterior (Script A.3) para confirmar que no entraron mayores imprevistos.

---

## 5. Verificación por grupo (en imagen Docker real)

Construir la imagen real con el nuevo `uv.lock` y correr dentro de la red aislada:

1. **Suite completa con BD recreada:** `python -m pytest -n auto --create-db -q -W default` (con `--reuse-db`/`--no-migrations` es obligatorio `--create-db` cuando cambian librerías de esquema). Revisar warnings nuevos (`RemovedInDjango*`, `DeprecationWarning`).
2. **Chequeos Django:** `manage.py check` y `manage.py makemigrations --check --dry-run`.
3. **Contrato OpenAPI:** guardar el esquema antes y después usando un script con `--api-version` (ojo: `spectacular --validate` sin `--api-version` puede generar `paths: {}` vacío y dar falso verde) y comparar JSON (Script A.4).
4. **Compilación estricta:** `python -W error -m compileall -q -x '(static|media|\.venv|node_modules)' .`.
5. **Importar todos los módulos** de todas las apps (`scripts/import_all_modules.py`), comparando contra fallos preexistentes de la rama base.
6. **Smoke test de librerías nativas/pesadas:** Pillow, WeasyPrint, `pypdf`/PyMuPDF, `cryptography`, Excel (`polars`/`xlsxwriter`/`openpyxl`) — los tests suelen mockearlas.
7. **Migraciones sobre copia de BD con datos reales** (no solo BD vacía; en dev multi-tenant, eliminar antes el schema `test` si quedó de `--no-migrations`).
8. **Servidor real con `CMD` de producción** en puerto libre: probar login, listados API, páginas HTML y handshake WebSocket (si aplica), comparando siempre contra la imagen anterior.
9. **Imágenes de producción** (todos los targets: `runner`, `runner-worker`, `runner-browser`): verificar Python, GDAL, Node/MJML, Chromium y arranque real.
10. **Lint/formato:** `ruff check .` y `ruff format --check .` manteniendo sincronizado el `rev` de `.pre-commit-config.yaml` con `uv.lock`.
11. **Pruebas de riesgo que la suite mockea:**
    - *Aislamiento multi-tenant bajo concurrencia:* dos tenants reales + cientos de requests concurrentes alternando `Host:` (0 cruces de datos) + prueba de `TENANT_LIMIT_SET_CALLS` con savepoint/rollback.
    - *Storage GCS:* pruebas de `save`/`exists`/`url`/`delete` sobre `PublicMediaStorage`/`PrivateMediaStorage` con mock de `Blob`.
    - *Correo real:* solo a un buzón interno del equipo (nunca a clientes); si no hay IP autorizada/credenciales, verificar MIME y declararlo en el PR.

---

## 6. Actualizar Django — trampas conocidas

- Leer **todas** las notas de versión intermedias (*Backwards incompatible*, *Removed*, *Deprecated*) y hacer `grep` de cada API afectada.
- **Tope de librerías propias (`django-general-utils`):** nunca subir Django por encima de lo que la librería declara. Primero probar, corregir y publicar en el repo de la librería; recién entonces correr `uv lock -P django-general-utils -P django`.
- **Errores silenciosos:** revisar bloques `except Exception` que tragan fallos devolviendo `is_successful=False`.
- **Trampa Django ≥ 6.0 — `Aggregate` con `template=`:** ya no inyecta `FILTER (WHERE ...)` automáticamente; sin `%(filter)s` en el `template`, cualquier `filter=Q(...)` **se ignora en silencio** calculando sobre toda la tabla. Todo agregado custom con `template=` debe incluir `%(filter)s` y un test con `filter=`.
- **Trampa Django ≥ 6.1 — `EMAIL_BACKEND`:** deprecado en favor de `MAILERS` (`RemovedInDjango2028Warning`; deuda planificada).
- **Trampa DRF ≥ 3.18 — `UniqueConstraint` con `condition`:** el `UniqueTogetherValidator` generado hace obligatorios en `POST` campos `null=True`/`required=False`. Declarar `default=None` en el serializer (seguro **solo** si el ViewSet no expone `PUT`; `PATCH` es parcial).

---

## 7. Actualizar Python — trampas conocidas

Buscar la versión actual (`3.1x`) en todo el repo: todos los `Dockerfile` vivos (dev, prod targets, proxmox), `.python-version`, `requires-python` en `pyproject.toml`, CI workflows y documentación. (Al subir Debian base —ej. `trixie` para GDAL ≥ 3.9 que pide Django 6.1— revisar nombres de paquetes apt como `libfontconfig1`.)

- **Python 3.14 (PEP 649 — anotaciones diferidas):** `typing.get_type_hints()` evalúa en el namespace de la clase con los campos del modelo ya poblados. En modelos `BaseV3`, una anotación `-> uuid.UUID | None` resuelve `uuid` al **campo** `uuid` (`DeferredAttribute`) y rompe la definición de la clase. **Regla:** importar el símbolo directo (`from uuid import UUID`) cuando un campo del modelo comparte nombre con un módulo.
- **Python ≥ 3.13 (`functools.partialmethod`):** sobre un método ligado (`partialmethod(self.metodo, ...)`) pasa `self` dos veces; reescribir usando el método sin ligar (`type(self).metodo`).
- **Ruff y `target-version`:** fijar `target-version` en `[tool.ruff]` si no se desea reescritura sintáctica nueva de golpe (ej. `except A, B:` de PEP 758 en Python 3.14). En Ruff ≥ 0.17, agregar `[tool.ruff.format] exclude = ["**/*.md"]` para no reformatear bloques ilustrativos de documentación.

---

## 8. Quitar una dependencia

1. Reunir evidencia: `grep` en código/templates/JS/Docker/CI/docs, `uv tree --invert --package <pkg>` y `git log -S`.
2. **Preguntar "¿qué disparaba esto?"** antes de borrar módulos aparentemente muertos (ej. una task de Celery muerta puede ser el único recordatorio de un cron que aún falta migrar a Cloud Scheduler).
3. Reescribir migraciones históricas que importaban el paquete como operaciones no-op preservando nombre y `dependencies`.
4. Dejar tablas huérfanas para un PR separado tras validar producción unos días.

---

## 9. Trampas al probar actualizaciones

- **`monkeypatch.setattr(connection, ...)` rompe workers en pytest ≥ 9.2:** `django.db.connection` es un proxy; parchearlo deja el `DatabaseWrapper` sin atributos y rompe todos los tests posteriores del mismo worker xdist en teardown (`AttributeError: 'DatabaseWrapper' object has no attribute 'in_atomic_block'`). Parchear siempre `connections["default"]`. Verificar cambios de `pytest` con la suite completa en paralelo (`-n auto`), no con archivos aislados.
- **Clasificar un rojo:** (a) correr aislado sin xdist (`-p no:xdist`), (b) repetir 10–15 veces en bucle, (c) repetir en la imagen anterior. Si es flaky preexistente, registrarlo sin "arreglarlo" dentro del PR de actualización.
- **Limpieza:** borrar contenedores/redes/imágenes temporales, archivos creados por `-u root` en `media/`, y nunca imprimir credenciales en logs de sesión.

---

## 10. Scripts de apoyo (Apéndice)

### A.1 Clasificar `uv lock --upgrade --dry-run` y generar flags `-P`

```python
import re

major, minor, patch, other = [], [], [], []
for line in open("/tmp/uv_dry.txt"):
    if line.startswith(("Add", "Remove")):
        other.append(line.strip())
        continue
    match = re.match(r"Update (\S+) v?(\S+) -> v?(.+)", line)
    if not match:
        continue
    name, old, new = match.groups()
    old_v = re.findall(r"\d+", old)[:3]
    new_v = re.findall(r"\d+", new.split(",")[-1])[:3]
    bucket = major if old_v[:1] != new_v[:1] else minor if old_v[:2] != new_v[:2] else patch
    bucket.append((name, old, new))

print(len(major), "mayores:", *[f"  {n} {a}->{b}" for n, a, b in major], sep="\n")
print(f"{len(minor)} menores, {len(patch)} parches, {len(other)} altas/bajas")
args = [f"-P '{n}<{int(re.findall(r'\d+', a)[0]) + 1}'" for n, a, _ in major]
args += [f"-P {n}" for n, _, _ in minor + patch]
print(" ".join(args))
```

### A.2 Deduplicar `/tmp/req.txt` y resumir `pip-audit`

```python
import collections
import json

pins: dict[str, list[str]] = {}
for line in open("/tmp/req.txt"):
    name, version = line.strip().split("==")
    pins.setdefault(name, []).append(version)
open("/tmp/req.txt", "w").write(
    "\n".join(f"{n}=={sorted(v)[-1]}" for n, v in sorted(pins.items())) + "\n"
)
# Ejecutar pip-audit y luego leer /tmp/audit.json:
data = json.load(open("/tmp/audit.json"))
found = collections.defaultdict(set)
for dep in data["dependencies"]:
    for vuln in dep.get("vulns", []):
        found[(dep["name"], dep["version"])].add(
            (vuln["id"], tuple(vuln.get("fix_versions") or []))
        )
print(len({i for s in found.values() for i, _ in s}), "avisos únicos en", len(found), "paquetes")
for (name, version), items in sorted(found.items()):
    fixes = sorted({f for _, fs in items for f in fs})
    print(name, version, fixes or "SIN VERSIÓN CORREGIDA")
```

### A.3 Diferencias entre dos `uv.lock`

```python
import subprocess
import tomllib

old = tomllib.loads(subprocess.check_output(["git", "show", "HEAD:uv.lock"]).decode())
new = tomllib.load(open("uv.lock", "rb"))
versions = lambda lock: {
    p["name"]: sorted({q["version"] for q in lock["package"] if q["name"] == p["name"]})
    for p in lock["package"]
}
a, b = versions(old), versions(new)
for name in sorted(set(a) | set(b)):
    if a.get(name) != b.get(name):
        print(name, a.get(name), "->", b.get(name))
```

---

## 11. Checklist

- [ ] Entorno aislado (red/DB/puerto propios) + línea base de tests guardada.
- [ ] `uv lock --upgrade --dry-run` clasificado + `pip-audit` inicial ("antes") guardado.
- [ ] Esquema OpenAPI de la imagen anterior guardado.
- [ ] Subida por grupos con verificación completa (§ 5) tras cada grupo.
- [ ] Notas de versión de Django y tope de librerías internas revisados (§ 6).
- [ ] Todos los archivos de versión de Python y `ruff` actualizados (§ 7).
- [ ] Imágenes de producción construidas y arrancadas; migraciones probadas sobre copia con datos reales.
- [ ] `pip-audit` final comparado; retenciones documentadas en `pyproject.toml`; esquema OpenAPI sin regresiones inesperadas.
- [ ] Contenedores/redes temporales limpiados; PR con cifras antes/después, mayores subidos, retenciones y lo **no verificado**.
