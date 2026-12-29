# Changes

One folder `<YYYY-MM-DD-slug>/` holds one change in progress, normally one PR. A small fix needs only the PR description, no folder.

No change is in progress.

# Template

* [Proposal](_template/proposal.md) - Why, and what changes.
* [Design](_template/design.md) - How. Optional.
* [Tasks](_template/tasks.md) - Steps, checks and closing.

# Lifecycle

1. Copy `_template/` to `<YYYY-MM-DD-slug>/`. Replace every `TODO`. In `generated`, put your tool and the current UTC time.
2. List the folder under "Changes" above, in place of "No change is in progress." Commit the folder, so that the PR keeps a record of it.
3. Work from the files. They are briefs: a spec or an Accepted decision wins over them.
4. Before the merge, in the same PR, do the "Close" list in `tasks.md` (for several PRs, see [special cases](#special-cases)). It moves lasting facts into the docs and deletes the folder.

This repo is public. Do not put customer names, real addresses, passwords, tokens or private-repo detail in a change folder.

# Special cases

| Case | Do this |
|---|---|
| Several PRs in this repo | The first PR adds the folder. The last PR does the "Close" list and deletes it |
| Several repos | Each repo has its own folder for its own part, and closes it with its own last PR. The proposal lists the sibling PRs in merge order |
| Abandoned, folder only in an open PR | Close the PR |
| Abandoned, folder already on `main` | Delete the folder in a small PR, and write the reason in the [log](../log.md) |
| You need a closed change again | Open its PR. A folder that one PR adds and deletes never reaches `main`, because the merge is a squash. So name the PR in the log line |

# Tools

Use one planning tool per change. Its output is a brief and never outranks `docs/spec` or `docs/decision`.

| Tool | Where it writes |
|---|---|
| Superpowers | Tell it to write into `docs/changes/<YYYY-MM-DD-slug>/`, with `type: Change` frontmatter in each file |
| Spec Kit | `specs/`, outside `docs/` |
| OpenSpec | `openspec/changes/`, outside `docs/` |
| GSD | `.planning/`, outside `docs/` |
