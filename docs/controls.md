# Page controls

The web page only shows things unless you allow more. With controls on, someone who is logged in can check for updates, pause, resume and roll back them, restart workloads, delete their pods, and sync applications from Git.

## Turn it on

```yaml
ui:
  enabled: true
  controls: true
```

This sets `MOLT_UI_CONTROLS`. Only the exact value `true` turns controls on. Otherwise the page has no such buttons, and `/control` answers 404.

Everyone who knows the page's password can then use them, as the page has a single user. molt needs these rights, which the chart already gives it in the namespaces that use them:

| For | Resource | Verbs |
| --- | --- | --- |
| Pause, resume, roll back | `deployments`, `statefulsets`, `daemonsets` | `list`, `patch` |
| Restart | `deployments`, `statefulsets`, `daemonsets` | `patch` |
| Delete a pod | `pods` | `delete` |
| Git status | ConfigMaps named `molt-sync-<name>` | `get` |
| Sync now, pause automatic sync | ConfigMaps named `molt-sync-<name>` | `patch` |
| Add, edit and remove repositories, only with `ui.repositories` | The Secret `<release>-repositories` | `get`, `patch` |

The chart gives the right to delete pods only with `ui.controls`. Deleting a pod or syncing something away asks for a confirmation first, and so do a restart and a rollback.

## Workloads and pods

Open a part of the tree for its details and buttons. These work for every workload on the page, wherever its images come from.

- **Restart…** replaces all pods with new ones of the same images, as `kubectl rollout restart` does. With `OnDelete` or a partition, Kubernetes keeps the old pods until you delete them.
- **Delete pod…** is in the details of a pod. Its workload makes a new one.

The details of a workload, revision or pod also list the latest warnings from Kubernetes, such as failed probes or pulls. They stay for about an hour, and need the right to `list` events. Without it, the page leaves them out.

## Image updates

Open a workload from the tree, or choose **Manage updates** if an application has only one.

- **Check for updates** has molt ask the registries now, for all workloads that it follows.

- **Pause updates** sets `molt/paused: "true"`. molt stops checking the registry for the workload. Its pods keep running.
- **Resume updates** sets it to `"false"`. The next check can roll out a new image.
- **Roll back…** shows each container's image now and after. **Roll back now** then replaces the pods and pauses updates, so that molt doesn't bring the newer image back.

A rollback is there only if molt noted what its last rollout replaced, and nobody has changed those images since. If the workload changed after the page last showed it, nothing is rolled back: look again and repeat. A pause or resume doesn't depend on what the page showed. Kubernetes refuses any write that is based on an outdated version.

Only workloads with `molt/policy` have these buttons. If a workload has `molt/source`, Git owns its images and there are no buttons, unless it also has `molt/image-owner: registry`.

### Image status

It is separate from health, which is only about the pods: a paused workload can be unhealthy. Each status is a filter as well.

| Status | Meaning |
| --- | --- |
| Up to date | The last check went well |
| Paused | `molt/paused` is `"true"`. The last registry error is hidden, as molt no longer checks |
| Held back | The last rollout failed, or an annotation can't be read. The details say which |
| Can't check | The registry, pull secret or policy has a problem |
| Not checked yet | molt just started |

An application with several workloads shows the status that most needs a look. The **Paused** filter finds it if any of them is paused.

## Git applications

Each entry of `MOLT_SOURCES` is an application of its own, also before its first sync. Workloads belong to it through `molt/source`, whether or not they have a policy. A Helm release with the same name stays separate.

Its page shows the status, the commits with links to GitHub, the policy, the differences and the sync history. The tree has everything that came from Git, also ConfigMaps, and marks what differs, is missing, or is no longer in Git. Of many ConfigMaps, it shows only those that need a look, and the rest behind one link. The details of each part name the fields that a sync would change, and never their values. This works without controls.

The page shows the repository, branch, directory and policy, but never a token or which Secret has it.

With `ui.repositories`, you can [add repositories on the page](git.md#add-a-repository-on-the-page).

If molt has no Git applications, the page has none of this, and only follows images. If everything comes from Git, the filters and buttons for images are gone instead.

| Status | Meaning |
| --- | --- |
| Synced | The cluster has what Git says |
| Out of sync | Something differs |
| Sync failed | The page says why |
| Waiting for the first sync | There is no status yet |

**Pause automatic sync** sets `molt/paused: "true"` on the ConfigMap `molt-sync-<name>`. molt then neither applies new commits nor repairs manual changes, but still compares, and **Sync now** still works. **Resume automatic sync** sets it to `"false"`. A change to the chart's values leaves this as it is.

**Sync now** writes a new value to the annotation `molt/request` on the ConfigMap. molt watches that ConfigMap, so the sync starts within about a second. If the watch is down, it starts at the next check.

## Security

An order needs a login, an `Origin` that is the page itself, and a token that belongs to that login. A browser that says the request comes from another site is refused. molt then reads the workload again and decides by what it finds, not by what the request claims. A rollback also needs the workload's name as a confirmation and the version that the page showed.

The log says which user asked for what. If Kubernetes refuses, the full reason is in the log, and the page shows a short one.
