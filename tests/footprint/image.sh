#!/usr/bin/env bash
# Adds up the compressed layers of local images, which is what a node downloads. Needs Docker and jq.
#
#   tests/footprint/image.sh molt:dev molt:dev-ui          LIMIT_MB=20 is the most that each may have.
#
# Exits with 1 if an image is too big, and with 2 if it can't be measured.
set -euo pipefail

limit=$((${LIMIT_MB:-20} * 1000 * 1000))
[ $# -gt 0 ] || { echo "usage: tests/footprint/image.sh IMAGE..." >&2; exit 2; }
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Docker keeps layers compressed or not, depending on its image store.
size() { # FILE
  case "$(od -An -tx1 -N4 "$1" | tr -d ' \n')" in
    1f8b* | 28b52ffd) wc -c < "$1" ;;
    *) gzip -6 -n -c "$1" | wc -c ;;
  esac
}
measure() { # IMAGE DIRECTORY
  local total=0 count=0 layer bytes
  mkdir "$2"
  docker save -o "$2.tar" "$1" && tar -xf "$2.tar" -C "$2" || return 2
  jq -er '.[0].Layers[]' "$2/manifest.json" > "$2.layers" || return 2
  while read -r layer; do
    bytes="$(size "$2/$layer")" || return 2
    total=$((total + bytes)); count=$((count + 1))
  done < "$2.layers"
  awk -v n="$1" -v t="$total" -v c="$count" -v l="$limit" \
    'BEGIN { printf "%-4s %s: %.2f MB in %d compressed layers, at most %.0f MB\n", (t <= l ? "ok" : "OVER"), n, t / 1e6, c, l / 1e6 }'
  [ "$total" -le "$limit" ]
}

n=0 pids=""
for image in "$@"; do n=$((n + 1)); measure "$image" "$work/$n" & pids="$pids $!"; done
worst=0
for pid in $pids; do code=0; wait "$pid" || code=$?; [ "$code" -le "$worst" ] || worst=$code; done
exit "$worst"
