# LogIngestBufferFilling

**Severity:** warning · **For:** 10m

## What fired

Less than half of fluent-bit's disk buffer for ClickHouse has been free for 10 minutes: more pod logs come in than
reach `logs.podlogs`. Read from fluent-bit's own metric `fluentbit_output_chunk_available_capacity_percent`
(`name="clickhouse"`, the output's Alias) - the share of `fluentbit.bufferLimit` (production: 512M, on ten under
`/var/lib/fluent-bit`) still free - which Istio's sidecar serves on 15020 from the pod's `prometheus.io` annotations.

## Impact

Nothing is lost yet. Once the buffer is full, fluent-bit evicts the oldest chunks to take new ones: every pod's logs of
that time are gone. On 2026-12-03 ClickHouse refused inserts and the 512M filled in about 80 minutes - an hour of logs
(14:24-15:34 UTC) lost, before any metric of it was scraped. At that rate the alert leaves about 40 minutes.

## First steps

```bash
# how full, and whether it still falls (Prometheus)
fluentbit_output_chunk_available_capacity_percent{namespace="schnappy-infra", name="clickhouse"}
# chunks waiting: up (in memory) and down (on disk only); retries and anything already dropped
fluentbit_storage_fs_chunks_up{namespace="schnappy-infra"}
fluentbit_storage_fs_chunks_down{namespace="schnappy-infra"}
increase(fluentbit_output_retries_total{namespace="schnappy-infra", name="clickhouse"}[10m])
increase(fluentbit_output_dropped_records_total{namespace="schnappy-infra", name="clickhouse"}[1h])
# ClickHouse's answers to the inserts (the LogIngest* alerts read the same)
sum by (response_code, response_flags) (rate(istio_requests_total{reporter="source",
  source_workload="schnappy-fluentbit", destination_service_name="schnappy-clickhouse"}[10m]))
# fluent-bit's own account: the HTTP status and ClickHouse's reason on the line after it
kubectl -n schnappy-infra logs ds/schnappy-fluentbit -c fluent-bit --since=15m | grep -A1 'HTTP status' | tail -4
# the buffer on the node
ssh ten 'sudo du -sh /var/lib/fluent-bit'
```

## Common causes

| Symptom | Cause | Fix |
|---|---|---|
| inserts answered 5xx or 503 UH | ClickHouse refuses or is down | [LogIngestStopped](LogIngestStopped.md) / [LogIngestPartlyRefused](LogIngestPartlyRefused.md) |
| inserts 2xx, the share still falling | more logs than one insert per flush carries (a pod logging in a loop) | find the pod: `SELECT pod, count() FROM logs.podlogs WHERE timestamp > now() - INTERVAL 15 MINUTE GROUP BY pod ORDER BY 2 DESC LIMIT 5`; fix it at its source |
| inserts 2xx again, the share low but steady | the recovery: chunks that failed wait out their retry | none - see below |

**After ClickHouse is back** the buffer does not empty at once. fluent-bit retries a failed chunk after a random wait
that doubles with each try, up to `scheduler.cap` - 2000 s by default, the config does not set it. New lines go out at
the next flush, but chunks that failed during the outage each wait for their own next try: the share climbs back over
up to ~35 minutes. Do not restart fluent-bit to hurry it: its buffer is on ten's disk and a new pod starts with the same
chunks (and the DaemonSet never runs two pods on that buffer at once - `maxSurge: 0`).

## Verify resolved

The share is back above half (normally near 100: a chunk is sent within a 5 s flush) and `du` on the buffer falls to a
few MB.
