{{- define "app.labels" -}}
app.kubernetes.io/name: {{ .Values.app.name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: idp-portal
idp/environment: {{ .Values.app.environment }}
{{- end }}
{{- define "app.selector" -}}
app.kubernetes.io/name: {{ .Values.app.name }}
app.kubernetes.io/component: web
{{- end }}
{{- define "db.secret" -}}
{{ default (printf "%s-db" .Values.app.name) .Values.postgres.secretName }}
{{- end }}
