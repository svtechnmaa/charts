{{/*
Expand the chart name.
*/}}
{{- define "aegis.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a fully-qualified release name.
Truncated to 63 characters because Kubernetes name fields have this limit.
If the release name already contains the chart name it is not duplicated.
*/}}
{{- define "aegis.fullname" -}}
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
Resource name: <fullname><suffix>, at most 63 characters (or the optional limit).
A name that fits is returned unchanged; otherwise only the fullname part is
shortened, so the suffix that tells resources apart is always kept.
Usage: include "aegis.resourceName" (list . "-core-svc" [maxLength])
*/}}
{{- define "aegis.resourceName" -}}
{{- $root := index . 0 -}}
{{- $suffix := index . 1 -}}
{{- $max := 63 -}}
{{- if gt (len .) 2 -}}{{- $max = int (index . 2) -}}{{- end -}}
{{- $base := include "aegis.fullname" $root -}}
{{- if gt (add (len $base) (len $suffix) | int) $max -}}
{{- $base = $base | trunc (sub $max (len $suffix) | int) | trimSuffix "-" -}}
{{- end -}}
{{- printf "%s%s" $base $suffix -}}
{{- end }}

{{/*
Component-scoped fully-qualified names. The standalone Loki StatefulSet is
limited to 52 characters: its pods carry a controller-revision-hash label of
<name>-<10-character hash>, which must stay within 63.
*/}}
{{- define "aegis.core.fullname"  -}}{{ include "aegis.resourceName" (list . "-core") }}{{- end }}
{{- define "aegis.ui.fullname"    -}}{{ include "aegis.resourceName" (list . "-ui") }}{{- end }}
{{- define "aegis.loki.fullname"  -}}{{ include "aegis.resourceName" (list . "-loki" 52) }}{{- end }}
{{- define "aegis.agent.fullname" -}}{{ include "aegis.resourceName" (list . "-agent") }}{{- end }}

{{/*
Chart label: <name>-<version> (used in helm.sh/chart).
*/}}
{{- define "aegis.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Shared labels applied to every resource.
*/}}
{{- define "aegis.labels" -}}
helm.sh/chart: {{ include "aegis.chart" . }}
{{ include "aegis.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels (stable — used in matchLabels; do not add mutable fields here).
*/}}
{{- define "aegis.selectorLabels" -}}
app.kubernetes.io/name: {{ include "aegis.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
imagePullSecrets block — rendered only when global.imagePullSecretName is set.
*/}}
{{- define "aegis.imagePullSecrets" -}}
{{- if .Values.global.imagePullSecretName }}
imagePullSecrets:
  - name: {{ .Values.global.imagePullSecretName }}
{{- end }}
{{- end }}

{{/*
Loki destination selection (spec 015). `loki.mode` picks the single store that
every managed client uses; `loki.enabled` / `lokiHa.enabled` decide which
stores render. Both stores render together only with
loki.migration.allowCoexistence. Fails closed on contradictory settings.
*/}}
{{- define "aegis.loki.mode" -}}
{{- $mode := .Values.loki.mode | default "standalone" -}}
{{- if not (has $mode (list "standalone" "ha")) -}}
{{- fail (printf "loki.mode must be \"standalone\" or \"ha\", got %q" $mode) -}}
{{- end -}}
{{- $mode -}}
{{- end }}

{{- define "aegis.loki.validate" -}}
{{- $mode := include "aegis.loki.mode" . -}}
{{- $ha := (.Values.lokiHa | default dict).enabled | default false -}}
{{- $coexist := ((.Values.loki.migration | default dict).allowCoexistence) | default false -}}
{{- if and (eq $mode "ha") (not $ha) -}}
{{- fail "loki.mode=ha requires lokiHa.enabled=true: clients cannot select an HA store that is not deployed" -}}
{{- end -}}
{{- if and .Values.loki.enabled $ha (not $coexist) -}}
{{- fail "loki.enabled and lokiHa.enabled are both true: a clean installation uses one store, so disable the unused one (loki.enabled=false with values-ha.yaml). Running both stores (loki.migration.allowCoexistence=true) is not a supported operating mode" -}}
{{- end -}}
{{- if and $ha (eq $mode "standalone") (not .Values.loki.enabled) -}}
{{- fail "lokiHa.enabled=true with loki.mode=standalone and loki.enabled=false selects a store that is not deployed: set loki.mode=ha for an HA installation" -}}
{{- end -}}
{{- if $ha -}}
{{- if not (hasKey (.Subcharts | default dict) "lokiHa") -}}
{{- fail "lokiHa.enabled=true but the pinned loki 19.0.3 dependency archive is missing from the chart's charts/ directory: restore charts/loki-19.0.3.tgz or run `helm dependency build kubernetes/aegis` before rendering or deploying" -}}
{{- end -}}
{{- if semverCompare "<1.25.0-0" .Capabilities.KubeVersion.Version -}}
{{- fail (printf "lokiHa requires Kubernetes >=1.25.0 (target cluster reports %s); standalone Loki still supports >=1.24" .Capabilities.KubeVersion.Version) -}}
{{- end -}}
{{- include "aegis.lokiHa.validate" . -}}
{{- end -}}
{{- if or .Values.loki.enabled $ha -}}
{{- include "aegis.loki.validateNetworkPolicy" . -}}
{{- end -}}
{{- if include "aegis.logdb.baseUrl" . -}}
{{- range .Values.core.extraEnv -}}
{{- if eq (.name | default "") "LOGDB_URL" -}}
{{- fail "core.extraEnv must not set LOGDB_URL while a chart-managed Loki is selected: the chart derives it from loki.mode (an external LOGDB_URL override is only valid with loki.enabled=false and lokiHa.enabled=false)" -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Both stores run without authentication (auth_enabled: false), so NetworkPolicy
is the only access control: it must stay on and must not admit every source.
Standalone Service exposure is limited to ClusterIP in values.schema.json.
*/}}
{{- define "aegis.loki.validateNetworkPolicy" -}}
{{- $policy := .Values.lokiNetworkPolicy | default dict -}}
{{- if not $policy.enabled -}}
{{- fail "lokiNetworkPolicy.enabled must be true with lokiHa or standalone loki: Loki has no authentication and relies on NetworkPolicy isolation (add other clients to lokiNetworkPolicy.operatorPeers)" -}}
{{- end -}}
{{- range $peer := ($policy.operatorPeers | default list) -}}
{{- if not (include "aegis.loki.peerIsScoped" $peer) -}}
{{- fail (printf "lokiNetworkPolicy.operatorPeers entry %v is too broad: use a namespaceSelector or podSelector with matchLabels or an In expression, or an ipBlock.cidr of at least /8 (IPv4) or /32 (IPv6)" $peer) -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
"true" when one NetworkPolicy peer is scoped, else empty. An ipBlock needs a
minimum prefix length. Otherwise at least one selector must name what it
selects: matchLabels or an In expression. Empty selectors and Exists, NotIn or
DoesNotExist alone match (nearly) everything. Entries are checked one by one,
so several narrow ones can still add up to a wide range.
*/}}
{{- define "aegis.loki.peerIsScoped" -}}
{{- if .ipBlock -}}
{{- $cidr := toString (.ipBlock.cidr | default "") -}}
{{- /* IPv6 ranges that embed all of IPv4 behind a long prefix: ::/n, ::ffff:0:0/96, 64:ff9b::/96 (NAT64). */ -}}
{{- if and (regexMatch "^[0-9a-fA-F:.]+/(0|[1-9][0-9]*)$" $cidr) (not (regexMatch "^((0{0,4}:){2}|0{0,2}64:[fF]{2}9[bB]:)" $cidr)) -}}
{{- if ge (int (regexFind "[0-9]+$" $cidr)) (ternary 32 8 (contains ":" $cidr)) -}}true{{- end -}}
{{- end -}}
{{- else -}}
{{- $scoped := false -}}
{{- range $selector := list .namespaceSelector .podSelector -}}
{{- if kindIs "map" $selector -}}
{{- if $selector.matchLabels -}}{{- $scoped = true -}}{{- end -}}
{{- range $selector.matchExpressions -}}
{{- if and (eq (toString .operator) "In") .values -}}{{- $scoped = true -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if $scoped -}}true{{- end -}}
{{- end -}}
{{- end }}

