#!/bin/sh
# schnappy-data's files/s3gw-bucket-owner.sh (the s3gw bucket hook's owner container) against a stub versitygw: an
# account made when missing and updated when present (by its exact access key), its bucket given to it, made with it as
# owner, or left alone when it is its own already, every admin call through timeout to the gateway's endpoint, and a failed call stops it (set -eu) before the
# next step. The exit status is the verdict.
set -u
script=helm/schnappy-data/files/s3gw-bucket-owner.sh
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/timeout" <<'STUB'
#!/bin/sh
echo "timeout $1" >> "$LOG"
shift
exec "$@"
STUB
cat > "$T/bin/versitygw" <<'STUB'
#!/bin/sh
# versitygw admin --endpoint-url <url> <subcommand> ...: the subcommand logged; list-users and list-buckets print the
# gateway's tables (USERS the first column's names, BUCKETS <name>[:<owner>], rootkey's without one); FAIL_ON=<subcommand>
# fails that one
[ "$1" = admin ] && [ "$2" = --endpoint-url ] || { echo "unexpected call: $*" >&2; exit 9; }
url=$3; sub=$4; shift 4
echo "$sub url=$url $*" >> "$LOG"
[ "${FAIL_ON:-}" = "$sub" ] && { echo "api error on $sub" >&2; exit 1; }
case $sub in
  list-users) printf 'Account  Role  UserID  GroupID  ProjectID\n-------  ----  ------  -------  ---------\n'
    for u in $USERS; do printf '%s  user  0  0  0\n' "$u"; done; echo ;;
  list-buckets) printf 'Bucket  Owner\n-------  ----\n'
    for b in $BUCKETS; do case $b in *:*) printf '%s  %s\n' "${b%%:*}" "${b#*:}" ;; *) printf '%s  rootkey\n' "$b" ;; esac; done; echo ;;
esac
exit 0
STUB
chmod +x "$T/bin/timeout" "$T/bin/versitygw"
fails=0
# run <case> <users> <buckets> <fail-on> <want exit> <want calls, ;-joined subcommands>
run() {
  : > "$T/log"
  out=$(PATH="$T/bin:$PATH" LOG="$T/log" USERS="$2" BUCKETS="$3" FAIL_ON="$4" S3_ENDPOINT=http://gw:9000 BUCKET=reports \
    OWNER_ACCESS_KEY=hfkey OWNER_SECRET_KEY=hfsecret sh "$script" 2>&1); rc=$?
  calls=$(awk '$1 != "timeout" { printf "%s;", $1 }' "$T/log")
  bounded=$(awk '$1 == "timeout" { t++ } $1 != "timeout" { c++ } END { print (t == c) }' "$T/log")
  url=$(awk '$1 != "timeout" && $2 != "url=http://gw:9000" { bad = 1 } END { print bad + 0 }' "$T/log")
  if [ "$rc" -eq "$5" ] && [ "$calls" = "$6" ] && [ "$bounded" = 1 ] && [ "$url" = 0 ]; then echo "PASS $1"
  else echo "FAIL $1: exit $rc (want $5), calls '$calls' (want '$6'), every call through timeout: $bounded, wrong url: $url - $out"; fails=$((fails + 1)); fi
}
run "a new account, its bucket there: made, the bucket given to it" "" "reports other" "" 0 "list-users;create-user;list-buckets;change-bucket-owner;"
run "the account there: its secret and role set (a rotation reaches it), not made again" "hfkey" "reports" "" 0 "list-users;update-user;list-buckets;change-bucket-owner;"
run "its bucket missing: made with the account as owner" "hfkey" "other" "" 0 "list-users;update-user;list-buckets;create-bucket;"
run "its bucket its own already: left alone (a change of owner would delete the bucket's policy)" "hfkey" "reports:hfkey other" "" 0 "list-users;update-user;list-buckets;"
run "its bucket another's whose name holds its key: given to it" "hfkey" "reports:hfkey2" "" 0 "list-users;update-user;list-buckets;change-bucket-owner;"
run "another account whose name holds its key (xhfkey, hfkey2): not taken for it" "xhfkey hfkey2" "xreports reports2" "" 0 "list-users;create-user;list-buckets;create-bucket;"
run "the user list unreadable: stops, nothing made" "" "reports" "list-users" 1 "list-users;"
run "the account not made: stops before its bucket" "" "reports" "create-user" 1 "list-users;create-user;"
run "the bucket list unreadable: stops, the bucket neither given nor made" "" "reports" "list-buckets" 1 "list-users;create-user;list-buckets;"
run "the bucket not given: the container fails (the hook retries)" "hfkey" "reports" "change-bucket-owner" 1 "list-users;update-user;list-buckets;change-bucket-owner;"
# the arguments the gateway gets, on each path: role user - made or updated (a rotation must never change the role) -
# and the bucket given or made by name
args() {  # args <case> <users> <buckets> <want line 1> <want line 2>
  : > "$T/log"; PATH="$T/bin:$PATH" LOG="$T/log" USERS="$2" BUCKETS="$3" FAIL_ON="" S3_ENDPOINT=http://gw:9000 BUCKET=reports \
    OWNER_ACCESS_KEY=hfkey OWNER_SECRET_KEY=hfsecret sh "$script" > /dev/null 2>&1
  if grep -qxF "$4" "$T/log" && grep -qxF "$5" "$T/log"; then echo "PASS $1"
  else echo "FAIL $1: $(cat "$T/log")"; fails=$((fails + 1)); fi
}
args "made with role user, the bucket given by name" "" "reports" \
  "create-user url=http://gw:9000 --access hfkey --secret hfsecret --role user" \
  "change-bucket-owner url=http://gw:9000 --bucket reports --owner hfkey"
args "updated with role user (a rotation), the bucket made with it as owner" "hfkey" "" \
  "update-user url=http://gw:9000 --access hfkey --secret hfsecret --role user" \
  "create-bucket url=http://gw:9000 --bucket reports --owner hfkey"
if [ "$fails" -eq 0 ]; then echo "s3gw-bucket-owner-test: ALL-PASS"; else echo "s3gw-bucket-owner-test: $fails FAILED"; fi
[ "$fails" -eq 0 ]
