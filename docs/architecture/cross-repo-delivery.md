---
type: Architecture
title: "CI and cross-repo delivery"
description: "What CI tests for a chart change, how it uses the sibling repos, and in which order to land a cross-repo change."
tags: [ci, contract]
status: draft
generated: { by: "claude-code/opus", at: "2026-12-29T03:00:00Z" }
sources:
  - id: main-yml
    resource: https://github.com/svtechnmaa/charts/blob/main/.github/workflows/main.yml
    title: "Build and Test Charts workflow"
  - id: pages-yml
    resource: https://github.com/svtechnmaa/charts/blob/main/.github/workflows/deploy-page.yml
    title: "Pages deploy workflow"
  - id: reg-dir
    resource: https://github.com/svtechnmaa/charts/tree/main/kubernetes/docker-registry
    title: "docker-registry chart"
  - id: pr-174
    resource: https://github.com/svtechnmaa/charts/pull/174
    title: "PR 174: git-http chart"
  - id: pr-167
    resource: https://github.com/svtechnmaa/charts/pull/167
    title: "PR 167: Grafana Git Sync"
  - id: pr-163
    resource: https://github.com/svtechnmaa/charts/pull/163
    title: "PR 163: remove deprecated charts from NMAA and ELK"
---

Three repos form one delivery chain. This repo publishes charts, `stacked_charts` pins them in stacks, and the installer installs the stacks ([terms](../index.md#terms)). This file covers what CI tests here, the interfaces between the repos, and the order in which to merge a change that needs more than one of them.

# What CI tests

`main.yml` runs when a PR is opened, on every push to its branch, and on every push to `main`.[^main-yml]

1. It lists the changed chart directories.
2. It looks for those names in `Chart.yaml` and `image_chart_mapping.yml` of five stacks in `stacked_charts`: NMAA, ELK, TACGUI, RADIUS and NETFORGE.
3. If a stack matches, it creates test VMs, installs each matching stack with a playbook of the installer, and runs integration tests.
4. On `main`, it then releases the charts. See [what happens after a merge](../spec/chart-release.md#what-happens-after-a-merge).

# What CI does not test

- It runs no `helm lint` and no `helm template`. Run the commands under "Verify" in `AGENTS.md`.
- A chart in none of the five stacks gets no test. The jobs are skipped, not failed, so `Check job results` is green and the release still runs. Your offline render is then the only check.
- PR tests use the default branches of the sibling repos, not your sibling PRs. See [test with sibling branches](#test-with-sibling-branches).
- The PR diff is taken against the tip of `main`. A branch that is behind also shows charts that others changed, and tests more stacks than needed. Rebase first.

# Known offline results

Checked with Helm 3.16 on `main` at `e272085`. These faults are known: do not stop for them, do not report them as your regression, and do not fix them in an unrelated PR. Charts that are not listed pass `helm lint` and render without extra values.

| Chart | Without extra values | Input that makes it render |
|---|---|---|
| `daloradius`, `mage-ai` | `helm lint` fails, `helm template` works | none needed |
| `rundeck` | both fail on a missing guard | `--set global.icinga2.enabled=false` |
| `speedtest` | `helm template` fails by design | `-f kubernetes/speedtest/ci/values.yaml` |
| `grafana` | same | `--set grafanaConfig.auth.username=x` |
| `alert-history-writer` | same | `--set secret.create=false` |
| `docker-registry` | same | dummy values for `registry.http.secret`, `registry.s3.accesskey` and `registry.s3.secretkey` |
| `bngblaster-gui` | same | dummy values for `username`, `password`, `database` and `host` under `externalPostgresql`, and for `backend.secret.secretKey` and `backend.secret.fernetKey` |
| `aegis` | same | dummy values, starting with `host`, `user` and the password under `core.db`. Each error names the next one |

These charts create random passwords, so a few lines differ at every render: `airflow`, `airflow-postgresql-ha`, `daloradius`, `emqx`, `freeradius`, `git-http`, `grafana`, `influxdb`, `mage-ai`, `netforge-be` and `postgresql-ha`.

# Test with sibling branches

Only a manual run can select sibling branches. It creates test VMs, so ask first. A manual run never releases.

```bash
gh workflow run main.yml -R svtechnmaa/charts --ref <branch> -f stacked_charts_branch=<branch> -f installation_branch=<branch>
```

# Interfaces

| Interface | Owner | Consumer | Detail |
|---|---|---|---|
| Chart packages | this repo | `stacked_charts` | Served by the Pages deploy at `https://svtechnmaa.github.io/charts/artifacthub/`.[^pages-yml] Each stack pins an exact version |
| Chart name | this repo | `stacked_charts` | The directory name, `name` in `Chart.yaml` and the dependency name in the stack must be equal. CI copies `kubernetes/<name>` and packages it into the stack |
| Vendored dependencies | this repo | CI | That packaging step resolves nothing, so [`charts/*.tgz` must be committed](common-chart.md#rules) |
| Values keys, `global.*` included | this repo defines, stacks set | `stacked_charts`, installer | See [chart values](../spec/chart-values.md) |
| Stack dependencies and `image_chart_mapping.yml` | `stacked_charts` | CI here | They decide which stacks a PR tests |
| Image tags in `kubernetes/<chart>/values.yaml` | the release bot writes them | this repo | Do nothing by hand |
| Pull secret `ghcr-pull-secret` | the stack creates it | most charts here | See [case 4](../spec/secrets.md#choose-the-case) |
| `kubernetes/docker-registry`[^reg-dir] and `kubernetes/syncthing` | this repo | installer | Keep their values keys and the Service name stable |
| Playbooks `k8s_{nms,elk,tacgui,netforge,radius}_for_ci.yml` | installer | CI here | They install the test stacks |

# Order

"Wait for the release" means: wait for the `no-ci: Release charts ...` commit and for the Pages deploy after it.

| Change | Merge order |
|---|---|
| New chart | 1. Here, at version 0.1.0, with [`common` vendored](common-chart.md#vendor-common-in-a-new-chart). 2. Wait for the release. 3. Add the dependency to the stack, and write its first pin by hand: the published version, usually 0.2.0. CI writes all later pins. `git-http` landed this way.[^pr-174] |
| New values key | 1. Here, with a default that keeps today's behaviour. 2. Wait for the release. 3. Set it in the stacks. 4. Set it in the installer. |
| New values key that the stack test of your PR needs | Set it in the stack first. The released chart ignores it. Then merge here. Grafana Git Sync landed this way.[^pr-167] |
| Renamed or removed key | Several steps, see [rename or remove a key](../spec/chart-values.md#rename-or-remove-a-key). |
| Other [breaking change](../spec/chart-release.md#breaking-changes) | 1. Find who depends on the old behaviour: search the stacks and the installer for the key or resource name. 2. If they can work with the old and the new chart, change them first. If not, agree on a time without installs with the owner. 3. Merge here, and wait for the release, which reaches every stack at once. 4. Finish the consumers. |
| Retired chart | Remove it from the stacks and the installer first. The source can stay here, as with `proxy`, `thruk` and `nagvis`.[^pr-163] |
| New image tag | Nothing to merge. The release bot writes it here. |

[^main-yml]: Build and Test Charts workflow
[^pages-yml]: Pages deploy workflow
[^reg-dir]: docker-registry chart
[^pr-174]: PR 174: git-http chart
[^pr-167]: PR 167: Grafana Git Sync
[^pr-163]: PR 163: remove deprecated charts from NMAA and ELK
