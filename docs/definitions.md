# Definitions

Every term and every number in this repository means exactly what is written here. If a document
uses one of these words differently, the document is wrong.

Each entry: **what it is**, **how it is measured here** (source, start and end events), and
**where it lives** in the repository.

## Reliability

### Request
One HTTP request to the business API of orders-api: `POST /orders`, `GET /orders/{id}`,
`GET /orders`. Probes and `/metrics` are on a separate admin port and are never requests in
this sense.

### Successful request
A request that orders-api answered with a status code below 500. A `4xx` is a success for the
service: the client sent something invalid and was told so.

### SLI (service level indicator)
The measured quantity that the SLO is about. Here: the **error ratio**

```
error ratio = requests answered 5xx / all requests          (per namespace = per environment)
```

Source: the counter `http_requests_total{job="orders-api"}`, incremented by orders-api itself
after it writes the response (`service/internal/api/metrics.go`). Availability = 1 − error ratio.

- With traffic and no 5xx, the ratio is **0**, not "no data" (the error series exist from
  startup at zero, and the rules add `or 0 * ...`). With no traffic at all it is empty, and
  `OrdersApiSliMissing` pages for production.
- A database that does not answer within 2 s (`STORE_TIMEOUT`, and `connect_timeout=2` on new
  connections) is a **503** and counts. A request the client gave up on before the answer is
  **499** and does not count: nobody received a wrong answer. A client timeout caused by the
  service being slow is still visible, because the service answers 503 at 2 s, before any
  reasonable client gives up.

Known gap: requests that never reach an orders-api pod (Gateway cannot connect, no endpoints) are
not counted. Drills record the k6 **client-side failure rate** (status ≥ 500 or no response) next
to the SLI to show the size of that gap.

### SLO (service level objective)
**99.5 % of orders-api requests succeed, measured over a rolling 30-day window, per
environment.** Production is the one that matters; staging has the same rules so drills there
exercise the same alerts.

The window is capped by Prometheus' own history. Prometheus stores its data inside the cluster,
so after `make down` / `make up` the "30-day" numbers cover the time since the last `make up`.
Burn rates over 1 h or 6 h are unaffected once the lab has run that long.

Rules: `platform/config/monitoring/slo-orders-api.yaml`.

### Error budget
The share of requests allowed to fail inside the SLO window: 1 − 0.995 = **0.5 %**.

**Error budget remaining** (30 d) = `1 − (error ratio over 30 d / 0.005)`.
1 = untouched, 0 = spent, below 0 = SLO broken. Recording rule
`orders:error_budget_remaining:ratio30d`.

### Burn rate
How fast the budget is being spent, relative to spending it exactly over 30 days:

```
burn rate over window W = error ratio over W / 0.005
```

Burn rate 1 spends the whole budget in 30 days; burn rate 14.4 spends 2 % of it in one hour.

### Multi-window burn-rate alert
An alert that requires the burn rate to be above a threshold over a **long window** (is it
significant?) and over a **short window** of 1/12 of it (is it still happening?). Method from the
Google SRE Workbook, chapter 5.

| Alert | Severity | Condition (both windows) | Budget spent when it fires |
|---|---|---|---|
| `OrdersApiErrorBudgetFastBurn` | page | burn > 14.4 over 1 h and 5 m | 2 % in 1 h |
| | | or burn > 6 over 6 h and 30 m | 5 % in 6 h |
| `OrdersApiErrorBudgetSlowBurn` | ticket | burn > 3 over 1 d and 2 h | 10 % in 1 d |
| | | or burn > 1 over 3 d and 6 h | 10 % in 3 d |

**Page** = someone must act now (route `page` in Alertmanager). **Ticket** = must be looked at
within working hours (route `ticket`). In this zero-cost lab both receivers have no external
integration; an alert **has fired** when Alertmanager lists it as `active`
(`https://alertmanager.localhost`, or its API).

**Time to fire** = from the moment the fault is injected to the moment Alertmanager lists the alert
as active. Includes rule evaluation (15 s), the `for:` duration and Prometheus → Alertmanager
delivery.

### Latency
`http_request_duration_seconds`: from the request reaching the handler chain to the response
being written, measured inside orders-api. Reported as p50/p95/p99 over 5 minutes. No latency SLO
is set; latency is observed, not promised.

## Delivery

### Release
A change to what runs in an environment: a new image digest, or a change to the pod template
(configuration, annotations). Every release is a Git commit; Argo CD applies it; Argo Rollouts
runs it as a canary.

### Image digest
The SHA-256 of an image manifest (`sha256:…`). Unlike a tag, it cannot be moved to other content.
Environments reference images **only by digest** (`apps/orders-api/values-*.yaml`); the chart
refuses anything else.

### Promotion
Moving production to a tagged commit of `main`, triggered by a `v*` Git tag:

- **image** = the digest built from the tagged commit, found by the `Source-Commit` trailer of
  its staging pin; for a tagged commit that did not change `service/`, the digest staging ran at
  that commit. A tag on a commit whose image is not built yet fails, rather than promoting the
  previous image.
- **chart and production values** = as they are at the tag: production's Argo CD Application
  reads one revision, the tag; staging follows `main`. The digest is a Helm parameter in that
  Application, written by the same promotion commit.

The image is never rebuilt: the workflow verifies the digest exists and carries a provenance
attestation from this repository's release workflow (`.github/workflows/promote.yml`).

