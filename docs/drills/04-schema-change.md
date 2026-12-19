# Drill 4: Breaking schema change with expand/contract

**Status: run 2026-12-19. Confirmed in production: zero failed requests across three releases and the rollback. In staging the first attempt of R1 failed, and the canary caught it.** Guided: three pull requests, each a normal release; `scripts/drill-schema-step.sh` runs each production step under load.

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

Pull requests [#2 (R1)](https://github.com/vladimirazarov/platform-lab/pull/2),
[#3 (R2)](https://github.com/vladimirazarov/platform-lab/pull/3),
[#4 (R3)](https://github.com/vladimirazarov/platform-lab/pull/4). One evidence directory per
production step, each with `summary.md`, `run.log` (k6's end-of-test summary is in it: the JSON
export failed on a Docker bind mount), `analysisruns.yaml` and `schema.txt` (`\d orders` and the
applied migrations after the step):

- [R1 to production, v0.2.0](evidence/20261219T171109Z-schema-r1-expand/summary.md)
- [R2 to production, v0.3.0](evidence/20261219T173518Z-schema-r2-switch/summary.md)
- [R2 rolled back to R1](evidence/20261219T174539Z-schema-r2-rollback/summary.md)
- [R2 again, v0.3.1](evidence/20261219T175551Z-schema-r2-again/summary.md)
- [R3 to production, v0.4.0](evidence/20261219T180605Z-schema-r3-contract/summary.md)

![Drill 4 graphs](evidence/20261219-schema-change/graphs.svg)

The graph shows each handover between versions (ReplicaSets) through the 10 %, 50 %, 100 %
canary steps, and no server-side 5xx at any point.

## Result

Production, k6 at 30 iterations/s (63 requests/s) for 10 minutes around each step:

| Step | 5xx (server) | Client failures (k6) | Push/tag to production Healthy |
|---|---|---|---|
| R1 to production (v0.2.0) | 0 of 42 294 | 0 of 37 803 | 425 s |
| R2 to production (v0.3.0) | 0 of 42 271 | 0 of 37 800 | 421 s |
| **R2 rolled back to R1** (`make rollback-production`) | **0** of 42 360 | **0** of 37 803 | **manual rollback time 416 s** |
| R2 again (v0.3.1) | 0 of 42 398 | 0 of 37 803 | 409 s |
| R3 to production (v0.4.0) | 0 of 42 149 | 0 of 37 803 | 392 s |

**The hypothesis held where it was written for:** with each migration applied before its
release, the version still serving never broke, and R1 served correctly on top of R2's schema
(rows without `customer_email`) during and after the rollback.

**Commit-to-production time** for R3 (`make lead-time`): **971 s**. Pipeline (CI, build, scan,
staging pin) 161 s; waiting for the tag 420 s (staging canary of R3 plus R2's re-promotion in
production); promotion and production canary 390 s.

**Manual rollback is slow: 416 s.** A rollback is a new release of the old digest and goes
through the same canary steps and analysis. That is deliberate (the old version is checked
against live traffic too), but it means "roll back" takes about 7 minutes, not seconds. Argo
Rollouts' own abort is the fast path (drill 1: 120 s); `make rollback-production` is for a
version that has already been promoted.

### Staging, first attempt of R1: refuted, caught by the canary

R1 reached staging without its migration. Argo CD's automated sync for the new pin was a
*selective* sync (only the Rollout and the migration Job were out of sync), and Argo CD does
not run hooks in a selective sync; the migration Job was a `Sync` hook. Schema stayed at 0001,
the R1 canary queried a column that did not exist, and **every one of its requests failed:
65 HTTP 500**. The analysis measured an error ratio of 1.0 twice and aborted at 16:43:49; the
stable version kept serving the other 90 %. Production was never affected: the tag came after
the fix.

Fix `c4e5c07`: the migration Job is a plain resource in wave 0, named after the image digest,
so every release adds a new Job that any sync, selective or not, applies and waits for. After
the fix the Job ran (16:55:19), the Rollout was retried, and R1 passed its analysis in staging.
The fix was in place for every production step above.

This is the strongest result of the drill: the expand/contract plan was correct, and the
failure came from the delivery mechanism. A test of the migration files alone would not have
found it.

## What changed afterwards

- `c4e5c07` fix(chart): migrations as a per-release Job in sync wave 0 instead of a Sync hook.
- `scripts/drill-schema-step.sh`: one step of this drill under load, with its evidence.
- Open: `scripts/k6.sh` should write its summary where Docker can mount it (the JSON export
  failed for these steps; the text summary in `run.log` has the numbers).
- Open: a faster manual rollback path for emergencies (skip the canary steps for a known-good
  digest), with the trade-off written down in ADR 0003.
