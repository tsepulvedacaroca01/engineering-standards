# MCPs Recomendados y Compatibilidad Multi-Agente

> Guía para equipar el entorno de desarrollo con los servidores **MCP (Model Context Protocol)** de mayor retorno sobre proyectos Django y garantizar que `engineering-standards` funcione sin fricción en **Codex, Gemini / Antigravity, Claude Code, Cursor** y cualquier otro agente compatible con `AGENTS.md` / Agent Skills.
>
> **Regla de presupuesto de tokens:** no instalar decenas de MCPs innecesarios (cada servidor añade definiciones de herramientas al contexto). Mantener solo los 3 esenciales + opcionales puntuales.

---

## 1. MCPs recomendados para proyectos Django

### Esenciales (recomendados para todo el equipo)

| MCP | Para qué sirve en Django | Cuándo usarlo | Cuándo NO usarlo |
|---|---|---|---|
| **Context7** | Traer documentación actualizada y exacta de librerías (`Django 6.x`, `DRF`, `Polars`, `HTMX`, `Bootstrap 5`, `drf-spectacular`, `django-tenants`, `WeasyPrint`, `xlsxwriter`). | Sintaxis nueva, migraciones de versión, flags de CLI, configuración de paquetes. | Lógica de negocio propia, refactorizaciones internas o debugging de código propio. |
| **Playwright MCP** | Navegar la app local, inspeccionar consola/red, validar vistas HTMX, modales, DataTables, Select2, CSP y regresiones visuales tras podar estáticos. | Verificar monolitos, `/panel/`, formularios complejos, auditorías de consola/red. | Como reemplazo de `pytest` para lógica backend pura. |
| **Context Mode** (`context-mode`) | Ejecutar comandos verbosos (`pytest`, `git log`, `EXPLAIN ANALYZE`, builds) e indexar archivos largos fuera de la ventana de contexto. | Sesiones largas, suites de tests, logs extensos o auditorías de rendimiento. | Ediciones directas de archivos pequeños o comandos de 2–3 líneas (`git status`). |

### Opcionales (según necesidad del proyecto)

| MCP | Para qué sirve | Regla de seguridad obligatoria |
|---|---|---|
| **PostgreSQL MCP** (`@modelcontextprotocol/server-postgres` o equivalente) | Inspeccionar tablas, índices, `EXPLAIN ANALYZE` y `pg_stat_user_tables` directamente desde el agente. | **Solo contra BD local de desarrollo** (`localhost` / Docker). Nunca configurar credenciales de escritura contra producción. |
| **GitHub MCP** *(o `gh` CLI)* | Consultar PRs, comentarios de review y logs fallidos de CI sin copiarlos manualmente. | Preferir `gh` CLI si ya está autenticado para ahorrar tokens de schemas MCP. |

---

## 2. Cómo configurarlos en cada agente

> **Seguridad:** nunca commitear API keys reales ni tokens en el repositorio. Usar variables de entorno o archivos de configuración globales del usuario (`~/`).

### A. Claude Code (`~/.claude.json` o CLI)

```bash
# 1. Context7 (HTTP con API key opcional para mayor cuota)
claude mcp add --transport http context7 https://mcp.context7.com/mcp \
  --header "Authorization: Bearer ${CONTEXT7_API_KEY}"

# 2. Playwright MCP
claude mcp add playwright -- npx -y @playwright/mcp@latest

# 3. Context Mode (vía plugin oficial de Claude Code)
# Instalar desde marketplace mksglu/context-mode según su README
```

### B. Codex CLI (`~/.codex/config.toml`)

```toml
[mcp_servers.context7]
url = "https://mcp.context7.com/mcp"
bearer_token_env_var = "CONTEXT7_API_KEY"

[mcp_servers.playwright]
command = "npx"
args = ["-y", "@playwright/mcp@latest"]

[mcp_servers.context-mode]
command = "npx"
args = ["-y", "context-mode"]
```

### C. Gemini CLI / Antigravity (`~/.gemini/settings.json` o `~/.gemini/config/mcp_config.json`)

```json
{
  "mcpServers": {
    "context7": {
      "httpUrl": "https://mcp.context7.com/mcp",
      "headers": {
        "Authorization": "Bearer ${CONTEXT7_API_KEY}"
      }
    },
    "playwright": {
      "command": "npx",
      "args": ["-y", "@playwright/mcp@latest"]
    }
  }
}
```

> En Antigravity, `context-mode` se instala directamente como plugin bajo `~/.gemini/config/plugins/context-mode`.

### D. Cursor (`~/.cursor/mcp.json`)

```json
{
  "mcpServers": {
    "context7": {
      "url": "https://mcp.context7.com/mcp",
      "headers": {
        "Authorization": "Bearer ${CONTEXT7_API_KEY}"
      }
    },
    "playwright": {
      "command": "npx",
      "args": ["-y", "@playwright/mcp@latest"]
    }
  }
}
```

---

## 3. Regla global recomendada para Context7

Para evitar que el agente dependa de memoria desactualizada con Django 6 / Polars / DRF, agregar esta regla breve en `~/.claude/rules/context7.md` y `~/.gemini/config/rules/context7.md` (y equivalente en Codex/Cursor):

- Consultar Context7 (`resolve-library-id` → `query-docs`) antes de asumir APIs, firmas o migraciones de versión de cualquier librería externa.
- Hacer una consulta acotada por concepto; no usarlo para lógica de negocio del proyecto.

---

## 4. Matriz de compatibilidad multi-agente de `engineering-standards`

El repositorio está diseñado para funcionar sin cambios en todos los agentes actuales y futuros:

| Agente | Archivo de entrada del proyecto | Descubrimiento global de skills | Notas clave |
|---|---|---|---|
| **Codex CLI** | `AGENTS.md` | `~/.agents/skills/` (nativo) y `~/.codex/skills/` | `install.sh` enlaza ambos cuando corresponde. |
| **Gemini / Antigravity** | `AGENTS.md` (límite duro **24 KB**) | `~/.gemini/config/skills/` (copia física sincronizada por `install.sh`, sin symlinks hacia el repo) | Evita `Permission denied` por frontera de protección en `read_file(...)` y mantiene `AGENTS.md` < 12 KB. |
| **Claude Code** | `CLAUDE.md` (1 línea: `@AGENTS.md`) | `~/.claude/skills/` (symlink a `~/.agents/skills/`) | Cero divergencia con `AGENTS.md`. |
| **Cursor** | `AGENTS.md` | `~/.agents/skills/` y `~/.cursor/skills/` | No crear reglas duplicadas en `.cursor/rules/*.mdc` para convenciones transversales. |
| **Otros (OpenCode, Windsurf, Copilot, Cline, Zed)** | `AGENTS.md` | `~/.agents/skills/` (estándar abierto Agent Skills) | Compatible también vía `npx skills add <ORG>/engineering-standards -g -y`. |
