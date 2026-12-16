# Icinga2 Report Chart

## Tree level

```
+--- .helmignore : define list ignore expression
+--- Chart.yaml : Chart information and dependencies (you can use as {{ .Chart }} variable on template files )
+--- files
|   +--- auth
|   +--- configuration
|   |   +--- configuration.yml
|   |   +--- graphql_configuration.yml
|   |   +--- report_template
|   |   |   +--- mobifone-template.yml
|   +--- datasources.yml
|   +--- icinga2-report.conf
+--- README.md
+--- templates : define your template files in this folder
|   +--- configmap-auth.yaml
|   +--- configmap-configuration.yaml
|   +--- configmap-datasources.yaml
|   +--- configmap-icinga2-report-conf.yaml
|   +--- configmap-report-template.yaml
|   +--- deployment.yaml
|   +--- service.yaml
|   +--- _helpers.tpl : define your custom template variable here, and you can create new file .tpl
+--- values.yaml : define {{ .Values }} variable to use in template files
```


## Upgrade notes

### icinga2 > 1.8.24, icingaweb > 1.7.10: Redis / Icinga DB in the master pods

- `global.redis.*` and `global.icingadb.enabled` are no longer read by `icinga2` and `icingaweb`:
    - Every icinga2 master pod always runs its own `redis` and `icingadb` containers; icinga2 and
      icingadb always use `localhost:6379` (Icinga DB HA: one Redis + one icingadb per master).
    - icingaweb always uses `redis1` = Redis of master-0, `redis2` = Redis of master-1, through the
      per-pod DNS of `icinga2-headless` (`<release>-icinga2-master-N.icinga2-headless...`). That
      name assumes the icinga2 release of the same chart naming; set
      `modules.icingadb.redis.redis1Host` / `redis2Host` in the icingaweb values when the icinga2
      release has another name or a `fullnameOverride`. Two hosts with one master is intentional
      (icingadb-web only uses `redis2` when `redis1` is unreachable).
    - An environment that pointed icinga2 / icingaweb at an external Redis (`global.redis.host`),
      or disabled Icinga DB (`global.icingadb.enabled: false`), is switched to the in-pod Redis
      without warning on upgrade.
- `redis.persistence` (hostPath `/data/redis`) is removed: Redis keeps an AOF in an emptyDir, so
  its data survives a restart of the redis container but not a new pod (icinga2 dumps the config
  into Redis again at start).
- The icingaweb health-check CronJob (`cronjob.*` in icingaweb values) and its
  ServiceAccount / Role (`pods/exec`) are removed; per-container probes replace it.
- icingaweb writes its env into `redis.ini` only on the first install (the ini files live on a
  shared volume). On a running cluster, set `redis1` / `redis2` in `redis.ini` by hand.

### icinga2 > 1.8.24: config reload and satellite zones

Why: an Icinga2 node that is restarted from outside while it copies a config sync into
`/var/lib/icinga2/api/zones` keeps a half-copied zone. Icinga2 copies `.timestamp` before the
`.conf` files, so every later sync of that zone is skipped and the node misses hosts until its
`api/zones` is removed. Only the config master (Lease holder) restarts because of a config change;
the other nodes restart themselves after they received the sync.

