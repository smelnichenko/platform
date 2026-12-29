#!/bin/sh
# Render checks for templates `helm lint` never sees: lint renders chart defaults, where the
# gateway routes, the LAN-only policy and its probe are all switched off.
set -eu

fail() { echo "FAIL: $*" >&2; exit 1; }
# scratch for extracted fragments (gitignored): made here, before the first check writes to it — a fresh CI clone has none
mkdir -p .ci-out

# --- schnappy-mesh: gatewayLanOnly ---------------------------------------------------------
# the gateway on means the docs policy renders, and that policy needs the allowed ranges: every environment
# with a gateway sets them, so the helper does too (the guard itself is tested below with the ranges unset)
mesh() { helm template t helm/schnappy-mesh/ --set gateway.enabled=true --set 'gatewayLanOnly.allowedCidrs={10.0.0.0/8}' "$@"; }
lan='--set gatewayLanOnly.hosts={a.example}'
# a LAN-only policy as Istio reads it: one DENY rule whose `to` names <key> alone and whose `from` is notRemoteIpBlocks
# alone - remoteIpBlocks would deny the LAN instead, two rules would deny everyone (rules OR), notPaths the inverse
lan_only_shape() {
  python3 - "$1" "$2" <<'PY_SHAPE'
import sys, yaml
spec = yaml.safe_load(sys.argv[1])["spec"]
rules, key = spec["rules"], sys.argv[2]
ok = (spec["action"] == "DENY" and len(rules) == 1 and set(rules[0]) == {"to", "from"}
      and len(rules[0]["to"]) == 1 and set(rules[0]["to"][0]["operation"]) == {key}
      and len(rules[0]["from"]) == 1 and set(rules[0]["from"][0]["source"]) == {"notRemoteIpBlocks"})
print("ok" if ok else rules)
sys.exit(0 if ok else 1)
PY_SHAPE
}

# shellcheck disable=SC2086
policy=$(mesh $lan --show-only templates/gateway-lan-only.yaml)
echo "$policy" | grep -q '^  action: DENY$' || fail "LAN-only policy is not a DENY"
echo "$policy" | grep -q '"a.example"$' || fail "LAN-only policy does not match the bare host"
echo "$policy" | grep -q '"a.example:\*"$' || fail "LAN-only policy does not match host:port"
echo "$policy" | grep -q '"10.0.0.0/8"$' || fail "LAN-only policy lost its allowed range"
lan_only_shape "$policy" hosts || fail "LAN-only policy is not one DENY of its hosts from outside the allowed ranges"

# shellcheck disable=SC2086
gw=$(mesh $lan --show-only templates/gateway.yaml | awk '/^kind: Gateway$/ {g=1} g && /^  name:/ {print $2; exit}')
[ -n "$gw" ] || fail "no Gateway rendered"
echo "$policy" | grep -q "gateway-name: $gw\$" || fail "LAN-only policy does not select Gateway $gw"

err=$(mesh --set 'gatewayLanOnly.hosts={a.example}' --set 'gatewayLanOnly.allowedCidrs=null' 2>&1 >/dev/null) && fail "hosts without allowedCidrs rendered"
echo "$err" | grep -q 'gatewayLanOnly.allowedCidrs must list' || fail "unexpected error: $err"

# shellcheck disable=SC2086
err=$(helm template t helm/schnappy-mesh/ $lan --set 'gatewayLanOnly.allowedCidrs={10.0.0.0/8}' --show-only templates/gateway-lan-only.yaml 2>&1 >/dev/null) \
  && fail "LAN-only policy rendered with the gateway disabled"
echo "$err" | grep -q 'could not find template' || fail "unexpected error: $err"

# --- schnappy-mesh: the docs paths are LAN-only on every host ----------------------------
# shellcheck disable=SC2086
docs=$(mesh --show-only templates/gateway-docs-lan-only.yaml)
echo "$docs" | grep -q '^  action: DENY$' || fail "docs LAN-only policy is not a DENY"
for p in /api /api/masi /api/chess /api/chat /api/admin; do
  echo "$docs" | grep -q "\"$p/api-docs\*\"\$" || fail "docs policy does not cover $p/api-docs"
  echo "$docs" | grep -q "\"$p/swagger-ui\*\"\$" || fail "docs policy does not cover $p/swagger-ui"
done
echo "$docs" | grep -q 'hosts:' && fail "docs policy is bound to hosts: it must deny the paths on every host"
echo "$docs" | grep -q '"10.0.0.0/8"$' || fail "docs policy lost its allowed range"
lan_only_shape "$docs" paths || fail "docs policy is not one DENY of its paths from outside the allowed ranges"
err=$(mesh --set 'gatewayLanOnly.allowedCidrs=null' 2>&1 >/dev/null) && fail "docs prefixes without allowedCidrs rendered"
echo "$err" | grep -q 'gatewayLanOnly.allowedCidrs must list' || fail "unexpected error: $err"

# --- schnappy-mesh: listed paths are LAN-only on every host --------------------------------
# the chart lists none (an environment's decision): nothing renders by default, nor with the gateway off
err=$(mesh --show-only templates/gateway-paths-lan-only.yaml 2>&1 >/dev/null) && fail "paths policy rendered with no paths listed"
echo "$err" | grep -q 'could not find template' || fail "unexpected error: $err"
err=$(helm template t helm/schnappy-mesh/ --set 'gatewayLanOnly.paths={/x*}' --set 'gatewayLanOnly.allowedCidrs={10.0.0.0/8}' \
  --show-only templates/gateway-paths-lan-only.yaml 2>&1 >/dev/null) && fail "paths policy rendered with the gateway disabled"
echo "$err" | grep -q 'could not find template' || fail "unexpected error: $err"
err=$(mesh --set apiRoots=null --set 'gatewayLanOnly.paths={/x*}' --set 'gatewayLanOnly.allowedCidrs=null' 2>&1 >/dev/null) \
  && fail "paths without allowedCidrs rendered"
echo "$err" | grep -q 'allowedCidrs must list at least one range when gatewayLanOnly.paths' || fail "unexpected error: $err"
paths=$(mesh --set 'gatewayLanOnly.paths={/api/masi/mcp*}' --show-only templates/gateway-paths-lan-only.yaml)
echo "$paths" | grep -q "gateway-name: $gw\$" || fail "paths policy does not select Gateway $gw"
echo "$paths" | grep -q 'hosts:' && fail "paths policy is bound to hosts: it must deny the paths on every host"
lan_only_shape "$paths" paths || fail "paths policy is not one DENY of its paths from outside the allowed ranges"
# each request decided as Istio would - a listed path from outside the ranges denied; the same from inside, or another
# path (another service's, a repository named mcp), answered
python3 - "$paths" <<'PY_PATHS' || fail "paths policy decides a request wrongly"
import ipaddress, sys, yaml
rule = yaml.safe_load(sys.argv[1])["spec"]["rules"][0]
pats, cidrs = rule["to"][0]["operation"]["paths"], rule["from"][0]["source"]["notRemoteIpBlocks"]
m = lambda p: any(p.startswith(x[:-1]) if x.endswith("*") else p.endswith(x[1:]) if x.startswith("*") else p == x for x in pats)
inside = lambda ip: any(ipaddress.ip_address(ip) in ipaddress.ip_network(c) for c in cidrs)
want = {("/api/masi/mcp", "203.0.113.9"): True, ("/api/masi/mcp/", "192.0.2.7"): True,
        ("/api/masi/mcp", "10.1.2.3"): False, ("/api/masi/jobs", "203.0.113.9"): False,
        ("/api/mcp", "203.0.113.9"): False, ("/schnappy/mcp", "203.0.113.9"): False}
bad = {k: w for k, w in want.items() if (m(k[0]) and not inside(k[1])) != w}
print(bad or "ok")
sys.exit(1 if bad else 0)
PY_PATHS

# --- schnappy-mesh: no actuator through the gateway but health --------------------------------
act=$(mesh --show-only templates/gateway-actuator-deny.yaml)
echo "$act" | grep -q '^  action: DENY$' || fail "actuator policy is not a DENY"
echo "$act" | grep -q "gateway-name: $gw\$" || fail "actuator policy does not select Gateway $gw"
echo "$act" | grep -qE 'hosts:|from:' && fail "actuator policy is bound to hosts or sources: it must deny every caller on every host"
# every root a route serves an app under (a backend on 8080, the site's / aside) is covered, and its health left open
roots=$(mesh --show-only templates/httproutes.yaml | awk '/PathPrefix, value: \/api/ { sub(/.*value: /, ""); sub(/ }.*/, ""); print }')
[ -n "$roots" ] || fail "no /api route prefix read from httproutes.yaml"
for p in $roots; do
  case $p in /api/auth|/api/captcha|/api/user|/api/permissions|/api/realtime) continue ;; esac  # admin's paths (its context /api: its actuator is /api/actuator, which routes to monitor's, covered)
  echo "$act" | grep -q "^              - \"$p/actuator\*\"\$" || fail "actuator policy does not cover $p/actuator"
  echo "$act" | grep -q "^              - \"$p/actuator/health\"\$" || fail "actuator policy does not leave $p/actuator/health open"
  echo "$act" | grep -q "^              - \"$p/actuator/health/\*\"\$" || fail "actuator policy does not leave $p/actuator/health/ open"
done
# the policy as Istio applies it (python3 + py3-yaml: the step adds them): denied where a path matches a "paths" entry
# and no "notPaths" one - exact, prefix (x*) or suffix (*x)
python3 - "$act" <<'PY_ACTUATOR' || fail "actuator policy decides a path wrongly"
import sys, yaml
op = yaml.safe_load(sys.argv[1])["spec"]["rules"][0]["to"][0]["operation"]
m = lambda pats, p: any(p.startswith(x[:-1]) if x.endswith("*") else p.endswith(x[1:]) if x.startswith("*") else p == x for x in pats)
denied = lambda p: m(op["paths"], p) and not m(op.get("notPaths", []), p)
want = {"/api/masi/actuator/prometheus": True, "/api/actuator/prometheus": True, "/api/masi/actuator/env": True,
        "/api/chat/actuator": True, "/api/actuator/healthz": True, "/api/actuator/health/readiness": False,
        "/api/actuator/health": False, "/api/masi/actuator/health/liveness": False, "/api/masi/jobs": False,
        "/api/monitors": False}
bad = {p: denied(p) for p, w in want.items() if denied(p) != w}
print(bad or "ok")
sys.exit(1 if bad else 0)
PY_ACTUATOR

# --- schnappy-observability: Prometheus route ----------------------------------------------
obs() {
  helm template t helm/schnappy-observability/ --set gateway.enabled=true --set gateway.name=gw \
    --set gateway.namespace=ns --set gateway.hosts.prometheus=p.example "$@"
}
route=$(obs --set gateway.prometheusService=prom-svc --show-only templates/httproutes.yaml)
echo "$route" | grep -q 'name: prom-svc$' || fail "Prometheus route does not target the given Service"
echo "$route" | grep -q 'value: /-/quit }$' || fail "Prometheus route does not block /-/quit"
echo "$route" | grep -q 'value: /-/reload }$' || fail "Prometheus route does not block /-/reload"

err=$(obs 2>&1 >/dev/null) && fail "Prometheus host without prometheusService rendered"
echo "$err" | grep -q 'gateway.prometheusService is required' || fail "unexpected error: $err"

# --- schnappy-observability: LAN-only probe + alert ----------------------------------------
probe='--set prometheus.enabled=true --set alertmanager.enabled=true --set prometheus.lanOnlyProbeUrls={https://a.example/-/ready}'
# shellcheck disable=SC2086
monitors=$(helm template t helm/schnappy-observability/ $probe --show-only templates/infra-monitors.yaml)
echo "$monitors" | grep -q 'module: http_403_lan_only$' || fail "LAN-only Probe not rendered"
echo "$monitors" | grep -q -- '- https://a.example/-/ready$' || fail "LAN-only Probe lost its target"
# shellcheck disable=SC2086
bb403=$(helm template t helm/schnappy-observability/ $probe --show-only templates/blackbox-exporter.yaml | grep -A10 'http_403_lan_only:')
echo "$bb403" | grep -q 'valid_status_codes: \[403\]' || fail "blackbox module does not require 403"
# the gateway's own 403 (Envoy's RBAC body), never a service's
echo "$bb403" | grep -q 'fail_if_body_not_matches_regexp: \["RBAC: access denied"\]' \
  || fail "blackbox module does not require the gateway's RBAC body"
# shellcheck disable=SC2086
helm template t helm/schnappy-observability/ $probe --show-only templates/prometheus-rules.yaml \
  | grep -q 'alert: LanOnlyHostReachable$' || fail "LanOnlyHostReachable rule not rendered"

# --- schnappy-observability: kube-state-metrics reads CloudNativePG's Cluster status (the Postgres backup alerts) ----
# Postgres' backups are CNPG's (no Job, nothing scraped its pods' 9187 - meshed): its Cluster's conditions
# (ContinuousArchiving, LastBackupSucceeded) and last successful backup, as metrics, are what the alerts read
ksmobs() { helm template t helm/schnappy-observability/ --set prometheus.enabled=true --set kubeStateMetrics.enabled=true "$@"; }
ksmdep=$(ksmobs --show-only templates/kube-state-metrics-deployment.yaml)
crsfile=$(echo "$ksmdep" | sed -n "s/.*--custom-resource-state-config-file=\([^']*\).*/\1/p")
[ -n "$crsfile" ] || fail "kube-state-metrics loads no custom resource state config"
echo "$ksmdep" | grep -q "mountPath: $(dirname "$crsfile")$" || fail "the custom resource config is not mounted at $(dirname "$crsfile")"
echo "$ksmdep" | grep -q 'checksum/custom-resources:' || fail "kube-state-metrics does not restart for a change of its custom resource config"
crs=$(ksmobs --show-only templates/kube-state-metrics-custom-resources.yaml)
echo "$crs" | grep -q 'kind: Cluster' && echo "$crs" | grep -q 'group: postgresql.cnpg.io' \
  || fail "the custom resource config does not read CNPG's Cluster"
for m in condition last_successful_backup_timestamp_seconds; do
  echo "$crs" | grep -q "name: $m$" || fail "no cnpg_cluster_$m metric"
done
# the backup store's series (PostgresBackupNeverSucceeded's): the Cluster's Barman Cloud plugin entry, by kube-state-metrics'
# list lookup ("[key=value]") on the very name schnappy-data gives it, its labels that entry's ObjectStore and archive -
# both rendered there (an info series with no label from its path is not emitted). The in-tree
# spec.backup.barmanObjectStore until the plugin: a lookup on any other name, or any other path, reads nothing
helm template t helm/schnappy-data/ --set postgres.password=x --set cnpg.enabled=true --set cnpg.backup=true \
  --show-only templates/cnpg-cluster.yaml > .ci-out/ksm-store-cluster.yaml || fail "schnappy-data's Cluster with backups did not render"
echo "$crs" > .ci-out/ksm-store-crs.yaml
python3 - .ci-out/ksm-store-crs.yaml .ci-out/ksm-store-cluster.yaml <<'PY_KSM_STORE' || fail "kube-state-metrics' backup store series is not the plugin entry's (said above)"
import sys, yaml
def need(ok, why):  # an explicit exit: an assert would be stripped under PYTHONOPTIMIZE
    if not ok:
        sys.exit(why)
crs = yaml.safe_load(yaml.safe_load(open(sys.argv[1]))["data"]["custom-resources.yaml"])
cluster = yaml.safe_load(open(sys.argv[2]))
res = [r for r in crs["spec"]["resources"]
       if r["groupVersionKind"] == {"group": "postgresql.cnpg.io", "version": "v1", "kind": "Cluster"}]
need(len(res) == 1, "the config's CNPG Cluster resources: %d" % len(res))
store = [m for m in res[0]["metrics"] if m["name"] == "backup_store_info"]
need(len(store) == 1 and store[0]["each"].get("type") == "Info", "backup_store_info: %s" % store)
info = store[0]["each"]["info"]
plugins = cluster["spec"].get("plugins") or []
need(len(plugins) == 1, "schnappy-data's Cluster plugins: %s" % plugins)
want = ["spec", "plugins", "[name=%s]" % plugins[0]["name"]]
need(info.get("path") == want, "backup_store_info's path %s, not the Cluster's plugin entry %s" % (info.get("path"), want))
labels = info.get("labelsFromPath") or {}
need(labels == {"object_store": ["parameters", "barmanObjectName"], "server_name": ["parameters", "serverName"]},
     "backup_store_info's labels: %s" % labels)
params = plugins[0].get("parameters") or {}
need(params.get("barmanObjectName") and params.get("serverName"), "the plugin entry's parameters: %s" % params)
PY_KSM_STORE
ksmobs --show-only templates/kube-state-metrics-rbac.yaml | awk '/apiGroups: \["postgresql.cnpg.io"\]/ {g=1} g && /- clusters/ {print "ok"; exit}' \
  | grep -q ok || fail "kube-state-metrics may not list CNPG's Clusters"
# each archive's last backup, the plugin's record (CloudNativePG sets no Cluster status.lastSuccessfulBackup for a plugin's
# backups): the ObjectStores' serverRecoveryWindow, a series per entry - labelled as the backup store's series are, and
# read by PostgresBackupMissed and PostgresBackupNeverSucceeded joined on exactly those labels; kube-state-metrics may
# list and watch ObjectStores (without it the series are gone: every store-having cluster NeverSucceeded a day later)
ksmobs --show-only templates/kube-state-metrics-rbac.yaml > .ci-out/ksm-rbac.yaml || fail "kube-state-metrics' RBAC did not render"
ksmobs --set alertmanager.enabled=true --show-only templates/prometheus-rules.yaml > .ci-out/ksm-rules.yaml \
  || fail "the observability rules did not render"
python3 - .ci-out/ksm-store-crs.yaml .ci-out/ksm-rbac.yaml .ci-out/ksm-rules.yaml <<'PY_KSM_OBJECTSTORE' || fail "the ObjectStores' backup series, their RBAC or the alerts reading them are not as above (said above)"
import re, sys, yaml
def need(ok, why):  # an explicit exit: an assert would be stripped under PYTHONOPTIMIZE
    if not ok:
        sys.exit(why)
crs = yaml.safe_load(yaml.safe_load(open(sys.argv[1]))["data"]["custom-resources.yaml"])
gvk = lambda kind, group: [r for r in crs["spec"]["resources"]
                           if r["groupVersionKind"] == {"group": group, "version": "v1", "kind": kind}]
res = gvk("ObjectStore", "barmancloud.cnpg.io")
need(len(res) == 1, "the config's barmancloud.cnpg.io/v1 ObjectStore resources: %d" % len(res))
need(res[0].get("labelsFromPath") == {"namespace": ["metadata", "namespace"], "object_store": ["metadata", "name"]},
     "the ObjectStore's labels: %s" % res[0].get("labelsFromPath"))
last = [m for m in res[0]["metrics"] if m["name"] == "last_successful_backup_timestamp_seconds"]
need(len(last) == 1 and last[0]["each"].get("type") == "Gauge", "the ObjectStore's last backup metric: %s" % last)
g = last[0]["each"]["gauge"]
need(g.get("path") == ["status", "serverRecoveryWindow"] and g.get("labelFromKey") == "server_name"
     and g.get("valueFrom") == ["lastSuccessfulBackupTime"],
     "the gauge: a series per serverRecoveryWindow entry, server_name its key, lastSuccessfulBackupTime its value - %s" % g)
name = res[0]["metricNamePrefix"] + "_" + last[0]["name"]
# the join's labels: the gauge's (its resource's labels and its key's) and the store info's, the same three
gauge_labels = set(res[0]["labelsFromPath"]) | {g["labelFromKey"]}
store = [m for m in gvk("Cluster", "postgresql.cnpg.io")[0]["metrics"] if m["name"] == "backup_store_info"][0]
store_labels = set(gvk("Cluster", "postgresql.cnpg.io")[0]["labelsFromPath"]) | set(store["each"]["info"]["labelsFromPath"])
join = {"namespace", "object_store", "server_name"}
need(join <= gauge_labels and join <= store_labels, "the join's labels %s: the gauge has %s, the store %s" % (join, gauge_labels, store_labels))
rules = {r["alert"]: " ".join(r["expr"].split()) for grp in yaml.safe_load(open(sys.argv[3]))["spec"]["groups"]
         for r in grp["rules"] if "alert" in r}
on = r"on \(namespace, object_store, server_name\)"
need(re.search(r"max without \(instance, pod\) \(%s\) \* %s group_right max without \(instance, pod\) \(cnpg_cluster_backup_store_info\)"
               % (name, on), rules["PostgresBackupMissed"]),
     "PostgresBackupMissed does not join %s to the store by namespace, object_store and server_name: %s" % (name, rules["PostgresBackupMissed"]))
need(re.search(r"cnpg_cluster_backup_store_info\) unless %s %s$" % (on, name), rules["PostgresBackupNeverSucceeded"]),
     "PostgresBackupNeverSucceeded is not the store unless %s by those labels: %s" % (name, rules["PostgresBackupNeverSucceeded"]))
need(not [a for a, e in rules.items() if "cnpg_cluster_last_successful_backup_timestamp_seconds" in e],
     "a rule still reads the Cluster's status.lastSuccessfulBackup (not set for a plugin's backups): %s"
     % [a for a, e in rules.items() if "cnpg_cluster_last_successful_backup_timestamp_seconds" in e])
role = [d for d in yaml.safe_load_all(open(sys.argv[2])) if d and d.get("kind") == "ClusterRole"]
need(len(role) == 1, "kube-state-metrics' ClusterRoles: %d" % len(role))
need([r for r in role[0]["rules"] if r.get("apiGroups") == ["barmancloud.cnpg.io"] and "objectstores" in r.get("resources", [])
      and {"list", "watch"} <= set(r.get("verbs", []))], "kube-state-metrics may not list and watch barmancloud.cnpg.io objectstores")
PY_KSM_OBJECTSTORE
# schnappy-data's Postgres backup alerts matched postgres-backup Jobs that do not exist: gone, the CNPG ones instead
helm template t helm/schnappy-data/ --set alerts.enabled=true --set cnpg.enabled=true --set cnpg.backup.enabled=true \
  --set postgres.password=x 2>/dev/null | grep -q 'alert: PostgresBackup' && fail "schnappy-data still alerts on postgres-backup Jobs"

