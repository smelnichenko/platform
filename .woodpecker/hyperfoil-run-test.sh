#!/bin/sh
# Hyperfoil's load and stress run.sh, as the chart renders them, against stubs: the run's exit is Hyperfoil's, and a report
# not written or not uploaded fails it too (the job's status is the run's - platform #101: a failed run had read green).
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
P=$(printf '{"sub":"u-1","email":"e@x.y"}' | base64 | tr -d '=\n'); TOK="h.$P.s"
printf '#!/bin/sh\necho "{\\"access_token\\":\\"%s\\"}"\n' "$TOK" > bin/curl
printf '#!/bin/sh\n[ "$HF_REPORT" = 1 ] && echo "<html>" > %s/t/report\nexit $HF_RC\n' "$T" > hf.sh
# rclone's report upload (copy) and its index upload (copyto) fail apart: each must fail the run on its own
printf '#!/bin/sh\ncase "$1" in lsf) exit 0;; copy) exit $COPY_RC;; copyto) exit $COPYTO_RC;; esac\nexit 0\n' > bin/rclone
chmod +x bin/curl bin/rclone hf.sh
fails=0
for n in load stress; do
  # Hyperfoil's exit, its report written, the report's upload, the index's upload -> the run's exit
  for c in "0 1 0 0 0" "1 1 0 0 1" "0 0 0 0 1" "0 1 1 0 1" "0 1 0 1 1"; do
    set -- $c
    rm -rf t; mkdir t
    out=$(PATH="$T/bin:$PATH" HF_RC=$1 HF_REPORT=$2 COPY_RC=$3 COPYTO_RC=$4 MINIO_USER=m MINIO_PASSWORD=p KEYCLOAK_URL=k \
          K6_CLIENT_SECRET=s MONITOR_URL=http://m CHAT_URL=http://c CHESS_URL=http://h REPORTS_URL=r REPORT_PREFIX=stress \
          sh "$T/$n.sh" 2>&1); rc=$?
    want=$5
    [ "$rc" -eq "$want" ] && r=PASS || { r=FAIL; fails=$((fails+1)); }
    echo "$r $n: hyperfoil rc=$1 report=$2 upload rc=$3 index rc=$4 -> exit $rc (want $want) $(echo "$out" | grep ERROR | tr '\n' ' ')"
  done
done
echo "hyperfoil-run: $([ $fails = 0 ] && echo ALL-PASS || echo "$fails FAILED")"
[ "$fails" -eq 0 ]
