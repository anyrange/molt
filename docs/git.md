# Git applications

An application keeps a namespace in sync with a directory in a GitHub.com repository. molt reads the files through the GitHub API and compares them with the cluster. It never clones the repository or runs anything from it.

**Anyone who can push to the branch can deploy to the namespace**, including workloads that read its Secrets. Limit who can push, and keep molt in a namespace of its own.

There are two ways to add an application: in the Helm values, or on the page.

## Add it in values

```yaml
namespaces:
  - name: shop
sources:
  - name: storefront
    namespace: shop
    repo: example/storefront
    branch: main
    path: deploy/production
    existingSecret: github-read   # only for private repositories
    auto: false                   # review the differences first
```

For a private repository, create a Secret in molt's namespace with a GitHub token under the key `token`. The token only needs to read the repository's contents. Restart molt after changing it.

Give each application a unique name of at most 53 characters and keep it: molt uses it to know which objects are its own. Only one molt release should manage a namespace.

## Add a repository on the page

```yaml
ui:
  enabled: true
  controls: true
  repositories: true
```

Click **New app** and fill in the form, which works like the one in Argo CD. A private repository needs an access token, unless another app added on the page already has one for it. molt reads the repository before saving and shows any error.

New apps use **Manual** sync, so you can see what would change before you click **Sync now**.

**Edit** changes everything except the name and namespace. **Remove** makes molt forget the app and leaves its objects in the cluster. Applications from `values.yaml` can only be changed there.

Before you turn this on:

- molt can then create, change and delete workloads, Services, ConfigMaps and Ingresses in **all** namespaces you list. Anyone with the page's password can deploy there.
- Repositories and tokens are stored in the Secret `<release>-repositories`. The page never shows a token.
- If you stop listing a namespace, molt ignores the apps added for it and logs that.

## Sync

| Setting | Default | What it does |
| --- | --- | --- |
| `auto` | `true` | Applies new commits by itself. When off, molt only shows the differences until you ask for a sync |
| `selfHeal` | `false` | Undoes manual changes in the cluster, usually within a second. Needs `auto` |
| `prune` | `false` | Deletes objects that were removed from Git |

To sync now, use **Sync now** on the page (with `ui.controls`) or `kubectl`:

```sh
kubectl -n shop annotate cm molt-sync-storefront molt/request="$(date +%s)" --overwrite
```

To stop automatic syncs for a while, pause them on the page or set `molt/paused: "true"` on the same ConfigMap. molt keeps comparing, and still syncs when you ask.

To roll back, revert the commit in Git.

The ConfigMap `molt-sync-<name>` holds the status, the differences and the last 10 commits applied. It lists the fields that differ, never their values. The [web page](ui.md#git-applications) shows the values to whoever is logged in.

### What to expect

- molt checks every object with a dry run before it writes. Kubernetes can't change several objects at once, so a sync that fails halfway leaves some changes applied. molt tries again at the next check.
- A sync never takes over or deletes an object that belongs to someone else.
- molt deletes nothing if a file is invalid, the directory is empty or GitHub can't be read.
- If something keeps undoing a repair, molt stops after 5 and waits for the next check.
- **Synced** means the cluster matches Git. Whether the workloads are healthy is shown separately.
- Removing an application from `values.yaml` leaves its objects in the cluster.

## Images

Git decides the images by default. To let molt update them from the registry instead, add this to the workload's manifest:

```yaml
metadata:
  annotations:
    molt/image-owner: registry
    molt/policy: minor
```

Git then sets only the first image. If you change the image's repository or set a digest in Git, Git wins. Use `molt/image-owner: git` to hand images back.

See [Image updates](images.md) for the policies.

## Supported input and cost

- **Files**: plain `.yaml`, `.yml` and `.json` directly in the directory, without subdirectories, YAML aliases or custom tags. Render Helm charts and Kustomize overlays to plain files first.
- **Kinds**: Deployment, StatefulSet, DaemonSet, Service, ConfigMap and Ingress, all in the application's own namespace.
- **Names**: letters, digits, `.`, `_` and `-` for files and directories. ConfigMaps can't start with `molt-sync-`.
- **Annotations**: manifests can't contain the ones [molt sets itself](images.md#annotations), or `molt/paused`.
- **Size**: 64 files, 512 KiB per file, 1 MiB in total and 256 objects. The directory must have fewer than 1,000 entries.
- **GitHub requests**: one per check for each branch, shared by applications with the same repository and token. With a token, checks that find nothing new are free. Without one they count, and GitHub allows 60 an hour per IP address, so use a token or a longer `interval`.