- The `post-commit` hook of `/opt/zones.d/.git` (Rundeck, Ansible, icinga2-rebalance) no longer
  restarts the masters. It writes `/opt/zones.d/.reload-request` (`<epoch> <commit> <host>`); the
  config master waits until that commit reached its node (Syncthing), validates, restarts itself,
  verifies the running hosts and writes `/opt/zones.d/.reload-result`
  (`<commit> ok|validate-failed|validate-retrying|reload-retrying|reload-failed|sync-timeout <time> <pod> <detail>`).
  Tools that need the result read that file. See `master.election` in values.yaml.
    - `ok`: the config master reloaded and was verified (`program_start` changed, host count). The
      follower and the satellites are NOT checked (the detail says `verified on leader only`); they
      restart themselves after the config sync. Exception: `ok ... loaded on start as leader` is
      written when the config master starts icinga2 with a validated config, before its API is up;
      it is validated but not verified, and the detail says so (`not verified: icinga2 was
      starting`). A request for a commit older than HEAD is loaded as HEAD (the commit contains
      it) and its result names the HEAD commit. `ok ... already loaded, not restarted`: that
      commit, with exactly that content, is already running (a superseded request was answered
      as HEAD before the request of HEAD itself arrived); `reload-master` always restarts.
    - `validate-failed`: the config does not validate (detail: the first `critical/config` lines).
      The request stays pending and is validated again only when the content on disk changes; a
      new commit is a new request.
    - `validate-retrying`: interim (not final), `icinga2 daemon --validate` did not complete
      (timeout, cannot run, killed by a signal, or failed without a `critical/config` line such as
      a full disk): it says nothing about the config. The request is retried after a back-off, so
      a waiting tool must keep waiting, like with `reload-retrying`.
    - `reload-retrying n/3`: interim, written after each unverified reload attempt; the request is
      still retried, so a waiting tool must not treat it as final: it keeps waiting.
      `reload-failed` is final (after `RELOAD_MAX_FAILURES`, usually about 10-15 minutes:
      3 attempts, each = validate (up to 300 s, normally seconds) + restart call (up to 60 s) + verify
      (up to 180 s) + host count (up to 60 s), plus 2 waits of `RELOAD_MIN_INTERVAL` (120 s) between
      the attempts).
    - `sync-timeout`: the commit was not confirmed on the config master's node within
      `RELOAD_SYNC_TIMEOUT` (300 s); icinga2 keeps its running config (it never loads another
      revision in its place) and the request stays pending.
  Requested reloads, including retries of an unverified one, are at least `RELOAD_MIN_INTERVAL`
  (120 s) apart, so a second commit does not restart the follower / satellites while they still
  copy the previous sync; the retries of a promote whose restart was sent but not verified wait
  that long too (the first promote and a promote that sent no restart are not delayed). A request
  is only confirmed when the files of the commit itself are on its node unmodified, and files
  that the commit or an earlier unloaded one deleted are gone (also a file that an earlier commit
  added and a later one deleted). "Earlier" means every commit after the last one this config
  master loaded, taken from the commits and not from their net diff (a change that a later commit
  reverted is checked too); after a restart or failover the base is the commit of
  `.reload-result` when its status is `ok`. Without either (no result file, garbled, or the
  commit is not an ancestor) only the files of the requested commit are checked: an earlier,
  never loaded commit is then not looked at. A tracked file of such an earlier commit that
  differs from HEAD blocks while it still has a version that one of those commits replaced (it is
  in transit: Syncthing has not delivered it yet; the request waits, `sync-timeout` applies), and
  only warns when it matches none of them (edited locally: WARNING `tracked file of an earlier
  commit differs from HEAD, not blocking`, also added to the `ok` detail). A git error while
  checking is never treated as confirmed.
  Running the hook without a commit (by hand, or icinga2-rebalance with
  `REBALANCE_RELOAD_ON_MASTER_CHANGE=true`) no longer forces a restart when the commit and the
  content are unchanged since the last verified load (`ok ... already loaded, not restarted`);
  use `reload-master` to force one.
- `reload-master` (in the master pods) no longer restarts anything: it writes a `.reload-request`
  (`<epoch> <commit> <pod>-manual`) and waits up to 1800 s for a new `.reload-result` line (one that
  differs from the line before the request) that names the commit or a descendant (exit 0 `ok`,
  1 any other final result, 2 nothing final in time: it prints the last `reload-retrying` /
  `validate-retrying` line, or says that no result arrived and the request stays pending). `sync-timeout` also exits 1 although the request stays
  pending and is reloaded when the commit arrives later (check `.reload-result` again then).
  Config-change reloads of the config master go through election.py. `reload` and
  `reload-satellite` still restart icinga2 directly (manual tools, they print a WARNING; not for
  use right after a config change); the zone watcher restarts its satellite after its guard.
  Recover a broken follower with `kubectl delete pod`.
