#!/bin/sh
# The CNPG backups as schnappy-data renders them for production: the ScheduledBackup runs once a day - CNPG's schedule
# has a seconds field first, so the 5-field "30 1 * * *" ran at second 30 of minute 1 of EVERY hour (production: an
# hourly base backup from 2026-04 to 2026-10, thousands of them) - and the store keeps a bounded window. Every cluster
# backs up through the Barman Cloud plugin (CNPG-I; CloudNativePG's in-tree barmanObjectStore is removed in 1.32): its
# ObjectStore (<cluster>-objectstore: the store, its keys, retention, the plugin's sidecar), its plugins entry (that
# ObjectStore and the archive's name), the ScheduledBackup's plugin method, a recovery's external cluster through it.
set -eu
out=$(helm template t helm/schnappy-data/ --namespace schnappy-production --set postgres.password=test \
  --set cnpg.enabled=true --set cnpg.backup=true --set cnpg.backupEndpoint=http://store:9000 \
  --set cnpg.backupSecret=store-secret --set cnpg.backupServerName=schnappy-production-postgres-pg18)
fails=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: got '$2', want '$3'"; fails=$((fails + 1)); fi; }
# a render's document of one kind (its kind: line to the next ---; one of that kind in each render read), comments dropped
doc() { printf '%s\n' "$1" | awk -v k="kind: $2" '/^---/ { on = 0 } $0 == k { on = 1 } on && !/^ *#/'; }
# the block a line opens in a document: that line and each line after it indented deeper, as "line;line;..." (blank
# lines skipped) - indentation kept, so a key one level off is a different block
block() { printf '%s\n' "$1" | awk -v start="$2" '
  on && /^ *$/ { next }
  on { match($0, /^ */); if (RLENGTH <= ind) exit; printf "%s;", $0; next }
  $0 == start { on = 1; match($0, /^ */); ind = RLENGTH; printf "%s;", $0 }'; }
lines() { for l in "$@"; do printf '%s;' "$l"; done; }
# the plugin's shape in a render with backups on: $1 the render, $2 whose, $3 the cluster, $4 the store's Secret, $5 the
# archive's name. The ObjectStore's configuration is the in-tree barmanObjectStore's without its serverName (the plugin's
# CRD refuses one: the Cluster's plugin parameters name the archive) - WAL and data gzip, as they were
plugin_backup() {
  check "$2: the Cluster archives through the Barman Cloud plugin - its entry names the ObjectStore and the archive" \
    "$(block "$(doc "$1" Cluster)" '  plugins:')" \
    "$(lines '  plugins:' '    - name: barman-cloud.cloudnative-pg.io' '      isWALArchiver: true' '      parameters:' \
      "        barmanObjectName: $3-objectstore" "        serverName: $5")"
  check "  no in-tree backup left: no backup section in the Cluster, no barmanObjectStore anywhere" \
    "$(doc "$1" Cluster | grep -c '^  backup:') $(printf '%s\n' "$1" | grep -v '^ *#' | grep -c barmanObjectStore)" "0 0"
  check "  its ObjectStore: one, barmancloud.cnpg.io/v1, named <cluster>-objectstore" \
    "$(printf '%s\n' "$1" | grep -c '^kind: ObjectStore$') $(printf '%s\n' "$1" | grep -B1 '^kind: ObjectStore$' | grep -c '^apiVersion: barmancloud.cnpg.io/v1$') $(doc "$1" ObjectStore | awk '/^  name:/ { print $2; exit }')" \
    "1 1 $3-objectstore"
  check "  the store: its path and endpoint, the Secret's keys, gzip WAL and data" \
    "$(block "$(doc "$1" ObjectStore)" '  configuration:')" \
    "$(lines '  configuration:' '    destinationPath: s3://postgres-backups/' '    endpointURL: http://store:9000' '    s3Credentials:' \
      '      accessKeyId:' "        name: $4" '        key: ACCESS_KEY' '      secretAccessKey:' "        name: $4" \
      '        key: SECRET_KEY' '    wal:' '      compression: gzip' '    data:' '      compression: gzip')"
  check "  no serverName in the ObjectStore (the plugin's CRD refuses one)" "$(doc "$1" ObjectStore | grep -c serverName)" 0
  # CNPG's CRD wants a positive count ("0d" refused at apply); the plugin's the same pattern
  check "  the store keeps a window (the ObjectStore's spec.retentionPolicy - the Cluster's until the plugin)" \
    "$(doc "$1" ObjectStore | awk '/^  retentionPolicy:/ { gsub(/"/, ""); print $2 }' | grep -cE '^[1-9][0-9]*[dwm]$')" 1
  check "  the plugin's sidecar: 20m CPU and 64Mi asked, a 256Mi memory limit, no CPU limit" \
    "$(block "$(doc "$1" ObjectStore)" '  instanceSidecarConfiguration:')" \
    "$(lines '  instanceSidecarConfiguration:' '    resources:' '      limits:' '        memory: 256Mi' '      requests:' \
      '        cpu: 20m' '        memory: 64Mi')"
  check "  the ScheduledBackup through the plugin (no method is barmanObjectStore's: refused without a backup section)" \
    "$(doc "$1" ScheduledBackup | grep -c '^  method: plugin$') $(block "$(doc "$1" ScheduledBackup)" '  pluginConfiguration:')" \
    "1 $(lines '  pluginConfiguration:' '    name: barman-cloud.cloudnative-pg.io')"
}
# a recovery's external cluster: $1 what, $2 the cluster (its ObjectStore), $3 the archive it reads, $4 the render
recovery_source() {
  check "$1" "$(block "$(doc "$4" Cluster)" '  externalClusters:')" \
    "$(lines '  externalClusters:' '    - name: backup-source' '      plugin:' '        name: barman-cloud.cloudnative-pg.io' \
      '        parameters:' "          barmanObjectName: $2-objectstore" "          serverName: $3")"
}
plugin_backup "$out" "Production's" t-schnappy-postgres store-secret schnappy-production-postgres-pg18
check "  no backupServerName: the archive the cluster's own name (the in-tree default)" \
  "$(helm template t helm/schnappy-data/ --set postgres.password=test --set cnpg.enabled=true --set cnpg.backup=true \
    --set cnpg.backupEndpoint=http://store:9000 --set cnpg.backupSecret=s | awk '/^kind: Cluster$/ { c = 1 } /^---/ { c = 0 } c && /^        serverName:/ { print $2 }')" \
  t-schnappy-postgres
