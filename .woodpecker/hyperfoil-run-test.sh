#!/bin/sh
# Hyperfoil's load and stress run.sh, as the chart renders them, against stubs: the run's exit is Hyperfoil's, and a report
# not written or not uploaded fails it too (the job's status is the run's: a failed run had read green, 2026-12-02). The
# token is base64url as Keycloak's are (- and _ in its payload, after the sub and email): its decode's exit 1 is not the
# run's under set -eu, and the sub and email it decoded are read; a step failing with no handler of its own (the
# scenario file missing) ends the run before Hyperfoil starts.
# Run from the repo root (CI's helm-lint step); helm, python3 + PyYAML, sh.
set -u
W=$PWD; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; cd "$T"
helm template t "$W/helm/schnappy" --set site.dnsResolver=x --set hyperfoil.enabled=true \
  --show-only templates/hyperfoil-load-configmap.yaml --show-only templates/hyperfoil-stress-configmap.yaml > all.yaml
python3 - all.yaml "$T" <<'PY'
import sys, yaml
for d in yaml.safe_load_all(open(sys.argv[1])):
    if d and d.get("kind") == "ConfigMap":
        n = "load" if d["metadata"]["name"].endswith("-load") else "stress"
        s = d["data"]["run.sh"].replace("/tmp/", sys.argv[2] + "/t/") \
            .replace("/deployment/bin/run.sh", sys.argv[2] + "/hf.sh").replace("/benchmarks/", sys.argv[2] + "/bench/")
        open(f"{sys.argv[2]}/{n}.sh", "w").write(s)
PY
mkdir -p bench bin t; touch bench/load-test.hf.yaml bench/stress-test.hf.yaml
P=$(printf '{"sub":"u-1","email":"e@x.y","x":"???>>>"}' | base64 | tr -d '=\n' | tr '+/' '-_'); TOK="h.$P.s"
case "$P" in *[-_]*) ;; *) echo "FAIL the fixture token's payload has no base64url character: $P"; exit 1;; esac
printf '#!/bin/sh\necho "{\\"access_token\\":\\"%s\\"}"\n' "$TOK" > bin/curl
printf '#!/bin/sh\ntouch %s/t/hf-ran\n[ "$HF_REPORT" = 1 ] && echo "<html>" > %s/t/report\nexit $HF_RC\n' "$T" "$T" > hf.sh
# rclone's report upload (copy), its listing (lsf) and its index upload (copyto) fail apart: each must fail the run on its
# own; a listing lists one report, and the index's upload is logged (a refused listing must never publish an index)
printf '#!/bin/sh\ncase "$1" in lsf) [ "$LSF_RC" = 0 ] || exit $LSF_RC; echo "2026-12-03_030411/";; copy) exit $COPY_RC;; copyto) cp "$2" %s/t/published; exit $COPYTO_RC;; esac\nexit 0\n' "$T" > bin/rclone
chmod +x bin/curl bin/rclone hf.sh
fails=0
for n in load stress; do
  # Hyperfoil's exit, its report written, the report's upload, the index's upload, the listing -> the run's exit, and
  # whether an index was published (1: with the listed report in it)
  for c in "0 1 0 0 0 0 1" "1 1 0 0 0 1 1" "0 0 0 0 0 1 0" "0 1 1 0 0 1 1" "0 1 0 1 0 1 1" "0 1 0 0 3 1 0"; do
    set -- $c
    rm -rf t; mkdir t
    out=$(PATH="$T/bin:$PATH" HF_RC=$1 HF_REPORT=$2 COPY_RC=$3 COPYTO_RC=$4 LSF_RC=$5 MINIO_USER=m MINIO_PASSWORD=p KEYCLOAK_URL=k \
          K6_CLIENT_SECRET=s MONITOR_URL=http://m CHAT_URL=http://c CHESS_URL=http://h REPORTS_URL=r REPORT_PREFIX=stress \
          sh "$T/$n.sh" 2>&1); rc=$?
    want=$6
    pub=0; grep -q '2026-12-03_030411/index.html' t/published 2>/dev/null && pub=1
    echo "$out" | grep -q '^Token acquired: UUID=u-1, email=e@x.y$' && tok=1 || tok=0
    [ "$rc" -eq "$want" ] && [ "$pub" -eq "$7" ] && [ "$tok" = 1 ] && r=PASS || { r=FAIL; fails=$((fails+1)); }
    echo "$r $n: hyperfoil rc=$1 report=$2 upload rc=$3 index rc=$4 listing rc=$5 -> exit $rc (want $want), index published $pub (want $7), the token's sub and email read $tok $(echo "$out" | grep ERROR | tr '\n' ' ')"
  done
  # the scenario file missing: the run ends at its copy, non-zero, Hyperfoil never started (without set -e the run went
  # on to Hyperfoil and its upload, and exited 0)
  rm -rf t; mkdir t; mv bench bench.off
  out=$(PATH="$T/bin:$PATH" HF_RC=0 HF_REPORT=1 COPY_RC=0 COPYTO_RC=0 LSF_RC=0 MINIO_USER=m MINIO_PASSWORD=p KEYCLOAK_URL=k \
        K6_CLIENT_SECRET=s MONITOR_URL=http://m CHAT_URL=http://c CHESS_URL=http://h REPORTS_URL=r REPORT_PREFIX=stress \
        sh "$T/$n.sh" 2>&1); rc=$?
  mv bench.off bench
  [ "$rc" -ne 0 ] && [ ! -e t/hf-ran ] && r=PASS || { r=FAIL; fails=$((fails+1)); }
  echo "$r $n: the scenario file missing -> exit $rc (want non-zero), Hyperfoil started $([ -e t/hf-ran ] && echo yes || echo no) (want no)"
done
echo "hyperfoil-run: $([ $fails = 0 ] && echo ALL-PASS || echo "$fails FAILED")"
[ "$fails" -eq 0 ]
