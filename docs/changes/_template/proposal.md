---
type: Change
title: "Proposal: TODO name of the change"
description: "Why this change is needed and what it changes."
tags: [change]
status: draft
generated: { by: "your-tool/version", at: "2000-01-01T00:00:00Z" } # TODO replace both values
sources:
  - id: request
    resource: "TODO link to the issue, PR or request that started this change"
    title: "TODO title of that link"
---

# Why

TODO The problem, in one to three sentences, with evidence.[^request]

# What changes

| | |
|---|---|
| Charts | TODO chart names |
| Values keys added, renamed or removed | TODO keys, or none |
| Specs or decisions touched | TODO links, or none |

# Release effect

Rules: [version rules](../../spec/chart-release.md#version-rules) and [merge order](../../architecture/cross-repo-delivery.md#order).

| | |
|---|---|
| PR title (squash subject) | `TODO type: subject` |
| [Breaking change](../../spec/chart-release.md#breaking-changes) | TODO no, or yes: what stops working, and what the operator must do |
| Stacks that use the charts | TODO NMAA, ELK, TACGUI, RADIUS, NETFORGE, another stack, or none |
| Sibling PRs, in merge order | TODO links, or none |

# Out of scope

TODO What this change does not do.

[^request]: TODO title of that link