{{/*
One component's PDB contract. loki 19.0.3 defaults every
podDisruptionBudget.{minAvailable,maxUnavailable} to null and keeps a
deprecated component-level `maxUnavailable` that the PDB template falls back
to; a null value counts as unset. Pass {"component": name, "values": map}.
*/}}
{{- define "aegis.lokiHa.validatePdb" -}}
{{- $c := .values -}}
{{- $pdb := $c.podDisruptionBudget | default dict -}}
{{- $set := dict -}}
{{- range $field := list "minAvailable" "maxUnavailable" -}}
{{- if not (kindIs "invalid" (index $pdb $field)) -}}
{{- $_ := set $set $field (toString (index $pdb $field)) -}}
{{- end -}}
{{- end -}}
{{- $legacy := $c.maxUnavailable -}}
{{- $want := ternary "maxUnavailable" "minAvailable" (has .component (list "ingester" "distributor" "queryScheduler" "compactor")) -}}
{{- if or (not (eq (toString $pdb.enabled) "true" "<nil>")) (ne (len $set) 1) (ne (get $set $want) "1") (and (not (kindIs "invalid" $legacy)) (or (ne $want "maxUnavailable") (ne (toString $legacy) "1"))) -}}
{{- fail (printf "lokiHa.%s.podDisruptionBudget must be enabled and exactly {%s: 1} (and the deprecated %s.maxUnavailable must be null%s)" .component $want .component (ternary " or 1" "" (eq $want "maxUnavailable"))) -}}
{{- end -}}
{{- end }}

