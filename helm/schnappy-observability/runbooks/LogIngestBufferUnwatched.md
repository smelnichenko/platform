# LogIngestBufferUnwatched

**Severity:** warning · **For:** 30m

## What fired

fluent-bit has been Ready for 30 minutes (kube-state-metrics) but Prometheus has no
`fluentbit_output_chunk_available_capacity_percent{name="clickhouse"}` series for it - the metric
[LogIngestBufferFilling](LogIngestBufferFilling.md) reads.

## Impact

None by itself: logs still flow (the LogIngest* alerts on Istio's metrics still work). But a filling buffer would go
unseen until it evicts logs.

## First steps

The chain is: fluent-bit's HTTP server (`HTTP_Server On`, port 2020) -> the pod's `prometheus.io/port: "2020"` and
`prometheus.io/path: /api/v2/metrics/prometheus` annotations -> Istio's sidecar merges them into its 15020 -> the
`schnappy-istio-pods` PodMonitor scrapes 15020.

```bash
pod=$(kubectl -n schnappy-infra get pod -l app.kubernetes.io/component=fluentbit -o name | head -1)
# fluent-bit serves it (the output's name is its Alias: clickhouse)
kubectl -n schnappy-infra exec "$pod" -c istio-proxy -- curl -s localhost:2020/api/v2/metrics/prometheus \
  | grep chunk_available_capacity
# the sidecar merges it
kubectl -n schnappy-infra exec "$pod" -c istio-proxy -- curl -s localhost:15020/stats/prometheus \
  | grep chunk_available_capacity
# the injector kept the app's annotations for the merge (ISTIO_PROMETHEUS_ANNOTATIONS on the istio-proxy container)
kubectl -n schnappy-infra get "$pod" -o yaml | grep -A1 ISTIO_PROMETHEUS_ANNOTATIONS
```

## Common causes

| Symptom | Cause | Fix |
|---|---|---|
| nothing on 2020 | `HTTP_Server` or `storage.metrics` gone from the config | `templates/fluentbit-configmap.yaml`; chart-render-checks pins both |
| on 2020, a name other than `clickhouse` | the output's `Alias` changed | the Alias and the alerts' `name=` must match (chart-render-checks) |
| on 2020, not on 15020 | annotations gone, or the pod not injected | the DaemonSet's annotations; the namespace's `istio.io/rev` label |
| on 15020, not in Prometheus | the PodMonitor or its scrape | Prometheus' targets page, `up{job="schnappy-fluentbit"}` |

## Verify resolved

`fluentbit_output_chunk_available_capacity_percent{namespace="schnappy-infra", name="clickhouse"}` returns a series
again.
