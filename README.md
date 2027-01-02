# molt

A lightweight GitOps controller and image updater for Kubernetes.

[Docs](docs/README.md) · [Helm values](chart/README.md) · [Releases](https://github.com/anyrange/molt/releases)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/app-dark.png" />
  <img src="docs/assets/app-light.png" width="100%" alt="An application in molt: its sync and health at the top, and a tree of its Ingress, Service, Deployments and pods below" />
</picture>

molt handles image updates and GitOps in one small controller. Either feature can be used alone.

- **Image updates**: rolls out a new image when one is pushed to your registry.
- **GitOps**: keeps a namespace in sync with a directory of manifests on GitHub.
- **Lightweight**: uses about 9 MB of memory and ships as a 9 MB distroless image (10 MB with the web page). It requests 5m CPU and 16Mi memory with a 64Mi limit, so it fits on small nodes alongside your workloads.

An optional web page shows your apps and lets you manage them. There is no database, and molt only has access to the namespaces you list. It is written in [Blood](https://github.com/anomalyco/blood).

## Install

List your namespaces in `values.yaml`. They must already exist.

```yaml
namespaces:
  - name: my-app
ui:
  enabled: true
```

```sh
helm upgrade --install molt https://github.com/anyrange/molt/releases/download/v0.8.0/molt-0.8.0.tgz \
  -n molt --create-namespace -f values.yaml
```

To open the page, get the password and forward the port:

```sh
kubectl -n molt get secret molt-login -o jsonpath='{.data.password}' | base64 -d
kubectl -n molt port-forward svc/molt 8080
```

Then log in as `admin` at `http://localhost:8080`.

## Update images

Annotate a Deployment, StatefulSet or DaemonSet:

```yaml
metadata:
  annotations:
    molt/policy: minor
```

`patch`, `minor` and `major` move to newer versions. `force` follows a tag like `latest`, and needs `imagePullPolicy: Always`. [More about image updates](docs/images.md)

## Deploy from Git

Add a directory to `values.yaml`:

```yaml
sources:
  - name: storefront
    namespace: my-app
    repo: example/storefront
    path: deploy/production
```

You can also [add apps on the page](docs/git.md#add-a-repository-on-the-page), with **New app**. [More about Git applications](docs/git.md)

## Docs

- [Install](docs/install.md)
- [Image updates](docs/images.md)
- [Git applications](docs/git.md)
- [Web page](docs/ui.md)
- [Webhooks](docs/webhooks.md)
- [Helm values](chart/README.md)
