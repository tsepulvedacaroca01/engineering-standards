# Convención de Commits y Pull Requests

Todos los mensajes de commit, títulos y cuerpos de PR se redactan **100 % en español** (imperativo en commits; identificadores técnicos/rutas en inglés).

---

## 1. Commits

Formato obligatorio:

```text
[TIPO]: descripción breve en imperativo
```

### Los 13 tipos permitidos

| Tipo | Uso |
|---|---|
| `[INIT]` | Setup inicial del proyecto, scaffolding o bootstrap |
| `[ADD]` | Nueva funcionalidad, capacidad, endpoint, componente o lógica |
| `[IMPROVE]` | Mejora de un comportamiento existente sin cambiar su intención |
| `[UPDATE]` | Modifica un comportamiento o salida existente |
| `[REMOVE]` | Elimina una funcionalidad, código, endpoint o componente |
| `[REFACTOR]` | Reestructura interna sin cambiar el comportamiento |
| `[FIX]` | Corrige un bug o comportamiento incorrecto |
| `[TEST]` | Agrega o actualiza tests unitarios, de integración o e2e |
| `[DEBUG]` | Ayudas temporales de depuración (logs, helpers) |
| `[HOTFIX]` | Corrección urgente de un problema crítico en producción |
| `[SECURITY]` | Cambios de seguridad: auth, permisos, vulnerabilidades |
| `[DOCS]` | Documentación: README, comentarios, docs de API |
| `[STYLE]` | Formato o lint sin cambios de lógica |

### Reglas obligatorias de commit

1. **Un solo tipo por commit:** si un cambio mezcla varios aspectos, elegir el que mejor describa la intención principal.
2. **Sin trailer de IA (`Co-Authored-By`):** todo commit se hace a nombre del usuario (`git config user.name` / `user.email`) y **nunca** incluye `Co-Authored-By:` de asistentes de IA.
3. **Modelo y migración siempre en el mismo commit:** el hook de pre-commit ejecuta `makemigrations --check` guardando cambios no agregados de archivos rastreados (`git stash`) pero dejando archivos nuevos sin rastrear en disco. Comitear el modelo sin su migración (o viceversa) hace fallar el hook proponiendo una migración inversa. Si el trabajo se divide en varios commits, el primero lleva **tanto** los modelos como sus migraciones.
4. **Runbook actualizado en el mismo commit:** cualquier commit que toque migraciones, scripts de despliegue, catálogo de jobs, imagen de producción o `.env.template` debe actualizar el runbook del release (`docs/release_runbook_<tema>_<AAAA-MM>.md`) en ese mismo commit.
5. **Agentes de IA:** solo hacen commit cuando el usuario lo solicita explícitamente en ese momento.

---

## 2. Flujo de ramas

| Elemento | Regla |
|---|---|
| **Rama base** | Declarada explícitamente en el `AGENTS.md` de cada proyecto (`stable` o `main`). Nunca abrir un PR de trabajo contra una rama distinta a la base configurada. |
| **Sincronización `main ← stable`** | En proyectos con rama `stable` como base de trabajo, `main` solo se actualiza con un PR de sincronización titulado `Sync main ← stable (N PRs, #a–#b)`. |
| **Nombre de rama** | `feature/<kebab-case>`, `fix/<kebab-case>` o `refactor/<kebab-case>` (una rama por tarea). |
| **Merge** | **Squash:** el título del PR se convierte en el mensaje del commit final en la rama base. |
| **CI** | Ruff + pytest + `makemigrations --check` deben estar en verde antes de mergear. (Si el chequeo de migraciones ejecuta `django.setup()` fuera de pytest y `settings.py` exige `SECRET_KEY` con `DEBUG=False`, el workflow de CI pasa un valor dummy exclusivo para ese paso.) |

---

## 3. Pull Requests (100 % en español)

### Título

```text
#<id>: <nombre-de-la-rama>
```

- `<id>`: identificador de la tarea en el gestor de proyecto (ej. ID de ClickUp en `https://app.clickup.com/t/abc1234567` → `#abc1234567`). El ID lo proporciona el usuario; nunca se inventa.
- `<nombre-de-la-rama>`: nombre exacto de la rama (ej. `#abc1234567: feature/excel-polars`).
- **Sin prefijo `[ADD]`/`[FIX]`** en el título del PR (ese prefijo corresponde solo a los commits).

### Cuerpo — 4 secciones obligatorias en español

No renombrar ni omitir encabezados; no inventar secciones adicionales.

```markdown
## Tarea

Tarea: [<nombre de la tarea>](https://app.clickup.com/t/<id>)

## Solución

<Una frase clara con el qué y el porqué del cambio.>

- **<Pieza>** (`ruta/archivo.py`): qué cambia y por qué; cifras medidas si las hay.
- **<Otra pieza>** (`ruta/otro_archivo.py`): qué cambia y por qué.

<Qué no cambia / estado de migraciones: "Sin migraciones nuevas", etc.>

## Test

- Suite automatizada: `<comando>` → `<N> passed, 0 failed` (`ruff check` y `makemigrations --check` en verde).
- Pruebas manuales / evidencia: <descripción breve o capturas de verificación>.
- **No verificado:** <declarar explícitamente qué no se pudo probar localmente, ej. Cloud Tasks real o despliegue en GCP; o "Todo lo relevante fue verificado">.

## Notas adicionales de despliegue

- **Variables de entorno nuevas:** `<NOMBRE_EXACTO>` (`env_secrets.py set <NOMBRE_EXACTO>` — nunca incluir valores secretos), o "Ninguna".
- **Migraciones / datos:** <migraciones nuevas, backfills, comandos previos/posteriores>, o "Ninguna".
- **Jobs / schedulers / colas:** <orden de scripts `deploy.sh` → `deploy-jobs.sh`, colas a crear, schedulers a dejar pausados>, o "Ninguna".
- **Repos hermanos / dependencias:** <si hay PR hermano de frontend/extensión, indicar cuál despliega primero y qué pasa si se invierte el orden; dependencias nuevas>, o "Ninguna".
```

> Si no aplica ninguna nota de despliegue en absoluto, basta con escribir `Ninguna` en `## Notas adicionales de despliegue` (nunca dejar texto placeholder sin rellenar).
>
> Cuando la rama tiene un **runbook de release** (ver [release-runbook-template.md](release-runbook-template.md)), el contenido de `## Notas adicionales de despliegue` se copia directamente desde su § 9 (nunca redactado de memoria).

### Crear y actualizar PRs con `gh`

```bash
git push -u origin feature/<nombre>
gh pr create --base <rama-base> --head feature/<nombre> \
  --title "#<id>: feature/<nombre>" --body-file /tmp/pr_body.md
```

- Para corregir descripción o título después de abrirlo, usar `gh pr edit <numero> --body-file ...` (nunca cerrar y reabrir: se pierden el CI y la conversación).
- **Agentes de IA:** crear un PR solo cuando el usuario lo pida; no mergear ni cerrar PRs ajenos; no hacer `git push --force` sobre una rama con PR abierto.
