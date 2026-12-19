# ADR 0002: Cilium as CNI, kube-proxy replacement and Gateway API implementation

- Status: accepted
- Date: 2026-12-19

## Context

The cluster needs: a CNI that enforces NetworkPolicy (kind's default kindnet does not), an
implementation of the Gateway API for HTTPS routing, and weighted routing that Argo Rollouts can
drive for canaries. Fewer moving parts is better on 8 GB.

## Options

| Option | NetworkPolicy | Gateway API | Extra components |
|---|---|---|---|
| Cilium | yes, plus CiliumNetworkPolicy (L7, entities, deny rules) | yes, built-in Envoy | none |
| Calico + Envoy Gateway | yes | via Envoy Gateway | a second project to run and upgrade |
| kindnet + ingress-nginx | no | no (Ingress only) | NetworkPolicy would be silently ignored |

## Decision

Cilium 1.20 with `kubeProxyReplacement: true` (required for its Gateway API support),
`gatewayAPI.enabled: true` and `gatewayAPI.hostNetwork.enabled: true`. Gateway API CRDs v1.6.3
(the version Cilium 1.20 is built against) are installed before Cilium by OpenTofu, because
Cilium only enables the Gateway controller if the CRDs exist when it starts.

Host-network mode exposes Envoy on every node's network at the listener ports (8080/8443) since
kind has no LoadBalancer. Ports above 1023 avoid granting `NET_BIND_SERVICE` to Envoy.

## Network policy scope

`staging` and `production` are default-deny for ingress and egress, with one allow rule per
required flow ([architecture.md](../architecture.md#network-policy-matrix-staging-production)).
The Gateway reaches pods with Cilium's reserved `ingress` identity, which plain NetworkPolicy
cannot select, so that single rule is a CiliumNetworkPolicy.

Platform namespaces (`argocd`, `monitoring`, `cert-manager`, `argo-rollouts`, `kube-system`,
`gateway`, `load`) are **not** default-deny yet. They need egress to the Kubernetes API and the
internet (Git, Helm repositories, image registries, plugin download), and getting that wrong
breaks bootstrap in ways that are hard to see. This is a known gap, tracked as the next
hardening step, not an oversight.

## Consequences

- NetworkPolicies are enforced; a missing allow rule shows up as a timeout, visible with
  `cilium monitor` or Hubble (Hubble UI disabled to save memory).
- One project provides CNI, service load balancing and Gateway.
- The Gateway's address is any node's IP; on the laptop it is reached through the kind port
  mapping on the control-plane node.
- Upgrading Cilium means checking the matching Gateway API CRD version first.
