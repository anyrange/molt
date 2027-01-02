# molt Helm chart

```sh
helm upgrade --install molt https://github.com/anyrange/molt/releases/download/v0.2.0/molt-0.2.0.tgz \
  -n molt --create-namespace -f values.yaml
```

## Values

These values describe the chart on `main`. The published 0.2.0 image supports only Deployments with `force`. To try the new features before 0.3.0, build the image from this checkout, set `image.repository` and `image.tag` to your build, and install the local chart. Use the `ui` build target when enabling the dashboard.

| Parameter | Description | Default |
| --- | --- | --- |
| `image.repository` | Container image repository | `ghcr.io/anyrange/molt` |
| `image.tag` | Container image tag | `""` (chart `appVersion`, with `-ui` when `ui.enabled` is true) |
| `image.pullPolicy` | Container image pull policy | `IfNotPresent` |
| `imagePullSecrets` | Secret names in molt's namespace for pulling molt's own image | `[]` |
| `namespaces` | Existing namespaces to watch (required) | `[]` |
| `namespaces[].name` | Namespace name | — |
| `namespaces[].pullSecrets` | Pull secret names molt may read in that namespace | `[]` |
| `interval` | Poll interval in seconds (`1` to `86400`) | `60` |
| `ui.enabled` | Enable the read-only web page (also grants list access to ReplicaSets, ControllerRevisions, pods, Services, Ingresses, and HTTPRoutes in watched namespaces) | `false` |
| `ui.username` | Login username for the web page | `admin` |
| `ui.existingSecret` | Secret in molt's namespace with key `password` (at least 16 characters); without it the chart generates a 24-character password and keeps it on upgrades. Name one when something other than Helm itself applies the chart | `""` |
| `ui.host` | Hostname for the web page (for example `molt.example.com`); creates an Ingress and requires HTTPS | `""` |
| `ui.ingress.className` | Ingress class name | `""` |
| `ui.ingress.annotations` | Annotations to add to the Ingress | `{}` |
| `ui.ingress.tlsSecret` | TLS secret in molt's namespace for the Ingress, if the controller has no certificate of its own | `""` |
| `webhook.enabled` | Open the webhook on port 8081, as the Service `<release>-webhook` | `false` |
| `webhook.existingSecret` | Secret in molt's namespace with key `token` (at least 16 characters); required when `webhook.enabled` is true | `""` |
| `resources` | Pod CPU/memory requests and limits | `5m` CPU / `16Mi` request, `64Mi` limit |
