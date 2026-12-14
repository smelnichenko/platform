#!/bin/sh
# ClickHouse started on the chart's config and users, in the image the chart runs (the step's image, checked against
# the chart's): a config the server refuses fails here, not at production's next restart - a ttl setting beside a
# system log's own engine stopped the server at its start (26.8, 2026-10-16). Then every system log it keeps has its
# TTL (crash_log aside: a crash's record is kept) - with none they grew without end (52 GB on ten, 2026-10-16). And the
# logs schema reaches the table already on ten, whose inserts from fluent-bit are on the disk when answered, and are
# asynchronous (gathered with others into one part). Its metrics are served where the pod's annotations say, the
# detached parts' count (ClickHouseDetachedParts') among them.
set -eu
chart=$(sed -n '/^clickhouse:/,/^[a-z]/s/^  image: *//p' helm/schnappy-observability/values.yaml)
[ -n "${CI_STEP_IMAGE_CHECK:-}" ] && [ "$CI_STEP_IMAGE_CHECK" = "$chart" ] \
  || { echo "FAIL the step's image (${CI_STEP_IMAGE_CHECK:-unset}) is not the chart's ClickHouse ($chart)"; exit 1; }
f=helm/schnappy-observability/files
cp "$f/clickhouse-config.xml" /etc/clickhouse-server/config.d/00-config.xml
cp "$f/clickhouse-users.xml" /etc/clickhouse-server/users.d/00-users.xml
# the backup config as the chart renders it with backups on (its URL put in, its keys from the environment)
sed 's#__URL__#http://store.invalid:9000/clickhouse-backups/#' "$f/clickhouse-backup.xml" > /etc/clickhouse-server/config.d/50-backup.xml
cp "$f/clickhouse-backup-user.xml" /etc/clickhouse-server/users.d/50-backup-user.xml
cp "$f/clickhouse-grafana-user.xml" /etc/clickhouse-server/users.d/60-grafana-user.xml
CLICKHOUSE_GRAFANA_PASSWORD_SHA256=$(printf ci-grafana | sha256sum | cut -d' ' -f1)
export CLICKHOUSE_GRAFANA_PASSWORD_SHA256
export BACKUP_STORE_ACCESS_KEY=ci-access BACKUP_STORE_SECRET_KEY=ci-secret
CLICKHOUSE_PASSWORD_SHA256=$(printf ci | sha256sum | cut -d' ' -f1)
export CLICKHOUSE_PASSWORD_SHA256
clickhouse su clickhouse:clickhouse clickhouse-server --config-file=/etc/clickhouse-server/config.xml \
  > /dev/null 2>&1 &
server=$!
ch() { clickhouse-client --user schnappy --password ci "$@"; }
q() { ch -q "$1"; }
i=0
until q 'select 1' > /dev/null 2>&1; do
  kill -0 "$server" 2> /dev/null || {
    echo "FAIL ClickHouse refused the chart's config:"
    grep -E '<(Error|Fatal)>' /var/log/clickhouse-server/clickhouse-server.err.log | tail -5
    exit 1
  }
  i=$((i + 1))
  [ "$i" -le 120 ] || { echo "FAIL ClickHouse not answering after 120 s"; exit 1; }
  sleep 1
