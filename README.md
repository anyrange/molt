# molt

molt is a small Kubernetes image updater written in [Blood](https://github.com/anomalyco/blood) 0.0.30, a pre-alpha language.

Every 60 seconds (configurable via `interval`), molt checks the container registry for the digest behind each followed image tag on opted-in Deployments. When a digest differs from the one it saved, it restarts the Deployment's pods so Kubernetes pulls the new image. It does not change the image reference in the Deployment spec.

## How it works

Opt a Deployment in by setting `molt/policy: force` in its `metadata.annotations` (on the Deployment itself, not the pod template). `force` is the only policy.

Within an opted-in Deployment, molt follows every container and init container whose image has a tag and `imagePullPolicy: Always` (which is Kubernetes' default when the tag is `latest` or omitted). Images pinned by digest or using another pull policy are ignored. If no followable images remain, molt logs a warning.

State is stored on the Deployment itself: molt writes `image@digest` to `molt/deployed` on the Deployment and restarts pods by setting `molt/restarted-at` on the pod template, both in one patch. Because state is kept on the Deployment, restarting molt never causes a rollout. Running `helm upgrade` on the watched app keeps the annotation (tested with Helm 4).

Other details of how updates behave:

- **First sight and spec edits.** The first time molt sees a Deployment, or when someone changes an image in the spec, it only saves the current digest and does not roll out. If the running pods were already out of date at that moment, they stay out of date until the next push or a manual restart.
- **Moving a tag back.** If a tag is moved back to an older digest, molt rolls that out too.
- **Rollbacks.** molt does not test new images; whatever is pushed to the tag gets deployed. To roll back, set the image to a fixed good tag in your own manifest and deploy it, or move the tag back.
- **Failures.** If any image on a Deployment cannot be checked, that Deployment is left alone until the next poll. Network errors and HTTP 429/5xx responses are retried a few times within seconds. A lasting problem is logged once, and logged again when it clears.

## Registries and private images

molt works with any registry that implements the OCI distribution API over HTTPS with TLS 1.3 and a publicly trusted certificate. Plain HTTP and custom certificate authorities are not supported.

Tested with public images on GHCR and with a test registry using token logins and Basic logins. Private images on the real GHCR have not been tested.

For private images, molt reads pull secrets (`kubernetes.io/dockerconfigjson`) listed in the Deployment's own `imagePullSecrets`. Pull secrets attached only to a ServiceAccount are not used. Each secret must also be listed under `namespaces[].pullSecrets` in the Helm values, because molt is granted read access to pull secrets by name only.

## Permissions and runtime

The Helm chart creates a `Role` and `RoleBinding` in each namespace listed in `namespaces`, granting `list` and `patch` on Deployments and `get` on the named pull secrets. There are no cluster-wide permissions, no access to other secrets, and no permissions to create or delete anything. Because Kubernetes RBAC cannot scope `patch` by annotation, `patch` covers every Deployment in the watched namespaces. Every listed namespace must exist before installing.

molt runs as one non-root pod with a read-only root filesystem and no shell in the image. Measured in K3s v1.36.8: about 7 to 9 MB of memory, and about 8 MB compressed image. Tested on arm64 and amd64 (amd64 under emulation); the amd64 build does not require AVX2.

## Limits

- Deployments only (no StatefulSets or DaemonSets).
- `force` policy only (no semver or pattern policies).
- No notifications, UI, or webhooks.
- Blood is pre-alpha, and its TLS wrapper around AWS-LC is unaudited.

## Install

No image is published yet. CI publishes `ghcr.io/anyrange/molt:<version>` (amd64) when a tag like `v0.1.0` is pushed. Until then, build the image yourself:

```sh
docker build -t molt:0.1.0 .
```

Push it to your own registry, or on K3s import it directly on the node:

```sh
docker save molt:0.1.0 | sudo k3s ctr images import -
```

An image imported that way is named `docker.io/library/molt:0.1.0`, so set `image.repository` to `docker.io/library/molt`.

Write a `values.yaml` (see [chart/README.md](chart/README.md) for all values):

```yaml
image:
  repository: docker.io/library/molt
namespaces:
  - name: my-app
    pullSecrets: [ghcr]
```

The image tag defaults to the chart's `appVersion` (`0.1.0`). If pulling molt itself requires credentials, list the secret names (in molt's namespace) under `imagePullSecrets`.

Make sure the namespaces you want to watch exist, then install:

```sh
helm upgrade --install molt ./chart -n molt --create-namespace -f values.yaml
```

Use a values file rather than `--set` with `--reuse-values`: Helm 4.1 crashes when that adds a namespace to the list.

Annotate each Deployment you want molt to follow, in its own manifest or chart:

```yaml
metadata:
  annotations:
    molt/policy: force
```

Check the logs:

```sh
kubectl -n molt logs deploy/molt
```

Output looks like:

```text
info: molt 0.1.0 watches my-app every 60 s
info: my-app/web: following ghcr.io/owner/web:latest@sha256:...
info: my-app/web: rolling out ghcr.io/owner/web:latest@sha256:...
warn: my-app/web: GET https://ghcr.io/token?...: HTTP 401 Unauthorized
```

## Development

Download the pinned Blood compiler (verified by SHA-256) into `.toolchain/0.0.30`:

```sh
scripts/install-toolchain.sh
```

The script unpacks the binary to `.toolchain/0.0.30/blood` and prints its path without changing `PATH`. Put it on your `PATH` (unless you already have Blood 0.0.30 installed):

```sh
export PATH="$PWD/.toolchain/0.0.30:$PATH"
```

Run the test suite:

```sh
blood test
```

Run more random simulated sequences of pushes, edits, restarts, and failures:

```sh
blood test -k "any sequence" --seeds 0:3000
```

A failing sequence prints a token that replays it with `blood test --replay`.

Run the end-to-end test against a built image:

```sh
tests/e2e/run.sh molt:0.1.0
```

This runs the image in a throwaway local K3s in Docker alongside a registry that fails on demand, in about a minute and a half. It needs Docker with buildx, Helm, kubectl, curl, and openssl. It uses its own temporary kubeconfig and never touches yours.
