# ADR 0001: kind as the cluster, behind a swappable module

- Status: accepted
- Date: 2026-12-19

## Context

The lab must cost nothing, run on one laptop with about 8 GB for the lab, and be created and
destroyed by one command. It must still behave like a multi-node cluster: losing a node has to be
a real event, not a simulation. Later it should be possible to target a cloud cluster without
rewriting the platform.

## Options

| Option | Multi-node | Real node loss | Cost | Notes |
|---|---|---|---|---|
| kind | yes (containers as nodes) | `docker stop` of a node container | 0 | Upstream Kubernetes, conformance-tested; CNI can be replaced |
| k3d / k3s | yes | yes | 0 | k3s differs from upstream (embedded components, Traefik, flannel defaults) |
| minikube | partly (multi-node is secondary) | awkward | 0 | Single-node is the primary use case |
| Managed cloud (EKS, AKS, GKE) | yes | yes | not 0 | Explicit non-goal |

## Decision

kind with 1 control-plane node and 3 workers, default CNI disabled and kube-proxy disabled
(Cilium replaces both, ADR 0002). Created by the OpenTofu provider `tehcyx/kind` inside
`infra/modules/kind-cluster`.

The module has a fixed contract (outputs `endpoint`, `api_server_host`, CA, client credentials,
`kubeconfig_path`). Everything above it, Cilium, Argo CD and all of `platform/` and `apps/`,
depends only on that contract.

Host ports 80/443 on 127.0.0.1 map to the Gateway listeners 8080/8443 on the control-plane node,
and `./backups` is mounted into every node at `/backups`.

## Consequences

- One command creates and destroys the environment; nothing persists in the cluster across
  `make down` except what is in Git and in `./backups`.
- Node loss is real: a stopped node container stops its kubelet, its pods and its network.
- Nodes share the laptop's kernel and disk. A drill does not exercise disk or kernel failures.
- No LoadBalancer implementation: the Gateway runs on the host network (ADR 0002).
- Swapping to a cloud cluster means a new module with the same outputs, plus cloud-specific
  values (LoadBalancer Gateway instead of host network, a cloud StorageClass, an object store
  instead of the host directory for backups). `platform/` and `apps/` stay unchanged.
