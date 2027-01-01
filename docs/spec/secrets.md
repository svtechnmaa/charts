---
type: Spec
title: "Secrets in charts"
description: "Which chart may create a password, token or key, the values keys every chart offers for it, and how to add one without a second generator."
tags: [secrets, passwords, tokens, helm, maxscale]
status: draft
generated: { by: "claude-code/opus", at: "2026-12-29T08:00:00Z" }
sources:
  - id: secrets-tpl
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/common/templates/_secrets.tpl
    title: "common secret helpers"
  - id: mx-tpl
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/maxscale/templates/_helpers.tpl
    title: "maxscale template helpers"
  - id: st-secret
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/speedtest/templates/auth/secret.yaml
    title: "speedtest Secret template"
---

This file covers every credential that a chart creates or reads. Read it before you touch a `Secret` template, a credential in values or a login setting.

- **Stack**: an umbrella chart in the repo `stacked_charts` that installs several charts from here as **subcharts**, in a namespace of its own.
- **Credential**: a password, token, API key, signing or encryption key, or similar. A rule says "password" only when it is about a password.
- **Producer**: the one place that creates a credential. A **consumer** only reads it.
- **Alias**: a second name under which a stack installs the same chart again.
- **Vendored**: a packaged copy (`.tgz`) of another chart, committed in `charts/` of a chart.
- **Ansible**: the installer, the repo `SVTECH-installation-automation`.
- **Feature is on**: the values switch on the part of the chart that needs the credential, for example with `enabled: true`.

