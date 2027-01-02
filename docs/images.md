# Image updates

molt checks your registries every 60 seconds by default and updates Deployments, StatefulSets, and DaemonSets when there is a new image, either behind the same tag or under a newer version.

You turn it on for each workload with an annotation. molt keeps its own notes in annotations too, so restarting it loses nothing.

## Enable updates on a workload

Annotate a Deployment, StatefulSet, or DaemonSet with `molt/policy`:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: my-app
  namespace: my-app
  annotations:
    molt/policy: force
spec:
  selector:
    matchLabels:
      app: my-app
  template:
    metadata:
      labels:
        app: my-app
    spec:
      imagePullSecrets:       # only for private images
        - name: ghcr
      containers:
        - name: app
          image: ghcr.io/owner/app:latest
          imagePullPolicy: Always
```

| `molt/policy` | What it does | From `1.2.3` |
| --- | --- | --- |
| `force` | Keeps the tag and replaces pods when its digest changes | `1.2.3` |
| `patch` | Moves the tag to the newest `1.2.x` | `1.2.9` |
| `minor` | Moves the tag to the newest `1.x.x` | `1.10.0` |
| `major` | Moves the tag to the newest stable version | `3.0.0` |

The policy applies to all containers and init containers, except images you pin by digest yourself.

- With `force`, molt follows only containers with `imagePullPolicy: Always`. The first check records the current digest without restarting pods. To roll back manually, use a fixed tag or move the tag back.
- On workloads managed from Git (`molt/source`), set `molt/image-owner: registry` to enable image updates.
- If a registry is unreachable, nothing restarts and molt retries on the next poll.

## Versions

- `patch`, `minor`, and `major` follow images whose tag is a full version, like `1.2.3` or `v1.2.3`, and ignore other tags. A sidecar with a version tag is updated too.
- Only stable versions count: prereleases like `1.3.0-rc.1` and variants like `1.3.0-alpine` are ignored. molt never downgrades to an older version.
- The first check updates right away if a newer version exists.
- molt changes the image in the cluster, not in your files. Re-applying an older tag restores it until the next check.
- Helm upgrades can conflict with tags changed by molt; keep your values in sync. If another GitOps controller reconciles the same image field, it can undo molt's updates.
- Before a manual rollback, pause updates or remove `molt/policy` so molt leaves the older version in place.

## StatefulSets and DaemonSets

molt only edits the pod template and never deletes pods itself. Kubernetes replaces pods according to `updateStrategy`: with `OnDelete`, pods stay until you delete them, and with a `partition`, pods below the partition stay. With `force`, a pod restarted by Kubernetes for another reason pulls the new image anyway.

## Pause

```sh
kubectl -n my-app annotate deploy/my-app molt/paused=true --overwrite
```

While a workload is paused, molt does not read its pull secrets, query its registry, or modify it. Set `molt/paused` to `"false"` or remove the annotation to resume; the next check catches up with anything pushed meanwhile.

Any value other than `"true"` or `"false"`, such as `"yes"`, blocks updates and reports a problem. A typo never lets an update through.

## Pin digests

Set `molt/pin: "true"` to have molt write images as `ghcr.io/owner/app:latest@sha256:...`. Every pod of a rollout, including one that starts later, then runs the exact same image.

It works with every policy and does not change which containers molt follows (`force` still needs `imagePullPolicy: Always`).

- Turning pinning on replaces pods once because the pod spec changes. Re-applying a manifest without the digest does too.
- molt records each pin it writes in `molt/pinned` and only updates those. Images you pin yourself stay untouched, even if another container has the same pin from molt.
- To freeze a container that molt has already pinned, pause the workload. Its image already looks like a manual pin, so molt cannot tell them apart.
- A pinned version keeps its digest even if someone moves its tag.
- After you turn pinning off, existing pins stay until the next update, which writes the plain tag again.

## Failed rollouts

After a failed rollout, molt reports the problem and stops updating that workload until it recovers. This also applies to rollouts that someone else started. molt does not roll back automatically.

| Kind | When it counts as failed |
| --- | --- |
| Deployment | Kubernetes reports `ProgressDeadlineExceeded` (default: 10 minutes without progress) |
| StatefulSet, DaemonSet | New pods are not ready 10 minutes after the last change, plus 10 minutes per ready new pod, plus `minReadySeconds` |

molt reads this from the workload's status:

- Kubernetes has no deadline for StatefulSets and DaemonSets, so the times above are molt's own. Any change to the workload, including a pause, resets them.
- With `OnDelete`, molt cannot tell whether a rollout failed because pods wait for manual deletion.
- Once all DaemonSet pods are on the new revision, molt counts it as failed only if more than half are not ready. Fewer may simply be on down nodes.

**Pushing a fixed image is not enough**, because molt has stopped checking the workload. Roll back and resume, or deploy a change yourself.

## Roll back

With [page controls](ui.md#controls) enabled, you can roll back to the images from before molt's last rollout. In one write, molt restores the previous images pinned to their digests and pauses updates. If the workload changed in the meantime, nothing happens.

Resume updates once a fixed image is pushed. Resuming earlier brings the bad image back.

A rollback is available only when all of these hold:

- molt recorded the old digest (not true if its first check already moved a version).
- Every container changed by that rollout still has the image molt set.
- The old image is from the same repository as the new one, with a valid digest.
- The images do not come from Git.

molt rolls back one rollout only and cannot know if the registry still has the old image. If it was deleted there, new pods cannot pull it.

A StatefulSet can stay stuck on a broken pod even after rolling back: [Kubernetes waits for that pod to become ready](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/#forced-rollback). Delete that pod yourself, as molt never deletes pods during rollback.

## Workloads from Git

For a workload with `molt/source`, Git owns its images. `molt/policy` does not apply: molt queries no registry and refuses to roll back because the next sync would undo it. Revert in Git instead.

Set `molt/image-owner: registry` to hand all images of that workload back to `molt/policy`; everything on this page then applies. Any other value leaves them to Git. See [Git applications](git.md#images).

## Annotations

Put user annotations on the workload (`metadata.annotations`), not on its pod template. Quote `"true"` and `"false"`, because Kubernetes requires string annotation values.

| Annotation | Location | Set by | Value |
| --- | --- | --- | --- |
| `molt/policy` | Workload | User | `force`, `patch`, `minor`, or `major` |
| `molt/paused` | Workload | User or page | `"true"` or `"false"` |
| `molt/pin` | Workload | User | `"true"` or `"false"` |
| `molt/image-owner` | Workload | User | `registry` or `git`, for workloads from Git |
| `molt/deployed` | Workload | molt | Last seen `image@digest` list |
| `molt/pinned` | Workload | molt | Pins written by molt, as `container=image@digest` |
| `molt/previous` | Workload | molt | Images replaced by the last rollout, as `container=old=new` |
| `molt/source` | Workload | molt | Git source name that owns the workload |
| `molt/restarted-at` | Pod template | molt | Timestamp updated to trigger a rollout |
