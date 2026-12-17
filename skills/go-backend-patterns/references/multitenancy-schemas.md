# Multi-Tenancy por Schema PostgreSQL en Go

> Referencia de [`go-backend-patterns`](../SKILL.md). Cubre resolución de tenant por `Host`, aislamiento con `SET LOCAL search_path`, validación de membresía, clonado de schema plantilla y recorridos multi-tenant.

---

## 1. Arquitectura de schemas (`public` vs `<tenant>`)

- **`public` (compartido):** catálogo de clientes/tenants (`customers_client`), dominios (`customers_domain`), usuarios globales o por tenant, planes/suscripciones, configuración de plataforma y datos maestros compartidos.
- **`<schema_tenant>` (aislado):** inventario, cotizaciones del cliente, carritos, órdenes, notas y registros comerciales propios de cada organización.
- **Regla de llaves foráneas:** una tabla de tenant puede referenciar una tabla en `public` (siempre que un proceso sync no la borre/recree); **nunca** una tabla en `public` debe tener FK hacia una tabla de schema tenant.

---

## 2. Resolución por `Host` y caché segura

- El middleware HTTP (y el handshake WebSocket) extrae el hostname limpiando el puerto (`strings.Split(r.Host, ":")[0]`).
- **Nunca confiar en `X-Forwarded-Host`** si el balanceador de carga conserva el `Host` original; aceptar headers reescritos permitiría al cliente suplantar otro tenant.
- Consultar `customers_domain` en `public` y cachear `host -> TenantInfo` en memoria con TTL corto (ej. `30–60 s`) + invalidación vía `LISTEN/NOTIFY` al crear/editar dominios.
- Host desconocido → responder `404` inmediatamente sin tocar schemas de negocio.

---

## 3. `SET LOCAL search_path` dentro de cada transacción

En un servicio Go con `pgxpool`, las conexiones se reutilizan entre distintos tenants. Usar `SET search_path` sin `LOCAL` arriesga fugas de datos entre tenants si falla un reset.

Patrón obligatorio en `TenantTxManager`:

```go
// WithTenantTx ejecuta fn dentro de una transacción acotada al schema del tenant.
func (m *TxManager) WithTenantTx(ctx context.Context, schema string, fn func(pgx.Tx) error) error {
	if !isValidSchemaIdent(schema) {
		return fmt.Errorf("invalid tenant schema: %q", schema)
	}
	tx, err := m.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()

	// SET LOCAL revierte automáticamente al cerrar o hacer rollback de la TX.
	// Es 100 % compatible con poolers en modo transacción (PgBouncer).
	if _, err := tx.Exec(ctx, "SET LOCAL search_path TO "+pgx.Identifier{schema, "public"}.Sanitize()); err != nil {
		return fmt.Errorf("setting local search_path: %w", err)
	}
	if err := fn(tx); err != nil {
		return err
	}
	return tx.Commit(ctx)
}
```

- Validar `schema` contra lista blanca (`^[a-z][a-z0-9_]{1,62}$`) además de sanitizar con `pgx.Identifier{...}.Sanitize()`.
- El middleware de tenant **no** abre una transacción vacía si el endpoint aún no la necesita; inyecta `TenantInfo` en `ctx` y el servicio/repositorio invoca `WithTenantTx`.

---

## 4. Validación de pertenencia y tablas compartidas con `tenant_id`

- En cada request autenticado y handshake WebSocket, verificar que el `user_id` del JWT pertenece al tenant resuelto por el `Host` (y que el tenant está activo). Un token válido en el subdominio A debe rechazarse con `403` si se envía contra el subdominio B.
- En tablas que viven en `public` pero contienen datos mixtos o filtrados por cliente, toda query de negocio debe incluir `WHERE client_id = $1` obligatorio (nunca consultas sin scope de cliente).

---

## 5. Provisionamiento rápido y jobs por tenant

- **Clonado desde `_tenant_template`:** al dar de alta un tenant, en lugar de re-ejecutar cientos de migraciones SQL desde cero, clonar tablas, índices, constraints y columnas vectoriales (`halfvec`) desde un schema plantilla validado previamente, dentro de una transacción atómica, verificando paridad estructural (*schema fingerprint*).
- **Recorrido de tenants en Cloud Run Jobs:**
  - Listar tenants activos desde `public`.
  - Iterar secuencialmente o con `errgroup.SetLimit(2–4)` **aislando fallos por tenant**: si falla un tenant, registrar el error con su `schema_name`, continuar con los demás y emitir código de salida no-cero (o alerta estructurada) al finalizar para visibilidad en monitoreo.
