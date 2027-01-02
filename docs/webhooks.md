# Webhooks

A webhook makes molt check within a second or so of a push, instead of at the next poll. It is only a hint: molt asks the registry itself what is new, so a request can't make it deploy anything else. Many requests during one check lead to a single one after it, and polling goes on as before in case a request gets lost.

## Turn it on

```sh
kubectl -n molt create secret generic molt-webhook --from-literal=token="$(openssl rand -hex 24)"
```

```yaml
webhook:
  enabled: true
  existingSecret: molt-webhook
```

The same token is used everywhere below. To show it:

```sh
kubectl -n molt get secret molt-webhook -o jsonpath='{.data.token}' | base64 -d
```

| Sender | Path | How it proves itself |
| --- | --- | --- |
| CI, or anything that can set a header | `/webhook` | `Authorization: Bearer <token>` |
| Docker registry (Distribution) | `/webhook` | `Authorization: Bearer <token>` |
| GitHub, for ghcr.io | `/webhook/github` | `X-Hub-Signature-256`, with the token as the secret |

The Service `molt-webhook` is only reachable inside the cluster, on port 8081. GitHub needs an Ingress or HTTPRoute with HTTPS in front of it, which the chart doesn't make. Publish only the path you need.

## CI

```sh
curl -X POST -H "Authorization: Bearer $TOKEN" https://molt-hook.example.com/webhook
```

The body doesn't matter.

## GitHub Container Registry

In the repository or organization, open **Settings > Webhooks > Add webhook**:

- **Payload URL**: `https://molt-hook.example.com/webhook/github`
- **Content type**: either one
- **Secret**: the token
- **Events**: choose individual events, and only **Packages** or **Registry packages**

GitHub then sends a ping, which molt answers with `200`. A push gets `202`.

- A repository's webhook only tells of packages that are linked to that repository. For all packages of an organization, use the organization's webhook.
- molt checks the signature of the whole body before anything else, and doesn't take the older SHA-1 one. Other events are answered but ignored.
- A body over 512 KiB gets `413`. The next poll finds that push.

## Docker registry (Distribution)

In the registry's `config.yml`:

```yaml
notifications:
  endpoints:
    - name: molt
      url: http://molt-webhook.molt.svc:8081/webhook
      headers:
        Authorization: [Bearer <token>]
      timeout: 1s
      threshold: 5
      backoff: 10s
```

molt reads these events only to ignore the ones that change no tag: pulls, deletions, layers, and images pushed by digest alone. The registry reports pulls as well, and would otherwise make molt check again and again.

## Limits

- Any valid request makes molt check everything it follows, not only the image that was pushed.
- A captured request can be sent again. All it does is cause another check.
- There is one token for all senders. To change it, update the secret, restart molt, and update the senders.
- Docker Hub can neither set a header nor sign its requests, so it needs a CI job in between.

## Footprint

To check that molt stays small, with Docker, kubectl and jq:

```sh
tests/footprint/image.sh molt:dev molt:dev-ui       # at most 20 MB of compressed layers each
tests/footprint/memory.sh --context my-cluster      # at most 32 MiB idle and 64 MiB at the peak
tests/footprint/test.sh                             # tests the scripts themselves, without a cluster
```

`memory.sh` measures a molt that already runs, for 75 seconds, and only reads from the cluster you name. Its targets count for at least 20 apps and 200 resources in the watched namespaces; with fewer, it prints the numbers but exits with 2. It needs to get `nodes/proxy`, or metrics-server, which can miss short peaks. With the web page on, keep it open meanwhile to include its streams.
