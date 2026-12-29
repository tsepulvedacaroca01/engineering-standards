# Guía de Mantención y Gobernanza de `engineering-standards`

> **Propósito:** mantener este repositorio **útil, preciso, seguro para GitHub público y liviano en tokens**. Un estándar inflado con excepciones particulares deja de ser estándar y degrada a los agentes de IA.

---

## 1. Disciplina de Presupuesto de Tokens (Anti-Bloat)

Cada vez que un agente carga una skill o referencia consume ventana de contexto. Por eso aplicamos 4 reglas estrictas:

### Regla de los 2 proyectos (criterio de admisión)
Algo **SÍ entra** en `engineering-standards` si cumple al menos uno de estos criterios:
- Aplica a **≥ 2 proyectos** del equipo (Django, Go, React o Flutter), **o**
- Es una decisión arquitectónica oficial que todo proyecto nuevo debe seguir desde el día 1.

Algo **NO entra** en `engineering-standards` (debe vivir en el `docs/` del proyecto):
- Reglas de negocio, nombres de clientes, modelos concretos de un dominio, integraciones de un solo cliente (ej. un ERP específico o portal puntual).
- Deuda técnica temporal o bugs de un repo específico (va en `<proyecto>/docs/debt.md`).
- Runbooks fechados, planes de release, incidencias históricas o bitácoras de una sesión.
- Workarounds temporales de una versión vieja de `django-general-utils` que ya están resueltos en `main`.

### Límites estrictos de tamaño
| Tipo de archivo | Tope recomendado | Por qué |
|---|---|---|
| `description` en frontmatter de `SKILL.md` | **≤ 200 caracteres** (~2 líneas) | Se inyecta en el catálogo del prompt del sistema; descripciones largas agotan el presupuesto y provocan exclusión silenciosa de otras skills o plugins. |
| `SKILL.md` de cada skill | **≤ 200 líneas** (~6–8 KB) | Se carga completo cuando se activa la skill; solo debe contener invariantes no negociables y la tabla de navegación hacia `references/`. |
| Cada `references/<tema>.md` | **≤ 350–450 líneas** | Un tema = un archivo. El agente solo abre la referencia que necesita para la tarea actual (carga progresiva real). |
| `AGENTS.md` de cada proyecto consumidor | **≤ 12 KB** (límite duro **< 24 KB**) | Antigravity trunca silenciosamente archivos de reglas > 24 KB; mantenerlo bajo 12 KB deja amplio margen y ahorra tokens en cada turno. |
| `CLAUDE.md` de cada proyecto consumidor | **1 línea (`@AGENTS.md`)** | Cero duplicación ni divergencia entre agentes. |

### Regla de poda obligatoria
- Cuando agregues un patrón nuevo que **reemplaza** uno anterior, **borra el patrón viejo** en el mismo PR (o deja un párrafo breve en una guía de migración si hay repos aún en transición). Nunca dejes dos recomendaciones contradictorias conviviendo en el mismo archivo.
- Cuando un bug de una librería (`Django`, `DRF`, `django-general-utils`) quede resuelto en todos los proyectos activos, elimina el workaround correspondiente.
- Prohibido usar `@`-imports masivos desde `AGENTS.md` hacia múltiples archivos `docs/*.md`: usar siempre tablas de **lectura dirigida**.

---

## 2. Seguridad y Privacidad (Repositorio Público)

Este repositorio es **público**. Antes de hacer `git push` o aprobar un PR, verificar **obligatoriamente**:

- [ ] **Cero secretos o credenciales:** sin API keys, tokens, contraseñas, claves privadas, ni archivos `.env`.
- [ ] **Cero identificadores reales de infraestructura:** sin GCP Project IDs reales, sin nombres de buckets reales, sin emails de Service Accounts reales, sin IPs estáticas, sin nombres de instancias Cloud SQL ni nombres de colas/jobs de clientes. Usar placeholders claros (`<gcp-project-id>`, `<env>`, `mi-proyecto`, `ejemplo.cl`, `app-django-<proyecto>-dev`).
- [ ] **Cero datos de clientes o negocio privado:** sin nombres de empresas clientes, sin nombres de repos privados de negocio, sin métricas financieras/facturación real, sin pantallas/capturas con datos reales.
- [ ] **Ejemplos genéricos:** usar entidades neutras (`Order`, `Item`, `Customer`, `Document`, `Category`, `Workspace`) en lugar de modelos privados de un cliente.
- [ ] **Verificación rápida antes de commitear:**
  ```bash
  python3 -m unittest discover -s tests -v
  git grep -iE "(AIza|sk-|ghp_|BEGIN PRIVATE KEY|@.*\.iam\.gserviceaccount\.com)" || echo "Limpio"
  ```

---

## 3. Cómo Proponer y Propagar un Cambio en el Equipo

1. **Rama + PR único** en `engineering-standards` (siguiendo la convención de commits `[ADD]`/`[UPDATE]`/`[FIX]`/`[DOCS]` y PR en español).
2. **Revisar impacto cruzado:**
   - ¿El cambio contradice alguna otra referencia dentro de `django-core`, `django-api-saas`, `django-monolith`, `go-core`, `go-backend-patterns`, `django-go-hybrid`, `react-*` o `flutter-*`? Si sí, actualizar ambos en el mismo PR.
   - ¿Requiere pasos de migración en repos existentes? Si sí, añadir sección breve de migración (como `excel-migration-polars.md`).
   - ¿Actualizaste una skill nueva? Verificar que `./install.sh --check` pase y que `README.md` la liste.
3. **Subir `VERSION`** (semver: `PATCH` correcciones/clarificaciones, `MINOR` nuevas referencias/patrones compatibles, `MAJOR` cambio de estándar que requiere migración).
4. **Propagación al equipo:** tras mergear a `main`, cada dev ejecuta:
   ```bash
   engineering-standards-sync
   # o si instaló vía CLI:
   npx skills update
   ```
   Si un proyecto tiene configurado `scripts/check_standards_sync.py`, los demás miembros recibirán un aviso automático (1 vez cada 24h) la próxima vez que trabajen.
5. **Aprobación explícita del usuario y recomendaciones del agente:**
   - Ningún agente de IA debe modificar `engineering-standards` ni propagar actualizaciones sobre la instalación global (`./install.sh` o `engineering-standards-sync`) sin **aprobación explícita del usuario**.
   - **El agente de turno puede recomendar actualizaciones** de forma proactiva cuando identifique un patrón transversal reutilizable, un hallazgo recurrente o un desfase entre el repositorio y `~/.gemini/config/skills/`, detallando la propuesta para que el usuario decida si aprobarla.

---

## 4. Revisión Trimestral Recomendada (15 minutos)

Una vez por trimestre:
1. Revisar `references/` más grandes (> 400 líneas) y dividir o resumir si acumularon detalles obsoletos.
2. Verificar versiones objetivo (`Python`, `Django`, `DRF`, `Ruff`, techo de `django-general-utils`, `Go`, `pgx`, `Next.js/React/MUI`, `Flutter/Dart`, `flutter_bloc`, `dio`, `alchemist`).
3. Retirar guías de migración cuando todos los proyectos activos hayan completado la transición.
4. Confirmar que el repo sigue 100% libre de referencias privadas y con `./install.sh --check` en verde.