- A config master started without zones.d (`leader-no-content`: zones.d blocked by a Syncthing
  conflict copy of a `.conf` file or never stable for `STARTUP_MAX_WAIT`, or a config that does
  not validate when the pod starts) is not Ready until zones.d is promoted; the promote is retried
  with backoff, and changed zones.d content (a fixing commit) is tried at once; a request whose
  commit does not validate gets its `validate-failed` result there too. Only conflict copies Icinga2 would load (`*.sync-conflict-*.conf`, not hidden)
  block; other conflict copies (e.g. of `.reload-request`) are only logged as a WARNING, delete
  them.
- Every master start rewrites the hook (only when its content differs) and adds `.reload-request*`,
  `.reload-result*` and `*.sync-conflict-*` to `/opt/zones.d/.gitignore` (the request / result
  files and Syncthing conflict copies must not make `git status` dirty, else Rundeck commits
  them), so a running cluster gets the new hook with the rollout of the master StatefulSet.
  `.stignore` is not used for it: it is per node and not synced.
- The master readiness probe (`master.readinessProbe`, default on) applies to the masters only;
  the satellites have their own `satellite.readinessProbe` (default off, so a satellite that is
  not Ready stays in DNS as before). The master probe uses `curl -f`, a 401 is not Ready.
- The `icinga2` ClusterIP Service only has Ready masters as endpoints (a master in
  `leader-no-content` or starting is not). Consumers that need one specific master (Grafana
  Icinga-Redis, topology-app, an icingaweb command transport) should use the per-pod DNS
  `<release>-icinga2-master-0.icinga2-headless`; those consumer changes live in stacked_charts.
- Masters are scaled only through `master.replicaCount` (`helm upgrade`). `master_zones.conf` is
  shared in `/opt/zones.d` and identical on every pod by design; a master added with
  `kubectl scale` above `replicaCount` is in no zone, has no endpoint and crash-loops.
- `master.pdb.unhealthyPodEvictionPolicy` (default `AlwaysAllow`, rendered on Kubernetes >= 1.27):
  a master that is not Ready does not block a node drain.
- `master.election.readyTimeoutSeconds` is 720 s now and the master startupProbe threshold is
  derived from it. The startupProbe (rendered only with `master.redisProbe.enabled`, default on)
  allows about `readyTimeoutSeconds + 300` s: `failureThreshold = max(configured,
  floor((readyTimeoutSeconds + 300) / periodSeconds))`.
- The generated `reload`, `reload-satellite` scripts (masters and satellites) read
  `$ICINGA2_API_USER` / `$ICINGA2_API_PASSWORD` from the container env at run time; the
  credentials are no longer written into the files.
- Removed: the `auto-reload-satellite` CronJob and the `cronjob.*` values. It restarted every
  satellite from outside once a week.
- `master_zones.conf` always lists the Endpoint of every master ordinal `0..master.replicaCount-1`
  and is rewritten with the same content on every master start; the master preStop hook that
  removed the stopping pod's Endpoint and `master/<pod>.conf` host is removed. Deleting both
  masters at once no longer leaves a host whose endpoint is gone (master-0 failed to validate and
  `OrderedReady` never created master-1). A master that is down stays declared and its host shows
  DOWN. Host files of ordinals `>= replicaCount` are removed on the next master start. The first
  rollout to this version still runs the old preStop once per pod.
- icinga2-rebalance gets `REBALANCE_RELOAD_ON_MASTER_CHANGE=false`: it no longer requests a
  reload when a master pod comes or goes (an older version of the code ignores the env and still
  does).
- Do not restart a follower master or a satellite from outside (`restart-process`, `reload`,
  `reload-satellite`) right after a config change; it reloads by itself once the sync is copied.
- Satellites: a sidecar keeps the two satellites of a zone listed in each other's zone config
  (`satellite.zoneWatcher`). It adds a peer at once, removes a peer only when it is missing from
  DNS for `removeAfterSeconds`, and reloads icinga2 only when neither the satellite nor a master
  started less than `reloadQuietSeconds` ago. A master that does not answer counts as not quiet,
  but is ignored after `reloadMaxPostponeSeconds` (600 s, WARNING); a master or the local icinga2
  that started less than `reloadQuietSeconds` ago (or a local icinga2 that does not answer) always
  postpones. Zone
  members are left unchanged while the pod's own DNS name does not resolve (DNS outage). The API
  credentials are sent as an `Authorization` header; the certificate is not verified (the sidecar
  has no CA mounted, localhost does not match the certificate).
