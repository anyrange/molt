# molt

molt polls container registries and restarts Kubernetes Deployments when the digest behind an image tag changes.

- **Automatic rollouts** - Polls registries every 60 seconds by default and rolls out images pushed to the same tag.
- **Opt-in** - Only watches Deployments you annotate, leaving the rest of the cluster alone.
- **No database** - State lives on each Deployment, so restarting molt never restarts your apps.
- **Registry outages** - If a registry is unreachable, nothing restarts and molt tries again next poll.
- **Private registries** - Authenticates with the pull secrets your Deployments already use.
- **Namespace-scoped** - Only gets access to the namespaces you list, with no cluster-wide permissions.
- **Small footprint** - Uses about 8 MB of memory in an 8 MB distroless image, written in [Blood](https://github.com/anomalyco/blood).

## Install

Write `values.yaml` (see [chart/README.md](chart/README.md) for all values):

```yaml
namespaces:               # must already exist
  - name: my-app
    pullSecrets: [ghcr]   # only for private images
```

Install the chart and view logs:

```sh
helm upgrade --install molt https://github.com/anyrange/molt/releases/download/v0.2.0/molt-0.2.0.tgz \
  -n molt --create-namespace -f values.yaml
kubectl -n molt logs deploy/molt
```

## Usage

molt follows containers and init containers with a tagged image and `imagePullPolicy: Always`, ignoring digest-pinned images. The first check only records the current image without restarting pods.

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

To roll back, point the Deployment at a fixed tag or move the tag back.

| Annotation | Location | Set by | Value |
| --- | --- | --- | --- |
| `molt/policy` | Deployment | User | `force` (only policy) |
| `molt/deployed` | Deployment | molt | Last seen `image@digest` list |
| `molt/restarted-at` | Pod template | molt | Timestamp updated to trigger a rollout |

## Web page

An optional read-only web page is off by default; turn it on with `ui.enabled: true`. It shows the Deployments molt follows, their rollouts, pods, what leads to them (Services, Ingresses, HTTPRoutes), and registry problems. It updates live and has no buttons that change the cluster.

With the page off, molt uses an image with no page in it, opens no port, and has no extra access rights. With it on, the chart uses the image tag ending in `-ui`, and molt may also list ReplicaSets, pods, Services, Ingresses, and HTTPRoutes in the watched namespaces.

Open it through a port-forward:

```sh
kubectl -n molt port-forward svc/molt 8080
```

Then visit http://localhost:8080 and log in as `admin`. Print the generated password with:

```sh
kubectl -n molt get secret molt-login -o jsonpath='{.data.password}' | base64 -d
```

To publish the page under a hostname through an Ingress, set `ui.host` in `values.yaml`. It needs HTTPS there, using either the controller's own certificate or `ui.ingress.tlsSecret`:

```yaml
ui:
  enabled: true
  host: molt.example.com
  ingress:
    className: nginx
    tlsSecret: molt-tls   # omit if the controller provides a certificate
```

The page bundles Atkinson Hyperlegible Next and Commit Mono under the SIL Open Font License ([src/ui/font-license.txt](src/ui/font-license.txt)).

## Limits

- Deployments only.
- No semver policies, webhooks, or notifications.
- Registries must use HTTPS with TLS 1.3 and a publicly trusted certificate.
