---
name: dev-planning
description: >
  Metodología estructurada para planificar, ordenar en etapas, estimar (con apoyo de agentes de IA)
  y presentar propuestas de desarrollo al cliente antes de escribir código. Cubre el principio
  modelo → soporte → interfaz, etapas de máximo 2 semanas con holgura, factor de ajuste con IA y
  calibración real, definiciones progresivas `D#` con propuesta por defecto, formato de documento
  al cliente y checklist de dimensionamiento por ítem. Activar al recibir documentos de
  requerimientos, cambios de alcance o solicitudes de estimación y cronograma.
---

# Planificación de Desarrollo, Estimación y Propuesta al Cliente

Metodología para responder a un documento de requerimientos o actualización de alcance con
**plazo, orden de ejecución, impacto y decisiones pendientes** antes de comenzar a programar.

> **Convención de idioma:** los planes internos, bitácoras, tablas de decisiones y propuestas al
> cliente se redactan en **español**.

---

## 1. Orden de etapas: Modelo → Soporte → Interfaz

El objetivo principal del ordenamiento es **validar las cifras persistidas una sola vez** y evitar
rehacer revisiones con el cliente:

1. **Modelo de negocio primero:** reglas de clasificación, ingesta/procesamiento de archivos y
   cálculos (todo lo que altera datos o cifras ya persistidas).
2. **Soporte después:** nuevas estructuras de datos, permisos, auditoría y respaldos (no cambian
   cifras o las consumen ya validadas).
3. **Interfaz al final:** pantallas, paneles, filtros, buscadores y acciones nuevas construidos
   sobre reglas y cifras ya aprobadas.

### Reglas de agrupación y dependencias

- **Agrupar por entidad o fuente de datos, no solo por capa técnica:** si dos conjuntos de reglas
  afectan entidades independientes, separar cada entidad en su propio ciclo de validación y
  reproceso para no mezclar revisiones.
- **Un único reproceso histórico por entidad:** cuando recalcular períodos cerrados sobrescribe
  cifras vigentes sin versionado previo:
  1. Respaldar los datos vigentes antes de reprocesar.
  2. Implementar **todas** las reglas de esa entidad antes de ejecutar el reproceso (nunca regla por
     regla).
- **Ítems neutros respecto a cifras** (permisos, buscadores, UX menor): ubicar según sus
  dependencias funcionales (ej. un botón que ejecuta una acción va después del permiso que lo
  protege; una copia de resultados va después del reproceso).
- **Aislar la mayor incertidumbre:** colocar el ítem con más definiciones abiertas solo o al final de
  su bloque para que no bloquee entregas anteriores.
- **Respetar dependencias de datos:** vistas o paneles que consumen tablas derivadas o snapshots van
  después de crear dichas tablas y ejecutar su carga histórica.
- **Extracciones híbridas Django + Go o migraciones Django → Go:** seguir el playbook de 6 fases de
  `django-go-hybrid`: (1) exigir **baseline medido** (RAM/latencia/SQL) antes de abrir etapa de código,
  (2) construir contratos compartidos (auth/tenant/esquema) + oráculos de paridad antes de mover tráfico,
  y (3) ejecutar *cutover* reversible por balanceador o cola sin migraciones destructivas de esquema.

---

## 2. Etapas acotadas a 2 semanas con holgura explícita

- **Tope estricto: 2 semanas (10 días hábiles) de desarrollo por etapa.** Si un bloque no cabe,
  **dividir la etapa o mover ítems**; nunca estirar la duración de la etapa.
- **Holgura obligatoria (~15%):** el esfuerzo estimado de cada etapa no supera **~8,5 días** y el
  extremo alto del rango nunca supera **10 días**. La holgura absorbe ajustes post-validación,
  feriados e imprevistos.
- **Gestión de desvíos:** si una etapa amenaza su extremo alto, acordar con el cliente qué funciones
  de menor prioridad se posponen **antes** de extender el plazo.
