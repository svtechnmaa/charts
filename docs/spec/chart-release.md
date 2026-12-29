---
type: Spec
title: "Chart versions and releases"
description: "How a merge to main sets chart versions, publishes packages and pins them in the stacks."
tags: [release, ci, versioning]
status: draft
generated: { by: "claude-code/opus", at: "2026-12-29T08:00:00Z" }
sources:
  - id: main-yml
    resource: https://github.com/svtechnmaa/charts/blob/main/.github/workflows/main.yml
    title: "Build and Test Charts workflow"
  - id: c-chart-minor
    resource: https://github.com/svtechnmaa/charts/commit/0aec8f1
    title: "Release commit: aegis 0.1.0 to 0.2.0 after a Feat: subject"
  - id: c-patch
    resource: https://github.com/svtechnmaa/charts/commit/459af55
    title: "Release commit: elasticsearch and logstash patch after a subject without a colon"
  - id: c-image
    resource: https://github.com/svtechnmaa/charts/commit/1d733bd
    title: "Release commit: image tag and chart version written by a bot"
  - id: semrel-yml
    resource: https://github.com/svtechnmaa/charts/blob/main/.github/workflows/semantic_release.yaml
    title: "Scheduled Semantic Release workflow"
  - id: releaserc
    resource: https://github.com/svtechnmaa/charts/blob/main/.releaserc
    title: "semantic-release configuration"
  - id: rel-113
    resource: https://github.com/svtechnmaa/charts/releases/tag/v1.13.0
    title: "GitHub release v1.13.0"
  - id: semrel-rules
    resource: https://github.com/semantic-release/commit-analyzer/blob/master/lib/default-release-rules.js
    title: "semantic-release default release rules"
  - id: pr-163
    resource: https://github.com/svtechnmaa/charts/pull/163
    title: "PR 163: merged with skip ci in the squash message"
  - id: run-cancel
    resource: https://github.com/svtechnmaa/charts/actions/runs/36410422729
    title: "Waiting run on main, cancelled when a release commit arrived"
  - id: run-aegis
    resource: https://github.com/svtechnmaa/charts/actions/runs/50242954794
    title: "Red run that did release aegis 0.2.0"
  - id: pages-yml
    resource: https://github.com/svtechnmaa/charts/blob/main/.github/workflows/deploy-page.yml
    title: "Pages deploy workflow"
---

A merge to `main` releases every chart that it touches: CI sets the version, publishes the package and pins it in the stacks. This file covers the versions, the steps, and what to do when a release does not happen.

Two independent version systems run in this repo. Do not mix them up.

| | Chart version | Repo version |
|---|---|---|
| What | `version:` in `kubernetes/<chart>/Chart.yaml` | GitHub release and tag, such as `v1.13.0` |
| Written by | job `release_helm_charts` in `main.yml`[^main-yml] | semantic-release[^releaserc] |
| When | each merge to `main` that touches a chart | Mondays 00:00 UTC[^semrel-yml] |
| Used by | the stacks, which pin exact versions | people who read release notes |

# Rules

