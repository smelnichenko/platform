#!/bin/sh
# ClickHouse started on the chart's config and users, in the image the chart runs (the step's image, checked against
# the chart's): a config the server refuses fails here, not at production's next restart - a ttl setting beside a
# system log's own engine stopped the server at its start (26.8, 2026-10-16). Then every system log it keeps has its
# TTL (crash_log aside: a crash's record is kept) - with none they grew without end (52 GB on ten, 2026-10-16).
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
q() { clickhouse-client --user schnappy --password ci -q "$1"; }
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
# the collection through its one user, a DESCRIBE with the structure given (no read, no network): backup answers - the
# collection loaded and granted (a missing one is refused like an ungranted one); schnappy, Grafana's Editors' user, refused
d="DESCRIBE TABLE s3(backup_store, filename = 'x', format = 'CSV', structure = 'a String')"
collection=$(clickhouse-client --user backup --password ci -q "$d" 2>&1 | head -1 | cut -f1-2 | tr '\t' ' ')
grants=$(q "$d" 2>&1 | grep -c 'NAMED COLLECTION ON backup_store' || true)
# Grafana's read-only user: logged in and reading, refused a write
gf_read=$(clickhouse-client --user grafana --password ci-grafana -q "select 1" 2>&1)
gf_write=$(clickhouse-client --user grafana --password ci-grafana -q "create table default.t (a Int8) engine = Memory" 2>&1 | grep -c 'Not enough privileges\|readonly' || true)
# the logs schema as the init Job applies it (its TTL put in), twice - every sync runs it again; then logs.podlogs keeps
# both fsync settings, and an insert fsyncs its part's files and directory (its own FileSync and DirectorySync counts):
# a hard reset of ten loses no line ClickHouse has answered (the schema says why)
schema() { sed 's/__TTL_DAYS__/30/g' helm/schnappy-observability/files/clickhouse-logs-schema.sql \
  | clickhouse-client --user schnappy --password ci --multiquery; }
schema_runs=0
if schema && schema; then schema_runs=2; fi
fsync_settings=$(q "select extract(create_table_query, 'SETTINGS .*') from system.tables where database = 'logs' and name = 'podlogs'" 2>&1)
insert_err=$(clickhouse-client --user schnappy --password ci --query_id ci-podlogs-insert \
  -q "insert into logs.podlogs (timestamp, namespace, app, message) values (now64(3), 'ci', 'ci', 'a line')" 2>&1) || true
want=${chart##*:}; want=${want%%@*}; want=${want%%-*}
[ "$running" = "$want" ] || { kill "$server"; echo "FAIL the server started is ClickHouse $running, not the chart's $want"; exit 1; }
q 'SYSTEM FLUSH LOGS'
untimed=$(q "select arrayStringConcat(groupArray(name), ' ') from system.tables where database = 'system'
             and name like '%\\_log' and name != 'crash_log' and engine like '%MergeTree%'
             and position(create_table_query, ' TTL ') = 0")
logs=$(q "select count() from system.tables where database = 'system' and name like '%\\_log'")
syncs=$(q "select ProfileEvents['FileSync'], ProfileEvents['DirectorySync'] from system.query_log
           where query_id = 'ci-podlogs-insert' and type = 'QueryFinish'" | tr '\t' ' ')
kill "$server"
[ -z "$untimed" ] || { echo "FAIL system logs kept for ever: $untimed"; exit 1; }
[ "$logs" -ge 10 ] || { echo "FAIL only $logs system logs made - the check saw too little"; exit 1; }
[ "$collection" = "a String" ] || { echo "FAIL the named collection backup_store not loaded or not granted to backup - got '$collection'"; exit 1; }
[ "$grants" = 1 ] || { echo "FAIL schnappy (Grafana's Editors' user) not refused the named collection backup_store"; exit 1; }
[ "$gf_read" = 1 ] && [ "$gf_write" -ge 1 ] || { echo "FAIL Grafana's ClickHouse user: read '$gf_read', write refused $gf_write"; exit 1; }
[ "$schema_runs" = 2 ] || { echo "FAIL the logs schema did not apply twice in a row (the init Job runs it at every sync)"; exit 1; }
for s in fsync_after_insert fsync_part_directory; do
  case "$fsync_settings" in *"$s = 1"*) ;; *) echo "FAIL logs.podlogs without $s = 1 - its settings: '$fsync_settings'"; exit 1 ;; esac
done
set -- $syncs
[ "${1:-0}" -ge 1 ] && [ "${2:-0}" -ge 1 ] \
  || { echo "FAIL an insert into logs.podlogs fsynced ${1:-no} files and ${2:-no} directories - it must sync both ${insert_err:+(the insert: $insert_err)}"; exit 1; }
echo "PASS ClickHouse $running ($chart) started on the chart's config and its backup config (backup_store loaded, granted to backup alone); its $logs system logs each with a TTL (crash_log aside); the logs schema applied twice, an insert into logs.podlogs fsynced $1 files and $2 directories"
