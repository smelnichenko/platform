#!/bin/sh
# fluent-bit's config as production renders it (fluentbit-config-render.sh), run by the chart's fluent-bit (the step's
# image is its -debug build, checked against values.yaml: the plain one has no shell) over container log files named as
# the kubelet names them, against a stub of ClickHouse's HTTP interface. What only the running binary shows:
# - Exclude_Path leaves out ClickHouse's and fluent-bit's own pods' files - main containers and sidecars, ClickHouse's
#   stack trace one record a frame among them (2026-12-03 their flood evicted every pod's logs from the buffer) - and
#   nothing else: ClickHouse's Jobs, another namespace's clickhouse-0, an app ship. With the API unreachable, as after a
#   reboot (the kubernetes filter gets no metadata), which is why it is by path
# - one insert carries several files' lines (the re-tag to kube.podlogs: one insert per flush, not one per file)
# - the insert's URI asks ClickHouse for an asynchronous insert answered only after its flush
# - its metrics on HTTP_Port: the buffer's capacity under the output's Alias (LogIngestBufferFilling's series) and the
#   storage metrics
# The config's own paths are rebased under a scratch directory - the step runs as no root, and /var/log is root's - by
# prefix only, every rebased line counted: the files keep the kubelet's names and the patterns are the rendered ones.
set -eu
chart=$(sed -n '/^fluentbit:/,/^[a-z]/s/^  image: *//p' helm/schnappy-observability/values.yaml)
[ -n "${CI_STEP_IMAGE_CHECK:-}" ] && [ "$CI_STEP_IMAGE_CHECK" = "$chart-debug" ] \
  || { echo "FAIL the step's image (${CI_STEP_IMAGE_CHECK:-unset}) is not the chart's fluent-bit's debug build ($chart-debug)"; exit 1; }
