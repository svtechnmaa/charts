# Decisions

A decision is binding only with `status: stable` and `**Status:** Accepted`. All records below are Proposed.

* [CI owns chart versions](0001-ci-owns-chart-versions.md) - Read before you change how versions, packages or stack pins are written.
* [Commit vendored chart dependencies](0002-commit-vendored-dependencies.md) - Read before you change how dependencies are stored or packaged.
* [Images come from ghcr.io/svtechnmaa](0003-images-from-ghcr-svtechnmaa.md) - Read before you use an image from another registry.
* [shared-volume creates the persistent volumes](0004-shared-volume-creates-pvs.md) - Read before you change how PVs are created, or touch `host-path-pv`.

# Add or change a decision

1. Name the file `NNNN-slug.md` with the next number. Use the headings Context, Decision and Consequences, and `**Status:** Proposed`.
2. Only the owner accepts a decision.
3. Never edit the meaning of an Accepted decision. Write a new one that supersedes it.
