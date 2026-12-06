#!/bin/sh
# The runbook's way back for a table ClickHouse refuses at its start (LogIngestStopped.md, Broken parts), drilled on the
# chart's ClickHouse and config: more empty broken parts than the limit (100) and the table does not load; the
# force_restore_data flag and one more start load it, the broken parts moved to detached/, and ClickHouse removes the
# flag. ten's hard reset of 2026-12-03 left 184 such parts (0 B each: the inserts in flight); the flag had never run here.
set -eu
chart=$(sed -n '/^clickhouse:/,/^[a-z]/s/^  image: *//p' helm/schnappy-observability/values.yaml)
[ -n "${CI_STEP_IMAGE_CHECK:-}" ] && [ "$CI_STEP_IMAGE_CHECK" = "$chart" ] \
  || { echo "FAIL the step's image (${CI_STEP_IMAGE_CHECK:-unset}) is not the chart's ClickHouse ($chart)"; exit 1; }
f=helm/schnappy-observability/files
cp "$f/clickhouse-config.xml" /etc/clickhouse-server/config.d/00-config.xml
cp "$f/clickhouse-users.xml" /etc/clickhouse-server/users.d/00-users.xml
CLICKHOUSE_PASSWORD_SHA256=$(printf ci | sha256sum | cut -d' ' -f1)
export CLICKHOUSE_PASSWORD_SHA256
FLAG=/var/lib/clickhouse/flags/force_restore_data
q() { clickhouse-client --user schnappy --password ci -q "$1"; }
start() {
  clickhouse-server --config-file=/etc/clickhouse-server/config.xml > /dev/null 2>&1 &
  server=$!
  end=$(( $(date +%s) + 120 ))
  until q 'select 1' > /dev/null 2>&1; do
    kill -0 "$server" 2> /dev/null || { echo "FAIL ClickHouse did not start"; exit 1; }
    [ "$(date +%s)" -lt "$end" ] || { echo "FAIL ClickHouse not answering after 120 s"; exit 1; }
    sleep 1
  done
}
stop() { kill "$server"; wait "$server" 2> /dev/null || true; }

start
q 'CREATE DATABASE drill'
q 'CREATE TABLE drill.t (a UInt32) ENGINE = MergeTree ORDER BY a'
q 'SYSTEM STOP MERGES drill.t'
n=0
while [ "$n" -lt 105 ]; do n=$((n + 1)); q "INSERT INTO drill.t VALUES ($n)"; done # 105 parts, over the limit of 100
parts=$(q "SELECT count() FROM system.parts WHERE database = 'drill' AND table = 't' AND active")
paths=$(q "SELECT path FROM system.parts WHERE database = 'drill' AND table = 't' AND active")
stop
# every file of every part emptied: the 0 B broken parts a hard reset leaves
for p in $paths; do for file in "$p"*; do : > "$file"; done; done

start
refused=$(q 'SELECT count() FROM drill.t' 2>&1 | grep -c 'TOO_MANY_UNEXPECTED_DATA_PARTS' || true)
stop

touch "$FLAG" # the runbook's step; on ten the pod's delete is the start
start
rows=$(q 'SELECT count() FROM drill.t' 2>&1) || true
detached=$(q "SELECT count() FROM system.detached_parts WHERE database = 'drill' AND table = 't'
              AND startsWith(name, 'broken-on-start')" 2>&1) || true
if [ -e "$FLAG" ]; then flag=left; else flag=removed; fi
stop

[ "$parts" = 105 ] || { echo "FAIL the drill made $parts parts, not 105 - nothing over the limit to refuse"; exit 1; }
[ "$refused" -ge 1 ] || { echo "FAIL a table with 105 empty broken parts loaded without the flag - the limit is not 100"; exit 1; }
[ "$rows" = 0 ] || { echo "FAIL with the flag the table did not load empty: '$(echo "$rows" | head -1 | cut -c1-160)'"; exit 1; }
[ "$detached" = 105 ] || { echo "FAIL $detached broken parts moved to detached/, not 105"; exit 1; }
[ "$flag" = removed ] || { echo "FAIL ClickHouse left $FLAG: every later start would skip the checks too"; exit 1; }
echo "PASS ClickHouse ($chart) refused a table with 105 empty broken parts; force_restore_data and one start loaded it, the 105 parts in detached/, the flag removed"
