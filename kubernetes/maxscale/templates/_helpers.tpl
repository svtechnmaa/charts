{{- define "maxscale.image" -}}
{{ include "common.images.image" (dict "imageRoot" .Values.image) }}
{{- end -}}

{{- define "generate_mariadb_string" -}}
{{- $replicaCount := .replicaCount | int -}}
{{- $result := "" -}}
{{- $releaseName := .releaseName -}}

{{- range $i, $ := until $replicaCount }}
  {{- $dbIndex := add $i 1 -}}
  {{- if eq $dbIndex $replicaCount -}}
    {{- printf "db0%d://%s-mariadb-galera-%d.%s-mariadb-galera-headless:3306" $dbIndex $releaseName $i $releaseName -}}
  {{- else -}}
    {{- printf "db0%d://%s-mariadb-galera-%d.%s-mariadb-galera-headless:3306," $dbIndex $releaseName $i $releaseName -}}
  {{- end -}}
{{- end }}

{{- end -}}


{{- define "generate_external_mariadb_string" -}}
{{- $server := .server -}}
{{- join "," $server }}
{{- end -}}

{{/*
Sanitize a router id into a k8s IANA port name:
- lowercase
- any char outside [a-z0-9-] replaced with a hyphen
- truncated to 15 characters
- leading and trailing hyphens trimmed (after truncation, so trunc can't
  leave a dangling '-')
Fails template rendering if the sanitized result is empty (e.g. an id
made only of separators like "___").
*/}}
{{- define "maxscale.portName" -}}
{{- $name := regexReplaceAll "[^a-z0-9-]" (lower .) "-" | trunc 15 | trimAll "-" -}}
{{- if not $name -}}
{{- fail (printf "maxscale: router id %q sanitizes to an empty port name — use characters in [a-z0-9]" .) -}}
{{- end -}}
{{- $name -}}
{{- end -}}

{{/*
Validate .Values.routers:
- router ids must be unique
- sanitized port names (see maxscale.portName) must be unique
Fails template rendering with a clear message when either check fails.
Call once from each resource that ranges over .Values.routers.
*/}}
{{- define "maxscale.assertUniqueRouters" -}}
{{- $ids := dict -}}
{{- $ports := dict -}}
{{- range .Values.routers -}}
  {{- if hasKey $ids .id -}}
    {{- fail (printf "maxscale: duplicate router id %q in .Values.routers" .id) -}}
  {{- end -}}
  {{- $_ := set $ids .id true -}}
  {{- $portName := include "maxscale.portName" .id -}}
  {{- if hasKey $ports $portName -}}
    {{- fail (printf "maxscale: routers %q and %q sanitize to the same port name %q — rename one" (index $ports $portName) .id $portName) -}}
  {{- end -}}
  {{- $_ := set $ports $portName .id -}}
{{- end -}}
{{- end -}}

{{- define "maxscale.authSecretName" -}}
{{- if .Values.maxscaleConfig.auth.existingSecret -}}
{{- tpl .Values.maxscaleConfig.auth.existingSecret . | required "maxscaleConfig.auth.existingSecret resolved empty" -}}
{{- else -}}
{{- printf "%s-auth" (include "common.names.fullname" . | trunc 58 | trimSuffix "-") -}}
{{- end -}}
{{- end -}}

{{- define "maxscale.authSecretKey" -}}
{{- tpl .Values.maxscaleConfig.auth.existingSecretPasswordKey . | required "maxscaleConfig.auth.existingSecretPasswordKey is required" -}}
{{- end -}}

{{- define "maxscale.passwordEnv" -}}
- name: {{ .env }}
  valueFrom:
    secretKeyRef:
      name: {{ include "maxscale.authSecretName" .context | quote }}
      key: {{ include "maxscale.authSecretKey" .context | quote }}
{{- end -}}

