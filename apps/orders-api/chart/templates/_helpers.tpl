{{- define "orders-api.labels" -}}
app.kubernetes.io/part-of: platform-lab
app.kubernetes.io/managed-by: {{ .Release.Service }}
platform-lab/environment: {{ required "environment is required" .Values.environment }}
{{- end }}

{{- define "orders-api.selector" -}}
app.kubernetes.io/name: orders-api
{{- end }}

{{- define "orders-api.image" -}}
{{- $d := required "image.digest is required (sha256:...); the release pipeline sets it" .Values.image.digest -}}
{{- if not (hasPrefix "sha256:" $d) }}{{ fail "image.digest must start with sha256:" }}{{ end -}}
{{ .Values.image.repository }}@{{ $d }}
{{- end }}

{{/* Fault injection is a drill tool: the chart refuses it in production. */}}
{{- define "orders-api.faultRate" -}}
{{- $r := toString .Values.faultInjection.errorRate -}}
{{- if and (eq .Values.environment "production") (ne $r "0") }}{{ fail "faultInjection.errorRate must be \"0\" in production" }}{{ end -}}
{{ $r }}
{{- end }}

{{/* Database connection settings shared by the app, the migration Job and the backup. */}}
{{- define "orders-api.dbEnv" -}}
- name: DB_HOST
  value: orders-db
- name: DB_USER
  valueFrom: { secretKeyRef: { name: orders-db, key: username } }
- name: DB_PASSWORD
  valueFrom: { secretKeyRef: { name: orders-db, key: password } }
- name: DB_NAME
  valueFrom: { secretKeyRef: { name: orders-db, key: database } }
{{- end }}

{{- define "orders-api.podSecurity" -}}
runAsNonRoot: true
runAsUser: 65532
runAsGroup: 65532
seccompProfile: { type: RuntimeDefault }
{{- end }}

{{- define "orders-api.containerSecurity" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities: { drop: [ALL] }
{{- end }}

{{/* Postgres and its backup run on the control-plane node; see docs/adr/0004-backups.md. */}}
{{- define "orders-api.controlPlane" -}}
nodeSelector: { node-role.kubernetes.io/control-plane: "" }
tolerations:
  - { key: node-role.kubernetes.io/control-plane, operator: Exists, effect: NoSchedule }
{{- end }}
