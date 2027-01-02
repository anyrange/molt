# Install

molt runs as a single Deployment in its own namespace and watches only the namespaces you list. It uses no database: state lives on your workloads and Git status ConfigMaps, so restarting molt never restarts your apps.

## Install with Helm

Write `values.yaml` with the namespaces molt should watch. Those namespaces must already exist. Keep molt in a separate namespace (such as `molt`).

```yaml
namespaces:
  - name: my-app
    pullSecrets: [ghcr]   # only for private images
```

Install the chart and check logs:

```sh
helm upgrade --install molt https://github.com/anyrange/molt/releases/download/v0.7.0/molt-0.7.0.tgz \
  -n molt --create-namespace -f values.yaml
kubectl -n molt logs deploy/molt
```

By default, molt polls registries every `60` seconds (`interval`, `1` to `86400`), watches only workloads you annotate or Git directories you configure, and requests `5m` CPU and `16Mi` memory (`64Mi` limit). It runs as non-root (`65532`) with a read-only root filesystem, using about 9 MB of memory in a 9 MB distroless image (10 MB with the web page).

See [Helm values](../chart/README.md) for every setting, and [footprint checks](../tests/footprint/README.md) to measure image size and memory use.

If you render the chart with `helm template` instead of installing with Helm directly, set `ui.existingSecret` whenever `ui.enabled` is true. Otherwise each render generates a new login password.

## Private registries

For private workload images, list the pull secret names under `namespaces[].pullSecrets` and reference them in `spec.template.spec.imagePullSecrets` on your workloads. molt reads only the pull secrets listed there.

To pull molt's own image from a private registry, create a pull secret in molt's namespace and list its name in `imagePullSecrets`.

## Upgrade

Run the install command again with the URL of the new [release](https://github.com/anyrange/molt/releases).

Upgrades keep rollout state, the generated `<release>-login` password, and any repositories saved on the page without restarting your workloads.

If you rotate a Secret that molt reads through environment variables (a Git token secret or webhook token secret), restart molt:

```sh
kubectl -n molt rollout restart deploy/molt
```

## Uninstall

```sh
helm uninstall molt -n molt
```

Your workloads, their `molt/*` annotations, and objects deployed from Git stay in the cluster.

If `ui.repositories` was enabled, Helm keeps the Secret `<release>-repositories` (`helm.sh/resource-policy: keep`) so toggling the setting does not lose saved repositories and tokens. Delete it if you no longer need it:

```sh
kubectl -n molt delete secret molt-repositories
```

## Access and permissions

molt gets no cluster-wide permissions. The chart creates a `Role` and `RoleBinding` only in the namespaces listed in `namespaces` (and one in molt's namespace when `ui.repositories` is true).

| Setting | Scope | Resources | Verbs |
| --- | --- | --- | --- |
| Always | Watched namespaces | `deployments`, `statefulsets`, `daemonsets` | `list`, `patch` |
| `namespaces[].pullSecrets` | That namespace | Named `secrets` only | `get` |
| `ui.enabled: true` | Watched namespaces | `replicasets`, `controllerrevisions`, `pods`, `services`, `events`, `ingresses`, `httproutes` | `list` |
| `ui.controls: true` | Watched namespaces | `pods` | `delete` |
| `sources` | Target namespace | `deployments`, `statefulsets`, `daemonsets`, `services`, `configmaps`, `ingresses` | `get`, `list`, `watch`, `create`, `patch` (plus `delete` if any source in that namespace sets `prune: true`) |
| `ui.repositories: true` | All watched namespaces | `deployments`, `statefulsets`, `daemonsets`, `services`, `configmaps`, `ingresses` | `get`, `list`, `watch`, `create`, `patch`, `delete` |
| `ui.repositories: true` | molt's namespace | Secret `<release>-repositories` only | `get`, `patch` |

With `ui.enabled: false` and `webhook.enabled: false`, molt runs the smaller image without the web page and opens no ports.

## Limits

- No notifications.
- Registries must use HTTPS with TLS 1.3 and a publicly trusted certificate.
- If a registry is unreachable, nothing restarts and molt retries on the next poll.
- Docker Hub webhooks need a relay or CI job that sets the bearer token. GitHub package events use the signed `/webhook/github` endpoint (see [Webhooks](webhooks.md)).
- Git applications support plain YAML and JSON manifests from GitHub.com repositories only (see [Git applications](git.md#supported-input-and-cost)).