# a disaster recovery (production's values: recovery on, recoveryServerName the archive it reads, a new backupServerName)
prec=$(helm template t helm/schnappy-data/ --namespace schnappy-production --set postgres.password=test --set cnpg.enabled=true \
  --set cnpg.backup=true --set cnpg.backupEndpoint=http://store:9000 --set cnpg.backupSecret=store-secret \
  --set cnpg.recovery=true --set cnpg.recoveryServerName=pg-a --set cnpg.backupServerName=pg-b)
recovery_source "Production's recovery: pg-a's archive through the plugin and the cluster's ObjectStore" t-schnappy-postgres pg-a "$prec"
check "  from it (bootstrap.recovery), the new name archived into, 4 WAL files fetched at a time" \
  "$(doc "$prec" Cluster | grep -c '^      source: backup-source$') $(doc "$prec" Cluster | awk '/^  plugins:/ { p = 1 } p && /^        serverName:/ { print $2 }') $(block "$(doc "$prec" ObjectStore)" '    wal:')" \
  "1 pg-b $(lines '    wal:' '      compression: gzip' '      maxParallel: 4')"
prec=$(helm template t helm/schnappy-data/ --set postgres.password=test --set cnpg.enabled=true --set cnpg.backupEndpoint=http://store:9000 \
  --set cnpg.backupSecret=store-secret --set cnpg.recovery=true --set cnpg.recoveryServerName=pg-a)
