# ScyllaBackupNeverSucceeded

**Severity:** warning · **For:** 26h

## What fired

A live backup task - one the operator keeps as a ScyllaDBManagerTask (`namespace`/`name` in the alert, `task` its Manager ID) - has no successful run on record: it never ran, or none of the runs Manager keeps was good. Since Manager 3.13 a restart of Manager does not empty this - at its start it reads each task's last success back from the task's last 50 runs (seen in production on 2026-12-25: Manager started 05:02 UTC and showed the backup's last success of 03:00 UTC). Up to 3.12 the metric was counted from Manager's start, and this alert also meant "not once in the 26 h since an upgrade restarted it". A deleted task or cluster is not counted: Manager keeps exporting its counters at 0.

## How bad

As [ScyllaBackupMissed](ScyllaBackupMissed.md): no fresh snapshot.

## First steps

```bash
M="kubectl -n scylla-manager exec deploy/scylla-manager -c scylla-manager --"
$M sctool cluster list
kubectl -n <namespace> get scylladbmanagertasks <name> -o jsonpath='{.status}{"\n"}'   # its Manager ID, its conditions
$M sctool tasks -c <namespace>/<ScyllaCluster>
$M sctool progress -c <cluster> <type>/<task name>      # the last run: its error per host
kubectl -n scylla-manager logs deploy/scylla-manager --since=6h | grep -iE 'error|fail' | tail -20
```

## Root-cause investigation

| Symptom | Cause |
|---|---|
| `agent not available`, `connection refused` to a node's 10001 | the ScyllaDB pod's manager agent down or not yet registered (after a pod restart) |
| `AccessDenied`, `NoSuchBucket` in a backup | the agents' store credentials (`scylla-agent-config-secret`) or the `scylla-backups` bucket |
| `context deadline exceeded` uploading | the Pi backup store slow or down |
| the task missing from `sctool tasks` | the operator did not register it: its ScyllaDBManagerTask resource (`kubectl get scylladbmanagertasks -A`) and the operator's log |

## Fix

As [ScyllaBackupMissed](ScyllaBackupMissed.md); the ops playbook scylla-backup-check.yml runs one backup per production cluster and checks its snapshot.

## Verification

A run ends DONE; the alert resolves.
