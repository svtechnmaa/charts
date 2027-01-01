---
type: Spec
title: "Database startup order"
description: "Workloads that use MariaDB or MaxScale wait for it, then fail loudly when seeding fails."
tags: [mariadb, maxscale, startup]
status: draft
generated: { by: "claude-code/opus", at: "2026-12-24T04:30:32Z" }
sources:
  - id: topo-dep
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/topology-app/templates/deployment.yaml
    title: "topology-app Deployment template"
  - id: pr-182
    resource: https://github.com/svtechnmaa/charts/pull/182
    title: "PR 182: wait for MariaDB before seeding topology-app"
  - id: mx-svc
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/maxscale/templates/service.yaml
    title: "maxscale Service template"
  - id: grafana-dep
    resource: https://github.com/svtechnmaa/charts/blob/main/kubernetes/grafana/templates/deployment.yaml
    title: "Grafana Deployment template"
---

A workload that uses MariaDB or MaxScale waits for the database, then stops with an error when its seed step fails.

Pods of a stack start in any order. A workload that seeds a database before MariaDB answers can end up Ready with empty tables. `topology-app` did this until PR 182.[^pr-182]

# Rules

1. Put an init container named `wait-for-mariadb` before the first container that uses the database. It loops on `nc -zvw5 <host> <port>` until the port answers.[^topo-dep]
2. Take host and port from the same value that the application uses, overrides included. Do not hardcode `mariadb` or `3306`: the charts also support an external database. Some older charts hardcode the port, for example Grafana.[^grafana-dep] Do not copy that.
3. The init, seed or migration step exits non-zero on failure, for example with `|| exit 1`, so that Kubernetes retries it.[^topo-dep] The wait alone is not enough: `nc` proves only that something accepts connections. In a stack with MaxScale, the Service named `mariadb` belongs to the `maxscale` chart,[^mx-svc] so the check reaches MaxScale and not a database node.
4. The step is safe to run again on a database that already has data.

Copy the init container from `topology-app`. These charts have one too: `freeradius`, `grafana`, `icinga2`, `maxscale`, `report-ui`, `rundeck` and `speedtest`.

The login for the database is a shared secret: see [case 4](secrets.md#choose-the-case).

[^topo-dep]: topology-app Deployment template
[^pr-182]: PR 182: wait for MariaDB before seeding topology-app
[^mx-svc]: maxscale Service template
[^grafana-dep]: Grafana Deployment template