- `satellite.customLivenessProbe` / `satellite.customReadinessProbe` (new, default `{}`): the
  satellites no longer use `master.customLivenessProbe` / `master.customReadinessProbe`. Anyone
  who relied on that fallback for the satellites must now set `satellite.customLivenessProbe` /
  `satellite.customReadinessProbe`; the precedence is unchanged (the built-in probe when
  enabled, else the custom one).
- `satellite.headlessService.publishNotReadyAddresses` (default `false`): `true` keeps restarting
  or crashlooping satellites in the DNS of `icinga2-satellite-headless`, so neither the zone
  watcher nor icinga2-rebalance reacts to a satellite restart. Enable it only with a
  SVTECH-Junos-Automation version on the repo_automation volume (`/opt/SVTECH-Junos-Automation`)
  whose icinga2-rebalance health-checks the satellites (`rebalance.satelliteHealth`, env
  `REBALANCE_*`); an older icinga2-rebalance reads the satellites from DNS only and would keep the
  hosts of a zone whose satellites are all broken.
- Updating icinga2-rebalance: its code is not part of the rebalance image, the pod runs
  `/opt/SVTECH-Junos-Automation/module_utils/icinga2_rebalance.py` from the repo_automation volume
  (`automation-repo-volume`, mounted at `/opt/SVTECH-Junos-Automation`). The `preparation` chart
  (`init-repo` Job) copies the repo from its image into that volume only when the `completed`
  marker is missing. By default both orders (new chart first or new SVTECH-Junos-Automation
  first) are compatible; the order only matters for `publishNotReadyAddresses=true`. Rollout
  order:
    1. Bring the repo_automation volume to a version with SVTECH-Junos-Automation#97: either edit
       the files on the volume directly, or set the new image in the `preparation` chart, delete
       `/opt/SVTECH-Junos-Automation/completed` on the volume (e.g. with `kubectl exec` in the
       icinga2-rebalance pod) and `helm upgrade` the stack release that contains the preparation
       chart. The `init-repo` Job is removed 120 s after it finished
       (`ttlSecondsAfterFinished`), so the upgrade creates it again; if it still exists,
       `kubectl delete job init-repo -n <namespace>` first.
    2. Restart the pod: `kubectl rollout restart deployment/<release>-icinga2-rebalance` (the
       name is `<fullname>-rebalance`).
    3. Upgrade this chart.
    4. Compare the host counts of the follower and of each satellite with the leader (API
       `/v1/objects/hosts?attrs=name`).
    5. Only then set `satellite.headlessService.publishNotReadyAddresses=true`.

### Monitoring config reloads

- `/opt/zones.d/.reload-result` (`<commit> <status> <time> <pod> <detail>`) is the outcome of the
  last request; statuses: `ok`, `reload-retrying`, `reload-failed`, `validate-failed`,
  `validate-retrying`, `sync-timeout`. A request is pending while there is no result for it yet,
  or its result is `sync-timeout`, `validate-failed`, `validate-retrying` or `reload-retrying`;
  `ok` and `reload-failed` are final. A
  result belongs to the request if it names the requested commit (or a descendant) and was written
  after the request. A new `.reload-request` for the same commit (e.g. from `reload-master`) is
  pending again until a new result is written.