done
# the server that answered is the chart's release (CI_STEP_IMAGE_CHECK is a copy of the step's image: the step's own
# image: changed alone, it still read as the chart's)
running=$(q 'select version()')
# the broken-parts limits (count 100, bytes 1 GiB) are ClickHouse's defaults for every table: a raise to load a table
# after a crash is a one-off - flags/force_restore_data at a start (LogIngestStopped.md) - never left in the config
# (2026-12-03's was) or in logs.podlogs' own settings (read after the schema runs, below)
limit_changed=$(q "select countIf(changed) from system.merge_tree_settings where name like 'max\\_suspicious\\_broken\\_parts%'" 2>&1) || true
# the collection through its one user, a DESCRIBE with the structure given (no read, no network): backup answers - the
# collection loaded and granted (a missing one is refused like an ungranted one); schnappy, Grafana's Editors' user, refused
d="DESCRIBE TABLE s3(backup_store, filename = 'x', format = 'CSV', structure = 'a String')"
collection=$(clickhouse-client --user backup --password ci -q "$d" 2>&1 | head -1 | cut -f1-2 | tr '\t' ' ')
grants=$(q "$d" 2>&1 | grep -c 'NAMED COLLECTION ON backup_store' || true)
# Grafana's read-only user: logged in and reading, refused a write
gf_read=$(clickhouse-client --user grafana --password ci-grafana -q "select 1" 2>&1)
gf_write=$(clickhouse-client --user grafana --password ci-grafana -q "create table default.t (a Int8) engine = Memory" 2>&1 | grep -c 'Not enough privileges\|readonly' || true)
# the logs schema as the init Job applies it (its TTL put in): on a new server, then again on the table as it stands on
# ten (SETTINGS index_granularity = 8192 alone: the settings reset) - every sync runs it, and CREATE IF NOT EXISTS
# reaches no table already there. Both times logs.podlogs keeps both fsync settings (the schema says why)
schema() { sed 's/__TTL_DAYS__/30/g' helm/schnappy-observability/files/clickhouse-logs-schema.sql | ch --multiquery; }
settings() { q "select extract(create_table_query, 'SETTINGS .*') from system.tables where database = 'logs' and name = 'podlogs'" 2>&1 || true; }
schema_runs=0 new_settings='' ten_settings=''
if schema; then
  schema_runs=1 new_settings=$(settings)
  if q 'ALTER TABLE logs.podlogs RESET SETTING fsync_after_insert, fsync_part_directory' && schema; then
    schema_runs=2 ten_settings=$(settings)
  fi
fi
# one line as fluent-bit sends it - over HTTP, to the URI its output carries, as JSONEachRow: answered only once its part's
# files and directory are synced (FileSync, DirectorySync), counted on the insert and on its flush if inserts turn
# asynchronous (compatibility past 26.2 turns async_insert on: the syncs move to the flush, which the answer waits for)
uri=$(sed -n 's/^ *URI  *//p' helm/schnappy-observability/templates/fluentbit-configmap.yaml)
insert_err=$(printf '{"timestamp":"2026-12-05T20:00:00.123456Z","namespace":"ci","app":"ci","pod":"p","message":"a line"}\n' \
  | wget -qO- --header 'X-ClickHouse-User: schnappy' --header 'X-ClickHouse-Key: ci' --post-file=- \
      "http://localhost:8123${uri}&query_id=ci-podlogs-insert" 2>&1) || insert_err="${insert_err:-wget failed} (URI '$uri')"
# its metrics as Prometheus reads them (config.xml's <prometheus>: the port and path the pod's annotations name, the
# render checks hold the two together): the detached parts' count among them - a heavy metric, absent unless
# asynchronous_metrics_enable_heavy_metrics is on - within 30 s of the start; a few thousand series
mport=$(sed -n '/<prometheus>/,/<\/prometheus>/s#.*<port>\([0-9]*\)</port>.*#\1#p' "$f/clickhouse-config.xml")
mpath=$(sed -n '/<prometheus>/,/<\/prometheus>/s#.*<endpoint>\([^<]*\)</endpoint>.*#\1#p' "$f/clickhouse-config.xml")
i=0 metrics=''
until echo "$metrics" | grep -q '^ClickHouseAsyncMetrics_NumberOfDetachedParts '; do
  i=$((i + 1)); [ "$i" -le 30 ] || break
  sleep 1
  metrics=$(wget -qO- "http://localhost:${mport:-none}${mpath:-/none}" 2>&1) || true
