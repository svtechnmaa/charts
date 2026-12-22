# Preparation Chart

## Tree level

```
+--- Chart.yaml : Chart information and dependencies (you can use as {{ .Chart }} variable on template files )
+--- README.md
+--- templates : define your template files in this folder
|   +--- default-pod-reader-rolebinding.yaml
|   +--- init-repo.yaml
|   +--- pod-reader-role.yaml
|   +--- secret.yaml
|   +--- _helpers.tpl : define your custom template variable here, and you can create new file .tpl
+--- values.yaml : define {{ .Values }} variable to use in template files
```

## How to use

- Clone this Container repo to /opt:
    ```
    cd /opt
    git clone https://github.com/svtechnmaa/stacked_charts.git
    ```

- Edit values.yaml at /opt/charts/kubernetes/preparation
    - You can change value at values.yaml file to apply your case:
        - initRepo: repoList, fg_token
- Start chart alone:
    ```
    helm install preparation /opt/charts/kubernetes/preparation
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
    helm uninstall preparation
    ```


## Repository initialization and privileges

The existing `init-repo` Job copies the selected image's repository into the
mounted shared volume. Only this short-lived container overrides the image user
and runs as root. The Junos image continues to default to non-root outside this
Job. There is no permission init container, recursive `chown`, or fixed
application UID/GID assigned to the volume.

The Job disables service-account token mounting and privilege escalation, uses
`RuntimeDefault` seccomp, and makes its root filesystem read-only. It drops all
Linux capabilities. Copying requires a readable source and a writable destination.
Only shared volumes whose `shareFor` contains `preparation` are mounted.
Mount a writable shared volume at each repository destination under `/opt`.

The existing `completed` condition is unchanged. If it matches, the Job skips
copying and keeps existing owners, groups, modes and data. Otherwise it copies
from `/tmp/<repo>` into `/opt/<repo>` and creates `completed` only after success.
The shell stops on a copy/directory error, so the Job fails rather than reporting
successful initialization. No source refresh, cleanup or consumer restart happens
automatically.

Back up the shared volume before deliberately removing `completed` and recreating
the Job with a new image. `cp -r` overwrites matching files and retains
destination-only files; this is not a synchronization or migration tool. Existing
files that are skipped by the marker are not modified. The volume's access rules
must permit the root copy operation; read-only storage or NFS root-squash can
still prevent writes and must be checked for each deployment.

This is an explicit root exception for a repository initialization Job. Kubernetes
Restricted admission policies may reject it. Trivy can report the root setting
when scanning Kubernetes/Helm configuration even though the image defaults to
non-root. The Job does not need Kubernetes API access; no network isolation is
claimed by disabling its service-account token. Review changes to this Job and
its image as code that can write the shared repository volume.

## Update Icinga Go plugins on existing sites

NMAA stores the repository and the live Icinga plugins on separate volumes.
On both masters and satellites, `copy_if_not_exist` skips a populated
`/usr/share/icinga2/plugins/libexec`. Refreshing `init-repo` and restarting
Icinga alone leaves the old executables in place.

1. Schedule maintenance and pause affected checks and other writers. Confirm
   the mounts for each master and satellite. Use one writer per shared or
   replicated volume and repeat for any independent volumes.
2. On a Docker host, set `IMAGE` to the approved Junos image digest for the
   target architecture. Record the checksums of the rebuilt binaries.

```bash
docker run --rm --network none --entrypoint sh "${IMAGE:?set IMAGE}" -ec '
  cd /tmp/SVTECH-Junos-Automation/icinga2-entities/plugins-go
  sha256sum go_check_huawei_nqa/check_huawei_nqa \
            go_check_optic_status/check_optic_status \
            go_combined_plugin/combined_plugin
' > junos.sha256
```

3. Back up the repository and review local changes before removing `completed`
   and recreating `init-repo` with that image. Wait for success and replication.
   Transfer `junos.sha256` securely to the maintenance node. Use the refreshed
   repository as the source. A Git checkout can contain older binaries.
4. Below are the default NMAA host paths. For other storage, use the actual
   mounted directories. Run in Bash as a storage administrator with GNU tools.
   Stop if any checksum differs, a binary is missing, or a path is a symlink.
   Review site-specific binaries before replacing them.

```bash
set -euo pipefail
src=/opt/shared/nmaa/repo_automation/icinga2-entities/plugins-go
dst=/opt/shared/nmaa/icinga2_plugins/plugins-go
manifest="$PWD/junos.sha256"
files=(go_check_huawei_nqa/check_huawei_nqa
       go_check_optic_status/check_optic_status
       go_combined_plugin/combined_plugin)
for dir in "$src" "$dst"; do
  for f in "${files[@]}"; do
    [[ "$(realpath -e "$dir/$f")" == "$dir/$f" && -f "$dir/$f" && -x "$dir/$f" ]]
  done
done
(cd "$src" && sha256sum "${files[@]}") | diff - "$manifest"
backup=$(mktemp -d /var/backups/icinga-go.XXXXXXXX)
echo "Keep this backup for rollback: $backup"
cp -a "$dst" "$backup/plugins-go"
(cd "$backup/plugins-go" && sha256sum "${files[@]}") > "$backup/original.sha256"

replace_plugins() {
  local f tmp
  for f in "${files[@]}"; do
    tmp=$(mktemp "$dst/$f.XXXXXXXX")
    cp "$1/$f" "$tmp"
    chown --reference="$backup/plugins-go/$f" "$tmp"
    chmod --reference="$backup/plugins-go/$f" "$tmp"
    mv -fT "$tmp" "$dst/$f"
  done
  (cd "$dst" && sha256sum -c "$2")
}
replace_plugins "$src" "$manifest"
```

5. Wait for replication. For **each** master and satellite, set `POD` and
   compare the following output with `junos.sha256`. Run a known Icinga
   check for each plugin under the normal service account before resuming.

```bash
kubectl -n nmaa exec "$POD" -c icinga2 -- sh -ec '
  cd /usr/share/icinga2/plugins/libexec/plugins-go
  sha256sum go_check_huawei_nqa/check_huawei_nqa \
            go_check_optic_status/check_optic_status \
            go_combined_plugin/combined_plugin
'
```

**Rollback:** If any replacement or check fails, keep checks paused. Reload
the variables and function above with the saved `backup` path in a new shell
if needed. Do not create a new backup over the original. Run
`replace_plugins "$backup/plugins-go" "$backup/original.sha256"` and repeat
step 5 against `original.sha256`. Restore the repository backup separately if
reverting the source refresh. Leave unrelated plugins and site data intact.
