---
type: Decision
title: "CI owns chart versions"
description: "Only release automation changes chart versions, packages, the Helm index and stack pins."
tags: [release, ci]
status: draft
generated: { by: "claude-code/opus", at: "2026-12-24T04:30:32Z" }
sources:
  - id: pr-76
    resource: https://github.com/svtechnmaa/charts/pull/76
    title: "PR 76: add the GitHub Actions workflow"
  - id: main-yml
    resource: https://github.com/svtechnmaa/charts/blob/main/.github/workflows/main.yml
    title: "Build and Test Charts workflow"
---

# CI owns chart versions

**Status:** Proposed

Release automation sets every chart version. People and agents do not.

## Context

A chart version appears in four places: `Chart.yaml`, the package, `index.yaml` and the pin in each stack. Each stack pins an exact version. PR 76 introduced the workflow that writes them.[^pr-76]

Not known: the reason was not written down. This record is recovered from the workflow, and the owner must confirm it.

## Decision

The job `release_helm_charts` computes the version from the squash commit and writes all four places in one run.[^main-yml] People and agents do not edit `version:`, `artifacthub/` or a stack pin of an existing chart.

The rules are in [chart versions and releases](../spec/chart-release.md).

## Consequences

- The commit subject is release input, so reviewers check it.
- A breaking chart version reaches every stack without a separate review there.
- Commits that skip CI leave source and package out of step.

[^pr-76]: PR 76: add the GitHub Actions workflow
[^main-yml]: Build and Test Charts workflow
