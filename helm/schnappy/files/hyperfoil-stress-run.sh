#!/bin/sh
set -eu
BENCHMARK_FILE="${BENCHMARK_FILE:-stress-test.hf.yaml}"
REPORT_PREFIX="${REPORT_PREFIX:-stress}"

echo "Fetching token from ${KEYCLOAK_URL}..."
for i in 1 2 3; do
  TOKEN_JSON=$(curl -s --max-time 10 -X POST "${KEYCLOAK_URL}/realms/schnappy/protocol/openid-connect/token" \
    -d "client_id=k6-smoke&client_secret=${K6_CLIENT_SECRET}&grant_type=client_credentials") && break
  echo "Attempt $i failed, retrying in 3s..."
  sleep 3
done
[ -z "$TOKEN_JSON" ] && { echo "ERROR: Failed to fetch token from Keycloak after 3 attempts"; exit 1; }
ACCESS_TOKEN=$(echo "$TOKEN_JSON" | sed 's/.*"access_token":"\([^"]*\)".*/\1/')
if [ -z "$ACCESS_TOKEN" ] || [ "$ACCESS_TOKEN" = "$TOKEN_JSON" ]; then
  echo "ERROR: Failed to extract access_token from: ${TOKEN_JSON}"; exit 1;
fi

PAYLOAD=$(echo "$ACCESS_TOKEN" | cut -d. -f2)
MOD=$(( ${#PAYLOAD} % 4 ))
if [ "$MOD" -eq 2 ]; then PAYLOAD="${PAYLOAD}=="; elif [ "$MOD" -eq 3 ]; then PAYLOAD="${PAYLOAD}="; fi
# base64 -d (the image's GNU coreutils) stops at the payload's first base64url character (- or _) with exit 1, after
# writing what it decoded: the sub and email read below come from that (or the email's fallback), and its exit alone
# would end the run under set -e before Hyperfoil starts
JSON=$(echo "$PAYLOAD" | base64 -d 2>/dev/null || true)
USER_UUID=$(echo "$JSON" | sed 's/.*"sub":"\([^"]*\)".*/\1/')
USER_EMAIL=$(echo "$JSON" | sed 's/.*"email":"\([^"]*\)".*/\1/')
[ -z "$USER_EMAIL" ] || [ "$USER_EMAIL" = "$JSON" ] && USER_EMAIL="k6-smoke@pmon.dev"

echo "Token acquired: UUID=${USER_UUID}, email=${USER_EMAIL}"
echo "Scenario: ${BENCHMARK_FILE}, report prefix: ${REPORT_PREFIX}"

MONITOR_HOST=$(echo "$MONITOR_URL" | sed 's|http://||')
CHAT_HOST=$(echo "$CHAT_URL" | sed 's|http://||')
CHESS_HOST=$(echo "$CHESS_URL" | sed 's|http://||')

cp "/benchmarks/${BENCHMARK_FILE}" /tmp/benchmark.yaml
sed -i "s|__MONITOR_URL__|${MONITOR_URL}|g" /tmp/benchmark.yaml
sed -i "s|__CHAT_URL__|${CHAT_URL}|g" /tmp/benchmark.yaml
sed -i "s|__CHESS_URL__|${CHESS_URL}|g" /tmp/benchmark.yaml
sed -i "s|__MONITOR_HOST__|${MONITOR_HOST}|g" /tmp/benchmark.yaml
sed -i "s|__CHAT_HOST__|${CHAT_HOST}|g" /tmp/benchmark.yaml
sed -i "s|__CHESS_HOST__|${CHESS_HOST}|g" /tmp/benchmark.yaml
sed -i "s|__UUID__|${USER_UUID}|g" /tmp/benchmark.yaml
sed -i "s|__EMAIL__|${USER_EMAIL}|g" /tmp/benchmark.yaml
awk -v token="$ACCESS_TOKEN" '{gsub(/__TOKEN__/, token); print}' /tmp/benchmark.yaml > /tmp/benchmark2.yaml
mv /tmp/benchmark2.yaml /tmp/benchmark.yaml

# the Job's status is the run's: Hyperfoil's exit status, and a report not written or not uploaded fails it too
rc=0
/deployment/bin/run.sh -o /tmp/report /tmp/benchmark.yaml || rc=$?

echo "=== HYPERFOIL ${REPORT_PREFIX} RESULTS ==="
# Hyperfoil -o writes a single HTML file, not a directory
if [ -f /tmp/report ]; then
  mkdir -p /tmp/report-dir
  mv /tmp/report /tmp/report-dir/index.html
  echo "Report generated successfully (single file)"
elif [ -f /tmp/report/index.html ]; then
  mv /tmp/report /tmp/report-dir
  echo "Report generated successfully (directory)"
else
  echo "ERROR: Hyperfoil wrote no report"; rc=1
fi

# Upload report to s3gw
if [ -f /tmp/report-dir/index.html ] && [ -n "$MINIO_USER" ]; then
  # rclone's remote "s3" by environment alone; the bucket and its public read are made by the s3gw-buckets hook
  export RCLONE_CONFIG="" RCLONE_CONFIG_S3_TYPE=s3 RCLONE_CONFIG_S3_PROVIDER=Other \
    RCLONE_CONFIG_S3_ENDPOINT=http://{{ .Values.hyperfoil.s3Endpoint }} \
    RCLONE_CONFIG_S3_ACCESS_KEY_ID="$MINIO_USER" RCLONE_CONFIG_S3_SECRET_ACCESS_KEY="$MINIO_PASSWORD" \
    RCLONE_CONFIG_S3_NO_CHECK_BUCKET=true

  REPORT_DIR="${REPORT_PREFIX}/$(date -u +%Y-%m-%d_%H%M%S)"
  echo "Uploading report to s3/hyperfoil-reports/${REPORT_DIR}/"
  rclone copy /tmp/report-dir "s3:hyperfoil-reports/${REPORT_DIR}" || { echo "ERROR: the report's upload failed"; rc=1; }

  # Generate index page listing all reports
  echo "Generating index page..."
  # every type's reports listed first: a listing refused (the key's rights, the gateway) fails the run and leaves the
  # published index as it is - never an empty one over it
  listed=1
  for type in load stress spike soak; do
    rclone lsf --dirs-only "s3:hyperfoil-reports/${type}/" > "/tmp/dirs-${type}" || { echo "ERROR: the ${type} reports' listing failed"; rc=1; listed=0; }
  done
  if [ "$listed" = 1 ]; then
  {
    echo '<!DOCTYPE html><html><head><meta charset="utf-8"><title>Hyperfoil Reports</title>'
    echo '<style>body{font-family:sans-serif;max-width:800px;margin:2em auto;padding:0 1em}table{border-collapse:collapse;width:100%}th,td{text-align:left;padding:8px 12px;border-bottom:1px solid #ddd}th{background:#f5f5f5}a{color:#0366d6}</style>'
    echo '</head><body><h1>Hyperfoil Reports</h1><table><tr><th>Type</th><th>Date</th><th>Link</th></tr>'
    for type in load stress spike soak; do
      while read -r line; do
        dir=${line%/}
        [ -n "$dir" ] && echo "<tr><td>${type}</td><td>${dir}</td><td><a href=\"${type}/${dir}/index.html\">View Report</a></td></tr>"
      done < "/tmp/dirs-${type}"
    done
    echo '</table></body></html>'
  } > /tmp/index.html
  rclone copyto /tmp/index.html s3:hyperfoil-reports/index.html || { echo "ERROR: the index's upload failed"; rc=1; }
  fi
  echo ""
  echo "============================================"
  echo "Report: ${REPORTS_URL}/${REPORT_DIR}/index.html"
  echo "All:    ${REPORTS_URL}/"
  echo "============================================"
fi
exit "$rc"
