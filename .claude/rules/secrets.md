---
paths:
  - "kubernetes/*/values*.yaml"
  - "kubernetes/*/templates/**/*{[Ss]ecret,auth,_helpers}*"
  - "kubernetes/*/templates/**/*{[Dd]eployment,statefulset}*"
  - "kubernetes/*/templates/**/*{[Cc]onf,cm,init,seed,env,cron}*"
  - "kubernetes/*/templates/configMaps/**"
  - "kubernetes/common/templates/**"
---
If the change touches a password, token, key, Secret or login, read `docs/spec/secrets.md` before you edit.

- Shared or supplied credentials are in three Secrets: `auth-database`, `auth-token` (the stack generates) and `auth-supplied` (issued outside). Only cases 1 and 2 generate a value in the chart's own Secret. Cases 3 and 4 may store a supplied value there, for labs.
- One producer per credential. A consumer sets `existingSecret` and generates nothing. Never generate a value that someone else issues.
- Read it with `secretKeyRef`. Never use a plain `value:`, a ConfigMap or a default in `values.yaml`.
- Do not add a new key to a Secret that installs already have: the helper returns an empty value.
- Name it `auth_<application>_<username>`, one per permission level. Always write all four values keys: `username`, `password`, `existingSecret`, `existingSecretPasswordKey`. For a token: `token` and `existingSecretTokenKey`.
