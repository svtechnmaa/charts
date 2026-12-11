# Grafana Helm chart

This chart deploys Grafana and initializes organization-specific dashboards,
datasources, and library panels from `grafana-entities`.

Grafana login and database access use separate accounts. Set the admin username
through `global.authenUsers.grafana.user` or `grafanaConfig.auth.username`.

## Admin credentials

| Choice | `grafanaConfig.auth` |
| --- | --- |
| Generate a password on first install | Leave `password` and `existingSecret` empty. The chart creates `<fullname>-admin`. |
| Supply an initial password | Set `password` and leave `existingSecret` empty. |
| Use an existing Secret | Set `existingSecret` and `existingSecretPasswordKey` to a Secret and key in the release namespace. |

An external Secret takes precedence over `password`. For a managed Secret, an
existing password is preserved on cluster-backed upgrades, even if values
contain a different password. Offline `helm template` cannot read that stored
value. The admin username must be nonempty; an empty managed password is
generated as 32 characters on first install. Grafana startup settings do not
change the password of an account already stored in its database. When using an
existing Grafana database, supply that account's current password.

## Database credentials

Set the connection under `grafanaConfig.database`, including `mysqlHost`,
`mysqlPort`, and `mysqlDB`. Set `grafanaConfig.database.auth.username` and either
`auth.existingSecret` with `auth.existingSecretPasswordKey`, or `auth.password`
matching the existing database user. The chart does not create the SQL account
or schema. An empty password without an external Secret fails rendering.

If admin authentication uses an external Secret, the chart-managed Secret holds
only the fallback DB password; the external admin Secret is not modified. If
both passwords are external, `<fullname>-admin` still holds the renderer token unless
`renderer.auth.existingSecret` is set or rendering is off. Only then is no managed
auth Secret created. Admin and DB keys must differ when both are stored in the managed Secret.

## Configuration

| Key | Purpose |
| --- | --- |
| `gitsync.enabled` | Enables the Grafana init Job. |
| `gitsync.mode` | `git` uses git-http; `github` reads GitHub directly. |
| `gitsync.git.url` | Destination Git URL in `git` mode. |
| `gitsync.git.auth` | Existing git-http Secret and its username/password keys. |
| `gitsync.github.url` | GitHub source URL; also used when a branch is missing on git-http. |
| `gitsync.organizations[]` | Shared by the selected mode; each entry has `org`, `branch`, `path[]`, and optional `write`. |
| `gitsync.secureFiles` | Shared initial datasource credentials, keyed by datasource name. |
| `grafanaEntities.image` | Entities image; must contain `git` and `yq` v4. |
| `grafanaConfig.auth` | Grafana admin username/password or existing Secret. |
| `grafanaConfig.database` | MariaDB/MySQL connection and credentials. |
| `grafanaConfig.subPath` | Grafana URL prefix used by all init Job API calls; empty for root. |
| `global.github.fg_token` | GitHub source access and GitHub-mode Git Sync token. |

Changing `gitsync.mode` or its URL requires a full Helm upgrade so the Grafana
Deployment receives the new Git host and TLS setting. Rendering or applying only
the init Job leaves the running Grafana Pod unchanged. The Job checks these
settings when `/api/admin/settings` is accessible; otherwise it logs a warning.
The active URL supplies the allowed Git host automatically. HTTP enables
`GF_PROVISIONING_ALLOW_INSECURE`; HTTPS disables it. When changing mode or URL,
migrate existing Repository resources that still use the previous host.

The chart accepts legacy `global.adminUser` and `global.adminPassword`.
For username and initial password independently, a nonempty
`global.authenUsers.grafana.*` takes precedence, followed by a nonempty legacy
`global.admin*`, then `grafanaConfig.auth.*`. Existing managed passwords and
external Secret references take precedence over initial password values.
Remove legacy keys when moving to local auth values. If switching from an
external to a managed admin Secret against an initialized Grafana database,
provide the account's current password; generating a new Secret does not
change its password in SQL.

Example:

```yaml
gitsync:
  enabled: true
  mode: git
  organizations:
    - org: Main
      branch: main
      path: [nmaa, itim]
      write: true
  git:
    url: http://git-http:8080/git/grafana-entities.git
    auth:
      existingSecret: git-http-auth
      usernameKey: username
      passwordKey: password
  github:
    url: https://github.com/example/grafana-entities.git
  secureFiles:
    audit-config:
      user: example-user
      password: example-password
```

Keep credential values in a private values overlay. The chart renders
`secureFiles` into a Kubernetes Secret, and only `datasource-init` imports its
keys through `envFrom`. A Job rendered alone without `secureFiles` can still
consume an existing datasource Secret; if the Secret is absent, the Job starts
without credential variables. A full Helm upgrade without `secureFiles` removes
the chart-managed Secret. Datasource YAML may use
`$__env{GF_DS_AUDIT_CONFIG_PASSWORD}`. The Job
resolves the placeholder before calling Grafana's API. Missing credential
variables produce an unauthenticated datasource and a warning; a plugin that
requires credentials may still reject it.

## Local and external rendering services

`renderer.enabled` and `chrome.enabled` control their local containers and
Services. `renderer.url` and `chrome.url` independently configure the endpoints
used by Grafana. To use shared services, disable the local containers and set
reachable URLs. To disable an integration, also clear its URL:

```yaml
renderer:
  enabled: false
  url: ""
chrome:
  enabled: false
  url: ""
```

Leaving a default URL while disabling its local container requires another
service at that address. `chrome.resources` configures the local Chrome
container.

