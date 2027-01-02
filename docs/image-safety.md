# Image safety

Ways to hold an update, to know exactly what runs, and to go back. Everything is kept in annotations on the workload, so restarting molt forgets nothing, and molt needs no more access rights than before.

| Annotation | Set by | Value |
| --- | --- | --- |
| `molt/paused` | User, or the page | `"true"` or `"false"` |
| `molt/pin` | User | `"true"` or `"false"` |
| `molt/image-owner` | User | `registry` or `git`, for workloads from Git |
| `molt/pinned` | molt | The pins that molt wrote, as `container=image@digest` |
| `molt/previous` | molt | What the last rollout replaced, as `container=old=new` |
| `molt/source` | molt | The Git source that a workload comes from |

Put them on the workload itself, not on its pods. Quote `"true"` and `"false"`, as Kubernetes refuses annotations that aren't text.

## Pause

```sh
kubectl -n my-app annotate deploy/my-app molt/paused=true --overwrite
```

While a workload is paused, molt doesn't read its pull secrets, ask its registry or change it. To go on, set `false` or remove the annotation. The next check then catches up with whatever was pushed meanwhile.

Any other value, such as `yes`, blocks the workload, and molt reports it as a problem. A typo never lets an update through.

## Pin digests

With `molt/pin: "true"`, molt writes images as `ghcr.io/owner/app:latest@sha256:...`, so every pod of a rollout runs the same image, also one that starts later. It works with every policy, and doesn't change which containers molt follows: `force` still needs `imagePullPolicy: Always`.

- Turning it on replaces the pods once, as their description changes. So does deploying a manifest without the digest again.
- molt notes each pin that it writes in `molt/pinned`, and only ever moves those. An image that you pin yourself stays as it is, even if another container has the same pin from molt.
- To freeze a container that molt has already pinned, pause the workload. Its image already looks like a pin of yours would, so molt can't tell them apart.
- A pinned version keeps its digest, also if someone moves its tag.
- After turning it off, molt's pins stay until the next update, which writes the plain tag again.

## Failed rollouts

After a failed rollout, molt reports the problem and makes no more updates to that workload until it has recovered. It doesn't roll back by itself. This also holds for a rollout that someone else started.

| Kind | When it has failed |
| --- | --- |
| Deployment | Kubernetes reports `ProgressDeadlineExceeded`, by default after 10 minutes without progress |
| StatefulSet, DaemonSet | The new pods aren't ready 10 minutes after the last change, plus 10 minutes for each new pod that is, and plus `minReadySeconds` |

molt reads this from the workload's own status. Some limits follow from that:

- Kubernetes has no deadline for StatefulSets and DaemonSets, so the times above are molt's own. Any change to the workload starts them again, also a pause.
- With `OnDelete`, molt can't tell, as pods wait for someone to delete them.
- Once all pods of a DaemonSet are new, it counts as failed only if more than half of them aren't ready. Fewer can just as well be on nodes that are down.

**Pushing a fixed image isn't enough**, as molt no longer looks for it. Roll back and then resume, or deploy a change yourself.

## Roll back

The page can go back to the images from before molt's last rollout. In a single write, molt puts the old images back, pinned to the digests that they had, and pauses the workload. If the workload changed in the meantime, nothing happens.

Resume once there is a fixed image. molt then follows the tags again, so resuming earlier brings the bad image back.

A rollback is possible only if all of this is true:

- molt saw the old digest. If its first check already moved a version, it didn't.
- Every container that the rollout changed still has the image that it got then. After you deploy another one, there is nothing for molt to undo.
- The old image is from the same repository as the new one, and its digest is valid.
- The images don't come from Git.

molt goes back one rollout, and not further. It can't know whether the registry still has the old image. If it was deleted there, the new pods can't pull it.

A StatefulSet can stay stuck on a broken pod even after going back: [Kubernetes waits for that pod to become ready](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/#forced-rollback). Delete the pod yourself, as molt never does.

## Workloads from Git

For a workload with `molt/source`, Git decides the images. molt's policy doesn't apply: it asks no registry, and refuses to roll back, as the next sync would undo it. Go back in Git instead.

With `molt/image-owner: registry`, it is the other way around for all images of that workload: molt updates them by `molt/policy`, and everything on this page applies. Any other value leaves them to Git.
