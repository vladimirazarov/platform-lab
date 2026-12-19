# Architecture

Terms are defined in [definitions.md](definitions.md).

## Layers and who changes them

```mermaid
flowchart TB
  subgraph laptop["Laptop"]
    make["make up / down"]
    secrets[".lab/secrets.env<br/>(never committed)"]
    backups["./backups<br/>(host directory)"]
  end

  subgraph gh["GitHub"]
    repo["Git repository<br/>(desired state)"]
    actions["Actions: ci, release, promote"]
    ghcr["GHCR<br/>images by digest"]
  end

  subgraph kind["kind cluster: 1 control plane + 3 workers"]
    subgraph boot["Bootstrap (OpenTofu, once)"]
      crds["Gateway API CRDs"]
      cilium["Cilium (CNI, kube-proxy replacement, Gateway)"]
      argocd["Argo CD + root Application"]
    end
    subgraph platform["Platform (Argo CD)"]
      certm["cert-manager + internal CA"]
      rollouts["Argo Rollouts + Gateway API plugin"]
      prom["kube-prometheus-stack"]
      ms["metrics-server"]
      cfg["platform-config: Gateway, SLO rules,<br/>dashboard, synthetic traffic"]
    end
    subgraph envs["Environments (Argo CD)"]
      stg["staging: orders-api + PostgreSQL"]
      prd["production: orders-api + PostgreSQL"]
    end
  end

  make --> boot
  secrets --> boot
  repo -- "pull every 60 s" --> argocd
  argocd --> platform
  argocd --> envs
  actions -- "push image" --> ghcr
  actions -- "commit digest" --> repo
  ghcr -- "pull by digest" --> envs
  envs -- "pg_dump every 15 min" --> backups
```

| Layer | Contents | Changed by |
|---|---|---|
| Cluster | kind, 4 nodes, no default CNI, no kube-proxy | OpenTofu module `infra/modules/kind-cluster` (swappable) |
| Bootstrap | Gateway API CRDs, Cilium, Argo CD, root Application, Secrets | OpenTofu `infra/main.tf`, once per `make up` |
| Platform | cert-manager, Argo Rollouts, Prometheus stack, metrics-server, cluster config | Git → Argo CD (`platform/`) |
| Environments | orders-api, PostgreSQL, backups, policies | Git → Argo CD (`apps/orders-api/`) |

After bootstrap, the only way to change the cluster is a commit. Argo CD runs with
`selfHeal: true` and `prune: true`: manual changes to managed objects are reverted, and objects
removed from Git are deleted. The one deliberate exception is the fault object created and removed
by the burn-rate drill.

## Request path

```mermaid
sequenceDiagram
  participant C as Client (curl, k6)
  participant H as Laptop 127.0.0.1:443
  participant E as Envoy (Cilium Gateway,<br/>host network, control-plane node :8443)
  participant S as orders-api pod (stable or canary)
  participant D as PostgreSQL (orders-db-0)
  C->>H: HTTPS orders.localhost
  H->>E: kind port mapping 443 -> 8443
  E->>E: TLS termination (lab-tls, issued by lab CA)<br/>HTTPRoute orders-api: weight stable/canary
  E->>S: HTTP :8080 (identity "ingress", allowed by CiliumNetworkPolicy)
  S->>D: TCP 5432 (allowed: db-client -> orders-db)
  D-->>S: rows
  S-->>E: JSON, status, X-Request-Id
  E-->>C: HTTPS response
```

1. `orders.localhost` and `*.localhost` resolve to 127.0.0.1 (RFC 6761). kind maps host
   127.0.0.1:443 to port 8443 of the control-plane node container.
2. Cilium runs the Gateway's Envoy on the host network of every node (no LoadBalancer exists in
   kind), so 8443 on the node is the HTTPS listener of Gateway `gateway/lab`.
