# Git applications

A source is a directory in a GitHub.com repository and a namespace that already exists.
molt reads the branch, reads the files at that exact commit and compares them with the cluster.
It uses the GitHub API over HTTPS. It doesn't clone repositories or run commands from them.

Start with a preview in a test namespace.

```yaml
namespaces:
  - name: shop
sources:
  - name: storefront
    namespace: shop
    repo: example/storefront
    branch: main
    path: deploy/production
    existingSecret: github-read
    auto: false
    selfHeal: false
    prune: false
ui:
  enabled: true
  controls: false
```

For a private repository, put a GitHub token with read access to the repository contents
in the `token` key of the named Secret in molt's own namespace. Omit `existingSecret` for
anonymous requests to public repositories. Sources with the same repository, branch and
`existingSecret` share one branch check per poll. With a token, a check that finds nothing new
doesn't count against GitHub's rate limit. Without one, it does, and GitHub allows 60 an hour for
each IP address. A new revision needs a directory listing for each source, and one request per file
in the directories that changed. Restart molt after rotating the Secret.

molt also watches the supported kinds in the target namespaces, so it sees a manual change at once
and not at the next poll. It reads only names and metadata for this. If a watch fails, molt logs it
and compares everything at each poll until the watch works again.

**Trust the repository as you would a person who can deploy into the namespace.**
A workload can use service accounts and mount secrets in that namespace. Keep molt itself
in a separate namespace. Restrict who can push to the branch, edit application ConfigMaps
or change source annotations. Use one release per target namespace and a stable, unique
source name. Changing the directory or repository under the same name changes what that
source owns. Review the diff with pruning disabled first.

## Add a repository on the page

With this, you can also add, edit and remove repositories on the page, next to those in `sources`:

```yaml
ui:
  enabled: true
  controls: true
  repositories: true
```

Choose **New app** above the list of applications. The form has the same parts as in Argo CD: **General** with the
name and the sync policy, **Source** with the repository, revision and path, and **Destination** with a namespace
from `namespaces`. A private repository also needs an access token, unless another app from this page already has
one for it. molt reads the repository before it saves anything, and says what is wrong if it can't. The sync policy
starts out as **Manual**: the app then shows what it would create, and **Sync now** deploys it.

**Edit** on the page of such an application changes everything but its name and namespace, also the token.
**Remove** there makes molt forget it, and leaves what it deployed in the cluster. Applications from `sources`
can only be changed in the values.

Before you turn this on:

- molt gets the right to create, change and delete workloads, Services, ConfigMaps and Ingresses in **all**
  watched namespaces, and not only in those with a source. Whoever knows the page's password can deploy
  anything there.
- The repositories and their tokens are in the Secret `<release>-repositories` in molt's namespace. The page never
  shows a token. molt may read and change only this one Secret, and Helm keeps it when you uninstall the
  chart. Delete it yourself if you no longer need it.
- If a namespace is no longer in `namespaces`, molt ignores its repositories and logs that.

## Compare and sync

Open the application in the dashboard, or look at its status directly.

```sh
kubectl -n shop get cm molt-sync-storefront -o yaml
kubectl -n shop annotate cm molt-sync-storefront molt/request="$(date +%s)" --overwrite
```

The second command requests a sync of the newest commit, which starts within about a second. With `ui.controls` enabled the
**Sync now** button does the same thing. A failed sync retries on subsequent checks.
The ConfigMap records the latest revision, last applied revision, the last ten distinct
consecutive applied revisions with timestamps, a summary of changes and the object inventory.
The diff names objects and field paths and omits values. A successful sync means the API
accepted the changes. Workload health is shown separately.

- `auto` defaults to true and applies a new commit. With false, only an explicit request applies it.
- `selfHeal` defaults to false. Enable it with `auto` to repair changes even at the same commit,
  normally within a second. If something else keeps changing the same objects, molt stops after five
  repairs and goes on at the next poll, or when someone asks for a sync. While the newest commit can't be read, it repairs to the last good one.
- `prune` defaults to false. Removed objects remain visible as differences. When enabled,
  a sync can delete previously tracked objects after the other writes succeed. A changed UID,
  missing source marker, invalid file, failed fetch or empty directory prevents deletion.
  A manual sync also honors this setting. Removing a source from Helm removes its status
  ConfigMap and leaves the objects behind.
- To roll back a Git change, revert it on the tracked branch. With automatic sync off,
  inspect the result and request a sync.

molt preflights all objects with Kubernetes dry runs. It creates missing objects and uses
server-side apply for changes, taking ownership of declared fields on objects marked with
the same `molt/source`. It checks the resource version before writing. Kubernetes doesn't
provide a transaction across objects. A failure halfway through can leave some changes
applied. Fix the error and let the next check finish the sync.

To stop automatic syncs and repairs for a while, such as during an incident, pause them on the page or set
`molt/paused: "true"` on the status ConfigMap. molt still compares, and still syncs on request.

## Images

Git owns images by default. On a Deployment, StatefulSet or DaemonSet, put these annotations
in the manifest to let the registry choose versions for the workload instead.

```yaml
metadata:
  annotations:
    molt/image-owner: registry
    molt/policy: minor
    molt/pin: "true"
```

Git supplies the initial image. For an existing container with the same name and repository,
molt carries the live image into both the comparison and the apply. This includes init
containers. A new repository or an explicit digest in Git takes precedence. Change the
owner back to `git` to have Git supply versions again. A registry pause stops image checks
and leaves Git reconciliation active. Don't put molt's runtime annotations in Git.

## Supported input and cost

- Plain YAML or JSON directly inside the directory, including multi-document YAML. Use
  `.yaml`, `.yml` or `.json`. No recursive traversal, aliases, custom tags, charts or overlays.
  Render Helm or Kustomize to plain files before committing. Use simple file and directory
  names with letters, digits, periods, underscores and hyphens.
- Deployments, StatefulSets, DaemonSets, Services, ConfigMaps and networking.k8s.io/v1 Ingresses.
  The configured namespace fills in missing namespaces. Cross-namespace, cluster-scoped
  and unrecognized objects are rejected. Names starting with `molt-sync-` are reserved for status ConfigMaps.
- Per source, up to 64 files, 512 KiB per file, 1 MiB total and 256 objects. The directory
  must have fewer than 1,000 entries. Memory grows with the cached file contents. For many
  sources measure with representative manifests before increasing the controller memory limit.
- Each target namespace gets get/list/watch/create/patch for supported resources. Delete permission
  is added there only if at least one source enables pruning. No CRDs, database, extra
  containers or persistent volumes are required.
