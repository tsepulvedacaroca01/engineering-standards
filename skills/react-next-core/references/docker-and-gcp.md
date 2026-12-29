# Docker Standalone, Cloud Run (GCP), Secret Manager y Proxmox

Convenciones de empaquetado de producción para monorepos Nx + Next.js, aceleración de Cloud Build con BuildKit, despliegue sin secretos en claro en Cloud Run detrás de un balanceador HTTPS único, staging protegido con Cloud Armor + Cloud NAT, y despliegue alternativo en Proxmox con Nginx + Brotli.

---

## 1. `.dockerignore` obligatorio

Excluir todo lo que no entra al build para evitar subir MB innecesarios y que editar docs/tests invalide la capa `COPY . .`:

```dockerignore
.git
.github
.agents
.vscode
.idea
.nx
node_modules
dist
coverage
**/*.tsbuildinfo
tmp
docs
**/*.md
apps/*-e2e
apps/*/.next
.env
.env.*
apps/*/.env
apps/*/.env.*
.playwright-cli
.nvmrc
docker-compose*.yml
```

---

## 2. `Dockerfile` multi-stage standalone (3 etapas)

```dockerfile
# syntax=docker/dockerfile:1.7

# ==========================================
# ETAPA 1: Dependencias (solo manifiestos → máximo cache hit)
# ==========================================
FROM node:24.24.0-alpine AS deps

ENV HUSKY=0
ENV CYPRESS_INSTALL_BINARY=0
ENV BUN_INSTALL_CACHE_DIR=/tmp/bun-cache
WORKDIR /app

# Versión fija de Bun copiada desde la imagen oficial (nunca `latest`): evita invalidar `deps`
COPY --from=oven/bun:1.5.0-alpine /usr/local/bin/bun /usr/local/bin/bun
RUN ln -s /usr/local/bin/bun /usr/local/bin/bunx

COPY package.json bun.lock bunfig.toml ./

RUN bun install --frozen-lockfile && rm -rf /tmp/bun-cache

# ==========================================
# ETAPA 2: Build de Next.js (standalone)
# ==========================================
FROM deps AS builder

ENV NODE_ENV=production
ENV NEXT_TELEMETRY_DISABLED=1
ENV NX_DAEMON=false
ENV NX_TUI=false

COPY . .

# Variables públicas incrustadas en BUILD time (después de COPY . . para no invalidar `deps`)
ARG NEXT_PUBLIC_APP_VERSION=dev
ENV NEXT_PUBLIC_APP_VERSION=$NEXT_PUBLIC_APP_VERSION
ARG NEXT_PUBLIC_ROOT_DOMAIN=
ENV NEXT_PUBLIC_ROOT_DOMAIN=$NEXT_PUBLIC_ROOT_DOMAIN
ARG NEXT_PUBLIC_BASE_URL=
ENV NEXT_PUBLIC_BASE_URL=$NEXT_PUBLIC_BASE_URL
ARG NEXT_PUBLIC_GTM_ID=
ENV NEXT_PUBLIC_GTM_ID=$NEXT_PUBLIC_GTM_ID

# `--excludeTaskDependencies`: evita compilar con tsc las 6 libs antes de Next.
# Next transpila las libs directo desde sus fuentes vía aliases de tsconfig.base.json.
RUN BUILD_STANDALONE=true bunx nx run web:build --excludeTaskDependencies --skip-nx-cache --verbose

# ==========================================
# ETAPA 3: Runner mínimo (solo standalone + static + public)
# ==========================================
FROM node:24.24.0-alpine AS runner

WORKDIR /app
ENV NODE_ENV=production
ENV NEXT_TELEMETRY_DISABLED=1
# ~75 % del límite de 512 MiB en Cloud Run para que V8 ejecute GC antes de un OOM.
ENV NODE_OPTIONS="--max-old-space-size=384"
ENV PORT=3000
ENV HOSTNAME="0.0.0.0"

COPY --from=builder --chown=node:node /app/apps/web/.next/standalone ./
COPY --from=builder --chown=node:node /app/apps/web/.next/static ./apps/web/.next/static
COPY --from=builder --chown=node:node /app/apps/web/public ./apps/web/public
COPY --from=builder --chown=node:node /app/package.json ./package.json

USER node

EXPOSE 3000
CMD ["node", "apps/web/server.js"]
```

### Reglas críticas del `Dockerfile`, `bunfig.toml` y seguridad