{{/*
Resolve an optional account block (maxscaleUserAuth or maxscaleAdminAuth) for both the
Deployment and its Secret. Args: name (the block), context. Returns JSON: empty
when the image's built-in account applies, otherwise userEnv, passEnv, username,
secretName, key, and password (only when the chart must create the Secret).
existingSecret wins over password.
*/}}
{{- define "maxscale.optionalAccount" -}}
{{- $spec := index (dict
  "maxscaleUserAuth" (dict "builtin" "maxscale" "suffix" "user-auth" "userEnv" "MAXSCALE_USER" "passEnv" "MAXSCALE_PASSWORD")
  "maxscaleAdminAuth" (dict "builtin" "juniper" "suffix" "admin-auth" "userEnv" "MAXSCALE_ADMIN_USER" "passEnv" "MAXSCALE_ADMIN_PASSWORD" "reserved" "admin")
) .name -}}
{{- /* Fail only when the old block was configured: --reuse-values carries its 1.10.x defaults. */ -}}
{{- with get .context.Values.maxscaleConfig "restApiAuth" -}}
{{- if or .password .existingSecret (ne (toString (.username | default "juniper")) "juniper") -}}
{{- fail "maxscaleConfig.restApiAuth was renamed to maxscaleConfig.maxscaleAdminAuth; rename the block in your values" -}}
{{- end -}}
{{- end -}}
{{- $path := printf "maxscaleConfig.%s" .name -}}
{{- $block := index .context.Values.maxscaleConfig .name | default dict -}}
{{- $rawPassword := get $block "password" -}}
{{- if kindIs "invalid" $rawPassword -}}
{{- $rawPassword = "" -}}
{{- else if not (kindIs "string" $rawPassword) -}}
{{- fail (printf "%s.password must be a string; quote it in the values file or use --set-string" $path) -}}
{{- end -}}
{{- $rawUsername := toString (get $block "username" | default "") -}}
{{- $rawSecret := toString (get $block "existingSecret" | default "") -}}
{{- $username := tpl $rawUsername .context | replace "<no value>" "" -}}
{{- $secret := tpl $rawSecret .context | replace "<no value>" "" -}}
{{- $key := tpl (toString (get $block "existingSecretPasswordKey" | default "")) .context | replace "<no value>" "" -}}
{{- if and $rawSecret (not $secret) -}}
{{- fail (printf "%s.existingSecret is set but resolves to empty" $path) -}}
{{- end -}}
{{- if and $rawUsername (not $username) -}}
{{- fail (printf "%s.username is set but resolves to empty" $path) -}}
{{- end -}}
{{- $password := "" -}}
{{- if not $secret -}}
{{- $password = tpl $rawPassword .context | replace "<no value>" "" -}}
{{- if and $rawPassword (not $password) -}}
{{- fail (printf "%s.password is set but resolves to empty" $path) -}}
{{- end -}}
{{- end -}}
{{- if and $spec.reserved (eq $username $spec.reserved) -}}
{{- fail (printf "%s.username must not be %q: the image creates this account and then removes the built-in %q account, so MaxScale would not start; choose another name" $path $spec.reserved $spec.reserved) -}}
{{- end -}}
{{- $result := dict -}}
{{- if or $secret $password -}}
{{- $source := ternary "existingSecret" "password" (not (empty $secret)) -}}
{{- $_ := required (printf "%s.username is required when %s.%s is set" $path $path $source) $username -}}
{{- $_ := required (printf "%s.existingSecretPasswordKey is required when %s.%s is set" $path $path $source) $key -}}
{{- $name := $secret -}}
{{- if not $secret -}}
{{- $room := sub 62 (len $spec.suffix) | int -}}
{{- $name = printf "%s-%s" (include "common.names.fullname" .context | trunc $room | trimSuffix "-") $spec.suffix -}}
{{- end -}}
{{- $result = dict "userEnv" $spec.userEnv "passEnv" $spec.passEnv "username" $username "secretName" $name "key" $key "password" $password -}}
{{- else if and $username (ne $username $spec.builtin) -}}
{{- fail (printf "%s.password or %s.existingSecret is required when username is changed from %q; without one the image ignores the new name" $path $path $spec.builtin) -}}
{{- end -}}
{{- toJson $result -}}
{{- end -}}
