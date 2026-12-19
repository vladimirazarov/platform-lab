# ADR 0004: Logical backups with pg_dump to a host directory

- Status: accepted
- Date: 2026-12-19

## Context

Recovery must be proven by rebuilding everything from Git plus a backup, with a measured RTO and
RPO. The cluster is destroyed by `make down`, so backups must live outside it. Zero cost rules out
cloud object storage.

## Options

| Option | RPO | Restore | Survives cluster loss | Complexity |
|---|---|---|---|---|
| `pg_dump` CronJob → host directory | backup interval | `pg_restore` | yes (host disk) | low |
| WAL archiving + base backups (pgBackRest, WAL-G) | seconds | point-in-time | yes, with object storage | needs MinIO or similar |
| CloudNativePG operator with backups | seconds | declarative | yes, with object storage | another operator + storage |
| Volume snapshots | snapshot interval | snapshot restore | no (local-path has no snapshots) | not available in kind |

## Decision

A CronJob per environment runs `pg_dump --format=custom` every **15 minutes** into
`/backups/<namespace>/`, a host directory (`./backups`) mounted into every kind node. Files are
written as `.partial` and renamed when complete. Retention is by count: the newest 192 dumps
(`backup.keep`) are kept whatever their age, so a lab switched off for a week does not lose its
real dumps to the first run after `make up`.

Restore (`scripts/restore.sh`) stops writes first (a CiliumNetworkPolicy denies port 5432 to every
pod; the API answers 503 meanwhile, which the SLI counts), ends open connections, runs
`pg_restore --clean --if-exists --single-transaction`, reopens the database and runs the
migrations so the schema matches the running code. By default it restores the newest dump written
before the current cluster existed, never a dump of the fresh cluster.

PostgreSQL is a single-instance StatefulSet per environment, pinned with the backup Job to the
control-plane node.

## Consequences

- **RPO = 15 minutes plus the dump duration** by construction. The rebuild drill measures the
  actual data loss, in time.
- The alert `OrdersDbBackupMissing` (ticket) fires if no backup succeeded for 20 minutes (one
  missed run): an RPO that is not checked is not an RPO.
- A restore is downtime for writes and reads while `pg_restore` runs; with a single instance
  there is no way around that.
- The database is a single point of failure. Losing its node or its volume means restoring from
  the last dump. High availability (replicas, failover) is a non-goal; it is the first thing a
  real deployment would add, together with WAL archiving for a near-zero RPO.
- Pinning PostgreSQL to the control-plane node keeps the node-loss drill about the stateless
  tier. It also means the node-loss drill says nothing about database failover, and the README
  does not claim it does.
- The backup directory is on the same laptop as the cluster. It protects against cluster loss,
  not against laptop loss. A real setup copies dumps off the machine (object storage with
  versioning and a retention lock).
