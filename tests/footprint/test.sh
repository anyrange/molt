#!/usr/bin/env bash
# Tests both scripts with a made-up kubectl and docker: no cluster, no images. Needs jq.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"

cat > "$work/bin/kubectl" <<'SH'
#!/usr/bin/env bash
# Takes only what reads, and only from the cluster that was named.
[ "$1 $2 $3 $4" = "--context test --request-timeout=10s get" ] || { echo "$*" >> "$STATE/bad"; exit 1; }
shift 4
all="$*"
next() { echo x >> "$STATE/$1"; wc -l < "$STATE/$1" | tr -d ' '; }
case "$all" in
  "pod -n molt -l "*) echo pod/molt-1 ;;
  "pod molt-1 -n molt -o json")
    restarts=0; [ "$(next pod)" = 1 ] || restarts="${RESTARTS:-0}"
    jq -n --argjson r "$restarts" --arg i "${INTERVAL:-1}" '{metadata: {uid: "u"}, spec: {nodeName: "n1", containers: [{name: "molt", image: "molt:test", env: [{name: "MOLT_NAMESPACES", value: "a,b"}, {name: "MOLT_INTERVAL", value: $i}]}]},
      status: {containerStatuses: [{name: "molt", restartCount: $r, state: {running: {startedAt: "t"}}}]}}' ;;
  "deployments,statefulsets,daemonsets -n "*) jq -n --argjson n "${EACH:-10}" '{items: ([range($n) | {metadata: {annotations: {"molt/policy": "force"}}}] + [{metadata: {}}])}' ;;
  *controllerrevisions*) seq 1 100 ;;
  httproutes*) exit 1 ;;
  *stats/summary)
    [ -z "${NO_KUBELET:-}" ] || exit 1
    jq -n --argjson n "$(next sample)" --argjson mib "${IDLE:-8}" '{pods: [{podRef: {namespace: "other", name: "molt-1"}, containers: [{name: "molt", memory: {time: "x", workingSetBytes: 9e9}}]},
      {podRef: {namespace: "molt", name: "molt-1"}, containers: [{name: "molt", memory: {time: "\($n)", workingSetBytes: (($mib + (if $n == 3 then 4 else 0 end)) * 1048576)}}]}]}' ;;
  *metrics/cadvisor)
    [ -z "${NO_KUBELET:-}" ] || exit 1
    echo 'container_memory_max_usage_bytes{container="molt",id="/a",namespace="other",pod="molt-1"} 9e+09 1'
    echo "container_memory_max_usage_bytes{container=\"molt\",id=\"/b\",namespace=\"molt\",pod=\"molt-1\"} ${MOST:-2.097152e+07} 1" ;;
  */metrics.k8s.io/*) jq -n --argjson n "$(next sample)" '{timestamp: "\($n)", containers: [{name: "molt", usage: {memory: "10240Ki"}}]}' ;;
  *) echo "$all" >> "$STATE/bad"; exit 1 ;;
esac
SH
cat > "$work/bin/docker" <<'SH'
#!/usr/bin/env bash
[ "$1 $2" = "save -o" ] && [ "$4" != missing ] || exit 1
cp "$STATE/../$4.tar" "$3"
SH
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH" SAMPLE_SECONDS=1

# Each case runs on its own, all at the same time.
expect() { # CODE TEXT COMMAND...
  local code=0 want="$1" text="$2" out; shift 2
  out="$("$@" 2>&1)" || code=$?
  if [ "$code" != "$want" ] || ! grep -qF -- "$text" <<< "$out" || [ -e "$STATE/bad" ]; then
    printf 'FAILED (exit %s, not %s, or no "%s"): %s\n%s\n' "$code" "$want" "$text" "$*" "$out"; cat "$STATE/bad" 2>/dev/null; return 1
  fi
}
n=0 pids=""
run() { n=$((n + 1)); mkdir "$work/$n"; STATE="$work/$n" expect "$@" & pids="$pids $!"; }
memory() { "$here/memory.sh" --context test --seconds 4 "$@"; }
image() { "$here/image.sh" "$@"; }

run 2 "--context" "$here/memory.sh"
run 0 "ok   idle: 8.0 MiB" memory
run 0 "ok   peak: 20.0 MiB, at most 64 MiB (the kernel's" memory
MOST=1e+06 run 0 "ok   peak: 12.0 MiB" memory
IDLE=33 MOST=5e+07 run 1 "OVER idle: 33.0 MiB" memory
MOST=6.8e+07 run 1 "OVER peak: 64.8 MiB" memory
EACH=9 run 2 "at least 20 apps" memory
RESTARTS=1 run 2 "restarted" memory
INTERVAL=60 run 2 "--seconds 75" memory
NO_KUBELET=1 run 0 "ok   peak: 10.0 MiB, at most 64 MiB (highest of" memory

# The same 3 MB that can't be compressed, as a layer that is compressed already and as one that isn't.
mkdir "$work/image"
head -c 3000000 /dev/urandom > "$work/image/plain"
gzip -n -c "$work/image/plain" > "$work/image/packed"
echo '[{"Layers":["plain","packed"]}]' > "$work/image/manifest.json"
tar -cf "$work/good.tar" -C "$work/image" .
run 0 "ok   good: 6.00 MB in 2 compressed layers" image good
LIMIT_MB=5 run 1 "OVER good" image good
run 2 "ok   good" image good missing

failed=0
for pid in $pids; do wait "$pid" || failed=1; done
[ "$failed" = 0 ] && echo "ok: $n cases"
exit "$failed"
