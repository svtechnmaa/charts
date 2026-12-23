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

This procedure backs up the full plugin tree, updates individual binaries,
verifies the update, and provides rollback commands. It leaves
`go_check_int_status` and unrelated files unchanged.

| Plugin | Update behavior |
|---|---|
| `go_check_optic_status/check_optic_status` | Replace, preserve existing owner, group and mode |
| `go_combined_plugin/combined_plugin` | Replace, preserve existing owner, group and mode |
| `go_check_huawei_nqa/check_huawei_nqa` | Replace if present, otherwise create and inherit directory/file metadata from Optic |
| `go_check_int_status` | Leave unchanged |

### 1. Get the expected checksums from the Junos image

Pause affected checks and writers. Check the mounts on every master and
satellite. Use one writer per shared or replicated volume. Repeat for each
independent volume. Use Bash and GNU tools on the maintenance node.

Set `IMAGE` to the full approved image reference for the target architecture.
Prefer a digest. Use the same image for the temporary Pod and `init-repo`.
Adjust the namespace and pull secret if needed.

```bash
export NS=nmaa
export IMAGE='ghcr.io/svtechnmaa/svtech-junos-automation:<replace-with-approved-tag>'
```

Run from a private working directory on a host with `kubectl` access.
The temporary Pod reads the image without mounting either site volume.

```bash
(
set -euo pipefail
[[ "$IMAGE" != *'<'* ]] || { echo 'Set IMAGE first' >&2; exit 1; }
pod="junos-checksum-$(date +%s)-$$"
kubectl -n "$NS" run "$pod" --image="$IMAGE" --restart=Never \
  --overrides='{"spec":{"automountServiceAccountToken":false,"imagePullSecrets":[{"name":"ghcr-pull-secret"}]}}' \
  --command -- sleep 300
trap 'kubectl -n "$NS" delete pod "$pod" --ignore-not-found --wait=false' EXIT
kubectl -n "$NS" wait --for=condition=Ready "pod/$pod" --timeout=180s
kubectl -n "$NS" exec "$pod" -- sh -ec '
  cd /tmp/SVTECH-Junos-Automation/icinga2-entities/plugins-go
  sha256sum go_check_huawei_nqa/check_huawei_nqa \
            go_check_optic_status/check_optic_status \
            go_combined_plugin/combined_plugin
' > junos.sha256
cat junos.sha256
)
```

Stop on any error. Keep the three hashes and transfer `junos.sha256` securely
to the maintenance node if different.

### 2. Refresh the repository volume

Back up the repository and review local changes. Only when ready to refresh,
remove the `completed` marker from the repository volume. Recreate `init-repo`
through the site's Helm deployment. Check the new Job before its cleanup timer expires.

```bash
kubectl -n "$NS" wait --for=condition=complete job/init-repo --timeout=300s
kubectl -n "$NS" logs job/init-repo
```

Confirm the log reports a successful copy rather than `Ignore`. Wait for
replication. A successful Job alone does not prove the source was refreshed.

### 3. Prepare the maintenance directory

On the maintenance node, use a new private directory outside both volumes
and all replicated directories. Keep enough space for a full backup.
Place the trusted `junos.sha256` from step 1 here. Protect the backup and
records from modification. Their hashes detect accidental changes, not forgery.

Use a dedicated Bash session with GNU tools and permission to preserve
ownership. Stop on any error. Run steps 3–8 in the same directory and shell.
Optic and Combined must exist. Huawei must be either a complete installation
or entirely absent. If only the directory exists, inspect it before proceeding.
Int is optional and is never updated. If its directory exists, the checks expect `check_int_status` inside it.

Save this helper unchanged. It verifies the complete backup contents and
ownership/mode before updating or rolling back. Binary replacements use
same-directory temporary files followed by rename. The complete update is not
atomic, so retain the original backup for a partial-update rollback.