**Status:** this file is a draft, but its Rules and every row marked Accepted or Rejected under [Decisions](#decisions) bind people and agents now.

- A rule that starts with "Target:" is not met by all existing code yet. That is expected. Leave the old code as it is, unless your task is to migrate it.
- New or changed code follows every rule.
- Stop and ask when a request needs new code that breaks a rule, or when a step would change a running site.

# The three Secrets

Target: the namespace of a stack has at most three Secrets for the credentials that charts share or that come from outside, one for each kind.

| Secret | Holds | Value is made by | Secret is created by | Group in the stack's values |
|---|---|---|---|---|
| `auth-database` | database accounts | random, by the one who creates the Secret | the stack. With an external database: Ansible | `global.authenDatabase` |
| `auth-token` | tokens and keys that our own services accept | random, by the stack | the stack | `global.authenToken` |
| `auth-supplied` | values issued outside, such as a GitHub token | the issuer | Ansible, from the inventory. On an install by hand: the person who runs Helm | none of its own: its entries are in `global.authenToken` |

A **group** is a block in the values of the stack. It has one **entry** for each credential, and one `existingSecret`: the name of its Secret.

How to use them:

- One key in the Secret for each account. The key has the name of the entry, `auth_<application>_<username>` ([names](#names-of-credentials)). For an account of our own, this is also the username.
- A pod needs only the Secret name and the key. It reads the value with `secretKeyRef`.
- An entry has an `existingSecret` too. Empty means: use the Secret of the group. A name means: use that Secret instead. So every entry for a value from outside names `auth-supplied`, and nothing is generated for it.
- Never put a token in `global.authenDatabase`. Each entry there becomes a database user.
- Never let Helm and Ansible write to the same Secret. The stack adds no key to a Secret that it did not create.

The [worked example](#how-the-keys-map-to-the-three-secrets) shows the values, the Secrets and the pod.

Outside this structure:

- a credential that one chart generates only for itself, or lends to one other chart ([cases 1 and 2](#choose-the-case)). It stays in the Secret of that chart;
- Secrets of a Kubernetes type, such as `ghcr-pull-secret` and TLS;
- the Secret with the init SQL of the database, which repeats the passwords of `auth-database`;
- a Secret for a chart that fixes the key names, such as `mariadb-galera`.

# Rules

1. Each credential has exactly one producer. Two charts that both generate "the same" value get two different ones.
2. Target: a workload reads a credential with `secretKeyRef` or from a mounted Secret. Never put it in a plain `value:`, a ConfigMap or a container command, because anyone who can read the manifest can then read it.
3. Target: every credential has all four [standard values keys](#standard-values-keys), in the password form or the token form. An example in the docs shows all four too.
4. When `existingSecret` is set, the chart creates no Secret for that value and generates nothing.
5. Target: a credential in `values.yaml` is empty by default. What an empty value means depends on the [case](#choose-the-case):
   - Cases 1 and 2: the chart generates the value.
   - Cases 3 and 4, and issued outside: the render fails when the feature is on and `existingSecret` is empty too. The message names both keys: `existingSecret`, and `password` or `token`.
   - This rule is about the subchart. In a stack's own values, an empty password in case 4 is correct: the stack is the producer and generates it.
6. Target: a chart never generates a credential for a service that it does not run. The service would not know the new value. The `speedtest` chart fails the render for this reason.[^st-secret]

# Two kinds of credentials

| | Generated here | Issued outside |
|---|---|---|
| What | a random value that our own service accepts | a value that someone else issues |
| Examples | database password, JWT signing key, API token that our chart seeds | GitHub token, registry pull login, SMTP relay password, data provider token |
| Producer | one chart or the stack, by the cases below | nobody here. The operator of the site supplies the value |
| Charts read it through | `existingSecret`, or the chart's own Secret | target: `existingSecret` in every chart. Today many charts copy it from a value into their own Secret |
| Lifetime | kept and reused; changes only in a planned rotation | has an owner and an expiry; rotated at the issuer first |

Never commit either kind.

# Choose the case

```mermaid
flowchart LR
  K("Issued outside?") -->|Yes| O["Nothing generates it:<br/>supplied in auth-supplied"]
  K -->|No| Q0("An account that the stack<br/>creates, such as a database user?")
  Q1("Used outside<br/>this chart?")
  Q2("Three or more<br/>charts need it?")
  Q3("Does this chart run<br/>the service that checks it?")
  Q0 -->|Yes| C4["Case 4: the stack generates it<br/>in auth-database or auth-token"]
  Q0 -->|No| Q1
  Q1 -->|No| C1["Case 1: this chart generates it<br/>in its own Secret"]
  Q1 -->|Yes| Q2
  Q2 -->|Yes| C4
  Q2 -->|No| Q3
  Q3 -->|Yes| C2["Case 2: this chart generates it<br/>in its own Secret,<br/>the other chart reads it"]
  Q3 -->|No| C3["Case 3: this chart<br/>only reads it"]
```

- An account that the stack creates is case 4 even when only one application uses it, because the stack also needs its password. With an external database, Ansible takes the place of the stack.
- To count, include every chart that must know the value, also the one that checks it. A chart that a stack installs twice, under two aliases, counts as two.
- A stack can produce a login that a chart checks only when that chart accepts `existingSecret`. Until then the chart stays the producer.
- With `existingSecret`, a stack may also take over a login that only two charts use, which would otherwise be case 2. The value then moves from the Secret of the chart to one of the three.

| Case | Producer | Does this chart create a Secret? | Copy from |
|---|---|---|---|
| 1. Private | this chart | yes | Django admin in `speedtest`[^st-secret] |
| 2. Lent to one chart | this chart | yes, the other chart points to it | `git-http`, `emqx` |
| 3. Borrowed from one chart | the other chart | only from a supplied `password` or `token` | `mqtt.auth` in `speedtest`[^st-secret] |
| 4. Shared | the stack | no, it reads `auth-database` or `auth-token`. Its own Secret only from a supplied `password` or `token` | `grafanaConfig.database.auth` in `grafana` |

A shared credential may be random, as long as only one place generates it. Do not copy `maxscale` for case 4: it is an [exception](#maxscale-accounts).

# Standard values keys

There are two forms. Each has four keys. Always write all four, in this order, also in an example or a partial values file.

**Password form**, for a login with a username and a password, such as a database account or an admin login:

```yaml
<component>:
  auth:
    username: <name>
    password: ""
    existingSecret: ""
    existingSecretPasswordKey: <KEY>
```

**Token form**, for a token, an API key, a signing key or an encryption key:

```yaml
<component>:
  auth:
    username: <name>
    token: ""
    existingSecret: ""
    existingSecretTokenKey: <KEY>
```

| Key | Meaning |
|---|---|
| `username` | The account that logs in. For a token: the account that the token belongs to, such as the GitHub account, or the purpose of the token. See [names](#names-of-credentials). |
| `password` or `token` | The value. Cases 1 and 2: replaces the random value. Cases 3 and 4: the chart stores it in its own Secret, and it must equal the value that the service already has. Labs only, because Helm keeps it in the release history. |
| `existingSecret` | Name of a Secret that something else created. It wins over `password` and `token`. |
| `existingSecretPasswordKey` or `existingSecretTokenKey` | The key inside that Secret. |

- Some services take a token without a username, and a signing key has none. Keep the key `username`: write the purpose or `""`, and add the comment `# not used by the template`.
- A new block has all four keys. An existing chart keeps its keys until it is changed. For example, `renderer.auth` in `grafana` has `token`, `existingSecret` and `existingSecretTokenKey`, but no `username`. `externalDatabase` in `tacgui`, `freeradius` and `daloradius` has `user` instead of `username`. Helm ignores a key that the chart does not read, so check the chart before you set one.
- Render `existingSecret` and the key with `tpl`, as `grafana` and `maxscale` do.[^mx-tpl] A stack can then point many charts at one global value. The helper `common.secrets.name` does not call `tpl`.[^secrets-tpl]
- A new `existingSecret` name does not change the environment variables of the workload. A stack relies on this to switch between a database inside and outside the cluster.
- These keys are an interface. To rename one, follow [rename or remove a key](chart-values.md#rename-or-remove-a-key).

## How the keys map to the three Secrets

A made-up example of the target, for the credentials of two applications in the namespace `stack-a`. All names in it are placeholders.

**1. The values of the stack.** Every entry has all four keys. Extra keys, such as `database`, come after them.

```yaml
global:
  authenDatabase:
    existingSecret: auth-database       # the Secret of this group
    auth_grafana_userA:
      username: auth_grafana_userA
      password: ""                      # empty: the stack generates it
      existingSecret: ""                # empty: auth-database
      existingSecretPasswordKey: auth_grafana_userA
      database: grafana                 # extra key
    auth_grafana_userA_readonly:
      username: auth_grafana_userA_readonly
      password: ""
      existingSecret: ""
      existingSecretPasswordKey: auth_grafana_userA_readonly
  authenToken:
    existingSecret: auth-token          # the Secret of this group
    auth_report_ui_userA:
      username: auth_report_ui_userA
      token: ""                         # empty: the stack generates it
      existingSecret: ""                # empty: auth-token
      existingSecretTokenKey: auth_report_ui_userA
    auth_report_ui_userA_readonly:
      username: auth_report_ui_userA_readonly
      token: ""
      existingSecret: ""
      existingSecretTokenKey: auth_report_ui_userA_readonly
    auth_grafana_github_source:
      username: <GitHub account>        # the account at the issuer
      token: ""                         # stays empty: never generated
      existingSecret: auth-supplied     # another Secret than the group
      existingSecretTokenKey: auth_grafana_github_source

grafana:                                # what the stack passes to the chart
  grafanaConfig:
    database:
      auth:
        username: auth_grafana_userA
        password: ""
        existingSecret: auth-database
        existingSecretPasswordKey: auth_grafana_userA
```

A real stack fills the block `grafana` from the entry with a template, so that nobody types a name twice.

**2. The Secrets in Kubernetes.** This is an illustration, shortened to the lines that matter. `describe` shows names and sizes, never values. A generated value has 32 characters, so 32 bytes. The issuer decides the size of its token.

```text
$ kubectl -n stack-a get secret
NAME               TYPE                             DATA   AGE
auth-database      Opaque                           2      5m
auth-supplied      Opaque                           1      6m
auth-token         Opaque                           2      5m
ghcr-pull-secret   kubernetes.io/dockerconfigjson   1      5m

$ kubectl -n stack-a describe secret auth-database
auth_grafana_userA:           32 bytes
auth_grafana_userA_readonly:  32 bytes

$ kubectl -n stack-a describe secret auth-token
auth_report_ui_userA:           32 bytes
auth_report_ui_userA_readonly:  32 bytes

$ kubectl -n stack-a describe secret auth-supplied
auth_grafana_github_source:  93 bytes
```

**3. The Grafana pod.** The chart turns its block into these variables:

```yaml
env:
  - name: GF_DATABASE_USER
    value: auth_grafana_userA
  - name: GF_DATABASE_PASSWORD
    valueFrom:
      secretKeyRef:
        name: auth-database
        key: auth_grafana_userA
```

**4. With an external database.** Ansible creates `auth-database` with the same keys before it runs Helm, and passes only the name: `--set global.authenDatabase.existingSecret=auth-database`. The stack finds the Secret and writes none. The variables of step 3 and the other two Secrets stay the same.

Not every stack and chart supports this example yet. `docs/spec/secrets.md` in `stacked_charts` lists what is missing in the stacks. The `grafana` chart reads only the login of its own database from an existing Secret.

Proposed: a shared or supplied login with a password that is not a database account, such as InfluxDB or an SMTP relay, is an entry in `global.authenToken` too, in the password form.

# Names of credentials

The name is `auth_<application>_<username>`:

- `<application>`: the application that uses the credential to log in, by its chart name. For the login of a person, it is the application that the person logs in to. Write a hyphen as an underscore.
- `<username>`: free text that the owner of the stack chooses. It must be unique on the service where the account lives.
- One credential per permission level. Do not give one credential every right.
- Use letters, digits and underscores, at most 63 characters (PostgreSQL's limit; MariaDB allows more). PostgreSQL changes capitals to small letters unless the name is quoted.

There is one form everywhere. Inside one namespace this is enough, because the namespace separates the stacks. On a service that several stacks share, such as one external MariaDB, each stack must use another `<username>`: `auth_grafana_userA` for one Grafana, `auth_grafana_userB` for the other.

Proposed tip, not a rule: choose a `<username>` that says who and what, such as `nmaa_readonly` in `auth_grafana_nmaa_readonly`. It is easier to read than `userA`, and it is unique by itself. Endings that say what: `admin`, `app` (reads and writes its own data), `readonly`, `monitor`, `service`.

Example: two stacks each have a Grafana, with one login that writes and one that only reads. The entry in the values and the key in the Secret have the same name as the username.

| | Grafana of stack A | Grafana of stack B |
|---|---|---|
| Writes | `auth_grafana_userA` | `auth_grafana_userB` |
| Only reads | `auth_grafana_userA_readonly` | `auth_grafana_userB_readonly` |

Names that do not follow the pattern:

- a Kubernetes Secret object uses hyphens, because underscores are not allowed there;
- an environment variable keeps the name that the application reads;
- built-in accounts: `root`, `mariabackup`, `elastic`, and the default administrator of the MaxScale REST API;
- names at an outside issuer. The pattern then names only our entry and the Secret key;
- Secrets of a Kubernetes type: image pull, TLS, basic auth;
- keys that a chart fixes, as in `influxdb`, `mariadb-galera`, `git-http` and `freeradius`;
- a running install, until it is migrated.

# Secret helpers

The `common` chart has four helpers. The vendored versions 1.4.3 and 1.5.3 are identical here.[^secrets-tpl]

| Helper | Arguments | Returns |
|---|---|---|
| `common.secrets.name` | `existingSecret`, `defaultNameSuffix`, `context` | the existing name, or `<fullname>-<suffix>` |
| `common.secrets.key` | `existingSecret`, `key` | the key, or its entry in `keyMapping` when `existingSecret` is an object |
| `common.secrets.exists` | `secret`, `context` | `true`, or nothing |
| `common.secrets.passwords.manage` | `secret`, `key`, `providedValues` (list of value paths, such as the path of `password` or `token`), `length`, `strong`, `context` | the password, already base64-encoded |

`common.secrets.passwords.manage` takes the first row that matches:[^secrets-tpl]

| Secret in the cluster | `password` or `token` in values | Result |
|---|---|---|
| exists, has the key | any | the stored value; the values input is ignored |
| exists, lacks the key | any | **an empty password, without an error** |
| none | set | the values input |
| none | empty, first install | a new random value; the default length is 10, so pass `length` 32 |
| none | empty, upgrade | the render fails and asks for the current password |

[Upstream Bitnami](https://github.com/bitnami/charts/blob/main/bitnami/common/templates/_secrets.tpl) fails in the second row. Our copy does not.

# MaxScale accounts

The `maxscale` chart has three account blocks under `maxscaleConfig`. Each has the four keys of the password form.

| Block | Default username | Database user? | Used for | Environment variables |
|---|---|---|---|---|
| `auth` | `maxscale_monitor` | yes | watches the database nodes and runs failover; also the init container `wait-for-mariadb` | `MONITOR_USER`, `MONITOR_PASSWORD` |
| `maxscaleUserAuth` | `maxscale` | yes | reads accounts and grants, so that MaxScale can check client logins | `MAXSCALE_USER`, `MAXSCALE_PASSWORD` |
| `restApiAuth` | `juniper` | no | administrator of the REST API | `MAXSCALE_ADMIN_USER`, `MAXSCALE_ADMIN_PASSWORD` |

| Setting | `auth` | `maxscaleUserAuth` and `restApiAuth` |
|---|---|---|
| `password` and `existingSecret` empty | the chart generates 32 characters in `<fullname>-auth` | the chart sets nothing, so the login is not under the control of the stack |
| `password` set | stored in `<fullname>-auth` | stored in `<fullname>-user-auth` or `<fullname>-rest-api-auth` |
| `existingSecret` set | read from that Secret | read from that Secret |

**Exception to Rules 5 and 6.** Both database accounts are case 4, but the chart renders without an error when `password` and `existingSecret` are empty. This keeps the default render of older stacks unchanged. The login then does not match the database, or is not under the control of the stack. So in a stack, always set `existingSecret` for `auth` and `maxscaleUserAuth`. The database must hold the same two passwords.

- An empty value inside that Secret counts as not set, so check that the value is there.
- The two newer blocks fail the render when a setting would be ignored: a password that is not a string, a missing username or key, a new username without a password, or `admin` as the REST API username.[^mx-tpl]
- Use letters and digits only. The image does not support other characters in these passwords ([PR 180](https://github.com/svtechnmaa/charts/pull/180)).

# How to

## Which code creates the value

For cases 1 and 2, and for the stack in case 4:

| Situation | Use | Secret missing on an upgrade |
|---|---|---|
| New chart | `common.secrets.passwords.manage`, `length` 32 | the render fails |
| Installed chart, value already in use | the same, in a **new** Secret | the render fails until someone supplies the current value. This is intended |
| Installed chart, new value, and the service reads it from the Secret at **every** start | the lookup of `git-http` | a new value is generated. That is safe, because the service takes it over. Then restart the charts that borrow it (case 2), because they still have the old value |
| Installed chart, new value, and the service stores it at the first start | `common.secrets.passwords.manage` in a new Secret | the render fails. Create the Secret by hand before the first upgrade |
| Key with a fixed format, such as a Fernet key | the lookup of `netforge-be` | a new key is generated. Data that the old key encrypted is lost, so back up the Secret, and restore it before the upgrade |
| Case 4, in a stack | the helper of the stack, with its two additions (see `stacked_charts`) | the render fails |

The lookup of `git-http` is in `kubernetes/git-http/templates/secret.yaml`:

1. Call `lookup` with `"v1"`, `"Secret"`, `.Release.Namespace` and the Secret name. Use an empty `dict` when it returns nothing.
2. If the data has the key, write that value as it is, because it is already base64-encoded. Fail with `required` if it is empty.
3. Otherwise take `password` or `token` from the values, and if that is empty, `randAlphaNum 32`. Pipe the result to `b64enc`.

The lookup of `netforge-be` is in `kubernetes/netforge-be/templates/app-secret.yaml`.

## Add a secret to a new chart

1. Choose one of [the three Secrets](#the-three-secrets), or the chart's own Secret for cases 1 and 2. The [case](#choose-the-case) decides.
2. Add all four [standard values keys](#standard-values-keys), in the password form or the token form. Leave `password` or `token` empty, and `existingSecret` too.
3. Cases 1 and 2: add a Secret template that renders only when `existingSecret` is empty. Fill it as the [table](#which-code-creates-the-value) says.
4. Case 2: put the Secret name and key in the chart README. The other chart needs them.
5. Cases 3 and 4, and issued outside: fail the render when `existingSecret` and the value (`password` or `token`) are both empty. Create a Secret only from a supplied value. Never generate.
6. Read the value with `secretKeyRef` in every container that needs it, init containers included.
7. [Check the change offline](#check-a-change-offline).

## Add a secret to an installed chart

Do not add a key to a Secret that sites already have and fill it with `common.secrets.passwords.manage`: the key comes out empty.

1. Choose one of [the three Secrets](#the-three-secrets), or the chart's own Secret for cases 1 and 2. For the chart's own Secret, pick the row in [which code creates the value](#which-code-creates-the-value).
2. Put the value in a new Secret of the chart, unless you use the lookup of `git-http`. That one also handles a new key in an old Secret.
3. For a value that is already in use, tell the operators to create the Secret by hand with the current value, and to name it in `existingSecret`, before the upgrade.
4. Keep the default render unchanged, or prepare the stacks first. A release pins the new version in every stack ([chart versions](chart-release.md#rules)).

## Check a change offline

Save this as a script and run it with `bash`. Set `A` and the four variables below it for the credential that you check. The example is a password. For a token, use the line for the token form.

```bash
A=(kubernetes/grafana --set global.adminUser=x)   # the chart, plus values that it needs to render
# B: the block. V: password or token. N: the key that names the Secret key. K: the default of N.
B=grafanaConfig.database.auth V=password N=existingSecretPasswordKey K=DB_PASSWORD   # password form
# B=renderer.auth V=token N=existingSecretTokenKey K=GF_RENDERING_RENDERER_TOKEN     # token form
O=$(mktemp -d)
helm template t "${A[@]}" --set $B.existingSecret=demo-secret,$B.$N=demo-key > $O/existing.yaml || exit 1
helm template t "${A[@]}" --set-string $B.$V=Canary123 > $O/value.yaml || exit 1
grep -q 'demo-secret' $O/existing.yaml || echo 'FAIL: the existing Secret is not used'
grep -qE 'key: "?demo-key' $O/existing.yaml || echo "FAIL: $N is not used"
grep -nE "^ +\"?($K|demo-key)\"?:" $O/existing.yaml && echo 'FAIL: the chart still creates a Secret for this value'
grep -n 'Canary123' $O/value.yaml && echo 'FAIL: the value is in plain text'
echo 'Checks ran. Compare the next two results with the table:'
helm template t "${A[@]}" --set-string $B.$V= > $O/empty.yaml && echo 'both empty: renders'
helm template t "${A[@]}" --set-string $B.$V= --is-upgrade > $O/up.yaml && echo 'upgrade, both empty: renders'
```

| Chart | Both empty | Upgrade, both empty |
|---|---|---|
| Case 1 or 2 with `common.secrets.passwords.manage` | renders | fails, asks for the current password |
| Case 1 or 2 with a lookup | renders | renders |
| Case 3 or 4 | fails, names both keys | fails, names both keys |

Read the error text: a failure for another reason proves nothing. An offline render cannot read the cluster, so it never proves that a stored password is kept. For that, run `helm upgrade` twice on a test cluster and compare the Secret. Ask the user which cluster to use.

# Traps

| Trap | Do this |
|---|---|
| A new key in a Secret that installs already have comes out empty (second row of the helper table). | Follow [add a secret to an installed chart](#add-a-secret-to-an-installed-chart). |
| `randAlphaNum` without a lookup gives a new value at every upgrade. | Use the [table](#which-code-creates-the-value). In a chart you do not know, read the Secret template before you leave a value empty. |
| A new `password` or `token` in values changes nothing once the Secret exists. | Rotate in the Secret and in the service, then restart the pods, because they read variables only at start. For a database or MaxScale account, follow the steps in `docs/spec/secrets.md` of `stacked_charts` (database in the cluster) or of `SVTECH-installation-automation` (external database). |
| A login that the application stores in its own database does not follow the Secret. `grafana` and `emqx` read the Secret only when they create the account ([PR 142](https://github.com/svtechnmaa/charts/pull/142)). | Change it in the application as well. |
| A new signing key ends every session and token that the old key signed. | Plan it as a logout for all users. |
| A new encryption key, such as a Fernet key, makes the data that is already encrypted unreadable. | Never replace it without the old key and a re-encryption. |
| `helm template` output, or a GitOps tool that cannot read the cluster, gets a new random value each time. | Never apply such output. Use `existingSecret` there. |
| `secretKeyRef` reads only Secrets in the namespace of the pod. It has no field for another namespace. | Put a copy of the Secret in each namespace that needs the value. |
| An unquoted number in values becomes scientific notation. | Quote passwords and tokens, or use `--set-string`. |

# Decisions

This table has only decisions about charts. The spec `docs/spec/secrets.md` in `stacked_charts` records the ones behind case 4: the stack generates shared credentials, there is no hook Job chart for database users, and all of this covers every credential, not only database passwords (owner, 2026-12-24).

| Decision | Why | Status | Date |
|---|---|---|---|
| A chart reads the same environment variables, from the same Secret keys, with a database inside and outside the cluster. The Secret name, the server and the database name may differ. | One template for both modes. | Accepted by the owner | 2026-12-24 |
| The database usernames stay `maxscale_monitor` and `maxscale` everywhere. | Existing databases use them. | Superseded by the next row | 2026-12-23 |
| Every credential is named at least `auth_<application>_<username>`, with one credential per permission level. `maxscale_monitor` and `maxscale` stay only as the defaults of the chart, on running installs until they are migrated, and in the cases that `SVTECH-installation-automation` lists. | One application may need several credentials with different permissions. | Accepted by the owner | 2026-12-24 |
| There is one form of the name. The stack is not a separate part of it. On a service that stacks share, each stack uses another `<username>`, such as `auth_grafana_userA` and `auth_grafana_userB`. This replaces earlier proposals to add the stack to the name. | The namespace already separates the stacks. | Accepted by the owner | 2026-12-24 |
| `maxscaleConfig.auth` is never renamed. | Stacks already use this released key. | Accepted by the owner | 2026-12-23 |
| The chart never generates the passwords of `maxscaleUserAuth` and `restApiAuth`. | The database user is created elsewhere, so a generated password would not match. | Accepted by the owner | 2026-12-23 |
| Every example of a credential shows all four [standard values keys](#standard-values-keys). A token has its own form of them, with `token` and `existingSecretTokenKey`. | A reader can copy a complete block. | Accepted by the owner | 2026-12-25 |
| [The three Secrets](#the-three-secrets): `auth-database`, `auth-token` and `auth-supplied`, with the groups `global.authenDatabase` and `global.authenToken`. An empty `existingSecret` in an entry means the one of its group. | One writer for each Secret, and one name for the installer to pass. | Accepted by the owner | 2026-12-25 |

# Open questions

1. Should `common.secrets.passwords.manage` fail when the key is missing, as upstream does? Proposed: yes. Each chart gets the fix only when its vendored copy is refreshed ([common chart](../architecture/common-chart.md)).

# Related

- [Chart values contract](chart-values.md), [database startup order](database-startup.md), and [cross-repo delivery](../architecture/cross-repo-delivery.md) for the merge order of a new values key.
- `docs/spec/secrets.md` in `stacked_charts` (producers per stack) and in `SVTECH-installation-automation` (external databases).

[^secrets-tpl]: common secret helpers
[^mx-tpl]: maxscale template helpers
[^st-secret]: speedtest Secret template
