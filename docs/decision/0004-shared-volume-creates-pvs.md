---
type: Decision
title: "shared-volume creates the persistent volumes"
description: "The shared-volume chart creates PVs from the stack list, and host-path-pv gets no new templates."
tags: [storage, shared-volume]
status: draft
generated: { by: "claude-code/opus", at: "2026-12-29T08:00:00Z" }
sources:
  - id: pr-64
    resource: https://github.com/svtechnmaa/charts/pull/64
    title: "PR 64: PVs in shared-volume for hostPath and SeaweedFS"
  - id: sv-hp
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/shared-volume/templates/hostpath-pv.yaml
    title: "shared-volume hostPath PV template"
  - id: hp-tpl
    resource: https://github.com/svtechnmaa/charts/tree/main/kubernetes/host-path-pv/templates
    title: "host-path-pv templates"
  - id: pv-md
    resource: https://github.com/svtechnmaa/charts/blob/main/docs/pv.md
    title: "Older guide: add a persistent volume"
---

# shared-volume creates the persistent volumes

**Status:** Proposed

New shared volumes are declared once, in the stack. The `shared-volume` chart creates the PV, and `host-path-pv` gets no new templates.

## Context

`host-path-pv` needs one template per volume.[^hp-tpl] The guide in `docs/pv.md` still describes that step.[^pv-md] PR 64 added generic PV templates for hostPath and SeaweedFS to `shared-volume`.[^pr-64]

Not known: no PR says that `host-path-pv` is retired. The owner must confirm it, and decide whether to delete the chart.

## Decision

New shared volumes are declared only in `global.sharedPersistenceVolume`. `shared-volume` creates the hostPath PV when the entry has a `folderName`, its class is not `seaweedfs-storage`, and `global.hostPathPV.enabled` is true.[^sv-hp] Do not add templates to `host-path-pv`.

The steps are in [add a volume](../architecture/shared-storage.md#add-a-volume).

## Consequences

- A new volume needs no change in a PV chart.
- `host-path-pv` becomes legacy. It stays published for old installs.

[^pr-64]: PR 64: PVs in shared-volume for hostPath and SeaweedFS
[^sv-hp]: shared-volume hostPath PV template
[^hp-tpl]: host-path-pv templates
[^pv-md]: Older guide: add a persistent volume
