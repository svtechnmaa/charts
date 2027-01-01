---
type: Decision
title: "Commit vendored chart dependencies"
description: "Dependency archives are committed and Chart.lock is ignored, so packaging needs no dependency resolution."
tags: [helm, dependencies]
status: draft
generated: { by: "claude-code/opus", at: "2026-12-24T04:30:32Z" }
sources:
  - id: gitignore
    resource: https://github.com/svtechnmaa/charts/blob/main/.gitignore
    title: ".gitignore"
  - id: main-yml
    resource: https://github.com/svtechnmaa/charts/blob/main/.github/workflows/main.yml
    title: "Build and Test Charts workflow"
---

# Commit vendored chart dependencies

**Status:** Proposed

Each chart commits its dependency packages, so CI and offline work need no dependency download.

## Context

Charts depend on `common` with the range `1.x.x`. The dependency comes from the Helm repository that this same repo publishes.

Not known: the reason was not written down. The owner must confirm that this is intended, and say if the 1.4.3 copies must move to 1.5.3.

## Decision

Commit `charts/*.tgz` in each chart. Ignore `Chart.lock`.[^gitignore] CI packages what is committed and does not run `helm dependency update`.[^main-yml]

## Consequences

- A checkout of `main` can be linted, rendered and packaged offline.
- A release never changes a dependency by accident.
- A fix in `common` needs one refresh per consumer, and copies drift. See [the common chart](../architecture/common-chart.md).

[^gitignore]: .gitignore
[^main-yml]: Build and Test Charts workflow
