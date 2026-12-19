# Drill 4: Breaking schema change with expand/contract

**Status: not run yet.** This drill is guided: three pull requests, each a normal release.

## Goal

Rename the database column `orders.customer_email` to `orders.email` without any request failing,
while every release can still be rolled back to the one before it. The public API is unchanged
(the JSON field stays `customer_email`); only storage changes.

A one-step `ALTER TABLE orders RENAME COLUMN customer_email TO email` would break the running
version the moment the migration Job runs, because migrations run **before** the canary and the
stable pods still query `customer_email`.

## Hypothesis

| Release | Migration (runs first) | Code | Stable version during its canary | Rollback target and why it works |
|---|---|---|---|---|
| R1 expand | `0002`: add `email` (nullable), copy existing rows | writes both, reads `COALESCE(email, customer_email)` | R0: writes/reads `customer_email` only. Works: new column is nullable. | R0: ignores `email`. Works. |
| R2 switch | `0003`: copy rows R0 wrote during R1's canary; `email` NOT NULL; `customer_email` nullable | writes `email` only, reads `email` | R1: writes both, reads COALESCE. Works. | **R1** (the drill): reads COALESCE, so rows R2 wrote (no `customer_email`) still read correctly; R1 writes both. Works. |
| R3 contract | `0004`: drop `customer_email` | same as R2 | R2: never touches `customer_email`. Works. | R2 only. R1 is no longer a valid target; the contract step defines the oldest version you may return to. |

Expected: **zero 5xx** attributable to the schema change across all three releases and the
rollback of R2 (server-side SLI and k6 client-side), measured with `make load` running during each
release.

## Changes, release by release

All Go changes are in `service/internal/store/postgres.go`.

### R1: expand

`service/migrations/0002_add_orders_email.sql`:

```sql
-- R1 expand: new column next to the old one. Nullable: R0 does not write it.
ALTER TABLE orders ADD COLUMN email text;
UPDATE orders SET email = customer_email WHERE email IS NULL;
```

Code: write both, read with fallback.

```go
// Create: INSERT INTO orders (customer_email, email, total_cents, currency) VALUES ($1, $1, $2, $3)
// Every SELECT: replace `customer_email` with `COALESCE(email, customer_email) AS customer_email`
```

### R2: switch (the release that is rolled back)

`service/migrations/0003_orders_email_required.sql`:

```sql
-- R2: rows written by R0 pods during R1's canary have no email yet.
UPDATE orders SET email = customer_email WHERE email IS NULL;
ALTER TABLE orders ALTER COLUMN email SET NOT NULL;
-- R2 stops writing customer_email; it must accept NULL now.
ALTER TABLE orders ALTER COLUMN customer_email DROP NOT NULL;
```

Code: write and read `email` only.

```go
// Create: INSERT INTO orders (email, total_cents, currency) VALUES ($1, $2, $3)
//         RETURNING id, email, status, total_cents, currency, created_at
// Every SELECT: `email` instead of `COALESCE(email, customer_email)`
```

### R3: contract

`service/migrations/0004_drop_orders_customer_email.sql`:

```sql
-- R3 contract: no running version and no allowed rollback target uses customer_email.
ALTER TABLE orders DROP COLUMN customer_email;
```

Code: none (a comment in `migrations.go` noting the contract is enough to produce a new image).

## Commands

For each of R1, R2, R3:

```bash
git switch -c schema-rN && <make the change> && make check
git push -u origin schema-rN && gh pr create --fill     # CI must pass
gh pr merge --squash                                     # release.yml builds, pins staging
make load RATE=30 DURATION=10m &                         # traffic against production during promotion
git pull                                                 # after release.yml pushed the staging pin
git tag vX.Y.Z && git push origin vX.Y.Z                 # promote.yml pins production
```

Then, with R2 in production, the rollback:

```bash
make load RATE=30 DURATION=10m &
make rollback-production          # reverts the R2 promotion -> production runs R1 again
```

Check after each step:

```bash
kubectl -n production exec orders-db-0 -- psql -U orders -d orders -c '\d orders'
kubectl -n production exec orders-db-0 -- psql -U orders -d orders -c 'select name, applied_at from schema_migrations'
```

## Evidence

*To fill:* per release, the AnalysisRun result, the k6 summary, `\d orders` output, and the
dashboard error-ratio panel. For the rollback: manual rollback time from
`make rollback-production` and the 5xx count during it.

## Result

*To fill.*

| Step | 5xx (server) | Client failures (k6) | Notes |
|---|---|---|---|
| R1 to production | | | |
| R2 to production | | | |
| R2 rolled back to R1 | | | manual rollback time: |
| R2 again, then R3 | | | |

## What changed afterwards

*To fill.*