```bash
cat > icinga-plugins.sh <<'BASH'
set -euo pipefail
dst=${DST:?set DST}
b=${BACKUP:?set BACKUP}
h=go_check_huawei_nqa/check_huawei_nqa
o=go_check_optic_status/check_optic_status
c=go_combined_plugin/combined_plugin
all=("$h" "$o" "$c")
die() { echo "$*" >&2; exit 1; }
directory() {
  [[ -d "$1" && "$(realpath -e "$1")" == "$1" && "$1" != / ]] || die "Check directory $1"
}
binary() {
  [[ -f "$1" && -x "$1" && "$(realpath -e "$1")" == "$1" ]] || die "Check binary $1"
}
hashes() { (cd "$1"; shift; sha256sum "$@"); }
metadata() { (cd "$1"; shift; stat -c '%u:%g %a %n' "$@"); }
tree_hashes() {
  (cd "$1"; find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum)
}
tree_metadata() {
  (cd "$1"; find . -printf '%y %U:%G %m %p %l\0' | LC_ALL=C sort -z)
}
directory "$dst"
directory "$b"
[[ "$b/" != "$dst/"* && "$dst/" != "$b/"* ]] || die 'Use a separate backup directory'
saved="$b/plugins-go"
tmp=
trap 'if [[ -n "$tmp" ]]; then rm -f -- "$tmp"; fi' EXIT

verify_backup() {
  directory "$saved"
  (cd "$b"; sha256sum -c records.sha256)
  tree_hashes "$saved" | diff - "$b/tree.sha256"
  tree_metadata "$saved" | cmp - "$b/tree.metadata"
  [[ "$(cat "$b/destination")" == "$dst" ]] || die 'Wrong destination'
  old=("$o" "$c")
  case "$(cat "$b/huawei")" in
    present) old=("${all[@]}") ;;
    absent) [[ ! -e "$saved/go_check_huawei_nqa" && ! -L "$saved/go_check_huawei_nqa" ]] || die 'Unexpected backup layout' ;;
    *) die 'Invalid Huawei record' ;;
  esac
  for f in "${old[@]}"; do binary "$saved/$f"; done
  hashes "$saved" "${old[@]}" | diff - "$b/original.sha256"
  metadata "$saved" "${old[@]}" | diff - "$b/original.mode"
}

replace() {
  local from=$1 f=$2 ref=$3
  directory "$dst/${f%/*}"
  tmp=$(mktemp "$dst/$f.XXXXXXXX")
  cp "$from/$f" "$tmp"
  chown --reference="$saved/$ref" "$tmp"
  chmod --reference="$saved/$ref" "$tmp"
  mv -fT "$tmp" "$dst/$f"
  tmp=
}

case "${1:-}" in
  backup)
    [[ -z "$(ls -A "$b")" ]] || die 'Use an empty backup directory'
    old=("$o" "$c")
    state=absent
    if [[ -e "$dst/go_check_huawei_nqa" || -L "$dst/go_check_huawei_nqa" ]]; then
      old=("${all[@]}")
      state=present
    fi
    for f in "${old[@]}"; do binary "$dst/$f"; done
    echo "$state" > "$b/huawei"
    echo "$dst" > "$b/destination"
    hashes "$dst" "${old[@]}" > "$b/original.sha256"
    metadata "$dst" "${old[@]}" > "$b/original.mode"
    cp junos.sha256 "$b/junos.sha256"
    tree_hashes "$dst" > "$b/tree.sha256"
    tree_metadata "$dst" > "$b/tree.metadata"
    cp -a "$dst" "$saved"
    (cd "$b"; sha256sum huawei destination original.sha256 original.mode junos.sha256 tree.sha256 tree.metadata > records.sha256)
    verify_backup
    echo "Backup verified at $b"
    ;;
  update)
    verify_backup
    src="${REPO:?set REPO}/icinga2-entities/plugins-go"
    [[ "$(cat "$REPO/completed")" == true ]] || die 'Repository not ready'
    for f in "${all[@]}"; do binary "$src/$f"; done
    hashes "$src" "${all[@]}" | diff - "$b/junos.sha256"
    for f in "${old[@]}"; do binary "$dst/$f"; done
    hashes "$dst" "${old[@]}" | diff - "$b/original.sha256"
    metadata "$dst" "${old[@]}" | diff - "$b/original.mode"
    if [[ "$(cat "$b/huawei")" == absent ]]; then
      [[ ! -e "$dst/go_check_huawei_nqa" && ! -L "$dst/go_check_huawei_nqa" ]] || die 'Unexpected Huawei directory'
      # Record creation intent first; this requires the documented single writer.
      touch "$b/created-huawei"
      mkdir "$dst/go_check_huawei_nqa"
      chown --reference="$saved/go_check_optic_status" "$dst/go_check_huawei_nqa"
      chmod --reference="$saved/go_check_optic_status" "$dst/go_check_huawei_nqa"
      replace "$src" "$h" "$o"
    fi
    for f in "${old[@]}"; do replace "$src" "$f" "$f"; done
    hashes "$dst" "${all[@]}" | diff - "$b/junos.sha256"
    metadata "$dst" "${old[@]}" | diff - "$b/original.mode"
    echo 'Update verified'
    ;;
  rollback)
    verify_backup
    for f in "${old[@]}"; do binary "$dst/$f"; done
    if [[ -f "$b/created-huawei" && "$(cat "$b/huawei")" == absent ]]; then
      dir="$dst/go_check_huawei_nqa"
      if [[ -e "$dir" || -L "$dir" ]]; then
        directory "$dir"
        [[ -z "$(find "$dir" -mindepth 1 -maxdepth 1 ! -name check_huawei_nqa -print -quit)" ]] || die 'Unexpected files in Huawei directory; rollback refused before writing'
        if [[ -e "$dst/$h" || -L "$dst/$h" ]]; then
          binary "$dst/$h"
          hashes "$dst" "$h" | diff - <(head -n 1 "$b/junos.sha256")
          rm -- "$dst/$h"
        fi
        rmdir "$dir"
      fi
    fi
    for f in "${old[@]}"; do replace "$saved" "$f" "$f"; done
    hashes "$dst" "${old[@]}" | diff - "$b/original.sha256"
    metadata "$dst" "${old[@]}" | diff - "$b/original.mode"
    echo 'Rollback verified'
    ;;
  *) die 'Choose backup, update or rollback' ;;
esac
BASH
```

