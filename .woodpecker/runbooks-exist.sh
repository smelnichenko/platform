#!/bin/sh
# Every masi, Velero, node (disk), thin pool, backup (Postgres, Scylla, ClickHouse, Kafka), Kafka dead-letter and listener, user-event outbox, Istio, LAN-only and log-ingest alert links a runbook page; the page must exist, or the link lands on the index.
# (Other app alerts are stubs by the policy in helm/schnappy-observability/runbooks/README.md;
# add an alert family here when its pages are written.)
set -eu
missing=0
for name in $(grep -hoE 'runbooks\.pmon\.dev/(Masi|Velero|Node|PostgresBackup|PostgresArchiving|ScyllaBackup|ScyllaManager|ClickHouseBackup|KafkaBackup|KafkaDeadLetters|KafkaListener|UserEventOutbox|Istio|LanOnly|LvmThin|LogIngest)[A-Za-z0-9]*' helm/*/templates/*.yaml | sed 's#.*/##' | sort -u); do
  if [ ! -f "helm/schnappy-observability/runbooks/$name.md" ]; then
    echo "alert $name links a runbook that does not exist: helm/schnappy-observability/runbooks/$name.md" >&2
    missing=$((missing + 1))
  fi
done
[ "$missing" -eq 0 ] || exit 1
echo "every masi, Velero, node, thin pool, backup, Kafka dead-letter and listener, user-event outbox, Istio, LAN-only and log-ingest alert has its runbook"
