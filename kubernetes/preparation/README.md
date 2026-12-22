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

### 1. Capture the expected checksums in Kubernetes

Pause affected checks and other writers. Confirm the mounts on every master
and satellite. Use one writer per shared or replicated volume and repeat for
each independent volume. Set `IMAGE` to the full Junos image reference pinned
by digest for the target architecture. Use the same image for `init-repo`.
Adjust the namespace and pull secret for your site.

Run these Bash commands from a host with `kubectl` access. The temporary Pod
reads the binaries directly from the image without mounting either volume.

```bash
(
set -euo pipefail
pod="junos-checksum-$(date +%s)-$$"
kubectl -n nmaa run "$pod" --image="${IMAGE:?set IMAGE}" --restart=Never \
  --overrides='{"spec":{"automountServiceAccountToken":false,"imagePullSecrets":[{"name":"ghcr-pull-secret"}]}}' \
  --command -- sleep 300
trap 'kubectl -n nmaa delete pod "$pod" --ignore-not-found --wait=false' EXIT
kubectl -n nmaa wait --for=condition=Ready "pod/$pod" --timeout=180s
kubectl -n nmaa exec "$pod" -- sh -ec '
  cd /tmp/SVTECH-Junos-Automation/icinga2-entities/plugins-go
  sha256sum go_check_huawei_nqa/check_huawei_nqa \
            go_check_optic_status/check_optic_status \
            go_combined_plugin/combined_plugin
' > junos.sha256
)
```

### 2. Refresh the repository

Back up the repository and review local changes. Only when ready to refresh,
remove `/opt/shared/nmaa/repo_automation/completed` on the storage node.
Recreate `init-repo` through the site's Helm deployment with the image from
step 1. Check the new Job before its 120-second cleanup timer expires.

```bash
kubectl -n nmaa wait --for=condition=complete job/init-repo --timeout=300s
kubectl -n nmaa logs job/init-repo
```

Confirm the log reports a successful copy, not `Ignore`. Wait for replication
and check that `completed` contains `true`. Keep `junos.sha256` on the admin
host and securely copy it to the maintenance node if different.

### 3. Verify and replace the three live binaries

Run in Bash with GNU tools as a storage administrator from the directory
containing `junos.sha256`. Adjust the default NMAA paths if necessary.
Review site-specific binaries before replacing them. The checks below stop
before replacement if a binary is missing, non-executable, reached through
a symlink or differs from the expected image in the refreshed repository.

```bash
set -euo pipefail
src=/opt/shared/nmaa/repo_automation/icinga2-entities/plugins-go
dst=/opt/shared/nmaa/icinga2_plugins/plugins-go
manifest="$PWD/junos.sha256"
[[ "$(cat /opt/shared/nmaa/repo_automation/completed)" == true ]]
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

### 4. Verify every master and satellite

Wait for replication. On the admin host, set `POD` to each Icinga Pod name
in turn. A successful comparison produces no diff. Run a known Icinga check
for each plugin under the normal service account before resuming checks.

```bash
set -euo pipefail
kubectl -n nmaa exec "${POD:?set POD}" -c icinga2 -- sh -ec '
  cd /usr/share/icinga2/plugins/libexec/plugins-go
  sha256sum go_check_huawei_nqa/check_huawei_nqa \
            go_check_optic_status/check_optic_status \
            go_combined_plugin/combined_plugin
' | diff - junos.sha256
```

### 5. Roll back if a replacement or check fails

Keep checks paused. Each file is replaced separately, so a failure can leave
a mix of versions. On the maintenance node, restore all three from the saved
backup. If the shell exited, reload `dst`, `files` and the `replace_plugins`
function from step 3 and set `backup` to the recorded directory. Do not rerun
the backup or forward update.

```bash
set -euo pipefail
replace_plugins "$backup/plugins-go" "$backup/original.sha256"
```

After replication, repeat step 4 using the saved `original.sha256` instead
of `junos.sha256`. Restore the repository backup separately if reverting
the source refresh.
