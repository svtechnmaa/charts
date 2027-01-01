---
type: Change
title: "Tasks: TODO name of the change"
description: "Steps, checks and closing list."
tags: [change]
status: draft
generated: { by: "your-tool/version", at: "2000-01-01T00:00:00Z" } # TODO replace both values
sources:
  - id: request
    resource: "TODO link to the issue, PR or request that started this change"
    title: "TODO title of that link"
---

# Steps

- [ ] TODO step, with the file or chart that it changes

# Verify

Commands, values and pass criteria: the "Verify" section of `AGENTS.md`.

- [ ] Lint passes, or fails as in [known offline results](../../architecture/cross-repo-delivery.md#known-offline-results)
- [ ] Render compared with `main`: only the intended lines differ
- [ ] Images follow `global.imageRegistry`
- [ ] Trivy shows no finding that `main` does not have
- [ ] Stack test passed in the PR, or the PR says that no tested stack uses the chart

# Close

Do this before the merge, in the last PR of the change.

- [ ] Lasting facts moved to `spec/`, `architecture/` or `decision/`
- [ ] Line added to `docs/log.md`, with the PR number
- [ ] This folder and its entry in `docs/changes/index.md` deleted
- [ ] Validator passes ([command](../../index.md#edit-these-docs))
