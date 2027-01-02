# Webhooks

The webhook is off by default. It lets a registry or CI job notify molt of a push so molt checks within about a second instead of waiting for the next poll.

A webhook is only a hint: molt always queries the registry itself, so a request can never make it deploy a different image. Multiple requests during one check trigger a single follow-up check. Regular polling continues in case a request is lost.

## Turn it on

Create a Secret with a token of at least 16 characters, then enable the webhook in `values.yaml`:

```sh
kubectl -n molt create secret generic molt-webhook --from-literal=token="$(openssl rand -hex 24)"
```

```yaml
webhook:
  enabled: true
  existingSecret: molt-webhook
```

Print the token later with:

```sh
kubectl -n molt get secret molt-webhook -o jsonpath='{.data.token}' | base64 -d
```

The same token is used for all senders:

| Sender | Path | Authentication |
| --- | --- | --- |
| CI, or anything that can set a header | `/webhook` | `Authorization: Bearer <token>` |
| Docker registry (Distribution) | `/webhook` | `Authorization: Bearer <token>` |
| GitHub, for `ghcr.io` | `/webhook/github` | `X-Hub-Signature-256`, using the token as the secret |

The Service `molt-webhook` is only reachable inside the cluster on port 8081. To receive webhooks from outside the cluster (such as GitHub), create an Ingress or HTTPRoute with HTTPS in front of `molt-webhook`. Expose only the path you need.

## CI

Send a `POST` with the bearer token and any body (or none). molt answers `202` and checks all watched workloads.

From inside the cluster:

```sh
curl -X POST -H "Authorization: Bearer $TOKEN" http://molt-webhook.molt.svc:8081/webhook
```

Through your Ingress or HTTPRoute:

```sh
curl -X POST -H "Authorization: Bearer $TOKEN" https://molt-hook.example.com/webhook
```

## GitHub Container Registry

In the repository or organization, open **Settings > Webhooks > Add webhook**:

- **Payload URL**: `https://molt-hook.example.com/webhook/github`
- **Content type**: either one
- **Secret**: the token
- **Events**: choose individual events, and select only **Packages** or **Registry packages**

GitHub sends a ping, which molt answers with `200`. A push gets `202`.

- A repository webhook reports only packages linked to that repository. For all packages in an organization, use an organization webhook.
- molt verifies the SHA-256 signature of the full body first and rejects the older SHA-1 header. Other event types are acknowledged but ignored.
- Bodies larger than 512 KiB receive `413`; the next poll still finds the push.

## Docker registry (Distribution)

Add an endpoint in the registry's `config.yml`:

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

molt inspects these events only to ignore ones that change no tag: pulls, deletions, layers, and digest-only pushes. Without that filter, the registry's pull notifications would trigger repeated checks.

## Limits

- Every valid request checks all watched workloads, not only the image that was pushed.
- Replaying a captured request only triggers another registry check.
- All senders share one token. To rotate it, update the Secret, restart molt, and update the senders.
- Docker Hub can neither set a custom header nor sign requests, so it needs a relay or CI job in between.
