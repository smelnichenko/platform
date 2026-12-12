{{/*
Expand the name of the chart.
*/}}
{{- define "schnappy.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
*/}}
{{- define "schnappy.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "schnappy.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "schnappy.labels" -}}
helm.sh/chart: {{ include "schnappy.chart" . }}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/part-of: schnappy
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "schnappy.selectorLabels" -}}
app.kubernetes.io/name: {{ include "schnappy.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/* ========== PostgreSQL ========== */}}

{{- define "schnappy.postgres.labels" -}}
{{ include "schnappy.labels" . }}
app.kubernetes.io/component: postgres
{{- end }}

{{- define "schnappy.postgres.selectorLabels" -}}
{{- if eq (.Values.cnpg.enabled | toString) "true" }}
cnpg.io/cluster: {{ include "schnappy.postgres.serviceName" . }}
{{- else }}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: postgres
{{- end }}
{{- end }}

{{- define "schnappy.postgres.serviceName" -}}
{{- printf "%s-postgres" (include "schnappy.fullname" .) }}
{{- end }}

{{/* the CNPG cluster's Barman Cloud plugin ObjectStore (cnpg-objectstore.yaml): <cluster>-objectstore */}}
{{- define "schnappy.postgres.objectStoreName" -}}
{{- printf "%s-objectstore" (include "schnappy.postgres.serviceName" .) }}
{{- end }}

{{- define "schnappy.postgres.secretName" -}}
{{- if .Values.postgres.existingSecret }}
{{- .Values.postgres.existingSecret }}
{{- else }}
{{- printf "%s-postgres" (include "schnappy.fullname" .) }}
{{- end }}
{{- end }}

{{/* ========== Valkey ========== */}}

{{- define "schnappy.valkey.labels" -}}
{{ include "schnappy.labels" . }}
app.kubernetes.io/component: valkey
{{- end }}

{{- define "schnappy.valkey.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: valkey
{{- end }}

{{- define "schnappy.valkey.serviceName" -}}
{{- printf "%s-valkey" (include "schnappy.fullname" .) }}
{{- end }}

{{- define "schnappy.valkey.secretName" -}}
{{- if .Values.valkey.existingSecret }}
{{- .Values.valkey.existingSecret }}
{{- else }}
{{- printf "%s-valkey" (include "schnappy.fullname" .) }}
{{- end }}
{{- end }}

{{/* ========== OpenSearch ========== */}}

{{- define "schnappy.opensearch.labels" -}}
{{ include "schnappy.labels" . }}
app.kubernetes.io/component: opensearch
{{- end }}

{{- define "schnappy.opensearch.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: opensearch
{{- end }}

{{- define "schnappy.opensearch.serviceName" -}}
{{- printf "%s-opensearch" (include "schnappy.fullname" .) }}
{{- end }}

{{/* ========== Kafka ========== */}}

{{- define "schnappy.kafka.labels" -}}
{{ include "schnappy.labels" . }}
app.kubernetes.io/component: kafka
{{- end }}

{{- define "schnappy.kafka.selectorLabels" -}}
{{- if eq (.Values.strimzi.enabled | toString) "true" }}
strimzi.io/cluster: {{ include "schnappy.fullname" . }}
strimzi.io/kind: Kafka
{{- else }}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: kafka
{{- end }}
{{- end }}

{{- define "schnappy.kafka.serviceName" -}}
{{- printf "%s-kafka" (include "schnappy.fullname" .) }}
{{- end }}

{{- define "schnappy.kafka.secretName" -}}
{{- if .Values.kafka.existingSecret }}
{{- .Values.kafka.existingSecret }}
{{- else }}
{{- printf "%s-kafka" (include "schnappy.fullname" .) }}
{{- end }}
{{- end }}

{{/* ========== ScyllaDB ========== */}}

{{- define "schnappy.scylla.labels" -}}
{{ include "schnappy.labels" . }}
app.kubernetes.io/component: scylla
{{- end }}

{{- define "schnappy.scylla.selectorLabels" -}}
{{- if eq (.Values.scyllaOperator.enabled | toString) "true" }}
scylla/cluster: {{ include "schnappy.scylla.serviceName" . }}
{{- else }}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: scylla
{{- end }}
{{- end }}

{{- define "schnappy.scylla.serviceName" -}}
{{- printf "%s-scylla" (include "schnappy.fullname" .) }}
{{- end }}

{{/* ========== s3gw (versitygw) — in-cluster S3 object store ========== */}}

{{- define "schnappy.s3gw.labels" -}}
{{ include "schnappy.labels" . }}
app.kubernetes.io/component: s3gw
{{- end }}

{{- define "schnappy.s3gw.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: s3gw
{{- end }}

{{- define "schnappy.s3gw.secretName" -}}
{{- .Values.s3gw.newSecretName | default (required "s3gw.existingSecret must be set (the shared S3 credentials secret)" .Values.s3gw.existingSecret) }}
{{- end }}

{{/* ========== apt-cache ========== */}}

{{- define "schnappy.aptCache.labels" -}}
{{ include "schnappy.labels" . }}
app.kubernetes.io/component: apt-cache
{{- end }}

{{- define "schnappy.aptCache.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: apt-cache
{{- end }}

{{/* ========== Cross-chart selector labels (for NPs referencing pods in other charts) ========== */}}

{{- define "schnappy.monitor.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: monitor
{{- end }}

{{- define "schnappy.admin.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: admin
{{- end }}

{{- define "schnappy.chat.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: chat
{{- end }}

{{- define "schnappy.chess.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: chess
{{- end }}

{{- define "schnappy.masi.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: masi
{{- end }}

{{- define "schnappy.gateway.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: gateway
{{- end }}

{{- define "schnappy.keycloak.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: keycloak
{{- end }}
