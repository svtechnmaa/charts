---
type: Architecture
title: "Shared storage"
description: "How stacks declare shared volumes and which chart creates the PVs and PVCs."
tags: [storage, pv, shared-volume, syncthing]
status: draft
generated: { by: "claude-code/opus", at: "2026-12-29T08:00:00Z" }
sources:
  - id: sv-pvc
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/shared-volume/templates/pvc.yaml
    title: "shared-volume PVC template"
  - id: sv-hp
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/shared-volume/templates/hostpath-pv.yaml
    title: "shared-volume hostPath PV template"
  - id: sv-sw
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/shared-volume/templates/seaweedfs-pv.yaml
    title: "shared-volume SeaweedFS PV template"
  - id: sv-val
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/shared-volume/values.yaml
    title: "shared-volume default values"
  - id: sync-val
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/syncthing/values.yaml
    title: "syncthing default values"
  - id: pr-64
    resource: https://github.com/svtechnmaa/charts/pull/64
    title: "PR 64: PVs in shared-volume for hostPath and SeaweedFS"
  - id: hp-tpl
    resource: https://github.com/svtechnmaa/charts/tree/main/kubernetes/host-path-pv/templates
    title: "host-path-pv templates"
  - id: pv-md
    resource: https://github.com/svtechnmaa/charts/blob/main/docs/pv.md
    title: "Older guide: add a persistent volume"
---

A stack declares its shared volumes once, in the list `global.sharedPersistenceVolume`. The `shared-volume` chart turns each entry into a PVC and, when needed, a PV. Every other chart loops over the same list and mounts the entries whose `shareFor` contains its name.

Do not add a template to the older chart `host-path-pv`. `shared-volume` creates the PV.

# Add a volume

The stack must include the chart `shared-volume` and set `global.sharedVolume.enabled: true`. Otherwise no claim is created and the consumers mount nothing.

1. Add an [entry](#entry-fields) to `global.sharedPersistenceVolume` in the stack. For hostPath, set `folderName`.
2. If several nodes share a hostPath folder, add the folder to the `LIST_FOLDER` value of `syncthing` in the stack. hostPath data exists on one node only, and `syncthing` copies the listed folders between nodes.[^sync-val] End `global.basePath` with a slash, as the stacks do: `syncthing` joins it to the namespace without one, so it would copy another folder.
3. In the consumer chart, loop over the list for both `volumeMounts` and `volumes`. Copy the two blocks from an existing chart such as `topology-app`.
4. Optional: add the entry to the default list in `kubernetes/shared-volume/values.yaml`.[^sv-val] Only a stack that sets no list of its own uses it, because Helm replaces a list as a whole.

# Entry fields

| Field | Use |
|---|---|
| `volumeName`, `pvcName`, `path` | Volume name, claim name, and mount path in the consumer |
| `storageSize`, `accessModes` | Copied to the PV and the PVC. `accessModes` is one string, not a list |
| `shareFor` | List of consumer names. Usually the chart name, but some workloads use their own, such as `icinga2-satellite` |
| `storageClass` | `seaweedfs-storage` selects SeaweedFS. Any other value selects hostPath or a cluster class |
| `folderName` | hostPath only: the directory under `<basePath>/<namespace>/`. `basePath` is `global.basePath` |

# Which PV is created

| Condition | Result |
|---|---|
| `storageClass` is `seaweedfs-storage` | CSI PV `<namespace>-<pvcName>-pv`, bound by name[^sv-sw] |
| other class, `global.hostPathPV.enabled` is true, `folderName` set | hostPath PV with class `<namespace>-<storageClass>`[^sv-hp] |
| other class, `global.hostPathPV.enabled` is true, no `folderName` | **No PV.** The claim asks for class `<namespace>-<storageClass>` and stays Pending, unless `host-path-pv` has a template for it |
| other class, `global.hostPathPV.enabled` is false | No PV. The claim uses `storageClass` as written[^sv-pvc] |

An uninstall leaves PVs and PVCs in place: both carry `helm.sh/resource-policy: keep`, and PVs use `Retain`.

# The older way

The guide `docs/pv.md` asks for a template in the `host-path-pv` chart,[^pv-md] which has one hand-written template per volume.[^hp-tpl] PR 64 added generic PVs to `shared-volume`,[^pr-64] and no stack depends on `host-path-pv` today. See [decision 0004](../decision/0004-shared-volume-creates-pvs.md).

[^sv-pvc]: shared-volume PVC template
[^sv-hp]: shared-volume hostPath PV template
[^sv-sw]: shared-volume SeaweedFS PV template
[^sv-val]: shared-volume default values
[^sync-val]: syncthing default values
[^pr-64]: PR 64: PVs in shared-volume for hostPath and SeaweedFS
[^hp-tpl]: host-path-pv templates
[^pv-md]: Older guide: add a persistent volume
