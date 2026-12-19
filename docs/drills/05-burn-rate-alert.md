# Drill 5: Burn-rate alert fires and is handled

**Status: not run yet.**

## Hypothesis

Staging's orders-api loses its database (a CiliumNetworkPolicy `ingressDeny` on port 5432, then
a database pod restart so no old connection survives). Then:

1. Every business request is answered **503 within 2 s**: the denied connection attempts hit
   `connect_timeout=2` or the 2 s store timeout, and the service maps both to 503 and logs an
   ERROR line. Without those timeouts the requests would hang until the client gave up and be
   recorded as 499, which the SLI does not count; the alert would never fire. Readiness does not
   depend on the database, so pods stay in rotation and every failure is counted by the SLI.
   The synthetic traffic keeps its rate while requests are slow (k6 `maxVUs`).
2. `orders:sli_errors:ratio_rate5m` passes 7.2 % (burn 14.4) within about 1 minute.
3. `orders:sli_errors:ratio_rate1h` passes 7.2 % after about 4.5 minutes of 100 % errors
   (when 7.2 % of the last hour's requests are failures).
4. `OrdersApiErrorBudgetFastBurn` is pending, then firing after `for: 2m`, and **active in
   Alertmanager within ≤ 8 minutes** of the fault, routed to the `page` receiver.
5. The [runbook](../runbooks/error-budget-fast-burn.md) leads to the cause in step 2/3 (drill
   leftover policy / database unreachable).
6. After the fault is removed, the service answers 200 within **≤ 30 s** (pool reconnects).

## Setup

- Lab running for at least 1 hour (so the 1 h window has a full hour of data).
- Synthetic traffic running (staging receives 5 iterations/s ≈ 10 req/s).

## Commands

```bash
make drill-burn-rate
```

While it runs, follow the runbook as if paged: open Alertmanager, the dashboard for `staging`,
and work through the steps. Note the time at which the runbook pointed to the cause.

## Evidence

*To fill:* `evidence/<time>-burn-rate/summary.md`, `alertmanager-alerts.json`, a screenshot of
the alert in Alertmanager and of the *Burn rate* and *Error ratio* panels.

## Result

*To fill.*

| Measure | Hypothesis | Measured |
|---|---|---|
| Alert active in Alertmanager after | ≤ 8 min | |
| Receiver | page | |
| Runbook led to the cause after | | |
| Recovery after fault removed | ≤ 30 s | |

## What changed afterwards

*To fill.*
