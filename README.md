# Platform Lab

A reproducible Kubernetes platform that runs one small revenue-style service, **orders-api**
(checkout for a shop), the way a business needs it run: releases that cannot take production
down, availability that is measured, and recovery that has been proven.

Everything is code. `make up` creates the whole environment, `make down` destroys it, and it costs
nothing to run: one laptop, a public GitHub repository, GitHub Actions and GHCR free tiers.
The first `make up` needs one released image (a one-time setup, [Quick start](#quick-start) step 0).

Every term used below is defined precisely in [docs/definitions.md](docs/definitions.md).

## What it proves

| Business concern | How | Evidence |
|---|---|---|
| Availability | SLO 99.5 % (window: 30 days, capped by Prometheus history since the last `make up`), multi-window burn-rate alerts, a page when the SLI itself disappears; the service survives losing a **worker** node under load, measured on the client side too | [SLO rules](platform/config/monitoring/slo-orders-api.yaml) · [drill 2](docs/drills/02-node-loss.md) · [drill 5](docs/drills/05-burn-rate-alert.md) |
| Change safety | Canary 10 % → 50 % → 100 %, the 10 % and 50 % steps gated by the canary's own error ratio in Prometheus (with a minimum request count), automatic abort; production changes (image and chart) only through a tag; schema changes by expand/contract | [Rollout](apps/orders-api/chart/templates/rollout.yaml) · [analysis](apps/orders-api/chart/templates/analysistemplate.yaml) · [drill 1](docs/drills/01-bad-release.md) · [drill 4](docs/drills/04-schema-change.md) |
| Recovery | Whole platform rebuilt from Git plus a database backup restored with writes stopped, RTO and data loss (in time) measured | [backup CronJob](apps/orders-api/chart/templates/backup-cronjob.yaml) · [drill 3](docs/drills/03-full-rebuild.md) |
| Security | Default-deny networking in workload namespaces, the pushed image digest scanned for every platform before it is deployed, referenced by digest with provenance, no secrets in Git, non-root read-only workloads | [network policies](apps/orders-api/chart/templates/networkpolicies.yaml) · [release workflow](.github/workflows/release.yml) · [ADR 0002](docs/adr/0002-cilium.md) |
| Ownership | One person built it, broke it on purpose, fixed it, and wrote down what happened | [drills](docs/drills/) · [postmortems](docs/postmortems/) · [runbooks](docs/runbooks/) |

## Measured numbers

Every number here comes from a recorded drill in [docs/drills/](docs/drills/); a cell is filled
only by committing the drill's evidence. Measured on 2026-12-19, Docker VM with 7.7 GiB on an
arm64 Mac, synthetic traffic only.

| Number | Definition | Value | Source |
|---|---|---|---|
| `make up` on a clean machine | [definitions](docs/definitions.md#rto-recovery-time-objective-and-measured-rto) | **15 min 35 s**: over the 15-minute budget, almost all image pulls (before the image caches; warm time not measured yet) | [drill 3](docs/drills/03-full-rebuild.md#result) |
| Commit-to-staging time (pipeline only) | [definitions](docs/definitions.md#commit-to-production-time) | **161 s** (CI, multi-arch build, scan, staging pin) | [drill 4](docs/drills/04-schema-change.md#result), `make lead-time` |
| Commit-to-production time (includes the wait for a person to tag) | [definitions](docs/definitions.md#commit-to-production-time) | **971 s** (16 min 11 s): pipeline 161 s, waiting for the tag 420 s, promotion and canary 390 s | [drill 4](docs/drills/04-schema-change.md#result), `make lead-time` |
| Automatic rollback time | [definitions](docs/definitions.md#automatic-rollback) | **120 s**, 31 failed requests, production untouched (first attempt paused instead: [postmortem 0001](docs/postmortems/0001-canary-paused-instead-of-aborting.md)) | [drill 1](docs/drills/01-bad-release.md#result) |
| Manual rollback time | [definitions](docs/definitions.md#manual-rollback) | **416 s**, 0 failed requests under load (the rollback goes through the canary too) | [drill 4](docs/drills/04-schema-change.md#result) |
| RTO (measured) | [definitions](docs/definitions.md#rto-recovery-time-objective-and-measured-rto) | **15 min 46 s** (restore itself 3 s) | [drill 3](docs/drills/03-full-rebuild.md#result) |
| RPO | [definitions](docs/definitions.md#rpo-recovery-point-objective) | target 15 min + dump duration; **measured data loss 12 min** of orders | [drill 3](docs/drills/03-full-rebuild.md#result) |
| Client-side failures when a worker node is lost under load, in error-budget terms | [definitions](docs/definitions.md#error-budget) | **1 269 requests (2.05 %) in a 48 s blackhole = 0.095 % of a 30-day budget**; the server-side SLI saw 0 ([postmortem 0002](docs/postmortems/0002-worker-loss-blackhole.md)) | [drill 2](docs/drills/02-node-loss.md#result) |
| Fast-burn alert time to fire | [definitions](docs/definitions.md#multi-window-burn-rate-alert) | fired in drill 1 (staging, 8 min 24 s after the first failure, young lab); the dedicated drill 5 is not run yet | [drill 1](docs/drills/01-bad-release.md#result) |

## Quick start

Requirements: Docker with about 8 GB of memory (the lab uses about 4.8 GiB; other clusters in the same Docker VM starved its API server on the first run), `kubectl`, `tofu` (OpenTofu ≥ 1.13), `git`,
`openssl`, `python3`. On macOS: `brew install kubectl opentofu`.

**Step 0, once per repository.** The cluster runs images built by CI, so one must exist first.
`make up` checks this in seconds and prints these steps if they are missing:

1. `git push origin main`: the release workflow builds, scans and pins the image for staging.
2. On GitHub: Packages → orders-api → Package settings → Change visibility → Public
   (GHCR packages start private; the cluster pulls without credentials).
3. `git pull && git tag v0.1.0 && git push origin v0.1.0`: the promote workflow pins production.
4. `git pull`.

A fork changes the repository name in one sweep; CI fails until every reference matches
(`scripts/check-repo-identity.sh owner/name` prints the command).

```bash
make up          # cluster + platform + staging + production, waits until healthy (prints the time)
make status      # Argo CD applications, rollouts, URLs
make ca          # export the lab CA, then: curl --cacert .lab/ca.crt https://orders.localhost/orders
make passwords   # Grafana and Argo CD logins
make demo        # canary release that succeeds, then a bad one that is aborted (pushes to main; CI gates the image)
make down        # destroy; ./backups and .lab/secrets.env survive
make help        # everything else
```

| URL | What |
|---|---|
| https://orders.localhost/orders | production API |
| https://orders.staging.localhost/orders | staging API |
| https://grafana.localhost | dashboard *orders-api: SLO and releases* |
| https://argocd.localhost | Argo CD |
| https://prometheus.localhost, https://alertmanager.localhost | metrics, alerts |

```bash
curl --cacert .lab/ca.crt -X POST https://orders.localhost/orders \
  -H 'Content-Type: application/json' \
  -d '{"customer_email":"ana@example.com","items":[{"sku":"SKU-1","quantity":2,"unit_price_cents":1299}]}'
```

## How a change reaches production

1. Pull request: Go tests (unit + integration against PostgreSQL), golangci-lint, Gitleaks,
   Helm lint, kubeconform on every rendered manifest, OpenTofu validate, actionlint
   ([ci.yml](.github/workflows/ci.yml)).
2. Merge to `main`: CI runs again, then one image per commit is pushed to GHCR by digest
   (amd64 + arm64). Trivy scans that pushed digest for each platform (fails on fixable
   HIGH/CRITICAL); only a clean digest gets a provenance attestation and is committed to
   [values-staging.yaml](apps/orders-api/values-staging.yaml)
   ([release.yml](.github/workflows/release.yml)).
3. Argo CD syncs staging: migrations (expand/contract) run first, then a canary.
4. A tag `vX.Y.Z` on a commit of `main` promotes the image built from that commit (found by the
   `Source-Commit` trailer of its staging pin; for a commit without a new image, the digest
   staging ran at it), after verifying its attestation. One commit on `main` writes that digest
   and the tag into [production's Application](platform/apps/orders-api-production.yaml); Argo CD
   then reads the chart and [values-production.yaml](apps/orders-api/values-production.yaml) at
   the tag. Nothing is rebuilt, and
   a chart change on `main` reaches production only with the next tag
   ([promote.yml](.github/workflows/promote.yml)).
5. Production runs the same canary. A failed analysis aborts it automatically; a manual rollback
   is `make rollback-production` (a `git revert` of the promotion).

## Repository layout

```
Makefile              up, down, demo, drill targets (make help)
infra/                OpenTofu: kind cluster (swappable module), Gateway API CRDs, Cilium, Argo CD
platform/             Argo CD applications for platform components and cluster config
apps/orders-api/      Helm chart, values per environment, Rollout and analysis
service/              Go source, migrations, Dockerfile
load/                 k6 scripts
scripts/              bootstrap, health wait, demo, drills, backup/restore, measurements
docs/definitions.md   every term and number, with how it is measured
docs/architecture.md  diagrams, request path, release path, policy matrix
docs/adr/             decisions: kind, Cilium, canary method, backups
docs/runbooks/        one runbook per alert
docs/drills/          drill reports and their evidence
docs/postmortems/     blameless postmortems of drills
.github/workflows/    CI, release, promotion
```

## Components and versions

| Component | Version | Role |
|---|---|---|
| kind / Kubernetes | 0.33 / 1.37.0 | 1 control plane + 3 workers |
| Cilium | 1.20.6 | CNI, kube-proxy replacement, Gateway API (Envoy on host network) |
| Gateway API CRDs | 1.6.3 | HTTPS routing, canary weights |
| Argo CD | 3.6 (chart 10.20.12) | GitOps, the only writer after bootstrap |
| Argo Rollouts | 1.11.0 + Gateway API plugin 0.18.0 | canary, analysis, abort |
| cert-manager | 1.22.0 | internal CA, gateway certificate |
| kube-prometheus-stack | 96.8.2 | Prometheus, Alertmanager, Grafana, kube-state-metrics |
| metrics-server | 0.9 (chart 3.14.0) | HPA |
| PostgreSQL | 18 | one StatefulSet per environment |
| Go | 1.27 | orders-api |

## Scope and known limits

Non-goals: multi-region, service mesh, managed cloud, high traffic, a highly available database.

Stated limits, each explained where it is decided:

**Measurement**
- The SLI is measured by the service; requests that never reach a pod (gateway errors, the
  seconds before a lost node's pods leave the endpoints) are visible only on the client side.
  Drill 2 reports both ([definitions](docs/definitions.md#sli-service-level-indicator)).
- Prometheus storage lives in the cluster, so the 30-day window really starts at the last
  `make up`; on a young lab one bad canary is a large share of the budget.
- Most traffic is the lab's own synthetic k6 load (mostly reads, about 7 requests/s per
  environment). It gives the SLO and the canary a steady denominator; it is not user behaviour.
- The canary gate sees errors (5xx, including database timeouts, which become 503 after 2 s).
  It does not judge latency, and there is no analysis at 100 %: promotion follows the 50 % step.
- The automatic rollback time is measured by polling every few seconds; its precision is the
  loop period (about 3 s), stated with each result.

**Topology**
- The control-plane node holds the only way in from the laptop (host ports 80/443 are mapped
  to it; Envoy itself runs on every node), PostgreSQL, Prometheus, Alertmanager, Grafana and the
  synthetic traffic. The node-loss drill stops a
  **worker**; losing the control plane is an outage by design ([ADR 0001](docs/adr/0001-kind-cluster.md)).
- PostgreSQL is a single instance per environment; restore means downtime for writes
  ([ADR 0004](docs/adr/0004-backups.md)).
- Backups live on the same laptop as the cluster: they survive cluster loss, not laptop loss.
  Worst-case RPO is the backup interval plus the dump duration, plus up to 20 minutes before
  `OrdersDbBackupMissing` reports a stopped backup.

**Delivery**
- The release bot pushes the staging and production pins straight to `main`. With branch
  protection, the bot needs a bypass rule or a deploy key.
- `make demo` pushes commits to `main` (CI still gates the image).
- Concurrent releases: every commit gets an image; pins are serialised and never move staging
  to an older commit.
- Argo CD's UI is read-only except sync and Rollout actions; everything else changes through Git.
  Bootstrap (cluster, Cilium, Argo CD itself) is OpenTofu, outside Argo CD.

**Security**
- Platform namespaces are not default-deny yet; workload namespaces are ([ADR 0002](docs/adr/0002-cilium.md)).
- The fault-injection switch exists in the binary for drills; the chart refuses a non-zero
  value in production.
- Alert receivers have no external integration (zero cost); "fired" means active in Alertmanager.
  The chart's built-in alerts route by severity too (critical → page, warning → ticket).
- `kind` on macOS; host-directory permissions for backups are not tuned for a Linux host.