# --- schnappy-observability + schnappy-sonarqube: no PVC pruned ---------------------------------------------------
# these PVCs are the charts' own (no StatefulSet's claim), on local-path whose volumes go with their claim: should
# either Argo application ever prune (neither does today - infra's no-prune check), a render that dropped one (a
# condition flipped in an upgrade) would delete Grafana's database, Mimir's blocks, SonarQube's data. Argo leaves each
# PVC alone - not pruned, nor deleted with its application.
pvcs() {  # pvcs <chart> <args...>: each PVC rendered, "<name> <its sync-options>"; a failed render fails the check
  c=$1; shift
  r=$(helm template t "helm/$c" "$@") || fail "$c did not render"
  echo "$r" | awk '/^kind: / {k = $2} /^---/ {k = ""}
    k == "PersistentVolumeClaim" && /^  name: / {n = $2}
    k == "PersistentVolumeClaim" && /argocd.argoproj.io\/sync-options:/ {o = $2}
    k == "PersistentVolumeClaim" && /^spec:/ && n {print n, o; n = ""; o = ""}'
}
pvc_all=$(pvcs schnappy-observability --set prometheus.enabled=true --set grafana.enabled=true \
  --set grafana.adminPassword=x --set mimir.enabled=true --set tempo.enabled=true --set alertmanager.enabled=true \
  --set pushgateway.enabled=true; pvcs schnappy-sonarqube --set sonarqube.enabled=true --set vault.secretsEnabled=true)
[ "$(echo "$pvc_all" | grep -c .)" -ge 6 ] || fail "fewer PVCs rendered than the six these charts own: $pvc_all"
echo "$pvc_all" | grep -v ' "\?Prune=false,Delete=false"\?$' | grep . && fail "a PVC Argo may prune or delete (above)"

# --- the stateful charts: a Deployment on a PersistentVolumeClaim replaced, never rolled ----------------------------
# One replica on a local-path volume: RollingUpdate starts the new pod beside the old one on the same directory - two
# versions on one store (versitygw's multipart lock is per process; Mimir's, Grafana's, SonarQube's data the same).
# Valkey too: no volume, but two behind one Service miss Centrifugo's publications for a moment. schnappy-data,
# -observability and -sonarqube hold every such Deployment; each renders with its stateful parts on, into its own file,
# so a chart that fails to render fails here. The set is exact: one that drops out, or a new one on a PVC, is named.
helm template t helm/schnappy-data --set s3gw.enabled=true --set s3gw.storage.size=1Gi --set s3gw.existingSecret=s3 \
  --set valkey.enabled=true > .ci-out/recreate-data.yaml || fail "schnappy-data did not render"
helm template t helm/schnappy-observability --set grafana.enabled=true --set grafana.adminPassword=x \
  --set mimir.enabled=true --set tempo.enabled=true --set alertmanager.enabled=true --set pushgateway.enabled=true \
  --set prometheus.enabled=true > .ci-out/recreate-obs.yaml || fail "schnappy-observability did not render"
helm template t helm/schnappy-sonarqube --set sonarqube.enabled=true --set vault.secretsEnabled=true \
  > .ci-out/recreate-sonar.yaml || fail "schnappy-sonarqube did not render"
python3 - .ci-out/recreate-data.yaml .ci-out/recreate-obs.yaml .ci-out/recreate-sonar.yaml > .ci-out/recreate.txt \
  <<'PY_RECREATE' || fail "the rendered Deployments could not be read"
import sys, yaml
for f in sys.argv[1:]:
    for d in yaml.safe_load_all(open(f)):
        if not d or d.get("kind") != "Deployment":
            continue
        pod = d["spec"]["template"]["spec"]
        pvc = any("persistentVolumeClaim" in (v or {}) for v in pod.get("volumes") or [])
        name = d["metadata"]["name"]
        if pvc or name == "t-schnappy-valkey":
            print(name, (d["spec"].get("strategy") or {}).get("type") or "RollingUpdate")
PY_RECREATE
want="t-schnappy-alertmanager t-schnappy-apt-cache t-schnappy-grafana t-schnappy-mimir t-schnappy-pushgateway \
t-schnappy-s3gw t-schnappy-sonarqube t-schnappy-tempo t-schnappy-valkey"
got=$(awk '{print $1}' .ci-out/recreate.txt | sort | tr '\n' ' ' | sed 's/ $//')
[ "$got" = "$want" ] || fail "the Deployments on a PVC (and Valkey) are not the expected set - want: $want; rendered: $got"
awk '$2 != "Recreate"' .ci-out/recreate.txt | grep . && fail "a Deployment on a PVC (or Valkey) that rolls instead of being replaced (above)"

# --- schnappy-observability: Grafana's ClickHouse plugin at a pinned version ----------------------------------------
# unversioned, each Grafana got the newest at its first start and kept it on its volume: production 4.22.0, a copy
# built later 4.22.1 - the full run proved a plugin production does not run
gfplug=$(helm template t helm/schnappy-observability/ --set grafana.enabled=true --set grafana.adminPassword=x \
  --set clickhouse.enabled=true --set clickhouse.installGrafanaPlugin=true --show-only templates/grafana-deployment.yaml \
  | awk '/name: GF_INSTALL_PLUGINS/ {getline; print; exit}')
echo "$gfplug" | grep -Eq 'value: "?grafana-clickhouse-datasource [0-9]+\.[0-9]+\.[0-9]+"?$' \
  || fail "Grafana's ClickHouse plugin not pinned: $gfplug"

# --- schnappy-observability: ClickHouse's first start on a new release is not killed by its liveness probe ---------
# liveness (30 s + 3 x 30 s) killed a ClickHouse whose start took 2 minutes - a new release's first start loads every
# table's parts (53 GB on ten); a startup probe gives it 10 minutes before liveness counts
chss=$(helm template t helm/schnappy-observability/ --set clickhouse.enabled=true --show-only templates/clickhouse-statefulset.yaml)
chsp=$(echo "$chss" | awk '/^          startupProbe:/ {s=1; next} s && /^          [a-z]/ {exit} s')
echo "$chsp" | grep -q 'path: /ping' || fail "ClickHouse has no startup probe on /ping"
chper=$(echo "$chsp" | sed -n 's/.*periodSeconds: \([0-9]*\).*/\1/p'); chfail=$(echo "$chsp" | sed -n 's/.*failureThreshold: \([0-9]*\).*/\1/p')
[ -n "$chper" ] && [ -n "$chfail" ] && [ $((chper * chfail)) -ge 600 ] \
  || fail "ClickHouse's startup probe allows less than 10 minutes (${chper:-?} s x ${chfail:-?})"

# --- schnappy-observability: ClickHouse's own logs are kept 14 days, not for ever -----------------------------------
# without a TTL the system.*_log tables grew without end: 52 GB on ten (2026-10-16) beside 2.5 GB of pod logs - every
# backup copied it and a new release's first start loaded it. Each table ClickHouse writes on ten, by name
chcfg=$(helm template t helm/schnappy-observability/ --set clickhouse.enabled=true --show-only templates/clickhouse-configmap.yaml)
for log in query_log part_log trace_log metric_log asynchronous_metric_log processors_profile_log text_log error_log; do
  ttl=$(echo "$chcfg" | awk -v t="$log" '$0 ~ "<"t">" {s=1} s && /<ttl>/ {print; exit} $0 ~ "</"t">" {s=0}')
  echo "$ttl" | grep -Eq '<ttl>event_date \+ INTERVAL 14 DAY DELETE</ttl>' || fail "system.$log has no 14-day TTL: ${ttl:-none}"
done

# --- schnappy-observability: a failed build mails somebody only when it is main's ---------------------------------
# shellcheck disable=SC2086
helm template t helm/schnappy-observability/ $probe --show-only templates/prometheus-rules.yaml \
  | awk '/alert: WoodpeckerBuildFailed$/ {s=1; print; next} s && /- alert:/ {exit} s' | grep -v '^ *#' > .ci-out/build-failed.rule || true
grep -q 'woodpecker_step_failures_total{workflow=~"cd|depcheck|pitest", type!="service"}' .ci-out/build-failed.rule || fail "WoodpeckerBuildFailed no longer watches the cd workflow and the nightly depcheck and pitest"
# woodpecker_pipeline_count counts every pull request as main: never the signal - only the gate after "and on (repo)", a
# step failure paging only beside a rise in its repo's FAILED pipelines (a pipeline cancel-previous killed is no failure)
awk '/and on \(repo\)/ {exit} {print}' .ci-out/build-failed.rule | grep -q 'woodpecker_pipeline_count' \
  && fail "WoodpeckerBuildFailed's signal is woodpecker_pipeline_count, which counts every pull request as main (it may only gate the step failures)"
# ...and only main's: platform, infra and ops run ci on every branch push, and a red branch pipeline carries its own branch
awk '/and on \(repo\)/ {s=1} s' .ci-out/build-failed.rule | grep -q 'woodpecker_pipeline_count{status="failure", branch="main"}' \
  || fail "WoodpeckerBuildFailed no longer gates a step failure on its repo's failed pipelines ON MAIN: a killed pipeline (cancel-previous) or a red branch pages"
grep -q 'workflow="ci", type!="service", repo=~"schnappy/(platform|infra|ops)"' .ci-out/build-failed.rule || fail "the ci workflow of platform, infra and ops (main's merge commits) is no longer watched"

# --- schnappy-observability: no alert reaches the LLM agents unless somebody switches that on ------------------------
am='--set prometheus.enabled=true --set alertmanager.enabled=true --set alertmanager.alertEmailTo=ops@example.org'
# shellcheck disable=SC2086
routes=$(helm template t helm/schnappy-observability/ $am --show-only templates/alertmanager-configmap.yaml | awk '/^    route:/,/^    receivers:/')
echo "$routes" | grep -q 'receiver: kagent-investigate' && fail "critical alerts are routed to kagent by default"
echo "$routes" | grep -q 'severity: critical' || fail "the human route for critical alerts is gone"
# shellcheck disable=SC2086
helm template t helm/schnappy-observability/ $am --set alertmanager.kagentInvestigate.enabled=true --show-only templates/alertmanager-configmap.yaml \
  | awk '/^    route:/,/^    receivers:/' | grep -q 'receiver: kagent-investigate' || fail "the kagent route cannot be switched on"
# the upgrade cycle's notices: their own route to a receiver mailing the same address, once, no
# "resolved" mail - a critical one (a one-way change failed) keeps the critical route's hourly repeat
echo "$routes" | grep -A2 'alertname: UpgradeCycle' | grep -q 'receiver: email-notice' || fail "the upgrade cycle's notices lost their route"
# shellcheck disable=SC2086
helm template t helm/schnappy-observability/ $am --show-only templates/alertmanager-configmap.yaml \
  | awk '/- name: email-notice/ {n=1} n && /^    [a-z]/ {exit} n' | grep -q 'send_resolved: false' \
  || fail "the notices' receiver sends a resolved mail (or is gone)"

# --- schnappy-observability: Fluent Bit keeps its place and its buffer across a roll --------------------------------
# with stateHostPath tail's positions (its DB) and the filesystem buffer live on the node's disk: on an emptyDir every
# roll started at the files' ends (lines written while it rolled never shipped) and lost each chunk not yet sent.
# retryLimit no_limits keeps a chunk while ClickHouse is down (a restart on an upgrade outlasts 5 tries), bufferLimit
# bounds it on disk; readFromHead reads a file new while Fluent Bit was down from its start - only with the positions
# kept, or every file would ship again.
fbobs() { helm template t helm/schnappy-observability/ --set fluentbit.enabled=true --set clickhouse.enabled=true "$@"; }
fbkept='--set fluentbit.stateHostPath=/var/lib/fluent-bit --set fluentbit.retryLimit=no_limits --set fluentbit.bufferLimit=512M --set fluentbit.readFromHead=true'
fbdb() { fbobs "$@" --show-only templates/fluentbit-daemonset.yaml | awk '/^      volumes:/ {v=1} v && /- name: db$/ {d=1; next} d && /^        - name:|^      [a-z]/ {exit} d'; }
fbout() { fbobs "$@" --show-only templates/fluentbit-configmap.yaml | awk '/\[OUTPUT\]/ {o=1} o && /^  [a-z]/ {exit} o'; }
fbtail() { fbobs "$@" --show-only templates/fluentbit-configmap.yaml | awk '/\[INPUT\]/ {i=1} i && /^ *$/ {exit} i'; }
# shellcheck disable=SC2086
fbvol=$(fbdb $fbkept)
[ "$(echo "$fbvol" | grep -c .)" = 3 ] && echo "$fbvol" | grep -q '^          hostPath:$' \
  && echo "$fbvol" | grep -q '^            path: /var/lib/fluent-bit$' && echo "$fbvol" | grep -q '^            type: DirectoryOrCreate$' \
  || fail "Fluent Bit's DB and buffer not in the node's directory: $fbvol"
[ "$(fbdb)" = '          emptyDir: {}' ] || fail "Fluent Bit's DB without stateHostPath is not an emptyDir: $(fbdb)"
# shellcheck disable=SC2086
fbo=$(fbout $fbkept)
echo "$fbo" | grep -Eq '^ +Retry_Limit +no_limits$' || fail "Fluent Bit's ClickHouse output does not take retryLimit"
echo "$fbo" | grep -Eq '^ +storage\.total_limit_size +512M$' || fail "Fluent Bit's buffer for ClickHouse does not take bufferLimit"
fbout | grep -Eq '^ +storage\.total_limit_size' && fail "Fluent Bit's buffer bounded with no bufferLimit"
# shellcheck disable=SC2086
fbtail $fbkept | grep -Eq '^ +Read_from_Head +On$' || fail "Fluent Bit does not take readFromHead"
fbtail | grep -Eqi 'Read_from_Head' && fail "Fluent Bit reads from the head with readFromHead off"
err=$(fbobs --set fluentbit.readFromHead=true 2>&1 >/dev/null) && fail "readFromHead without stateHostPath rendered"
echo "$err" | grep -q 'fluentbit.readFromHead needs fluentbit.stateHostPath' || fail "unexpected error: $err"
# nothing of ClickHouse's pod or fluent-bit's goes into ClickHouse (2026-12-03 their flood, while it refused inserts,
# evicted every pod's logs from the buffer): their files left out by the tail input's Exclude_Path - both pods' files
# (main containers and sidecars), only theirs, in the release's namespace - and no filter on the kubernetes metadata
# (empty while the API is unreachable, such a filter lets all through)
# an explicit namespace: without one helm takes the CI pod's own (woodpecker), not default
fbep=$(fbtail --namespace t-ns | sed -n 's/^ *Exclude_Path *//p')
printf '%s\n' "$fbep" | python3 -c '
import fnmatch, sys
pats = sys.stdin.read().strip().split(",")
h = "0123456789abcdef" * 4
d = "/var/log/containers/"
out = [d + n + "-" + h + ".log" for n in ("t-schnappy-clickhouse-0_t-ns_clickhouse", "t-schnappy-clickhouse-0_t-ns_istio-proxy",
       "t-schnappy-fluentbit-kqx4n_t-ns_fluent-bit", "t-schnappy-fluentbit-kqx4n_t-ns_istio-proxy")]
kept = [d + n + "-" + h + ".log" for n in ("t-schnappy-clickhouse-backup-29937735-pz9d9_t-ns_clickhouse-backup",
        "t-schnappy-clickhouse-backup-prune-29937720-fwfff_t-ns_istio-proxy", "t-schnappy-clickhouse-init-4rnkm_t-ns_init",
        "t-schnappy-masi-659f7575bf-5gtqz_t-ns_masi", "other-clickhouse-0_t-ns_clickhouse", "t-schnappy-clickhouse-0_other_clickhouse")]
bad = [f for f in out if not any(fnmatch.fnmatchcase(f, p) for p in pats)] + [f for f in kept if any(fnmatch.fnmatchcase(f, p) for p in pats)]
sys.exit("wrongly read or left out: %s (Exclude_Path %s)" % (bad, pats) if bad else 0)' \
  || fail "Fluent Bit's Exclude_Path does not leave out exactly ClickHouse's and fluent-bit's pods' files"
fbobs --show-only templates/fluentbit-configmap.yaml | grep -Eq '^ +Exclude +.*(clickhouse|fluent-?bit)' \
  && fail "Fluent Bit filters its own and ClickHouse's lines by metadata again - Exclude_Path is the one that holds without it"
# one insert per flush (each file's tag kept its own chunk: 3.4 inserts/s of ~2 rows - as many ClickHouse parts): the
# last filter re-tags every record to kube.podlogs, keyed on `message` (the rename before it makes it), its emitter on
# the filesystem like the inputs; every filter matches the files' own tags only (a re-tagged record must not run
# through them again); the one http output's kube.* takes both - a record the rule misses still ships, and a revert
# keeps the queued kube.podlogs chunks routed. fluent-bit's Match is a wildcard: fnmatch reads it the same
fbobs --show-only templates/fluentbit-configmap.yaml | python3 -c '
import fnmatch, re, sys, yaml
conf = yaml.safe_load(sys.stdin.read())["data"]["fluent-bit.conf"]
blocks = []
for b in re.split(r"(?m)^(?=\s*\[)", conf):
    lines = [l.strip() for l in b.strip().splitlines() if l.strip() and not l.strip().startswith("#")]
    if lines:
        blocks.append((lines[0], [tuple((l.split(None, 1) + [""])[:2]) for l in lines[1:]]))
get = lambda kv, k: [v for kk, v in kv if kk.lower() == k.lower()]
takes = lambda kv, tag: any(fnmatch.fnmatchcase(tag, m) for m in get(kv, "Match")) or any(re.match(m, tag) for m in get(kv, "Match_Regex"))
FILE, RETAG = "kube.var.log.containers.app-0_ns_c-0123abcd.log", "kube.podlogs"
filters = [kv for h, kv in blocks if h == "[FILTER]"]
errs = []
last = filters[-1]
if get(last, "Name") != ["rewrite_tag"]: errs.append("the last filter is %s, not rewrite_tag" % get(last, "Name"))
rule = (get(last, "Rule") or [""])[0].split()
if rule != ["$message", ".*", RETAG, "false"]: errs.append("rule %s" % rule)
if get(last, "Emitter_Storage.type") != ["filesystem"]: errs.append("emitter storage %s" % get(last, "Emitter_Storage.type"))
again = [get(kv, "Name") for kv in filters if takes(kv, RETAG)]
if again: errs.append("filters that would run again on re-tagged records: %s" % again)
missed = [get(kv, "Name") for kv in filters if not takes(kv, FILE)]
if missed: errs.append("filters not taking a file record: %s" % missed)
rename = [i for i, kv in enumerate(filters) if get(kv, "Name") == ["modify"] and any(r.split()[:2] == ["log", "message"] for r in get(kv, "Rename"))]
if not rename or rename[0] >= len(filters) - 1: errs.append("no rename of log to message before the re-tag")
outs = [kv for h, kv in blocks if h == "[OUTPUT]"]
http = [kv for kv in outs if get(kv, "Name") == ["http"]]
if len(http) != 1: errs.append("%d http outputs (one: a second would send every row twice)" % len(http))
elif not (takes(http[0], RETAG) and takes(http[0], FILE)): errs.append("the http output does not take both %s and a file tag" % RETAG)
others = [get(kv, "Name") for kv in outs if kv not in http and takes(kv, RETAG)]
if others: errs.append("other outputs take %s: %s" % (RETAG, others))
sys.exit("; ".join(errs) if errs else 0)' || fail "Fluent Bit's one-insert-per-flush chain is not as it must be"

# --- schnappy-observability: what the log alerts read stays readable --------------------------------------------------
# LogIngestStopped, PartlyRefused and Rejected read Istio's request metrics on fluent-bit's sidecar (reporter source)
# towards ClickHouse's Service; LogIngestBufferFilling and ClickHouseDetachedParts read fluent-bit's and ClickHouse's
# own metrics, which the same sidecars merge into 15020 from the pods' prometheus.io annotations (the istio-pods
# PodMonitor). So: fluent-bit's pod in the mesh - the namespace's istio.io/rev label injects it; nothing in its pod may
# opt out, and a host-network pod gets no sidecar - and ClickHouse's port 8123 named http, the port fluent-bit sends to
# (Istio takes the protocol from the name: renamed or unnamed it counts TCP bytes, istio_requests_total is gone and
# LogIngestStopped fires on a healthy ingest while the 4xx alert never can); each annotation the port and path the
# process serves; fluent-bit's output under the name the buffer alerts select; ClickHouse's heavy metrics on (the
# detached parts' count is one, absent without them). And the DaemonSet's roll never runs two fluent-bits on one node:
# with stateHostPath both would share one buffer and one positions DB
obsall() { helm template t helm/schnappy-observability/ --namespace schnappy-infra --set fluentbit.enabled=true \
  --set clickhouse.enabled=true --set clickhouse.password=x --set prometheus.enabled=true --set alertmanager.enabled=true "$@"; }
obsall --show-only templates/fluentbit-daemonset.yaml --show-only templates/fluentbit-configmap.yaml \
  --show-only templates/clickhouse-service.yaml --show-only templates/clickhouse-statefulset.yaml \
  --show-only templates/clickhouse-configmap.yaml --show-only templates/prometheus-rules.yaml > .ci-out/log-metrics.yaml \
  || fail "the log stack did not render"
python3 - .ci-out/log-metrics.yaml <<'PY_LOG_METRICS' || fail "the log alerts' metrics are not wired as they must be (above)"
import re, sys, yaml
all_docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
docs = {d["kind"]: d for d in all_docs}
ds, svc, sts, rules = docs["DaemonSet"], docs["Service"], docs["StatefulSet"], docs["PrometheusRule"]
cms = [d for d in all_docs if d["kind"] == "ConfigMap"]
fbconf = next(c["data"]["fluent-bit.conf"] for c in cms if "fluent-bit.conf" in c["data"])
chconf = next(c["data"]["config.xml"] for c in cms if "config.xml" in c["data"])
errs = []
def conf(key):  # every value of a key in fluent-bit's config, comments aside
    return [m.group(1).strip() for m in re.finditer(r"(?im)^[ \t]*%s[ \t]+(.+)$" % re.escape(key), fbconf)]
pod = ds["spec"]["template"]
opt = {**(pod["metadata"].get("labels") or {}), **(pod["metadata"].get("annotations") or {})}.get("sidecar.istio.io/inject")
if opt not in (None, "true"):
    errs.append("fluent-bit's pod opts out of the sidecar (sidecar.istio.io/inject: %s)" % opt)
if pod["spec"].get("hostNetwork"):
    errs.append("fluent-bit's pod on the host network: no sidecar is injected")
ports = {p["port"]: p.get("name") for p in svc["spec"]["ports"]}
fbport = int((conf("Port") or ["0"])[0])
if ports.get(fbport) != "http":
    errs.append("ClickHouse's Service port %s (fluent-bit's) named %r, not http: %s" % (fbport, ports.get(fbport), ports))
us = ds["spec"].get("updateStrategy") or {}
if us.get("type") != "RollingUpdate" or (us.get("rollingUpdate") or {}).get("maxSurge") not in (0, "0", "0%"):
    errs.append("fluent-bit's DaemonSet may run two pods on a node in a roll (updateStrategy %s)" % us)
