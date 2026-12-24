#!/bin/sh
# Renders the PrometheusRule as production sees it (alerts on, masi on with its search, the node exporter on) into a plain rules file
# (`groups:` at the top level) for promtool. The CR's spec is the rules document, two levels in.
set -eu
out=build/rules
mkdir -p "$out"
helm template t helm/schnappy/ --namespace schnappy-production --set site.dnsResolver=10.43.0.10 \
  --set alerts.enabled=true --set masiService.enabled=true --set masiService.search.enabled=true \
  --show-only templates/prometheus-rules.yaml \
  | awk 'found { sub(/^  /, ""); print } /^spec:/ { found = 1 }' > "$out/rendered-rules.yaml"
grep -q '^groups:' "$out/rendered-rules.yaml" || { echo "rendered rules have no groups" >&2; exit 1; }
grep -q 'alert: MasiBudgetDay' "$out/rendered-rules.yaml" || { echo "masi group not rendered" >&2; exit 1; }
# the cluster-wide rules (schnappy-observability), as the infra namespace renders them - ClickHouse and fluent-bit on
# for the log-ingest rules; Vault and the backup store's addresses because ClickHouse's other templates fail without
# them (they change no rule)
helm template t helm/schnappy-observability/ --namespace schnappy-infra \
  --set prometheus.enabled=true --set alertmanager.enabled=true --set nodeExporter.enabled=true --set smartctl.enabled=true \
  --set clickhouse.backup.enabled=true --set clickhouse.backup.endpoint=http://192.168.11.5:9000 \
  --set clickhouse.enabled=true --set fluentbit.enabled=true --set vault.secretsEnabled=true \
  --set 'clickhouse.backup.storeIps={192.168.11.4,192.168.11.5,192.168.11.6}' \
  --show-only templates/prometheus-rules.yaml \
  | awk 'found { sub(/^  /, ""); print } /^spec:/ { found = 1 }' > "$out/rendered-infra-rules.yaml"
grep -q 'alert: KubeJobFailed' "$out/rendered-infra-rules.yaml" || { echo "infra rules not rendered" >&2; exit 1; }
grep -q 'alert: NodeFilesystemCriticallyFull' "$out/rendered-infra-rules.yaml" || { echo "node rules not rendered" >&2; exit 1; }
grep -q 'alert: ClickHouseBackupsUnwatched' "$out/rendered-infra-rules.yaml" || { echo "ClickHouse's backup rules not rendered" >&2; exit 1; }
grep -q 'alert: LogIngestStopped' "$out/rendered-infra-rules.yaml" || { echo "the log ingestion rule not rendered" >&2; exit 1; }
grep -q 'alert: LogIngestRejected' "$out/rendered-infra-rules.yaml" || { echo "the log rejection rule not rendered" >&2; exit 1; }
# the next step runs as the Prometheus image's user (nobody), not as root: it must be able to write here
chmod -R a+rwX "$out"
echo "rendered $(grep -c 'alert:' "$out/rendered-rules.yaml") app and $(grep -c 'alert:' "$out/rendered-infra-rules.yaml") infra alert rules"
