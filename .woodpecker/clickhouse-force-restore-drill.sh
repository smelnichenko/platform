#!/bin/sh
# The runbook's way back for a table ClickHouse refuses at its start (LogIngestStopped.md, Broken parts), drilled on the
# chart's ClickHouse and config, on a test MergeTree table: more empty broken parts than the limit (100) and the table
# does not load; the force_restore_data flag and one more start load it - its whole parts kept, the broken ones moved to
# detached/ - and ClickHouse removes the flag. Covers 0 B broken parts only (the byte guard never reached). ten's hard reset of 2026-12-03 left 184 such parts (0 B each: the inserts in flight); the flag had never run here.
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
ERR=/var/log/clickhouse-server/clickhouse-server.err.log
q() { clickhouse-client --user schnappy --password ci -q "$1"; }
fail() { echo "FAIL $*"; grep -E '<(Error|Fatal)>' "$ERR" 2> /dev/null | tail -3; exit 1; }
# start [refused]: up and answering - or, with "refused", the server may also die of the refusal (a release that stops
# on a table it will not load instead of loading the rest): either way the drill reads the refusal, below
start() {
  clickhouse-server --config-file=/etc/clickhouse-server/config.xml > /dev/null 2>&1 &
  server=$!
  end=$(( $(date +%s) + 120 ))
  until q 'select 1' > /dev/null 2>&1; do
    if ! kill -0 "$server" 2> /dev/null; then
      [ "${1:-}" = refused ] && { died=1; return 0; }
      fail "ClickHouse did not start"
    fi
    [ "$(date +%s)" -lt "$end" ] || fail "ClickHouse not answering after 120 s"
    sleep 1
  done
}
stop() { kill "$server" 2> /dev/null || true; wait "$server" 2> /dev/null || true; }

start
q 'CREATE DATABASE drill' && q 'CREATE TABLE drill.t (a UInt32) ENGINE = MergeTree ORDER BY a' \
  && q 'SYSTEM STOP MERGES drill.t' || fail "the drill's table not made"
n=0
while [ "$n" -lt 108 ]; do n=$((n + 1)); q "INSERT INTO drill.t VALUES ($n)" || fail "insert $n"; done
parts=$(q "SELECT count() FROM system.parts WHERE database = 'drill' AND table = 't' AND active") || fail "parts not read"
# 105 broken (over the limit of 100), 3 kept whole: the flag must move the broken ones alone, never the table
broken=$(q "SELECT path FROM system.parts WHERE database = 'drill' AND table = 't' AND active ORDER BY name LIMIT 105") \
  || fail "paths not read"
stop
# every file of each emptied: the 0 B broken parts a hard reset leaves
for p in $broken; do find "$p" -type f -exec sh -c ': > "$1"' _ {} \; ; done

died=0
start refused
if [ "$died" = 1 ]; then
  refused=$(grep -c 'TOO_MANY_UNEXPECTED_DATA_PARTS' "$ERR" 2> /dev/null || true)
else
  refused=$(q 'SELECT count() FROM drill.t' 2>&1 | grep -c 'TOO_MANY_UNEXPECTED_DATA_PARTS' || true)
  stop
fi

touch "$FLAG" # the runbook's step; on ten the pod's delete is the start
start
rows=$(q 'SELECT count() FROM drill.t' 2>&1) || true
detached=$(q "SELECT count() FROM system.detached_parts WHERE database = 'drill' AND table = 't'
              AND startsWith(name, 'broken-on-start')" 2>&1) || true
if [ -e "$FLAG" ]; then flag=left; else flag=removed; fi
stop

[ "$parts" = 108 ] || fail "the drill made $parts parts, not 108 - nothing over the limit to refuse"
[ "$refused" -ge 1 ] || fail "a table with 105 empty broken parts loaded without the flag - the limit is not 100"
[ "$rows" = 3 ] || fail "with the flag the table's 3 whole parts are not all there: '$(echo "$rows" | head -1 | cut -c1-160)'"
[ "$detached" = 105 ] || fail "$detached broken parts moved to detached/, not 105"
[ "$flag" = removed ] || fail "ClickHouse left $FLAG: every later start would skip the checks too"
echo "PASS ClickHouse ($chart) refused a table with 105 empty broken parts$([ "$died" = 1 ] && echo ' (it stopped)'); force_restore_data and one start loaded it - its 3 whole parts kept, the 105 broken in detached/, the flag removed"
