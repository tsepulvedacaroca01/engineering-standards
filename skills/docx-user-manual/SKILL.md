---
name: docx-user-manual
description: >
  Flujo reproducible y agnóstico al proyecto para mantener manuales de usuario final en Markdown
  como fuente de verdad y compilarlos automáticamente a Word (.docx) y PDF mediante Pandoc,
  parches OOXML y LibreOffice headless (UNO). Evita pérdida de imágenes, duplicación exponencial
  de `word/media/`, pies de figura fantasma, índice en inglés, tipografía rota en PDF y desfase
  con el código. Activar al crear, actualizar o automatizar manuales de usuario entregados en
  `.docx` y/o `.pdf`.
---

# Manual de Usuario (.docx y .pdf) desde Markdown con Pandoc

Flujo estándar para mantener manuales de usuario final con **Markdown como fuente de verdad
versionada en git** y generar entregables `.docx` y `.pdf` de forma determinista y sin edición
manual en Word.

> **Convención de idioma:** el manual, la documentación de proceso y los scripts/comentarios se
> redactan en **español**; los identificadores de código de los scripts de compilación van en
> **inglés**.

---

## 1. Arquitectura del pipeline y fuente de verdad

- **Fuente editable:** `docs/cliente/guia-usuario.md` (trackeado en git). Nunca editar el `.docx`
  a mano dentro de flujos con agentes.
- **Plantilla de estilos pristina:** un `.docx` base fijo (conservado como referencia inmutable o
  extraído de un commit inicial limpio) que define únicamente estilos (`Título`, `Título1/2/3`,
  cuerpo, márgenes, tema), **sin imágenes acumuladas de rondas previas**.
- **Un solo comando de compilación** (p. ej. `python3 docs/cliente/build_user_manual.py`) regenera
  y valida ambos entregables cada vez que cambia el `.md`:

| Entregable | Ubicación recomendada | Propósito |
|---|---|---|
| Manual editable | `docs/cliente/Guía de Usuario.docx` | Entregable Word para el cliente |
| Manual descargable en app | `static/docs/guia-usuario.pdf` | **Única copia** del PDF en el repo (servida desde el menú/sidebar de la app). No mantener una segunda copia en `docs/` para evitar desincronización |

**Requisitos de entorno:** `pandoc`, `soffice` (LibreOffice) y el módulo `uno` del Python del
sistema. Si `pandoc` no está instalado globalmente, `pypandoc_binary` en un virtualenv temporal
provee un binario portable (`pypandoc/files/`). No se requiere `python-docx`.

---

## 2. Conversión inicial (`docx → Markdown`) y roundtrip seguro

Al importar un manual existente desde Word a Markdown:

```bash
pandoc "docs/cliente/Guía de Usuario.docx" -f docx -t markdown \
  -o docs/cliente/guia-usuario.md \
  --extract-media=docs/cliente/media --wrap=none
```

### Reglas críticas de roundtrip

1. **Usar siempre `-t markdown` (Markdown extendido de Pandoc), nunca `-t gfm`:**
   Con `gfm`, toda imagen con `width`/`height` explícitos se exporta como etiqueta HTML cruda
   `<img>`. Al reconvertir a `.docx`, el *writer* de Pandoc ignora HTML crudo y **las imágenes se
   pierden silenciosamente**. Con `-t markdown`, se emiten como
   `![](ruta){width="..." height="..."}` y sobreviven el roundtrip completo.
