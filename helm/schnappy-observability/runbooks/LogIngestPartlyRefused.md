# LogIngestPartlyRefused

**Severity:** warning · **For:** 30m

## What fired

For 30 minutes more than half of fluent-bit's inserts into ClickHouse (`logs.podlogs`) were refused while some were
still answered 2xx, read from Istio's request metrics on the sender's side. A full stop is
[LogIngestStopped](LogIngestStopped.md).

## Impact

The refused chunks stay in fluent-bit's disk buffer on ten (`/var/lib/fluent-bit`, 512M) and are retried; while more
come in than land, the buffer grows, and once full it evicts the oldest chunks - those logs are lost.

## First steps

```bash
# what ClickHouse answers the refused inserts
kubectl -n schnappy-infra logs ds/schnappy-fluentbit -c fluent-bit --since=10m | grep -E 'error|HTTP status' | tail -5
# ClickHouse's own reason
kubectl -n schnappy-infra exec schnappy-clickhouse-0 -c clickhouse -- clickhouse-client -q \
  "SELECT event_time, substring(message, 1, 200) FROM system.text_log WHERE level = 'Error' ORDER BY event_time DESC LIMIT 5"
# how full the buffer is
ssh ten 'sudo du -sh /var/lib/fluent-bit'
```

## Common causes

| Symptom | Cause | Fix |
|---|---|---|
| `TOO_MANY_PARTS` | more parts in a partition than merges keep up with (one part an insert) | wait for merges; if it holds, find what inserts so often |
| `MEMORY_LIMIT_EXCEEDED` | ClickHouse at its memory limit | see what runs in `system.processes`; the pod's limit |
| refusals after an outage, falling | the backlog drains | none - watch the share fall |

## Verify resolved

The share of refused inserts falls under half, and `du` on the buffer shrinks to a few MB.