### 4. Check the source and back up the plugins

These are the standard NMAA host paths. Adjust them only if the site's actual
mounts differ. A new empty backup directory is created inside the current
working directory. Record both printed paths for later rollback.

Record Int's checksum, ownership, mode and inode if present.
Successful comparisons produce no output.

```bash
set -euo pipefail
umask 077
export REPO=/opt/shared/nmaa/repo_automation
export DST=/opt/shared/nmaa/icinga2_plugins/plugins-go
export BACKUP
BACKUP=$(mktemp -d "$PWD/icinga-go-backup.XXXXXXXX")
printf 'Working directory: %s\nBackup: %s\n' "$PWD" "$BACKUP"
test -s junos.sha256
bash -n icinga-plugins.sh
(
 cd "$REPO/icinga2-entities/plugins-go"
 sha256sum go_check_huawei_nqa/check_huawei_nqa \
           go_check_optic_status/check_optic_status \
           go_combined_plugin/combined_plugin
) | diff - junos.sha256
if [[ -d "$DST/go_check_int_status" ]]; then
  (
   cd "$DST"
   sha256sum go_check_int_status/check_int_status
  ) > int-before.sha256
  stat -c '%u:%g %a %i %n' "$DST/go_check_int_status/check_int_status" > int-before.stat
fi
```