### Canary release
A new version receives a fixed share of real traffic, is measured, and only then receives more.
Here: **10 % → 50 % → 100 %** of requests, set as weights on the HTTPRoute by Argo Rollouts
(Gateway API plugin). The share is a request weight in Envoy, not a pod count.

### Canary analysis
The automated gate after each weight step (`apps/orders-api/chart/templates/analysistemplate.yaml`):

- **One measurement** = error ratio of the **canary pods only** over the last minute
  (`rollouts_pod_template_hash` = the canary's hash), taken every 30 s, 4 times per step,
  first one a full window (1 minute) after the step starts. Values: `canary.analysis` in the chart's values.yaml.
- **Breach** = measured ratio above **1 %**.
- **Abort** = more than 1 breach within a step. The Rollout sets the canary weight to 0, marks
  itself `Degraded`, and scales the canary pods down after 30 s.
- **Inconclusive** = fewer than 30 canary requests in the window: too few to tell 1 % from 0 %.
  More than 2 inconclusive measurements pause the rollout for a person (ticket alert
  `OrdersApiRolloutPaused` after 10 minutes); it never promotes on missing data.

### Automatic rollback
The abort above. Nothing in Git changes; the stable version keeps 100 % of traffic. Git still
describes the bad version until someone reverts the commit, and Argo CD shows the application
`Degraded` until then.

**Automatic rollback time** = from the first observation of canary weight > 0 on the HTTPRoute
to the first observation of canary weight 0 after the abort. Observed by `scripts/demo.sh` by
polling; each poll takes two API calls and a 2 s pause, so the script reports the measured
sampling period (about 3 s) as the precision of each end. This is how long real users could
reach the bad version.

### Manual rollback
`git revert` of the newest promotion commit (`make rollback-production`).
**Manual rollback time** = from the push of the revert to the production Rollout being `Healthy`
with the previous digest (`scripts/rollback-production.sh`). It runs through the same canary
steps, so it is minutes, not seconds; that is a deliberate trade-off (ADR 0003).

### Commit-to-production time
From the **committer time of the source commit on main** (the merge that changed `service/`) to
the **`Completed` condition time of the production Rollout** running the image built from it.
Computed by `scripts/lead-time.sh` from Git trailers (`Source-Commit-Time`, `Promoted-Tag`),
the tag's creation time and Rollout status, and reported in three parts, because the middle one
measures a person, not the system:

| Part | From → to | Contains |
|---|---|---|
| Pipeline | source commit → staging pin commit | CI, image build, scan, attestation |
| Tagging wait | staging pin → tag | staging canary, and the time until someone decides |
| Promotion | tag → production `Completed` | promote workflow, Argo CD poll, production canary |

### Expand/contract
A way to change a database schema so that the version already running keeps working:

1. **Expand**: add the new shape (column, table) next to the old one; the code writes both.
2. **Migrate**: backfill; the code reads the new shape, still writes both.
3. **Contract**: once no running or rollback-target version uses the old shape, remove it.

Every step is a separate release. Rolling back any single step leaves a version that works with
the current schema. Migrations run before the new version starts (a Job in Argo CD sync wave 0, named after the image digest; not a hook, see the migration Job template).

## Recovery

### Backup
A `pg_dump --format=custom` of the environment's database, written by the CronJob
`orders-db-backup` every 15 minutes to `/backups/<namespace>/orders-<UTC time>.dump`. `/backups`
is a directory of the host (`./backups`) mounted into every kind node, so it survives
`make down`. A file without `.partial` is complete.

### RPO (recovery point objective)
The most data, measured in time, that may be lost. Target: **15 minutes plus the dump duration**
(the backup interval: an order written just after a dump started is in the next one). Orders
created after the newest backup are lost in a full rebuild. If backups stop, the loss grows until
someone notices: `OrdersDbBackupMissing` fires 20 minutes after the last success (one missed run).

**Measured data loss** = newest order before the destroy minus newest order in the restored
database, in seconds, read while writes are still blocked (`scripts/drill-rebuild.sh`,
`scripts/restore.sh`). Order counts are recorded too; they include synthetic writes.

**Backup retention** = the newest 192 dumps per environment, whatever their age (48 h of dumps
while the lab runs). A lab that was off for a week keeps its last real dumps. `restore.sh` picks
by default the newest dump written before the current cluster existed, so a dump of the fresh,
nearly empty database is never restored by accident.

### RTO (recovery time objective) and measured RTO
**Measured RTO** = from the start of `make down` to the first successful read of restored data
through the Gateway:

```
RTO = make down + make up (all applications Healthy) + restore + first read
```

The objective is the measured value plus margin; it is stated only after a drill has produced
the number.

## Security

### Default deny
In `staging` and `production`, a NetworkPolicy selects every pod and allows nothing in either
direction. Each needed flow then has one explicit allow rule: DNS, Gateway → app, Prometheus →
app metrics, DB clients → database. Platform namespaces are not default-deny yet (ADR 0002).

### Non-root workload
`runAsNonRoot: true`, an explicit non-zero UID, no privilege escalation, all capabilities dropped,
read-only root filesystem, `RuntimeDefault` seccomp. Applies to orders-api, the migration Job,
PostgreSQL and the backup Job.

### Secret
A value that grants access (database passwords, Grafana admin password). Generated on the laptop
into `.lab/secrets.env` (git-ignored), created in the cluster by `scripts/bootstrap-secrets.sh`
during `make up`, never written to Git or to OpenTofu state. Gitleaks scans every pull request
and push.
