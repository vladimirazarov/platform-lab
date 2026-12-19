# Drill 3: Full rebuild

**Status: run 2026-12-19. RTO and data loss confirmed; `make up` missed 15 minutes by 35 s.**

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

[evidence/20261219T161222Z-full-rebuild/summary.md](evidence/20261219T161222Z-full-rebuild/summary.md),
with `run.log` (the drill script until `make up` gave up), `continue.log` and `restore.log`.

The drill script stopped when `make up` failed its own deadline, before the restore. The
remaining steps ran by hand with the same scripts and the same clock (`continue.log`); the drill
script now records a missed deadline and carries on, so the next run needs no hand.

## Result

Lab age at destroy: 57 minutes. Docker VM 7.7 GiB, other clusters stopped, images not cached
in the new nodes (every `make up` starts with empty kind nodes).

| Measure | Hypothesis | Measured |
|---|---|---|
| make down | | 8 s |
| make up: cluster (kind) | | 20 s |
| make up: Cilium ready | | 5 min 32 s |
| make up: Argo CD ready | | 3 min 1 s |
| make up: Argo CD syncs the platform and both environments | | 6 min 27 s |
| **make up, total** | < 15 min | **15 min 35 s (935 s): refuted** |
| Restore (`pg_restore` of a 12 KB dump + migrations) | < 1 min | 3 s |
| First read of a restored order through the Gateway | | < 2 s after restore |
| **RTO** = down + up + restore + first read | < 20 min | **15 min 46 s (946 s)**, stall excluded; 26 min 27 s as run |
| **Data loss** | ≤ 15 min of orders | **12 min** (newest order before 15:56:35, newest restored 15:44:35; 180 of 320 orders) |
| Backup used | newest | `orders-20261219T154500Z.dump`, taken 11 min 37 s before the destroy |

**`make up` over budget.** Almost all of the 15 minutes is image pulls: Cilium and Argo CD
together are 8.5 minutes, of which their own start-up is seconds; the first `make up` of the
day, under memory pressure, took the same order of time. A fresh kind node has an empty image
cache, so every rebuild downloads every image again. The fix is to keep pulled images outside
the cluster (see below); until it is measured, the README says 15 min 35 s, not < 15.

**The 641 s stall** was a bug of the drill tooling, not of the platform: the health check
trusted `.lab/ca.crt` from the destroyed cluster, while `make up` had created a new lab CA, so
every TLS check failed silently and the wait never ended. The applications were Synced/Healthy
at 16:12:23. The fix exports the CA of the running cluster every time. The stall is shown
separately, and the RTO quoted without it, because a person running the recovery would have
seen `Synced/Healthy` and gone on; the as-run figure is kept so the number is not flattering.

**Data loss is within the RPO,** and it is exactly the age of the backup: the dump at 15:45:00
held orders up to 15:44:35, the last before the destroy was 15:56:35.

## What changed afterwards

- fix(scripts): `ensure_ca` exports the CA of the cluster that runs now (the stall).
- fix(drills): the rebuild drill records a missed `make up` deadline and carries on to the
  restore; the "before" query no longer loses its quotes (the first run printed `THH24` for the
  hour of the newest order).
- feat(infra): pull-through image caches outside the cluster (`scripts/registry-cache.sh`), kept across `make down`; the first `make up` fills them. The warm rebuild time is not measured yet.
