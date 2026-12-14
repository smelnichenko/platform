#!/bin/sh
# Every masi, Velero, node (disk), thin pool, backup (Postgres, Scylla, ClickHouse, Kafka), ClickHouse, Kafka dead-letter and listener, user-event outbox, Istio, LAN-only and log-ingest alert links a runbook page; the page must exist, or the link lands on the index.
# (Other app alerts are stubs by the policy in helm/schnappy-observability/runbooks/README.md;
# add an alert family here when its pages are written.)
set -eu
missing=0
for name in $(grep -hoE 'runbooks\.pmon\.dev/(Masi|Velero|Node|PostgresBackup|PostgresArchiving|ScyllaBackup|ScyllaManager|ClickHouse|KafkaBackup|KafkaDeadLetters|KafkaListener|UserEventOutbox|Istio|LanOnly|LvmThin|LogIngest)[A-Za-z0-9]*' helm/*/templates/*.yaml | sed 's#.*/##' | sort -u); do
  if [ ! -f "helm/schnappy-observability/runbooks/$name.md" ]; then
    echo "alert $name links a runbook that does not exist: helm/schnappy-observability/runbooks/$name.md" >&2
    missing=$((missing + 1))
  fi
done
[ "$missing" -eq 0 ] || exit 1
echo "every masi, Velero, node, thin pool, backup, ClickHouse, Kafka dead-letter and listener, user-event outbox, Istio, LAN-only and log-ingest alert has its runbook"

# the content ConfigMap as rendered: applied server-side (its size is past what a client-side apply's annotation holds),
# and inside a ConfigMap's 1 MiB with room to grow
helm template t helm/schnappy-observability/ --set runbooks.enabled=true --show-only templates/runbooks-configmap.yaml > /tmp/runbooks-cm.yaml \
  || { echo "runbooks ConfigMap did not render" >&2; exit 1; }
python3 - /tmp/runbooks-cm.yaml <<'PY_RUNBOOKS_CM' || exit 1
import json, sys, yaml
(cm,) = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d["metadata"]["name"].endswith("-runbooks-content")]
size = len(json.dumps(cm))
ssa = (cm["metadata"].get("annotations") or {}).get("argocd.argoproj.io/sync-options", "")
bad = [m for m, ok in (("not applied server-side (argocd.argoproj.io/sync-options: ServerSideApply=true)", "ServerSideApply=true" in ssa),
                       (f"{size} bytes - past 900000 of a ConfigMap's 1 MiB", size <= 900000)) if not ok]
for m in bad:
    print(f"runbooks content ConfigMap: {m}", file=sys.stderr)
if not bad:
    print(f"runbooks content ConfigMap: {size} bytes, server-side")
sys.exit(1 if bad else 0)
PY_RUNBOOKS_CM
