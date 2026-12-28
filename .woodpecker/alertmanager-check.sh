#!/bin/sh
# Alertmanager's config in Alertmanager's own image: amtool takes it (a merge key that lost its anchor, a receiver a
# route names and none defines, an e-mail with no address: refused here, not by production's pod - which, recreated on
# every config change, would crash-loop with no alert going out); each alert's route as production routes it; and the
# upgrade cycle's notices through Alertmanager itself - one unit's page (critical) holds back no other unit's notice,
# its own unit's warnings it does (the inhibit rule by unit: a page held every unit's veto back for a week, 2026-11-15).
set -eu
cfg=build/alertmanager/alertmanager.yml
amtool check-config "$cfg"
fail() { echo "FAIL: $*" >&2; exit 1; }
route() {  # the receivers an alert's labels reach - production's routing tree, read by amtool
  amtool config routes test --config.file="$cfg" "$@" | tail -n 1
}
[ "$(route alertname=UpgradeCycle kind=applied unit=u severity=info notice=1)" = email-notice ] || fail "a notice is not the notices' route's"
[ "$(route alertname=UpgradeCycle kind=veto unit=u severity=warning notice=1)" = email-notice ] || fail "a veto notice is not the notices' route's"
[ "$(route alertname=UpgradeCycle kind=one-way-failed unit=u severity=critical notice=1)" = email-notice ] \
  || fail "the cycle's page is not the notices' route's (the critical route's resolved mail after a week, its grouping across units)"
[ "$(route alertname=NodeDown severity=critical)" = email ] || fail "a critical alert is not the e-mail route's"
[ "$(route alertname=DiskFilling severity=warning)" = email ] || fail "a warning is not the e-mail route's"
[ "$(route alertname=Watchdog)" = null ] || fail "Watchdog is not silenced"
# Woodpecker's build alerts disabled (the operator, 2026-12-28), whatever their severity; any other alert still mailed
for n in WoodpeckerBuildFailed WoodpeckerBuildKilled; do
  [ "$(route alertname=$n severity=warning)" = null ] || fail "$n is mailed"
  [ "$(route alertname=$n severity=critical)" = null ] || fail "$n is mailed when critical"
done
[ "$(route alertname=WoodpeckerScrapeDown severity=warning)" = email ] || fail "WoodpeckerScrapeDown is no longer mailed"
amtool check-config build/alertmanager/alertmanager-kagent.yml > /dev/null
[ "$(amtool config routes test --config.file=build/alertmanager/alertmanager-kagent.yml alertname=UpgradeCycle kind=one-way-failed unit=u severity=critical notice=1 | tail -n 1)" = email-notice ] \
  || fail "with kagent's investigation on, the cycle's page goes to kagent too"
# the notices' route and receiver as rendered: one mail a notice, a page daily, never a resolved, the notice's subject
block() {  # the rendered lines from the one holding $1 up to the next matching the regex $2 (its next sibling)
  awk -v start="$1" -v stop="$2" 'index($0, start) && !n { n = 1; print; next } n { if ($0 ~ stop) exit; print }' "$cfg"
}
route_block=$(block "alertname: UpgradeCycle" '^    - ')
echo "$route_block" | grep -q "group_by: \['alertname', 'kind', 'unit'\]" || fail "the notices are not grouped by kind and unit"
echo "$route_block" | grep -q 'repeat_interval: 72h' || fail "a notice repeats before its life is over (72 h, under the 120 h kept)"
echo "$route_block" | grep -A1 'severity: critical' | grep -q 'repeat_interval: 24h' || fail "the cycle's page is not daily"
receiver=$(block "- name: email-notice" '^  - name: |^[a-z]')
echo "$receiver" | grep -q 'send_resolved: false' || fail "the notices' receiver sends a resolved mail"
echo "$receiver" | grep -qF "Subject: '[UpgradeCycle] {{ .CommonLabels.kind }}: {{ .CommonLabels.unit }}{{ with .CommonAnnotations.summary }} - {{ . }}{{ end }}'" \
  || fail "the notices' subject is not the notice's own"
echo "$receiver" | grep -q 'to: .ops@example.org.' || fail "the notices are not mailed to the admin address"
# the e-mail route's own body (one template, the alias of its anchor): a body of its own, or none, is a mail with no alert in it
echo "$receiver" | grep -qx ' *html: \*email_html' || fail "the notices' body is not the e-mail route's"
block "- name: email" '^  - name: |^[a-z]' | grep -qx ' *html: &email_html |' || fail "the e-mail route's body is no longer the anchor the notices use"
# a notice mailed within seconds of its post, never held back for a group to gather (the veto's 24 h starts at its mail)
echo "$route_block" | sed -n '1,/severity: critical/p' | grep -qx ' *group_wait: 30s' || fail "the notices wait more than 30 s to go out"
# the notices through Alertmanager itself (no cluster, no mail sent - its smarthost unreachable here)
alertmanager --config.file="$cfg" --storage.path=/tmp/am --cluster.listen-address= --web.listen-address=127.0.0.1:9093 \
  > /tmp/am.log 2>&1 &
