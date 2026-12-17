# Docker Optimizado (`distroless`) y Despliegue en GCP / Proxmox

> Referencia de [`go-core`](../SKILL.md). Cubre construcción multi-stage liviana (`~20–35 MB`), conexión Cloud SQL, Secret Manager, Artifact Registry, Cloud Run y Proxmox.

---

## 1. `Dockerfile` multi-stage de producción (`~20–35 MB`)

```dockerfile
# syntax=docker/dockerfile:1.7

FROM golang:1.24-bookworm AS builder
WORKDIR /src

# Copiar solo manifiestos primero para cachear dependencias
COPY go.mod go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod \
    go mod download

COPY . .

ARG TARGET=api
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
    go build -trimpath -ldflags="-s -w" -o /out/app ./cmd/${TARGET}

# Runtime mínimo sin shell ni gestores de paquetes (~20-35 MB totales)
FROM gcr.io/distroless/static-debian12:nonroot
WORKDIR /app

COPY --from=builder /out/app /app/app
# Si requiere zona horaria específica (ej. America/Santiago) sin tzdata del SO:
# usar `import _ "time/tzdata"` en main.go o copiar /usr/share/zoneinfo.

USER nonroot:nonroot
EXPOSE 8000
ENTRYPOINT ["/app/app"]
```

- **`import _ "time/tzdata"`:** obligatorio en `cmd/*/main.go` cuando se corre sobre `distroless/static` y se usa `time.LoadLocation("America/Santiago")`, ya que `distroless/static` no incluye base `zoneinfo` del SO.
- **`.dockerignore` estricto:** excluir `.git/`, `docs/`, `*.md`, `*_test.go`, `bin/`, `tmp/`, `.env*`.
- **Caché en Cloud Build:** usar `docker buildx build --cache-from/--cache-to type=registry,mode=max` y `--provenance=false` para evitar índices OCI con manifiestos huérfanos.

---

## 2. Cloud SQL y Cloud Run (Servicios y Jobs)

- **Conexión Unix Socket en Cloud Run (sin proxy sidecar):**
  - Cloud Run monta `/cloudsql/<PROJECT>:<REGION>:<INSTANCE>` al usar `--add-cloudsql-instances`.
  - Con `pgx/v5`, pasar `host=/cloudsql/<PROJECT>:<REGION>:<INSTANCE>` en la URL o `pgxpool.ParseConfig` (ej. `postgres://user:pass@/dbname?host=/cloudsql/...`).
- **Dimensionamiento recomendado en Cloud Run:**
  - **API REST Go:** `--cpu=1`, `--memory=256Mi` (o `512Mi` si procesa archivos), `--concurrency=80`, `--cpu-boost`.
  - **Worker HTTP I/O-bound:** `--cpu=0.5` o `1`, `--memory=256Mi`, `--concurrency=40`, `--no-allow-unauthenticated`, `--ingress=internal`.
  - **WebSocket Gateway:** `--cpu=0.5` o `1`, `--memory=256Mi`, `--concurrency=200+`, `--timeout=3600`.
  - **Cloud Run Jobs CLI:** una sola imagen compartida variando `--args="<subcomando>"` y `--memory=256Mi–512Mi`.
- **Egress de red fijo:** si el servicio/job habla con APIs externas que filtran por IP (ej. proveedores de correo o pasarelas), copiar `--network=default --subnet=default --vpc-egress=all-traffic` (Cloud NAT).

---

## 3. Secret Manager y Artifact Registry

- **Secretos:** misma regla de seguridad del equipo — nunca archivos `.env.production` versionados ni en la imagen. Montar desde Secret Manager con versión fijada (`NOMBRE=env-<proyecto>-NOMBRE:<version>`) y `--clear-env-vars` para garantizar rollbacks consistentes.
- **Protección de imágenes de Jobs (`keep-job-images`):** al igual que en Django, etiquetar la imagen vigente de cada Cloud Run Job como `job-<nombre-job>` tras desplegarlo para evitar que políticas de limpieza borren una imagen referenciada por un job que corre una vez al mes.

---

## 4. Despliegue en Proxmox / VPS (Docker Compose + Nginx)

- Contenedor Go detrás de **Nginx** (con compresión Brotli/Gzip y proxy `Upgrade`/`Connection` si expone WebSockets).
- Restringir PostgreSQL a `127.0.0.1:5432` (no exponer públicamente), usar volúmenes nombrados y rotación de logs `json-file` (`max-size: 20m`, `max-file: 5`).
- En servicios con WebSockets o streams SSE detrás de Nginx, configurar `proxy_read_timeout 3600s` y `proxy_buffering off` en las rutas correspondientes.
