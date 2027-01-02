# Web page

The web page is off by default, and read-only by default when enabled. It updates live and shows watched workloads, rollouts, pods, traffic routes (Services, Ingresses, and HTTPRoutes), registry problems, Kubernetes warnings, and Git applications with their resources and diffs. Workloads belonging to one Helm release appear as one application.

When the page is off, molt uses the smaller image without the web UI, opens no port (unless the webhook is enabled), and gets no UI list permissions. When on, the chart uses the `-ui` image tag and grants `list` on ReplicaSets, ControllerRevisions, pods, Services, events, Ingresses, and HTTPRoutes in watched namespaces.

## Turn it on and open it

Enable the page in `values.yaml`:

```yaml
ui:
  enabled: true
```

Without `ui.host`, molt listens only on its pod loopback address and answers only through a port-forward. Print the generated password and forward port 8080:

```sh
kubectl -n molt get secret molt-login -o jsonpath='{.data.password}' | base64 -d
kubectl -n molt port-forward svc/molt 8080
```

Open `http://localhost:8080` and log in as `admin`. To set your own credentials, configure `ui.username` and `ui.existingSecret` (a Secret in molt's namespace with key `password` of at least 16 characters).

The sidebar leads to:

- **Applications**: every application, with filters for health, Git status, image status and namespace above the list.
- **Settings**: the connected repositories and whether molt can read them, the theme, and molt's version and namespaces.
- **Profile**: the signed-in account and **Log out**.

Open any resource in an application to see its live manifest. **Anyone with the page's password can read these manifests**, including ConfigMaps and plain environment values, even when controls are off. The page never shows Secrets.

## Publish over HTTPS

### Ingress

Set `ui.host` in `values.yaml`. The page requires HTTPS, using either the controller's default certificate or `ui.ingress.tlsSecret`:

```yaml
ui:
  enabled: true
  host: molt.example.com
  ingress:
    className: nginx
    tlsSecret: molt-tls   # omit if the controller provides a certificate
```

### Gateway API

Name one or more Gateways in `ui.httpRoute.parentRefs` instead. The chart then creates an `HTTPRoute` and no `Ingress`. The Gateway must have an HTTPS listener for `ui.host`:

```yaml
ui:
  enabled: true
  host: molt.example.com
  httpRoute:
    parentRefs:
      - name: my-gateway
        namespace: my-gateway-namespace
```

## Controls

Controls are off by default. Turn them on only for trusted administrators: the page has a single user, so anyone who knows the password can use every control.

```yaml
ui:
  enabled: true
  controls: true
```

This sets `MOLT_UI_CONTROLS=true`. Any other value leaves controls disabled, hides the buttons, and makes `/control` answer `404`.

The chart grants molt the required permissions in the namespaces that use them (it grants `delete` on `pods` only when `ui.controls` is true):

| Action | Resource | Verbs |
| --- | --- | --- |
| Pause, resume, roll back | `deployments`, `statefulsets`, `daemonsets` | `list`, `patch` |
| Restart | `deployments`, `statefulsets`, `daemonsets` | `patch` |
| Delete a pod | `pods` | `delete` |
| Git status | ConfigMaps named `molt-sync-<name>` | `get` |
| Sync now, pause automatic sync | ConfigMaps named `molt-sync-<name>` | `patch` |
| Add, edit, remove repositories (with `ui.repositories`) | Secret `<release>-repositories` | `get`, `patch` |

Deleting a pod, syncing objects away, restarting a workload, and rolling back all ask for confirmation first.

### Workloads and pods

Open any workload in the tree for details and actions. These work for every workload on the page, regardless of where its images come from.

- **Restart…** replaces all pods with new ones using the same images, like `kubectl rollout restart`. With `OnDelete` or a StatefulSet `partition`, Kubernetes keeps old pods until you delete them.
- **Delete pod…** is in a pod's details; its workload recreates the pod.

The details of a workload, revision, or pod also show recent Kubernetes warnings (such as failed probes or image pulls). Warnings stay for about an hour and require `list` on `events`; without it, the page omits them.

### Image updates

Open a workload from the tree, or choose **Manage updates** when an application has a single workload.

- **Check for updates** polls registries immediately for all watched workloads.
- **Pause updates** sets `molt/paused: "true"`. molt stops checking the registry for that workload while pods keep running.
- **Resume updates** sets `molt/paused: "false"`. The next check can roll out a new image.
- **Roll back…** shows each container's current and previous image. **Roll back now** restores the previous images pinned to their digests and pauses updates so molt does not bring the newer image back.

Rollback appears only if molt recorded what its last rollout replaced and no container images changed since. If the workload changed after the page loaded, molt refuses the rollback. Refresh the page and try again. Pause and resume do not depend on what the page last showed. Kubernetes rejects writes based on outdated resource versions.

Only workloads with `molt/policy` have these buttons. Workloads with `molt/source` have none unless they also set `molt/image-owner: registry`.

Image status is separate from pod health (a paused workload can be unhealthy). Each status also acts as a filter. An application with several workloads shows the status that most needs attention, and the **Paused** filter matches if any workload in it is paused.

| Image status | Meaning |
| --- | --- |
| Up to date | The last check succeeded |
| Paused | `molt/paused` is `"true"`. The last registry error is hidden because molt stopped checking |
| Held back | The last rollout failed, or an annotation cannot be read (details say which) |
| Can't check | The registry, pull secret, or policy has a problem |
| Not checked yet | molt just started |

### Git applications

Each source (from `sources` or added on the page) appears as its own application, even before its first sync. Workloads belong to it through `molt/source`, with or without `molt/policy`. A Helm release with the same name stays separate.

Its view shows status, the commit with its author and message, policy, differences, and sync history. The resource tree includes everything from Git (including ConfigMaps) and marks what differs, is missing, or was removed from Git. When there are many ConfigMaps, only those needing attention appear directly, with the rest behind one link. Details show the lines a sync would change, next to what is in the cluster now. All of this works without controls.

The page shows the repository, branch, path, and policy, never a token or Secret name.

With `ui.repositories`, you can [add repositories on the page](git.md#add-a-repository-on-the-page).

If molt has no Git applications, Git sections are hidden. If all applications come from Git, image filters and buttons are hidden.

| Git status | Meaning |
| --- | --- |
| Synced | The cluster matches Git |
| Out of sync | Something differs |
| Sync failed | The page shows why |
| Waiting for the first sync | No status yet |

- **Pause automatic sync** sets `molt/paused: "true"` on `molt-sync-<name>`. molt stops applying new commits and repairing manual changes, but keeps comparing, and **Sync now** still works. **Resume automatic sync** sets it to `"false"`. Chart value changes leave this state intact.
- **Sync now** updates the `molt/request` annotation on `molt-sync-<name>`. molt watches that ConfigMap, so the sync starts within about a second (or at the next check if the watch is down).

### Security

Every control request requires a valid login, a same-origin `Origin` header matching the page, and a form token tied to that session. Cross-site requests are refused. molt re-reads the workload from Kubernetes before acting rather than trusting the request. A rollback also requires the workload's name as confirmation and the resource version shown on the page.

Logs record which user requested each action. When Kubernetes refuses a request, molt logs the full reason and shows a short message on the page.

## Fonts

The page bundles Atkinson Hyperlegible Next and Commit Mono under the SIL Open Font License ([src/ui/font-license.txt](../src/ui/font-license.txt)).
