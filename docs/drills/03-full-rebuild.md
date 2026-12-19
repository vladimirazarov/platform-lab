# Drill 3: Full rebuild

**Status: not run yet.**

## Hypothesis

The whole environment is destroyed (`make down`) and rebuilt from Git (`make up`); production data
is restored from the newest dump in `./backups/production/`.

1. `make up` brings every Argo CD application to Synced/Healthy and both APIs to 200 in
   **< 15 minutes** with no manual step (images may already be cached by Docker; the first-ever
   run on a clean machine is slower and is recorded separately).
2. The restore of a small database (thousands of orders) takes **< 1 minute**.
3. **Measured RTO** = down + up + restore + first read **< 20 minutes**.
4. **Data loss** ≤ orders created in the **15 minutes** before the destroy (RPO), because the newest
   dump is at most 15 minutes old.
5. After the restore the API serves every restored order; new orders work; the next backup
   succeeds.

## Setup

- Lab healthy and running for at least 30 minutes (two backups exist in `backups/production/`).
- Synthetic traffic has been creating orders, so there is data to lose.

## Commands

```bash
make drill-rebuild
```

The script records the order count and newest order time, runs `make down`, `make up`,
`scripts/restore.sh production <newest dump>`, then reads one restored order through the Gateway.

Note: between `make up` and the restore, synthetic traffic writes new orders to the fresh
database. `pg_restore --clean` replaces them. In a real incident, writes would be stopped before
the restore (or the restore done before traffic is let in); the lab accepts this.

## Evidence

*To fill:* `evidence/<time>-full-rebuild/summary.md`, `restore.log`.

## Result

*To fill.*

| Measure | Hypothesis | Measured |
|---|---|---|
| make down | | |
| make up | < 15 min | |
| Restore | < 1 min | |
| **RTO (measured)** | < 20 min | |
| **Data loss** | ≤ 15 min of orders | |

## What changed afterwards

*To fill.*