1. Any changed file under `kubernetes/<chart>/` counts as a chart change, a README included.[^main-yml]
2. Nobody edits `version:` of a released chart, `artifacthub/` or an existing stack pin by hand. A new chart is the exception: set 0.1.0 in its PR, and later write its first pin into the stack by hand. Pin the first published version, which is the bumped one, usually 0.2.0.
3. Merge one chart PR at a time. Wait for the release commit of the first before you merge the next ([why](#when-a-release-does-not-happen)).
4. Never write a [skip word](#skip-words) in a commit message, a PR title or a squash message.
5. Mark a [breaking change](#breaking-changes) in the PR title, and prepare its consumers before the merge.

# Version rules

The squash commit decides both versions. All charts in the commit get the same kind of bump.

| Squash subject | Each touched chart | Repo release |
|---|---|---|
| `feat:` | minor | minor |
| `fix:`, `perf:` | patch | patch |
| any other type, such as `docs:` or `chore:` | patch | none |
| `type!:` without the footer | major | none |
| `type!:` with a `BREAKING CHANGE: <text>` footer | major | major |

- The squash subject is the PR title, or the commit subject if the PR has one commit. For a PR with one commit, make the commit subject equal to the PR title.
- The words "breaking change" anywhere in the commit message, in any case, also make the chart version major. Do not write them casually.
- The chart version ignores the case of the type: `Feat: Upload Aegis helm chart` moved `aegis` from 0.1.0 to 0.2.0.[^c-chart-minor] A subject without a colon is a patch: `feat multivendor-syslog` gave `elasticsearch` and `logstash` a patch release.[^c-patch]
- The repo release needs a lowercase type and a colon. The notes of v1.13.0 omit that `Feat:` commit.[^rel-113]
- A revert makes a repo release only when the message has the line `This reverts commit <sha>`.[^semrel-rules]

# Breaking changes

**Proposed:** the owner has not confirmed this list. Use it until then. No release commit on `main` has made a major version so far, so there is no earlier practice to copy.

A change is breaking when an existing install, stack or installer must change something, or behaves differently, after the upgrade.

| Breaking | Not breaking |
|---|---|
| A values key is removed or renamed, so that the old key fails or has no effect | A new key whose default keeps the output unchanged |
| A value becomes required | The chart accepts an old and a new key side by side |
| A default changes what an existing install does or stores | A new image tag from the release bot |
| A Service, Secret, ConfigMap or PVC gets another name, or a key inside it does | A template fix that keeps names, keys and defaults |
| `helm upgrade` fails, for example because a workload selector changed | |

Use `type!:` together with a `BREAKING CHANGE: <text>` footer, so that both versions become major. In the text, say what the operator must do. The major number protects nobody: CI pins it in every stack at once, in the same way as a patch. So follow the [merge order](../architecture/cross-repo-delivery.md#order).

# Skip words

| Word | Where it works | Effect |
|---|---|---|
| `[skip ci]`, `[ci skip]`, `[no ci]`, `[skip actions]`, `[actions skip]` | anywhere in the message of the pushed commit | GitHub starts no workflow: no test, no release, no Pages deploy |
| `no-ci` | in the subject or the first body line. CI reads the last commit of the PR, and after the merge the squash commit | Tests and release are skipped, and the run is green[^main-yml] |

The PR title and all commit messages of the PR go into the squash message, so check all three before the merge. Only the release bot uses `no-ci`.

# What happens after a merge

1. `main.yml` runs the stack tests for the changed charts ([what CI tests](../architecture/cross-repo-delivery.md)). A failed test stops the release.
2. The job `release_helm_charts` sets the new version, packages each changed chart into `artifacthub/` and rebuilds `index.yaml`.[^main-yml]
3. It pushes the commit `no-ci: Release charts ...` to `main`, then writes the new version into every stack on `master` of `stacked_charts`.
4. That commit starts the Pages deploy.[^pages-yml] The version is installable only after the deploy.

The release bot also pushes image tags to `main`. It writes the new tag into `kubernetes/<chart>/values.yaml` and releases the chart in the same commit. The subject is `no-ci: Release charts ...` for an image built in `stacked_charts`, and `no-ci: Update <image> image version ...` for an image that an application repo builds.[^c-image]

# When a release does not happen

A chart is released when a commit after your merge adds its package:

```bash
git fetch origin
git log --oneline --diff-filter=A <merge-commit>..origin/main -- 'artifacthub/<chart>-[0-9]*.tgz'
```

A line means released. No output means not released: wait for the run of your merge to finish, then use the table. Two other checks give false results:

- "The newest commit of the chart is a `no-ci:` commit". People have pushed such commits without a release.
- "`Chart.yaml` and `index.yaml` have the same version". A merge does not change `version:`, so they match even when the release is missing.

Report the cause to the user, and ask the owner before you re-run a workflow or merge another change.

| Cause | What you see | Do this |
|---|---|---|
| A GitHub [skip word](#skip-words) in the squash message | No workflow run for the merge commit. PR 163 was merged this way.[^pr-163] | Merge another change to the same charts |
| `no-ci` in the squash subject or the first line of its body | A green run with its release skipped | Merge another change to the same charts |
| A newer push to `main` arrived while the run was waiting | A cancelled run. All pushes to `main` share one concurrency group, which keeps one waiting run. The release commit of an earlier merge counts as a push.[^run-cancel] | Re-run it |
| A stack test or another early job failed | A red run, `release_helm_charts` skipped | Fix the cause, then re-run it or merge the fix |
| The release job failed before its push | A red `release_helm_charts`, and no output from the command above | Read its log, then re-run it |
| **Released**, but the Pages deploy failed | The command prints a line, but the new version is not in the online `index.yaml` | Re-run the Pages workflow |
| **Released**, but your local Helm index is old | `helm` does not find a version that the online `index.yaml` has | `helm repo update` |

- Never re-run the workflow when the command prints a line. It would release the chart again with a higher version.
- The next merge does not pick up a missed chart, because each run compares only with its own parent commit.
- A new chart that no stack pins yet gives a red run, although it is released. The job publishes the chart, then fails because it has nothing to commit in `stacked_charts`.[^run-aegis] If a stack does use the chart, a red run with a release can mean that its pin is still old: check the pin and tell the owner.

[^main-yml]: Build and Test Charts workflow
[^c-chart-minor]: Release commit: aegis 0.1.0 to 0.2.0 after a Feat: subject
[^c-patch]: Release commit: elasticsearch and logstash patch after a subject without a colon
[^c-image]: Release commit: image tag and chart version written by a bot
[^semrel-yml]: Scheduled Semantic Release workflow
[^releaserc]: semantic-release configuration
[^rel-113]: GitHub release v1.13.0
[^semrel-rules]: semantic-release default release rules
[^pr-163]: PR 163: merged with skip ci in the squash message
[^run-cancel]: Waiting run on main, cancelled when a release commit arrived
[^run-aegis]: Red run that did release aegis 0.2.0
[^pages-yml]: Pages deploy workflow
