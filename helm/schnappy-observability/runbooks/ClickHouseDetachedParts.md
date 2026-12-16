# ClickHouseDetachedParts

**Severity:** warning · **For:** at once, for an hour

## What fired

ClickHouse's count of detached parts (`ClickHouseAsyncMetrics_NumberOfDetachedParts`, a heavy asynchronous metric
updated every 120 s - `asynchronous_metrics_enable_heavy_metrics` in `files/clickhouse-config.xml`) rose within the
last hour. The alert reads the highest count per pod across a restart, so the parts a start detaches count too. It
clears an hour after the last rise; a clean-up of `detached/` lowers the count and fires nothing.

## Impact

A detached part is out of every query: its rows are not in `logs.podlogs` (or whichever table) until attached again.
Parts ClickHouse detaches itself were broken or unexpected - most often after a hard reset of ten. If many break at one
start, the table refuses to load at all: that is [LogIngestStopped](LogIngestStopped.md#broken-parts).

## First steps

```bash
# what was detached, why, and when (reason: broken-on-start, covered-by-broken, unexpected, ... ; empty = by a user)
kubectl -n schnappy-infra exec schnappy-clickhouse-0 -c clickhouse -- clickhouse-client -q "
  SELECT database, table, reason, count(), formatReadableSize(sum(bytes_on_disk)), max(modification_time)
  FROM system.detached_parts GROUP BY database, table, reason ORDER BY 6 DESC"
# did ClickHouse start lately (a reset of ten, a roll)?
kubectl -n schnappy-infra get pod schnappy-clickhouse-0 -o jsonpath='{.status.containerStatuses[0].lastState}'
ssh ten 'last -x reboot | head -3'
# its own log of the start
kubectl -n schnappy-infra exec schnappy-clickhouse-0 -c clickhouse -- clickhouse-client -q "
  SELECT event_time, substring(message, 1, 200) FROM system.text_log
  WHERE message ILIKE '%broken%' OR message ILIKE '%detach%' ORDER BY event_time DESC LIMIT 10"
```

## Common causes

| Reason | Cause | What to do |
|---|---|---|
| `broken-on-start`, `covered-by-broken`, 0 B or small | a hard reset of ten: parts whose files were not on the disk yet. Inserts into `logs.podlogs` are fsynced (`fsync_after_insert`), merges are not - expect up to ~9 merged parts per reset, their source parts kept and loaded in their place | nothing is lost when the sources loaded; count above a few dozen: check `SHOW CREATE TABLE logs.podlogs` still carries both fsync settings |
| `broken`, `unexpected`, no reset | a part ClickHouse could not read: the disk | `ssh ten 'sudo dmesg -T \| grep -i -E "nvme\|i/o error"'`; smartctl alerts |
| empty | somebody ran `ALTER TABLE ... DETACH` | ask who; `ALTER TABLE ... ATTACH PART '<name>'` puts it back |

The detached parts stay in `detached/` on the volume until somebody removes them; ten still carries those of the resets
before 2026-12-05. Removing them (`ALTER TABLE ... DROP DETACHED PART '<name>' SETTINGS allow_drop_detached = 1`) is a
production write: the operator's OK first, the list read before.

## Verify resolved

The alert clears an hour after the last rise. `system.detached_parts` shows no new rows since the cause was handled.