check "  with backups off: the ObjectStore still there (the external cluster reads it), nothing archived (no plugins entry)" \
  "$(printf '%s\n' "$prec" | grep -c '^kind: ObjectStore$') $(doc "$prec" Cluster | grep -c '^  plugins:')" "1 0"
recovery_source "  and the archive read the same way" t-schnappy-postgres pg-a "$prec"
check "backups off, or an ephemeral cluster: no ObjectStore, no plugins entry" \
  "$(helm template t helm/schnappy-data/ --set postgres.password=test --set cnpg.enabled=true | grep -cE '^kind: ObjectStore$|^  plugins:') $(helm template t helm/schnappy-data/ --set postgres.password=test --set cnpg.enabled=true --set cnpg.ephemeral=true --set cnpg.backup=true | grep -cE '^kind: ObjectStore$|^  plugins:')" \
  "0 0"
schedule=$(printf '%s\n' "$out" | awk '/^kind: ScheduledBackup/ { s = 1 } s && /^  schedule:/ { gsub(/"/, ""); sub(/^  schedule: /, ""); print; exit }')
# six fields, seconds and minutes and hours fixed, every day: once a day
check "the ScheduledBackup's schedule has CNPG's six fields" "$(echo "$schedule" | awk '{ print NF }')" 6
check "once a day: second, minute and hour fixed, every day of every month" \
  "$(echo "$schedule" | awk '{ print ($1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ && $4 $5 $6 == "***") }')" 1
# SonarQube's own CNPG cluster (schnappy-sonarqube, 2026-11-17) the same: once a day, a bounded window - and its backups
# under a name of their own in the store (CNPG archives only into an empty one; production's is never shared)
sq=$(helm template t helm/schnappy-sonarqube/ --namespace schnappy-infra --set sonarqube.enabled=true --set sonarqube.existingSecret=sq --set vault.secretsEnabled=true \
  --set sonarqube.cnpg.backup=true --set sonarqube.cnpg.backupEndpoint=http://store:9000 \
  --set sonarqube.cnpg.backupServerName=schnappy-sonarqube-pg18)
sq_schedule=$(printf '%s\n' "$sq" | awk '/^kind: ScheduledBackup/ { s = 1 } s && /^  schedule:/ { gsub(/"/, ""); sub(/^  schedule: /, ""); print; exit }')
check "SonarQube's: once a day, CNPG's six fields" \
  "$(echo "$sq_schedule" | awk '{ print (NF == 6 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ && $4 $5 $6 == "***") }')" 1
plugin_backup "$sq" "SonarQube's" t-schnappy-sonarqube-pg t-schnappy-sonarqube-pg-backup-store schnappy-sonarqube-pg18
check "SonarQube's: its first base backup at once (immediate), not the next night" \
  "$(printf '%s\n' "$sq" | awk '/^kind: ScheduledBackup/ { s = 1 } s && /^  immediate:/ { print $2; exit }')" true
