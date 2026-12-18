{{/*
Name of the Secret holding the gateway credentials.
*/}}
{{- define "unified-api-gateway.secretName" -}}
{{- if .Values.secret.create -}}
{{- printf "%s-secret" (include "common.names.fullname" .) -}}
{{- else -}}
{{- required "secret.existingSecret is required when secret.create=false" .Values.secret.existingSecret -}}
{{- end -}}
{{- end -}}
