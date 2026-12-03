# LogIngestStopped

**Severity:** critical · **For:** 15m

## What fired

None of fluent-bit's inserts into ClickHouse (`logs.podlogs`) has been answered 2xx for 25 minutes (the 10-minute
rate at 0, held 15 minutes), read from Istio's request metrics on the sender's side. ClickHouse may be up and Ready
(its probe only pings) while it refuses every insert. A partial refusal - some inserts still answered 2xx - does not
fire it.

## Impact

No pod log reaches ClickHouse or Grafana. fluent-bit keeps what it read in its disk buffer on ten
(`/var/lib/fluent-bit`, 512M) and retries without limit; at the usual rate that lasts many hours, then it evicts the
oldest chunks - those logs are lost. Lines ClickHouse had already answered before a crash may be lost too (see below).

## First steps

```bash
# what ClickHouse answers fluent-bit
kubectl -n schnappy-infra logs ds/schnappy-fluentbit -c fluent-bit --since=10m | grep -E 'error|HTTP status' | tail -5
# is the table loaded?
kubectl -n schnappy-infra exec schnappy-clickhouse-0 -c clickhouse -- clickhouse-client -q \
  "SELECT count() FROM logs.podlogs WHERE timestamp > now() - INTERVAL 5 MINUTE"
# how full the buffer is
ssh ten 'sudo du -sh /var/lib/fluent-bit'
```

## Common causes

| Symptom | Cause | Fix |
|---|---|---|
| `TOO_MANY_UNEXPECTED_DATA_PARTS`, "Suspiciously many (N parts, 0.00 B in total) broken parts" | a hard reset of ten left the parts committed just before it as 0-byte broken parts; past the table's `max_suspicious_broken_parts` it is refused | a table's own `max_suspicious_broken_parts` (in clickhouse-logs-schema.sql) beats the server's `<merge_tree>` value: raise the one that applies, through git. At once: create `/var/lib/clickhouse/flags/force_restore_data` in clickhouse-0 and restart it - one start skips the checks for every table, ClickHouse then removes the flag. The broken parts go to `detached/` and stay there |
| HTTP 503 UH, no ClickHouse pod | clickhouse-0 down or restarting | `kubectl -n schnappy-infra describe pod schnappy-clickhouse-0` |
| `Table logs.podlogs does not exist` | the init Job did not run | re-sync schnappy-observability; its PostSync Job applies the schema |
| `NOT_ENOUGH_SPACE` / disk full | ten's disk | free space, then inserts resume by themselves |

## Verify resolved

The count query above returns a non-zero number, and `du` on the buffer falls back to a few MB.