# refused renders: the chart's own guards (each a fail with its reason - never a render that ships)
sqr() { helm template t helm/schnappy-sonarqube/ --namespace schnappy-infra --set sonarqube.enabled=true --set sonarqube.existingSecret=sq \
  --set vault.secretsEnabled=true --set sonarqube.cnpg.backupEndpoint=http://store:9000 "$@" 2>&1; }
# the store's name: its own, never production's (the Pis' restore check restores that one) and never none
check "SonarQube's backups under production's server name: refused" \
  "$(sqr --set sonarqube.cnpg.backup=true --set sonarqube.cnpg.backupServerName=schnappy-production-postgres-pg18 | grep -c 'execution error.*restore check reads that one')" 1
check "SonarQube's backups without a server name: refused" \
  "$(sqr --set sonarqube.cnpg.backup=true | grep -c 'execution error.*needs backupServerName')" 1
# the move's stages: SonarQube at 0 renders no setup Job (it would wait 40 minutes for the API and fail the sync)
check "SonarQube at replicas 0: its Deployment at 0, no setup Job" \
  "$(sqr --set sonarqube.replicas=0 | awk '/^kind: Deployment/ { d = 1 } d && /^  replicas:/ { print $2; d = 0 }') $(sqr --set sonarqube.replicas=0 | grep -c '^kind: Job$')" "0 0"
check "  at 1: the setup Job there" "$(sqr | grep -c '^kind: Job$')" 1
# its one database the CNPG cluster, made with SonarQube (the old StatefulSet removed 2026-12-03): without Vault (its
# owner's password) refused
check "SonarQube without Vault: refused (its database's owner secret is Vault's)" \
  "$(sqr --set vault.secretsEnabled=false | grep -c 'execution error.*sonarqube needs vault.secretsEnabled')" 1
check "  and SonarQube's JDBC URL CNPG's read-write service" \
  "$(printf '%s\n' "$sq" | grep -c 'jdbc:postgresql://t-schnappy-sonarqube-pg-rw:5432/sonarqube')" 1
check "recovery into the server name it recovers from: refused" \
  "$(sqr --set sonarqube.cnpg.recovery=true --set sonarqube.cnpg.recoveryServerName=s1 --set sonarqube.cnpg.backup=true --set sonarqube.cnpg.backupServerName=s1 | grep -c 'execution error.*a new backupServerName')" 1
sqrb=$(sqr --set sonarqube.cnpg.recovery=true --set sonarqube.cnpg.recoveryServerName=s1 --set sonarqube.cnpg.backup=true --set sonarqube.cnpg.backupServerName=s2)
check "recovery: from barman (backup-source, the old name), the new name archived into" \
  "$(printf '%s\n' "$sqrb" | awk '/^kind: Cluster/ { c = 1 } /^---/ { c = 0 } c && /source: backup-source|serverName:/ { gsub(/^ +/, ""); printf "%s;", $0 }')" \
  "source: backup-source;serverName: s1;serverName: s2;"
recovery_source "  the old name's archive through the plugin and the cluster's ObjectStore" t-schnappy-sonarqube-pg s1 "$sqrb"
check "  4 WAL files fetched at a time (the ObjectStore's, while recovery is on)" "$(block "$(doc "$sqrb" ObjectStore)" '    wal:')" \
  "$(lines '    wal:' '      compression: gzip' '      maxParallel: 4')"
# the review's (2026-11-17): a recovery is SonarQube's database, owner and Vault's password, and reaches the store
# without backups on; the cluster's own component; Argo never deletes it
rec=$(sqr --set sonarqube.cnpg.recovery=true --set sonarqube.cnpg.recoveryServerName=s1)
# (bootstrap.recovery's block alone: it ends at the spec's next key - the external cluster's plugin has a name: too)
check "recovery: database sonarqube, owner sonarqube, the -owner secret (no app role beside it)" \
  "$(printf '%s\n' "$rec" | awk '/^kind: Cluster/ { c = 1 } /^---/ { c = 0 } c && /^    recovery:/ { r = 1 } r && /^      (database|owner):|^        name:/ { gsub(/^ +/, ""); printf "%s;", $0 } c && /^  [a-z]/ { r = 0 }')" \
  "database: sonarqube;owner: sonarqube;name: t-schnappy-sonarqube-pg-owner;"
check "nothing of the old Postgres rendered, nor read (sonarqube-postgres, an import, an external cluster but its backups)" \
  "$(printf '%s\n' "$sq" "$rec" | grep -c -E 'sonarqube-postgres|^      import:|externalCluster: ') $(printf '%s\n' "$rec" | grep -c '^    - name: backup-source$')" "0 1"
check "  and its pods reach the store with backups off (a drill)" \
  "$(printf '%s\n' "$rec" | awk '/^---/ { n = 0 } /^kind: NetworkPolicy/ { k = 1 } /^kind: / && !/NetworkPolicy/ { k = 0 } k && /^  name: t-schnappy-sonarqube-pg$/ { n = 1 } n && /port: 9000/ { c++ } END { print c + 0 }')" 1
check "  with backups off: its ObjectStore (the store's keys there), nothing archived (no plugins entry)" \
  "$(printf '%s\n' "$rec" | grep -c '^kind: ObjectStore$') $(block "$(doc "$rec" ObjectStore)" '      accessKeyId:') $(doc "$rec" Cluster | grep -c '^  plugins:')" \
  "1 $(lines '      accessKeyId:' '        name: t-schnappy-sonarqube-pg-backup-store' '        key: ACCESS_KEY') 0"
recovery_source "  the archive s1's through the plugin and the cluster's ObjectStore" t-schnappy-sonarqube-pg s1 "$rec"
check "the cluster's component its own (never SonarQube's); Argo never prunes or deletes it" \
  "$(printf '%s\n' "$sq" | awk '/^kind: Cluster/ { c = 1 } /^---/ { c = 0 } c && /app.kubernetes.io\/component:|sync-options:/ { gsub(/^ +/, ""); printf "%s;", $0 }')" \
  "app.kubernetes.io/component: sonarqube-pg;argocd.argoproj.io/sync-options: Prune=false,Delete=false;"
# Grafana's own CNPG cluster (schnappy-observability, 2026-11-17): once a day, a bounded window, its first backup at
# once; its name in the store its own; Grafana's own network policy never selecting its pods
gfr() { helm template t helm/schnappy-observability/ --namespace schnappy-infra --set grafana.enabled=true --set grafana.existingSecret=gf --set vault.secretsEnabled=true \
  --set grafana.cnpg.enabled=true --set grafana.cnpg.backupEndpoint=http://store:9000 "$@" 2>&1; }
gf=$(gfr --set grafana.cnpg.backup=true --set grafana.cnpg.backupServerName=schnappy-grafana-pg18)
check "Grafana's: once a day, CNPG's six fields" \
  "$(printf '%s\n' "$gf" | awk '/^kind: ScheduledBackup/ { s = 1 } s && /^  schedule:/ { gsub(/"/, ""); sub(/^  schedule: /, ""); print; exit }' \
    | awk '{ print (NF == 6 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ && $4 $5 $6 == "***") }')" 1
