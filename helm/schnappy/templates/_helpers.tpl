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

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "schnappy.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "schnappy.labels" -}}
helm.sh/chart: {{ include "schnappy.chart" . }}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/part-of: schnappy
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "schnappy.selectorLabels" -}}
app.kubernetes.io/name: {{ include "schnappy.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/* ========== App (core backend) ========== */}}

{{- define "schnappy.monitor.labels" -}}
{{ include "schnappy.labels" . }}
app.kubernetes.io/component: monitor
{{- end }}

{{- define "schnappy.monitor.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: monitor
{{- end }}

{{- define "schnappy.monitor.serviceName" -}}
{{- printf "%s-monitor" (include "schnappy.fullname" .) }}
{{- end }}

{{/* ========== Site (frontend) ========== */}}

{{- define "schnappy.site.labels" -}}
{{ include "schnappy.labels" . }}
app.kubernetes.io/component: site
{{- end }}

{{- define "schnappy.site.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: site
{{- end }}

{{- define "schnappy.site.serviceName" -}}
{{- printf "%s-site" (include "schnappy.fullname" .) }}
{{- end }}

{{/* ========== Admin ========== */}}

{{- define "schnappy.admin.labels" -}}
{{ include "schnappy.labels" . }}
app.kubernetes.io/component: admin
{{- end }}

{{- define "schnappy.admin.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: admin
{{- end }}

{{- define "schnappy.admin.serviceName" -}}
{{- printf "%s-admin" (include "schnappy.fullname" .) }}
{{- end }}

{{/* ========== Chat ========== */}}

{{- define "schnappy.chat.labels" -}}
{{ include "schnappy.labels" . }}
app.kubernetes.io/component: chat
{{- end }}

{{- define "schnappy.chat.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: chat
{{- end }}

{{- define "schnappy.chat.serviceName" -}}
{{- printf "%s-chat" (include "schnappy.fullname" .) }}
{{- end }}

{{/* ========== Chess ========== */}}

{{- define "schnappy.chess.labels" -}}
{{ include "schnappy.labels" . }}
app.kubernetes.io/component: chess
{{- end }}

{{- define "schnappy.chess.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: chess
{{- end }}

{{- define "schnappy.chess.serviceName" -}}
{{- printf "%s-chess" (include "schnappy.fullname" .) }}
{{- end }}

{{- define "schnappy.masi.labels" -}}
{{ include "schnappy.labels" . }}
app.kubernetes.io/component: masi
{{- end }}

{{- define "schnappy.masi.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: masi
{{- end }}

{{- define "schnappy.masi.serviceName" -}}
{{- printf "%s-masi" (include "schnappy.fullname" .) }}
{{- end }}

{{- define "schnappy.masiBrowser.labels" -}}
{{ include "schnappy.labels" . }}
app.kubernetes.io/component: masi-browser
{{- end }}

{{- define "schnappy.masiBrowser.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: masi-browser
{{- end }}

{{- define "schnappy.masiBrowser.serviceName" -}}
{{- printf "%s-masi-browser" (include "schnappy.fullname" .) }}
{{- end }}

{{/* ========== Gateway ========== */}}




{{/* ========== Secret name helpers (cross-chart references) ========== */}}

{{- define "schnappy.postgres.secretName" -}}
{{- if .Values.postgres }}
{{- if .Values.postgres.existingSecret }}
{{- .Values.postgres.existingSecret }}
{{- else }}
{{- printf "%s-postgres" (include "schnappy.fullname" .) }}
{{- end }}
{{- else }}
{{- printf "%s-postgres" (include "schnappy.fullname" .) }}
{{- end }}
{{- end }}

{{/* Cross-chart: the schnappy-realtime chart creates `<fullname>-centrifugo`
     in the same namespace; admin reads CENTRIFUGO_SUB_TOKEN_SECRET from it. */}}
{{- define "schnappy.centrifugo.secretName" -}}
{{- if and .Values.realtime .Values.realtime.existingSecret }}
{{- .Values.realtime.existingSecret }}
{{- else }}
{{- printf "%s-centrifugo" (include "schnappy.fullname" .) }}
{{- end }}
{{- end }}

{{- define "schnappy.valkey.secretName" -}}
{{- if .Values.valkey }}
{{- if .Values.valkey.existingSecret }}
{{- .Values.valkey.existingSecret }}
{{- else }}
{{- printf "%s-valkey" (include "schnappy.fullname" .) }}
{{- end }}
{{- else }}
{{- printf "%s-valkey" (include "schnappy.fullname" .) }}
{{- end }}
{{- end }}

{{- define "schnappy.valkey.serviceName" -}}
{{- printf "%s-valkey" (include "schnappy.fullname" .) }}
{{- end }}

{{- define "schnappy.ai.secretName" -}}
{{- if .Values.ai.existingSecret }}
{{- .Values.ai.existingSecret }}
{{- else }}
{{- printf "%s-ai" (include "schnappy.fullname" .) }}
{{- end }}
{{- end }}

{{- define "schnappy.mail.secretName" -}}
{{- if .Values.mail.existingSecret }}
{{- .Values.mail.existingSecret }}
{{- else }}
{{- printf "%s-mail" (include "schnappy.fullname" .) }}
{{- end }}
{{- end }}

{{- define "schnappy.webhook.secretName" -}}
{{- if .Values.webhook.existingSecret }}
{{- .Values.webhook.existingSecret }}
{{- else }}
{{- printf "%s-webhook" (include "schnappy.fullname" .) }}
{{- end }}
{{- end }}

{{- define "schnappy.kafka.serviceName" -}}
{{- printf "%s-kafka" (include "schnappy.fullname" .) }}
{{- end }}

{{/* schnappy-data's OpenSearch, by the same names there */}}
{{- define "schnappy.opensearch.serviceName" -}}
{{- printf "%s-opensearch" (include "schnappy.fullname" .) }}
{{- end }}

{{- define "schnappy.opensearch.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: opensearch
{{- end }}

{{- define "schnappy.scylla.serviceName" -}}
{{- printf "%s-scylla" (include "schnappy.fullname" .) }}
{{- end }}

{{/* Cross-chart service name helpers */}}

{{- define "schnappy.postgres.serviceName" -}}
{{- printf "%s-postgres" (include "schnappy.fullname" .) }}
{{- end }}



{{- define "schnappy.keycloak.secretName" -}}
{{- if .Values.keycloak }}
{{- if .Values.keycloak.existingSecret }}
{{- .Values.keycloak.existingSecret }}
{{- else }}
{{- printf "%s-keycloak" (include "schnappy.fullname" .) }}
{{- end }}
{{- else }}
{{- printf "%s-keycloak" (include "schnappy.fullname" .) }}
{{- end }}
{{- end }}

{{/* Cross-chart selector labels (for NPs referencing pods in other charts) */}}

{{- define "schnappy.postgres.selectorLabels" -}}
{{- if eq (.Values.cnpg.enabled | toString) "true" }}
cnpg.io/cluster: {{ include "schnappy.postgres.serviceName" . }}
{{- else }}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: postgres
{{- end }}
{{- end }}

{{- define "schnappy.valkey.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: valkey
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

{{- define "schnappy.scylla.selectorLabels" -}}
{{- if eq (.Values.scyllaOperator.enabled | toString) "true" }}
scylla/cluster: {{ include "schnappy.scylla.serviceName" . }}
{{- else }}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: scylla
{{- end }}
{{- end }}

{{- define "schnappy.elasticsearch.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: elasticsearch
{{- end }}



{{- define "schnappy.alertmanager.selectorLabels" -}}
{{ include "schnappy.selectorLabels" . }}
app.kubernetes.io/component: alertmanager
{{- end }}

{{- define "schnappy.alertmanager.secretName" -}}
{{- if .Values.alertmanager }}
{{- if .Values.alertmanager.existingSecret }}
{{- .Values.alertmanager.existingSecret }}
{{- else }}
{{- printf "%s-alertmanager" (include "schnappy.fullname" .) }}
{{- end }}
{{- else }}
{{- printf "%s-alertmanager" (include "schnappy.fullname" .) }}
{{- end }}
{{- end }}
