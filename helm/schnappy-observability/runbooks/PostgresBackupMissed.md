# PostgresBackupMissed

**Severity:** warning · **For:** 1h

## What fired

The last successful base backup of the archive the Cluster writes now ended more than 26 h ago: the Barman Cloud plugin's record of that archive (the alert's `server_name`) in the Cluster's ObjectStore (`object_store`) - `time() - barmancloud_objectstore_last_successful_backup_timestamp_seconds > 26 * 3600`, joined to the Cluster's `cnpg_cluster_backup_store_info` on namespace, object_store and server_name. Another archive in the same store (an older major's) never counts. The daily ScheduledBackup did not produce one.

## How bad

Restores need more WAL replayed (slower), and a WAL gap would leave only the old base backup.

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
| an upgrade just moved the major | the old major's WAL archive cannot restore the new one: a fresh base backup is due (the upgrade's barman check takes it) |

## Fix

Check the ScheduledBackup (`kubectl -n $NS get scheduledbackups.postgresql.cnpg.io`: suspended? its last schedule time?), fix, and take a backup as in [PostgresBackupFailed](PostgresBackupFailed.md).

## Verification

The ObjectStore's `serverRecoveryWindow` entry for the Cluster's serverName has a recent `lastSuccessfulBackupTime` (the plugin writes it after each backup); the alert resolves within an hour.
