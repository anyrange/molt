#!/usr/bin/env bash
# Measures the memory of a molt that already runs, while it does its usual polls. It only ever reads: it
# deploys nothing, and doesn't call the webhook, as a check can roll out apps. Needs kubectl and jq.
#
#   tests/footprint/memory.sh --context CONTEXT [--namespace molt] [--pod NAME] [--seconds 75]
#
# Idle is the median of the samples, and the peak is the most since the container started, if the kubelet
# tells, or else the highest sample. Exits with 1 if that is over a target, and with 2 if the numbers
# prove nothing: too few apps or resources, no whole interval between polls, or a restart.
set -euo pipefail

IDLE_MIB=32 PEAK_MIB=64 APPS=20 RESOURCES=200
context="" space=molt pod="" seconds=75 every="${SAMPLE_SECONDS:-5}"
stop() { echo "can't tell: $*" >&2; exit 2; }
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || stop "$1 needs a value"
  case "$1" in
    --context) context="$2" ;;
    --namespace) space="$2" ;;
    --pod) pod="$2" ;;
    --seconds) seconds="$2" ;;
    *) stop "unknown option $1" ;;
  esac
  shift 2
done
# Never the current context, which may be any cluster.
[ -n "$context" ] || stop "name the cluster with --context"
case "$seconds" in '' | *[!0-9]*) stop "--seconds must be a number" ;; esac

# The only way to the cluster, and it can't change anything.
get() { kubectl --context "$context" --request-timeout=10s get "$@"; }

if [ -z "$pod" ]; then
  pod="$(get pod -n "$space" -l app.kubernetes.io/name=molt -o name)" || stop "can't list pods in $space"
  [ "$(printf '%s\n' "$pod" | grep -c .)" = 1 ] || stop "there isn't exactly one molt pod in $space: name it with --pod"
  pod="${pod#pod/}"
fi
about="$(get pod "$pod" -n "$space" -o json)" || stop "can't read the pod $space/$pod"
field() { jq -r "$1" <<< "$about"; }
alive() { jq -r '[.metadata.uid, (.status.containerStatuses[]? | select(.name == "molt") | .restartCount, .state.running.startedAt)] | join(" ")'; }
before="$(alive <<< "$about")"
node="$(field .spec.nodeName)"
env_of() { field ".spec.containers[] | select(.name == \"molt\") | .env[]? | select(.name == \"$1\") | .value"; }
interval="$(env_of MOLT_INTERVAL)"; interval="${interval:-60}"
spaces="$(env_of MOLT_NAMESPACES)"
[ -n "$spaces" ] || stop "$space/$pod has no MOLT_NAMESPACES"
[ "$seconds" -ge "$interval" ] || stop "molt polls every $interval s, so a whole poll needs --seconds $((interval + 15))"

apps=0 resources=0
for s in $(tr ',' ' ' <<< "$spaces"); do
  n="$(get deployments,statefulsets,daemonsets -n "$s" -o json | jq '[.items[] | select(.metadata.annotations["molt/policy"] or .metadata.annotations["molt/source"])] | length')" || stop "can't list the workloads in $s"
  apps=$((apps + n))
  # What molt's page reads. Not every cluster has HTTPRoutes.
  n="$(get deployments,statefulsets,daemonsets,replicasets,controllerrevisions,pods,services,ingresses,configmaps -n "$s" -o name | grep -c . || true)"
  routes="$(get httproutes.gateway.networking.k8s.io -n "$s" -o name 2>/dev/null | grep -c . || true)"
  resources=$((resources + n + routes))
done
echo "$space/$pod on $context: $(field '.spec.containers[] | select(.name == "molt") | .image')"
echo "follows $apps apps among $resources resources, and polls every $interval s"

# Each prints `TIME BYTES` of the working set, which is what Kubernetes counts against the limit.
from_kubelet() {
  get --raw "/api/v1/nodes/$node/proxy/stats/summary" | jq -er --arg s "$space" --arg p "$pod" \
    '.pods[] | select(.podRef.namespace == $s and .podRef.name == $p) | .containers[] | select(.name == "molt") | "\(.memory.time) \(.memory.workingSetBytes)"'
}
from_metrics() {
  get --raw "/apis/metrics.k8s.io/v1beta1/namespaces/$space/pods/$pod" | jq -er '
    def bytes: capture("^(?<n>[0-9]+)(?<u>Ki|Mi|Gi)?$") | (.n | tonumber) * ({Ki: 1024, Mi: 1048576, Gi: 1073741824}[.u // ""] // 1);
    .timestamp as $t | .containers[] | select(.name == "molt") | "\($t) \(.usage.memory | bytes)"'
}
# The kernel's own high-water mark, which misses nothing between two samples, and counts cached files too.
high_water() {
  get --raw "/api/v1/nodes/$node/proxy/metrics/cadvisor" | awk -v s="namespace=\"$space\"" -v p="pod=\"$pod\"" '
    /^container_memory_max_usage_bytes\{/ && index($0, s) && index($0, p) && /[{,]container="molt"/ {
      sub(/^[^}]*\} /, ""); if ($1 + 0 > most) most = $1 + 0 }
    END { if (most > 0) printf "%.0f\n", most; else exit 1 }'
}
if from_kubelet >/dev/null 2>&1; then source=from_kubelet
elif from_metrics >/dev/null 2>&1; then source=from_metrics
else stop "neither the kubelet on $node (get nodes/proxy) nor metrics-server gives the pod's memory"; fi

echo "samples for $seconds s"
samples="" end=$((SECONDS + seconds))
while :; do
  one="$($source 2>/dev/null)" && samples="$samples$one"$'\n'
  [ $((SECONDS + every)) -le "$end" ] || break
  sleep "$every"
done
after="$(get pod "$pod" -n "$space" -o json | alive)" || stop "the pod is gone"
[ "$before" = "$after" ] || stop "molt restarted meanwhile"

# The kubelet and metrics-server measure less often than this asks, so the same one comes more than once.
values="$(printf '%s' "$samples" | sort -u | awk '{ print $2 }' | sort -n)"
count="$(printf '%s\n' "$values" | grep -c . || true)"
[ "$count" -ge 3 ] || stop "only $count different samples: try more --seconds"
idle="$(sed -n "$(((count + 1) / 2))p" <<< "$values")"
peak="$(tail -1 <<< "$values")" how="highest of $count samples, which can miss a short peak"
if most="$(high_water 2>/dev/null)"; then
  how="the kernel's, since the container started"
  [ "$most" -lt "$peak" ] && how="highest of $count samples" || peak="$most"
fi

over=0
judge() { # NAME BYTES MIB HOW
  local word=ok
  [ "$2" -le $(($3 * 1048576)) ] || { word=OVER; over=1; }
  awk -v w="$word" -v n="$1" -v b="$2" -v m="$3" -v h="$4" 'BEGIN { printf "%-4s %s: %.1f MiB, at most %d MiB (%s)\n", w, n, b / 1048576, m, h }'
}
judge idle "$idle" "$IDLE_MIB" "median of $count samples"
judge peak "$peak" "$PEAK_MIB" "$how"
[ "$over" = 0 ] || exit 1
[ "$apps" -ge "$APPS" ] && [ "$resources" -ge "$RESOURCES" ] || stop "the targets are for at least $APPS apps and $RESOURCES resources"