- **Cierre orientado a negocio:** cada etapa concluye con una **ventana de validación del cliente
  agendada** (no solo un despliegue técnico) y declara explícitamente sus ítems, semanas, esfuerzo
  (estimado + rango) y holgura sobre 10 días.

---

## 3. Estimación con apoyo de agentes de IA

El desarrollo se ejecuta con agentes de IA supervisados por el desarrollador y respaldados por
pruebas automatizadas (oráculos y fixtures):

1. **Línea base sin IA:** estimar cada ítem primero sin IA como un **rango (mín–máx)** incluyendo
   implementación, pruebas automatizadas y documentación.
2. **Factor de ajuste en construcción (~0,6):** aplicar una reducción aproximada del ~40% solo al
   esfuerzo de **construcción** (código, tests, docs técnicas, manual de usuario). Declararlo
   siempre como **supuesto de planificación**, no como garantía ni medición previa.
3. **Lo que la IA NO acelera (factor 1,0):** definiciones de negocio, reuniones y validaciones del
   cliente, reprocesos de períodos cerrados y ventanas de puesta en producción se presupuestan sin
   reducción.
4. **Calibración tras la Etapa 1:** al cerrar la primera etapa, comparar esfuerzo real vs estimado.
   Si el ahorro real resulta menor al supuesto, informar al cliente y reajustar el alcance de etapas
   posteriores manteniendo el tope de 2 semanas.
5. **Garantía de calidad:** todo código generado se revisa manualmente y pasa la suite completa.
   Cuando un oráculo de tests cambia por diseño, **nunca regenerar el snapshot a ciegas**: validar
   el nuevo resultado con negocio.
6. **Formato de cifras y equipo base:** reportar el **punto medio como estimado** acompañado siempre
   del **rango completo**. Asumir un escenario conservador de **1 desarrollador tiempo completo +
   agente IA** (sumar desarrolladores amplía la holgura).

---

## 4. Definiciones progresivas (`D#`) y gobierno semanal

No se requiere 100% de definiciones cerradas para iniciar; el proyecto opera con **seguimiento
semanal** (reunión o correo estructurado) para cerrar definiciones justo a tiempo:

- Cada definición abierta recibe un **ID único (`D1`, `D2`, ...)**, una **propuesta por defecto**,
  los **ítems afectados** y la **semana límite** antes de la cual se necesita (previa al primer ítem
  que depende de ella).
- **Regla de avance por defecto:** salvo indicación contraria antes de la fecha límite, se avanza
  con la propuesta por defecto.
- **Control de cambios:** si el cliente decide algo distinto después de haber avanzado con el
  default, evaluar el impacto en conjunto contra el presupuesto de la etapa y acordar ajuste de
  alcance/plazo antes de rehacer trabajo. Declarar este riesgo explícitamente en la propuesta.
- **Bitácora de seguimiento:** mantener en el plan interno el estado actualizado de cada decisión
  (`pendiente` / `acordada` / `cambió`) y los acuerdos de cada reunión semanal.

---

## 5. Estructura y redacción del documento al cliente

Mantener dos documentos sincronizados: el **plan interno** en `docs/negocio/NN-plan-<proyecto>.md`
(con detalle técnico) y la **propuesta al cliente** (exportada a PDF tamaño carta, revisada
internamente antes de enviar).

### Estructura de la propuesta al cliente

1. **Resumen ejecutivo y plazo:** número de etapas, plazo total, esfuerzo estimado con rango,
   holgura, principio de ordenamiento, uso de IA, cadencia semanal y qué queda fuera de alcance.
2. **Orden de implementación:** tabla `Etapa → Contenido → Requerimientos → Semanas → Esfuerzo → Holgura`
   y justificación del orden.
3. **Cronograma semanal:** desarrollo, ventanas de validación del cliente e hitos de entrega.
4. **Detalle por etapa e ítem:** *Qué se entrega*, **Interfaz afectada**, **Funciones del sistema
   (vista general)**, criterio de validación del cliente y esfuerzo.
5. **Decisiones abiertas y calendario (`D#`):** tabla `ID → Decisión → Propuesta por defecto →
   Impacto` más cronograma de «Cuándo se necesita cada decisión».
