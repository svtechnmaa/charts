# charts agent notes

Public Helm charts for SVTECH. The source of each chart is `kubernetes/<chart>/`. After a merge, CI packages the changed charts into `artifacthub/`, and GitHub Pages serves that directory as the Helm repository `https://svtechnmaa.github.io/charts/artifacthub/`.

A **stack** is an umbrella chart in the repo `stacked_charts` that installs several of these charts together. The **installer**, `SVTECH-installation-automation`, installs the stacks. Other terms, such as owner and release bot: [terms](docs/index.md#terms).

## Safety

- This repo and its Pages site are **public**. Never write a customer name, a real IP or hostname, a real username, a password, a token, or internal detail of a private repo in code, docs, commits or PR text.
- Ask which kubeconfig and namespace to use before you touch a cluster. Do not use the current context. Do not delete resources without confirmation.
- CI creates test VMs when a PR for a chart of a [tested stack](docs/architecture/cross-repo-delivery.md#what-ci-tests) is opened, gets a push or is merged (`main.yml` also runs on a push to `main`, and a merge releases the chart into every stack that uses it), and in every [manual run](docs/architecture/cross-repo-delivery.md#test-with-sibling-branches). A request to open, push to or merge that PR covers its CI VMs: tell the user that VMs will be created. Without such a request, ask first. A manual `gh workflow run` still needs its own yes. Push once, when the work is ready.

## Which source wins

When sources disagree, the higher one wins:

1. Accepted decisions in `docs/decision/` (`status: stable` and `**Status:** Accepted`). A Proposed decision is not binding.
2. Specs in `docs/spec/`. They bind even while their status is `draft`.
3. Architecture docs in `docs/architecture/`.
4. Task briefs: `docs/changes/`, issues, PR text, tool plans.

Code and CI show current behaviour, not intent. **If a request or the code does not match a source in 1 to 3, stop, name the file and section, and ask.** Do not pick one silently. You need not stop for a fault that the docs already list. Text marked Proposed is advice until the owner accepts it. Only the owner accepts a decision.

## Before you edit

Read the doc for your task first. For anything else, start at [`docs/index.md`](docs/index.md).

| You are about to change | Read |
|---|---|
| A password, token, Secret or login | [Secrets](docs/spec/secrets.md). Its Rules and its Accepted and Rejected rows bind you |
| An image block, or a key in `values.yaml` | [Chart values](docs/spec/chart-values.md) |
| A key that you rename or remove | [Rename or remove a key](docs/spec/chart-values.md#rename-or-remove-a-key) |
| A workload that uses MariaDB | [Database startup](docs/spec/database-startup.md) |
| A shared volume, a PV or a PVC | [Shared storage](docs/architecture/shared-storage.md) |
| `kubernetes/common/`, `charts/*.tgz`, or `dependencies:` in `Chart.yaml` | [Common chart](docs/architecture/common-chart.md) |
| A new or retired chart, or anything that also needs a sibling repo | [Order](docs/architecture/cross-repo-delivery.md#order) and [Interfaces](docs/architecture/cross-repo-delivery.md#interfaces) |
| A workflow, a [breaking change](docs/spec/chart-release.md#breaking-changes), or a [release that did not happen](docs/spec/chart-release.md#when-a-release-does-not-happen) | [Chart releases](docs/spec/chart-release.md) |
| A file in `docs/`, or a chart README | [Edit these docs](docs/index.md#edit-these-docs) |
| Work too large for a PR description | [Changes](docs/changes/index.md) |

## Layout

```
charts/
├── kubernetes/
│   ├── <chart>/              chart source; the directory name must equal `name` in Chart.yaml
│   │   ├── Chart.yaml        CI writes `version:`
│   │   ├── values.yaml       defaults; the release bot writes image tags
│   │   ├── templates/        manifests and _helpers.tpl
│   │   └── charts/*.tgz      vendored dependencies, committed on purpose
│   ├── common/               shared template helpers, used by almost every chart
│   └── shared-volume/        creates the PVs and PVCs that charts share
├── artifacthub/              released packages and index.yaml, written only by CI
├── docs/                     knowledge bundle (OKF v0.3), also published by Pages; start at docs/index.md
│   ├── architecture/         CI and cross-repo delivery, common chart, shared storage
│   ├── spec/                 binding rules, also while draft
│   ├── decision/             decision records
│   └── changes/              one folder per larger change
├── .github/workflows/        main.yml (test, release), deploy-page.yml, semantic_release.yaml
├── .githooks/                betterleaks secret scan and commit trailer
├── .trivyignore              one global exception (NET_RAW); its header lists the charts that may use it
├── .agents/skills/           okf-generate, okf-consume (vendored; do not edit)
└── .claude/rules/            reminders for Claude Code, loaded by path
```

## Rules for every chart change

- Never edit `version:` in `Chart.yaml`, or anything in `artifacthub/`. CI writes both. Only a new chart sets a first version, `0.1.0`.
- A merge that touches any file in `kubernetes/<chart>/`, a README included, releases that chart and pins the new version in every stack that uses it. Keep unrelated edits out.
- Merge one chart PR at a time. Wait for its `no-ci: Release charts` commit before you merge the next, or a release can be [lost](docs/spec/chart-release.md#when-a-release-does-not-happen).
- Do not edit an image `tag:` that the release bot maintains. The `no-ci:` commits in `git log -- kubernetes/<chart>/values.yaml` show which ones.
- Do not run `helm dependency update` as a side effect. It replaces the vendored `common` with a newer version. For a new chart it is [the right command](docs/architecture/common-chart.md#vendor-common-in-a-new-chart).

## Verify

CI runs no `helm lint` and no `helm template`, and it releases a chart that no tested stack uses without any test. So run this for each changed chart, and put the result in the PR:

```bash
git fetch origin && git worktree add /tmp/charts-main origin/main
helm lint kubernetes/<chart> -f <values>
helm template test /tmp/charts-main/kubernetes/<chart> -f <values> > /tmp/old.yaml
helm template test kubernetes/<chart> -f <values> > /tmp/new.yaml; diff /tmp/old.yaml /tmp/new.yaml
helm template test kubernetes/<chart> -f <values> --set global.imageRegistry=registry.example | grep 'image:'
trivy fs --scanners secret,misconfig,vuln --severity CRITICAL,HIGH --ignore-unfixed kubernetes/<chart>
git worktree remove /tmp/charts-main   # last, after the trivy comparison
```

- **Values:** most charts render without `-f`. For the others, use the [listed inputs](docs/architecture/cross-repo-delivery.md#known-offline-results), or a file outside the repo with dummy values. Never use real values. Also render with each key that you changed.
- **Lint** passes, or fails as listed there.
- **Diff** shows only the lines that you meant to change, plus random passwords in some charts. A new chart has no old copy: read the whole render.
- **Images** all start with `registry.example/svtechnmaa/`. Ignore comments and the [known exceptions](docs/decision/0003-images-from-ghcr-svtechnmaa.md#consequences).
- **Trivy** shows no finding that `/tmp/charts-main/kubernetes/<chart>` does not have. Read the report: the exit code is 0 even with findings.
- If you could not test on a cluster, write that in the PR.

## Commits and pull requests

- Enable the hooks once per clone: `git config core.hooksPath .githooks`. They scan for secrets and add the trailer `betterleaks-Scan: passed`, which PR checks require on every commit, merge commits included. Never use `--no-verify` or type the trailer by hand.
- Sign every commit. Start the branch name with one of `fix/ feat/ feature/ hotfix/ break/ release/ develop/ customer/ sync/`. GitHub rejects others, such as `docs/` and `chore/`.
- The release bot pushes to `main` often, so rebase before you open a PR.
- `main` takes squash merges only. The squash subject is the PR title, or the commit subject if the PR has one commit: make the two equal. Write a lowercase Conventional Commit type and a colon.
- That subject sets the new version of every chart in the PR: `feat:` is minor, any other type is patch. A `!` in the type, or the words "breaking change" anywhere in a commit message, make it major. See [breaking changes](docs/spec/chart-release.md#breaking-changes).
- Never write `no-ci`, `[skip ci]` or another [skip word](docs/spec/chart-release.md#skip-words) in a commit message, a PR title or a squash message. The merge can then skip its tests and its release.
- Do not hand-write a changelog, a tag or a `no-ci: Release charts` commit.
