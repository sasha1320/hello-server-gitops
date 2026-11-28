{{- define "hello-server.name" -}}
{{- .Chart.Name -}}
{{- end -}}

{{- define "hello-server.fullname" -}}
{{- printf "%s-%s" .Release.Name .Chart.Name -}}
{{- end -}}

{{- define "hello-server.labels" -}}
app: {{ include "hello-server.fullname" . }}
{{- end -}}
