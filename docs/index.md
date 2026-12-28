---
okf_version: "0.3"
title: SVTECH Helm charts
description: Specs, architecture and decisions for the svtechnmaa/charts Helm repository. Use it before changing a chart, its values, a release or a cross-repo contract.
---

# Knowledge

* [Specs](spec/index.md) - Read before you change a chart, its values, a secret or a release. The rules to follow.
* [Architecture](architecture/index.md) - Read to learn how CI, shared storage and the common chart work today, and in which order to merge across repos.
* [Decisions](decision/index.md) - Read before you change a basic choice, or to learn why it was made.

# Work in progress

* [Changes](changes/index.md) - Read when you start, continue or close a larger change. Briefs, not knowledge.

# History

* [Log](log.md) - Read to see what changed in these docs.

# Out of date

* [Older guide: add a persistent volume](pv.md) - Deprecated. Read [shared storage](architecture/shared-storage.md) instead.

# Terms

| Term | Meaning |
|---|---|
| Stack | An umbrella chart in `stacked_charts` that installs several charts from here |
| Installer | The repo `SVTECH-installation-automation`, which installs the stacks |
| Sibling repos | `stacked_charts` and the installer |
| Owner | The person who maintains this repo. Only the owner accepts a decision or a Proposed rule |
| Release bot | The automation account `svtechnmaa`. CI in this repo, in `stacked_charts` and in application repos uses it to push `no-ci:` commits with chart releases and image tags |

# Edit these docs

## Any Markdown file, a chart README included

- **Never write a brace-percent tag or a double-brace expression.** Pages runs the Liquid template language on Markdown. The tag fails the Pages build, which also blocks new chart versions. The expression disappears from the page, so name the helper instead.
- This repo is public. Leave out customer names, real addresses, real usernames, passwords, tokens and detail of private repos.

A chart README needs nothing more from this section: no frontmatter, no index, no log line, no validator. But an edit to it releases the chart, so follow the rules for a chart change in `AGENTS.md`.

## Files in this directory

This directory is a bundle in the Open Knowledge Format (OKF) v0.3. Each file, called a concept, covers one topic.

1. Write with the skill `.agents/skills/okf-generate` and read with `okf-consume`. Every concept has `type`, `title`, `description`, `tags`, `status`, `generated` and `sources`.
2. Put each fact in one file, and link to it from the others. Keep headings stable, because other files link to them.
3. Update `generated.at` when the meaning changes. Never add a `verified: human:` entry for someone else.
4. Add a line to the [log](log.md), and keep the `index.md` of the directory up to date.
5. Run the validator from the root of the repo. It must report 0 errors and 0 warnings:

```bash
uv run --with pyyaml python .agents/skills/okf-generate/scripts/validate.py docs --strict
```
