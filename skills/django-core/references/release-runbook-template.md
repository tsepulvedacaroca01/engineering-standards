# Release: <tema> — runbook de salida a producción (plantilla)

> **Cómo se usa.** Copiar este archivo a `docs/release_runbook_<tema>_<AAAA-MM>.md` **al iniciar una rama** que modifique cualquier aspecto del despliegue (migraciones, jobs, schedulers, estáticos, variables de entorno, imagen Docker o una ruta caliente) y **mantenerlo vivo**: cada commit que toque esos archivos actualiza el runbook **en el mismo commit**.
>
> Este runbook es la fuente de la sección `## Notas adicionales de despliegue` del PR (ver [git-commits-prs.md](git-commits-prs.md)). Solo afirma lo efectivamente verificado. Al terminar el despliegue, completar el pie con revisión y fecha y **dejar de editarlo** (documenta un release puntual, no el estado vivo del sistema).

Rama `<rama>` (base `<rama-base>` @ `<sha>`). Detalle funcional: `docs/apps/<app>.md`. Estado al `<AAAA-MM-DD>`: `<sin comitear / commit <sha> / PR #<n> / desplegado>`.

---

## 0. Qué trae el release

| Pieza | Cambio | Riesgo |
|---|---|---|
| `<migraciones / app / jobs / estáticos / ruta caliente>` | `<qué cambia>` | `Bajo / Medio / Alto — por qué` |

- **Qué NO cambia:** `<variables de entorno, frontend, permisos, contratos API, etc.>`.
- **Repos hermanos (frontend / extensión / otros):** `<si hay PR hermano, indicar cuál despliega primero y qué observa el usuario si se invierte el orden; o "Sin PR hermano">`.

---

## 1. Ya verificado (`<AAAA-MM-DD>`, entorno aislado, sin tocar producción)

Registrar **únicamente lo medido** con cifras concretas:

- Suite completa: `<comando>` → `<N> passed, <M> failed (indicar si alguno es preexistente en <rama-base>)`.
- Lint y formato: `ruff check .` y `ruff format --check .` → `OK`.
- Migraciones: `makemigrations --check --dry-run` → `OK`; aplicación sobre base vacía y reversa → `<resultado>`.
- Otros chequeos aplicables: `<collectstatic con hash, diff OpenAPI, smoke_libs, bash -n en scripts, git merge-tree contra origin/<rama-base>>`.
- **No verificado localmente:** `<listar explícitamente lo que requiere gcloud, secretos reales o producción>`.

---

## 2. Antes de desplegar

1. Confirmar commits limpios y PR aprobado en verde contra `<rama-base>` (según el `AGENTS.md` del proyecto).
2. **Anotar qué corre hoy en producción** (punto exacto de rollback):
   - Revisión activa de Cloud Run (API y worker) y tag/SHA de imagen en Artifact Registry.
3. Verificar variables de entorno: `python3 scripts/check_env_drift.py` debe terminar en `OK` (una variable nueva debe aparecer como `NEW` tras crearla con `env_secrets.py set <NOMBRE>`, nunca con su valor escrito aquí).
4. Ventana horaria y locks: ¿hay índices o `ALTER TABLE` sobre tablas grandes? ¿choca con scrapers nocturnos o cargas mensuales?
5. Clientes externos / extensiones (si aplica): comprobar si cambian endpoints, permisos o manifiestos que requieran publicación coordinada.

---

## 3. Desplegar (desde `<rama-base>`, en un `git worktree` limpio)

1. Crear worktree limpio desde `origin/<rama-base>` y ejecutar `scripts/deploy.sh` (orden real: **respaldo Cloud SQL → build + publicación de estáticos → `migrate` → sync de datos base → deploy de servicio API y worker**; usar `--no-traffic` si corresponde despliegue canario).
2. Pasos fuera de `deploy.sh` (si aplican):
   - `scripts/deploy-jobs.sh --only <jobs>`
   - Colas de Cloud Tasks nuevas (nombre, región, tasa y reintentos)
   - `scripts/create-schedulers.sh --only <schedulers>` (se crean **pausados**)
   - Permisos IAM / Service Accounts adicionales

---

## 4. Primer arranque de los datos

- Comandos de backfill o primera corrida manual (siempre con `--dry-run` / ensayo primero cuando escribe o borra).
- Qué métricas observar durante la primera corrida: duración, pico de RAM/CPU de Cloud Run, CPU y `num_backends` de Cloud SQL.
- Criterio para reanudar (`gcloud scheduler jobs resume`) cada scheduler nuevo.

---

## 5. Humo y comprobaciones

- Pantallas/endpoints a abrir manualmente y qué debe verse (sin 404/500 en consola ni logs `severity>=ERROR`).
- **Rutas calientes a verificar:** login, refresh de sesión, flujos críticos del módulo tocado, envíos/notificaciones.

---

## 6. Rollback

- **Código:** `gcloud run services update-traffic <servicio> --to-revisions=<revisión anterior>=100` (las variables de entorno y los estáticos con hash vuelven automáticamente con la revisión).
- **Migraciones:** `<¿son aditivas y compatibles con la revisión anterior? ¿qué pasa si se revierten? ¿existe pérdida de datos creados tras el deploy?>`.
- **Jobs y schedulers:** pausar schedulers nuevos (`gcloud scheduler jobs pause ...`) y, si corresponde, reanudar `deprecated-*` o apuntar jobs al tag anterior.

---

## 7. Costo y carga

- Qué consultas, escrituras, almacenamiento, llamadas a APIs/IA o ejecuciones de Cloud Run agrega el release y su orden de magnitud — marcar explícitamente **`[medido]`** o **`[estimado]`**.
- Actualizar el registro de costos del proyecto tras desplegar si el impacto es material.

---

## 8. Riesgos abiertos

- Trade-offs aceptados conscientemente, dependencias de otras ramas y tareas diferidas a propósito.

---

## 9. Borrador del PR

Copiar estas cuatro secciones al abrir el PR (título `#<id>: <rama>`):

```markdown
## Tarea

Tarea: [<nombre de la tarea>](https://app.clickup.com/t/<id>)

## Solución

<Una frase con el qué y el porqué + viñetas con las piezas principales.>

## Test

<Resumen de pruebas de § 1 y lo no verificado.>

## Notas adicionales de despliegue

<Resumen exacto de §§ 2–4: variables por nombre, migraciones, orden de scripts/repos hermanos, jobs y schedulers pausados; o "Ninguna".>
```

---

**Despliegue:** _pendiente_ (revisión anterior: `____`; revisión nueva: `____`; fecha: `____`).
