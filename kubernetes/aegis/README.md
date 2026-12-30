# Aegis

Helm chart for Aegis, the TACACS+ and RADIUS administration platform: Core
(API), UI (Nginx), Agent (tac_plus-ng) and Loki for logs.

- Defaults and per-key comments: [values.yaml](values.yaml)
- HA Loki profile: [values-ha.yaml](values-ha.yaml)
- Operations guides: [HELM.md](https://github.com/svtechnmaa/aegis/blob/main/documentation/HELM.md),
  [LOKI_HA.md](https://github.com/svtechnmaa/aegis/blob/main/documentation/LOKI_HA.md)

```bash
# Standalone Loki (default)
helm upgrade --install aegis kubernetes/aegis -n aegis -f <env>.yaml
# HA Loki
helm upgrade --install aegis kubernetes/aegis -n aegis -f kubernetes/aegis/values-ha.yaml -f <env>.yaml
```

## UI over HTTP (X-Portal)

| `ui.nginx.forceHttps` | Port 80 | Port 443 |
|---|---|---|
| `true` (default) | Redirects to HTTPS | UI and API proxy |
| `false` | UI and API proxy | UI and API proxy |

Set `false` when X-Portal reaches Aegis over an HTTP upstream; the redirect
otherwise sends the browser away from the portal:

```yaml
ui:
  basePath: /aegis/
  nginx:
    forceHttps: false
```

TLS, security headers, `basePath`, `frameAncestors` and `portalThemeDelegation`
work the same in both modes. Changing the value restarts the UI pods.

With `forceHttps: false`:

- Port 80 carries logins and tokens unencrypted. Keep it internal: use
  `ui.service.type: ClusterIP` when only the portal needs it, or limit port 80 to
  the portal with a NetworkPolicy or firewall. The chart does not create one for
  the UI.
- Users should still open the portal over HTTPS. Core marks its login cookies
  `Secure` by default, so browsers do not keep them on a plain HTTP page.
- Core receives `X-Forwarded-Proto: http` for requests that arrive on port 80.

## HA Loki

### Image registries

`values-ha.yaml` pulls Loki and the Gateway from `mirror.gcr.io`, like the
standalone mode. That mirror is a cache of Docker Hub, so an air-gapped or
strictly controlled site should use its own registry with the same repository
paths (`grafana/loki`, `nginxinc/nginx-unprivileged`):

```yaml
lokiHa:
  global:
    imageRegistry: registry.example.com   # all HA images; wins over the keys below
  # or one by one:
  loki: {image: {registry: registry.example.com}}
  gateway: {image: {registry: registry.example.com}}
```

Optional components that the profile disables (caches, sidecars, metrics
exporter) keep their upstream registries unless `global.imageRegistry` is set.

### Gateway endpoints

The Gateway has no authentication, so it answers `403` on administrative paths
for every client, operator peers included: flush and ingester shutdown,
`/config`, `/memberlist`, `/ui`, all `ring` pages, log deletion, cache
generation numbers, and rules/alerts. Push, queries, labels, tail and `/ready`
are unaffected. For administration, port-forward to the component itself, e.g.
`kubectl port-forward svc/<release>-loki-ha-ingester 3100`.

Setting `lokiHa.gateway.nginxConfig.httpSnippet`, `serverSnippet` or `file`
replaces these rules and the `/ready` route, so copy both from `values-ha.yaml`
into your version. Rendering fails when the `$aegis_loki_admin` map or its check
is missing; the chart does not check which paths your map lists. To allow a path,
for example the rules API with your own ruler, edit that map.

### S3 settings

The chart checks every `s3` and `aws` block of the generated Loki config
(common, ruler, `storage_config`, `object_store`, named stores). It rejects:

- credentials that are not exactly one `${ENV_NAME}` placeholder;
- a literal `extraEnv` value for a variable used in such a placeholder;
- credentials inside an endpoint or URL;
- `insecure_skip_verify`, always;
- `insecure` and `http://` endpoints, unless `lokiHaSecurity.allowInsecureS3` is
  `true`. An `http://` `sts_endpoint` or `dynamodb_url` is always rejected.

Not covered:

- What a placeholder resolves to: an `endpoint: ${S3_ENDPOINT}` that holds an
  `http://` address is not detected.
- Credentials outside S3 blocks, such as other storage providers
  (`alibabacloud`, `cos`, ...) or `sigv4` for ruler remote write. The HA profile
  uses none of them; do not put literals there.

### SeaweedFS (S3 over HTTP)

Loki can use an existing SeaweedFS, such as the one in
`stacked_charts/kubernetes/seaweedfs`, whose S3 API is plain HTTP on port 8333.
This chart does not deploy an object store. Add to your environment overlay, on
top of `values-ha.yaml`:

```yaml
lokiHaSecurity:
  allowInsecureS3: true

lokiHa:
  defaults:
    extraEnvFrom:
      - secretRef:
          name: aegis-loki-s3   # keys AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY

  loki:
    storage:
      type: s3
      bucketNames:
        chunks: aegis-loki-chunks
        ruler: aegis-loki-ruler
        admin: aegis-loki-admin
      s3:
        endpoint: "http://seaweedfs-s3.seaweedfs.svc.cluster.local:8333"
        region: "aegis"
        accessKeyId: "${AWS_ACCESS_KEY_ID}"
        secretAccessKey: "${AWS_SECRET_ACCESS_KEY}"
        s3ForcePathStyle: true
        insecure: true
```

- Endpoint: `<service>.<namespace>`. The names above fit a SeaweedFS release
  called `seaweedfs` in the namespace `seaweedfs`.
- Create the three buckets first; neither chart creates them by default. In
  `weed shell`: `s3.bucket.create -name aegis-loki-chunks`, and so on.
- Create the Secret in the Aegis namespace. Prefer a SeaweedFS identity limited to
  `Read`, `Write` and `List` on these buckets over its admin key.
- `region` can be any name made of letters, digits, `-` and `.`. The chart does not
  check it, but Loki cannot use S3 when it contains other characters, such as `_`.
- Keep `s3ForcePathStyle: true`. Without it Loki looks up `<bucket>.<endpoint>`,
  which has no DNS record in the cluster.
- Logs cross the network unencrypted between Loki and SeaweedFS. The secret key is
  not sent, only request signatures. Use this only inside a trusted cluster.
- Loki accepts logs even when S3 is unreachable, and `/ready` does not check S3.
  After installing, confirm that objects appear in the chunks bucket and that the
  ingester logs show no S3 errors.

## Loki NetworkPolicy peers

Each `lokiNetworkPolicy.operatorPeers` entry must be scoped, in standalone and
HA mode:

- a `namespaceSelector` or `podSelector` with `matchLabels` or an `In`
  expression. Empty selectors, or only `Exists`, `NotIn` or `DoesNotExist`, are
  rejected;
- or an `ipBlock.cidr` of at least `/8` (IPv4) or `/32` (IPv6).

Limits of this check:

- Entries are checked one by one. Several entries can still add up to a wide range.
- `/8` is only a floor. If your pod and node addresses are all in `10.0.0.0/8`,
  allowing that range admits the whole cluster. Use the smallest range you can.
- It cannot know how common a label is. A label that every namespace has passes.
- `namespaceSelector: {}` with a scoped `podSelector` is allowed: anyone who can
  create pods with that label, in any namespace, gets access. Prefer naming the
  namespace too.
- Policies work only with a CNI that enforces NetworkPolicy.

## Upgrade notes

**All installations**

- An `operatorPeers` entry that is too broad now stops `helm upgrade`. Scope it first.

**HA Loki installations**

- The Loki config ConfigMap is renamed from `loki-ha` to `<release>-loki-ha`, so
  two releases can share a namespace. Helm creates the new one, restarts the Loki
  pods and removes the old one. PVCs, Services and S3 data keep their names. An old pod
  that is rescheduled before its restart cannot mount the removed ConfigMap; it
  recovers when the rollout replaces it. Upgrade while all Loki pods are healthy,
  and update anything outside the chart that reads `loki-ha`.
- Use the new `values-ha.yaml`. With `--reuse-values`, or your own copy of the old
  file, rendering stops until the config object names and Gateway restriction are
  added. Such a copy also keeps pulling from `docker.io` until you add the two
  `image.registry` keys; that is not an error.
- The Gateway now answers `403` on admin paths (see above). Log deletion, the
  rules API and ring pages no longer work through it.
- An overlay that sets `lokiHa.queryScheduler.podDisruptionBudget.minAvailable`
  must drop it. The budget is now `maxUnavailable: 1`, which allows the same
  single disruption with 2 replicas.
- Literal S3 credentials in `extraEnv` and `http://` S3 endpoints are now rejected.
  For a store that only speaks HTTP, set `lokiHaSecurity.allowInsecureS3: true`.

## Tests

```bash
python3 kubernetes/aegis/tests/test_chart.py   # needs helm and PyYAML, no cluster
```

`HELM=/path/to/helm` selects another Helm binary. Test with 3.16 as well as a
current version: they handle `null` values from a parent chart differently.
