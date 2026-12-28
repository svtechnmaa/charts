---
type: Spec
title: "Chart values contract"
description: "Value keys and layouts that stacks, release bots and shared helpers depend on."
tags: [values, helm, images, contract]
status: draft
generated: { by: "claude-code/opus", at: "2026-12-24T10:32:22Z" }
sources:
  - id: images-tpl
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/common/templates/_images.tpl
    title: "common image helpers"
  - id: pr-119
    resource: https://github.com/svtechnmaa/charts/pull/119
    title: "PR 119: images to ghcr.io/svtechnmaa and global.imageRegistry"
  - id: c-image
    resource: https://github.com/svtechnmaa/charts/commit/1d733bd
    title: "Release commit: image tag and chart version written by a bot"
  - id: tz-tpl
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/common/templates/_timezone.tpl
    title: "common timezone helper"
  - id: rep-tpl
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/common/templates/_replicas.tpl
    title: "common replicas helper"
  - id: grafana-auth
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/grafana/templates/validate-auth.yaml
    title: "Grafana retired-key checks"
  - id: grafana-tpl
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/grafana/templates/_helpers.tpl
    title: "Grafana template helpers"
  - id: pr-142
    resource: https://github.com/svtechnmaa/charts/pull/142
    title: "PR 142: speedtest and emqx charts, credential key moves"
---

A values key is an interface. Stacks use these charts as subcharts and set their keys, the installer overrides them with `--set`, and Helm ignores an unknown key without an error.

This file covers the shared `global.*` keys, the image block and how to retire a key. Keys for passwords and Secrets are in [standard values keys](secrets.md#standard-values-keys).

# Rules

1. Render every image with the helper `common.images.image`, from an [image block](#image-block).[^images-tpl]
2. A template must render when an optional `global` key is absent. `rundeck` breaks this rule: it reads `global.icinga2.enabled` without a guard, so it does not render on its own.
3. A new key gets a default that keeps the output unchanged. Set it in the stacks later. Exception: when the stack test of your PR needs the key, set it in the stack first ([order](../architecture/cross-repo-delivery.md#order)).
4. Never drop a key silently. See [rename or remove a key](#rename-or-remove-a-key).

# Shared global keys

| Key | Meaning |
|---|---|
| `global.imageRegistry` | Replaces `registry` of every image that the helper renders[^images-tpl] |
| `global.timezone` | Overrides the `timezone` of a chart that uses the helper `common.timezone`[^tz-tpl] |
| `global.ci` | `true` in CI. The helper `common.replicas` then returns 1[^rep-tpl] |
| `global.<chart>.enabled` | Set by the stack to switch a dependency on or off |
| `global.sharedVolume.enabled`, `global.sharedPersistenceVolume`, `global.hostPathPV.enabled`, `global.basePath` | See [shared storage](../architecture/shared-storage.md) |

# Image block

```yaml
image:
  registry: ghcr.io
  repository: svtechnmaa/<image>
  tag: <tag>
  pullPolicy: IfNotPresent
```

- Put the organisation in `repository`. `global.imageRegistry` replaces only `registry`: with `registry: ghcr.io/svtechnmaa` and `repository: busybox`, the override drops the organisation and the pull fails.
- Keep `tag:` below `repository:`. The release bot finds the `repository:` line with the image name and rewrites the next `tag:` line.[^c-image]
- The default location is `ghcr.io/svtechnmaa`, for third-party images too.[^pr-119] A few charts are [exceptions](../decision/0003-images-from-ghcr-svtechnmaa.md#consequences). Do not add one without a reason in the PR.

# Rename or remove a key

Never swap a key in one step. The stack and the installer cannot change at the same moment as the chart, and Helm ignores a key that the chart does not know. So a value can get lost without an error.

**Proposed:** the owner has not confirmed the two sequences below. Use them until then. We found no key that went through all the steps, but the code supports both halves. `grafana` still reads the old `global.adminUser`, which wins over the new `grafanaConfig.auth.username`.[^grafana-tpl] It also fails the render on other retired keys.[^grafana-auth]

## Rename

| Step | Repo | Change | Then wait for |
|---|---|---|---|
| 1 | here, as `feat:` | Accept both keys. Remove the old key from `values.yaml`, so that only a caller can set it. When the old key is set, it wins: a stack, installer or site that still sets it keeps its value | the release |
| 2 | `stacked_charts` | Set the new key and remove the old one, in every stack | the merge |
| 3 | installer | The same | the merge |
| 4 | here, as a [breaking change](chart-release.md#breaking-changes) | Remove the old key. Fail the render when it is set, and name the new key. Copy `kubernetes/grafana/templates/validate-auth.yaml` | the release |

A site with the old key in its own values file gets the error of step 4 at its next upgrade. That is intended.

## Remove without a replacement

1. Check that the default of the chart is right for everyone who sets the key today.
2. Stop setting the key in the installer, then in the stacks.
3. Here, as a breaking change: fail the render when the key is set, and say why it is gone.

## Rename in one step

Do this only when the owner agrees. PR 142 did it for Grafana.[^pr-142] Merge the stack first, then the chart. From the stack merge until the [chart is installable](chart-release.md#what-happens-after-a-merge), the stack runs the old chart, which ignores the new key and uses its default. Nobody may install or upgrade in that window. After it, an installer that still sets the old key fails.

[^images-tpl]: common image helpers
[^pr-119]: PR 119: images to ghcr.io/svtechnmaa and global.imageRegistry
[^c-image]: Release commit: image tag and chart version written by a bot
[^tz-tpl]: common timezone helper
[^rep-tpl]: common replicas helper
[^grafana-auth]: Grafana retired-key checks
[^grafana-tpl]: Grafana template helpers
[^pr-142]: PR 142: speedtest and emqx charts, credential key moves