2. **Vaciar el alt-text automático de Word antes de compilar:**
   Word inyecta textos alternativos de accesibilidad invisibles (p. ej. *"Interfaz de usuario
   gráfica..."*). Si permanecen en el Markdown, Pandoc los convierte en **pies de figura visibles**
   (`CaptionedFigure`/`ImageCaption`). Limpiarlos antes de generar el `.docx`:

```python
import re
from pathlib import Path

md_path = Path("docs/cliente/guia-usuario.md")
md_path.write_text(
    re.sub(r"!\[[^\]]*\]", "![]", md_path.read_text(encoding="utf-8")),
    encoding="utf-8",
)
```

---

## 3. Compilación (`Markdown → docx`) y prevención de bugs conocidos

```bash
pandoc docs/cliente/guia-usuario.md -f markdown -t docx \
  --reference-doc="/ruta/a/plantilla-pristina.docx" \
  --toc --toc-depth=3 \
  -o "docs/cliente/Guía de Usuario.docx" \
  --resource-path=.
```

### ⚠️ Bug crítico de Pandoc: duplicación exponencial de `word/media/`

**Nunca** usar el `.docx` generado en una iteración previa como `--reference-doc` (ni sobrescribir
el mismo archivo usándolo como referencia).

- **Causa:** Pandoc copia íntegramente `word/media/` desde `--reference-doc` al archivo de salida y
  luego embebe todas las imágenes referenciadas en el Markdown **sin deduplicar**. Cada ronda duplica
  el peso con imágenes huérfanas que no aparecen al contar `<w:drawing>`.
- **Solución:** apuntar `--reference-doc` siempre a la **plantilla pristina inmutable** (recuperable
  p. ej. con `git show <commit-base>:<ruta-plantilla.docx> > /tmp/plantilla.docx`).
- **Verificación obligatoria en el script de build:** contar los archivos reales dentro de
  `word/media/` en el ZIP de salida y confirmar que sea exactamente
  `<imágenes del Markdown> + <partes propias de la plantilla pristina>`:

```python
import zipfile

with zipfile.ZipFile("docs/cliente/Guía de Usuario.docx") as zf:
    media_files = [name for name in zf.namelist() if name.startswith("word/media/")]
    print("Partes en word/media/:", len(media_files))
```

---

## 4. Parches OOXML sobre `word/document.xml`

Reescribir únicamente `word/document.xml` dentro del `.docx` (archivo ZIP) copiando el resto de
entradas intactas. **Validar siempre el XML resultante con `xml.dom.minidom.parseString(...)`**
antes de escribir el archivo final para evitar corrupción silenciosa al abrir en Word.

### 4.1 Traducir el título del Índice

Pandoc fija el encabezado del índice en inglés (`Table of Contents`) ignorando `-M lang=es` y la
plantilla.
- Reemplazar únicamente el nodo visible `<w:t xml:space="preserve">Table of Contents</w:t>` por
  `<w:t xml:space="preserve">Índice</w:t>`.
- **No tocar** `docPartGallery w:val="Table of Contents"`: es un identificador interno de Quick
  Parts de Word, no texto visible.
- **Números de página (`w:dirty="true"`):** Pandoc no pagina documentos. Avisar al lector que Word
  los calcula al abrir o con clic derecho → **Actualizar campo** (`F9`).

### 4.2 Portada centrada en página propia (antes del Índice)

1. Declarar el título en frontmatter YAML al inicio del `.md`:

```yaml
---
title: "Nombre del Sistema — Manual de Usuario"
---
```

   Pandoc renderiza `title` antes del Índice usando el estilo `Title` de la plantilla (verificar el
   `styleId` real en `styles.xml`, ej. `Title` o `Ttulo` en plantillas en español).
2. En `word/document.xml`, extraer `<w:pgSz .../>` y `<w:pgMar .../>` del `<w:sectPr>` final del
   `<w:body>` (mismo tamaño y márgenes que el documento) e insertar dentro del `<w:pPr>` del párrafo
   del título:
   - `<w:jc w:val="center"/>` (centrado horizontal).
   - `<w:sectPr>{pgsz}{pgmar}<w:vAlign w:val="center"/></w:sectPr>` (salto de sección con centrado
     vertical, respetando el orden estricto del esquema OOXML: `pgSz` → `pgMar` → `vAlign`).

---

## 5. Exportación a PDF con LibreOffice headless (UNO)

Al compilar el PDF automáticamente desde el `.docx`:

1. **Actualizar índices dos veces vía UNO** antes de exportar a PDF: la primera pasada rellena los
   números de página faltantes y puede alterar la extensión del índice; la segunda ajusta la
   paginación final.
2. **Sustitución temporal de fuentes propietarias:** tipografías exclusivas de Microsoft 365 (como
   `Aptos` / `Aptos Display`) no existen en Linux; sin intervención, LibreOffice cae a una fuente
   serif (p. ej. `Noto Serif`). Reemplazar la fuente en `word/theme/theme1.xml` (p. ej. `Aptos` →
   `Liberation Sans`) **únicamente sobre una copia temporal** usada para generar el PDF, dejando el
   `.docx` entregado con su tipografía original intacta.
3. Si se requiere fidelidad tipográfica exacta de Word para una entrega formal, exportar el PDF
   directamente desde Word (*Guardar como PDF*) y reemplazar `static/docs/guia-usuario.pdf`.

---

## 6. Validación antes de entregar

Antes de commitear los entregables:
- [ ] Conteo de encabezados en el `.md` (`^#`) coincide con los estilos `Heading`/`Título` en
  `word/document.xml`.
- [ ] Conteo de `<w:drawing>` en `word/document.xml` coincide con las imágenes referenciadas en el
  Markdown.
- [ ] Conteo total en `word/media/` equivale exactamente a `<imágenes del contenido> + <media de plantilla pristina>`.
- [ ] `word/document.xml` parsea limpio con `xml.dom.minidom.parseString`.
- [ ] Revisión visual del `.docx` (en Word) y del `.pdf` (índice con números de página, portada
  centrada, sin pies de figura automáticos). Al iterar sin automatización completa, generar primero
  una copia de prueba o confiar en `git checkout --` si algo falla en la revisión visual.

---

## 7. Estructura y convenciones de escritura del manual

Mantener una jerarquía consistente de hasta 4 niveles con `--toc-depth=3` (así el índice muestra
módulo → subsección → ítem, pero oculta el detalle interno `####`):

```markdown
# Primeros pasos
## Inicio de sesión
## Navegación y permisos
## ¿Qué es un mantenedor?

# <Módulo>
## Mantenedores
### <Mantenedor A>
## Procesos
### <Proceso A>
#### Requisitos
#### Proceso
#### Consideraciones
## Reportes                  (opcional: pantallas de solo lectura / tablas pivot)
### <Reporte A>
## Preguntas Frecuentes
### ¿<Pregunta formulada por el usuario>?

# Glosario
```

### Reglas editoriales

- **Lenguaje 100% de usuario final:** usar etiquetas visibles en la interfaz, nombres completos de
  permisos y estados exactos entre negritas (`**"Pendiente"**`). **Nunca** mencionar nombres de
  modelos, campos técnicos, query params, migraciones, señales ni bugs internos.
- **Secciones fijas:**
  - `# Primeros pasos` explica una sola vez inicio de sesión, permisos visibles y qué es un
    mantenedor (no repetirlo por módulo).
  - `# Glosario` va al final como lista plana alfabética (`- **Término**: definición`); si un
    término ya tiene sección propia, referenciarla en vez de duplicarla.
  - Subsecciones pendientes se mantienen con el encabezado y placeholder `*[PENDIENTE: ...]*` para
    preservar la estabilidad del índice.
- **Plantillas por subsección:**
  - **Mantenedores:** propósito + declaración explícita de dependencias (**tiene** / **no tiene**
    dependencia de otros mantenedores) + lista de campos visibles + captura (o placeholder) + bloque
    opcional `IMPORTANTE: **...**` para reglas no obvias.
  - **Procesos:** dónde se dispara (menú + nombre exacto del botón en negrita) + `#### Requisitos` +
    `#### Proceso` (pasos ordenados) + `#### Consideraciones` + captura.
  - **Reportes:** propósito y acceso + `**Filtros disponibles:**` + estructura (niveles/columnas) +
    captura + notas de visibilidad por permisos si aplican.
  - **Preguntas Frecuentes:** pregunta en `###` con `¿...?`, respuesta directa en 1–3 párrafos, sin
    subtítulos ni capturas.
- **Verificar siempre contra la implementación real:** antes de documentar un campo o flujo,
  contrastar con la documentación de negocio y el código real (ej. `serializer.create()` / vistas)
  para no documentar como funcional un campo incompleto; si existe una limitación temporal vigente,
  explicitarla en un bloque `IMPORTANTE`.
