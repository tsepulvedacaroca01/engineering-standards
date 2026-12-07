---
name: react-library
description: >
  Estándares para desarrollar, empaquetar, probar, mantener y publicar librerías compartidas de
  React, TypeScript y Material UI instalables entre múltiples aplicaciones (componentes comunes,
  hooks, utilidades de formato/tema/validación) gestionadas con pnpm y tsup. Cubre exports por
  subruta sin barrel files, typesVersions, gobernanza de peerDependencies (MUI v7 vs v9, React 19,
  Next 16), tests unitarios en Jest/Docker, publicación segura en GitHub Packages con BuildKit
  secrets e `ignore-scripts=true`, y dry-run en aplicaciones consumidoras. Activar al trabajar en
  cualquier paquete o librería React/TS/MUI reutilizable entre proyectos.
---

# Librerías React / TypeScript / MUI Reutilizables

Guía de ingeniería para paquetes compartidos (`@<org>/*`) consumidos por múltiples aplicaciones
React/Next.js y publicados en un registro privado (p. ej. GitHub Packages) bajo gestión con `pnpm`.

> **Convención de idioma:** toda la documentación, comentarios, JSDoc, commits y PRs se escriben en
> **español**. Los identificadores de código (módulos, componentes, hooks, tipos y rutas de archivo)
> se escriben en **inglés**.

---

## Referencia detallada

| Área | Referencia | Cuándo consultarla |
|---|---|---|
| **Empaquetado, testing y publicación** | [references/packaging-and-testing.md](references/packaging-and-testing.md) | Monorepo `pnpm` + `tsup` (ESM/CJS/d.ts), subpath exports sin barrel files, `typesVersions` para `moduleResolution: "node"`, gobernanza de `peerDependencies` (MUI v7 vs v9, React 19, Next 16), Jest en Docker, publicación segura en GitHub Packages con BuildKit `--mount=type=secret,id=npmrc` + `ignore-scripts=true` y dry-run en consumidores |

---

## 1. Principios de una librería React/MUI (vs aplicación consumidora)

1. **Solo primitivas agnósticas de negocio:** la librería contiene utilidades puras (fechas, números,
   colores WCAG, validación), hooks genéricos y componentes UI reutilizables. **Nunca** contiene
   entidades de dominio, endpoints específicos de un producto, textos de una marca ni estado Redux de
   una app concreta.
2. **Framework y UI como `peerDependencies`, nunca en `dependencies`:** `react`, `react-dom`,
   `@mui/material`, `@mui/icons-material`, `@emotion/react`, `@emotion/styled`, `next` o `formik`
   viven en `peerDependencies` (y `devDependencies` para compilación/tests). Empaquetarlos o
   duplicarlos en `dependencies` provoca instancias duplicadas de React/Emotion y rompe contextos
   (`useTheme`, `useFormikContext`).
3. **Subpath exports granulares compatibles con `no-barrel-files`:** exponer cada módulo o familia
   acotada como entrada independiente (`@<org>/ui-utils/mui/readableColor`,
   `@<org>/ui-utils/hooks/useAutosave`) con `sideEffects: false`. Nunca forzar un barrel único en la
   raíz que arrastre MUI, date-pickers o dependencias pesadas a consumidores que solo importan una
   función de formato.
4. **Respetar imports por ruta de MUI dentro de la librería:** todo componente que use MUI importa
   `@mui/material/<Component>` y `@mui/icons-material/<Icon>` por ruta y utiliza `slots`/`slotProps`
   cuando declara soporte para MUI v9, garantizando tree-shaking en cualquier bundler consumidor.
5. **Compatibilidad SSR (`"use client"` / sin `window` al importar):** ningún módulo debe acceder a
   `window`, `document` o `localStorage` en el top-level. Marcar con `'use client'` las entradas con
   hooks o estado cliente cuando los consumidores usen Next.js App Router o RSC.

---

## 2. Compatibilidad hacia atrás y ciclo de vida de API pública

### 2.1 Deprecaciones controladas sin romper consumidores