check "Grafana's: its first base backup at once" \
  "$(printf '%s\n' "$gf" | awk '/^kind: ScheduledBackup/ { s = 1 } s && /^  immediate:/ { print $2; exit }')" true
plugin_backup "$gf" "Grafana's" t-schnappy-grafana-pg t-schnappy-grafana-pg-backup-store schnappy-grafana-pg18
check "Grafana's backups under production's server name: refused" \
  "$(gfr --set grafana.cnpg.backup=true --set grafana.cnpg.backupServerName=schnappy-production-postgres-pg18 | grep -c 'execution error.*restore check reads that one')" 1
check "Grafana's backups without a server name: refused" \
  "$(gfr --set grafana.cnpg.backup=true | grep -c 'execution error.*needs backupServerName')" 1
check "Grafana on CNPG without its cluster: refused; a database neither sqlite nor cnpg: refused" \
  "$(gfr --set grafana.cnpg.enabled=false --set grafana.database=cnpg | grep -c 'execution error.*needs grafana.cnpg.enabled') $(gfr --set grafana.database=mysql | grep -c 'execution error.*sqlite or cnpg')" "1 1"
check "Grafana on CNPG: its database's host, user and password from CNPG's own secret, TLS" \
  "$(gfr --set grafana.database=cnpg | grep -A1 -E 'name: GF_DATABASE_(HOST|SSL_MODE)$' | grep -oE 'value: .*' | tr -d '"' | tr '\n' ';') $(gfr --set grafana.database=cnpg | grep -c 'name: t-schnappy-grafana-pg-app$')" \
  "value: t-schnappy-grafana-pg-rw:5432;value: require; 2"
