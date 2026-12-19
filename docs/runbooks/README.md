# Runbooks

One runbook per alert this repository defines. Each alert links its runbook in the
`runbook_url` annotation.

| Alert | Severity | Runbook |
|---|---|---|
| `OrdersApiErrorBudgetFastBurn` | page | [error-budget-fast-burn.md](error-budget-fast-burn.md) |
| `OrdersApiErrorBudgetSlowBurn` | ticket | [error-budget-slow-burn.md](error-budget-slow-burn.md) |
| `OrdersDbBackupMissing` | ticket | [backup-missing.md](backup-missing.md) |
| `OrdersApiSliMissing` | page | [sli-missing.md](sli-missing.md) |
| `OrdersApiRolloutAborted` | ticket | [rollout-aborted.md](rollout-aborted.md) |
| `OrdersApiRolloutPaused` | ticket | [rollout-aborted.md](rollout-aborted.md#paused-canary) |

Alerts from kube-prometheus-stack's default rules (node, kubelet, Prometheus itself) link to the
upstream runbooks at runbooks.prometheus-operator.dev. They route by their own severity:
`critical` to the page receiver, `warning` to the ticket receiver.