1. **`.env*` fuera de `.dockerignore` = fuga al bundle y a `.next/standalone`:** si falta excluir `.env`, `.env.*` y `apps/*/.env*` en `.dockerignore`, Next.js carga los archivos locales durante el build y **los copia dentro de `.next/standalone/apps/<app>/`** en la imagen final.
2. **Endurecimiento *supply-chain* en Bun:** configurar `minimumReleaseAge = 86400` en `bunfig.toml` y limitar `trustedDependencies` en `package.json` a los paquetes nativos necesarios (complementado por `CYPRESS_INSTALL_BINARY=0` y `HUSKY=0`). Si un repo aún usa `pnpm` o consume paquetes privados en GitHub Packages, mantener `.npmrc` con `ignore-scripts=true` y montar credenciales únicamente con `--mount=type=secret,id=npmrc,target=/root/.npmrc` (jamás `ARG`, `ENV` ni `COPY`).
3. **`NODE_ENV=production` solo en `builder` y `runner` + caché de Bun limpia:** omitir `ENV NODE_ENV=production` en `deps` para garantizar que no se omitan `devDependencies`, redirigir `BUN_INSTALL_CACHE_DIR=/tmp/bun-cache` y borrar `/tmp/bun-cache` en el mismo `RUN`.
4. **Usuario no-root y margen de memoria V8:** ejecutar `runner` con `USER node` (`--chown=node:node` en los `COPY`) y fijar `NODE_OPTIONS="--max-old-space-size=384"` (~75 % del límite de `512Mi` en Cloud Run; ajustar proporcionalmente si el servicio usa `1Gi`).
5. **Trampa crítica de `NEXT_PUBLIC_ROOT_DOMAIN` vacío:** Next incrusta toda `NEXT_PUBLIC_*` en build time. Un `ARG NEXT_PUBLIC_ROOT_DOMAIN=` vacío se hornea como `''` (no como `undefined`), impidiendo que el secreto de runtime llegue a `proxy.ts` y haciendo que todos los subdominios de tenant se traten como dominio raíz (landing en `/`, 404 en `/acceder`). **Solución:** `next.config.js` **aborta el build** si `BUILD_STANDALONE === 'true'` y `NEXT_PUBLIC_ROOT_DOMAIN` está vacío.
6. **Caché de Nx e invalidación por `NEXT_PUBLIC_*`:** declarar `NEXT_PUBLIC_ROOT_DOMAIN`, `NEXT_PUBLIC_BASE_URL`, `NEXT_PUBLIC_GTM_ID`, etc. como `inputs` del target `build` en `apps/<app>/project.json` para que Nx local no devuelva un build viejo al cambiar una variable pública.

---

## 3. Cloud Build (`cloudbuild.yaml`) con caché BuildKit

Cloud Build arranca una VM limpia en cada ejecución. Para reutilizar la etapa `deps` (~2 min ahorrados):

```yaml
steps:
  - name: gcr.io/cloud-builders/docker
    id: setup-buildx
    args: [buildx, create, --name, app-builder, --driver, docker-container, --use]

  - name: gcr.io/cloud-builders/docker
    id: build-web
    waitFor: [setup-buildx]
    args:
      - buildx
      - build
      - -f
      - docker/production/app-react/Dockerfile
      - -t
      - $_IMAGE
      - --build-arg
      - NEXT_PUBLIC_APP_VERSION=$_APP_VERSION
      - --build-arg
      - NEXT_PUBLIC_ROOT_DOMAIN=$_ROOT_DOMAIN
      - --build-arg
      - NEXT_PUBLIC_BASE_URL=$_BASE_URL
      - --build-arg
      - NEXT_PUBLIC_GTM_ID=$_GTM_ID
      - --cache-from
      - type=registry,ref=$_IMAGE_REPO:buildcache
      - --cache-to
      - type=registry,ref=$_IMAGE_REPO:buildcache,mode=max
      - --provenance=false
      - --push
      - .
    timeout: 1200s

options:
  machineType: E2_HIGHCPU_8
  logging: CLOUD_LOGGING_ONLY
```

- **`mode=max` obligatorio:** el caché `inline` no exporta stages intermedios como `deps`.
- **`--provenance=false` obligatorio:** evita manifiestos de atestación huérfanos sin tag que pueden ser borrados por políticas de limpieza de Artifact Registry dejando índices rotos.
- **`--push`:** no declarar `images:` en `cloudbuild.yaml` porque la imagen no queda en el daemon local.

---

## 4. Cloud Run, Balanceador HTTPS único y Secret Manager (`env-secrets.mjs`)

### Arquitectura de enrutamiento en GCP

```text
Internet → HTTPS Load Balancer único (ejemplo.cl + *.ejemplo.cl)
             ├── /api, /api/*, /ws, /ws/* → Serverless NEG → Cloud Run (backend Django + Cloud Armor)
             └── default (/*, /_auth/*)   → Serverless NEG → Cloud Run (frontend Next.js standalone)
```

