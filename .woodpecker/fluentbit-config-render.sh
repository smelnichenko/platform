#!/bin/sh
# fluent-bit's config as production renders it (infra's values: ClickHouse on, the positions and buffer on the node's
# disk, retryLimit no_limits, bufferLimit 512M, readFromHead; release schnappy in schnappy-infra - the names its
# Exclude_Path is built from), out of its ConfigMap into the workspace for fluentbit-config-run.sh, which runs it in the
# chart's fluent-bit (the -debug image: it has a shell)
set -eu
out=.ci-out/fluentbit
mkdir -p "$out"
helm template schnappy helm/schnappy-observability --namespace schnappy-infra \
  --set fluentbit.enabled=true --set clickhouse.enabled=true --set clickhouse.password=x \
  --set fluentbit.stateHostPath=/var/lib/fluent-bit --set fluentbit.retryLimit=no_limits --set fluentbit.bufferLimit=512M \
  --set fluentbit.readFromHead=true \
  --show-only templates/fluentbit-configmap.yaml > "$out/configmap.yaml"
# each key's block scalar, its four spaces of indentation off: from the line after "  <key>: |" to the next key
for key in fluent-bit.conf parsers.conf extract_level.lua; do
  awk -v k="  $key: |" '$0 == k {s=1; next} s && /^  [A-Za-z_.-]+: \|$/ {exit} s {sub(/^    /, ""); print}' \
    "$out/configmap.yaml" > "$out/$key"
  [ -s "$out/$key" ] || { echo "FAIL $key not rendered"; cat "$out/configmap.yaml"; exit 1; }
done
grep -q '^\[SERVICE\]' "$out/fluent-bit.conf" || { echo "FAIL fluent-bit.conf has no [SERVICE]"; exit 1; }
grep -q '^function extract_level' "$out/extract_level.lua" || { echo "FAIL extract_level.lua not rendered whole"; exit 1; }
# the next step runs as the fluent-bit image's user, or as any: it must be able to read here
chmod -R a+rwX "$out"
echo "PASS fluent-bit's config rendered ($(wc -l < "$out/fluent-bit.conf") lines, parsers, the level script)"
