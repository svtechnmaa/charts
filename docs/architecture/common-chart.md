---
type: Architecture
title: "The common chart and vendored dependencies"
description: "How charts consume the shared helpers and why editing them changes nothing until a copy is refreshed."
tags: [common, helm, dependencies]
status: draft
generated: { by: "claude-code/opus", at: "2026-12-24T10:25:45Z" }
sources:
  - id: common
    resource: https://github.com/svtechnmaa/charts/tree/main/kubernetes/common
    title: "common chart source"
  - id: names-tpl
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/common/templates/_names.tpl
    title: "common name helpers"
  - id: gitignore
    resource: https://github.com/svtechnmaa/charts/blob/main/.gitignore
    title: ".gitignore"
  - id: main-yml
    resource: https://github.com/svtechnmaa/charts/blob/main/.github/workflows/main.yml
    title: "Build and Test Charts workflow"
  - id: helm-names
    resource: https://helm.sh/docs/chart_template_guide/named_templates/
    title: "Helm: named templates are global"
---

`kubernetes/common/` holds template helpers for names, labels, images, affinity, replicas, timezone, storage class and secrets.[^common] Each consumer ships its own packaged copy, so an edit in `common` changes no other chart until that copy is refreshed.

- **Vendored dependency**: a packaged chart (`.tgz`) committed in the `charts/` directory of the chart that uses it.
- Most charts declare `common` with the range `1.x.x` from this repo's own Helm repository. It started as the Bitnami common chart and has local additions.

# Rules

1. Commit `charts/*.tgz` with every dependency change. `Chart.lock` is ignored,[^gitignore] and the release job packages charts without resolving dependencies,[^main-yml] so the committed `.tgz` is the version that ships.
2. Do not run `helm dependency update` as a side effect of other work. It replaces a vendored `common-1.4.3.tgz` with 1.5.3. Run it only to [refresh `common`](#change-a-helper) or for a [new chart](#vendor-common-in-a-new-chart).
3. Check the vendored copy before you use a helper that the chart does not use yet: `tar xzOf kubernetes/<chart>/charts/common-*.tgz | grep 'define "<helper>"'`.

# Current state

- The source is 1.5.3. Eight charts vendor 1.5.3 and 55 vendor 1.4.3.
- The 1.4.3 copies are not all the same. 29 of them lack the helpers `common.names.namespace` and `common.names.dependency.fullname`.[^names-tpl]
- Two charts do not vendor it. `aegis` has its own helpers. `airflow` defines its own `common.images.image`.
- Moving a consumer from 1.4.3 to 1.5.3 changed no rendered output at commit `e272085`. This was tested with default values, for every consumer that renders without extra values.
- `daloradius` vendors `common` but does not declare it, so its lint fails.

# Vendor common in a new chart

1. Declare it in `Chart.yaml`:

   ```yaml
   dependencies:
     - name: common
       repository: https://svtechnmaa.github.io/charts/artifacthub/
       version: 1.x.x
   ```

2. Run `helm dependency update kubernetes/<chart>`. It downloads the newest published version into `kubernetes/<chart>/charts/`.
3. Commit the file `charts/common-<version>.tgz`. Git ignores the new `Chart.lock`.

# Change a helper

Helm shares named templates between all charts of an install, and the last one loaded wins.[^helm-names] In a stack, one chart can therefore run the helper from another chart's copy.

1. Keep the helper compatible. Do not rename it, drop a parameter or change the output for existing input.
2. Test it before the merge. `common` renders nothing on its own, and no tested stack lists it, so CI tests nothing. Run `helm lint kubernetes/common`, then compare some consumers that use the helper. Add `-f <values>` to both renders if the chart needs values:

   ```bash
   C=<consumer chart>; T=$(mktemp -d); cp -R kubernetes/$C $T/; rm $T/$C/charts/common-*.tgz
   helm package kubernetes/common -d $T/$C/charts
   helm template t kubernetes/$C > $T/old.yaml; helm template t $T/$C > $T/new.yaml; diff $T/old.yaml $T/new.yaml
   ```

3. Merge `kubernetes/common/` alone. It is [released like any chart](../spec/chart-release.md#what-happens-after-a-merge). Wait for the release.
4. Refresh the consumers in a separate PR with `helm dependency update kubernetes/<chart>`. Commit the new `.tgz` and the removal of the old one.
5. Review the full render diff of each consumer, not only the lines of your helper. The refresh brings everything that changed since the old copy, so a 1.4.3 consumer gets all of 1.5.3 too. It also releases each refreshed chart into every stack, so refresh only the charts that need it.

[^common]: common chart source
[^names-tpl]: common name helpers
[^gitignore]: .gitignore
[^main-yml]: Build and Test Charts workflow
[^helm-names]: Helm: named templates are global
