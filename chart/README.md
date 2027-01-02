# molt Helm chart

```sh
helm upgrade --install molt https://github.com/anyrange/molt/releases/download/v0.7.0/molt-0.7.0.tgz \
  -n molt --create-namespace -f values.yaml
```

## Values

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
| `sources` | [GitHub directories](../docs/git.md) to sync into watched namespaces | `[]` |
| `ui.controls` | Allow [changes from the page](../docs/ui.md#controls): check, pause, resume, roll back, restart, delete pods, sync | `false` |
| `ui.repositories` | Allow [adding GitHub repositories on the page](../docs/git.md#add-a-repository-on-the-page); needs `ui.controls`. Gives molt write access to workloads, Services, ConfigMaps and Ingresses in all watched namespaces | `false` |
| `ui.enabled` | Enable the [web page](../docs/ui.md) (also grants list access to ReplicaSets, ControllerRevisions, pods, Services, events, Ingresses, and HTTPRoutes in watched namespaces) | `false` |
| `ui.username` | Login username for the web page | `admin` |
| `ui.existingSecret` | Secret in molt's namespace with key `password` (at least 16 characters); without it the chart generates a 24-character password and keeps it on upgrades. Name one when something other than Helm itself applies the chart | `""` |
| `ui.host` | Hostname for the web page (for example `molt.example.com`); creates an Ingress, or an HTTPRoute with `ui.httpRoute.parentRefs`, and requires HTTPS | `""` |
| `ui.ingress.className` | Ingress class name | `""` |
| `ui.ingress.annotations` | Annotations to add to the Ingress | `{}` |
| `ui.ingress.tlsSecret` | TLS secret in molt's namespace for the Ingress, if the controller has no certificate of its own | `""` |
| `ui.httpRoute.parentRefs` | Gateways that serve the web page; with any, the chart creates an HTTPRoute instead of an Ingress. HTTPS is up to the Gateway | `[]` |
| `webhook.enabled` | Open the [webhook](../docs/webhooks.md) on port 8081, as the Service `<release>-webhook` | `false` |
| `webhook.existingSecret` | Secret in molt's namespace with key `token` (at least 16 characters); required when `webhook.enabled` is true | `""` |
| `resources` | Pod CPU/memory requests and limits | `5m` CPU / `16Mi` request, `64Mi` limit |
