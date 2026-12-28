# Log

## 2026-12-28

* **Deprecation**: Marked the [older volume guide](pv.md) as out of date. [Shared storage](architecture/shared-storage.md) replaces it.

## 2026-12-25

* **Update**: Added [the three Secrets](spec/secrets.md#the-three-secrets), accepted by the owner, and one [worked example](spec/secrets.md#how-the-keys-map-to-the-three-secrets) from the values to the pod.
* **Update**: [Standard values keys](spec/secrets.md#standard-values-keys) now has a password form and a token form, and every example shows all four keys (owner, 2026-12-25). The offline check covers both forms.

## 2026-12-24

* **Update**: Added a [step-by-step key rename](spec/chart-values.md#rename-or-remove-a-key) and a list of [breaking changes](spec/chart-release.md#breaking-changes), both Proposed. Corrected the check for a missed release. Added [terms](index.md#terms), inputs for the offline checks, and the first `common` package of a new chart.
* **Update**: Reworked the specs, architecture concepts, decisions and change templates for easier reading, with one home for each fact. Moved the area rules from `AGENTS.md` into the docs that own them.
* **Update**: [Chart releases](spec/chart-release.md#when-a-release-does-not-happen) now explains why a merge can miss its release. [Cross-repo delivery](architecture/cross-repo-delivery.md#known-offline-results) lists the charts that fail offline on `main`. Both were checked at commit `e272085`.
* **Creation**: Added the spec [Secrets in charts](spec/secrets.md), with the owner's decisions of 2026-12-23 and 2026-12-24. Chart values and cross-repo delivery link to it.
* **Creation**: Added three specs, three architecture concepts and four Proposed decisions, recovered from code, CI and merged PRs at commit `29dec54`. All are `draft` until the owner reviews them.