check "  on sqlite (the default): no GF_DATABASE_ setting at all" "$(gfr | grep -c 'GF_DATABASE_')" 0
check "Grafana's cluster's labels: never Grafana's component (its network policy would select the database's pods)" \
  "$(printf '%s\n' "$gf" | awk '/^kind: Cluster/ { c = 1 } c && /app.kubernetes.io\/component:/ { print $2; exit }')" grafana-postgres
check "  Argo never prunes or deletes it" "$(printf '%s\n' "$gf" | awk '/^kind: Cluster/ { c = 1 } /^---/ { c = 0 } c && /sync-options:/ { print $2 }')" Prune=false,Delete=false
# the review's (2026-11-17): Grafana's probes outlive a migration and a Postgres restart; its connections under the
# mesh's idle cut; a recovery from its own backups (the store's keys and egress with backups off)
gdep=$(gfr --set grafana.database=cnpg | awk '/^kind: Deployment/ { d = 0 } /name: t-schnappy-grafana$/ { d = 1 } d')
check "Grafana: a startup probe (5 minutes), liveness the port alone, readiness /api/health; a 30-minute connection lifetime" \
  "$(printf '%s\n' "$gdep" | grep -A3 'startupProbe:' | grep -c 'path: /api/health') $(printf '%s\n' "$gdep" | grep -A1 'livenessProbe:' | grep -c tcpSocket) $(printf '%s\n' "$gdep" | grep -A1 'name: GF_DATABASE_CONN_MAX_LIFETIME' | grep -c '"1800"')" \
  "1 1 1"
grec=$(gfr --set grafana.cnpg.recovery=true --set grafana.cnpg.recoveryServerName=g1)
check "Grafana's recovery: from barman (g1), database and owner grafana, the store's keys rendered, its pods' egress to the store" \
  "$(printf '%s\n' "$grec" | awk '/^kind: Cluster/ { c = 1 } /^---/ { c = 0 } c && /source: backup-source|serverName: g1|database: grafana|owner: grafana/ { n++ } END { print n }') $(printf '%s\n' "$grec" | grep -c '^  name: t-schnappy-grafana-pg-backup-store$') $(printf '%s\n' "$grec" | awk '/^---/ { n = 0 } /^kind: NetworkPolicy/ { k = 1 } /^kind: / && !/NetworkPolicy/ { k = 0 } k && /^  name: t-schnappy-grafana-pg$/ { n = 1 } n && /port: 9000/ { c++ } END { print c + 0 }')" \
  "4 1 1"
recovery_source "  the archive g1's through the plugin and the cluster's ObjectStore" t-schnappy-grafana-pg g1 "$grec"
check "  with backups off: its ObjectStore there, nothing archived (no plugins entry), 4 WAL files fetched at a time" \
  "$(printf '%s\n' "$grec" | grep -c '^kind: ObjectStore$') $(doc "$grec" Cluster | grep -c '^  plugins:') $(block "$(doc "$grec" ObjectStore)" '    wal:')" \
  "1 0 $(lines '    wal:' '      compression: gzip' '      maxParallel: 4')"
check "  recovery into the server name it recovers from: refused; without one: refused" \
  "$(gfr --set grafana.cnpg.recovery=true --set grafana.cnpg.recoveryServerName=g1 --set grafana.cnpg.backup=true --set grafana.cnpg.backupServerName=g1 | grep -c 'execution error.*a new backupServerName') $(gfr --set grafana.cnpg.recovery=true | grep -c 'execution error.*needs recoveryServerName')" \
  "1 1"
[ "$fails" -eq 0 ] && echo "cnpg-backup-render: ALL-PASS" || { echo "cnpg-backup-render: $fails FAILED"; exit 1; }
