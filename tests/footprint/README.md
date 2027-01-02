# Checking the footprint

Build the two release variants locally and sum their compressed image layers.

```sh
docker build -f Containerfile -t molt:dev .
docker build -f Containerfile --target ui -t molt:dev-ui .
tests/footprint/image.sh molt:dev molt:dev-ui
```

The budget is 20 MB per image. `docker image ls` can also count uncompressed
files, so its size column may be substantially larger.

## Local integration test

```sh
tests/e2e/git.sh molt:dev
UI=1 tests/e2e/git.sh molt:dev-ui
SCALE=1 UI=1 tests/e2e/git.sh molt:dev-ui
```

The tests start a disposable K3s API server and a GitHub fixture in Docker.
The controller runs with a read-only filesystem, a 64 MiB memory limit,
the chart's namespaced service account and a test certificate. No host Kubernetes
context is used. Docker needs permission to run the privileged K3s test container.
These tests require Helm, jq, OpenSSL, Docker and Bash.

The first two commands check synchronization and drift repair. The third syncs
20 sources with 200 small objects in total and reports Docker memory samples,
CPU samples and Linux process RSS and high-water mark in KiB. It polls every
two seconds to exercise repeated checks. Each source has one zero-replica
Deployment and nine ConfigMaps. No one is viewing the dashboard during this
run. A real installation with pods, history and active viewers can use more.

## Existing cluster

```sh
tests/footprint/memory.sh --context my-test-cluster --seconds 120
```

This read-only check takes a named kubectl context and reads pod metrics for 75 seconds by default (needs `nodes/proxy`, or falls back to metrics-server, which can miss short spikes).
It checks a 32 MiB median working set and a 64 MiB peak budget. It requires
at least 20 watched workloads and 200 namespace resources; with fewer, it prints
the numbers and exits with 2. The count is a
rough indication of scale, including resources that molt doesn't manage.
Use a representative test namespace, and keep the web page open when `ui.enabled`
is true to include its live streams. Without a kernel high-water mark, the
reported peak can miss short spikes. Working set and process RSS measure
different things. Neither is a promise about other workloads or architectures.

Run `tests/footprint/test.sh` to check the measurement scripts against fixtures.