want=${chart##*:}
running=$(/fluent-bit/bin/fluent-bit --version | head -1)
[ "$running" = "Fluent Bit v$want" ] || { echo "FAIL the fluent-bit running ($running) is not the chart's ($want)"; exit 1; }
src=$PWD/.ci-out/fluentbit
[ -s "$src/fluent-bit.conf" ] || { echo "FAIL the rendered config is missing (fluentbit-config-render.sh)"; exit 1; }
w=$(mktemp -d)
mkdir -p "$w/var/log/containers" "$w/var/log/pods" "$w/db" "$w/etc" "$w/sa"
cp "$src/parsers.conf" "$src/extract_level.lua" "$w/etc/"
printf 'ci-token' > "$w/sa/token"
cp /etc/ssl/certs/ca-certificates.crt "$w/sa/ca.crt"  # a CA file that loads: the API's TLS is set up, then refused
# the API at a closed port (refused at once, as an unreachable API server after a reboot), ClickHouse at the stub. tail
# tags a line kube.<its file's path, dots for slashes>: the filters' Match follows the files' rebased path
tagw=$(echo "${w#/}" | tr / .)
sed -e "s#/var/log/containers/#$w/var/log/containers/#g" -e "s#/fluent-bit/db/#$w/db/#g" -e "s#/fluent-bit/etc/#$w/etc/#g" \
    -e "s#/var/run/secrets/kubernetes.io/serviceaccount/#$w/sa/#g" \
    -e "s#^\( *Match  *\)kube\.var\.log\.containers\.#\1kube.$tagw.var.log.containers.#" \
    -e "s#^\( *Kube_URL  *\).*#\1https://127.0.0.1:1#" -e "s#^\( *Host  *\).*#\1127.0.0.1#" \
    "$src/fluent-bit.conf" > "$w/fluent-bit.conf"
# what moved: the input's Path and Exclude_Path, the DB, storage.path, Parsers_File, the Lua script, the API's address
# and its two files, the output's Host, the seven filters' Match - seventeen lines. A new path in the config fails here
# until it is rebased too
moved=$(diff "$src/fluent-bit.conf" "$w/fluent-bit.conf" | grep -c '^>' || true)
[ "$moved" = 17 ] || { echo "FAIL $moved lines rebased, not 17:"; diff "$src/fluent-bit.conf" "$w/fluent-bit.conf" || true; exit 1; }
grep -n '/var/log\|/fluent-bit/\|serviceaccount' "$w/fluent-bit.conf" | grep -v "$w" | grep -v '^[0-9]*: *#' \
  && { echo "FAIL a path left unrebased (above)"; exit 1; }

# container log files as the kubelet names them, <pod>_<namespace>_<container>-<container id>.log - links into
# /var/log/pods as on a node - in CRI's format; every line carries its file's key
id=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
logfile() {  # logfile <key> <pod_namespace_container>: the file, its lines from stdin
  mkdir -p "$w/var/log/pods/$1"
  sed "s/^/2026-12-14T10:00:00.000000000Z stderr F /; s/\$/ [$1]/" > "$w/var/log/pods/$1/0.log"
  ln -s "$w/var/log/pods/$1/0.log" "$w/var/log/containers/$2-$id.log"
}
# left out: ClickHouse's server refusing an insert, its stack trace a record a frame; its sidecar; fluent-bit's retries
# and its sidecar
logfile ch-server schnappy-clickhouse-0_schnappy-infra_clickhouse <<'EOF'
2026.12.03 14:30:00.000000 [ 712 ] {ci} <Error> DynamicQueryHandler: Code: 252. DB::Exception: Too many parts (3000). (TOO_MANY_PARTS), Stack trace (when copying this message, always include the lines below):
0. DB::Exception::Exception(DB::Exception::MessageMasked&&, int, bool) @ 0x000000000d2c5a3b
1. DB::MergeTreeData::delayInsertOrThrowIfNeeded(Poco::Event*, std::shared_ptr<DB::Context const> const&, bool) const @ 0x0000000012a3b0c1
2. DB::MergeTreeSink::consume(DB::Chunk&) @ 0x0000000012c4d2e3
EOF
printf '[2026-12-03T14:30:00.000Z] "POST /?database=logs HTTP/1.1" 500 - via_upstream\n' \
  | logfile ch-sidecar schnappy-clickhouse-0_schnappy-infra_istio-proxy
printf '[ warn] [engine] failed to flush chunk 1-1.flb, retry in 9 seconds: task_id=0, input=tail.0 > output=clickhouse\n' \
  | logfile fb-self schnappy-fluentbit-kqx4n_schnappy-infra_fluent-bit
printf '[2026-12-03T14:30:00.000Z] "POST /?database=logs HTTP/1.1" 500 - via_upstream\n' \
  | logfile fb-sidecar schnappy-fluentbit-kqx4n_schnappy-infra_istio-proxy
# shipped: ClickHouse's backup Job and its init Job (pods of the same prefix), a clickhouse-0 of another namespace, an app
printf 'BACKUP DATABASE logs: done\n' | logfile ch-backup schnappy-clickhouse-backup-29953575-f4dz8_schnappy-infra_clickhouse-backup
printf 'schema applied\n' | logfile ch-init schnappy-clickhouse-init-4rnkm_schnappy-infra_init
printf '<Error> another namespace'"'"'s ClickHouse\n' | logfile ch-other-ns schnappy-clickhouse-0_schnappy-test_clickhouse
printf 'INFO masi started\nERROR masi line two\n' | logfile app schnappy-production-masi-59747cf474-k9pks_schnappy-production_masi
left_out="ch-server ch-sidecar fb-self fb-sidecar"
shipped="ch-backup ch-init ch-other-ns app"

# ClickHouse's HTTP interface, stubbed: every POST's URI, login and rows written down, answered 200
cat > "$w/stub.py" <<'EOF'
import base64, http.server, json, sys
out = open(sys.argv[1], "a")
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
        auth = base64.b64decode(self.headers.get("Authorization", "Basic ").split()[-1] or b"").decode()
        out.write(json.dumps({"uri": self.path, "auth": auth, "rows": [json.loads(l) for l in body.splitlines() if l]}) + "\n")
        out.flush()
        self.send_response(200); self.send_header("Content-Length", "0"); self.end_headers()
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", 8123), H).serve_forever()
EOF
python3 "$w/stub.py" "$w/posts.jsonl" &
stub=$!
export CLICKHOUSE_PASSWORD=ci-password
/fluent-bit/bin/fluent-bit -c "$w/fluent-bit.conf" > "$w/fluent-bit.log" 2>&1 &
fb=$!
port=$(sed -n 's/^ *HTTP_Port  *//p' "$w/fluent-bit.conf")
# until every shipped file's lines have arrived, 30 s at most (one 5 s flush is enough)
i=0
while :; do
  n=0
  for k in $shipped; do grep -q "\[$k\]" "$w/posts.jsonl" 2> /dev/null && n=$((n + 1)); done
  [ "$n" = 4 ] && break
  i=$((i + 1))
  [ "$i" -le 30 ] || break
  sleep 1
done
sleep 1  # the left-out files were there from the start: their lines would be in the same inserts
metrics=$(curl -sf "http://127.0.0.1:${port:-none}/api/v2/metrics/prometheus" || echo "no metrics on port '${port:-none}'")
kill "$fb" 2> /dev/null || true
wait "$fb" 2> /dev/null || true
kill "$stub" 2> /dev/null || true
python3 - "$w/posts.jsonl" "$left_out" "$shipped" "$metrics" <<'EOF' || { echo "-- fluent-bit's log:"; tail -20 "$w/fluent-bit.log"; exit 1; }
import json, re, sys
from urllib.parse import parse_qs, urlsplit
posts_file, left_out, shipped, metrics = sys.argv[1], sys.argv[2].split(), sys.argv[3].split(), sys.argv[4]
try:
    posts = [json.loads(l) for l in open(posts_file)]
except FileNotFoundError:
    posts = []
errs = []
key = lambda row: (re.search(r"\[([a-z-]+)\]$", row.get("message", "")) or [None, None])[1]
rows = [r for p in posts for r in p["rows"]]
got = {key(r) for r in rows}
for k in shipped:
    if k not in got: errs.append("%s's lines never arrived" % k)
for k in left_out:
    if k in got: errs.append("%s's lines were shipped - Exclude_Path missed its file" % k)
if len(rows) != sum(1 for r in rows if r.get("level") and "timestamp" in r):
    errs.append("rows without a level or timestamp: %s" % rows[:2])
if not any(len({key(r) for r in p["rows"]}) >= 2 for p in posts):
    errs.append("no insert carried more than one file's lines (one insert per file again?): %s"
                % [sorted({key(r) for r in p["rows"]}) for p in posts])
for p in posts:
    q = parse_qs(urlsplit(p["uri"]).query)
    if q.get("async_insert") != ["1"] or q.get("wait_for_async_insert") != ["1"]:
        errs.append("an insert not asynchronous-and-waited: %s" % p["uri"]); break
    if q.get("query") != ["INSERT INTO logs.podlogs FORMAT JSONEachRow"]:
        errs.append("an insert's query: %s" % q.get("query")); break
    if p["auth"] != "schnappy:ci-password":
        errs.append("an insert's login: %r" % p["auth"]); break
cap = re.search(r'^fluentbit_output_chunk_available_capacity_percent\{name="clickhouse"\} ([0-9.]+)$', metrics, re.M)
if not cap: errs.append("no fluentbit_output_chunk_available_capacity_percent{name=\"clickhouse\"} - its metrics: %s" % metrics[:300])
elif not 0 <= float(cap.group(1)) <= 100: errs.append("capacity %s%%" % cap.group(1))
for m in ("fluentbit_storage_chunks", "fluentbit_storage_fs_chunks_up", "fluentbit_output_dropped_records_total"):
    if not re.search(r"^%s[{ ]" % m, metrics, re.M): errs.append("no %s in its metrics" % m)
if errs:
    print("FAIL " + "\nFAIL ".join(errs)); sys.exit(1)
print("PASS %d inserts, %d rows: %s shipped, %s left out; inserts asynchronous and waited; the buffer's capacity %s%% under name=\"clickhouse\""
      % (len(posts), len(rows), " ".join(shipped), " ".join(left_out), cap.group(1)))
EOF
