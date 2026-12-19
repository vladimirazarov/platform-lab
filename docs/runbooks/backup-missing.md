# Runbook: OrdersDbBackupMissing

| | |
|---|---|
| Severity | **ticket** |
| Meaning | No successful `orders-db-backup` run in `{{ namespace }}` for more than 30 minutes (two missed 15-minute runs), or none at all since the CronJob was created over an hour ago. The RPO of 15 minutes is not being met; a rebuild now would lose more data. |
| Signal | `kube_cronjob_status_last_successful_time{cronjob="orders-db-backup"}` (kube-state-metrics) |

`export KUBECONFIG=$PWD/.lab/kubeconfig; NS=<namespace from the alert>`

## 1. What happened to the last runs?

```bash
kubectl -n $NS get cronjob orders-db-backup
kubectl -n $NS get jobs -l app.kubernetes.io/name=orders-db-backup --sort-by=.metadata.creationTimestamp
kubectl -n $NS logs job/<newest job name>
ls -lt backups/$NS | head
```

| Finding | Action |
|---|---|
| `pg_dump: error: connection ... failed` | Database down or unreachable: `kubectl -n $NS get pod orders-db-0`; NetworkPolicy changes in the last commits? |
| `Permission denied` on `/backups/...` | Host directory permissions: `chmod 0777 backups backups/$NS` (the Job runs as uid 70). |
| `hostPath type check failed: /backups` | The node has no `/backups` mount: the cluster was created without it; `make down && make up`. |
| Jobs not created at all | CronJob suspended or `startingDeadlineSeconds` missed (laptop asleep): run one now. |
| Disk full | `df -h backups`; old dumps are deleted after 48 h; remove `.partial` leftovers. |

## 2. Take a backup now

```bash
make backup-now ENV=$NS
```

## 3. Close

The alert resolves on the next successful run. If dumps were missing for longer than the RPO,
say so in the ticket: that window could not have been restored.
