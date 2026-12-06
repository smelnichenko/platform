# LogIngestStopped

**Severity:** critical · **For:** 15m

## What fired

None of fluent-bit's inserts into ClickHouse (`logs.podlogs`) has been answered 2xx for 25 minutes (the 10-minute
rate at 0, held 15 minutes), read from Istio's request metrics on fluent-bit's sidecar. ClickHouse may be up and Ready
(its probe only pings) while it refuses every insert. A partial refusal is
[LogIngestPartlyRefused](LogIngestPartlyRefused.md). No series at all reads as a stop too: fluent-bit not running, or
its sidecar not scraped.

## Impact

No pod log reaches ClickHouse or Grafana. What happens to the refused logs depends on the answer:

- **5xx, 503 UH, a connection error:** fluent-bit keeps the chunk in its disk buffer on ten (`/var/lib/fluent-bit`,
  512M) and retries without limit; at the usual rate that lasts many hours, then the oldest chunks are evicted - lost.
- **4xx (404 a missing table, 403 a wrong password):** fluent-bit drops the chunk at once, never retried - every
  minute of it is lost (a chunk is one 5 s flush of every pod's lines). Act now; LogIngestRejected fired at the first
  ([LogIngestRejected](LogIngestRejected.md)).

A hard reset of ten no longer loses lines ClickHouse had answered: each insert into `logs.podlogs` is fsynced before
ClickHouse answers (`fsync_after_insert`, set in `files/clickhouse-logs-schema.sql`; `SHOW CREATE TABLE logs.podlogs`
shows it). Lines fluent-bit had not sent yet are still lost (its last flush; its buffer is not fsynced), and a chunk
answered just before the reset can be stored twice.

## First steps

```bash
# the answers, as the alert reads them (Prometheus): 4xx / 500 / 503 UH / nothing
sum by (response_code, response_flags) (rate(istio_requests_total{reporter="source",
  source_workload="schnappy-fluentbit", destination_service_name="schnappy-clickhouse"}[10m]))
# ClickHouse's reason: fluent-bit prints it on the line after the status
kubectl -n schnappy-infra logs ds/schnappy-fluentbit -c fluent-bit --since=10m | grep -A1 'HTTP status' | tail -4
# is the table loaded?
kubectl -n schnappy-infra exec schnappy-clickhouse-0 -c clickhouse -- clickhouse-client -q \
  "SELECT count() FROM logs.podlogs WHERE timestamp > now() - INTERVAL 5 MINUTE"
# how full the buffer is
ssh ten 'sudo du -sh /var/lib/fluent-bit'
```

## Common causes

| Answer | Cause | Fix |
|---|---|---|
| 500, `TOO_MANY_UNEXPECTED_DATA_PARTS` | a hard reset of ten left more broken parts than the limit | [Broken parts](#broken-parts) |
| 503 `no healthy upstream` (UH in the metrics) | clickhouse-0 down or restarting | `kubectl -n schnappy-infra describe pod schnappy-clickhouse-0` |
| 404 `Table logs.podlogs does not exist` | the init Job did not run | re-sync schnappy-observability: its PostSync Job applies the schema |
| 403 authentication failed | the password rotated in Vault and one side restarted with the new one | restart the side still holding the old one |
| 500 `NOT_ENOUGH_SPACE` | ten's disk is full | free space; inserts resume by themselves |
| no series | fluent-bit not running, or its sidecar not scraped | FluentbitDown, the PodMonitor's targets |

## Broken parts

ClickHouse logs `Suspiciously many (N parts, 0.00 B in total) broken parts` and refuses `logs.podlogs` at its start.
The limits that apply are `max_suspicious_broken_parts` and its byte guard `max_suspicious_broken_parts_bytes`:
ClickHouse's defaults, 100 parts and 1 GiB (`files/clickhouse-config.xml` sets neither; CI checks it stays so), unless
the table carries its own (`SHOW CREATE TABLE`). The count is the table's, at one start.

With inserts fsynced (above) a hard reset breaks only the merged parts of its last ~35 s: up to about 9 at today's rate
(0.2 inserts/s), and they need not be 0 B. Even with fsync lost it would be about 25. A count above a few dozen: check
`SHOW CREATE TABLE` (the fsync settings) and the insert rate (the 2xx rate in First steps, normally ~0.2/s); with both
right, suspect the disk. Read N and the bytes in the message first: far above what ~35 s writes (about 9 parts, at
most ~120 MB merged) means stop and look before loading. Load the table at once - a production write, the operator's
OK first:

```bash
kubectl -n schnappy-infra exec schnappy-clickhouse-0 -c clickhouse -- touch /var/lib/clickhouse/flags/force_restore_data
kubectl -n schnappy-infra delete pod schnappy-clickhouse-0
```

One start skips the sanity checks for every table, then ClickHouse removes the flag. The broken parts go to
`detached/` and stay there (`ALTER TABLE ... ATTACH PART` puts one back). Platform CI drills this path on the chart's
ClickHouse (`clickhouse-force-restore-drill`) with a test table: 105 empty (0 B) broken parts refused at a start; with
the flag the table loads, its whole parts kept, the broken ones in `detached/`.

## Verify resolved

The count query above returns a non-zero number, the answers are 2xx again, and `du` on the buffer falls back to a few
MB - after a 5xx outage old chunks wait out their retry backoff first, up to ~30 minutes.