{{/*
Collect every map that holds S3 settings in the parsed Loki config into "out"
(config path -> map): each `s3` or `aws` map at any depth (common, ruler,
ruler_storage, storage_config, object_store, named_stores, ...) and the maps
nested in it (http_config, http, named stores, dynamodb).
A top-level `s3`/`aws` that is not a map is invalid in Loki and would skip the
checks, so it fails here. Inside a block, `s3` is Loki's URL setting.
Pass {"node": map, "path": "", "inS3": false, "out": dict}.
*/}}
{{- define "aegis.lokiHa.collectS3Blocks" -}}
{{- range $key, $child := .node -}}
{{- $path := trimPrefix "." (printf "%s.%s" $.path $key) -}}
{{- $inS3 := or $.inS3 (has $key (list "s3" "aws")) -}}
{{- if and $inS3 (not $.inS3) $child (not (kindIs "map" $child)) -}}
{{- fail (printf "lokiHa effective config %s must be a map of S3 settings" $path) -}}
{{- end -}}
{{- if kindIs "map" $child -}}
{{- if $inS3 -}}{{- $_ := set $.out $path $child -}}{{- end -}}
{{- include "aegis.lokiHa.collectS3Blocks" (dict "node" $child "path" $path "inS3" $inS3 "out" $.out) -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Effective HA contract (spec 015 R1). The value-level guards below only see
the paths the parent passes in; loki 19.0.3 also reads structuredConfig,
top-level loki.* config keys, deprecated fields and its own defaults. This
helper validates what the subchart will actually render:
- the generated Loki config (upstream `loki.calculatedConfig`, i.e. config
  template + structuredConfig overrides), parsed from YAML;
- the coalesced subchart values (`.Subcharts.lokiHa.Values`, upstream
  defaults included) that drive tier enablement, Service exposure, ingress,
  required anti-affinity, probes, rollout and persistent state.
*/}}
{{- define "aegis.lokiHa.validateEffective" -}}
{{- $sub := index .Subcharts "lokiHa" -}}
{{- $sv := $sub.Values -}}
{{- $lv := $sv.loki | default dict -}}
{{- $cfg := include "loki.calculatedConfig" $sub | fromYaml -}}
{{- if hasKey $cfg "Error" -}}
{{- fail (printf "lokiHa generated Loki config is not valid YAML (%s; details hidden, they can contain credentials)" (regexFind "line [0-9]+" (toString $cfg.Error) | default "unknown line")) -}}
{{- end -}}
{{- /* The validated config must be the one the pods load, and nothing may override it at runtime. */ -}}
{{- if ne (toString $lv.configObjectName) (toString $lv.generatedConfigObjectName) -}}
{{- fail "lokiHa.loki.configObjectName must equal generatedConfigObjectName: pods must mount the chart-generated (validated) Loki config, not an external object" -}}
{{- end -}}
{{- /* The release-scoped name keeps releases in one namespace apart. It equals the resource prefix,
       which aegis.lokiHa.validate checks against every Aegis resource name. */ -}}
{{- if ne (tpl (toString $lv.generatedConfigObjectName) $sub) (include "loki.fullname" $sub) -}}
{{- fail (printf "lokiHa.loki.generatedConfigObjectName and configObjectName must be '{{ include \"loki.fullname\" . }}' (%s), as in values-ha.yaml: any other name can collide with another release or chart resource" (include "loki.fullname" $sub)) -}}
{{- end -}}
{{- if $lv.runtimeConfig -}}
{{- fail "lokiHa.loki.runtimeConfig must be empty: per-tenant runtime overrides bypass the validated limits and retention (set limits in loki.structuredConfig.limits_config)" -}}
{{- end -}}
{{- $argSources := dict "global" (($sv.global | default dict).extraArgs | default list) "defaults" (($sv.defaults | default dict).extraArgs | default list) -}}
{{- range $key, $c := $sv -}}
{{- if and (kindIs "map" $c) (kindIs "slice" $c.extraArgs) -}}{{- $_ := set $argSources $key $c.extraArgs -}}{{- end -}}
{{- end -}}
{{- range $key, $args := $argSources -}}
{{- range $arg := $args -}}
{{- $a := toString $arg -}}
{{- if not (or (eq $a "-config.expand-env=true") (hasPrefix "-log.level=" $a) (hasPrefix "-log.format=" $a)) -}}
{{- fail (printf "lokiHa.%s.extraArgs entry %q is not allowed: command-line flags override the validated config (allowed: -config.expand-env=true, -log.level=, -log.format=)" $key (regexFind "^-[^=\\s]*" $a | default "<value hidden>")) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- /* Generated config */ -}}
{{- if $cfg.auth_enabled -}}
{{- fail "lokiHa effective config auth_enabled must be false: Aegis keeps the unchanged single-tenant transport" -}}
{{- end -}}
{{- $common := $cfg.common | default dict -}}
{{- if ne (toString $common.replication_factor) "3" -}}
{{- fail (printf "lokiHa effective config common.replication_factor must be exactly 3 (got %v; check loki.commonConfig and loki.structuredConfig.common)" $common.replication_factor) -}}
{{- end -}}
{{- $ring := ((($cfg.ingester | default dict).lifecycler | default dict).ring | default dict) -}}
{{- if and (hasKey $ring "replication_factor") (ne (toString $ring.replication_factor) "3") -}}
{{- fail (printf "lokiHa effective config ingester.lifecycler.ring.replication_factor must be exactly 3 (got %v)" $ring.replication_factor) -}}
{{- end -}}
{{- $cstore := $common.storage | default dict -}}
{{- if or (not (hasKey $cstore "s3")) (gt (len (keys $cstore)) 1) -}}
{{- fail (printf "lokiHa effective config common.storage must be s3 only (got %v): filesystem storage cannot be shared by HA replicas" (keys $cstore | sortAlpha)) -}}
{{- end -}}
{{- $sconf := $cfg.storage_config | default dict -}}
{{- if hasKey $sconf "filesystem" -}}
{{- fail "lokiHa effective config storage_config.filesystem must not be set: filesystem storage cannot be shared by HA replicas" -}}
{{- end -}}
{{- /* Every S3 block Loki reads: TLS on (plain HTTP only with lokiHaSecurity.allowInsecureS3,
       which never allows skipping certificate verification), credentials only as ${ENV} placeholders, none in URLs.
       Messages name the setting only, never its value. */ -}}
{{- $allowInsecureS3 := eq (toString (.Values.lokiHaSecurity | default dict).allowInsecureS3) "true" -}}
{{- $s3blocks := dict -}}
{{- $credentialEnv := list -}}
{{- include "aegis.lokiHa.collectS3Blocks" (dict "node" $cfg "path" "" "inS3" false "out" $s3blocks) -}}
{{- range $path, $blk := $s3blocks -}}
{{- if $blk.insecure_skip_verify -}}
{{- fail (printf "lokiHa effective config %s.insecure_skip_verify must be false: S3 traffic requires verified TLS (mount a private CA if needed)" $path) -}}
{{- end -}}
{{- if and $blk.insecure (not $allowInsecureS3) -}}
{{- fail (printf "lokiHa effective config %s.insecure must be false: S3 traffic requires verified TLS (for a trusted in-cluster HTTP store, set lokiHaSecurity.allowInsecureS3=true)" $path) -}}
{{- end -}}
{{- range $key := list "access_key_id" "secret_access_key" "session_token" -}}
{{- $val := toString (index $blk $key | default "") -}}
{{- /* Exactly one bare ${NAME}: no literal prefix/suffix and no ${NAME:-default}, whose default
       would be a literal credential once -config.expand-env resolves it. */ -}}
{{- if and $val (not (regexMatch "^\\$\\{[A-Za-z_][A-Za-z0-9_]*\\}$" $val)) -}}
{{- fail (printf "lokiHa effective config %s.%s must be exactly one ${ENV_NAME} placeholder sourced from a Secret, never a literal credential" $path $key) -}}
{{- end -}}
{{- if $val -}}{{- $credentialEnv = append $credentialEnv (trimAll "${}" $val) -}}{{- end -}}
{{- end -}}
{{- range $key := list "s3" "endpoint" "sts_endpoint" "dynamodb_url" -}}
{{- $val := toString (index $blk $key | default "") -}}
{{- if contains "@" $val -}}
{{- fail (printf "lokiHa effective config %s.%s must not embed credentials (user:secret@host); use the ${ENV} placeholders" $path $key) -}}
{{- end -}}
{{- /* The opt-in covers the S3 API only, not STS or DynamoDB. */ -}}
{{- $isS3Api := has $key (list "s3" "endpoint") -}}
{{- if and (contains "http://" (lower $val)) (not (and $allowInsecureS3 $isS3Api)) -}}
{{- fail (printf "lokiHa effective config %s.%s must not use http://: S3 traffic requires verified TLS%s" $path $key (ternary " (for a trusted in-cluster HTTP store, set lokiHaSecurity.allowInsecureS3=true)" "" $isS3Api)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- /* The variables behind those placeholders must not be literals either; $(NAME) refers to another variable. */ -}}
{{- range $key, $c := $sv -}}
{{- if and (kindIs "map" $c) (kindIs "slice" $c.extraEnv) -}}
{{- range $env := $c.extraEnv -}}
{{- if and (has $env.name $credentialEnv) $env.value (not (regexMatch "^\\$\\([A-Za-z_][A-Za-z0-9_]*\\)$" (toString $env.value))) -}}
{{- fail (printf "lokiHa.%s.extraEnv %s must come from a Secret (valueFrom.secretKeyRef or defaults.extraEnvFrom), never a literal credential" $key $env.name) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $schemas := ($cfg.schema_config | default dict).configs | default list -}}
{{- if not $schemas -}}
{{- fail "lokiHa effective config schema_config.configs must not be empty" -}}
{{- end -}}
{{- range $schemas -}}
{{- if or (ne (.store | default "") "tsdb") (ne (.object_store | default "") "s3") (ne (.schema | default "") "v13") -}}
{{- fail (printf "lokiHa effective config schema_config period from %v must be store=tsdb, object_store=s3, schema=v13" .from) -}}
{{- end -}}
{{- end -}}
{{- /* With -config.expand-env=true a "${VAR}" anywhere would be resolved at runtime, after these
       checks. Placeholders are allowed only for S3 connection strings/credentials; every other
       value is checked literally. */ -}}
{{- $allowedEnv := 0 -}}
{{- range $path, $blk := $s3blocks -}}
{{- range $key := list "access_key_id" "secret_access_key" "session_token" "endpoint" "region" "bucketnames" "bucket_name" "s3" -}}
{{- $val := index $blk $key -}}
{{- /* A nested map is a block of its own, counted there. */ -}}
{{- if kindIs "string" $val -}}
{{- $allowedEnv = add $allowedEnv (len (regexFindAll "\\$\\{[^}]*\\}" $val -1)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $allEnv := len (regexFindAll "\\$\\{[^}]*\\}" (toJson $cfg) -1) -}}
{{- if ne (int $allEnv) (int $allowedEnv) -}}
{{- fail "lokiHa effective config may use ${ENV} placeholders only for S3 endpoint/region/buckets/credentials: placeholders elsewhere are resolved at runtime and bypass validation" -}}
{{- end -}}
{{- $wal := (($cfg.ingester | default dict).wal | default dict) -}}
{{- if or (not (kindIs "bool" $wal.enabled)) (not (kindIs "bool" $wal.flush_on_shutdown)) (not $wal.enabled) (ne ($wal.dir | default "") "/var/loki/wal") (not $wal.flush_on_shutdown) -}}
{{- fail "lokiHa effective config ingester.wal must be enabled at /var/loki/wal with flush_on_shutdown" -}}
{{- end -}}
{{- if not (($cfg.memberlist | default dict).join_members) -}}
{{- fail "lokiHa effective config memberlist.join_members must not be empty: the rings need memberlist" -}}
{{- end -}}
{{- if ne ((($cfg.index_gateway | default dict).mode) | default "") "simple" -}}
{{- fail "lokiHa effective config index_gateway.mode must be simple" -}}
{{- end -}}
{{- $limits := $cfg.limits_config | default dict -}}
{{- if or $limits.reject_old_samples (not (kindIs "bool" $limits.unordered_writes)) (not $limits.unordered_writes) -}}
{{- fail "lokiHa effective config limits_config must keep reject_old_samples=false and unordered_writes=true (historical replay)" -}}
{{- end -}}
{{- $compactor := $cfg.compactor | default dict -}}
{{- $period := toString ($limits.retention_period | default "0s") -}}
{{- if $compactor.retention_enabled -}}
{{- if not (regexMatch "^[0-9]+(h|d|w|y)$" $period) -}}
{{- fail (printf "lokiHa retention_period %q must use h/d/w/y units when retention is enabled" $period) -}}
{{- end -}}
{{- $hours := mul (int (regexReplaceAll "[a-z]+$" $period "")) (get (dict "h" 1 "d" 24 "w" 168 "y" 8760) (regexReplaceAll "^[0-9]+" $period "")) -}}
{{- if lt (int $hours) 24 -}}
{{- fail (printf "lokiHa retention_period %q is below the 24h minimum" $period) -}}
{{- end -}}
{{- if ne ($compactor.delete_request_store | default "") "s3" -}}
{{- fail "lokiHa compactor.delete_request_store must be s3 when retention_enabled=true (durable deletion markers)" -}}
{{- end -}}
{{- range $rule := ($limits.retention_stream | default list) -}}
{{- $p := toString ($rule.period | default "") -}}
{{- if not (regexMatch "^[0-9]+(h|d|w|y)$" $p) -}}
{{- fail (printf "lokiHa retention_stream period %q must use h/d/w/y units" $p) -}}
{{- end -}}
{{- $h := mul (int (regexReplaceAll "[a-z]+$" $p "")) (get (dict "h" 1 "d" 24 "w" 168 "y" 8760) (regexReplaceAll "^[0-9]+" $p "")) -}}
{{- if lt (int $h) 24 -}}
{{- fail (printf "lokiHa retention_stream period %q (selector %v) is below the 24h minimum" $p $rule.selector) -}}
{{- end -}}
{{- end -}}
{{- else if not (has $period (list "0" "0s")) -}}
{{- fail "lokiHa retention_period is set but compactor.retention_enabled=false: enable retention explicitly or keep retention_period: 0s" -}}
{{- else if $limits.retention_stream -}}
{{- fail "lokiHa limits_config.retention_stream is set but compactor.retention_enabled=false: keep retention off entirely or opt in explicitly" -}}
{{- end -}}
{{- /* Rendered workloads: tiers, placement, probes, autoscalers */ -}}
{{- $labels := dict "ingester" "ingester" "distributor" "distributor" "querier" "querier" "queryFrontend" "query-frontend" "queryScheduler" "query-scheduler" "indexGateway" "index-gateway" "gateway" "gateway" "compactor" "compactor" -}}
{{- range $component, $label := $labels -}}
{{- $c := index $sv $component | default dict -}}
{{- if ne (toString $c.enabled) "true" -}}
{{- fail (printf "lokiHa.%s.enabled must be true: the HA topology requires every Distributed tier" $component) -}}
{{- end -}}
{{- if or ($c.autoscaling | default dict).enabled ($c.kedaAutoscaling | default dict).enabled -}}
{{- fail (printf "lokiHa.%s.autoscaling/kedaAutoscaling is not supported by this HA profile; use fixed replicas" $component) -}}
{{- end -}}
{{- if ne $component "compactor" -}}
{{- $required := ((($c.affinity | default dict).podAntiAffinity | default dict).requiredDuringSchedulingIgnoredDuringExecution) | default list -}}
{{- $ok := false -}}
{{- range $term := $required -}}
{{- $sel := $term.labelSelector | default dict -}}
{{- $ml := $sel.matchLabels | default dict -}}
{{- /* The term must select this tier's own pods: only the chart's selector labels, no extra
       labels/expressions that match nothing, and no namespace scoping. */ -}}
{{- $known := true -}}
{{- range $k, $val := $ml -}}
{{- $want := get (dict "app.kubernetes.io/component" $label "app.kubernetes.io/name" (include "loki.name" $sub) "app.kubernetes.io/instance" $sub.Release.Name) $k -}}
{{- if or (not $want) (ne (tpl (toString $val) $sub) $want) -}}{{- $known = false -}}{{- end -}}
{{- end -}}
{{- if and $known (eq ($term.topologyKey | default "") "kubernetes.io/hostname") (hasKey $ml "app.kubernetes.io/component")
      (not $sel.matchExpressions) (not $term.namespaces) (not $term.namespaceSelector) -}}
{{- $ok = true -}}
{{- end -}}
{{- end -}}
{{- if not $ok -}}
{{- fail (printf "lokiHa.%s.affinity must keep required podAntiAffinity on kubernetes.io/hostname for app.kubernetes.io/component=%s" $component $label) -}}
{{- end -}}
{{- end -}}
{{- range $probe := list "readinessProbe" "livenessProbe" -}}
{{- if or (ne $component "gateway") (eq $probe "readinessProbe") -}}
{{- $p := ternary (index $c $probe) ((index $c $probe) | default (index $lv $probe)) (eq $component "gateway") -}}
{{- if not $p -}}
{{- fail (printf "lokiHa.%s.%s must not be empty (falls back to lokiHa.loki.%s for Loki tiers)" $component $probe $probe) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $ing := $sv.ingester | default dict -}}
{{- if ne ($ing.kind | default "StatefulSet") "StatefulSet" -}}
{{- fail "lokiHa.ingester.kind must be StatefulSet: each ingester needs its own retained WAL PVC" -}}
{{- end -}}
{{- /* loki 19.0.3 renders the ingester StatefulSet with a fixed RollingUpdate strategy (one
       ordinal at a time); its `strategy` value is not used for StatefulSets. */ -}}
{{- if lt (int ($ing.terminationGracePeriodSeconds | default 0)) 300 -}}
{{- fail "lokiHa.ingester.terminationGracePeriodSeconds must be >= 300 so the WAL flushes on shutdown" -}}
{{- end -}}
{{- /* The unauthenticated Gateway must keep blocking admin endpoints when its nginx config is overridden. */ -}}
{{- $nginx := tpl (toString $sv.gateway.nginxConfig.file) $sub -}}
{{- if not (and (contains "map $uri $aegis_loki_admin {" $nginx) (contains "if ($aegis_loki_admin) {" $nginx)) -}}
{{- fail "lokiHa.gateway.nginxConfig must keep the admin endpoint restriction: copy the $aegis_loki_admin map (httpSnippet) and check (serverSnippet) from the chart's current values-ha.yaml into your override" -}}
{{- end -}}
{{- /* Extra mounts must not shadow Loki's state (/var/loki: WAL, TSDB, compactor) or config (/etc/loki). */ -}}
{{- $mountSources := dict "global" (($sv.global | default dict).extraVolumeMounts | default list) "defaults" (($sv.defaults | default dict).extraVolumeMounts | default list) -}}
{{- range $key, $c := $sv -}}
{{- if and (kindIs "map" $c) (kindIs "slice" $c.extraVolumeMounts) -}}{{- $_ := set $mountSources $key $c.extraVolumeMounts -}}{{- end -}}
{{- end -}}
{{- range $key, $mounts := $mountSources -}}
{{- range $m := $mounts -}}
{{- $mp := trimSuffix "/" (toString ($m.mountPath | default "")) -}}
{{- if or (eq $mp "/var/loki") (hasPrefix "/var/loki/" $mp) (eq $mp "/etc/loki") (hasPrefix "/etc/loki/" $mp) -}}
{{- fail (printf "lokiHa.%s.extraVolumeMounts %q must not mount under /var/loki or /etc/loki: it would shadow the retained WAL/state PVC or the validated config" $key $mp) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- range $component := list "ingester" "indexGateway" "compactor" -}}
{{- $p := (index $sv $component | default dict).persistence | default dict -}}
{{- if or (not $p.enabled) $p.enableStatefulSetAutoDeletePVC -}}
{{- fail (printf "lokiHa.%s.persistence must be enabled with enableStatefulSetAutoDeletePVC=false (retained state)" $component) -}}
{{- end -}}
{{- end -}}
{{- /* Exposure: every Service stays ClusterIP; no Ingress */ -}}
{{- range $key, $c := $sv -}}
{{- if kindIs "map" $c -}}
{{- $svc := $c.service | default dict -}}
{{- $types := list -}}
{{- if kindIs "map" $svc -}}{{- $types = append $types ($svc.type | default "") -}}{{- end -}}
{{- $types = append $types ($c.serviceType | default "") -}}
{{- range $t := $types -}}
{{- if not (has $t (list "" "ClusterIP")) -}}
{{- fail (printf "lokiHa.%s Service type must be ClusterIP (got %s): HA Loki is reached only in-cluster through the Gateway and NetworkPolicy" $key $t) -}}
{{- end -}}
{{- end -}}
{{- if and (kindIs "map" $c.ingress) $c.ingress.enabled -}}
{{- fail (printf "lokiHa.%s.ingress.enabled must be false: the Gateway is unauthenticated and must not be exposed" $key) -}}
{{- end -}}
{{- if kindIs "map" $c.route -}}
{{- range $rname, $r := $c.route -}}
{{- if and (kindIs "map" $r) $r.enabled -}}
{{- fail (printf "lokiHa.%s.route.%s.enabled must be false: Gateway API routes would expose the unauthenticated Gateway" $key $rname) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if and (kindIs "map" $sv.ingress) $sv.ingress.enabled -}}
{{- fail "lokiHa.ingress.enabled must be false: the Gateway is unauthenticated and must not be exposed" -}}
{{- end -}}
{{- if kindIs "map" $sv.route -}}
{{- range $rname, $r := $sv.route -}}
{{- if and (kindIs "map" $r) $r.enabled -}}
{{- fail (printf "lokiHa.route.%s.enabled must be false: Gateway API routes would expose the unauthenticated Gateway" $rname) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- range $component, $_ := $labels -}}
{{- if (index $sv $component | default dict).command -}}
{{- fail (printf "lokiHa.%s.command must be unset: a replaced entrypoint bypasses the validated config" $component) -}}
{{- end -}}
{{- end -}}
{{- if $sv.extraObjects -}}
{{- fail "lokiHa.extraObjects must be empty: arbitrary subchart manifests (Services, Ingresses, …) bypass the HA exposure and topology guards; add reviewed resources to the parent chart instead" -}}
{{- end -}}
{{- end }}

{{/*
HA contract guards (spec 015 FR-002..FR-004, FR-010): reject values that would
silently relax replication, placement, disruption, storage, credentials or
retention while still claiming HA. Reads the aliased subchart values.
*/}}
{{- define "aegis.lokiHa.validate" -}}
{{- $v := .Values.lokiHa -}}
{{- $l := $v.loki | default dict -}}
{{- /* Coalesced subchart values: upstream defaults included, null overrides removed. */ -}}
{{- $sv := (index .Subcharts "lokiHa").Values -}}
{{- if ne ($v.deploymentMode | default "") "Distributed" -}}
{{- fail "lokiHa.deploymentMode must be Distributed (microservices); SingleBinary/SimpleScalable do not meet the HA contract" -}}
{{- end -}}
{{- if not (regexMatch "^[a-z]([-a-z0-9]*[a-z0-9])?$" ($v.nameOverride | default "")) -}}
{{- fail "lokiHa.nameOverride must be a lowercase DNS label (default loki-ha)" -}}
{{- end -}}
{{- $floors := dict "ingester" 3 "distributor" 3 "querier" 2 "queryFrontend" 2 "queryScheduler" 2 "indexGateway" 2 "gateway" 2 -}}
{{- range $component, $floor := $floors -}}
{{- $c := index $sv $component | default dict -}}
{{- $replicas := $c.replicas -}}
{{- if or (kindIs "invalid" $replicas) (lt (int $replicas) (int $floor)) -}}
{{- fail (printf "lokiHa.%s.replicas must be >= %d for the HA contract" $component (int $floor)) -}}
{{- end -}}
{{- if ($c.autoscaling | default dict).enabled -}}
{{- fail (printf "lokiHa.%s.autoscaling is not supported by this HA profile; use fixed replicas" $component) -}}
{{- end -}}
{{- include "aegis.lokiHa.validatePdb" (dict "component" $component "values" $c) -}}
{{- end -}}
{{- if ne (int ($sv.compactor | default dict).replicas) 1 -}}
{{- fail "lokiHa.compactor.replicas must be 1 (singleton maintenance component)" -}}
{{- end -}}
{{- if ($sv.ingester.zoneAwareReplication | default dict).enabled -}}
{{- fail "lokiHa.ingester.zoneAwareReplication must stay disabled: this profile guarantees node (not zone) failure tolerance" -}}
{{- end -}}
{{- if not ($sv.gateway | default dict).enabled -}}
{{- fail "lokiHa.gateway.enabled must be true: Core and Alloy reach HA Loki only through the Gateway" -}}
{{- end -}}
{{- $storage := $l.storage | default dict -}}
{{- $s3 := $storage.s3 | default dict -}}
{{- $buckets := $storage.bucketNames | default dict -}}
{{- if ne ($storage.type | default "") "s3" -}}
{{- fail "lokiHa.loki.storage.type must be s3: filesystem storage cannot be shared by HA replicas" -}}
{{- end -}}
{{- if or (not $s3.endpoint) (not $buckets.chunks) (not $buckets.ruler) (not $buckets.admin) -}}
{{- fail "lokiHa.loki.storage.s3.endpoint and bucketNames.{chunks,ruler,admin} are required operator inputs" -}}
{{- end -}}
{{- if and (not ($v.defaults | default dict).extraEnvFrom) (not (($v.serviceAccount | default dict).annotations)) -}}
{{- fail "lokiHa needs S3 credentials: set lokiHa.defaults.extraEnvFrom to a Secret reference or lokiHa.serviceAccount.annotations for workload identity" -}}
{{- end -}}
{{- if ($v.minio | default dict).enabled -}}
{{- fail "lokiHa.minio must stay disabled: no bundled object store" -}}
{{- end -}}
{{- if not (($v.ingester.persistence | default dict).enabled) -}}
{{- fail "lokiHa.ingester.persistence.enabled must be true: the WAL needs a PVC per ingester" -}}
{{- end -}}
{{- /* Replication, auth, S3 TLS/credentials, WAL, limits and retention are
       checked on the generated config in aegis.lokiHa.validateEffective. */ -}}
{{- include "aegis.lokiHa.validateEffective" . -}}
{{- $haFull := include "loki.fullname" (index .Subcharts "lokiHa") -}}
{{- range $suffix := list "" "-core" "-core-svc" "-core-data" "-core-alloy-config" "-ui" "-ui-svc" "-ui-nginx-config" "-loki" "-loki-svc" "-loki-config" "-agent" "-agent-svc" "-agent-alloy-config" -}}
{{- $name := include "aegis.resourceName" (list $ $suffix (ternary 52 63 (eq $suffix "-loki"))) -}}
{{- if or (eq $name $haFull) (hasPrefix (printf "%s-" $haFull) $name) -}}
{{- fail (printf "lokiHa resource prefix %q collides with Aegis resource %q: change lokiHa.nameOverride/fullnameOverride" $haFull $name) -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Selected Loki base URL for Core queries/health (`LOGDB_URL`) and Alloy writes.
Empty when no chart-managed store is selected (standalone mode with
loki.enabled=false), preserving the legacy "omit LOGDB_URL" behavior.
*/}}
{{- define "aegis.logdb.baseUrl" -}}
{{- if eq (include "aegis.loki.mode" .) "ha" -}}
{{- $sub := index (.Subcharts | default dict) "lokiHa" -}}
{{- if not $sub -}}
{{- fail "loki.mode=ha needs the vendored lokiHa dependency to resolve its Gateway service" -}}
{{- end -}}
{{- printf "http://%s.%s.svc.%s:%v"
      (include "loki.gatewayFullname" $sub)
      (include "loki.namespace" $sub)
      ($sub.Values.global.clusterDomain | default "cluster.local")
      $sub.Values.gateway.service.port -}}
{{- else if .Values.loki.enabled -}}
{{- printf "http://%s:%v" (include "aegis.resourceName" (list . "-loki-svc")) .Values.loki.service.httpPort -}}
{{- end -}}
{{- end }}

{{/*
Push URL for collectors. Standalone keeps the exact legacy Agent URL even when
loki.enabled=false (pre-015 behavior); Core Alloy additionally requires a
managed store (see aegis.core.alloy.validate).
*/}}
{{- define "aegis.logdb.pushUrl" -}}
{{- if eq (include "aegis.loki.mode" .) "ha" -}}
{{- printf "%s/loki/api/v1/push" (include "aegis.logdb.baseUrl" .) -}}
{{- else -}}
{{- printf "http://%s:%v/loki/api/v1/push" (include "aegis.resourceName" (list . "-loki-svc")) .Values.loki.service.httpPort -}}
{{- end -}}
{{- end }}

{{/*
loki.write endpoint tuning block shared by Core and Agent Alloy configs.
Pass a dict: {"url": <push url>, "write": <values.write map>}.
*/}}
{{- define "aegis.alloy.writeEndpoint" -}}
endpoint {
  url                 = {{ .url | quote }}
  batch_size          = {{ .write.batchSize | quote }}
  batch_wait          = {{ .write.batchWait | quote }}
  remote_timeout      = {{ .write.remoteTimeout | quote }}
  min_backoff_period  = {{ .write.minBackoffPeriod | quote }}
  max_backoff_period  = {{ .write.maxBackoffPeriod | quote }}
  max_backoff_retries = {{ int .write.maxBackoffRetries }}
}
{{- end }}

{{/*
Core audit collector guards (spec 015 FR-007): enabled collection needs a
managed destination, and operator escape hatches must not collide with the
chart-owned audit env, volumes or mount path.
*/}}
{{- define "aegis.core.alloy.validate" -}}
{{- if .Values.core.alloy.enabled -}}
{{- if not (include "aegis.logdb.baseUrl" .) -}}
{{- fail "core.alloy.enabled=true requires a chart-managed Loki destination: enable loki (standalone) or select loki.mode=ha" -}}
{{- end -}}
{{- range .Values.core.extraEnv -}}
{{- if eq (.name | default "") "AUDIT_LOG_DIR" -}}
{{- fail "core.extraEnv must not set AUDIT_LOG_DIR when core.alloy.enabled=true: the chart pins it to the shared /var/log/aegis volume" -}}
{{- end -}}
{{- end -}}
{{- range .Values.core.extraVolumes -}}
{{- if has (.name | default "") (list "core-audit-logs" "core-alloy-state" "core-alloy-config" "core-alloy-tmp") -}}
{{- fail (printf "core.extraVolumes entry %q collides with a chart-owned Core Alloy volume" .name) -}}
{{- end -}}
{{- end -}}
{{- range .Values.core.extraVolumeMounts -}}
{{- if or (has (.name | default "") (list "core-audit-logs" "core-alloy-state" "core-alloy-config" "core-alloy-tmp")) (eq (.mountPath | default "" | trimSuffix "/") "/var/log/aegis") -}}
{{- fail (printf "core.extraVolumeMounts entry %q collides with the chart-owned Core audit volume/mount path" (.name | default "")) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Data of the chart-managed credentials Secrets: only credentials given inline.
One that comes from an existing* Secret is left out; empty output = no Secret.
*/}}
{{- define "aegis.core.secretData" -}}
{{- with .Values.core }}
{{- if and .db.password (not .db.existingPassword.name) }}
DB_PASSWORD: {{ .db.password | toString | b64enc | quote }}
{{- end }}
{{- if and .agentToken (not .existingAgentToken.name) }}
AGENT_TOKEN: {{ .agentToken | toString | b64enc | quote }}
{{- end }}
{{- if and .secretKey (not .existingSecretKey.name) }}
SECRET_KEY: {{ .secretKey | toString | b64enc | quote }}
{{- end }}
{{- with .oidc }}
{{- if and .enabled .clientSecret (not .existingClientSecret.name) }}
OIDC_CLIENT_SECRET: {{ .clientSecret | toString | b64enc | quote }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}

{{- define "aegis.agent.secretData" -}}
{{- with .Values.agent }}
{{- if and .db.password (not .db.existingPassword.name) }}
DB_PASSWORD: {{ .db.password | toString | b64enc | quote }}
{{- end }}
{{- if and .agentToken (not .existingAgentToken.name) }}
AGENT_TOKEN: {{ .agentToken | toString | b64enc | quote }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Fail when Core and Agent are given inline credentials that cannot both be right.
Passwords are compared only for the same database account; separate accounts are
valid. Contents of existing* Secrets are unknown here, so those are not checked.
*/}}
{{- define "aegis.agent.validateCredentials" -}}
{{- $core := .Values.core }}
{{- $agent := .Values.agent }}
{{- if not (or $core.existingAgentToken.name $agent.existingAgentToken.name) }}
{{- if and $core.agentToken $agent.agentToken (ne (toString $core.agentToken) (toString $agent.agentToken)) }}
{{- fail "agent.agentToken must match core.agentToken: with different tokens Core rejects every agent" }}
{{- end }}
{{- end }}
{{- if not (or $core.db.existingPassword.name $agent.db.existingPassword.name) }}
{{- $sameAccount := and (eq (toString $core.db.host) (toString $agent.db.host)) (eq (toString $core.db.port) (toString $agent.db.port)) (eq (toString $core.db.user) (toString $agent.db.user)) }}
{{- if and $sameAccount $core.db.password $agent.db.password (ne (toString $core.db.password) (toString $agent.db.password)) }}
{{- fail "agent.db.password must match core.db.password: both use the same database host, port and user" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Pod annotation value that restarts pods when a chart-managed credential changes.
Annotations are readable without Secret access, so this goes through scrypt
(derivePassword): a bare sha256 would let a weak password be guessed offline.
Usage: include "aegis.secretChecksum" (dict "root" $ "data" <secretData>)
*/}}
{{- define "aegis.secretChecksum" -}}
{{- derivePassword 1 "long" .data .root.Release.Namespace .root.Release.Name | sha256sum -}}
{{- end }}

{{/*
Shared agent pod template — consumed by both the Deployment and DaemonSet
workload variants so the container, env, volumes, and sidecar stay identical.
*/}}
{{- define "aegis.agent.podTemplate" -}}
{{- include "aegis.agent.validateCredentials" . -}}
metadata:
  labels:
    {{- include "aegis.selectorLabels" . | nindent 4 }}
    app.kubernetes.io/component: aegis-agent
  annotations:
    checksum/alloy-config: {{ include (print $.Template.BasePath "/aegis-agent/agent-configmap.yaml") . | sha256sum }}
    {{- with include "aegis.agent.secretData" . | trim }}
    checksum/credentials: {{ include "aegis.secretChecksum" (dict "root" $ "data" .) }}
    {{- end }}
    {{- with .Values.agent.podAnnotations }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
spec:
  terminationGracePeriodSeconds: 30
  {{- include "aegis.imagePullSecrets" . | nindent 2 }}
  {{- with .Values.agent.podSecurityContext }}
  securityContext:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- if and (eq .Values.agent.kind "Deployment") .Values.agent.podAntiAffinity }}
  affinity:
    podAntiAffinity:
      preferredDuringSchedulingIgnoredDuringExecution:
        - weight: 1
          podAffinityTerm:
            labelSelector:
              matchLabels:
                {{- include "aegis.selectorLabels" . | nindent 16 }}
                app.kubernetes.io/component: aegis-agent
            namespaces:
              - {{ .Release.Namespace }}
            topologyKey: kubernetes.io/hostname
  {{- else if eq .Values.agent.kind "DaemonSet" }}
  # Opt-out: label a node aegis-agent=disable to keep the agent off it.
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - matchExpressions:
              - key: aegis-agent
                operator: NotIn
                values:
                  - disable
  {{- end }}
  {{- with .Values.agent.nodeSelector }}
  nodeSelector:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.agent.tolerations }}
  tolerations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.agent.extraInitContainers }}
  initContainers:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  containers:
    - name: agent
      image: "{{ .Values.agent.image.repository }}:{{ .Values.agent.image.tag }}"
      imagePullPolicy: {{ .Values.agent.image.pullPolicy }}
      {{- with .Values.agent.securityContext }}
      securityContext:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      ports:
        - name: http
          containerPort: 8001
          protocol: TCP
        {{- /* Fixed listeners in the daemon config Core generates; agent.service.*Port only sets the Service port. */}}
        - name: tacacs
          containerPort: 49
          protocol: TCP
        - name: radius-auth
          containerPort: 1812
          protocol: UDP
        - name: radius-acct
          containerPort: 1813
          protocol: UDP
      livenessProbe:
        tcpSocket:
          port: http
        initialDelaySeconds: 15
        periodSeconds: 20
        failureThreshold: 3
      readinessProbe:
        tcpSocket:
          port: http
        initialDelaySeconds: 10
        periodSeconds: 10
        failureThreshold: 3
      env:
        - name: AGENT_NAME
          valueFrom:
            fieldRef:
              fieldPath: spec.nodeName
        {{- if .Values.agent.existingAgentToken.name }}
        {{- if not .Values.agent.existingAgentToken.key }}
        {{- fail "agent.existingAgentToken.key must be set when .name is set: a Secret reference with no key cannot be read" }}
        {{- end }}
        - name: AGENT_TOKEN
          valueFrom:
            secretKeyRef:
              name: {{ .Values.agent.existingAgentToken.name | quote }}
              key: {{ .Values.agent.existingAgentToken.key | quote }}
        {{- else if .Values.agent.agentToken }}
        - name: AGENT_TOKEN
          valueFrom:
            secretKeyRef:
              name: {{ include "aegis.resourceName" (list . "-agent-credentials") }}
              key: AGENT_TOKEN
        {{- else }}
        {{- fail "agent.agentToken is required (or set agent.existingAgentToken.name) when agent.enabled is true: the shared pre-auth token must not be empty" }}
        {{- end }}
        - name: CONTROLLER_URL
          value: "http://{{ include "aegis.resourceName" (list . "-core-svc") }}:{{ .Values.core.service.port }}"
        - name: HEARTBEAT_INTERVAL
          value: {{ .Values.agent.heartbeatInterval | quote }}
        - name: INTERNAL_SCHEME
          value: {{ .Values.agent.db.scheme | quote }}
        - name: INTERNAL_SERVER
          {{- if not .Values.agent.db.host }}
          {{- fail "agent.db.host is required when agent.enabled is true: the Agent database hostname must not be empty" }}
          {{- end }}
          value: {{ .Values.agent.db.host | quote }}
        - name: INTERNAL_PORT
          value: {{ .Values.agent.db.port | quote }}
        - name: INTERNAL_DB
          value: {{ .Values.agent.db.name | quote }}
        - name: INTERNAL_USER
          {{- if not .Values.agent.db.user }}
          {{- fail "agent.db.user is required when agent.enabled is true: the Agent database username must not be empty" }}
          {{- end }}
          value: {{ .Values.agent.db.user | quote }}
        {{- if .Values.agent.db.existingPassword.name }}
        {{- if not .Values.agent.db.existingPassword.key }}
        {{- fail "agent.db.existingPassword.key must be set when .name is set: a Secret reference with no key cannot be read" }}
        {{- end }}
        - name: INTERNAL_PASSWORD
          valueFrom:
            secretKeyRef:
              name: {{ .Values.agent.db.existingPassword.name | quote }}
              key: {{ .Values.agent.db.existingPassword.key | quote }}
        {{- else if .Values.agent.db.password }}
        - name: INTERNAL_PASSWORD
          valueFrom:
            secretKeyRef:
              name: {{ include "aegis.resourceName" (list . "-agent-credentials") }}
              key: DB_PASSWORD
        {{- else }}
        {{- fail "agent.db.password is required (or set agent.db.existingPassword.name) when agent.enabled is true: the Agent database password must not be empty" }}
        {{- end }}
        {{- with .Values.agent.extraEnv }}
        {{/* Raw env entries — for secrets use valueFrom.secretKeyRef, never inline plaintext. */}}
        {{- toYaml . | nindent 8 }}
        {{- end }}
      resources:
        {{- toYaml .Values.agent.resources | nindent 8 }}
      volumeMounts:
        - name: tacacs-logs
          mountPath: /var/log/tacplus-ng
        {{- with .Values.agent.extraVolumeMounts }}
        {{- toYaml . | nindent 8 }}
        {{- end }}

    - name: alloy
      image: "{{ .Values.agent.alloy.image.repository }}:{{ .Values.agent.alloy.image.tag }}"
      imagePullPolicy: {{ .Values.agent.alloy.image.pullPolicy }}
      args:
        - run
        - --server.http.listen-addr=0.0.0.0:12345
        {{- if .Values.agent.alloy.state.enabled }}
        - --storage.path=/var/lib/alloy
        {{- end }}
        - /etc/alloy/config.alloy
      ports:
        - name: alloy-http
          containerPort: 12345
          protocol: TCP
      livenessProbe:
        tcpSocket:
          port: alloy-http
        initialDelaySeconds: 15
        periodSeconds: 20
        failureThreshold: 3
      readinessProbe:
        httpGet:
          path: /-/ready
          port: alloy-http
        initialDelaySeconds: 10
        periodSeconds: 10
        failureThreshold: 3
      resources:
        {{- toYaml .Values.agent.alloy.resources | nindent 8 }}
      volumeMounts:
        - name: alloy-config
          mountPath: /etc/alloy/config.alloy
          subPath: config.alloy
          readOnly: true
        - name: tacacs-logs
          mountPath: /var/log/tacplus-ng
          readOnly: true
        {{- if .Values.agent.alloy.state.enabled }}
        - name: agent-alloy-state
          mountPath: /var/lib/alloy
        {{- end }}

  volumes:
    - name: alloy-config
      configMap:
        name: {{ include "aegis.resourceName" (list . "-agent-alloy-config") }}
    - name: tacacs-logs
      emptyDir: {}
    {{- if .Values.agent.alloy.state.enabled }}
    - name: agent-alloy-state
      emptyDir:
        sizeLimit: {{ .Values.agent.alloy.state.sizeLimit }}
    {{- end }}
    {{- with .Values.agent.extraVolumes }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
{{- end }}