ann = pod["metadata"].get("annotations") or {}
if conf("HTTP_Server") != ["On"] or conf("storage.metrics") != ["On"]:
    errs.append("fluent-bit's HTTP_Server %s, storage.metrics %s - both On" % (conf("HTTP_Server"), conf("storage.metrics")))
want = {"prometheus.io/scrape": "true", "prometheus.io/port": (conf("HTTP_Port") or [None])[0],
        "prometheus.io/path": "/api/v2/metrics/prometheus"}
if {k: ann.get(k) for k in want} != want:
    errs.append("fluent-bit's annotations %s, not %s" % ({k: ann.get(k) for k in want}, want))
rtext = yaml.safe_dump(rules)
sel = set(re.findall(r'fluentbit_output_chunk_available_capacity_percent\{[^}]*name="([^"]+)"', rtext))
if not sel or sel != set(conf("Alias")):
    errs.append("the buffer alerts select name=%s, the output's Alias is %s" % (sorted(sel), conf("Alias")))
cann = sts["spec"]["template"]["metadata"].get("annotations") or {}
prom = re.search(r"<prometheus>(.*?)</prometheus>", chconf, re.S)
first = lambda pat: (re.search(pat, prom.group(1)) or [None, None])[1] if prom else None
cwant = {"prometheus.io/scrape": "true", "prometheus.io/port": first(r"<port>(\d+)</port>"),
         "prometheus.io/path": first(r"<endpoint>([^<]+)</endpoint>")}
if not prom or {k: cann.get(k) for k in cwant} != cwant:
    errs.append("ClickHouse's annotations %s, its <prometheus> serves %s" % ({k: cann.get(k) for k in cwant}, cwant))
if "<asynchronous_metrics_enable_heavy_metrics>1</asynchronous_metrics_enable_heavy_metrics>" not in chconf:
    errs.append("ClickHouse's heavy asynchronous metrics off: NumberOfDetachedParts is not served")
for e in errs:
    print("  " + e, file=sys.stderr)
sys.exit(1 if errs else 0)
PY_LOG_METRICS

# --- schnappy-observability: Tempo 2 stopped writes all it holds to the store ---------------------------------------
# any restart, and its replacement by the next major (Tempo 3): what Tempo 2 holds goes to the store first -
# Tempo 3 does not replay 2's WAL, and what arrived after the explicit flush before that merge was lost. Read by
# the key's path (its parents by indentation - a block scalar's lines too): an indentation grep passed the key moved
# under compactor:. The pod given the time to write it.
paths() {  # every "<parent>.<key> <value>" of YAML on stdin
  awk '/^ *[A-Za-z_][A-Za-z0-9_.-]*:/ {
    match($0, /^ */); ind = RLENGTH; key = substr($0, ind + 1); sub(/:.*/, "", key)
    for (i = ind; i <= 80; i++) delete st[i]
    st[ind] = key; p = ""
    for (j = 0; j < ind; j++) if (j in st) p = p st[j] "."
    v = $0; sub(/^[^:]*:[ ]*/, "", v)
    print p key " " v
  }'
}
# Tempo 2's config named (the chart's default is Tempo 3 since 2026-11-15): its flush on shutdown still rendered
tempo2() { helm template t helm/schnappy-observability/ --set tempo.enabled=true --set tempo.image=grafana/tempo:2.7.2 --show-only "templates/$1"; }
tempo2 tempo-configmap.yaml | paths | grep -qx 'data.tempo.yaml.ingester.flush_all_on_shutdown true' \
  || fail "Tempo 2 does not flush all it holds on shutdown"
tempo2 tempo-deployment.yaml | paths | grep -qx 'spec.template.spec.terminationGracePeriodSeconds 120' \
  || fail "Tempo's pod is not given 120 s to write what it holds when stopped"

# --- schnappy: masi + masi-browser ----------------------------------------------------------
# masi is off by default; enabled with its browser and both secrets, the render must carry the
# controls the plan names: they are the SSRF and cost boundaries. Assertions follow a value to
# where it is consumed (secret keys, ports, parallelism) rather than grepping for words.
masi=$(helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set vault.secretsEnabled=true \
  --set admin.enabled=true --set alerts.enabled=true --set smokeTest.enabled=true \
  --set masiService.enabled=true --set masiService.browser.enabled=true \
  --set masiService.browser.existingSecret=t-masi-browser \
  --set masiService.ai.existingSecret=t-ai-masi)
# one document by kind + name (resets at every `---`, so a same-named Service never leaks in)
doc() { echo "$masi" | awk -v k="$1" -v n="$2" '/^---/ { on = 0; k1 = 0 } $0 == "kind: " k { k1 = 1 } k1 && $0 == "  name: " n { on = 1; k1 = 0 } on'; }
# a top-level section of a doc (e.g. "  ingress:" up to the next 2-space key)
sect() { echo "$1" | awk -v h="$2" '$0 == "  " h ":" { on = 1; next } on && /^  [a-zA-Z]/ { exit } on'; }
# value of an env var in a container spec
envv() { echo "$1" | awk -v n="$2" '$0 == "            - name: " n { on = 1; next } on && /^            - name: / { exit } on && /^              value: / { sub(/^              value: /, ""); print; exit }'; }
# secret + key an env var reads from
envref() { echo "$1" | awk -v n="$2" '$0 == "            - name: " n { on = 1; next } on && /^            - name: / { exit } on && /^                  name: / { s = $2 } on && /^                  key: / { print s " " $2; exit }'; }

# MasiCostRate: unset, the threshold is the day budget (an hour spending a whole day = a cap failing); set, its own value
cost_rule() { helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set prometheus.enabled=true --set alerts.enabled=true \
  --set masiService.enabled=true "$@" --show-only templates/prometheus-rules.yaml | grep -A1 'alert: MasiCostRate' | grep 'expr:'; }
cost_rule --set masiService.ai.dailyBudgetUsd=4.00 | grep -q '\* 3600 > 4.00$' || fail "MasiCostRate does not default to the day budget"
cost_rule --set masiService.ai.dailyBudgetUsd=4.00 --set masiService.alerts.costRateUsdPerHour=2.5 | grep -q '\* 3600 > 2.5$' || fail "MasiCostRate ignores an explicit costRateUsdPerHour"
dep=$(doc Deployment t-schnappy-masi)
[ -n "$dep" ] || fail "masi Deployment not rendered"
[ "$(echo "$dep" | grep -c '^              path: /api/masi/actuator/health/')" = 3 ] || fail "masi startup/liveness/readiness probes do not all use the /api/masi context path"
echo "$dep" | grep -q 'prometheus.io/scrape: "true"' || fail "masi is not scraped (it would silently vanish from the alert regex)"
echo "$dep" | grep -q 'prometheus.io/path: "/api/masi/actuator/prometheus"' || fail "masi scrape path lost the context path"
for e in DB_NAME DB_USERNAME DB_PASSWORD; do [ "$(envref "$dep" $e)" = "t-schnappy-postgres-masi $e" ] || fail "masi $e does not read t-schnappy-postgres-masi/$e"; done
echo "$dep" | grep -q 'postgres-\(chess\|chat\|monitor\|admin\)' && fail "masi reads another service's postgres secret"
[ "$(envref "$dep" ANTHROPIC_API_KEY)" = "t-ai-masi ANTHROPIC_API_KEY" ] || fail "masi does not read ANTHROPIC_API_KEY from its own ai-masi secret"
echo "$dep" | grep -q 't-schnappy-ai$' && fail "masi must never read the shared ai secret"
[ "$(envref "$dep" MASI_BROWSER_TOKEN)" = "t-masi-browser TOKEN" ] || fail "masi does not read the browser token"
# the browser on its virtual screen by default (headless=false: DuckDuckGo's bot check refuses a headless one); headless
# on request, with no query
[ "$(envv "$dep" MASI_BROWSER_ENDPOINT)" = '"ws://t-schnappy-masi-browser:3000?headless=false"' ] || fail "masi browser endpoint wrong"
hl=$(helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set masiService.enabled=true --set masiService.browser.enabled=true \
  --set masiService.browser.existingSecret=t-masi-browser --set masiService.browser.headless=true \
  --show-only templates/masi-deployment.yaml)
[ "$(envv "$hl" MASI_BROWSER_ENDPOINT)" = '"ws://t-schnappy-masi-browser:3000"' ] || fail "masi browser endpoint not plain when headless"
[ "$(envv "$dep" PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD)" = '"1"' ] || fail "masi would try to download a browser"
[ "$(envv "$dep" SPRING_DATASOURCE_HIKARI_DATA-SOURCE-PROPERTIES)" = '"sslmode=require"' ] || fail "masi postgres connection not sslmode=require"
[ -n "$(envv "$dep" KEYCLOAK_JWKS_URI)" ] && [ -n "$(envv "$dep" KEYCLOAK_ISSUER)" ] || fail "masi lost its Keycloak JWT validation env"
echo "$dep" | grep -qi 'valkey\|redis' && fail "masi has no Valkey"
echo "$dep" | grep -q 'replicas: 1$' || fail "masi must run a single replica (in-memory scheduler)"
echo "$dep" | grep -q 'maxSurge: 0$' || fail "masi roll must not surge on the single node"
echo "$dep" | grep -q 'name: forgejo-registry$' || fail "masi lost its pull secret"
echo "$dep" | grep -q 'containerPort: 8080$' && [ "$(echo "$dep" | grep -c '^              port: 8080$')" = 3 ] || fail "masi probes/port are not all on 8080"
# no AI on/off in the deployment (operator 2026-12-14: AI on/off is masi's web UI setting): AI_ENABLED is never rendered,
# with a key or without; the key and the AI env come with the secret's name alone
echo "$dep" | grep -q 'name: AI_ENABLED$' && fail "masi renders AI_ENABLED: AI on/off is masi's own setting, never the deployment's"
noai=$(helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set masiService.enabled=true \
  --show-only templates/masi-deployment.yaml)
! echo "$noai" | grep -q 'ANTHROPIC_API_KEY\|name: AI_ENABLED$' || fail "AI env rendered without a key's secret"

es=$(doc ExternalSecret t-ai-masi)
echo "$es" | grep -q 'key: secret/data/schnappy/ai-masi$' && echo "$es" | grep -q 'property: api_key$' || fail "ai-masi ExternalSecret does not read <prefix>/ai-masi api_key"
echo "$es" | grep -q 'secretKey: ANTHROPIC_API_KEY$' && echo "$es" | grep -q '^    name: t-ai-masi$' || fail "ai-masi ExternalSecret does not write t-ai-masi/ANTHROPIC_API_KEY (what masi reads)"
bes=$(doc ExternalSecret t-masi-browser)
echo "$bes" | grep -q 'key: secret/data/schnappy/masi-browser$' && echo "$bes" | grep -q 'property: token$' && echo "$bes" | grep -q 'secretKey: TOKEN$' && echo "$bes" | grep -q '^    name: t-masi-browser$' \
  || fail "masi-browser ExternalSecret does not write t-masi-browser/TOKEN from <prefix>/masi-browser token"

br=$(doc Deployment t-schnappy-masi-browser)
[ -n "$br" ] || fail "masi-browser Deployment not rendered"
echo "$br" | grep -q 'image: "ghcr.io/browserless/chromium:v[0-9][0-9.]*@sha256:[0-9a-f]\{64\}"$' || fail "masi-browser image is not pinned by its release tag and digest"
echo "$br" | grep -q 'automountServiceAccountToken: false$' || fail "masi-browser mounts a service-account token"
[ "$(envref "$br" TOKEN)" = "t-masi-browser TOKEN" ] || fail "masi-browser has no TOKEN (any rendered page could open a CDP session over loopback)"
[ "$(envv "$br" STRICT_TOKEN_USE)" = '"true"' ] || fail "masi-browser does not require its TOKEN on every route (STRICT_TOKEN_USE)"
[ "$(echo "$br" | grep -c 'secretKeyRef:')" = 1 ] || fail "masi-browser must reference exactly one secret key (its own token)"
echo "$br" | grep -q 'envFrom\|secretName:\|secretRef:\|csi:' && fail "masi-browser must mount no secrets"
for d in "$dep" "$br"; do
  echo "$d" | grep -q 'host\(Network\|PID\|IPC\): true' && fail "a masi pod shares a host namespace (NetworkPolicy would not apply)"
  for c in 'runAsNonRoot: true' 'readOnlyRootFilesystem: true' '- ALL' 'type: RuntimeDefault' 'allowPrivilegeEscalation: false'; do
    echo "$d" | grep -q -- "^ *$c *\(#.*\)\?\$" || fail "masi pod hardening lost '$c'"
  done
  # every volumeMount has its volume (a dangling mount is a pod that never starts)
  for v in $(echo "$d" | awk '/^            - name: / { m = $3 } /^              mountPath: / { print m }' | sort -u); do
    echo "$d" | awk '/^      volumes:/,0' | grep -q "^        - name: $v\$" || fail "volumeMount $v has no volume"
  done
done
echo "$br" | grep -q 'runAsUser: 999$' || fail "masi-browser must run as the image uid 999"
for m in /tmp /home/blessuser /dev/shm; do echo "$br" | grep -q "mountPath: $m\$" || fail "masi-browser lacks the $m emptyDir Chromium writes to"; done
shm=$(echo "$br" | awk '/^        - name: shm$/ { on = 1; next } on && /^        - name: / { exit } on')
echo "$shm" | grep -q 'medium: Memory$' && echo "$shm" | grep -q 'sizeLimit:' || fail "masi-browser /dev/shm is not a bounded memory emptyDir"
[ "$(echo "$br" | awk '/^      volumes:/,0' | grep -c 'sizeLimit:')" = 3 ] || fail "every masi-browser emptyDir must carry a sizeLimit"
echo "$br" | grep -q 'ephemeral-storage:' || fail "masi-browser limits lost ephemeral-storage"
[ "$(envv "$br" QUEUED)" = '"0"' ] || fail "masi-browser must refuse, not queue, a third session"
[ -n "$(envv "$br" TIMEOUT)" ] || fail "masi-browser has no per-session deadline"
[ "$(envv "$br" CONCURRENT)" = "$(envv "$dep" MASI_BROWSER_MAX_PARALLEL)" ] || fail "browser CONCURRENT and masi MASI_BROWSER_MAX_PARALLEL differ"
# the pod's deadline must OUTLAST masi's run deadline (by a navigation timeout plus grace), so a
# long run is ended by masi's watchdog, never by browserless mid-navigation
bt=$(envv "$br" TIMEOUT | tr -d '"'); md=$(envv "$dep" MASI_BROWSER_RUN_DEADLINE_MS | tr -d '"')
[ "$bt" -ge $((md + 60000)) ] || fail "browser TIMEOUT ($bt) does not outlast masi run deadline ($md) by 60 s"
[ "$(envv "$br" TZ)" = '"Europe/Tallinn"' ] || fail "masi-browser renders pages in the wrong time zone"
[ "$(echo "$br" | grep -c 'pressure?token=\$TOKEN')" = 3 ] || fail "masi-browser probes must hit /pressure with the token from the environment"
echo "$br" | grep -q 'path: /' && fail "masi-browser must not use httpGet probes (the token would be in the pod spec, or the probe would be refused)"
bsvc=$(doc Service t-schnappy-masi-browser)
echo "$bsvc" | grep -q 'name: http$' && echo "$bsvc" | grep -q '^    - port: 3000$' && sect "$bsvc" selector | grep -q 'app.kubernetes.io/component: masi-browser$' \
  || fail "masi-browser Service must expose 3000 as 'http' and select the browser pods"
msvc=$(doc Service t-schnappy-masi)
echo "$msvc" | grep -q 'targetPort: 8080$' && sect "$msvc" selector | grep -q 'app.kubernetes.io/component: masi$' || fail "masi Service wrong"

np=$(doc NetworkPolicy t-schnappy-masi-browser)
[ -n "$np" ] || fail "masi-browser NetworkPolicy not rendered"
echo "$np" | sed -n '/^  podSelector:/,/^  policyTypes:/p' | grep -q 'app.kubernetes.io/component: masi-browser$' || fail "masi-browser policy selects the wrong pods"
for t in Ingress Egress; do sect "$np" policyTypes | grep -qx "    - $t" || fail "masi-browser policy lost policyType $t"; done
ing=$(sect "$np" ingress)
[ "$(echo "$ing" | grep -c '^        - \(podSelector\|namespaceSelector\|ipBlock\)')" = 1 ] || fail "masi-browser ingress must have exactly one peer"
echo "$ing" | grep -q 'namespaceSelector\|ipBlock' && fail "masi-browser ingress admits a non-pod peer"
echo "$ing" | grep -q 'app.kubernetes.io/component: masi$' && echo "$ing" | grep -q 'port: 3000$' || fail "masi-browser ingress is not masi on 3000"
eg=$(sect "$np" egress)
echo "$eg" | grep -q 'k8s-app: kube-dns$' && echo "$eg" | grep -q 'port: 53$' || fail "masi-browser DNS egress is not scoped to kube-dns"
echo "$eg" | grep -q '192.168.11.5' && fail "masi-browser policy must not reach the Keycloak VIP"
echo "$eg" | grep -q '^ *port: 587$' && fail "masi-browser policy must not reach SMTP"
for c in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 100.64.0.0/10; do echo "$eg" | grep -q -- "- $c\$" || fail "masi-browser egress does not exclude $c"; done
echo "$eg" | awk '/cidr: 0.0.0.0\/0/,0' | grep -q 'port: 443$' && echo "$eg" | awk '/cidr: 0.0.0.0\/0/,0' | grep -q 'port: 80$' || fail "masi-browser internet egress lost its 80/443 port list"
[ "$(echo "$eg" | grep -c 'port: ')" = 4 ] || fail "masi-browser egress has ports beyond DNS and 80/443"
cnp=$(doc CiliumNetworkPolicy t-schnappy-masi-browser-deny)
[ -n "$cnp" ] || fail "masi-browser Cilium deny policy not rendered (the namespace default-deny allows the whole cluster)"
echo "$cnp" | sed -n '/^  endpointSelector:/,/^  egressDeny:/p' | grep -q 'app.kubernetes.io/component: masi-browser$' || fail "Cilium deny policy selects the wrong endpoints"
for e in host remote-node kube-apiserver; do sect "$cnp" egressDeny | grep -qx "        - $e" || fail "Cilium deny lost egress entity $e"; done
sect "$cnp" egressDeny | grep -q 'operator: Exists' && sect "$cnp" egressDeny | grep -q 'values: \["kube-dns"\]' || fail "Cilium deny must cover every pod in every namespace except kube-dns"
sect "$cnp" egressDeny | grep -q 'key: k8s:app, operator: NotIn, values: \["istiod"\]' || fail "Cilium deny must exempt istiod or the sidecar never bootstraps (15012)"
for c in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 100.64.0.0/10; do sect "$cnp" egressDeny | grep -q -- "- cidr: $c\$" || fail "Cilium deny lost CIDR $c"; done
sect "$cnp" ingressDeny | grep -q 'values: \["masi"\]' && sect "$cnp" ingressDeny | grep -qx '        - world' || fail "Cilium ingress deny must leave only masi (and a scraper) in"
sect "$cnp" ingressDeny | grep -qx '        - host' && fail "Cilium ingress deny must not include host: it blocks the kubelet probe of the sidecar (:15021)"
mnp=$(doc NetworkPolicy t-schnappy-masi-service)
[ -n "$mnp" ] || fail "masi NetworkPolicy not rendered"
for t in Ingress Egress; do sect "$mnp" policyTypes | grep -qx "    - $t" || fail "masi policy lost policyType $t"; done
meg=$(sect "$mnp" egress)
for c in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 100.64.0.0/10; do echo "$meg" | grep -q -- "- $c\$" || fail "masi egress does not exclude $c"; done
for want in 'port: 5432$' 'port: 9092$' 'port: 53$' 'app.kubernetes.io/component: admin$' 'app.kubernetes.io/component: masi-browser$' 'cidr: 192.168.11.5/32$'; do
  echo "$meg" | grep -q "$want" || fail "masi egress lost '$want'"
