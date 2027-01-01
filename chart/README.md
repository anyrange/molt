# molt Helm chart

```sh
helm upgrade --install molt ./chart -n molt --create-namespace -f values.yaml
```

## Values

| Parameter | Description | Default |
| --- | --- | --- |
| `image.repository` | Container image repository | `ghcr.io/anyrange/molt` |
| `image.tag` | Container image tag | `""` (chart `appVersion`) |
| `image.pullPolicy` | Container image pull policy | `IfNotPresent` |
| `imagePullSecrets` | Secret names in molt's namespace for pulling molt's own image | `[]` |
| `namespaces` | Existing namespaces to watch (required) | `[]` |
| `namespaces[].name` | Namespace name | — |
| `namespaces[].pullSecrets` | Pull secret names molt may read in that namespace | `[]` |
| `interval` | Poll interval in seconds (`1` to `86400`) | `60` |
| `resources` | Pod CPU/memory requests and limits | `5m` CPU / `16Mi` request, `64Mi` limit |