3. Envoy terminates TLS with the certificate `gateway/lab-tls`, issued by the `lab-ca`
   ClusterIssuer and renewed by cert-manager.
4. The HTTPRoute for the hostname picks `orders-api-stable` or `orders-api-canary` by weight.
   Outside a canary the weights are 100/0.
5. Envoy connects to a pod on port 8080. Pods are in a default-deny namespace; the
   CiliumNetworkPolicy `allow-gateway-to-app` admits the Gateway's `ingress` identity.
6. orders-api queries PostgreSQL through the `orders-db` Service; NetworkPolicies allow only pods
   labelled `platform-lab/db-client=true` to reach port 5432.

Plain HTTP on :80 is answered with a 301 to HTTPS.

## Release path

```mermaid
sequenceDiagram
  participant Dev as Developer
  participant GH as GitHub
  participant CI as Actions
  participant R as GHCR
  participant A as Argo CD
  participant RO as Argo Rollouts
  participant P as Prometheus
  Dev->>GH: merge PR to main (service/ changed)
  GH->>CI: release.yml
  CI->>CI: ci.yml again (tests, lint, manifests)
  CI->>R: push amd64+arm64 by digest
  CI->>R: Trivy scan of the pushed digest, per platform (fail on fixable HIGH/CRITICAL)
  CI->>R: provenance attestation
  CI->>GH: commit digest to values-staging.yaml (Source-Commit trailer)
  A->>GH: poll (60 s)
  A->>A: sync staging: DB (wave -1), migration Job (wave 0), Rollout (wave 1)
  RO->>RO: canary 10 % -> analysis -> 50 % -> analysis -> 100 %
  RO->>P: canary error ratio, every 30 s
  Dev->>GH: push tag vX.Y.Z
  GH->>CI: promote.yml: digest built from the tagged commit, attestation verified
  CI->>GH: commit digest to values-production.yaml, chart revision = tag
  A->>A: sync production (chart at the tag) -> same canary steps
```

## Placement decisions

| What | Where | Why |
|---|---|---|
| Prometheus, Alertmanager, Grafana, synthetic traffic | control-plane node | A worker stopped in a drill must not stop the measurement of that drill. |
| PostgreSQL, backup Job | control-plane node | One database instance per environment is a single point of failure by design (non-goal: HA database). Pinning it to the node that drills never stop keeps the node-loss drill about the stateless tier. Stated, not hidden: ADR 0004. |
| orders-api | workers, spread by hostname | Survive the loss of one worker. Evicted 30 s after a node becomes unreachable (default 300 s). |

## Probes and shutdown

| Endpoint (admin port 9090) | Meaning | Used by |
|---|---|---|
| `/livez` | The process serves HTTP. Never checks dependencies, so a database outage does not restart every pod. | livenessProbe |
| `/readyz` | The pod should receive traffic. False only while draining. Database errors are returned as 5xx (503 for an unreachable or slow database, within 2 s) and counted by the SLI instead of hiding pods. | readinessProbe, startupProbe |
| `/metrics` | Prometheus metrics (PodMonitor). | Prometheus |

On SIGTERM: `/readyz` turns 503, the pod keeps serving for 5 s while it leaves the endpoints, then
stops accepting and gives in-flight requests up to 20 s. `terminationGracePeriodSeconds` is 30.

## Network policy matrix (staging, production)

| From → To | Port | Rule |
|---|---|---|
| any pod → kube-dns | 53 UDP/TCP | `allow-dns` |
| Gateway (Cilium `ingress` identity) → orders-api | 8080 | `allow-gateway-to-app` (CiliumNetworkPolicy) |
| monitoring/prometheus → orders-api | 9090 | `allow-metrics-scrape` |
| `platform-lab/db-client=true` → orders-db | 5432 | `allow-db-clients-egress`, `allow-db-from-clients` |
| everything else | – | denied by `default-deny` |

Kubelet probes come from the node itself, which Cilium allows by default.