am=$!
trap 'kill $am 2> /dev/null' EXIT
for _ in $(seq 30); do wget -qO- http://127.0.0.1:9093/-/ready > /dev/null 2>&1 && break; sleep 1; done
wget -qO- http://127.0.0.1:9093/-/ready > /dev/null 2>&1 || { cat /tmp/am.log; fail "Alertmanager did not start on the config"; }
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
post() {  # alertname kind unit severity notice
  printf '[{"labels":{"alertname":"%s","kind":"%s","unit":"%s","severity":"%s","notice":"%s"},"startsAt":"%s"}]' \
    "$1" "$2" "$3" "$4" "$5" "$now" \
    | wget -qO- --header 'Content-Type: application/json' --post-file=/dev/stdin http://127.0.0.1:9093/api/v2/alerts > /dev/null
}
post UpgradeCycle one-way-failed alpha critical 1
post UpgradeCycle veto beta warning 2
post UpgradeCycle blocked alpha warning 3
state() {  # the alert's state: active or suppressed
  wget -qO- "http://127.0.0.1:9093/api/v2/alerts?filter=unit%3D%22$1%22&filter=notice%3D%22$2%22" \
    | sed -n 's/.*"state":"\([a-z]*\)".*/\1/p'
}
# the inhibition settles within Alertmanager's own evaluation: read until the page holds its own unit's warning back
for _ in $(seq 50); do [ "$(state alpha 3)" = suppressed ] && break; sleep 0.2; done
[ "$(state beta 2)" = active ] || fail "one unit's page holds back another unit's veto notice ($(state beta 2))"
[ "$(state alpha 3)" = suppressed ] || fail "a unit's page no longer holds back its own unit's warning ($(state alpha 3))"
# the binary that runs is the chart's release: alertmanager-render.sh holds the step's image to the chart's; this, the
# version that image carries (a tag re-published over another release passes the first alone)
chart_v=$(sed -n 's/^  image: prom\/alertmanager:v\([0-9][0-9.]*\)$/\1/p' helm/schnappy-observability/values.yaml)
run_v=$(alertmanager --version 2>&1 | sed -n 's/^alertmanager, version \([0-9][0-9.]*\) .*/\1/p')
[ -n "$chart_v" ] && [ "$run_v" = "$chart_v" ] || fail "the Alertmanager running is ${run_v:-unread}, not the chart's ${chart_v:-unread}"
# the mail itself: the e-mail receivers set "to" alone - the global block's smarthost, sender, login and TLS are merged
# into each (0.35 changed that merge). The rendered config as production gets it, but for where its global block points:
# the CI's mail sink (the mailpit service - STARTTLS on a certificate of its own, made at its start, this login alone) and that
# certificate taken unverified (a global smtp_tls_config, merged too); the login and required TLS left as they are. A
# critical alert must arrive there through the e-mail route, from the global sender, to the alert address
printf 'ci-password\n' > /tmp/smtp-password
sed -e "s|^  smtp_smarthost: .*|  smtp_smarthost: 'mailpit:1025'|" -e "s|^  smtp_auth_password_file: .*|  smtp_auth_password_file: /tmp/smtp-password|" "$cfg" \
  | awk '{ print } /^  smtp_require_tls: true$/ { print "  smtp_tls_config: { insecure_skip_verify: true }" }' > /tmp/am-mail.yml
grep -q "^  smtp_smarthost: 'mailpit:1025'$" /tmp/am-mail.yml && grep -q '^  smtp_tls_config: ' /tmp/am-mail.yml \
  && grep -q '^  smtp_auth_username: ' /tmp/am-mail.yml || fail "the mail check's config not made from the rendered one (its global block moved?)"
alertmanager --config.file=/tmp/am-mail.yml --storage.path=/tmp/am-mail --cluster.listen-address= --web.listen-address=127.0.0.1:9094 \
  > /tmp/am-mail.log 2>&1 &
am_mail=$!
trap 'kill $am $am_mail 2> /dev/null' EXIT
for _ in $(seq 30); do wget -qO- http://127.0.0.1:9094/-/ready > /dev/null 2>&1 && break; sleep 1; done
wget -qO- http://127.0.0.1:9094/-/ready > /dev/null 2>&1 || { cat /tmp/am-mail.log; fail "Alertmanager did not start on the mail check's config"; }
printf '[{"labels":{"alertname":"CiMailCheck","severity":"critical","namespace":"ci"},"startsAt":"%s"}]' "$now" \
  | wget -qO- --header 'Content-Type: application/json' --post-file=/dev/stdin http://127.0.0.1:9094/api/v2/alerts > /dev/null
# the e-mail route's group_wait (30 s) first: the sink read for up to two minutes
msgs=""
for _ in $(seq 60); do
  msgs=$(wget -qO- http://mailpit:8025/api/v1/messages 2> /dev/null || true)
  case "$msgs" in *CiMailCheck*) break ;; esac
  sleep 2
done
case "$msgs" in *CiMailCheck*) ;; *) tail -20 /tmp/am-mail.log; fail "no alert mail reached the sink through the global SMTP block" ;; esac
echo "$msgs" | grep -q '"From":{"Name":"[^"]*","Address":"alerts@example.org"}' || fail "the alert mail is not from the global sender: $msgs"
echo "$msgs" | grep -q '"To":\[{"Name":"[^"]*","Address":"ops@example.org"}' || fail "the alert mail is not to the alert address: $msgs"
echo "alertmanager config: OK (a critical alert mailed through the global SMTP block)"
