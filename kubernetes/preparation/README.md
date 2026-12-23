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

Icinga skips populated plugin volumes on restart. Copy the binaries directly
from the approved Junos image. Leave the repository volume and `completed`
untouched. No Helm upgrade or `init-repo` run is required for this procedure.

Use a dedicated Bash session with GNU tools, `kubectl` and permission to
preserve file ownership. Start in a new private directory outside all shared
volumes. Keep it for rollback. Stop on any error.

### 1. Extract and verify the binaries

Set the image for the target architecture (prefer a digest). Adjust the
namespace and pull secret if needed. The temporary Pod mounts no site volumes.

```bash
export NS=nmaa
export IMAGE='ghcr.io/svtechnmaa/svtech-junos-automation:<replace-with-approved-tag>'
export DST=/opt/shared/nmaa/icinga2_plugins/plugins-go
```

```bash
set -euo pipefail
umask 077
mkdir staging
(
[[ "$IMAGE" != *'<'* ]] || { echo 'Set IMAGE first' >&2; exit 1; }
pod="junos-checksum-$(date +%s)-$$"
kubectl -n "$NS" run "$pod" --image="$IMAGE" --restart=Never \
  --overrides='{"spec":{"automountServiceAccountToken":false,"imagePullSecrets":[{"name":"ghcr-pull-secret"}]}}' \
  --command -- sleep 300
trap 'kubectl -n "$NS" delete pod "$pod" --ignore-not-found --wait=false' EXIT
kubectl -n "$NS" wait --for=condition=Ready "pod/$pod" --timeout=180s
src=/tmp/SVTECH-Junos-Automation/icinga2-entities/plugins-go
files=(go_check_huawei_nqa/check_huawei_nqa
       go_check_optic_status/check_optic_status
       go_combined_plugin/combined_plugin)
kubectl -n "$NS" exec "$pod" -- sh -ec 'cd "$1"; shift; sha256sum "$@"' sh "$src" "${files[@]}" > junos.sha256
kubectl -n "$NS" exec "$pod" -- tar -C "$src" -cf - "${files[@]}" | tar -C staging -xf -
(cd staging && sha256sum -c ../junos.sha256)
)
```

### 2. Back up the live plugins

Confirm `DST` is the live plugin directory. Pause affected checks and writers.
Use one writer per replicated volume. Repeat for each independent volume.
Optic and Combined must exist. Huawei may be installed or entirely absent.
Int and unrelated files stay untouched.

<details>
<summary>Expand and run once to create icinga-plugins.sh in the working directory</summary>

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
    src="$PWD/staging"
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

</details>

Save the printed paths. The helper verifies the full backup before each change.

```bash
export BACKUP
BACKUP=$(mktemp -d "$PWD/icinga-go-backup.XXXXXXXX")
printf 'Working directory: %s\nBackup: %s\n' "$PWD" "$BACKUP"
test -s junos.sha256
bash -n icinga-plugins.sh
if [[ -d "$DST/go_check_int_status" ]]; then
  (
   cd "$DST"
   sha256sum go_check_int_status/check_int_status
  ) > int-before.sha256
  stat -c '%u:%g %a %i %n' "$DST/go_check_int_status/check_int_status" > int-before.stat
fi
bash icinga-plugins.sh backup
```

### 3. Update and verify

Existing binaries retain their owner, group and mode. A new Huawei directory
and binary inherit these settings from Optic. Replacements are per file.

```bash
bash icinga-plugins.sh update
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

After replication, set `POD` for each master and satellite. Expect no diff.
Run the affected Icinga checks as the service account before resuming.

```bash
kubectl -n "$NS" exec "${POD:?set POD}" -c icinga2 -- sh -ec '
  cd /usr/share/icinga2/plugins/libexec/plugins-go
  sha256sum go_check_huawei_nqa/check_huawei_nqa \
            go_check_optic_status/check_optic_status \
            go_combined_plugin/combined_plugin
' | diff - junos.sha256
```

### 4. Roll back only if needed

Keep checks paused. Return to the saved working directory and export the
original `DST` and `BACKUP` if the shell exited. Do not repeat the backup.
Rollback restores existing binaries and removes Huawei only if this upgrade
added it. Stop and inspect any unexpected files or checksum mismatch.

```bash
set -euo pipefail
bash icinga-plugins.sh rollback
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

After replication, verify each consumer against `$BACKUP/original.sha256`.
If Huawei was absent, omit it from the checksum command and confirm its
directory is gone. Run the original checks before resuming.