The backup preserves the complete tree with cp -a. The helper compares its
file hashes, directory/file layout, symlink targets, owners, groups and modes
against the original tree before reporting success. It records whether Huawei
already exists. Never overwrite or recreate this backup during the upgrade.

```bash
bash icinga-plugins.sh backup
```

### 5. Update

The helper checks all three source binaries against the saved image manifest
before the first replacement. Existing binary owners, groups and modes are
retained. A new Huawei directory and binary inherit their respective metadata
from the Optic directory and binary.

```bash
bash icinga-plugins.sh update
```

### 6. Verify the update

All three destination hashes must match the approved image. Int must retain its
checksum, owner, group, mode and inode. Review the printed plugin metadata;
existing binaries must retain their original metadata, and newly created Huawei
must match Optic.

```bash
(
 cd "$DST"
 sha256sum go_check_huawei_nqa/check_huawei_nqa \
           go_check_optic_status/check_optic_status \
           go_combined_plugin/combined_plugin
) | diff - "$BACKUP/junos.sha256"
if [[ -f int-before.stat ]]; then
  (cd "$DST"; sha256sum -c "$OLDPWD/int-before.sha256")
  stat -c '%u:%g %a %i %n' "$DST/go_check_int_status/check_int_status" | diff - int-before.stat
fi
stat -c '%u:%g %a %n' \
 "$DST/go_check_huawei_nqa/check_huawei_nqa" \
 "$DST/go_check_optic_status/check_optic_status" \
 "$DST/go_combined_plugin/combined_plugin"
printf 'PASS: update verification\n'
```

Wait for replication where applicable. Verify the corresponding plugin paths
on every master and satellite, and run the affected Icinga checks under the
normal service account before resuming them. These host checks alone do not
validate replication or the Icinga runtime. Retain the backup after an upgrade.

For a planned update/rollback test or to revert the upgrade, continue below.

### 7. Roll back only if needed

Keep checks and writers paused. Use the original DST, BACKUP and working
directory; do not create a new backup. If using a new Bash session, restore
those saved values and return to the original working directory first.

If you reopen Bash, set `DST` and `BACKUP` to the original absolute paths
and run `set -euo pipefail` before verifying the rollback. Skip step 4.

The helper verifies the complete backup before writing. It restores the old
binaries, including Huawei if Huawei existed before the update. It removes a
new Huawei directory only when this update recorded its creation. Unexpected
files or a changed Huawei binary cause rollback to stop for inspection. It does
not recursively delete the directory.

```bash
bash icinga-plugins.sh rollback
```

### 8. Verify the rollback

The following checks compare all file contents, the complete tree layout,
owners, groups and modes with the backup records. They also verify Huawei's
original presence/absence and, where applicable, Int's original inode. Restored binaries
may have different inodes after restoration.

```bash
(
 cd "$DST"
 sha256sum -c "$BACKUP/tree.sha256"
 find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum | diff - "$BACKUP/tree.sha256"
 find . -printf '%y %U:%G %m %p %l\0' | LC_ALL=C sort -z | cmp - "$BACKUP/tree.metadata"
)
case "$(cat "$BACKUP/huawei")" in
 absent) test ! -e "$DST/go_check_huawei_nqa"; test ! -L "$DST/go_check_huawei_nqa" ;;
 present) test -f "$DST/go_check_huawei_nqa/check_huawei_nqa" ;;
 *) echo 'Invalid Huawei record' >&2; exit 1 ;;
esac
if [[ -f int-before.stat ]]; then
  (cd "$DST"; sha256sum -c "$OLDPWD/int-before.sha256")
  stat -c '%u:%g %a %i %n' "$DST/go_check_int_status/check_int_status" | diff - int-before.stat
fi
printf 'PASS: rollback verification\n'
```

Wait for replication, verify every affected master and satellite, and recheck
the original Icinga checks before resuming operations. Source repository data
is not reverted by this plugin rollback. Keep the backup and records for review.