- Ambos servicios de Cloud Run usan `--ingress=internal-and-cloud-load-balancing` (no accesibles directamente por su URL `*.run.app`).
- Las rutas de sesión del frontend viven en `/_auth/*` (rewritten a `pages/api/auth/*`) para nunca chocar con `/api/*` del balanceador.
- Configuración típica de Cloud Run frontend: `--port=3000 --concurrency=80 --min-instances=0 --max-instances=3 --memory=1Gi --cpu=1 --timeout=60 --cpu-boost --allow-unauthenticated`.
- En `next.config.js`, cuando el contenedor standalone (`node apps/<app>/server.js`) sirve sin Nginx intermedio en Cloud Run, mantener **`compress: true`** y **`poweredByHeader: false`** (compresión gzip directa de HTML/JS/CSS sin filtrar `X-Powered-By`).
- En Cloud CDN / HTTPS Load Balancer, asegurar que las rutas `/_next/static/*` conserven `Cache-Control: public, max-age=31536000, immutable` emitido por Next.js en lugar de sobrescribir el TTL a valores cortos (ej. `max-age=3600`).

### Secret Manager con `scripts/env-secrets.mjs`

No existe `.env.production` para desplegar en GCP. Toda variable de **runtime** (`JWT_PUBLIC_KEY`, `JWT_ALGORITHM`, `NEXT_PUBLIC_API_URL`, etc.) es un secreto `env-<app>-<NOMBRE>` en Secret Manager:

```bash
node scripts/env-secrets.mjs status                     # Compara nombres: Secret Manager vs .env.template vs Cloud Run
printf '%s' "$VAL" | node scripts/env-secrets.mjs set NOMBRE  # Crea versión nueva por stdin (nunca por argumento)
node scripts/env-secrets.mjs flags                      # Genera --set-secrets con versiones numéricas fijas
```

- **Versión fija en deploy + `--clear-env-vars`:** `deploy.sh` resuelve los secretos **antes** de lanzar Cloud Build (fail-fast) y despliega con `--clear-env-vars --set-secrets="${SECRETS_FLAG}"`. Al fijar números de versión explícitos, un rollback de revisión de Cloud Run restaura automáticamente sus variables exactas.
- **Aislamiento de prefijos (producción vs staging):** `listSecrets` descarta secretos que empiecen con `staging-` cuando el prefijo es de producción (`env-<app>-`), evitando que `env-<app>-staging-*` se monten en producción.
- **Despliegue seguro desde worktree limpio:** desplegar siempre desde `origin/stable` en un `git worktree` limpio (tag = SHA corto). Si el árbol está sucio, `deploy.sh` etiqueta `<sha>-dirty-<timestamp>`. Usar `--no-traffic` + tráfico canary (`90/10`) verificando `curl -sI https://<tenant>.ejemplo.cl/acceder` (HTTP 200 + `X-Robots-Tag: noindex, nofollow`) antes de pasar al 100 %. Orden cross-stack: **desplegar backend primero, frontend después**.

### Staging: Cloud Armor + VPC Cloud NAT

- Script dedicado `scripts/deploy-staging.sh` (aborta si el servicio o prefijo no contiene `-staging`), `NEXT_PUBLIC_BASE_URL` y `NEXT_PUBLIC_GTM_ID` vacíos (staging jamás se indexa ni carga analítica), `NEXT_PUBLIC_ROOT_DOMAIN=staging.ejemplo.cl`.
- **VPC egress obligatorio:** desplegar staging con `--network=default --subnet=default --vpc-egress=all-traffic`. En SSR (`getServerSideProps` y `proxy.ts`), el contenedor de Next llama a la API a través del balanceador protegido por Cloud Armor; sin salida por la IP fija del Cloud NAT, todas las páginas de detalle responderían `403`.

---

## 5. Despliegue alternativo en Proxmox / VPS (Nginx + Brotli)

En despliegues propios con Docker Compose (`docker-compose.proxmox.yml`):
- Configurar `compress: false` en `next.config.js` para delegar la compresión a **Nginx** (compila/carga `ngx_http_brotli` + fallback Gzip `comp_level 6`, con `brotli_static on` y `gzip_static on`).
- Nginx escucha en `:80`/`:443` y enruta:
  - `location /` → `upstream nextjs_upstream` (`app-react:3000`, con headers `Host`, `X-Forwarded-Proto`, `Upgrade`/`Connection` para WebSockets si aplica).
  - `location /api` y `/ws` → `upstream django_upstream` (`app-django:8000`).
  - `location /static` y `/media` → servidos directo desde disco por Nginx.
- Mantener la misma imagen multi-stage endurecida de 3 etapas (`deps` → `builder` → `runner` con `oven/bun:X.Y.Z-alpine`, `BUN_INSTALL_CACHE_DIR=/tmp/bun-cache`, `USER node`, `--chown=node:node`, `NODE_OPTIONS`, `EXPOSE 3000`, `PORT`, `HOSTNAME`, `CMD ["node", "apps/<app>/server.js"]`) y aislar ambos contenedores en una red Docker dedicada.
- **Limpieza de Docker paralelo/temporal:** siempre que se creen imágenes, contenedores o volúmenes Docker paralelos a los del usuario (worktrees, corridas E2E/Jest aisladas, dry-runs), eliminarlos al finalizar la tarea (`docker compose -p <tmp> down --rmi local -v` o `docker rm -f` + `docker rmi`) sin tocar el entorno principal del usuario.
