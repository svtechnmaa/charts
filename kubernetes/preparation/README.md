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
Linux capabilities except `DAC_OVERRIDE`, which is needed to read/copy files with
restrictive permissions owned by other users. It does not retain `CHOWN` or
`FOWNER`. Only shared volumes whose `shareFor` contains `preparation` are mounted.
Without matching shared volumes, a writable `emptyDir` at `/opt` preserves the
standalone chart behavior; its contents are temporary and not shared with apps.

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