6. **Supuestos, uso de IA, exclusiones/opcionales y riesgos del plazo.**

### Reglas de redacción al cliente

- **Frontend detallado, backend de alto nivel:** describir con precisión lo que el usuario ve y hace
  (ubicación en el menú, campos, filtros, columnas, botones, mensajes de validación, estados vacíos,
  totales rotulados y permisos). Describir el backend solo por capacidades generales (reglas,
  validaciones, reproceso, pruebas).
- **Cero identificadores técnicos en el documento al cliente:** sin rutas de archivos, nombres de
  modelos, clases, funciones ni tablas (esos viven únicamente en el plan interno).
- **Cifras respaldadas por datos reales:** medir impacto con fixtures o archivos entregados por el
  cliente (p. ej. «la nueva regla alcanza 674 registros del período de ejemplo») en lugar de
  suposiciones abstractas.
- **Tono constructivo ante inconsistencias en insumos:** discrepancias o columnas inesperadas en
  planillas/anexos del cliente se presentan como «necesitamos confirmar», nunca como errores.
- **Exclusiones y opcionales valorizados:** listar explícitamente qué no está incluido y su costo
  estimado si el cliente quisiera incorporarlo (p. ej. roles personalizados, deshacer, auditoría
  campo por campo).

---

## 6. Checklist obligatorio de dimensionamiento por ítem

Ningún ítem se considera dimensionado hasta responder todos los puntos:

- [ ] **Pantallas afectadas:** qué cambia en menú, filtros, columnas, botones, mensajes y
  exportaciones (Excel/PDF).
- [ ] **Capacidades de backend:** reglas de negocio, lectura de archivos, cálculos, migraciones y
  permisos involucrados.
- [ ] **Impacto en cifras persistidas:** si modifica datos ya guardados, entra en protocolo de
  respaldo + reproceso único por entidad + validación explícita.
- [ ] **Oráculos de tests:** qué fixtures/snapshots cambian por diseño y qué referente de negocio
  aprobará las nuevas cifras esperadas.
- [ ] **Migraciones:** cambios de esquema, choices o migraciones de datos/permisos requeridas.
- [ ] **Permisos en todas las capas:** página, API, menú y nivel de fila cuando aplique (ocultar en
  el menú nunca protege el endpoint).
- [ ] **Documentación y manual de usuario:** qué docs internos y secciones del manual de usuario
  (`.docx`/`.pdf`) deben actualizarse.
- [ ] **Dependencia de decisiones `D#`:** de qué decisión abierta depende y en qué semana límite.
- [ ] **Datos de ejemplo:** qué archivos o casos de prueba del cliente faltan para validar el ítem.

---

## 7. Flujo paso a paso para armar un plan nuevo

1. Leer el documento de requerimientos y todos sus anexos; cuantificar el impacto contra fixtures o
   datos de ejemplo disponibles.
2. Construir una **tabla de equivalencias** traduciendo el vocabulario del cliente al dominio del
   código en el plan interno.
3. Dimensionar cada ítem en rango (sin IA y ajustado) y clasificarlo por capa
   (`modelo` / `soporte` / `interfaz`) y por entidad.
4. Armar etapas de <= 2 semanas respetando holgura (~8,5 días estimados, <= 10 días máximo) y
   agendar ventanas de validación en el cronograma semanal.
5. Registrar todas las decisiones abiertas (`D1`, `D2`, ...) con propuesta por defecto y semana
   límite.
6. Redactar el plan interno (`docs/negocio/NN-plan-<proyecto>.md`) y derivar el documento limpio
   para el cliente.
7. Registrar cualquier deuda técnica o hallazgo descubierto al auditar el código en la documentación
   de negocio/arquitectura del proyecto (no dejarlo enterrado solo en el plan).
8. En cada seguimiento semanal, actualizar estados de `D#` y la bitácora; al cerrar cada etapa,
   contrastar esfuerzo real vs estimado y recalibrar.
