{{/* vim: set filetype=mustache: */}}

{{/* Return the Git HTTP image. */}}
{{- define "git-http.image" -}}
{{ include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) }}
{{- end -}}

{{/* git-http owns the credential unless an external producer is selected. */}}
{{- define "git-http.auth.secretName" -}}
{{- default (printf "%s-auth" .Chart.Name) .Values.auth.existingSecret -}}
{{- end -}}

{{- define "git-http.auth.username" -}}
{{- required "auth.username is required for managed Git HTTP authentication" .Values.auth.username -}}
{{- end -}}
