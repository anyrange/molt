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

No image is published yet. Build it from a clone and load it onto your cluster:

```sh
docker build -t molt:0.1.0 .
docker save molt:0.1.0 | sudo k3s ctr images import -   # on a K3s node; otherwise push it to your registry
```

Write `values.yaml` (see [chart/README.md](chart/README.md) for all values):

```yaml
image:
  repository: docker.io/library/molt
namespaces:               # must already exist
  - name: my-app
    pullSecrets: [ghcr]   # only for private images
```

Install the chart and view logs:

```sh
helm upgrade --install molt ./chart -n molt --create-namespace -f values.yaml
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

## Limits

- Deployments only.
- No semver policies, webhooks, notifications, or UI.
- Registries must use HTTPS with TLS 1.3 and a publicly trusted certificate.
- Blood is pre-alpha.

## Build and test

```sh
scripts/install-toolchain.sh                 # pinned Blood compiler, into .toolchain/0.0.30
export PATH="$PWD/.toolchain/0.0.30:$PATH"
blood test
tests/e2e/run.sh molt:0.1.0                  # throwaway K3s in Docker
```
