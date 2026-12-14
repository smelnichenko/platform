# ClickHouseMetricsMissing

**Severity:** warning · **For:** 30m

## What fired

ClickHouse has been Ready for 30 minutes (kube-state-metrics) but Prometheus has no
`ClickHouseAsyncMetrics_NumberOfDetachedParts` series for it - the metric
[ClickHouseDetachedParts](ClickHouseDetachedParts.md) reads.

## Impact

None by itself: ClickHouse serves queries and takes inserts. But parts detached by a reset of ten would go unseen.

## First steps

The chain is: ClickHouse's `<prometheus>` block (`files/clickhouse-config.xml`: `/metrics` on 9363, heavy
asynchronous metrics on) -> the pod's `prometheus.io/port: "9363"` and `prometheus.io/path: /metrics` annotations ->
Istio's sidecar merges them into its 15020 -> the `schnappy-istio-pods` PodMonitor scrapes 15020.

```bash
# ClickHouse serves it (heavy metrics come up within seconds of a start, then every 120 s)
kubectl -n schnappy-infra exec schnappy-clickhouse-0 -c istio-proxy -- curl -s localhost:9363/metrics \
  | grep NumberOfDetachedParts
# the sidecar merges it
kubectl -n schnappy-infra exec schnappy-clickhouse-0 -c istio-proxy -- curl -s localhost:15020/stats/prometheus \
  | grep NumberOfDetachedParts
# the server's setting
kubectl -n schnappy-infra exec schnappy-clickhouse-0 -c clickhouse -- clickhouse-client -q \
  "SELECT name, value FROM system.server_settings WHERE name = 'asynchronous_metrics_enable_heavy_metrics'"
```

## Common causes

| Symptom | Cause | Fix |
|---|---|---|
| nothing on 9363 | the `<prometheus>` block gone from the config | `files/clickhouse-config.xml` (CI's clickhouse-config-start reads the metric) |
| on 9363 without `NumberOfDetachedParts` | heavy metrics off | `asynchronous_metrics_enable_heavy_metrics` back to 1 |
| on 9363, not on 15020 | annotations gone, or the pod not injected | the StatefulSet's annotations (chart-render-checks pins them to the config) |
| on 15020, not in Prometheus | the PodMonitor or its scrape | Prometheus' targets page, `up{job="schnappy-clickhouse"}` |

## Verify resolved

`ClickHouseAsyncMetrics_NumberOfDetachedParts{namespace="schnappy-infra"}` returns a series again.
