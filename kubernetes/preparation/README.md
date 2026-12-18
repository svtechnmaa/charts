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


## Shared repository volume permissions

The existing `init-repo` Job now prepares each mounted volume whose `shareFor`
contains `preparation` before copying the repository. The permission init
container uses the same image as the Job, runs as root, and changes ownership to
`volumePermissions.userId:volumePermissions.groupId` (default `101:102`, matching
the non-root Junos image). Numeric IDs also work with older root-based images.
No permission init container is rendered when shared volumes are disabled or no
volume is assigned to `preparation`.

```yaml
volumePermissions:
  enabled: true
  userId: 101
  groupId: 102
```

Set `enabled: false` only if the storage administrator already grants the image
user write access. Ownership preparation and repository copy both stop on error,
so an unsuccessful initialization no longer reports a successful Job. Storage
that rejects `chown` (for example, root-squashed NFS) needs permissions provisioned
by the storage administrator instead.

Each volume with an existing `completed` file skips ownership preparation, so
its existing file owners and modes are preserved. Only volumes without the
marker receive recursive ownership preparation.

The copy container keeps its existing `completed` check. This Job
does not automatically refresh existing source, remove old files, or restart
consumers. Back up the volume before deliberately removing the marker to recopy;
`cp -r` can overwrite matching files and retains destination-only files.

Recreate the Job with the updated chart/image to apply these changes; restarting
an application Pod does not rerun the Job. Existing completed volumes still need
an explicit source/plugin update if the new image contains required fixes.