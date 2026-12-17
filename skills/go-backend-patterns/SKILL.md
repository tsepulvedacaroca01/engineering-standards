---
name: go-backend-patterns
description: >-
  Patrones avanzados de backend en Go para plataformas SaaS multi-tenant (schemas PostgreSQL con
  SET LOCAL search_path), WebSockets en tiempo real con coder/websocket y PostgreSQL LISTEN/NOTIFY
  sin Redis, paneles SSR con templ + HTMX + Bootstrap 5 + embed.FS + CSP, y pipelines ETL/archivos
  en streaming (Excel con excelize, ZIP/CSV, ClamAV, GCS, Gemini y correo transaccional).
  Usar siempre que un proyecto o servicio Go implemente multi-tenancy, tiempo real, SSR o ETL.
---

# go-backend-patterns — Patrones SaaS, Tiempo Real, SSR y ETL en Go

Skill aditiva a [`go-core`](../go-core/SKILL.md) para construir servicios o aplicaciones completas en Go con capacidades SaaS multi-tenant, WebSockets, paneles server-rendered o procesamiento masivo de archivos.

> **Idioma:** prosa, documentación y comentarios de código en **español**; identificadores técnicos en **inglés**.

---

## Principios transversales

1. **Aislamiento multi-tenant por transacción (`SET LOCAL search_path`):** en Go nunca usar `SET search_path` de sesión sobre conexiones compartidas en un pool. Ejecutar siempre `SET LOCAL search_path TO <schema>, public` dentro de la transacción (`pgx.Tx`), lo que además garantiza compatibilidad total con rollbacks y PgBouncer.
2. **Resolución estricta por `Host`:** resolver el tenant activo desde la cabecera `Host` verificada (nunca desde `X-Forwarded-Host` no sanitizado) y validar pertenencia del usuario al tenant en **cada** request HTTP y handshake WebSocket.
3. **Tiempo real sin Redis opcional mediante `LISTEN/NOTIFY`:** un gateway WebSocket en Go mantiene **una única conexión dedicada** (`LISTEN`) fuera de `pgxpool` para sincronizar mensajes entre réplicas sin infraestructura de caché adicional.
4. **Panel SSR limpio (`templ` + HTMX):** aplicar la misma frontera estricta de arquitectura web del equipo — navegación entre páginas con `<a href>` normal y HTMX reservado para modales, formularios hijos y fragmentos parciales; estáticos compilados con `embed.FS` y CSP estricto con `nonce`.
5. **Streaming en memoria constante para ETL y archivos:** procesar ZIPs, CSVs, Excel (`excelize` `StreamWriter`), subidas a ClamAV y blobs en GCS como `io.Reader`/`io.Writer` sin cargar archivos completos en RAM.

---

## Mapa de referencias (`references/`)

| Si la tarea involucra... | Leer archivo |
|---|---|
| Multi-tenancy por schema PostgreSQL, `SET LOCAL search_path`, clonado de schema y batch por tenant | [references/multitenancy-schemas.md](references/multitenancy-schemas.md) |
| WebSockets (`coder/websocket`), Hub `(tenant, user)`, JWT handshake y `LISTEN/NOTIFY` multi-réplica | [references/websockets-and-realtime.md](references/websockets-and-realtime.md) |
| Panel interno / monolito SSR con `a-h/templ`, HTMX, Bootstrap 5, `embed.FS`, CSP y PDFs | [references/ssr-templ-htmx.md](references/ssr-templ-htmx.md) |
| Streaming ZIP/CSV/Excel (`excelize`), ClamAV `INSTREAM`, GCS + IAM SignBytes, Gemini y emails | [references/etl-streaming-and-files.md](references/etl-streaming-and-files.md) |