The current chart sets Grafana's `GF_RENDERING_RENDERER_TOKEN` and the local
renderer sidecar's `AUTH_TOKEN` from the configured Grafana admin password
Secret key. It does not support the separate `renderer.auth.*` values described
in older chart revisions. If using an external renderer, configure its token to
match this value.

## Init flow

1. In `git` mode, missing git-http `main` is seeded once from the entities image.
   Existing `main` is retained. A missing organization branch is fetched from
   GitHub and pushed to git-http under the same name. If GitHub is reachable but
   confirms that branch is absent, the Job creates the branch from the entities
   image's local `main` commit and logs the source SHA. The same fallback applies
   when GitHub cannot be reached due to a network error; authentication, TLS, and
   other source errors still fail the Job. GitHub mode requires the selected
   branch to exist on GitHub and never pushes to git-http. No organization branch
   is promoted to `main` or `upstream`.
2. The entities initContainer exports the selected commit for each organization
   into a separate directory on a shared `emptyDir` volume, then converts its
   datasource YAML files to JSON with `yq` for the API worker.
3. The organizations initContainer ensures each Grafana organization exists.
4. Three Job containers run concurrently. `gitsync-init` configures dashboard
   Git Sync for `<path>/dashboards`; `datasource-init` creates missing
   datasources from `<path>/datasources/*.yaml` via Grafana API; `library-init`
   creates or updates `<path>/libraryelements/**/*.json` through Grafana API.
   Library panels removed from Git remain in Grafana until deleted in the UI.

Datasource files contain a YAML list with one or more entries. The Job selects
existing datasources by UID or name and never updates them, so UI edits and
credentials remain intact on reruns. Credential changes in `secureFiles` apply
only to newly created datasources in a new Job Pod. Multiple new organizations
share the same `secureFiles` values; credentials can then be edited separately
in Grafana. The Job creates the first datasource declared with `isDefault: true`
before the others so Grafana does not select a different initial default. If
multiple files declare defaults, later ones are created as non-default and the
Job logs this choice. If a different default already exists, the Job leaves it
unchanged and logs the conflict. Without an explicit default, Grafana may
select the first datasource created in a new organization. After processing
each organization, the Job reads Grafana's API and logs its actual default.

## Renderer token

Grafana 13+ refuses to start with the default `[rendering] renderer_token`. The
chart sets `GF_RENDERING_RENDERER_TOKEN` on Grafana and `AUTH_TOKEN` on the
renderer sidecar. Both read one key, `renderer.auth.existingSecretTokenKey` (default `GF_RENDERING_RENDERER_TOKEN`).

By default the key lives in `<fullname>-admin`, next to the admin and database
passwords. On first install the chart uses `renderer.auth.token` or generates 64
random characters. Upgrades keep the stored value, so changing `renderer.auth.token`
later has no effect. To change the token on an existing release, use
`renderer.auth.existingSecret`.

| Choice | Values |
| --- | --- |
| Auto-generate | Defaults. Stores a random 64-character token in `<fullname>-admin`. |
| Supply a token on first install | `renderer.auth.token`. |
| Reference a Secret | `renderer.auth.existingSecret` (same namespace). The managed token key is not created. |

`renderer.auth.existingSecret` must name a Secret you manage, not `<fullname>-admin`.
The render fails otherwise. The token key must differ from the admin and database
password keys.

Offline `helm template` (for example, GitOps tools) can't look up the stored token, so set `renderer.auth.token` or `renderer.auth.existingSecret` there. After editing the Secret named in `renderer.auth.existingSecret` in place, restart the Deployment so every container reads the new token.

For an external renderer (`renderer.enabled: false` with a `renderer.url`), set
`renderer.auth.token` on first install, or `renderer.auth.existingSecret`, to the
token that renderer uses. For an existing release, use `renderer.auth.existingSecret`.

## GDG config mount

The init Job mounts the same GDG config at both `/etc/gdg/importer.yml` and
`/etc/gdg/gdg.yml`: gdg 0.9 reads `gdg.yml` first, gdg 0.7 reads only `importer.yml`.
Caution: gdg 0.9 images ship an example `/etc/gdg/gdg.yml` pointing at
staging.grafana.com, so running gdg by hand in the Grafana pod without the chart's
config targets the wrong Grafana.

The init Job also wraps library element files in `{"Entity": ..., "NestedPath": ...}`
before uploading when the image's gdg is 0.9 or newer. Files exported by gdg 0.7 are
flat and make gdg 0.9 panic; with gdg 0.7 the files are left untouched.

## Standalone values

For a Grafana installation without Git Sync, save a private values overlay.
Replace the database Secret reference with one that exists in the release
namespace:

```yaml
grafanaConfig:
  auth:
    username: admin
    password: "" # Generate on first install, or supply the existing account password.
  database:
    mysqlHost: mariadb
    mysqlPort: 3306
    mysqlDB: grafana
    auth:
      username: grafana
      existingSecret: database-auth
      existingSecretPasswordKey: grafana-password
  subPath: /grafana
gitsync:
  enabled: false
```

From the charts repository, run `helm upgrade --install grafana
./kubernetes/grafana -n <namespace> -f <private-values.yaml>`.

## Verify

```bash
helm lint --strict . --set global.authenUsers.grafana.user=example-admin
helm template nmaa . --set global.authenUsers.grafana.user=example-admin
kubectl logs job/grafana-init -c grafana-entities
kubectl logs job/grafana-init -c datasource-init
kubectl logs job/grafana-init -c library-init
```