done
echo "$meg" | grep -q '^ *port: 587$' && fail "masi policy must not reach SMTP"
echo "$meg" | grep -q 'app.kubernetes.io/component: valkey' && fail "masi policy reaches Valkey"
echo "$meg" | awk '/cidr: 0.0.0.0\/0/,/cidr: 192/' | grep -q 'port: 443$' && echo "$meg" | awk '/cidr: 0.0.0.0\/0/,/cidr: 192/' | grep -q 'port: 80$' || fail "masi internet egress lost its 80/443 port list"
sect "$mnp" ingress | grep -q 'gateway.istio.io/managed' || fail "masi ingress lost the gateway"
# --- masi's weekly digest by mail: one switch brings the sender's env, the secret and ONE extra egress port ---------
echo "$dep" | grep -q 'name: SPRING_MAIL_HOST$' && fail "masi has a mail host with its mail switched off: Boot would make a sender"
mm=$(helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set vault.secretsEnabled=true --set masiService.enabled=true \
  --set masiService.mail.enabled=true --set masiService.mail.siteUrl=https://site.example --set mail.existingSecret=t-mail)
mdoc() { echo "$mm" | awk -v k="$1" -v n="$2" '/^---/ { on = 0; k1 = 0 } $0 == "kind: " k { k1 = 1 } k1 && $0 == "  name: " n { on = 1; k1 = 0 } on'; }
mdep=$(mdoc Deployment t-schnappy-masi)
for want in 'name: MASI_MAIL_ENABLED$' 'name: SPRING_MAIL_HOST$' 'value: "https://site.example"$' 'name: t-mail$' 'key: MAIL_PASSWORD$'; do
  echo "$mdep" | grep -q "$want" || fail "masi with mail on lost '$want'"
done
echo "$mdep" | grep -A1 'name: MASI_MAIL_WEEKLY_AUTO$' | grep -q 'value: "false"$' || fail "masi mails on a schedule by default: unattended mail must be opt-in"
echo "$mdep" | grep -q 'name: MASI_MAIL_DELIVER_ALL_TO$' && fail "masi has a mail sink nobody configured"
msink=$(helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set masiService.enabled=true --set masiService.mail.enabled=true \
  --set masiService.mail.siteUrl=https://site.example --set masiService.mail.deliverAllTo=sink@example.org --set masiService.mail.weeklyAuto=true --set mail.existingSecret=t-mail)
echo "$msink" | grep -A1 'name: MASI_MAIL_DELIVER_ALL_TO$' | grep -q 'value: "sink@example.org"$' || fail "the configured mail sink does not reach masi"
echo "$msink" | grep -A1 'name: MASI_MAIL_WEEKLY_AUTO$' | grep -q 'value: "true"$' || fail "weeklyAuto cannot be switched on"
[ -n "$(mdoc ExternalSecret t-mail)" ] || fail "masi's mail switch alone must pull in the mail ExternalSecret (mail.enabled is off)"
mmeg=$(sect "$(mdoc NetworkPolicy t-schnappy-masi-service)" egress)
[ "$(echo "$mmeg" | grep -c '^ *port: 587$')" = 1 ] || fail "masi with mail on must reach SMTP in exactly one rule"
# the SMTP port is a rule of its own with the full except list, never a port of the fetch rule
smtp=$(echo "$mmeg" | awk '/cidr: 0.0.0.0\/0/ { blk = "" } { blk = blk "\n" $0 } /port: 587$/ { print blk; exit }')
echo "$smtp" | grep -q 'port: 443$' && fail "the SMTP port was added to masi's fetch rule"
for c in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 100.64.0.0/10; do echo "$smtp" | grep -q -- "- $c\$" || fail "masi SMTP egress does not exclude $c"; done
err=$(helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set masiService.enabled=true --set masiService.mail.enabled=true 2>&1 >/dev/null) \
  && fail "masi mail without a siteUrl rendered"
echo "$err" | grep -q 'masiService.mail.siteUrl is required' || fail "unexpected error: $err"

# admin admits masi in its INGRESS, and only there
adm=$(doc NetworkPolicy t-schnappy-admin)
sect "$adm" ingress | grep -q 'app.kubernetes.io/component: masi$' || fail "admin ingress does not admit masi"
sect "$adm" egress | grep -q 'app.kubernetes.io/component: masi$' && fail "admin egress must not name masi"
# alert regex: masi in, masi-browser out
rules=$(doc PrometheusRule t-schnappy-app-alerts)
echo "$rules" | grep -q 'job=~"schnappy-(monitor|admin|chat|chess|masi|game-scp|site)"' || fail "alert job regex does not include masi exactly"
echo "$rules" | grep -q 'masi-browser' && fail "alert job regex must not include masi-browser"
# k6: every skip name is a group, the masi group exists, skipped while disabled and not while enabled
smoke=helm/schnappy/files/smoke-test.js
grep -q "smoke('masi'" $smoke && grep -q "'masi'\]" $smoke || fail "smoke script lost the masi group"
k6on=$(doc Job t-schnappy-k6-smoke)
[ -n "$k6on" ] || k6on=$(echo "$masi" | awk '/^kind: Job$/ { j = 1 } j && /k6/ { on = 1 } on' )
echo "$k6on" | grep -A1 'name: K6_SKIP_GROUPS$' | grep -q 'masi' && fail "masi is skipped although enabled"
k6off=$(helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set smokeTest.enabled=true --show-only templates/k6-postsync-job.yaml)
skips=$(echo "$k6off" | grep -A1 'name: K6_SKIP_GROUPS$' | tail -1 | sed 's/.*value: "//; s/"//; s/,/ /g')
echo " $skips " | grep -q ' masi ' || fail "masi is not skipped while disabled (every production PostSync would fail)"
for g in $skips; do grep -q "'$g'" $smoke || fail "K6_SKIP_GROUPS names '$g', which the smoke script does not know (k6 exits 107)"; done
# disabled: nothing masi-specific by NAME (comments may mention it)
off=$(helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set vault.secretsEnabled=true --set admin.enabled=true)
echo "$off" | grep -q '^  name: t-schnappy-masi' && fail "a masi resource rendered while disabled"
echo "$off" | grep -q '^  name: .*masi-browser' && fail "a masi-browser resource rendered while disabled"
# browser enabled without its token secret must refuse to render (no open CDP server, ever)
helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set masiService.enabled=true --set masiService.browser.enabled=true >/dev/null 2>&1 \
  && fail "masi-browser rendered without a token secret"
# the API docs are off unless switched on: the default renders "false", test renders "true"
echo "$masi" | grep -A1 'name: MASI_API_DOCS_ENABLED' | grep -q 'value: "false"' || fail "masi API docs must be off by default"

helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set masiService.enabled=true --set masiService.apiDocs.enabled=true \
  | grep -A1 'name: MASI_API_DOCS_ENABLED' | grep -q 'value: "true"' || fail "masi API docs switch does not reach the pod"

# the write freeze (writeFreeze, around a store's upgrade: undoing it merges a snapshot back, losing whatever was written
# after): every app that writes to a store at 0 replicas; the site, the games and masi's browser at their own counts; the
# k6 PostSync Job skipped (it would fail against the stopped apps) and the hyperfoil load suspended - and NOTHING else
# changed: an object missing from the render leaves the app OutOfSync for the freeze (Argo's prune is off). The render
# turns on every optional object of the chart's, so none can change unseen. The app-hooks ConfigMap hashes the rendered
# hooks: its k6 line moves with the freeze, so the thaw's sync runs the k6 PostSync again (as it should)
wf() { helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set vault.secretsEnabled=true \
  --set admin.enabled=true --set chatService.enabled=true --set chessService.enabled=true \
  --set smokeTest.enabled=true --set smokeTest.clientSecretName=t-k6 --set prometheus.enabled=true --set alerts.enabled=true \
  --set app.ingress.enabled=true --set hyperfoil.enabled=true --set hyperfoil.clientSecretName=t-hf \
  --set masiService.enabled=true --set masiService.replicas=2 --set masiService.browser.enabled=true \
  --set masiService.browser.existingSecret=t-masi-browser --set app.replicas=2 \
  --set 'games[0].name=g' --set 'games[0].path=g' --set 'games[0].image.repository=r' --set 'games[0].image.tag=t' --set 'games[0].replicas=3' \
  --set 'games[1].name=h' --set 'games[1].path=h' --set 'games[1].image.repository=r' --set 'games[1].image.tag=t' "$@"; }
# "<name> <replicas>" of every Deployment
reps() { echo "$1" | awk '/^---/ { d = 0; n = "" } /^kind: Deployment$/ { d = 1 } d && /^  name: / && n == "" { n = $2 } d && /^  replicas: / { print n, $2 }' | sort | tr '\n' ' '; }
# "<name> <suspend>" of every CronJob (none written: "-")
susp() { echo "$1" | awk '/^---/ { if (c) print n, s; c = 0; n = ""; s = "-" } /^kind: CronJob$/ { c = 1 } c && /^  name: / && n == "" { n = $2 }
  c && /^  suspend: / { s = $2 } END { if (c) print n, s }' | sort | tr '\n' ' '; }
# the render without the k6 Job's document, every Deployment's replicas, the hooks' k6 hash and the freeze's suspend
# (each checked on its own above)
norm() { echo "$1" | awk '/^---/ { if (doc !~ /\nkind: Job\n/ || doc !~ /\n  name: t-schnappy-k6-smoke\n/) printf "%s", doc; doc = "" }
  { doc = doc $0 "\n" } END { if (doc !~ /\nkind: Job\n/ || doc !~ /\n  name: t-schnappy-k6-smoke\n/) printf "%s", doc }' \
  | sed -e 's/^  replicas: .*/  replicas: -/' -e 's/^\(  k6-postsync-job.yaml: \).*/\1-/' \
    -e '/^  # the write freeze: no load against the stopped apps$/d' -e '/^  suspend: true$/d'; }
FROZEN="t-schnappy-admin 0 t-schnappy-chat 0 t-schnappy-chess 0 t-schnappy-g 3 t-schnappy-h 1 t-schnappy-masi 0 t-schnappy-masi-browser 1 t-schnappy-monitor 0 t-schnappy-site 1 "
THAWED="t-schnappy-admin 1 t-schnappy-chat 1 t-schnappy-chess 1 t-schnappy-g 3 t-schnappy-h 1 t-schnappy-masi 2 t-schnappy-masi-browser 1 t-schnappy-monitor 2 t-schnappy-site 1 "
frozen=$(wf --set writeFreeze=true) || fail "the apps chart did not render with writeFreeze"
thawed=$(wf) || fail "the apps chart did not render"
[ "$(reps "$frozen")" = "$FROZEN" ] || fail "writeFreeze: the writers not all at 0, or the site, a game or the browser moved: $(reps "$frozen")"
[ "$(reps "$thawed")" = "$THAWED" ] || fail "writeFreeze off: an app not at its own count: $(reps "$thawed")"
# a string, as an Argo parameter or a quoted value gives it: "false" thaws, "true" freezes
[ "$(reps "$(wf --set-string writeFreeze=false)")" = "$THAWED" ] || fail "writeFreeze \"false\" (a string) froze an app"
[ "$(reps "$(wf --set-string writeFreeze=true)")" = "$FROZEN" ] || fail "writeFreeze \"true\" (a string) did not freeze"
[ "$(susp "$frozen")" = "t-schnappy-hyperfoil-load true " ] || fail "writeFreeze: the hyperfoil load not suspended: $(susp "$frozen")"
[ "$(susp "$thawed")" = "t-schnappy-hyperfoil-load - " ] || fail "writeFreeze off: the hyperfoil load's suspend written: $(susp "$thawed")"
echo "$thawed" | grep -q '^  name: t-schnappy-k6-smoke$' || fail "the k6 smoke Job is missing without the freeze"
echo "$frozen" | grep -q '^  name: t-schnappy-k6-smoke$' && fail "writeFreeze kept the k6 smoke Job"
norm "$thawed" > .ci-out/wf-thawed.yaml
norm "$frozen" > .ci-out/wf-frozen.yaml
cmp -s .ci-out/wf-thawed.yaml .ci-out/wf-frozen.yaml \
  || fail "writeFreeze changed more than the replicas, the k6 Job and the load's suspend: $(diff .ci-out/wf-thawed.yaml .ci-out/wf-frozen.yaml | grep '^[<>]' | head -6 | tr '\n' ' ')"
# the browser image: Renovate moves it here (the upgrade cycle) and masi CI's sidecar (the app preset) - each a
# tag@digest, so the two run the same release once both are merged (the hard pin to one digest went, 2026-11-21)

# --- schnappy-mesh + schnappy-data: masi ----------------------------------------------------
mesh=$(mesh)
# every service account the app chart references exists in the mesh chart (enable masi before
# 2d and the ReplicaSet creates no pod)
for sa in $(echo "$masi" | awk '/serviceAccountName:/ { print $2 }' | sort -u); do
  echo "$mesh" | grep -q "^  name: $sa\$" || fail "service account $sa is referenced by the app chart but not created by the mesh chart"
done
ap() { echo "$mesh" | awk -v n="$1" '/^---/ { on = 0 } $0 == "  name: " n { on = 1 } on'; }
# Every mesh AuthorizationPolicy and PeerAuthentication selects a workload with an Istio proxy (mesh-selectors.py):
# the workloads are every chart's, rendered with everything on, and the operators' pods (CNPG, Strimzi, Scylla, the
# gateway). Until 2026-11-18 eight did not: postgres (CNPG labels its pods component=database), Kafka's pair (gone
# with Strimzi), Scylla's pair and SonarQube's old Postgres (no sidecar), Mimir's (no sidecar), Elasticsearch's. Exit 3
# is a policy found; any other failure is the check's own
sel=.ci-out/sel
helm template t helm/schnappy-mesh/ --set gateway.enabled=true --set 'gatewayLanOnly.allowedCidrs={10.0.0.0/8}' \
  --set 'gatewayLanOnly.hosts={a.example}' --set jwt.enabled=true > $sel-mesh.yaml || fail "the mesh (everything on) did not render"
helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set vault.secretsEnabled=true --set admin.enabled=true \
  --set chatService.enabled=true --set chessService.enabled=true --set masiService.enabled=true \
  --set masiService.browser.enabled=true --set masiService.browser.existingSecret=s > $sel-app.yaml \
  || fail "schnappy (everything on) did not render"
helm template t helm/schnappy-data/ --set postgres.password=test --set vault.secretsEnabled=true --set cnpg.enabled=true \
  --set 'postgres.databases[0].name=a' --set 'postgres.databases[0].user=a' --set strimzi.enabled=true \
  --set opensearch.enabled=true --set s3gw.enabled=true --set s3gw.existingSecret=s --set s3gw.storage.size=1Gi \
  --set scyllaOperator.enabled=true --set scyllaOperator.version=x --set scyllaOperator.agentVersion=x > $sel-data.yaml \
  || fail "schnappy-data (everything on) did not render"
helm template t helm/schnappy-realtime/ --set centrifugo.externalSecret.enabled=true > $sel-rt.yaml \
  || fail "schnappy-realtime did not render"
helm template t helm/schnappy-observability/ --set clickhouse.enabled=true --set clickhouse.password=x \
  --set fluentbit.enabled=true --set prometheus.enabled=true --set mimir.enabled=true --set tempo.enabled=true \
  --set alertmanager.enabled=true --set kubeStateMetrics.enabled=true --set pushgateway.enabled=true \
  --set grafana.enabled=true --set grafana.adminPassword=x --set reports.enabled=true --set runbooks.enabled=true \
  --set smartctl.enabled=true --set nodeExporter.enabled=true > $sel-obs.yaml || fail "schnappy-observability (everything on) did not render"
helm template t helm/schnappy-sonarqube/ --set sonarqube.enabled=true --set vault.secretsEnabled=true > $sel-sq.yaml \
  || fail "schnappy-sonarqube did not render"
helm template t helm/schnappy-auth/ --set keycloak.enabled=true --set keycloak.dbPassword=x > $sel-auth.yaml \
  || fail "schnappy-auth did not render"
rc=0
python3 .woodpecker/mesh-selectors.py $sel-mesh.yaml $sel-app.yaml $sel-data.yaml $sel-rt.yaml $sel-obs.yaml $sel-sq.yaml \
  $sel-auth.yaml || rc=$?
[ "$rc" != 3 ] || fail "a mesh policy selects nothing that enforces it (above)"
[ "$rc" = 0 ] || fail "mesh-selectors.py itself failed (rc=$rc)"
# SonarQube's database exactly (its old Postgres StatefulSet removed 2026-12-03): one CNPG cluster created from nothing
# but its own backups (no import, no external cluster), no StatefulSet, no PVC but SonarQube's data; SonarQube's egress
# on 5432 to that cluster alone; the cluster's policy letting SonarQube and CNPG's operator in; nothing named or
# labelled sonarqube-postgres in the chart or the mesh (whose ServiceAccount list made one in every namespace)
python3 - $sel-sq.yaml $sel-mesh.yaml <<'PY_SONARQUBE_DB' || fail "SonarQube's database objects are not as above (said above)"
import json, sys, yaml
def need(ok, why):  # an explicit exit: an assert would be stripped under PYTHONOPTIMIZE
    if not ok:
        sys.exit(why)
sq, mesh = ([d for d in yaml.safe_load_all(open(p)) if isinstance(d, dict)] for p in sys.argv[1:3])
kinds = lambda k: [d for d in sq if d.get("kind") == k]
cl = [d for d in kinds("Cluster") if d.get("apiVersion", "").startswith("postgresql.cnpg.io/")]
need([d["metadata"]["name"] for d in cl] == ["t-schnappy-sonarqube-pg"], "the CNPG clusters: %s" % [d["metadata"]["name"] for d in cl])
spec = cl[0]["spec"]
need("externalClusters" not in spec and "import" not in (spec.get("bootstrap") or {}).get("initdb", {}),
     "the cluster reads another database: %s" % json.dumps(spec.get("bootstrap")))
need(not kinds("StatefulSet"), "a StatefulSet rendered: %s" % [d["metadata"]["name"] for d in kinds("StatefulSet")])
need([d["metadata"]["name"] for d in kinds("PersistentVolumeClaim")] == ["t-schnappy-sonarqube-data"],
     "the PVCs: %s" % [d["metadata"]["name"] for d in kinds("PersistentVolumeClaim")])
need("sonarqube-postgres" not in json.dumps(sq), "the chart still renders a sonarqube-postgres name or label")
need(not [d for d in mesh if d.get("kind") == "ServiceAccount" and d["metadata"]["name"].endswith("-sonarqube-postgres")],
     "the mesh still makes a sonarqube-postgres ServiceAccount")
nps = {d["metadata"]["name"]: d["spec"] for d in kinds("NetworkPolicy")}
pg = {"podSelector": {"matchLabels": {"cnpg.io/cluster": "t-schnappy-sonarqube-pg"}}}
egress = [r for r in nps["t-schnappy-sonarqube"].get("egress", []) if any(p.get("port") == 5432 for p in r.get("ports", []))]
need(len(egress) == 1 and egress[0].get("to") == [pg], "SonarQube's egress on 5432: %s" % egress)
db = nps["t-schnappy-sonarqube-pg"]
need(db.get("podSelector") == pg["podSelector"], "the cluster's policy selects %s" % db.get("podSelector"))
sel = nps["t-schnappy-sonarqube"]["podSelector"]
ingress = [(r.get("from"), sorted(p.get("port") for p in r.get("ports", []))) for r in db.get("ingress", [])]
need(([{"podSelector": sel}], [5432]) in ingress, "SonarQube not let into its database on 5432: %s" % ingress)
need(([{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "cnpg-system"}}}], [5432, 8000]) in ingress,
     "CNPG's operator not let in on 5432 and 8000: %s" % ingress)
PY_SONARQUBE_DB
# Every pod of the observability and SonarQube charts runs as a ServiceAccount its own chart renders: Alertmanager's,
# Grafana's, Mimir's and SonarQube's were in no chart until 2026-12-14 (made by hand on 2026-04-10; the copy re-made
# them by hand, and a DR rebuild started those pods under accounts nothing made). Since 2026-12-23 the reports server, the
# runbooks', the Pushgateway and the blackbox exporter too: they ran as the namespace's default, one identity for the four.
# All of them bare, as production's hand-made ones are (no labels, annotations or pull secrets: Argo adopts them unchanged),
# and the mesh's <release>-<name> for them - used by no pod - not rendered; nor its <release>-clickhouse (ClickHouse runs
# as this chart's)
python3 - $sel-obs.yaml $sel-sq.yaml $sel-mesh.yaml <<'PY_OWN_SAS' \
  || fail "a pod's ServiceAccount not its own chart's, or not as above (said above)"
import sys, yaml
def need(ok, why):  # an explicit exit: an assert would be stripped under PYTHONOPTIMIZE
    if not ok:
        sys.exit(why)
obs, sq, mesh = ([d for d in yaml.safe_load_all(open(p)) if isinstance(d, dict)] for p in sys.argv[1:4])
OWN = ("alertmanager", "blackbox-exporter", "grafana", "mimir", "pushgateway", "reports", "runbooks", "sonarqube")
def pod_spec(d):
    t = d["spec"]["jobTemplate"]["spec"]["template"] if d["kind"] == "CronJob" else d["spec"]["template"]
    return t["spec"]
for docs in (obs, sq):
    sas = {d["metadata"]["name"]: d for d in docs if d.get("kind") == "ServiceAccount"}
    runs = {d["metadata"]["name"]: pod_spec(d).get("serviceAccountName") for d in docs
            if d.get("kind") in ("Deployment", "StatefulSet", "DaemonSet", "Job", "CronJob")}
    for w, sa in runs.items():
        need(sa is None or sa in sas, "%s runs as %s, which its chart does not render" % (w, sa))
    for n in OWN:
        name = "t-schnappy-" + n
        if name in runs:
            need(runs[name] == name, "%s runs as %s, not %s" % (name, runs[name], name))
            need(sas[name] == {"apiVersion": "v1", "kind": "ServiceAccount", "metadata": {"name": name}},
                 "%s's ServiceAccount is not bare as production's: %s" % (name, sas[name]))
deployments = {d["metadata"]["name"] for d in obs + sq if d.get("kind") == "Deployment"}
seen = [n for n in OWN if "t-schnappy-" + n in deployments]
need(seen == list(OWN), "the renders hold only %s of %s - a render flag dropped" % (seen, OWN))
own = {"t-schnappy-" + n for n in OWN + ("clickhouse",)}
twins = [d["metadata"]["name"] for d in mesh if d.get("kind") == "ServiceAccount" and d["metadata"]["name"] in own]
need(not twins, "the mesh still makes %s - used by no pod" % twins)
PY_OWN_SAS
# Every backup.velero.io/backup-volumes annotation names volumes its pod has (velero-volumes.py: Velero's file-system
# backup is opt-in, a name the pod lacks skipped without a word - Grafana's said data for its storage volume, the Kafka
# broker's data-0 for its data volume, 2026-11-18). Exit 3 is an annotation found; any other failure the check's own
# every annotated pod expected in the renders: one lost (a flag dropped) would pass by checking nothing (exit 4)
rc=0
python3 .woodpecker/velero-volumes.py --expect Cluster/t-schnappy-postgres --expect ScyllaCluster/t-schnappy-scylla \
  --expect KafkaNodePool/kafka --expect Deployment/t-schnappy-grafana --expect Deployment/t-schnappy-mimir \
  --expect Deployment/t-schnappy-tempo --expect Deployment/t-schnappy-alertmanager --expect Deployment/t-schnappy-s3gw \
  $sel-app.yaml $sel-data.yaml $sel-rt.yaml $sel-obs.yaml $sel-sq.yaml $sel-auth.yaml || rc=$?
[ "$rc" != 3 ] || fail "a backup-volumes annotation names a volume its pod lacks (above)"
[ "$rc" != 4 ] || fail "an annotated pod missing from the renders (above) - a render flag dropped"
[ "$rc" = 0 ] || fail "velero-volumes.py itself failed (rc=$rc)"
# the init-users Job's proxy a native sidecar (it stops with the Job): no quitquitquit call whose failure the Job ignored
iu=$(awk '/^# Source: schnappy-data\/templates\/cnpg-init-users.yaml/ { on = 1 } /^---/ { on = 0 } on' $sel-data.yaml)
echo "$iu" | grep -q 'sidecar.istio.io/nativeSidecar: "true"$' || fail "the init-users Job's proxy is no native sidecar"
echo "$iu" | grep -q '15020/quitquitquit' && fail "the init-users Job calls quitquitquit (its native sidecar stops with it)"
# Each environment's PeerAuthentication exceptions: the observability stack's (Alertmanager 9093, s3gw 9000) on unless
# an environment without that stack says false (production, test) - dropped in schnappy-infra it would be silent alerts
# (2026-04-20); CNPG's 8000 on unless its CNPG clusters run without a sidecar (schnappy-infra says false)
pa() { helm template t helm/schnappy-mesh/ --show-only templates/peer-authentication.yaml "$@" | awk '$1 == "name:" { print $2 }' | sort | tr '\n' ' '; }
[ "$(pa)" = "t-schnappy t-schnappy-alertmanager t-schnappy-cnpg-postgres t-schnappy-s3gw " ] || fail "the default PeerAuthentications: $(pa)"
[ "$(pa --set peerAuthentication.cnpgPostgres=false)" = "t-schnappy t-schnappy-alertmanager t-schnappy-s3gw " ] \
  || fail "schnappy-infra's PeerAuthentications: $(pa --set peerAuthentication.cnpgPostgres=false)"
[ "$(pa --set peerAuthentication.observability=false)" = "t-schnappy t-schnappy-cnpg-postgres " ] \
  || fail "production's and test's PeerAuthentications: $(pa --set peerAuthentication.observability=false)"
# and each exception exactly: its workload, the namespace's mode, its one port PERMISSIVE - CNPG's 8000 is the
# operator's and the liveness pinger's (plaintext; STRICT, the operator loses its status calls and a primary may restart)
helm template t helm/schnappy-mesh/ --show-only templates/peer-authentication.yaml > .ci-out/pa.yaml || fail "the PeerAuthentications did not render"
python3 - .ci-out/pa.yaml <<'PY_PA_PORTS' || fail "a PeerAuthentication exception is not as it must be (said above)"
import sys, yaml
pas = {d["metadata"]["name"]: d["spec"] for d in yaml.safe_load_all(open(sys.argv[1])) if isinstance(d, dict)}
want = {"t-schnappy-cnpg-postgres": ({"cnpg.io/cluster": "t-schnappy-postgres"}, 8000),
        "t-schnappy-alertmanager": ({"app.kubernetes.io/component": "alertmanager"}, 9093),
        "t-schnappy-s3gw": ({"app.kubernetes.io/component": "s3gw"}, 9000)}
for name, (sel, port) in want.items():
    s = pas.get(name)
    if s is None:
        sys.exit("%s not rendered" % name)
    if s.get("selector") != {"matchLabels": sel}:
        sys.exit("%s selects %s, not %s" % (name, s.get("selector"), sel))
    if s.get("mtls") != {"mode": "STRICT"}:
        sys.exit("%s: its workload's mode %s, not the namespace's STRICT" % (name, s.get("mtls")))
    if s.get("portLevelMtls") != {port: {"mode": "PERMISSIVE"}}:
        sys.exit("%s: portLevelMtls %s, not %d PERMISSIVE alone" % (name, s.get("portLevelMtls"), port))
PY_PA_PORTS
# the dry runs per environment: on by default, each policy's own switch turns its annotation off and nothing else
dry() { helm template t helm/schnappy-mesh/ --show-only templates/authorization-policies.yaml "$@" \
  | awk '$1 == "name:" { n = $2 } /istio.io\/dry-run: "true"/ { print n }' | sort | tr '\n' ' '; }
[ "$(dry)" = "t-schnappy-postgres t-schnappy-strimzi-kafka " ] || fail "the policies in dry run by default: $(dry)"
[ "$(dry --set authorizationPolicies.dryRun.postgres=false)" = "t-schnappy-strimzi-kafka " ] || fail "postgres enforced: $(dry --set authorizationPolicies.dryRun.postgres=false)"
[ "$(dry --set authorizationPolicies.dryRun.strimziKafka=false)" = "t-schnappy-postgres " ] || fail "strimzi-kafka enforced: $(dry --set authorizationPolicies.dryRun.strimziKafka=false)"
# every sync hook (Argo's PreSync/Sync/PostSync, Helm's install/upgrade hooks Argo maps to them) listed in its chart's
# hook-templates ConfigMap: a hook changed alone is no part of its app's diff, so it never ran until something else synced
# the app (s3gw-buckets on aws-cli 2.37.1, 2026-11-18); the ConfigMap's hash of it is in the diff
python3 - $sel-app.yaml $sel-data.yaml $sel-obs.yaml $sel-sq.yaml $sel-auth.yaml $sel-rt.yaml $sel-mesh.yaml <<'PY_HOOK_TEMPLATES' \
  || fail "a sync hook not in its chart's hook-templates ConfigMap (said above)"
import re, sys, yaml
bad = []
for p in sys.argv[1:]:
    hooks, keys, seen = set(), set(), 0
    for chunk in re.split(r"(?m)^---\s*$", open(p).read()):
        src = re.search(r"(?m)^# Source: [^/]+/templates/(\S+)$", chunk)
        d = yaml.safe_load(chunk)
        if not isinstance(d, dict) or not src:
            continue
        seen += 1
        meta = d.get("metadata") or {}
        ann = meta.get("annotations") or {}
        if re.search(r"(Pre|Post)?Sync\b", ann.get("argocd.argoproj.io/hook", "")) or \
                re.search(r"(install|upgrade)", ann.get("helm.sh/hook", "")):
            hooks.add(src.group(1))
        if d.get("kind") == "ConfigMap" and (meta.get("labels") or {}).get("app.kubernetes.io/component") == "hook-templates":
            keys |= set((d.get("data") or {}).keys())
    if not seen:
        bad.append("%s: nothing rendered" % p)
    if hooks - keys:
        bad.append("%s: %s" % (p, sorted(hooks - keys)))
for b in bad:
    print(b, file=sys.stderr)
sys.exit(1 if bad else 0)
PY_HOOK_TEMPLATES
# a chart whose sync hooks run in the Sync phase (not PostSync) applies its hook-templates ConfigMap after them (a later
# wave): a hook that fails stops the sync before it, the app stays OutOfSync - applied first, it read Synced, the hook
# never run
python3 - $sel-app.yaml $sel-data.yaml $sel-obs.yaml $sel-sq.yaml <<'PY_HOOK_WAVE' || fail "a hook-templates ConfigMap not after its chart's Sync hooks (said above)"
import re, sys, yaml
bad = []
for p in sys.argv[1:]:
    docs = [d for d in yaml.safe_load_all(open(p)) if isinstance(d, dict)]
    wave = lambda d: int(((d.get("metadata") or {}).get("annotations") or {}).get("argocd.argoproj.io/sync-wave", "0"))
    sync = [wave(d) for d in docs if re.fullmatch(r"(Pre)?Sync", ((d.get("metadata") or {}).get("annotations") or {}).get("argocd.argoproj.io/hook", ""))]
    cms = [d for d in docs if d.get("kind") == "ConfigMap" and ((d.get("metadata") or {}).get("labels") or {}).get("app.kubernetes.io/component") == "hook-templates"]
    for c in cms:
        if sync and wave(c) <= max(sync):
            bad.append("%s: %s at wave %d, its Sync hooks up to %d" % (p, c["metadata"]["name"], wave(c), max(sync)))
for b in bad:
    print(b, file=sys.stderr)
sys.exit(1 if bad else 0)
PY_HOOK_WAVE
# and from the sources: a template carrying a sync hook's annotation is listed in its chart's hook-templates.yaml whatever
# the values (a hook behind a flag off by default, or in a chart rendered above with none of its hooks on)
python3 - <<'PY_HOOK_SOURCES' || fail "a sync hook's template not in its chart's hook-templates.yaml (said above)"
import glob, os, re, sys
bad = []
for t in sorted(glob.glob("helm/*/templates/*.yaml") + glob.glob("helm/*/templates/*.yml")):
    src = open(t).read()
    m = re.search(r'"?argocd\.argoproj\.io/hook"?:\s*"?([A-Za-z,]+)', src)
    h = re.search(r'"?helm\.sh/hook"?:\s*"?([a-z,-]+)', src)
    if not ((m and re.search(r"(Pre|Post)?Sync\b", m.group(1))) or (h and re.search(r"install|upgrade", h.group(1)))):
        continue
    ht = os.path.join(os.path.dirname(t), "hook-templates.yaml")
    if not os.path.exists(ht) or ('"/%s")' % os.path.basename(t)) not in open(ht).read():
        bad.append("%s: not in %s" % (t, ht))
for b in bad:
    print(b, file=sys.stderr)
sys.exit(1 if bad else 0)
PY_HOOK_SOURCES
# every sync hook's pod has no sidecar or a native one (it stops with the Job): never a quitquitquit call ending it, whose
# failure the hook ignored (init-users, sonarqube-setup, clickhouse-init did until 2026-11-18)
python3 - $sel-app.yaml $sel-data.yaml $sel-obs.yaml $sel-sq.yaml $sel-auth.yaml $sel-rt.yaml $sel-mesh.yaml <<'PY_HOOK_SIDECARS' \
  || fail "a hook's pod with a classic sidecar, or a quitquitquit call (said above)"
import re, sys, yaml
bad = []
for p in sys.argv[1:]:
    for d in yaml.safe_load_all(open(p)):
        if not isinstance(d, dict) or d.get("kind") != "Job":
            continue
        ann = (d.get("metadata") or {}).get("annotations") or {}
        if not (re.search(r"(Pre|Post)?Sync\b", ann.get("argocd.argoproj.io/hook", "")) or re.search(r"(install|upgrade)", ann.get("helm.sh/hook", ""))):
            continue
        pa = ((d["spec"]["template"].get("metadata") or {}).get("annotations")) or {}
        if pa.get("sidecar.istio.io/inject") != "false" and pa.get("sidecar.istio.io/nativeSidecar") != "true":
            bad.append("%s: its pod gets a classic sidecar (inject false, or nativeSidecar true)" % d["metadata"]["name"])
        if "quitquitquit" in yaml.safe_dump(d["spec"]["template"]["spec"]):
            bad.append("%s: a quitquitquit call" % d["metadata"]["name"])
for b in bad:
    print(b, file=sys.stderr)
sys.exit(1 if bad else 0)
PY_HOOK_SIDECARS
# nor any other pod: a Job's or CronJob's proxy a native sidecar, no quitquitquit call ending it (clickhouse-backup's and
# Hyperfoil's ended with "|| true" - the Hyperfoil Job succeeded whatever its run did)
! grep -rn 'quitquitquit' helm/*/templates/ | grep -v '^\S*:[0-9]*: *#' \
  || fail "a template still calls quitquitquit (said above): a native sidecar stops with its Job"
# and its scripts end no step in "|| true": the nightly load's uploads failed every run from 2026-09-24 (rclone missing
# from the cached image) while the Job went Complete - Hyperfoil's exit status and the uploads' are the run's
# (the scripts are the chart's files/hyperfoil-*-run.sh; the token's decode alone ends in it - base64 -d's exit 1 at the
# payload's first base64url character is no step's failure: what it decoded is read, the email has its fallback)
! grep -n '|| true' helm/schnappy/files/hyperfoil-*-run.sh helm/schnappy/templates/hyperfoil-*-configmap.yaml \
  | grep -vF ':JSON=$(echo "$PAYLOAD" | base64 -d 2>/dev/null || true)' \
  || fail "a Hyperfoil script ignores a step's failure (said above)"
# and each stops at its first failing command and its first unset variable, loaded from its file (no script inline)
for n in load stress; do
  [ "$(sed -n 2p "helm/schnappy/files/hyperfoil-$n-run.sh")" = "set -eu" ] || fail "hyperfoil-$n-run.sh does not set -eu first"
  grep -q "Files.Get \"files/hyperfoil-$n-run.sh\"" "helm/schnappy/templates/hyperfoil-$n-configmap.yaml" \
    || fail "the hyperfoil-$n ConfigMap's run.sh is not files/hyperfoil-$n-run.sh"
done
helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set hyperfoil.enabled=true > .ci-out/jobs-hf.yaml \
  || fail "schnappy with Hyperfoil did not render"
helm template t helm/schnappy-observability/ --set clickhouse.enabled=true --set clickhouse.password=x --set vault.secretsEnabled=true \
  --set clickhouse.backup.enabled=true --set clickhouse.backup.endpoint=http://s:9000 --set 'clickhouse.backup.storeIps={1.2.3.4}' \
  > .ci-out/jobs-chb.yaml || fail "schnappy-observability with ClickHouse's backup did not render"
helm template t helm/schnappy-data/ --set postgres.password=test --set strimzi.enabled=true --set strimzi.backup.enabled=true \
  --set strimzi.backup.endpoint=http://s:9000 --set 'strimzi.backup.storeIps={1.2.3.4}' --set vault.secretsEnabled=true \
  > .ci-out/jobs-kb.yaml || fail "schnappy-data with Kafka's backup did not render"
python3 - $sel-app.yaml $sel-data.yaml $sel-obs.yaml $sel-sq.yaml .ci-out/jobs-hf.yaml .ci-out/jobs-chb.yaml .ci-out/jobs-kb.yaml <<'PY_JOB_PODS' \
  || fail "a Job's or CronJob's pod with a classic sidecar, or Hyperfoil's command changed (said above)"
import re, sys, yaml
bad, seen, hf = [], set(), []
for p in sys.argv[1:]:
    for d in yaml.safe_load_all(open(p)):
        if not isinstance(d, dict):
            continue
        pods = []
        if d.get("kind") == "Job":
            pods.append(d["spec"]["template"])
        elif d.get("kind") == "CronJob":
            pods.append(d["spec"]["jobTemplate"]["spec"]["template"])
        elif d.get("kind") == "ConfigMap":
            for v in (d.get("data") or {}).values():
                if isinstance(v, str) and re.search(r"(?m)^kind: Job$", v):
                    pods.append(yaml.safe_load(v)["spec"]["template"])
        for t in pods:
            name = (t.get("metadata") or {}).get("labels", {}).get("app.kubernetes.io/component") or d["metadata"]["name"]
            a = (t.get("metadata") or {}).get("annotations") or {}
            if a.get("sidecar.istio.io/nativeSidecar") != "true" and a.get("sidecar.istio.io/inject") != "false":
                bad.append("%s (%s): a classic sidecar - it never stops with the Job" % (name, d["kind"]))
            if name.startswith("hyperfoil"):
                hf += [c.get("command") for c in t["spec"]["containers"]]
            seen.add(name)
if hf != [["/benchmarks/run.sh"]] * 2:
    bad.append("Hyperfoil's commands %s - the run alone, its own exit status (no || true, no quitquitquit)" % hf)
if not {"hyperfoil-load", "hyperfoil-stress", "clickhouse-backup", "kafka-backup"} <= seen:
    bad.append("not every Job and CronJob read: %s" % sorted(seen))
for b in bad:
    print(b, file=sys.stderr)
sys.exit(1 if bad else 0)
PY_JOB_PODS
python3 - <<'PY_JOB_DIGESTS' || fail "a Job's or CronJob's image by tag alone (said above)"
import glob, re, sys
bad = []
for t in sorted(glob.glob("helm/*/templates/*.y*ml")):
    src = open(t).read()
    if not re.search(r"(?m)^\s*kind: (Job|CronJob)\s*$", src):
        continue
    for m in re.finditer(r"(?m)^\s*image:\s*\"?([^\s\"]+)", src):
        img = m.group(1)
        if "{{" not in img and not re.search(r"@sha256:[0-9a-f]{64}$", img):
            bad.append("%s: %s" % (t, img))
for b in bad:
    print(b, file=sys.stderr)
sys.exit(1 if bad else 0)
PY_JOB_DIGESTS
# the same as they render: a templated image (rclone's {{ $b.rcloneImage }}) skips the scan above - every container and
# init container of every Job and CronJob pod rendered here, by digest. Three are a server's own image by tag, each held
# to that server by a check of its own: ScyllaDB's (the schema Job's cqlsh at the ScyllaCluster's version - the operator
# runs it by tag; scylla-version-check.sh), Kafka's tools (apache/kafka at strimzi.kafkaVersion - kafka-backup.yaml
# refuses another tag) and ClickHouse's (clickhouse.image, the StatefulSet's - clickhouse-config-start.sh and
# clickhouse-force-restore-drill.sh hold CI's step images to it by string). And hyperfoil's, our own build its CD pushes as latest (hyperfoil's .woodpecker/cd.yaml),
# held to its newest build by imagePullPolicy Always: unset, a CronJob keeps the default it got at creation (IfNotPresent
# under a pinned tag) and each run took the node's cached older build (production's hyperfoil-load, until 2026-12-02)
helm template t helm/schnappy-test/ --set smokeTest.enabled=true > .ci-out/jobs-st.yaml \
  || fail "schnappy-test with its smoke CronJob did not render"
python3 - $sel-app.yaml $sel-data.yaml $sel-obs.yaml $sel-sq.yaml .ci-out/jobs-hf.yaml .ci-out/jobs-chb.yaml .ci-out/jobs-kb.yaml \
  .ci-out/jobs-st.yaml <<'PY_JOB_RENDERED' \
  || fail "a Job's or CronJob's image, as it renders, by tag alone, or hyperfoil's not pulled every run (said above)"
import re, sys, yaml
bad, seen = [], set()
for p in sys.argv[1:]:
    for d in yaml.safe_load_all(open(p)):
        if not isinstance(d, dict):
            continue
        pods = []
        if d.get("kind") == "Job":
            pods.append(d["spec"]["template"])
        elif d.get("kind") == "CronJob":
            pods.append(d["spec"]["jobTemplate"]["spec"]["template"])
        elif d.get("kind") == "ConfigMap":
            for v in (d.get("data") or {}).values():
                if isinstance(v, str) and re.search(r"(?m)^kind: Job$", v):
                    pods.append(yaml.safe_load(v)["spec"]["template"])
        for t in pods:
            seen.add(d["metadata"]["name"])
            for c in (t["spec"].get("initContainers") or []) + (t["spec"].get("containers") or []):
                img = str(c.get("image", ""))
                if re.match(r"(scylladb/scylla|apache/kafka|clickhouse/clickhouse-server):[0-9][0-9.]*(-alpine)?$", img):
                    continue
                if img == "git.pmon.dev/schnappy/hyperfoil:latest":
                    if c.get("imagePullPolicy") != "Always":
                        bad.append("%s %s, container %s: %s without imagePullPolicy Always" % (
                            d["kind"], d["metadata"]["name"], c.get("name"), img))
                    continue
                if not re.search(r"@sha256:[0-9a-f]{64}$", img):
                    bad.append("%s %s, container %s: %s" % (d["kind"], d["metadata"]["name"], c.get("name"), c.get("image")))
# every Job, CronJob and Job-in-ConfigMap these renders make, read - one lost from a render is a gap, not a pass
want = {"t-schnappy-s3gw-buckets", "t-schnappy-kafka-backup", "t-schnappy-clickhouse-backup", "t-schnappy-clickhouse-init",
        "t-schnappy-clickhouse-backup-prune", "t-schnappy-k6-smoke", "t-schnappy-sonarqube-setup", "t-schnappy-hyperfoil-jobspec",
        "t-schnappy-hyperfoil-load", "t-schnappy-postgres-init-users", "t-schnappy-scylla-schema", "schnappy-k6-smoke"}
if not want <= seen:
    bad.append("not every Job read: %s missing" % sorted(want - seen))
for b in bad:
    print(b, file=sys.stderr)
sys.exit(1 if bad else 0)
PY_JOB_RENDERED
# every chart's hooks hashed as they run - their templates and the ConfigMaps they mount; a comment moves none, an object
# moves its own keys alone (hook-hash-check.py: each chart's copy changed, template by template)
python3 .woodpecker/hook-hash-check.py .ci-out || fail "the hook-templates hashes (said above)"
# the CNPG Cluster names its updates: switchover for the primary, unsupervised (infra's schnappy-data-envs no longer ignores
# either - a change to them shows in Argo)
python3 - $sel-data.yaml <<'PY_CNPG_UPDATES' || fail "the CNPG Cluster's update method or strategy (said above)"
import sys, yaml
cl = [d for d in yaml.safe_load_all(open(sys.argv[1])) if isinstance(d, dict) and d.get("kind") == "Cluster"
      and str(d.get("apiVersion", "")).startswith("postgresql.cnpg.io/")]
got = [(d["metadata"]["name"], d["spec"].get("primaryUpdateMethod"), d["spec"].get("primaryUpdateStrategy")) for d in cl]
if not cl or any(g[1:] != ("switchover", "unsupervised") for g in got):
    sys.exit("the CNPG Clusters' primaryUpdateMethod and primaryUpdateStrategy: %s (want switchover, unsupervised)" % got)
PY_CNPG_UPDATES
# PostgreSQL's policy exactly: the CNPG cluster the data chart makes, ALLOW, 5432 for the app services, agentmemory
# (infra's own app in production, a client of this cluster), the instances
# (replication) and the init-users Job's own ServiceAccount (read from its Job), 8000 (the operator's plaintext status
# calls) from any source, in dry run until its shadow_denied has read 0 for a day. One more name or rule, a DENY or
# the cluster renamed and it fails
python3 - $sel-mesh.yaml $sel-data.yaml <<'PY_POSTGRES_AP' || fail "the postgres AuthorizationPolicy is not exactly the one above (said above)"
import sys, yaml
def need(ok, why):  # an explicit exit: an assert would be stripped under PYTHONOPTIMIZE
    if not ok:
        sys.exit(why)
mesh, data = ([d for d in yaml.safe_load_all(open(p)) if isinstance(d, dict)] for p in sys.argv[1:3])
aps = [d for d in mesh if d.get("kind") == "AuthorizationPolicy" and d["metadata"]["name"] == "t-schnappy-postgres"]
need(len(aps) == 1, "one postgres AuthorizationPolicy: %d" % len(aps))
ap = aps[0]
ns, spec = ap["metadata"]["namespace"], ap["spec"]
clusters = [d["metadata"]["name"] for d in data if d.get("kind") == "Cluster" and d.get("apiVersion", "").startswith("postgresql.cnpg.io/")]
need(clusters == ["t-schnappy-postgres"], "the data chart's CNPG clusters: %s" % clusters)
cl = clusters[0]
need(spec.get("selector") == {"matchLabels": {"cnpg.io/cluster": cl}}, "its selector: %s" % spec.get("selector"))
need(spec.get("action") == "ALLOW", "its action: %s" % spec.get("action"))
need((ap["metadata"].get("annotations") or {}).get("istio.io/dry-run") == "true", "enforced by default - each environment turns its own dry run off")
jobs = [d for d in data if d.get("kind") == "Job" and d["metadata"]["name"] == cl + "-init-users"]
need(len(jobs) == 1, "one init-users Job: %d" % len(jobs))
init_sa = jobs[0]["spec"]["template"]["spec"].get("serviceAccountName")
need(bool(init_sa) and init_sa != "default", "the init-users Job runs as %r" % init_sa)
need(any(d.get("kind") == "ServiceAccount" and d["metadata"]["name"] == init_sa for d in data),
     "the init-users ServiceAccount %s not rendered by the data chart" % init_sa)
# CNPG's instances run as a ServiceAccount named as their cluster
want = sorted(["cluster.local/ns/%s/sa/t-schnappy-%s" % (ns, w) for w in ("monitor", "admin", "chat", "chess", "masi", "agentmemory")]
              + ["cluster.local/ns/%s/sa/%s" % (ns, cl), "cluster.local/ns/%s/sa/%s" % (ns, init_sa)])
rules = spec.get("rules") or []
need(len(rules) == 2, "two rules: %d" % len(rules))
first, second = rules
need(set(first) == {"from", "to"} and len(first["from"]) == 1 and set(first["from"][0]) == {"source"}, "the 5432 rule: %s" % first)
need(set(first["from"][0]["source"]) == {"principals"}, "5432 admits by more than principals: %s" % first["from"][0]["source"])
need(sorted(first["from"][0]["source"]["principals"]) == want, "5432's principals: %s" % first["from"][0]["source"]["principals"])
need(first["to"] == [{"operation": {"ports": ["5432"]}}], "the 5432 rule's ports: %s" % first["to"])
need(second == {"to": [{"operation": {"ports": ["8000"]}}]}, "the 8000 rule (any source: the operator, the liveness pinger): %s" % second)
PY_POSTGRES_AP
# Strimzi's broker: its own policy, the Kafka clients (masi among them) and Kafka's backup Job, on 9092 alone
sk=$(ap t-schnappy-strimzi-kafka)
echo "$sk" | grep -q 'strimzi.io/cluster: t-schnappy$' && echo "$sk" | grep -q 'strimzi.io/broker-role: "true"$' \
  || fail "the strimzi-kafka AuthorizationPolicy does not select Strimzi's brokers by cluster and role"
echo "$sk" | grep -q 'strimzi.io/name:' && fail "the strimzi-kafka AuthorizationPolicy selects by strimzi.io/name (<cluster>-<pool>: a pool renamed leaves the brokers unselected)"
# exactly these principals, in its own namespace, one ALLOW rule: a principal more (a '*', another namespace's), a rule
# more or DENY would reopen Kafka (or close it) with every name above still present
sk_ns=$(echo "$sk" | awk '$1 == "namespace:" { print $2; exit }')
[ "$(echo "$sk" | awk '$1 == "action:" { print $2 }')" = ALLOW ] || fail "the strimzi-kafka AuthorizationPolicy must be ALLOW"
want=$(for who in monitor admin chat chess centrifugo kafka masi kafka-backup; do echo "cluster.local/ns/$sk_ns/sa/t-schnappy-$who"; done | sort)
got=$(echo "$sk" | grep -oE '^ +- [^ ]+$' | grep -v -- '- from:\|- operation:\|- source:' | sed 's/^ *- //' | grep -vE '^(from|to|source|operation):' | sort)
[ "$got" = "$want" ] || fail "the strimzi-kafka AuthorizationPolicy must admit exactly the Kafka clients, the broker and the backup Job in its namespace: $(echo $got)"
echo "$sk" | grep -qE 'notPrincipals|namespaces:|ipBlocks|requestPrincipals' && fail "the strimzi-kafka AuthorizationPolicy admits by more than principals"
[ "$(echo "$sk" | grep -c '^    - from:$')" = 1 ] || fail "the strimzi-kafka AuthorizationPolicy must have one rule"
[ "$(echo "$sk" | grep -c 'ports: \["9092"\]')" = 1 ] || fail "the strimzi-kafka AuthorizationPolicy must allow 9092 alone"
# in dry run until a day's traffic shows no client it would refuse (its comment): enforcing it is a decision, not a drift
echo "$sk" | grep -q 'istio.io/dry-run: "true"$' || fail "the strimzi-kafka AuthorizationPolicy is enforced - its dry run (shadow_denied read over a day) comes first"
ap t-schnappy-admin-http | grep -q 'sa/t-schnappy-masi$' || fail "admin-http does not admit masi (user provisioning)"
mh=$(ap t-schnappy-masi-http)
echo "$mh" | grep -q 'schnappy-infra-gateway-istio$' || fail "masi-http does not admit the gateway"
[ "$(echo "$mh" | grep -c 'sa/t-schnappy-')" = 1 ] || fail "masi-http must admit no in-mesh service caller (only gateway, prometheus, hyperfoil)"
# Centrifugo: the gateway reaches the WebSocket path alone - its admin UI, server API and /metrics share the port (from
# 2026-04-25 to 2026-12-11 the policy named istio-system, where no gateway runs, and every browser got 403)
ap t-schnappy-centrifugo > .ci-out/centrifugo-ap.yaml
helm template t helm/schnappy-realtime/ --set centrifugo.externalSecret.enabled=true --set gateway.enabled=true \
  --set gateway.name=g --set gateway.namespace=n --set gateway.hosts.app=app.example > .ci-out/realtime.yaml || fail "schnappy-realtime did not render with its gateway"
python3 .woodpecker/realtime-edge.py .ci-out/centrifugo-ap.yaml .ci-out/realtime.yaml || fail "Centrifugo's edge (above)"
helm template t helm/schnappy-realtime/ --set centrifugo.externalSecret.enabled=true --set gateway.enabled=true \
  --set gateway.name=g --set gateway.namespace=n > /dev/null 2>&1 \
  && fail "schnappy-realtime renders a gateway without the app's host: no page could connect"
bh=$(ap t-schnappy-masi-browser-http)
[ -n "$bh" ] || fail "masi-browser AuthorizationPolicy not rendered"
[ "$(echo "$bh" | grep -c 'cluster.local/')" = 1 ] && echo "$bh" | grep -q 'sa/t-schnappy-masi$' && echo "$bh" | grep -q 'ports: \["3000"\]' \
  || fail "masi-browser policy must admit exactly masi's principal on 3000"
echo "$bh" | grep -q 'gateway-istio\|hyperfoil' && fail "masi-browser policy admits the gateway or hyperfoil"
echo "$mesh" | awk '/^kind: DestinationRule$/ { on = 1 } on && /^  name: / { print $2; on = 0 }' | grep -qx 't-schnappy-masi-browser' || fail "no DestinationRule for masi-browser"
echo "$mesh" | awk '/^kind: DestinationRule$/ { on = 1 } on && /^  name: / { print $2; on = 0 }' | grep -qx 't-schnappy-masi' || fail "no DestinationRule for masi"
# the route in BOTH files: longest prefix beats /api, so the failure mode is forgetting one
r1=$(echo "$mesh" | awk '/^# Source: schnappy-mesh\/templates\/httproutes.yaml/ { on = 1 } /^# Source: / && !/httproutes.yaml/ { on = 0 } on')
echo "$r1" | awk '/^  name: t-schnappy-masi-route$/ { on = 1 } on && /^---/ { exit } on' | grep -q 'value: /api/masi }' || fail "masi route missing from httproutes.yaml"
ext=$(helm template t helm/schnappy-mesh/ --set gateway.enabled=false --set gateway.external.enabled=true \
  --set gateway.external.hostname=x.example --set gateway.external.gatewayName=g --set gateway.external.gatewayNamespace=n \
  --show-only templates/httproutes-external.yaml)
echo "$ext" | awk '/^  name: t-schnappy-masi-route$/ { on = 1 } on && /^---/ { exit } on' | grep -q 'value: /api/masi }' || fail "masi route missing from httproutes-external.yaml"
echo "$ext" | awk '/^  name: t-schnappy-masi-route$/ { on = 1 } on && /^---/ { exit } on' | grep -q 'name: t-schnappy-masi$' || fail "external masi route points at the wrong backend"
# Centrifugo's subscription tokens: admin signs them, so its route names their path in both files - unnamed it falls to /api,
# monitor's, which has none (2026-04 to 2026-12: no chat or chess page ever got one)
for r in "$r1" "$ext"; do
  echo "$r" | awk '/^  name: t-schnappy-admin-route$/ { on = 1 } on && /^---/ { exit } on' | grep -q 'value: /api/realtime }' \
    || fail "the subscription tokens' path (/api/realtime) is not on admin's route in both httproutes files"
done
ku=$(helm template t helm/schnappy-data/ --set postgres.password=test --set strimzi.enabled=true --set kafka.scram.enabled=true --show-only templates/kafka-users.yaml 2>/dev/null \
  | awk '/^  name: schnappy-masi$/ { on = 1 } on && /^---/ { exit } on')
[ -n "$ku" ] || fail "KafkaUser schnappy-masi not rendered"
echo "$ku" | grep -q 'name: "user.events"' && echo "$ku" | grep -q 'name: "masi-user"' || fail "KafkaUser schnappy-masi lost user.events or the masi-user group"
echo "$ku" | grep -q 'Write' && fail "KafkaUser schnappy-masi must not write"

# --- schnappy-data: Jobs are Argo Sync hooks; every postgres database is wired end to end ---
# Lint renders defaults, where cnpg and vault are off: the init-users Job and every
# ExternalSecret are invisible to it. Render them here.
data() { helm template t helm/schnappy-data/ --set postgres.password=test --set cnpg.enabled=true --set vault.secretsEnabled=true "$@"; }
rendered=$(data)

# every app with a database here is admitted to Postgres by name, masi too (it got in only through the namespace's
# default allow until 2026-10-18: a tighter default would have cut masi alone off its database)
# per-statement statistics and the exporter's metrics: off unless asked (each restarts Postgres), on where asked, never
# on an ephemeral cluster
cl=$(data --show-only templates/cnpg-cluster.yaml)
echo "$cl" | grep -qE 'pg_stat_statements|prometheus\.io' && fail "statement statistics or exporter annotations on by default"
cl=$(data --set postgres.statStatements=true --set postgres.exporterMetrics=true --show-only templates/cnpg-cluster.yaml)
echo "$cl" | grep -q '^      pg_stat_statements.max: "5000"$' || fail "statStatements: no pg_stat_statements.max parameter"
echo "$cl" | grep -q '^      pg_stat_statements.track: "top"$' || fail "statStatements: no pg_stat_statements.track parameter"
echo "$cl" | awk '/^  inheritedMetadata:/ {m=1} m && /prometheus.io\/port: "9187"/ {print "ok"; exit}' | grep -q ok \
  || fail "exporterMetrics: the pods are not annotated with the exporter's port"
cl=$(data --set cnpg.ephemeral=true --set postgres.statStatements=true --set postgres.exporterMetrics=true --show-only templates/cnpg-cluster.yaml)
echo "$cl" | grep -qE 'pg_stat_statements|prometheus\.io' && fail "statement statistics or exporter annotations on an ephemeral cluster"
# the Istio pods' scrape: always Istio's merged endpoint 15020, never the port a pod annotation names (CNPG writes its
# exporter's port back over Istio's rewrite)
pm=$(helm template t helm/schnappy-observability/ --set prometheus.enabled=true --show-only templates/podmonitor.yaml)
echo "$pm" | grep -q 'replacement: \$1:15020$' || fail "the Istio pods' scrape address is not the merged endpoint 15020"
echo "$pm" | grep -q '__meta_kubernetes_pod_annotation_prometheus_io_port' && fail "the Istio pods' scrape address follows a pod annotation"
# OpenSearch: off unless asked; on, one node of derived indexes - its image pinned by digest, no index replica (one node),
# the root filesystem read-only, reached by masi alone on 9200 (NetworkPolicy here, AuthorizationPolicy in the mesh)
data --show-only templates/opensearch.yaml >/dev/null 2>&1 && fail "OpenSearch rendered by default"
os=$(data --set opensearch.enabled=true --show-only templates/opensearch.yaml)
echo "$os" | grep -qE '^          image: opensearchproject/opensearch:[0-9.]+@sha256:[0-9a-f]{64}$' || fail "OpenSearch image not pinned by digest"
echo "$os" | awk '/name: cluster.default_number_of_replicas/ {getline; print}' | grep -q 'value: "0"' || fail "OpenSearch indexes would want a replica on one node"
[ "$(echo "$os" | grep -c 'readOnlyRootFilesystem: true')" = 2 ] || fail "OpenSearch's containers not on a read-only root filesystem"
osnp=$(echo "$os" | awk '/^kind: NetworkPolicy$/ {n=1} n && /^---/ {exit} n')
echo "$osnp" | grep -q 'app.kubernetes.io/component: masi$' || fail "OpenSearch's NetworkPolicy does not admit masi"
[ "$(echo "$osnp" | grep -c 'app.kubernetes.io/component:')" = 2 ] || fail "OpenSearch's NetworkPolicy admits more than masi"
echo "$osnp" | grep -q 'port: 9200$' || fail "OpenSearch's NetworkPolicy not on 9200"
osap=$(helm template t helm/schnappy-mesh/ --show-only templates/authorization-policies.yaml | awk '/name: t-schnappy-opensearch$/ {a=1} a && /^---/ {exit} a')
[ "$(echo "$osap" | grep -c 'sa/t-schnappy-')" = 1 ] && echo "$osap" | grep -q 'sa/t-schnappy-masi$' || fail "OpenSearch's AuthorizationPolicy admits more or other than masi"
helm template t helm/schnappy-mesh/ --show-only templates/service-accounts.yaml | grep -q 'name: t-schnappy-opensearch$' || fail "no OpenSearch ServiceAccount"
# masi's side of it (masiService.search.enabled): the one switch gives masi the address of OpenSearch's Service, ONE egress
# rule, to OpenSearch's pods on 9200, and the two alerts of the search; off, as by default, none of the three (a masi
# without the address throws the outbox's entries away every 5 s: its age reads 0 and its indexes NaN, nothing to watch)
ossvc=$(echo "$os" | awk '/^kind: Service$/ {s=1} s && /^---/ {exit} s')
echo "$ossvc" | grep -q '^  name: t-schnappy-opensearch$' && echo "$ossvc" | grep -q '^      port: 9200$' || fail "OpenSearch's Service is not t-schnappy-opensearch on 9200"
ms=$(helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set alerts.enabled=true --set masiService.enabled=true \
  --set masiService.search.enabled=true)
msdoc() { echo "$ms" | awk -v k="$1" -v n="$2" '/^---/ { on = 0; k1 = 0 } $0 == "kind: " k { k1 = 1 } k1 && $0 == "  name: " n { on = 1; k1 = 0 } on'; }
[ "$(envv "$(msdoc Deployment t-schnappy-masi)" MASI_SEARCH_URL)" = '"http://t-schnappy-opensearch:9200"' ] || fail "masi's search address is not OpenSearch's Service"
mseg=$(sect "$(msdoc NetworkPolicy t-schnappy-masi-service)" egress)
[ "$(echo "$mseg" | grep -c 'port: 9200$')" = 1 ] || fail "masi with its search on must reach 9200 in exactly one egress rule"
# that rule whole (to the next rule's start, comments aside): its peer carries labels OpenSearch's pods carry (the
# StatefulSet's pod template), its component among them, and it is that one peer on that one port
osrule=$(echo "$mseg" | awk '/^ *#/ { next } /^    - / { if (hit) exit; blk = "" } { blk = blk "\n" $0 } /port: 9200$/ { hit = 1 } END { if (hit) print blk }')
ospeer=$(echo "$osrule" | grep 'app.kubernetes.io/' | sed 's/^ *//')
ospod=$(echo "$os" | awk '/^kind: StatefulSet$/ {s=1} s && /^  template:/ {t=1} t && /^    spec:/ {exit} t' | grep 'app.kubernetes.io/' | sed 's/^ *//')
echo "$ospeer" | grep -qx 'app.kubernetes.io/component: opensearch' && [ -n "$ospod" ] && [ -z "$(echo "$ospeer" | grep -vxF "$ospod")" ] \
  || fail "masi's egress rule on 9200 does not select OpenSearch's pods: $(echo "$ospeer" | tr '\n' ' ')"
[ "$(echo "$osrule" | grep -c '^        - \(podSelector\|namespaceSelector\|ipBlock\)')" = 1 ] && [ "$(echo "$osrule" | grep -c 'port: ')" = 1 ] \
  || fail "masi's egress rule on 9200 has more than OpenSearch's pods and that port"
msrules=$(msdoc PrometheusRule t-schnappy-app-alerts)
for a in MasiSearchBehind MasiSearchNotReady; do echo "$msrules" | grep -q "alert: $a\$" || fail "masi with its search on has no $a alert"; done
echo "$dep" | grep -q 'name: MASI_SEARCH_URL$' && fail "masi has a search address with its search switched off"
echo "$meg" | grep -q 'port: 9200$' && fail "masi's policy reaches 9200 with its search switched off"
echo "$rules" | grep -q 'alert: MasiSearch' && fail "a search alert rendered with masi's search switched off"
pgnp=$(data --set networkPolicies.enabled=true --show-only templates/network-policies.yaml | awk '/^---/ { on = 0 } /^  name: t-schnappy-cnpg-postgres$/ { on = 1 } on')
[ -n "$pgnp" ] || fail "no cnpg-postgres NetworkPolicy rendered"
for c in monitor admin chat chess masi; do
  echo "$pgnp" | grep -q "app.kubernetes.io/component: $c\$" || fail "the Postgres policy does not admit $c"
done

# A plain synced Job with a sync-wave is immutable once its template changes (a database added,
# an image bumped): Argo's patch fails and rolls the whole data sync back (s3gw-buckets
# 2026-06-29, init-users 2026-09-17). Such Jobs must be Sync hooks with BeforeHookCreation.
# `sync-options: Delete=true` is merely Argo's default (it guards nothing) and must not reappear.
jobs=$(echo "$rendered" | awk '
  function emit() { if (kind == "Job") print name "|" hook "|" del "|" wave "|" opts }
  /^---/ { emit(); kind = name = hook = del = wave = opts = ""; next }
  /^kind: / { kind = $2 }
  kind == "Job" && /^  name: / && name == "" { name = $2 }
  kind == "Job" && /^    argocd.argoproj.io\/hook: / { hook = $2 }
  kind == "Job" && /^    argocd.argoproj.io\/hook-delete-policy: / { del = $2 }
  kind == "Job" && /^    argocd.argoproj.io\/sync-wave: / { gsub(/"/, "", $2); wave = $2 }
  kind == "Job" && /^    argocd.argoproj.io\/sync-options: / { opts = $2 }
  END { emit() }')
[ -n "$jobs" ] || fail "schnappy-data rendered no Job"
for line in $jobs; do
  name=${line%%|*}; rest=${line#*|}; hook=${rest%%|*}; rest=${rest#*|}; del=${rest%%|*}; rest=${rest#*|}; wave=${rest%%|*}; opts=${rest#*|}
  [ -z "$opts" ] || fail "Job $name carries sync-options '$opts'; make it a Sync hook instead"
  [ "${wave:-0}" -lt 1 ] || [ "$hook" = "Sync" ] || fail "Job $name has sync-wave $wave but is not a Sync hook"
  [ "$hook" != "Sync" ] || [ "$del" = "BeforeHookCreation" ] || fail "hook Job $name lacks hook-delete-policy BeforeHookCreation"
done

# Every postgres.databases[].name must yield an ExternalSecret <fullname>-postgres-<db> reading
# <prefix>/postgres-<db> with DB_PASSWORD, and the init-users Job must consume THAT Secret
# for DB_PASSWORD_<DB> and carry the psql block that creates the role and database.
names=$(helm show values helm/schnappy-data/ | awk '
  /^postgres:/ { p = 1; next }  p && /^[^ ]/ { p = 0 }
  p && /^  databases:/ { d = 1; next }  p && d && /^  [^ ]/ { d = 0 }
  p && d && /^    - name: / { print $3 }')
[ -n "$names" ] || fail "postgres.databases is empty in schnappy-data values"
es=$(echo "$rendered" | awk '/^kind: ExternalSecret$/ { e = 1 } e && /^  name: / { print $2; e = 0 }')
init=$(echo "$rendered" | awk '/^# Source: schnappy-data\/templates\/cnpg-init-users.yaml/ { on = 1; next } /^---/ { on = 0 } on')
[ -n "$init" ] || fail "init-users Job not rendered"
# the init-users NetworkPolicy selects this label; a drift here silently isolates the pod
echo "$init" | grep -q '^        app.kubernetes.io/name: postgres-init-users$' || fail "init-users pod lost the postgres-init-users label the NetworkPolicy selects"
for db in $names; do
  # names go unquoted into SQL and, upper-cased, into an env-var name
  echo "$db" | grep -Eq '^[a-z][a-z0-9_]*$' || fail "postgres.databases name '$db' is not a plain lowercase identifier"
  up=$(echo "$db" | tr '[:lower:]' '[:upper:]')
  echo "$es" | grep -qx "t-schnappy-postgres-$db" || fail "no ExternalSecret t-schnappy-postgres-$db"
  echo "$rendered" | awk -v n="t-schnappy-postgres-$db" '/^---/ { on = 0 } $0 == "  name: " n { on = 1 } on' \
    | grep -A2 'secretKey: DB_PASSWORD$' | grep -q "key: secret/data/schnappy/postgres-$db\$" \
    || fail "ExternalSecret t-schnappy-postgres-$db does not read DB_PASSWORD from postgres-$db"
  echo "$init" | grep -A4 "^            - name: DB_PASSWORD_$up\$" | grep -q "name: t-schnappy-postgres-$db\$" \
    || fail "init-users DB_PASSWORD_$up does not read Secret t-schnappy-postgres-$db"
  echo "$init" | grep -q "CREATE ROLE $db LOGIN;" || fail "init-users has no CREATE ROLE for $db"
  echo "$init" | grep -q "ALTER ROLE $db PASSWORD :'pw';" || fail "init-users does not set $db's password from the psql variable"
  echo "$init" | grep -q "CREATE DATABASE $db OWNER $db;" || fail "init-users has no CREATE DATABASE for $db"
done
# Hand the hook script to init-users-script-test.sh (a later CI step with a real
# Postgres): the args block scalar is the 14-space-indented body after `- |`.
echo "$init" | awk '
  /^            - \|$/ { on = 1; next }
  on && /^              / { sub(/^              /, ""); print; next }
  on && /^$/ { print; next }
  on { exit }' > .ci-out/init-users.sh
[ -s .ci-out/init-users.sh ] || fail "could not extract the init-users script"
# kubelet rewrites container args before the shell sees them: `$(NAME)` becomes
# the env value and `$$` becomes `$`. Refuse the former (nothing here wants it)
# and apply the latter, so the tested script is the one the pod actually runs.
grep -Eq '\$\([A-Za-z_][A-Za-z0-9_]*\)' .ci-out/init-users.sh && fail "init-users script contains a \$(NAME) reference kubelet would expand"
sed -i 's/\$\$/$/g' .ci-out/init-users.sh
sh -n .ci-out/init-users.sh || fail "init-users script is not valid sh"
echo "$names" | tr ' ' '\n' | grep -v '^$' > .ci-out/init-users.databases

# --- hook Jobs: each bounded on the Job (Argo waits for a hook, a rollback by revert behind it, and fails it only once
# Kubernetes fails the Job); each in-pod wait bounded by the clock; k6's deadline fits two whole tries (a cold one
# retried), derived from its wait and k6's own maxDuration
job_deadline() { awk '/^spec:/ {s=1; next} /^[^ ]/ {s=0} s && /^  activeDeadlineSeconds:/ {print $2}'; }
k6=$(helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set smokeTest.enabled=true --show-only templates/k6-postsync-job.yaml)
schema=$(helm template t helm/schnappy-data/ --show-only templates/scylla-schema-job.yaml)
# the gateway's Service customised by Istio from the Gateway's parametersRef - no hook patches it after (a kubectl Job
# did until 2026-11-18): the Gateway names the ConfigMap, the ConfigMap's service sets the LAN address and Cluster
gw=$(mesh $lan --set gateway.loadBalancerIP=192.0.2.7 --show-only templates/gateway.yaml)
python3 - "$gw" <<'PY_GATEWAY_OPTIONS' || fail "the gateway's Service not customised as it must be (said above)"
import sys, yaml
docs = [d for d in yaml.safe_load_all(sys.argv[1]) if isinstance(d, dict)]
kinds = sorted(d["kind"] for d in docs)
if kinds != ["ConfigMap", "Gateway"]:
    sys.exit("gateway.yaml renders %s - a Gateway and its options alone (no patch Job, no RBAC for one)" % kinds)
gw = next(d for d in docs if d["kind"] == "Gateway"); cm = next(d for d in docs if d["kind"] == "ConfigMap")
ref = ((gw["spec"].get("infrastructure") or {}).get("parametersRef")) or {}
if ref != {"group": "", "kind": "ConfigMap", "name": cm["metadata"]["name"]}:
    sys.exit("the Gateway's parametersRef %s does not name its ConfigMap %s" % (ref, cm["metadata"]["name"]))
svc = yaml.safe_load(cm["data"]["service"])
if svc != {"spec": {"externalIPs": ["192.0.2.7"], "externalTrafficPolicy": "Cluster"}}:
    sys.exit("the gateway's Service options %s - the LAN address and Cluster alone" % svc)
# Istio reads the options in the Gateway's own namespace; the Service a ClusterIP, the controller's own label
if cm["metadata"].get("namespace") != gw["metadata"].get("namespace") or not gw["metadata"].get("namespace"):
    sys.exit("the options ConfigMap in %s, the Gateway in %s - Istio reads it in the Gateway's" % (cm["metadata"].get("namespace"), gw["metadata"].get("namespace")))
if (gw["metadata"].get("annotations") or {}).get("networking.istio.io/service-type") != "ClusterIP" \
        or (gw["spec"]["infrastructure"].get("labels") or {}).get("gateway.istio.io/managed") != "istio.io-gateway-controller":
    sys.exit("the Gateway's Service type (ClusterIP) or its managed label (istio.io-gateway-controller) gone")
PY_GATEWAY_OPTIONS
chinit=$(helm template t helm/schnappy-observability/ --set clickhouse.enabled=true \
  --show-only templates/clickhouse-init-job.yaml | awk '/^kind: Job$/ {j=1} /^---/ {j=0} j')
# the logs schema reaches ClickHouse as written (the ConfigMap and the Job as rendered: chcfg, chinit). clickhouse-config-
# start applies files/clickhouse-logs-schema.sql in ClickHouse; on ten the init Job applies the ConfigMap's logs-schema.sql
# - that file byte for byte, mounted at /sql, copied, its TTL put in, run whole. A Job that stopped applying it, or a key
# serving another file, left logs.podlogs without fsync with every check green (2026-12-05)
printf '%s\n---\n%s\n' "$chcfg" "$chinit" > .ci-out/ch-schema-path.yaml
python3 - .ci-out/ch-schema-path.yaml helm/schnappy-observability/files/clickhouse-logs-schema.sql <<'PY_CH_SCHEMA' \
  || fail "the logs schema does not reach ClickHouse as written"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
cm = next(d for d in docs if d["kind"] == "ConfigMap")
pod = next(d for d in docs if d["kind"] == "Job")["spec"]["template"]["spec"]
if cm["data"].get("logs-schema.sql", "").rstrip("\n") != open(sys.argv[2]).read().rstrip("\n"):
    sys.exit("the ConfigMap's logs-schema.sql is not files/clickhouse-logs-schema.sql")
vol = next((v for v in pod["volumes"] if v["name"] == "sql"), {}).get("configMap", {})
if vol.get("name") != cm["metadata"]["name"] or {"key": "logs-schema.sql", "path": "logs-schema.sql"} not in vol.get("items", []):
    sys.exit("the init Job's sql volume is not the ConfigMap's logs-schema.sql: %s" % vol)
c = pod["containers"][0]
if not any(m["name"] == "sql" and m["mountPath"] == "/sql" for m in c["volumeMounts"]):
    sys.exit("the init Job does not mount its sql volume at /sql")
lines = [l.strip() for l in c["command"][-1].splitlines()]
def at(pred):
    return next((i for i, l in enumerate(lines) if pred(l)), -1)
cp = at(lambda l: l == "cp /sql/logs-schema.sql /tmp/logs-schema.sql")
ttl = at(lambda l: l.startswith("sed -i ") and "__TTL_DAYS__" in l and l.endswith(" /tmp/logs-schema.sql"))
run = at(lambda l: l.startswith("clickhouse-client ") and l.endswith(" --multiquery < /tmp/logs-schema.sql"))
if not 0 <= cp < ttl < run:
    sys.exit("the init Job does not copy /sql/logs-schema.sql, put its TTL in and run it whole (lines %d, %d, %d)" % (cp, ttl, run))
PY_CH_SCHEMA
# five databases, production's count: the deadline grows with them
users=$(helm template t helm/schnappy-data/ --set cnpg.enabled=true --set 'postgres.databases[0].name=a' \
  --set 'postgres.databases[1].name=b' --set 'postgres.databases[2].name=c' --set 'postgres.databases[3].name=d' \
  --set 'postgres.databases[4].name=e' \
  --show-only templates/cnpg-init-users.yaml)
sqsetup=$(helm template t helm/schnappy-sonarqube/ --set sonarqube.enabled=true --set sonarqube.setup.enabled=true \
  --set vault.secretsEnabled=true --set 'sonarqube.setup.projects[0].key=p1' --set 'sonarqube.setup.projects[0].name=P one' \
  --set 'sonarqube.setup.projects[0].gate=Service' \
  $(for i in 1 2 3 4 5 6 7 8; do printf -- "--set sonarqube.setup.projects[%s].key=p%s --set sonarqube.setup.projects[%s].name=p%s " $i $((i + 1)) $i $((i + 1)); done) \
  --show-only templates/sonarqube-setup-job.yaml)
# production's count (infra's schnappy-sonarqube values: 9): its deadline grows with them
[ "$(echo "$sqsetup" | grep -c 'api/projects/search?q=')" = 9 ] || fail "the sonarqube setup not rendered with production's 9 projects"
# the setup script as the pod runs it, for .woodpecker/sonarqube-setup-script-test.sh
echo "$sqsetup" | awk '/^            - \|$/ {s=1; next} s && /^          [a-z]/ {exit} s {sub(/^              /, ""); print}' \
  > .ci-out/sonarqube-setup.sh
grep -q '^set -eu$' .ci-out/sonarqube-setup.sh || fail "the sonarqube setup script not extracted"
pcleanup=$(helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set previewMode=true --set previewNumber=7 \
  --show-only templates/preview-cleanup-job.yaml | awk '/^kind: Job$/ {j=1} /^---/ {j=0} j')
# the scripts as their pods run them, for .woodpecker/hook-scripts-test.sh: the first "- |" block of each Job
first_script() { awk '/^ *- \|$/ {s=1; match($0, /^ */); ind=RLENGTH + 2; next} s && /^ *[a-zA-Z][a-zA-Z_]*:/ && match($0, /^ */) && RLENGTH < ind {exit} s {print substr($0, ind + 1)}'; }
echo "$schema" | first_script > .ci-out/scylla-schema.sh
echo "$pcleanup" | awk '/^kind: Job$/ {j=1} /^---/ {j=0} j' | first_script > .ci-out/preview-cleanup.sh
for s in scylla-schema preview-cleanup; do
  grep -q '^set -eu$' ".ci-out/$s.sh" || fail "the $s hook script not extracted"
done
s3jobs=$(helm template t helm/schnappy-data/ --set s3gw.enabled=true --set s3gw.existingSecret=s --set s3gw.storage.size=1Gi \
  --set 's3gw.buckets={a}' --set 's3gw.bucketOwners[0].bucket=a' --set 's3gw.bucketOwners[0].vaultPath=p' \
  --set vault.secretsEnabled=true --show-only templates/s3gw-buckets-job.yaml)
# the hook Job templates judged below, by chart and file: every one the scan of the charts finds must be among them
judged="schnappy/templates/k6-postsync-job.yaml schnappy-data/templates/scylla-schema-job.yaml
schnappy-observability/templates/clickhouse-init-job.yaml
schnappy-data/templates/cnpg-init-users.yaml schnappy-sonarqube/templates/sonarqube-setup-job.yaml
schnappy/templates/preview-cleanup-job.yaml schnappy-data/templates/s3gw-buckets-job.yaml"
# every loop that sleeps - nested, one-line, its "do" on the next line - reads the clock inside it (a read in a loop
# nested in it counts: it runs each round), the bound set before it on a line of its own (not a comment). A loop is a
# for/while/until starting a statement
clock_bound() { awk '/^ *#/ {next} /^ *(start=[^;]*; )?end=\$\(\( \$\(date \+%s\) \+ [0-9]+ \)\)$/ {e=1}
  { opens = gsub(/(^ *|[;&|(] *)(for|while|until) /, "&"); closes = gsub(/(^|[ ;])done($|[ ;)])/, "&") }
  { for (k = 0; k < opens; k++) {d++; slp[d] = 0; clk[d] = 0} }
  d && /-lt "\$end"/ {for (k = 1; k <= d; k++) clk[k] = 1}
  d && /(^|[ ;])sleep / {slp[d] = 1}
  { for (k = 0; k < closes && d > 0; k++) {if (slp[d] && !(e && clk[d])) bad = 1; d--} }
  END {exit bad}'; }
# each "- |" script block's first command (blank and comment lines aside) is set -e
set_e_first() { awk '/^ *- \|$/ {s=1; next} s && /^ *(#|$)/ {next} s {if ($0 !~ /^ *set -e/) bad=1; s=0} END {exit bad}'; }
# a hook's deadline holds its waits (the end= seconds, one after another: summed), 120 s, and each call at its own bound
wait_bound() { sed -n 's/.*end=\$(( \$(date +%s) + \([0-9][0-9]*\) )).*/\1/p' | awk '{t += $1} END {if (NR) print t}'; }
# each client call costed by its own time-out, read from the call (continued lines joined): curl --max-time, wget -T,
# cqlsh --connect-timeout + --request-timeout, kubectl the `timeout N` before it, clickhouse-client --connect_timeout +
# --receive_timeout, aws 40 s to start + its connect and read; sq (curl --max-time 10 itself) 10, psql the pod's
# connect and statement time-outs (the first argument). A call without its time-out: "UNBOUNDED <the line>". kubectl in
# a pod is never bounded by its own --request-timeout: any client flag of that kind (--request-timeout, --server,
# --token, ...) makes it drop the in-cluster config and dial localhost:8080 - "OVERRIDE <the line>"
calls_cost() { sed -e ':a' -e '/\\$/N; s/\\\n//; ta' | awk -v psql="$1" '/^ *#/ {next}
  { line = $0
    n = gsub(/(^|[ ;(|&$`'"'"'"])curl /, "&", line)
    for (k = 0; k < n; k++) { if (match(line, /--max-time [0-9]+/)) { split(substr(line, RSTART, RLENGTH), a, " "); t += a[2] } else { print "UNBOUNDED " $0; u = 1; exit } }
    n = gsub(/(^|[ ;(|&$`'"'"'"])wget /, "&", line)
    for (k = 0; k < n; k++) { if (match(line, /-T [0-9]+/)) { split(substr(line, RSTART, RLENGTH), a, " "); t += a[2] } else { print "UNBOUNDED " $0; u = 1; exit } }
    n = gsub(/(^|[ ;(|&$])cqlsh /, "&", line)
    for (k = 0; k < n; k++) { if (match(line, /--connect-timeout=[0-9]+/) && (c = substr(line, RSTART + 18, RLENGTH - 18)) && match(line, /--request-timeout=[0-9]+/)) t += c + substr(line, RSTART + 18, RLENGTH - 18); else { print "UNBOUNDED " $0; u = 1; exit } }
    if (match(line, /(^|[ ;(|&$])kubectl [^;|&]*--(request-timeout|server|token|certificate-authority|insecure-skip-tls-verify|user|cluster|context)[= ]/)) { print "OVERRIDE " $0; u = 1; exit }
    n = gsub(/(^|[ ;(|&$])kubectl /, "&", line); rest = line
    for (k = 0; k < n; k++) { if (match(rest, /(^|[ ;(|&$])timeout [0-9]+ kubectl /)) { split(substr(rest, RSTART, RLENGTH), a, "timeout "); t += a[2] + 0; rest = substr(rest, RSTART + RLENGTH) } else { print "UNBOUNDED " $0; u = 1; exit } }
    n = gsub(/(^|[ ;(|&$])clickhouse-client /, "&", line)
    for (k = 0; k < n; k++) { if (match(line, /--connect_timeout [0-9]+/) && (c = substr(line, RSTART + 18, RLENGTH - 18)) && match(line, /--receive_timeout [0-9]+/)) t += c + substr(line, RSTART + 18, RLENGTH - 18); else { print "UNBOUNDED " $0; u = 1; exit } }
    n = gsub(/(^|[ ;(|&$])aws /, "&", line)
    for (k = 0; k < n; k++) { if (match(line, /--cli-connect-timeout [0-9]+/) && (c = substr(line, RSTART + 22, RLENGTH - 22)) && match(line, /--cli-read-timeout [0-9]+/)) t += 40 + c + substr(line, RSTART + 19, RLENGTH - 19); else { print "UNBOUNDED " $0; u = 1; exit } }
    n = gsub(/(^|[ ;(|&$])sq /, "&", line); t += 10 * n
    n = gsub(/(^|[ ;(|&$])psql /, "&", line); if (n && psql == "") { print "UNBOUNDED " $0; u = 1; exit } t += psql * n }
  END { if (!u) print t + 0 }'; }
# the waits summed: two waits of 100 s and 200 s, one after another, are 300 s
[ "$(printf '%s\n' '  end=$(( $(date +%s) + 100 ))' '  end=$(( $(date +%s) + 200 ))' | wait_bound)" = 300 ] \
  || fail "the waits are not summed"
# clock_bound against hand-built loops: a sleeping loop needs end= before it and a -lt "$end" read in it or a loop inside
cb() { if printf '%s\n' "$@" | clock_bound; then echo pass; else echo fail; fi; }
E='end=$(( $(date +%s) + 30 ))'; R='[ "$(date +%s)" -lt "$end" ] || exit 1'
[ "$(cb "$E" 'for i in $(seq 1 9); do' "  $R" '  sleep 1' 'done')" = pass ] || fail "clock_bound: a bounded loop refused"
[ "$(cb "$E" 'for i in $(seq 1 9); do' '  sleep 1' 'done')" = fail ] || fail "clock_bound: a sleeping loop with no clock read passed"
[ "$(cb "$E" 'for i in $(seq 1 9)' 'do' '  sleep 1' 'done')" = fail ] || fail "clock_bound: do on the next line, no clock, passed"
[ "$(cb 'for i in $(seq 1 9); do' "  $R" '  sleep 1' 'done')" = fail ] || fail "clock_bound: no end= before the loop passed"
[ "$(cb "$E" 'for i in $(seq 1 9); do' "  $R" '  for j in 1 2; do sleep 1; done' 'done')" = fail ] \
  || fail "clock_bound: an inner loop sleeping with the clock only in the outer passed"
[ "$(cb "$E" 'for i in $(seq 1 9); do' "  for j in 1 2; do $R; done" '  sleep 1' 'done')" = pass ] \
  || fail "clock_bound: the clock read in an inner loop refused"
[ "$(cb "$E" "for i in \$(seq 1 9); do $R; sleep 1; done")" = pass ] || fail "clock_bound: a one-line bounded loop refused"
[ "$(cb "$E" 'for i in $(seq 1 9); do sleep 1; done')" = fail ] || fail "clock_bound: a one-line unbounded loop passed"
[ "$(cb "$E" 'for i in $(seq 1 9); do' "  $R" 'done' 'for k in $(seq 1 9); do' '  sleep 1' 'done')" = fail ] \
  || fail "clock_bound: a second loop sleeping without a clock passed"
[ "$(cb "$E" 'x=$(for i in 1 2; do sleep 1; done)')" = fail ] || fail "clock_bound: a loop in a substitution passed"
# each client's call: costed by its own time-out, refused without it
cc() { printf '%s\n' "$1" | calls_cost "${2:-}"; }
[ "$(cc 'curl -fsS --max-time 7 http://x')" = 7 ] && [ "$(cc 'curl -fsS http://x')" = "UNBOUNDED curl -fsS http://x" ] \
  || fail "calls_cost: curl's --max-time not read"
[ "$(cc 'wget -T 9 -qO- http://x')" = 9 ] && [ "$(cc 'wget -qO- http://x')" = "UNBOUNDED wget -qO- http://x" ] \
  || fail "calls_cost: wget's -T not read"
[ "$(cc 'cqlsh --connect-timeout=5 --request-timeout=60 h 9042')" = 65 ] \
  && [ "$(cc 'cqlsh --connect-timeout=5 h 9042')" = "UNBOUNDED cqlsh --connect-timeout=5 h 9042" ] || fail "calls_cost: cqlsh's time-outs not read"
[ "$(cc 'clickhouse-client --connect_timeout 5 --receive_timeout 300 -q x')" = 305 ] \
  && [ "$(cc 'clickhouse-client --connect_timeout 5 -q x')" = "UNBOUNDED clickhouse-client --connect_timeout 5 -q x" ] \
  || fail "calls_cost: clickhouse-client's time-outs not read"
[ "$(cc 'aws --cli-connect-timeout 5 --cli-read-timeout 15 s3 ls')" = 60 ] \
  && [ "$(cc 'aws s3 ls')" = "UNBOUNDED aws s3 ls" ] || fail "calls_cost: aws's time-outs not read"
[ "$(cc 'psql -c x' 65)" = 65 ] && [ "$(cc 'psql -c x')" = "UNBOUNDED psql -c x" ] || fail "calls_cost: psql's bound not taken"
# kubectl: costed by the timeout before each call (10 + 60); its own --request-timeout refused, never costed
[ "$(printf '%s\n' '  timeout 10 kubectl get svc a && break' '  kubectl get x | xargs -r timeout 60 kubectl delete' \
  | calls_cost '')" = "UNBOUNDED   kubectl get x | xargs -r timeout 60 kubectl delete" ] \
  || fail "a kubectl call without its timeout is not refused"
[ "$(printf '%s\n' '  timeout 10 kubectl get svc a && break' '  timeout 10 kubectl get x | xargs -r timeout 60 kubectl delete' \
  | calls_cost '')" = 80 ] || fail "kubectl calls are not costed by their timeouts"
case $(echo '  timeout 10 kubectl --request-timeout=10s get svc a' | calls_cost '') in OVERRIDE*) ;;
  *) fail "a kubectl --request-timeout in a pod is not refused" ;; esac
for pair in "k6:$k6" "schema:$schema" "clickhouse-init:$chinit" "init-users:$users" \
  "sonarqube-setup:$sqsetup" "preview-cleanup:$pcleanup" "s3gw-buckets:$s3jobs"; do
  name=${pair%%:*}; body=${pair#*:}
  [ -n "$(echo "$body" | job_deadline)" ] || fail "the $name hook Job has no activeDeadlineSeconds on its spec"
  echo "$body" | grep -q '^      activeDeadlineSeconds:' && fail "the $name hook Job's deadline on its pod spec bounds one try, not the Job"
  echo "$body" | grep -qE '^ *(until|while) ' && fail "the $name hook Job waits in a loop without a clock bound (until/while)"
  echo "$body" | clock_bound || fail "the $name hook Job's wait reads no clock in its loop (end=\$(( \$(date +%s) + N )) before it, -lt \"\$end\" in it)"
  # every script of it stops at its first failing command: without set -e a failed or timed-out call ran on to "done" and
  # the hook reported success (the Scylla schema)
  echo "$body" | set_e_first || fail "the $name hook Job has a script not starting with set -e"
  w=$(echo "$body" | wait_bound)
  # psql's bound: the pod's PGCONNECT_TIMEOUT and statement_timeout (PGOPTIONS), when the Job sets them
  pc=$(echo "$body" | grep -A1 'name: PGCONNECT_TIMEOUT' | sed -n 's/.*value: "\([0-9]*\)".*/\1/p')
  ps=$(echo "$body" | sed -n 's/.*statement_timeout=\([0-9]*\)s.*/\1/p' | head -1)
  cost=$(echo "$body" | calls_cost "$([ -n "$pc" ] && [ -n "$ps" ] && echo $((pc + ps)))")
  case $cost in
    UNBOUNDED*) fail "the $name hook Job has a call without its time-out: ${cost#UNBOUNDED }" ;;
    OVERRIDE*) fail "the $name hook Job's kubectl drops its in-cluster config (bound it with timeout N): ${cost#OVERRIDE }" ;;
  esac
  [ "$(echo "$body" | job_deadline)" -ge $((${w:-0} + 120 + cost)) ] \
    || fail "the $name hook Job's deadline $(echo "$body" | job_deadline) s cannot hold its ${w:-0} s of waits, 120 s and its calls' $cost s"
  ttl=$(echo "$body" | awk '/^spec:/ {s=1; next} /^[^ ]/ {s=0} s && /^  ttlSecondsAfterFinished:/ {print $2}')
  [ -z "$ttl" ] || [ "$ttl" -ge 86400 ] \
    || fail "the $name hook Job deletes itself $ttl s after it ends: a failed one keeps its pod and log until the next sync"
done
hooks=""
for f in helm/*/templates/*.yaml; do
  awk '/^---/ {if (job && hook) print FILENAME; job=hook=0; next} /^kind: Job *$/ {job=1}
    /^    "?(argocd\.argoproj\.io|helm\.sh)\/hook"?:/ {hook=1} END {if (job && hook) print FILENAME}' "$f" | grep -q . \
    && hooks="$hooks ${f#helm/}"
  awk -v f="$f" '/^---/ {if (job && hook && !dl) {print f; bad=1} job=hook=dl=0; next}
    /^kind: Job *$/ {job=1} /^    "?(argocd\.argoproj\.io|helm\.sh)\/hook"?:/ {hook=1} /^  activeDeadlineSeconds:/ {dl=1}
    END {if (job && hook && !dl) {print f; bad=1}; exit bad}' "$f" || fail "$f: a hook Job without activeDeadlineSeconds on its spec"
done
echo "$users" | grep -A1 'name: PGCONNECT_TIMEOUT' | grep -q 'value: "5"' \
  || fail "init-users' psql calls are not bounded (PGCONNECT_TIMEOUT)"
echo "$users" | grep -A1 'name: PGOPTIONS' | grep -q 'statement_timeout=[0-9]*s.*lock_timeout=[0-9]*s' \
  || fail "init-users' statements are not bounded (PGOPTIONS statement_timeout and lock_timeout)"
# the options as the pod gets them, for .woodpecker/init-users-script-test.sh
echo "$users" | grep -A1 'name: PGOPTIONS' | sed -n 's/.*value: "\(.*\)".*/\1/p' > .ci-out/init-users.pgoptions
[ "$(echo "$chinit" | grep -c -- '--connect_timeout 5 --receive_timeout 10')" -ge 1 ] \
  || fail "clickhouse-init's wait call is not bounded (--connect_timeout, --receive_timeout)"
# every Job of schnappy-data is a hook: the data apps compare no Job (infra's data-envs ignores none of their fields)
for f in helm/schnappy-data/templates/*.yaml; do
  awk '/^---/ {if (job && !hook) bad=1; job=hook=0; next} /^kind: Job *$/ {job=1}
    /^    "?(argocd\.argoproj\.io|helm\.sh)\/hook"?:/ {hook=1} END {if (job && !hook) bad=1; exit bad}' "$f" \
    || fail "$f: a schnappy-data Job that is no hook (the data apps would compare it, its labels and selector set by Kubernetes)"
done
for h in $hooks; do
  case " $(echo $judged) " in *" $h "*) ;; *) fail "hook Job template $h is not among the judged ones (add its render)";; esac
done
wait_s=$(echo "$k6" | sed -n 's/.*end=\$(( \$(date +%s) + \([0-9][0-9]*\) )).*/\1/p' | head -1)
k6_max=$(sed -n "s/.*maxDuration: '\([0-9][0-9]*\)m'.*/\1/p" helm/schnappy/files/smoke-test.js | head -1)
[ -n "$k6_max" ] || fail "smoke-test.js gives k6 no maxDuration (k6's default 10 m makes a try outlast any deadline)"
# per try: the wait (its last sleep and curl past the clock), k6, 30 s, the pod's start (60 s); the backoff 10 s
sleep_s=$(echo "$k6" | sed -n 's/^ *sleep \([0-9][0-9]*\)$/\1/p' | head -1)
curl_s=$(echo "$k6" | sed -n 's/.*curl .*--max-time \([0-9][0-9]*\).*/\1/p' | head -1)
[ -n "$sleep_s" ] && [ -n "$curl_s" ] || fail "the k6 hook's wait: its sleep or its curl --max-time not found"
need=$(( 2 * (wait_s + sleep_s + curl_s + k6_max * 60 + 30 + 60) + 10 ))
[ "$(echo "$k6" | job_deadline)" -ge "$need" ] || fail "the k6 hook's deadline $(echo "$k6" | job_deadline) s cannot hold two tries ($need s)"

# --- the s3gw bucket hook Job: its deadline holds two passes of every aws call at its worst and the pod's start ----
# aws-cli v2 starts in seconds on a free CPU, in ~37 s on a loaded node (the upgrade copy's build, 2026-10-11: 120 s
# for three buckets, a policy and a listing ran out, Argo's sync failed)
buckets_job=$(helm template t helm/schnappy-data/ --set s3gw.enabled=true --set s3gw.existingSecret=s --set s3gw.storage.size=1Gi \
  --set 's3gw.buckets={a,b,c}' --set 's3gw.publicReadBuckets={c}' --set 's3gw.bucketOwners[0].bucket=c' \
  --set 's3gw.bucketOwners[0].vaultPath=p' --set vault.secretsEnabled=true --show-only templates/s3gw-buckets-job.yaml)
[ "$(echo "$buckets_job" | awk '/- name: create-buckets$/ {c = 1} c && /requests: \{ cpu: / {sub(/.*cpu: /, ""); sub(/m.*/, ""); print; exit}')" -ge 500 ] \
  || fail "the bucket Job's aws-cli container requests under 500m CPU (a loaded node shares CPU by request: aws-cli starved at 25m)"
# each call bounded: aws-cli's own defaults are 60 s connect and read, three attempts
[ "$(echo "$buckets_job" | grep -c -- '--cli-connect-timeout 5 --cli-read-timeout 15 ')" -eq 2 ] \
  && echo "$buckets_job" | grep -A1 'name: AWS_MAX_ATTEMPTS' | grep -q 'value: "2"' \
  || fail "the bucket Job's aws calls are not each bounded (timeouts on s3() and the listing, AWS_MAX_ATTEMPTS 2)"
calls=$(echo "$buckets_job" | grep -oE '(^ *|[|&;] *)(s3|aws) ' | wc -l)
connect=$(echo "$buckets_job" | sed -n 's/.*--cli-connect-timeout \([0-9]*\) .*/\1/p' | head -1)
read_s=$(echo "$buckets_job" | sed -n 's/.*--cli-read-timeout \([0-9]*\) .*/\1/p' | head -1)
attempts=$(echo "$buckets_job" | grep -A1 'name: AWS_MAX_ATTEMPTS' | sed -n 's/.*value: "\([0-9]*\)".*/\1/p')
[ -n "$connect" ] && [ -n "$read_s" ] && [ -n "$attempts" ] || fail "the bucket Job's call bounds not found"
# two passes of every call at its worst (40 s to start aws-cli on a loaded node, its attempts of connect and read) and
# 120 s for the pod's start
need=$(( 120 + 2 * calls * (40 + attempts * (connect + read_s)) ))
# each bucket owner's container (bucketOwners): its admin calls each bounded by timeout, two passes of its four calls
echo "$buckets_job" | grep 'versitygw admin' | grep -v '^ *#' | grep -v 'timeout [0-9][0-9]* versitygw admin' | grep . \
  && fail "a versitygw admin call without its timeout (above)"
owners=$(echo "$buckets_job" | grep -c '^ *va() { timeout [0-9][0-9]* versitygw admin ' || true)
[ "$owners" -eq 1 ] || fail "the bucket owner's container not found in the bucket Job ($owners)"
owner_bound=$(echo "$buckets_job" | sed -n 's/^ *va() { timeout \([0-9][0-9]*\) versitygw admin .*/\1/p' | head -1)
need=$(( need + owners * 2 * 4 * owner_bound ))
have=$(echo "$buckets_job" | job_deadline)
[ "$calls" -ge 8 ] || fail "the bucket Job's aws calls not found ($calls of 3 heads, 3 creates, a policy, a listing)"
[ "${have:-0}" -ge "$need" ] || fail "the s3gw bucket Job's deadline ${have:-none} s cannot hold two passes of $calls aws calls at their worst, the owner's admin calls and the pod's start ($need s)"

# --- a bucket owner's key and Hyperfoil's: never the s3gw root's ---------------------------------------------------
# the account owning a bucket (s3gw.bucketOwners) reads its key from its own Vault entry (none given: refused); Hyperfoil
# reads its own entry (hyperfoil.s3VaultPath) - never the root's (Vault's s3gw entry: every bucket and the admin API) -
# under the keys its CronJob and Job read
own() { helm template t helm/schnappy-data/ --set s3gw.enabled=true --set s3gw.existingSecret=s --set s3gw.storage.size=1Gi \
  --set vault.secretsEnabled=true --set postgres.password=x --set 's3gw.bucketOwners[0].bucket=c' "$@" \
  --show-only templates/external-secrets.yaml 2>&1; }
[ "$(own --set 's3gw.bucketOwners[0].vaultPath=p' | grep -c 'key: secret/data/schnappy/p$')" -eq 2 ] \
  || fail "the bucket owner's key is not read from its own Vault entry"
own | grep -q 'each needs its vaultPath' || fail "a bucket owner without its vaultPath is not refused"
hf() { helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set hyperfoil.enabled=true \
  --set vault.secretsEnabled=true --set hyperfoil.clientSecretName=hf --show-only "templates/$1"; }
hf_es=$(hf hyperfoil-external-secret.yaml) || fail "Hyperfoil's ExternalSecret did not render"
echo "$hf_es" | grep -q 'key: secret/data/schnappy/s3gw$' && fail "Hyperfoil reads the s3gw root key"
[ "$(echo "$hf_es" | grep -c 'key: secret/data/schnappy/s3gw-hyperfoil$')" -eq 2 ] || fail "Hyperfoil's S3 key is not its own Vault entry"
# every key the owner's container and Hyperfoil's pods read, traced to what writes it: the owner's key from its own
# ExternalSecret (access_key as ACCESS_KEY, secret_key as SECRET_KEY), the root's from s3gw's Secret (the admin calls
# alone), its bucket and the gateway's own port; Hyperfoil's MINIO_USER and MINIO_PASSWORD from S3_ACCESS_KEY and
# S3_SECRET_KEY, written from its Vault entry's access_key and secret_key - a swap or a root key in the owner's place fails
helm template t helm/schnappy-data/ --set s3gw.enabled=true --set s3gw.existingSecret=s3root --set s3gw.storage.size=1Gi \
  --set vault.secretsEnabled=true --set postgres.password=x --set 's3gw.bucketOwners[0].bucket=c' \
  --set 's3gw.bucketOwners[0].vaultPath=p' --show-only templates/s3gw-buckets-job.yaml \
  --show-only templates/external-secrets.yaml --show-only templates/s3gw-service.yaml > .ci-out/s3gw-owner.yaml \
  || fail "the bucket owner's render failed"
{ hf hyperfoil-external-secret.yaml; echo ---; hf hyperfoil-load-cronjob.yaml; echo ---; hf hyperfoil-stress-job.yaml; } \
  > .ci-out/hf-keys.yaml || fail "Hyperfoil's renders failed"
python3 - .ci-out/s3gw-owner.yaml .ci-out/hf-keys.yaml <<'PY_S3_KEYS' || fail "a key read is not the one written (said above)"
import sys, yaml
def need(ok, why):  # an explicit exit: an assert would be stripped under PYTHONOPTIMIZE
    if not ok:
        sys.exit(why)
def docs(f):
    return [d for d in yaml.safe_load_all(open(f)) if isinstance(d, dict)]
def refs(container):  # env name -> (secret, key) or its value
    out = {}
    for e in container.get("env", []):
        r = (e.get("valueFrom") or {}).get("secretKeyRef")
        out[e["name"]] = (r["name"], r["key"]) if r else e.get("value")
    return out
def written(es):  # (target secret, key) -> (Vault key, property)
    return {(es["spec"]["target"]["name"], d["secretKey"]): (d["remoteRef"]["key"], d["remoteRef"]["property"]) for d in es["spec"]["data"]}
data = docs(sys.argv[1])
job = [d for d in data if d["kind"] == "Job"][0]
(init,) = job["spec"]["template"]["spec"]["initContainers"]
env = refs(init)
owner = [d for d in data if d["kind"] == "ExternalSecret" and d["metadata"]["name"] == "t-schnappy-s3gw-owner-c"]
need(len(owner) == 1, "the owner's ExternalSecret not rendered")
w = written(owner[0])
need(env["OWNER_ACCESS_KEY"] == ("t-schnappy-s3gw-owner-c", "ACCESS_KEY") and env["OWNER_SECRET_KEY"] == ("t-schnappy-s3gw-owner-c", "SECRET_KEY"),
     "the owner's key not read from its own Secret: %s %s" % (env["OWNER_ACCESS_KEY"], env["OWNER_SECRET_KEY"]))
need(w.get(env["OWNER_ACCESS_KEY"]) == ("secret/data/schnappy/p", "access_key") and w.get(env["OWNER_SECRET_KEY"]) == ("secret/data/schnappy/p", "secret_key"),
     "the owner's Secret not written from its Vault entry's access_key and secret_key: %s" % w)
need(env["ADMIN_ACCESS_KEY"] == ("s3root", "ACCESS_KEY") and env["ADMIN_SECRET_KEY"] == ("s3root", "SECRET_KEY"),
     "the admin calls not signed with s3gw's own key: %s %s" % (env["ADMIN_ACCESS_KEY"], env["ADMIN_SECRET_KEY"]))
need(env["BUCKET"] == "c", "the owner's bucket: %s" % env["BUCKET"])
svc = [d for d in data if d["kind"] == "Service"][0]
port = [p["port"] for p in svc["spec"]["ports"]][0]
need(env["S3_ENDPOINT"] == "http://%s:%d" % (svc["metadata"]["name"], port), "the gateway's endpoint %s, its Service %s:%d" % (env["S3_ENDPOINT"], svc["metadata"]["name"], port))
hf = docs(sys.argv[2])
hw = written([d for d in hf if d["kind"] == "ExternalSecret"][0])
need(hw.get(("hf", "S3_ACCESS_KEY")) == ("secret/data/schnappy/s3gw-hyperfoil", "access_key")
     and hw.get(("hf", "S3_SECRET_KEY")) == ("secret/data/schnappy/s3gw-hyperfoil", "secret_key"),
     "Hyperfoil's S3 keys not written from its Vault entry's access_key and secret_key: %s" % hw)
for d in hf:
    if d["kind"] not in ("CronJob", "Job"):
        continue
    spec = d["spec"]["jobTemplate"]["spec"]["template"]["spec"] if d["kind"] == "CronJob" else d["spec"]["template"]["spec"]
    for c in spec["containers"]:
        e = refs(c)
        if "MINIO_USER" in e or "MINIO_PASSWORD" in e:
            need(e.get("MINIO_USER") == ("hf", "S3_ACCESS_KEY") and e.get("MINIO_PASSWORD") == ("hf", "S3_SECRET_KEY"),
                 "%s %s reads %s %s" % (d["kind"], d["metadata"]["name"], e.get("MINIO_USER"), e.get("MINIO_PASSWORD")))
PY_S3_KEYS
# its uploads never ask to create the bucket: a role-user account (the bucket's owner) gets 403 on CreateBucket, which
# rclone's copyto sends first unless told the bucket exists (versitygw 1.11, rclone 1.75: the index upload failed)
for c in hyperfoil-load-configmap.yaml hyperfoil-stress-configmap.yaml; do
  hf "$c" | grep -q 'RCLONE_CONFIG_S3_NO_CHECK_BUCKET=true$' || fail "$c's rclone may ask to create the bucket (no_check_bucket)"
done
# the owner's container renders only where its key's ExternalSecret does: bucketOwners without Vault refused
helm template t helm/schnappy-data/ --set s3gw.enabled=true --set s3gw.existingSecret=s --set s3gw.storage.size=1Gi \
  --set 's3gw.bucketOwners[0].bucket=c' --set 's3gw.bucketOwners[0].vaultPath=p' --show-only templates/s3gw-buckets-job.yaml 2>&1 \
  | grep -q 'bucketOwners needs vault.secretsEnabled' || fail "bucket owners without Vault are not refused"
for t in hyperfoil-load-cronjob.yaml hyperfoil-stress-job.yaml; do
  for k in $(hf "$t" | sed -n 's/^ *key: \(S3_[A-Z_]*\)$/\1/p'); do
    echo "$hf_es" | grep -q "secretKey: $k$" || fail "$t reads $k, which Hyperfoil's ExternalSecret does not write"
  done
  [ "$(hf "$t" | grep -c '^ *key: S3_')" -eq 2 ] || fail "$t reads no S3 key"
done

# --- every Job's pods are out of Velero's backups -------------------------------------------------------------------
# a Job's pod that ends while a backup reads its volumes fails that volume and the whole backup is PartiallyFailed
# (the weekly backup, every week until 2026-10-11: hyperfoil-load at 03:00 and the hourly etcd-backup); the pods
# hold nothing to restore, the Job objects stay in the backup. Each Job and CronJob kind in a template carries the
# label on its pod template, where Velero reads it (read by indentation; the hyperfoil CronJob's render read too)
# the Job/CronJob kinds in a file and the pod templates of those carrying the label: "<kinds> <labelled>"
label_counts() { awk '/^---/ {injob = 0; st = 0; next} /^ *$/ {next} {ind = match($0, /[^ ]/) - 1}
    /^ *kind: / {injob = 0} /^ *kind: (Job|CronJob) *$/ {jobs++; injob = 1}
    st && ind <= t {st = 0} st == 2 && ind <= t + 2 {st = 0} st == 3 && ind <= t + 4 {st = 0}
    /^ *template: *$/ {t = ind; st = 1; next}
    st == 1 && ind == t + 2 && /metadata: *$/ {st = 2; next}
    st == 2 && ind == t + 4 && /labels: *$/ {st = 3; next}
    st == 3 && ind == t + 6 && injob && /velero\.io\/exclude-from-backup: "true"/ {marks++; st = 0}
    END {print jobs + 0, marks + 0}' "$1"; }
# its guard on the kind: a labelled Deployment beside an unlabelled Job counts nothing for the Job
printf '%s\n' 'kind: Deployment' 'spec:' '  template:' '    metadata:' '      labels:' \
  '        velero.io/exclude-from-backup: "true"' '---' 'kind: Job' 'spec:' '  template:' '    metadata:' \
  '      labels:' '        app: x' > .ci-out/label-fixture.yaml
[ "$(label_counts .ci-out/label-fixture.yaml)" = "1 0" ] || fail "the label count credits a non-Job's pod template to a Job"
for f in helm/*/templates/*.yaml; do
  got=$(label_counts "$f")
  [ "${got% *}" -le "${got#* }" ] || fail "$f: ${got% *} Job/CronJob kind(s), ${got#* } pod template(s) with velero.io/exclude-from-backup"
  seen=$(( ${seen:-0} + ${got% *} ))
done
[ "${seen:-0}" -ge 10 ] || fail "the label check saw ${seen:-0} Job/CronJob kinds in the charts (11 there): the scan reads nothing"
hf=$(helm template t helm/schnappy/ --set site.dnsResolver=10.43.0.10 --set hyperfoil.enabled=true \
  --show-only templates/hyperfoil-load-cronjob.yaml)
echo "$hf" | awk '/^      template:/{t=1} t && /^          labels:/{l=1; next} l && !/^            /{exit} l' \
  | grep -q 'velero.io/exclude-from-backup: "true"' \
  || fail "the hyperfoil-load CronJob's pod template lacks velero.io/exclude-from-backup (it runs into the weekly backup)"

# --- schnappy-observability: Tempo's config follows its image's major --------------------------------------------
# the tag read after the last "/" and before any "@sha256:" pin: a digest read as the version picked Tempo 2's config
# for a pinned Tempo 3, and a registry's port is no tag; no version tag at all fails the render. The registry-port case
# does not guard the template's split on "/": without it these checks pass too (measured 2026-10-08) - a port is
# digits alone, never a version's "N.", so no valid reference tells the two apart; the case stays as a reference read
tempo() {
  helm template t helm/schnappy-observability/ --set tempo.enabled=true --set "tempo.image=$1" \
    --show-only templates/tempo-configmap.yaml
}
pin=sha256:$(printf '%064d' 0)
for img in grafana/tempo:3.0.1 "grafana/tempo:3.0.1@$pin" registry.local:5000/grafana/tempo:3.0.1; do
  cfg=$(tempo "$img") || fail "tempo.image $img did not render"
  echo "$cfg" | grep -q '^    live_store:$' || fail "tempo.image $img: not Tempo 3's config"
  echo "$cfg" | grep -q '^    ingester:$' && fail "tempo.image $img: Tempo 2's ingester in Tempo 3's config"
done
for img in grafana/tempo:2.7.2 "grafana/tempo:2.7.2@$pin" registry.local:5000/grafana/tempo:2.7.2; do
  cfg=$(tempo "$img") || fail "tempo.image $img did not render"
  echo "$cfg" | grep -q '^    ingester:$' || fail "tempo.image $img: not Tempo 2's config"
  echo "$cfg" | grep -q '^    live_store:$' && fail "tempo.image $img: Tempo 3's live store in Tempo 2's config"
done
err=$(tempo "grafana/tempo@$pin" 2>&1 >/dev/null) && fail "tempo.image with a digest and no tag rendered"
echo "$err" | grep -q 'no version tag' || fail "unexpected error: $err"

# --- schnappy-observability: ClickHouse restarts on a changed config ------------------------
# its config and users are subPath mounts, never updated in a running pod: the pod's checksum follows both files'
# content (the system logs' TTL, 2026-10-16, waited for an unrelated restart otherwise)
f=helm/schnappy-observability/files
ch=$(helm template t helm/schnappy-observability/ --set clickhouse.enabled=true --set clickhouse.password=x \
  --show-only templates/clickhouse-statefulset.yaml) || fail "ClickHouse's StatefulSet did not render"
want=$(cat "$f/clickhouse-config.xml" "$f/clickhouse-users.xml" | sha256sum | cut -d' ' -f1)
echo "$ch" | grep -q "^        checksum/config: $want\$" || fail "ClickHouse's pod checksum is not its config's and users' ($want)"

# --- schnappy-observability: the labels the backup alerts select on, kube-state-metrics' ---------
# PostgresBackupFailed and PostgresBackupStuck tell a running backup from a failed one by the condition's reason;
# ScyllaBackupMissed and NeverSucceeded join Manager's tasks by task_id and pick the backups by task_type - each label
# gone from the custom-resource config, the alert never fires (or fires during every backup)
ksm=$(helm template t helm/schnappy-observability/ --set prometheus.enabled=true --set kubeStateMetrics.enabled=true \
  --show-only templates/kube-state-metrics-custom-resources.yaml) \
  || fail "kube-state-metrics' custom resources did not render"
for label in 'reason: \[reason\]' 'task_id: \[status, taskID\]' 'task_type: \[spec, type\]'; do
  echo "$ksm" | grep -qE "^ +$label\$" || fail "kube-state-metrics' custom resources lost the label the alerts select on: $label"
done

# --- schnappy-data: ScyllaDB's own arguments reach the ScyllaCluster ------------------------------
# production's memory reserve rides scyllaArgs (infra's values): the operator appends it to ScyllaDB's command line
sc() { helm template t helm/schnappy-data/ --set postgres.password=x --set scyllaOperator.enabled=true \
  --set scyllaOperator.version=1 --set scyllaOperator.agentVersion=1 --show-only templates/scylla-cluster.yaml "$@"; }
sc --set 'scyllaOperator.scyllaArgs=--reserve-memory 512M' | grep -qx '  scyllaArgs: "--reserve-memory 512M"' \
  || fail "scyllaOperator.scyllaArgs did not reach the ScyllaCluster's spec.scyllaArgs"
sc | grep -q 'scyllaArgs:' && fail "a ScyllaCluster without scyllaArgs set rendered one"

echo "chart render checks: OK"
