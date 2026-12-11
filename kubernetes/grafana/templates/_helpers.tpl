{{- define "grafana.adminUser" -}}
{{- $local := tpl .Values.grafanaConfig.auth.username . -}}
{{- $global := tpl (default "" .Values.global.authenUsers.grafana.user) . -}}
{{- $legacy := tpl (default "" .Values.global.adminUser | toString) . -}}
{{- default (default $local $legacy) $global | required "grafanaConfig.auth.username or global.authenUsers.grafana.user is required" -}}
{{- end -}}

{{- define "grafana.adminSecretName" -}}
{{- if .Values.grafanaConfig.auth.existingSecret -}}
{{- tpl .Values.grafanaConfig.auth.existingSecret . | required "grafanaConfig.auth.existingSecret resolved empty" -}}
{{- else -}}
{{- printf "%s-admin" (include "common.names.fullname" . | trunc 57 | trimSuffix "-") -}}
{{- end -}}
{{- end -}}

{{- define "grafana.adminSecretKey" -}}
{{- tpl .Values.grafanaConfig.auth.existingSecretPasswordKey . | required "grafanaConfig.auth.existingSecretPasswordKey is required" -}}
{{- end -}}

{{/* Chart-managed credentials, including Git/CD keys, always use this Secret. */}}
{{- define "grafana.managedAuthSecretName" -}}
{{- printf "%s-admin" (include "common.names.fullname" . | trunc 57 | trimSuffix "-") -}}
{{- end -}}

{{- define "grafana.databaseSecretName" -}}
{{- if .Values.grafanaConfig.database.auth.existingSecret -}}
{{- tpl .Values.grafanaConfig.database.auth.existingSecret . | required "grafanaConfig.database.auth.existingSecret resolved empty" -}}
{{- else -}}
{{- include "grafana.managedAuthSecretName" . -}}
{{- end -}}
{{- end -}}

{{- define "grafana.databaseSecretKey" -}}
{{- tpl .Values.grafanaConfig.database.auth.existingSecretPasswordKey . | required "grafanaConfig.database.auth.existingSecretPasswordKey is required" -}}
{{- end -}}

{{/* Renderer token: Grafana 13+ rejects the default token whenever a renderer is configured. */}}
{{- define "grafana.rendererTokenEnabled" -}}
{{- if or .Values.renderer.enabled .Values.renderer.url -}}true{{- end -}}
{{- end -}}

{{- define "grafana.rendererTokenSecretName" -}}
{{- if .Values.renderer.auth.existingSecret -}}
{{- tpl .Values.renderer.auth.existingSecret . | required "renderer.auth.existingSecret resolved empty" -}}
{{- else -}}
{{- include "grafana.managedAuthSecretName" . -}}
{{- end -}}
{{- end -}}

{{- define "grafana.rendererTokenKey" -}}
{{- tpl .Values.renderer.auth.existingSecretTokenKey . | required "renderer.auth.existingSecretTokenKey is required" -}}
{{- end -}}

{{/*
Build a stable environment variable name for datasource secure fields.
*/}}
{{- define "grafana.datasourceEnvName" -}}
{{- $name := regexReplaceAll "[^A-Z0-9_]" ((index . 0) | upper) "_" -}}
{{- $field := regexReplaceAll "[^A-Z0-9_]" ((index . 1) | upper) "_" -}}
{{- printf "GF_DS_%s_%s" $name $field -}}
{{- end -}}
{{- define "grafana.gitsyncMode" -}}
{{- range $key := list "url" "remote_branch" "forcePush" "gitHttp" "path" -}}
{{- if hasKey $.Values.gitsync $key -}}
{{- fail (printf "gitsync.%s is retired; configure gitsync.mode and gitsync.organizations instead" $key) -}}
{{- end -}}
{{- end -}}
{{- range $mode := list "git" "github" -}}
{{- if not (empty (index (index $.Values.gitsync $mode) "organizations")) -}}
{{- fail (printf "gitsync.%s.organizations is retired; move it to gitsync.organizations and set the old key to null when reusing Helm values" $mode) -}}
{{- end -}}
{{- end -}}
{{- $mode := required "gitsync.mode must be git or github" .Values.gitsync.mode -}}
{{- if not (has $mode (list "git" "github")) -}}{{- fail "gitsync.mode must be git or github" -}}{{- end -}}
{{- $mode -}}
{{- end -}}

{{- define "grafana.gitsyncOrganizationsJson" -}}
{{- $_ := include "grafana.gitsyncMode" . -}}
{{- $orgs := default list .Values.gitsync.organizations -}}
{{- if not $orgs -}}{{- fail "gitsync.organizations must contain at least one organization" -}}{{- end -}}
{{- $seen := dict -}}
{{- range $org := $orgs -}}
{{- $name := required "gitsync.organizations[].org is required" $org.org -}}
{{- $_ := required (printf "gitsync.organizations[%s].branch is required" $name) $org.branch -}}
{{- if or (not (kindIs "slice" $org.path)) (empty $org.path) -}}
{{- fail (printf "gitsync.organizations[%s].path must be a nonempty list" $name) -}}
{{- end -}}
{{- $key := lower $name -}}
{{- if hasKey $seen $key -}}{{- fail (printf "gitsync.organizations has duplicate organization %s" $name) -}}{{- end -}}
{{- $_ := set $seen $key true -}}
{{- end -}}
{{- toJson $orgs -}}
{{- end -}}

{{- define "grafana.gitsyncUrl" -}}
{{- $mode := include "grafana.gitsyncMode" . -}}
{{- required (printf "gitsync.%s.url is required" $mode) (index .Values.gitsync $mode).url -}}
{{- end -}}
{{- define "grafana.gitsyncHost" -}}
{{- $url := include "grafana.gitsyncUrl" . -}}
{{- $host := get (urlParse $url) "host" | toString -}}
{{- required "The selected gitsync URL must include a host" $host -}}
{{- end -}}

{{- define "grafana.allowedGitUrls" -}}
{{- include "grafana.gitsyncHost" . -}}
{{- end -}}

{{- define "grafana.allowInsecureGit" -}}
{{- $scheme := get (urlParse (include "grafana.gitsyncUrl" .)) "scheme" -}}
{{- if eq $scheme "http" -}}true{{- else -}}false{{- end -}}
{{- end -}}

{{/* Destination credentials belong to git-http when that server is selected. */}}
{{- define "grafana.gitAuthSecretName" -}}
{{- if eq (include "grafana.gitsyncMode" .) "git" -}}
{{- required "gitsync.git.auth.existingSecret is required for git mode" .Values.gitsync.git.auth.existingSecret -}}
{{- else -}}
{{- include "grafana.managedAuthSecretName" . -}}
{{- end -}}
{{- end -}}

{{- define "grafana.gitAuthUsernameKey" -}}
{{- if eq (include "grafana.gitsyncMode" .) "git" -}}
{{- required "gitsync.git.auth.usernameKey is required" .Values.gitsync.git.auth.usernameKey -}}
{{- else -}}signer_name{{- end -}}
{{- end -}}

{{- define "grafana.gitAuthPasswordKey" -}}
{{- if eq (include "grafana.gitsyncMode" .) "git" -}}
{{- required "gitsync.git.auth.passwordKey is required" .Values.gitsync.git.auth.passwordKey -}}
{{- else -}}token{{- end -}}
{{- end -}}