done
series=$(echo "$metrics" | grep -vc '^#' || true)
want=${chart##*:}; want=${want%%@*}; want=${want%%-*}
[ "$running" = "$want" ] || { kill "$server"; echo "FAIL the server started is ClickHouse $running, not the chart's $want"; exit 1; }
q 'SYSTEM FLUSH LOGS'
untimed=$(q "select arrayStringConcat(groupArray(name), ' ') from system.tables where database = 'system'
             and name like '%\\_log' and name != 'crash_log' and engine like '%MergeTree%'
             and position(create_table_query, ' TTL ') = 0")
logs=$(q "select count() from system.tables where database = 'system' and name like '%\\_log'")
syncs=$(q "select sum(ProfileEvents['FileSync']), sum(ProfileEvents['DirectorySync']) from system.query_log
           where type = 'QueryFinish' and (query_id = 'ci-podlogs-insert' or query_id in
             (select flush_query_id from system.asynchronous_insert_log where query_id = 'ci-podlogs-insert'))" 2>&1) || true
nowait=$(q "select countIf(Settings['wait_for_async_insert'] = '0') from system.query_log
            where query_id = 'ci-podlogs-insert' and type = 'QueryFinish'" 2>&1) || true
# the insert went asynchronous (async_insert=1 in the URI: compatibility 25.8 turns it off for every other insert) and
# its flush wrote it
async=$(q "select countIf(status = 'Ok') from system.asynchronous_insert_log where query_id = 'ci-podlogs-insert'" 2>&1) || true
# the files of the part that insert made (the table's one part): every one synced
part=$(q "select path from system.parts where database = 'logs' and table = 'podlogs' and active" 2>&1) || true
files=$(find "$part" -type f 2> /dev/null | wc -l)
kill "$server"
[ -z "$untimed" ] || { echo "FAIL system logs kept for ever: $untimed"; exit 1; }
[ "$logs" -ge 10 ] || { echo "FAIL only $logs system logs made - the check saw too little"; exit 1; }
[ "$collection" = "a String" ] || { echo "FAIL the named collection backup_store not loaded or not granted to backup - got '$collection'"; exit 1; }
[ "$grants" = 1 ] || { echo "FAIL schnappy (Grafana's Editors' user) not refused the named collection backup_store"; exit 1; }
[ "$gf_read" = 1 ] && [ "$gf_write" -ge 1 ] || { echo "FAIL Grafana's ClickHouse user: read '$gf_read', write refused $gf_write"; exit 1; }
[ "$schema_runs" = 2 ] || { echo "FAIL the logs schema did not apply ($schema_runs of 2: a new server, then the table as on ten - its fsync settings reset)"; exit 1; }
for s in fsync_after_insert fsync_part_directory; do
  case "$new_settings" in *"$s = 1"*) ;; *) echo "FAIL a new logs.podlogs without $s = 1 - its settings: '$new_settings'"; exit 1 ;; esac
  case "$ten_settings" in *"$s = 1"*) ;; *) echo "FAIL logs.podlogs as on ten without $s = 1 after the schema - its settings: '$ten_settings'"; exit 1 ;; esac
done
echo "$metrics" | grep -q '^ClickHouseAsyncMetrics_NumberOfDetachedParts ' \
  || { echo "FAIL no ClickHouseAsyncMetrics_NumberOfDetachedParts on :${mport:-?}${mpath:-?} after 30 s (heavy metrics off?) - $series series"; exit 1; }
[ "$series" -le 6000 ] || { echo "FAIL $series series on ClickHouse's metrics - more than the few thousand expected"; exit 1; }
[ "$async" = 1 ] || { echo "FAIL fluent-bit's insert was not asynchronous (async_insert=1 in its URI) - asynchronous_insert_log: '$async'"; exit 1; }
[ "$nowait" = 0 ] || { echo "FAIL fluent-bit's insert is answered before its asynchronous flush (wait_for_async_insert = 0): '$nowait'"; exit 1; }
set -- $syncs
[ "$files" -ge 1 ] && [ "${1:-0}" -ge "$files" ] && [ "${2:-0}" -ge 1 ] \
  || { echo "FAIL fluent-bit's insert into logs.podlogs synced ${1:-no} files of its part's $files and ${2:-no} directories - it must sync every file and the directory ${insert_err:+(the insert: $insert_err)}"; exit 1; }
[ "$limit_changed" = 0 ] || { echo "FAIL max_suspicious_broken_parts(_bytes) set in the config, even to the default - a one-off raise left in? (LogIngestStopped.md: force_restore_data instead) - $limit_changed set"; exit 1; }
case "$new_settings$ten_settings" in *max_suspicious_broken_parts*) echo "FAIL logs.podlogs carries its own max_suspicious_broken_parts - a one-off raise left in the schema: '$ten_settings'"; exit 1 ;; esac
echo "PASS ClickHouse $running ($chart) started on the chart's config and its backup config (backup_store loaded, granted to backup alone); its $logs system logs each with a TTL (crash_log aside); the logs schema applied on a new server and on the table as on ten, fluent-bit's insert asynchronous and synced $1 files of its part's $files and $2 directories; the broken-parts limit the default; $series metric series, the detached parts' count among them"