- Alert on these election.py log lines (container `icinga2` of the master pods): `Requested config
  not on this node after` (ERROR, sync-timeout), `Requested reload: config validation FAILED`
  (ERROR), `Requested reload NOT verified` and `Giving up on reload request` (ERROR), `Leader, but
  promote BLOCKED by Syncthing conflict files` (ERROR), `Config invalid at start` (ERROR),
  `Content still not ready after STARTUP_MAX_WAIT` (ERROR, the master starts as
  leader-no-content), `Leader reload NOT verified` (ERROR), `Follower reload NOT verified`
  (ERROR), `Config validation FAILED` (ERROR, promote), `Requested reload: validate did not
  complete` and `Config validation did not complete` (ERROR, transient: timeout, icinga2 could
  not run, or it failed without a `critical/config` line; retried after a back-off), `Cannot
  prepare symlink` (ERROR), `Reload request waits for zones.d content` (ERROR when a Syncthing
  conflict copy exists, otherwise INFO), `Follower got .authoritative markers again` (ERROR),
  the exceptions `Reconcile iteration failed`, `Failed to remove symlink during fencing`,
  `Fence check failed` and `Leader election loop crashed` (ERROR with a traceback), `tracked file of an earlier commit differs from HEAD, not
  blocking` (WARNING), `Lease lost: result` (WARNING, a result was not written because the node
  is no longer the config master) and `Syncthing conflict copy ignored` (WARNING).
- A master pod that stays not Ready with `leader without zones.d (leader-no-content)` in the
  readiness probe output is blocked on the content of `/opt/zones.d`.
- Planned as a follow-up, not part of this chart yet: Kubernetes Events per result / state change
  and a passive `config-reload` check with the age of the pending request.

### Rollback to icinga2 <= 1.8.24

The old chart writes the post-commit hook only when it creates the git repository, so after
`helm rollback` the new request-only hook stays in the shared `/opt/zones.d/.git` and the old
election.py never reads the requests: reloads after a commit would stop without any message.
Restore the old hook once (the repo is shared, one master is enough):

```
kubectl exec -i -n <namespace> <release>-icinga2-master-0 -c icinga2 -- bash -s <<'SH'
H=/opt/zones.d/.git/hooks/post-commit
{ echo '#!/bin/bash'
  printf 'RELEASE_NAME=%q NAMESPACE=%q ICINGA2_API_USER=%q ICINGA2_API_PASSWORD=%q\n' "$RELEASE_NAME" "$NAMESPACE" "$ICINGA2_API_USER" "$ICINGA2_API_PASSWORD"
  cat <<'HOOK'
echo 'post-commit'
MASTER_LIST=$(dig srv +search +short icinga2-headless |awk '{print $4}' | uniq | sed 's/.$//g')
for MASTER in ${MASTER_LIST}
do
master_index=$(echo "$MASTER" | cut -d'.' -f1  | awk -F'-' '{print $NF}')
url="https://$RELEASE_NAME-icinga2-master-${master_index}.icinga2-headless.$NAMESPACE:5665/v1/actions/restart-process?pretty=1"
curl -k -s -S -i -u "$ICINGA2_API_USER:$ICINGA2_API_PASSWORD" -H 'Accept: application/json' -X POST "$url"
done
HOOK
} > "$H" && chmod 755 "$H"
SH
```

Like the old chart, this writes the release name, namespace and API credentials into the hook file
(the hook runs inside whatever process makes the commit, Rundeck or icinga2-rebalance, which
have none of these variables in their env), so the file is only as private as the volume. The
command must run in the master `icinga2` container, where the variables exist. Verify with
`kubectl exec ... -- cat /opt/zones.d/.git/hooks/post-commit` (the first lines hold the values)
and a test commit made from the Rundeck pod, not from a master pod (the env there would hide a
hook that lacks the values); both masters must restart. The leftover `.reload-request` /
`.reload-result` files and the `.gitignore` patterns are harmless.

## How to use

- Clone this Container repo to /opt:
    ```
    cd /opt
    git clone https://github.com/svtechnmaa/stacked_charts.git

- Edit values.yaml at /opt/SVTECH_Projects_Container/kubernetes/nms_project/charts/icinga2-report
    - You can change value at values.yaml file to apply your case:
        - timezone
        - image: registry, repository, tag
        - replicaCount
        - service: type, port, externalIPs
        - datasources
- Start chart alone:
    ```
    helm install icinga2-report /opt/SVTECH_Projects_Container/kubernetes/nms_project/charts/icinga2-report
    ```

- Verify:
    - Check Pods
        ```
        kubectl get pods
        ```
    - Check service
        ```
        kubectl get svc
        ```

- Uninstallation:
    ```
    helm uninstall icinga2-report
    ```

