---
paths:
  - "kubernetes/*/templates/**"
  - "kubernetes/*/values*.yaml"
---
Read the matching doc before you edit:

- An image block or a values key: `docs/spec/chart-values.md`. To retire a key, fail the render and name the new key.
- A workload that uses MariaDB: `docs/spec/database-startup.md`.
- A shared volume, a PV or a PVC: `docs/architecture/shared-storage.md`.
