# molt

molt polls container registries and updates Kubernetes Deployments, StatefulSets and DaemonSets when there is a new image: behind the same tag, or under a newer version.

- **Automatic rollouts** - Polls registries every 60 seconds by default and rolls out images pushed to the same tag.
- **Versions** - Or moves to the newest stable version, as far as a policy allows.
- **Webhook** - An optional endpoint for registries and CI, to check right after a push.
- **Opt-in** - Only watches workloads you annotate, leaving the rest of the cluster alone.
- **No database** - Registry state lives on each workload, so restarting molt never restarts your apps.
- **Registry outages** - If a registry is unreachable, nothing restarts and molt tries again next poll.
- **Private registries** - Authenticates with the pull secrets your workloads already use.
- **Namespace-scoped** - Only gets access to the namespaces you list, with no cluster-wide permissions.
- **Small footprint** - Uses about 9 MB of memory in a 9 MB distroless image, written in [Blood](https://github.com/anomalyco/blood).

## Beyond image updates

All of these are optional:

- [Image safety](docs/image-safety.md) adds pause, digest pins, rollout checks and one-step rollback.
- [Git applications](docs/git.md) sync plain manifests from GitHub directories, show drift and support opt-in repair and pruning.
- [New app](docs/git.md#add-a-repository-on-the-page) adds a repository on the page, with a form like in Argo CD, when `ui.repositories` is enabled.
- [Page controls](docs/controls.md) let the signed-in administrator manage updates, syncs and restarts when `ui.controls` is enabled.
- [Registry webhooks](docs/webhooks.md) include signed GitHub package notifications and Docker Distribution pushes.

## Install

Write `values.yaml` (see [chart/README.md](chart/README.md) for all values):

```yaml
namespaces:               # must already exist
  - name: my-app
    pullSecrets: [ghcr]   # only for private images
```

Install the chart and view logs:

```sh
helm upgrade --install molt https://github.com/anyrange/molt/releases/download/v0.7.0/molt-0.7.0.tgz \
  -n molt --create-namespace -f values.yaml
kubectl -n molt logs deploy/molt
```

## Usage

Annotate a Deployment, StatefulSet or DaemonSet with the updates it should get:

| `molt/policy` | What it does | From `1.2.3` |
| --- | --- | --- |
| `force` | Keeps the tag, and replaces the pods when its digest changes | `1.2.3` |
| `patch` | Changes the tag to the newest `1.2.x` | `1.2.9` |
| `minor` | Changes the tag to the newest `1.x.x` | `1.10.0` |
| `major` | Changes the tag to the newest version | `3.0.0` |

It applies to all containers and init containers, except images you pin yourself. On Git workloads, set `molt/image-owner: registry` to enable it.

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

With `force`, molt follows images with `imagePullPolicy: Always`. The first check only records the current image without restarting pods. To roll back, use a fixed tag or move the tag back.

### Versions

- `patch`, `minor` and `major` follow images whose tag is a full version, like `1.2.3` or `v1.2.3`, and leave the others alone. A sidecar with such a tag is updated too.
- Only stable versions count: no `1.3.0-rc.1`, and no variants like `1.3.0-alpine`. molt never goes back to an older version.
- The first check already updates, if there is a newer version.
- molt changes the image in the cluster, not in your files. Deploying the older tag from there brings it back until the next check.
- Helm upgrades can conflict with tags changed by molt. Keep your values in sync. If a GitOps controller reconciles the same image field, it can undo molt's updates.
- Before a manual rollback, pause updates or remove the policy so molt leaves the older version in place.

### StatefulSets and DaemonSets

molt only changes the description of the pods, and never deletes one. So Kubernetes replaces them as your `updateStrategy` says: with `OnDelete`, a pod stays as it is until you delete it, and with a `partition`, so do the pods below it. With `force`, a pod that Kubernetes restarts for another reason pulls the new image all the same.

### Annotations

| Annotation | Location | Set by | Value |
| --- | --- | --- | --- |
| `molt/policy` | Workload | User | `force`, `patch`, `minor` or `major` |
| `molt/deployed` | Workload | molt | Last seen `image@digest` list |
| `molt/restarted-at` | Pod template | molt | Timestamp updated to trigger a rollout |

## Webhook

Off by default. It lets a registry or a CI job say that it pushed something, so that molt checks within a second or so instead of at the next poll. Make a token and turn it on:

```sh
kubectl -n molt create secret generic molt-webhook --from-literal=token="$(openssl rand -hex 24)"
```

```yaml
webhook:
  enabled: true
  existingSecret: molt-webhook
```

Then send a `POST` with that token, and any body or none:

```sh
curl -X POST -H "Authorization: Bearer $TOKEN" http://molt-webhook.molt.svc:8081/webhook
```

molt answers `202` and checks everything it follows. It doesn't read the body, and only ever believes the registry itself, so a request can't make it deploy something else. Polling goes on as before, in case a request gets lost.

The port is open only inside the cluster. To reach it from outside, make an Ingress or HTTPRoute with HTTPS for the Service `molt-webhook`.

## Web page

An optional web page, read-only by default, is off by default; turn it on with `ui.enabled: true`. It shows the workloads molt follows, their rollouts, pods, what leads to them (Services, Ingresses, HTTPRoutes), registry problems, and warnings from Kubernetes. For applications from Git it shows everything they consist of and how it differs. The workloads of one Helm release show as one application. It updates live. Only enable controls for trusted administrators.

With the page off, molt uses an image with no page in it, opens no port unless you turn on the webhook, and has no extra access rights. With it on, the chart uses the image tag ending in `-ui`, and molt may also list ReplicaSets, ControllerRevisions, pods, Services, Ingresses, and HTTPRoutes in the watched namespaces.

Open it through a port-forward:

```sh
kubectl -n molt port-forward svc/molt 8080
```

Then visit http://localhost:8080 and log in as `admin`. Print the generated password with:

```sh
kubectl -n molt get secret molt-login -o jsonpath='{.data.password}' | base64 -d
```

Open **Settings** in the sidebar to see the signed-in account, log out, or choose System, Light or Dark. The browser remembers your theme.

To publish the page under a hostname through an Ingress, set `ui.host` in `values.yaml`. It needs HTTPS there, using either the controller's own certificate or `ui.ingress.tlsSecret`:

```yaml
ui:
  enabled: true
  host: molt.example.com
  ingress:
    className: nginx
    tlsSecret: molt-tls   # omit if the controller provides a certificate
```

With Gateway API, name the Gateway instead, and the chart makes an HTTPRoute and no Ingress. The Gateway needs an HTTPS listener for the hostname:

```yaml
ui:
  enabled: true
  host: molt.example.com
  httpRoute:
    parentRefs:
      - name: my-gateway
        namespace: my-gateway-namespace
```

The page bundles Atkinson Hyperlegible Next and Commit Mono under the SIL Open Font License ([src/ui/font-license.txt](src/ui/font-license.txt)).

## Limits

- No notifications.
- Docker Hub needs a relay that sets the bearer token. GitHub package events use the signed `/webhook/github` endpoint.
- Registries must use HTTPS with TLS 1.3 and a publicly trusted certificate.