- Al renombrar o mover una utilidad o componente público:
  1. Mantener el subpath antiguo en `package.json` (`exports` y `typesVersions`) durante al menos un
     ciclo menor, delegando a la nueva implementación.
  2. Emitir una advertencia única en desarrollo (`process.env.NODE_ENV !== 'production'` con `Set` de
     claves ya avisadas para no inundar la consola) y anotar el símbolo con `@deprecated` en JSDoc.
  3. Usar siempre el nuevo subpath dentro de la propia librería y en tests nuevos.
- **SemVer estricto:**
  - `patch`: correcciones internas sin alterar firmas ni `peerDependencies`.
  - `minor`: nuevos subpaths, props opcionales hacia atrás compatibles o ampliación de rango de peers.
  - `major`: eliminación de subpaths/props deprecados, cambios de firma o subida del piso mínimo de
    React/MUI/Next.

### 2.2 Higiene entre versiones de React, Next.js y Material UI

| Zona crítica | Regla obligatoria |
|---|---|
| **MUI v7 vs v9 en consumidores mixtos** | Si conviven apps en MUI v7 y v9, usar solo APIs comunes (`slots`/`slotProps`, `Grid` v2, color de `Typography` en `sx`, iconos `*Outlined`). Si una feature exige v9 exclusivo, publicar un `major` separado con `peerDependencies` explícito (`^9.0.0`). |
| **React 19 y React Compiler** | No mutar refs durante el render; evitar depender de `defaultProps` en function components (eliminado en React 19); pasar `ref` como prop estándar sin `forwardRef` donde el piso sea React 19 (mantener `forwardRef` solo si aún se soporta React 18). |
| **Next.js 16 (Pages y App Router)** | No importar `next/router` en el root de módulos compartidos; aceptar `href`/`LinkComponent` inyectado o aislar integraciones de Next en un subpath dedicado (`@<org>/pkg/next/*`). |
| **Resolución de tipos dual** | Publicar siempre `exports` (ESM + CJS + `types`) **y** `typesVersions` en `package.json` para que proyectos con `moduleResolution: "bundler"|"node16"` y legados con `moduleResolution: "node"` resuelvan los mismos subpaths sin errores de TypeScript. |

---

## 3. Gobernanza de versiones y publicación a consumidores

1. **La librería manda sobre el rango de peers de los consumidores:** antes de subir MUI, React o
   Next.js en una aplicación consumidora, validar y ampliar el rango de `peerDependencies` (y correr
   la matriz de compatibilidad) **primero en la librería**.
2. **Los cambios no se propagan solos:** los consumidores fijan versiones exactas en `pnpm-lock.yaml`;
   no reciben correcciones hasta actualizar su dependencia (`pnpm up @<org>/<pkg>`).
3. **Flujo obligatorio de cambio y release:**
   - Trabajar en rama o `git worktree` dedicado y verificar línea base (`pnpm test`, `pnpm typecheck`,
     `pnpm lint`, `pnpm build`).
   - Validar el paquete empaquetado (`pnpm pack`) con un **dry-run en al menos una app consumidora**
     antes de publicar la versión en el registro (ver [references/packaging-and-testing.md](references/packaging-and-testing.md)).
   - Publicar desde CI/Docker con secretos montados efímeramente (nunca tokens en capas de imagen ni
     en `.npmrc` versionado) e `ignore-scripts=true` activo.
   - Indicar en las notas de release qué consumidores se benefician, cambios de `peerDependencies` y
     el comando exacto de adopción.

---

## 4. Calidad de código y alcance de cambios

- **Lint y typecheck acotados al cambio en código legado:** no refactorizar módulos ajenos de paso;
  exigir `eslint` y `tsc --noEmit` limpios sobre todo archivo creado o modificado.
- **Bugs preexistentes confirmados:** si los tests de caracterización revelan un bug heredado fuera
  del alcance, fijar el comportamiento actual con un test documentado y coordinar su corrección como
  cambio explícito (o `major` si los consumidores dependen del comportamiento previo).
