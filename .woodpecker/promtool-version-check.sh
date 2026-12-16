#!/bin/sh
# promtool's version (the rules-unit-tests step's image) is production's Prometheus: the rules are checked and their tests
# run by the PromQL production evaluates. Production's Prometheus is kube-prometheus-stack's own default (infra's
# prometheus/values.yaml sets no image) at the chart version infra's argocd/apps/prometheus.yaml pins - restated in this
# pipeline as KUBE_PROMETHEUS_STACK_VERSION (infra is not readable from here; Renovate moves it with infra's chart, its
# annotation read by ops' preset - and this check then fails the branch until promtool moves too). The tag followed
# production by hand, and Renovate cannot tie the two (a chart's default): read here, that chart's values from its
# registry, and the two apart fail. Run from the repo root; helm (alpine/helm, the step's image) and network to ghcr.io.
set -eu
ci=.woodpecker/ci.yaml
fail() { echo "promtool version check: FAIL: $*" >&2; exit 1; }
# promtool <ci.yaml>: the rules-unit-tests step's image tag; chart <ci.yaml>: the kube-prometheus-stack version stated
promtool() { awk '/^  - name: / {s = ($3 == "rules-unit-tests")} s && /^    image: / {sub(/^.*:/, ""); print; exit}' "$1"; }
chart() { awk '/^ *KUBE_PROMETHEUS_STACK_VERSION: / {gsub(/"/, ""); print $2; exit}' "$1"; }
# deployed <values>: prometheus.prometheusSpec.image.tag in the chart's values (its -distroless variant: one version) -
# by indentation, so Alertmanager's, Thanos's or another image's tag is never read as Prometheus's
deployed() {
  awk '/^[a-zA-Z]/ {p = ($0 ~ /^prometheus:/)} p && /^  [a-zA-Z]/ {s = ($0 ~ /^  prometheusSpec:/)}
    s && /^    [a-zA-Z]/ {i = ($0 ~ /^    image:/)}
    p && s && i && /^      tag: / {sub(/^      tag: */, ""); gsub(/"/, ""); sub(/-distroless$/, ""); print; exit}' "$1"
}
check() {  # check <ci.yaml> <the chart's values> <the chart's version>
  t=$(promtool "$1"); d=$(deployed "$2")
  [ -n "$t" ] && [ -n "$d" ] || fail "promtool's tag '$t' ($1) or the chart's Prometheus '$d' ($2) not read"
  [ "$t" = "$d" ] || fail "promtool $t, production's Prometheus $d (kube-prometheus-stack $3) - move the rules-unit-tests image to it"
  echo "promtool version check: OK (promtool $t, kube-prometheus-stack $3's Prometheus $d)"
}
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
v=$(chart "$ci"); [ -n "$v" ] || fail "no KUBE_PROMETHEUS_STACK_VERSION in $ci"
helm show values oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack --version "$v" > "$w/values.yaml" 2> "$w/err" \
  || fail "kube-prometheus-stack $v's values not read: $(cat "$w/err")"
check "$ci" "$w/values.yaml" "$v"
# the check itself: promtool apart from the chart's Prometheus refused, one version accepted - and the Prometheus tag
# read past Alertmanager's and Thanos's (each before it, as in the chart's values)
printf 'steps:\n  - name: render-rules\n    image: alpine/helm:latest\n  - name: rules-unit-tests\n    image: quay.io/prometheus/prometheus:v3.16.0\n' > "$w/ci.yaml"
vals() {
  printf 'alertmanager:\n  alertmanagerSpec:\n    image:\n      tag: v3.16.0\nprometheus:\n  prometheusSpec:\n'
  printf '    thanos:\n      image:\n        tag: v3.16.0\n    image:\n      registry: quay.io\n      tag: %s\n' "$1"
}
vals v3.16.0-distroless > "$w/same.yaml"; vals v3.15.0-distroless > "$w/apart.yaml"
(check "$w/ci.yaml" "$w/same.yaml" fixture) > /dev/null 2>&1 || fail "the fixture of one version refused"
if (check "$w/ci.yaml" "$w/apart.yaml" fixture) > /dev/null 2>&1; then fail "the fixture apart passed - the check would let it through"; fi
echo "promtool version check: OK (the check refuses promtool apart from the chart's Prometheus)"
