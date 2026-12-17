# ETL en Streaming, Excel (`excelize`), ClamAV, GCS y Gemini

> Referencia de [`go-backend-patterns`](../SKILL.md). Cubre los flujos intensivos en RAM/I/O donde Go aporta mayor eficiencia frente a runtimes interpretados.

---

## 1. Streaming de ZIP y CSV masivos (`latin-1` / UTF-8)

Para ingesta de archivos de cientos de MB sin agotar memoria en Cloud Run:

1. **Leer directo desde el ZIP sin descomprimir todo a disco/tmpfs:**
   ```go
   zr, err := zip.OpenReader(zipPath) // O zip.NewReader(readerAt, size) sobre GCS
   // Abrir entrada interna y encadenar decodificador latin-1 si el origen no es UTF-8:
   decReader := transform.NewReader(rc, charmap.ISO8859_1.NewDecoder())
   cr := csv.NewReader(bufio.NewReaderSize(decReader, 256*1024))
   cr.Comma = ';'
   cr.ReuseRecord = true // Reutiliza el slice de columnas en cada fila (0 allocs extra)
   ```
2. **Idempotencia por firma de bloque:** agrupar filas por entidad/código, calcular `sha256` incremental de los campos relevantes y consultar en lote (`WHERE ref_code = ANY($1)`) qué entidades no cambiaron respecto a la firma persistida, evitando escrituras redundantes.
3. **Persistencia por lotes:** acumular lotes acotados (ej. `500–2.000` filas), cargar vía `tx.CopyFrom` a tabla temporal y hacer `INSERT ... ON CONFLICT DO UPDATE` en una transacción corta.

---

## 2. Exportación Excel en memoria constante (`excelize/v2`)

Equivalente en Go a `Polars + COPY + xlsxwriter(constant_memory)`:

- Usar `github.com/xuri/excelize/v2` con **`NewStreamWriter(sheet)`** para escribir fila a fila con uso mínimo de RAM (`< 64 MiB` incluso con >100.000 filas).
- **Seguridad contra *Formula Injection*:** sanitizar strings de entrada de usuario que comiencen con `=`, `+`, `-`, `@`, `\t` o `\r` (o escribir explícitamente celdas de texto en `excelize.Cell{Value: val}` sin prefijos de fórmula).
- Aplicar encabezados en negrita, primera fila congelada (`SetPanes`), autofiltro (`AutoFilter`) y anchos estimados en streaming.
- Servir con `Content-Type: application/vnd.openxmlformats-officedocument.spreadsheetml.sheet` y `Content-Disposition: attachment; filename="..."` escribiendo directo al `http.ResponseWriter` (`f.Write(w)`), extendiendo el write deadline si el archivo es grande.

---

## 3. Antivirus ClamAV y Google Cloud Storage (GCS)

- **Escaneo antivirus en streaming (`INSTREAM`):**
  - Nunca cargar un archivo completo en `[]byte` para escanearlo. Enviar chunks de 32–64 KB vía socket TCP a `clamd` (`zINSTREAM\0`) o mediante `io.Pipe` hacia el servicio HTTP scanner en Cloud Run autenticado con Google ID Token (`idtoken.NewClient`).
  - En producción (*fail-closed*): si ClamAV no responde o retorna veredicto distinto de `OK`, rechazar la subida (`503` o `422`) y no persistir en GCS.
- **GCS (`cloud.google.com/go/storage`):**
  - Subir vía `bucket.Object(key).NewWriter(ctx)` con `ChunkSize` acotado (`8–16 MiB`) y `io.Copy`.
  - Para URLs firmadas de buckets privados desde Cloud Run (sin llave JSON local), usar `opts.SignBytes` delegando a IAM `credentials.SignBlob` (`roles/iam.serviceAccountTokenCreator`).

---

## 4. Gemini (`google.golang.org/genai`) y Correos sin Node.js

- **IA generativa y embeddings:** usar el SDK oficial `google.golang.org/genai`. Controlar concurrencia de embeddings por lotes con `errgroup.SetLimit` + rate limiter, registrar uso real de tokens (`PromptTokenCount`, `CandidatesTokenCount`) en BD y aplicar `context.WithTimeout` en cada turno.
- **Correos transaccionales sin Node/MJML en runtime:** compilar las plantillas MJML → HTML durante el **build/CI** (o generar HTML modular con `templ`), guardando las plantillas resultantes en el binario vía `embed.FS` y enviando por HTTP API v3 (Brevo/SendGrid) — elimina ~300 MB de Node.js del contenedor worker.
