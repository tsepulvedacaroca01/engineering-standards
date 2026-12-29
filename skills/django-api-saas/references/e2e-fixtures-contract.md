# Contrato de Fixtures E2E con Frontends Hermanos

Cuando el frontend hermano (SPA/Next.js/React) ejecuta pruebas E2E (Cypress/Playwright) contra
respuestas mockeadas en JSON (*fixtures*) sin levantar el backend real, **los tests E2E nunca
detectan solos que el backend cambió su contrato**: permanecen en verde validando un esquema
obsoleto.

> **Regla obligatoria:** si un cambio en el backend altera lo que un endpoint devuelve o exige,
> actualizar las fixtures del frontend hermano en el mismo cambio (o abrir el PR correspondiente en
> el repo hermano y enlazarlo).

---

## 1. Cuándo aplica el contrato

| Cambio en el backend | Qué debe actualizarse en el frontend E2E |
|---|---|
| Campo agregado, eliminado o renombrado en un serializer; cambio de tipo (`null`, primitivo → objeto); cambio de sobre de paginación | Fixtures del recurso (`<e2e>/src/fixtures/<app>/<recurso>/*.json`) |
| Endpoint nuevo, `@action` nueva, ruta o método HTTP renombrado | Nueva fixture y mock con el `path` actualizado en los specs correspondientes |
| Permiso (`operation_id`) agregado o renombrado | `fixtures/session/me.json` → `permissions` (y listado de `role-permissions` si existe); sin el permiso nuevo el middleware del front responde 404 |
| Claims del JWT (formato de permisos, flags de sesión, expiración, algoritmo de firma) | Helper de firma de sesiones de prueba (p. ej. `signSession.ts`) y `session/me.json` |
| Filtros o selector de campos (`?query=`) que alteran qué campos devuelve una pantalla | Verificar que las fixtures usadas con `?query=` incluyan exactamente los campos pedidos |
| Valores de dominio mostrados por la UI (choices, estados, códigos de error `code`) | Fixtures que contienen esos valores y aserciones de texto en los specs |
| Cambios internos que **no** alteran la API (índices, refactors internos, columnas no expuestas) | No requiere cambios en fixtures; indicarlo explícitamente en la descripción del PR |

---

## 2. Convención de rutas y tipos de fixtures

Derivar la ubicación de la fixture directamente desde la ruta de la API:

```text
GET /api/v1/<app>/<recurso>/              -> <e2e>/src/fixtures/<app>/<recurso>/list.json
GET /api/v1/<app>/<recurso>/<pk>/         -> <e2e>/src/fixtures/<app>/<recurso>/detail.json
GET /api/v1/<app>/<recurso>/overview/     -> <e2e>/src/fixtures/<app>/<recurso>/overview.json
GET /api/v1/<app>/<recurso>/?filtro=x     -> <e2e>/src/fixtures/<app>/<recurso>/<variante>.json
```

### Casos especiales

- **Mocks SSR vs navegador:** las pantallas de detalle o guards que el servidor del frontend pide en
  SSR (`getServerSideProps` / middleware de servidor) requieren marcar el mock como SSR (p. ej.
  `ssr: true` en el interceptor local del servidor) además de la fixture JSON.
- **Fixtures hechas a mano (`"handmade"`):** endpoints no capturables automáticamente por GET
  (`POST`, respuestas de error `400`/`409`/`429`, estados transitorios de un proceso asíncrono) se
  escriben a mano desde los serializers del backend y se anotan con `"handmade": "<motivo>"` en el
  manifiesto para que el verificador conozca la excepción.
- **Endpoints sin fixture (fire-and-forget):** endpoints de ingesta que responden `202` sin cuerpo
  (como reporte de errores del cliente) se manejan como no-op en el *catch-all* del helper de mocks;
  si cambia su ruta, método o validación, actualizar ese catch-all en el mismo cambio.
- **Campos anidados acotados (`extra_kwargs={"fields": [...]}`):** cuando el frontend solicita un
  campo nuevo dentro de una relación anidada vía `?query=`, verificar en un test del backend que el
  serializer lo permite (evita `400 field is not found`) y actualizar la fixture correspondiente.

---

## 3. Manifiesto y flujo de captura/verificación (`manifest.json`)

Mantener un manifiesto (`<e2e>/src/fixtures/manifest.json`) que mapee cada fixture real a la
petición HTTP que la produce, junto con scripts reproducibles en el repo del frontend:

```bash
# 1. Capturar una fixture individual desde el backend local levantado
node scripts/e2e-capture-fixture.mjs "<app>/<recurso>/?page_size=10" \
  <app>/<recurso>/list.json --host <tenant>.localhost:8000 --token "$ACCESS"

# 2. Verificar que la forma (claves y tipos) de todas las fixtures coincide con el backend actual
bun run e2e:fixtures:check       # sale con código 1 si hay drift (pnpm run si el front sigue en pnpm)

# 3. Refrescar fixtures desde el backend local (recortadas y anonimizadas)
bun run e2e:fixtures:refresh
```

### Reglas de higiene y privacidad en fixtures

- El script de captura debe **recortar listas**, acortar textos largos y **anonimizar** datos
  personales (correos, nombres reales, teléfonos, dominios de clientes reales).
- **Revisar siempre el `git diff` antes de commitear:** nunca commitear datos reales de clientes,
  tokens válidos, credenciales ni nombres de archivos subidos por usuarios reales.
- Usar `--print` para inspeccionar la salida antes de sobrescribir.
- Si una fixture se editó a mano porque el entorno local no estaba disponible, documentar
  explícitamente que debe recapturarse con `e2e:fixtures:check` antes del despliegue.

---

## 4. Checklist obligatorio de PR

El CI del backend (linter y pytest) **no ejecuta** el chequeo de fixtures del frontend; mantener el
contrato sincronizado es responsabilidad de quien modifica la API.

Antes de abrir o aprobar un PR en el backend que toque serializers, viewsets, `FieldSelector` o
permisos:

- [ ] Ejecutar `e2e:fixtures:check` contra el backend local con las migraciones aplicadas (y al
  promover cambios hacia la rama estable).
- [ ] Si hay diferencias, actualizar las fixtures (`e2e:fixtures:refresh` o edición controlada) y
  verificar los specs E2E afectados en el frontend hermano.
- [ ] Si se agregó o renombró un permiso, actualizar `session/me.json` y el catálogo de permisos de
  prueba.
- [ ] Dejar nota explícita en la descripción del PR (*Notas de despliegue*):
  - `Frontend: fixtures E2E actualizadas en <PR #...>` **o**
  - `No requiere cambios en fixtures E2E: <motivo concreto>`.
