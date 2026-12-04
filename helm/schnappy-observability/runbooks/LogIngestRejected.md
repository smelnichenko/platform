# LogIngestRejected

**Severity:** warning · **For:** fires at once, held 15 minutes by the window

## What fired

ClickHouse answered at least one of fluent-bit's inserts into `logs.podlogs` with a 4xx other than 408 or 429, read
from Istio's request metrics on the sender's side, in the last 15 minutes.

## Impact

Those logs are lost. Fluent-bit never retries a 4xx: the chunk is dropped at once, and a chunk is one 5 s flush of
every pod's lines. One refusal is a few seconds of every pod's logs gone; a refusal that holds (403, 404) loses all of
them and [LogIngestStopped](LogIngestStopped.md) follows within 25 minutes.

## First steps

```bash
# which code, and how many (Prometheus)
sum by (response_code) (increase(istio_requests_total{reporter="source", source_workload="schnappy-fluentbit",
  destination_service_name="schnappy-clickhouse", response_code=~"4..", response_code!~"408|429"}[15m]))
# ClickHouse's reason: fluent-bit prints it on the line after the status
kubectl -n schnappy-infra logs ds/schnappy-fluentbit -c fluent-bit --since=30m | grep -A1 'HTTP status=4' | tail -6
# ClickHouse's side
kubectl -n schnappy-infra exec schnappy-clickhouse-0 -c clickhouse -- clickhouse-client -q \
  "SELECT event_time, substring(message, 1, 300) FROM system.text_log WHERE level = 'Error' ORDER BY event_time DESC LIMIT 5"
```

## Common causes

| Symptom | Cause | Fix |
|---|---|---|
| 403, every insert | the password changed under a running fluent-bit (Vault rotated it, the pod kept the old one) | roll fluent-bit so it reads the current secret |
| 404, every insert | `logs.podlogs` or the `logs` database is missing: ClickHouse restored or rebuilt, its init Job not run yet | let the init Job run (or re-run it); the table must exist before inserts |
| 400, now and then | a record ClickHouse cannot parse (duplicate keys, a timestamp it cannot read, a lone surrogate, cut JSON) | ClickHouse's parse error (the line after the status, and `system.text_log`) quotes the row at fault - its `kubernetes` fields name the pod; fix what it writes. One 400 cost one flush |

## Verify resolved

No 4xx in the query above for 15 minutes (408 and 429 are retried and left out), and 2xx answers keep coming
(LogIngestStopped silent).
