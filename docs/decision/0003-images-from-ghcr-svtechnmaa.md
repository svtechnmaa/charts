---
type: Decision
title: "Images come from ghcr.io/svtechnmaa"
description: "Default images live in one registry, and global.imageRegistry can redirect all of them."
tags: [images, registry]
status: draft
generated: { by: "claude-code/opus", at: "2026-12-24T04:30:32Z" }
sources:
  - id: pr-119
    resource: https://github.com/svtechnmaa/charts/pull/119
    title: "PR 119: images to ghcr.io/svtechnmaa and global.imageRegistry"
  - id: images-tpl
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/common/templates/_images.tpl
    title: "common image helpers"
---

# Images come from ghcr.io/svtechnmaa

**Status:** Proposed

Default images live in one registry, and one value can redirect all of them.

## Context

Charts used images from several public registries, each with its own path.

Not known: PR 119 states the change but not the reason.[^pr-119] Installs behind a private registry are the likely one. The owner must confirm it.

## Decision

Default images use `registry: ghcr.io` and `repository: svtechnmaa/<image>`. Third-party images are copied there first. Templates render images with the helper `common.images.image`, which lets `global.imageRegistry` replace the registry.[^images-tpl] PR 119 moved the existing charts.

The format is in [image block](../spec/chart-values.md#image-block).

## Consequences

- One value points a whole stack at a private registry.
- A new third-party image needs a copy in `ghcr.io/svtechnmaa` before the chart merges.
- `aegis` and some sidecar images of `airflow`, `freeradius` and `postgresql-ha` do not follow this yet.

[^pr-119]: PR 119: images to ghcr.io/svtechnmaa and global.imageRegistry
[^images-tpl]: common image helpers
