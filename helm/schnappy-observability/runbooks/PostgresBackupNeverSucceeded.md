# PostgresBackupNeverSucceeded

**Severity:** warning · **For:** 26h

## What fired

A Cluster with a backup store (its `spec.plugins` entry `barman-cloud.cloudnative-pg.io`, the Barman Cloud plugin - kube-state-metrics' `cnpg_cluster_backup_store_info`, its `object_store` and `server_name` labels the entry's ObjectStore and archive) has had no successful base backup for 26 h in the archive it writes now - its ObjectStore's `serverRecoveryWindow` has no entry with a `lastSuccessfulBackupTime` for its serverName (`barmancloud_objectstore_last_successful_backup_timestamp_seconds` with its `object_store` and `server_name`): a new or rebuilt cluster, or a new serverName (a major upgrade's), whatever the old archive holds. Its `ContinuousArchiving` condition is no sign of a store: CNPG 1.30 sets it True on a cluster with none (the test environment's).

## How bad

WAL alone cannot be restored without a base backup: there is no restore point.

## First steps

```bash
NS=<namespace from the alert>; C=<cluster from the alert>
kubectl -n $NS get clusters.postgresql.cnpg.io $C -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}: {.message}{"\n"}{end}'
# the ObjectStore and the archive (serverName) the Cluster writes now - its Barman Cloud plugin entry's - and each
# archive's recovery window in that ObjectStore: first recoverability point, last successful and last failed base backup.
# The plugin's record, and the backup alerts' (CloudNativePG sets no status.lastSuccessfulBackup for a plugin's backups)
OS=$(kubectl -n $NS get clusters.postgresql.cnpg.io $C -o jsonpath='{.spec.plugins[?(@.name=="barman-cloud.cloudnative-pg.io")].parameters.barmanObjectName}')
SRV=$(kubectl -n $NS get clusters.postgresql.cnpg.io $C -o jsonpath='{.spec.plugins[?(@.name=="barman-cloud.cloudnative-pg.io")].parameters.serverName}')
echo "archives $SRV into $OS"; kubectl -n $NS get objectstores.barmancloud.cnpg.io $OS -o jsonpath='{.status.serverRecoveryWindow}{"\n"}'
kubectl -n $NS get backups.postgresql.cnpg.io --sort-by=.metadata.creationTimestamp | tail -5
# barman-cloud runs in the plugin's sidecar (plugin-barman-cloud), postgres' wal-archive calls it
P=$(kubectl -n $NS get clusters.postgresql.cnpg.io $C -o jsonpath='{.status.currentPrimary}')
kubectl -n $NS logs $P -c plugin-barman-cloud --since=2h | grep -iE 'barman|archive|backup|error' | tail -20
kubectl -n $NS logs $P -c postgres --since=2h | grep -iE 'wal-archive|archive|plugin|error' | tail -20
```

## Root-cause investigation

| Symptom | Cause |
|---|---|
| `barman-cloud-wal-archive` / `barman-cloud-backup` connection refused or timed out | the Pi backup store (versitygw on both Pis, the VIP :9000) down, or a NetworkPolicy dropping the egress |
| `AccessDenied`, `InvalidAccessKeyId` | the store credentials (the Secret the ObjectStore's `spec.configuration.s3Credentials` names, from Vault's backup-store) wrong or rotated |
| no `plugin-barman-cloud` container in the pod, or errors naming the plugin `barman-cloud.cloudnative-pg.io` or the ObjectStore `<cluster>-objectstore` | the Barman Cloud plugin (its Deployment in `cnpg-system`) down, or the Cluster's ObjectStore missing (`kubectl -n $NS get objectstores.barmancloud.cnpg.io`) |
| `NoSuchBucket` | the `postgres-backups` bucket missing (tasks/versitygw.yml creates it) |
| `No space left` on the Pis | the Gluster backup volume full (`df -h /var/lib/minio/data` on a Pi) |
| every cluster with a store at once, their ObjectStores' windows filled | `barmancloud_objectstore_last_successful_backup_timestamp_seconds` gone from Prometheus: kube-state-metrics may not list ObjectStores (its ClusterRole's `barmancloud.cnpg.io` rule) or its custom-resource config is broken (its log) |
| an upgrade just moved the major | the old major's WAL archive cannot restore the new one: a fresh base backup is due (the upgrade's barman check takes it) |

## Fix

Take a base backup now (see [PostgresBackupFailed](PostgresBackupFailed.md)); check the ScheduledBackup exists for this cluster.

## Verification

The ObjectStore's `serverRecoveryWindow` has the Cluster's serverName with a `lastSuccessfulBackupTime`; the alert resolves.
