# molt chart

Installs molt as a single Deployment along with a `ServiceAccount` and, in each watched namespace, a `Role` and `RoleBinding`.

## Usage

Create the namespaces molt will watch before installing. Put your configuration in a values file and install or upgrade with:

```sh
helm upgrade --install molt ./chart -n molt --create-namespace -f values.yaml
```

Use a values file rather than `--set` with `--reuse-values`: Helm 4.1 crashes when that adds a namespace to `namespaces`.

Example `values.yaml`:

```yaml
image:
  repository: docker.io/library/molt
namespaces:
  - name: my-app
    pullSecrets: [ghcr]
interval: 60
```

## Values

| Value | Default | Description |
| --- | --- | --- |
| `image.repository` | `ghcr.io/anyrange/molt` | Image repository. Use `docker.io/library/molt` when imported locally into K3s. |
| `image.tag` | `""` | Image tag. Defaults to the chart's `appVersion` (`0.1.0`). |
| `image.pullPolicy` | `IfNotPresent` | Pull policy for the molt container. |
| `imagePullSecrets` | `[]` | Names of secrets in molt's own namespace, for pulling molt itself. |
| `namespaces` | `[]` | Required. List of namespaces to watch. Each entry takes `name` (required) and `pullSecrets` (optional list of `kubernetes.io/dockerconfigjson` secret names in that namespace). |
| `interval` | `60` | Seconds between registry polls (1 to 86400). |
| `resources` | `requests: 5m / 16Mi`, `limits: 64Mi` | Container resource requests and limits. |

## Permissions created

For each entry in `namespaces`, the chart creates a `Role` and `RoleBinding` in that namespace granting:

- `list` and `patch` on Deployments (applies to every Deployment in the namespace, as Kubernetes RBAC cannot filter by annotation).
- `get` on the secrets named in `pullSecrets`, if any.

No cluster-wide permissions and no access to other namespaces or secrets are granted.
