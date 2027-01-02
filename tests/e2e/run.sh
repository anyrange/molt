#!/usr/bin/env bash
# Runs molt's two images in a throwaway K3s next to a registry that fails on demand, and removes it all
# afterwards. Needs Docker, Helm, kubectl, jq and openssl.
#
#   tests/e2e/run.sh molt:dev molt:dev-ui          KEEP=1 leaves everything running for a look around.
#
# This runs the parts `updates`, `kinds` and `page` at the same time, each in a cluster of its own. A third
# argument names a single one.
set -euo pipefail

image="${1:?usage: tests/e2e/run.sh IMAGE UI_IMAGE}"
ui_image="${2:?usage: tests/e2e/run.sh IMAGE UI_IMAGE}"
if [ -z "${3:-}" ]; then
  logs="$(mktemp -d)"; failed=0
  for part in updates kinds page; do "$0" "$1" "$2" "$part" > "$logs/$part" 2>&1 & eval "pid_$part=$!"; done
  for part in updates kinds page; do pid="pid_$part"; wait "${!pid}" || failed=1; cat "$logs/$part"; done
  rm -rf "$logs"; exit $failed
fi
part="$3"
here="$(cd "$(dirname "$0")" && pwd)"
id="molt-e2e-$$"
host=registry.molt.test
k3s=rancher/k3s:v1.36.8-k3s1
work="$(mktemp -d)"
interval=3

cleanup() {
  status=$?
  # The port-forward and the open stream.
  kill $(jobs -p) 2>/dev/null || true
  if [ $status != 0 ]; then k -n molt logs deploy/molt --tail=40 || true; fi
  if [ -n "${KEEP:-}" ]; then echo "kept: $id, KUBECONFIG=$work/kubeconfig"; return; fi
  docker rm -fv "$id-k3s" "$id-plain" "$id-registry" >/dev/null 2>&1 || true
  docker network rm "$id" >/dev/null 2>&1 || true
  docker image rm "$id" "$id:ui" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

# Always this cluster, whatever the machine's own kubeconfig says.
k() { kubectl --kubeconfig "$work/kubeconfig" --context default "$@"; }
h() { helm --kubeconfig "$work/kubeconfig" --kube-context default "$@"; }
say() { printf '\n== %s\n' "$*"; }
fail() { echo "FAILED: $*" >&2; exit 1; }
until_ok() { # SECONDS COMMAND...
  local end=$((SECONDS + $1)); shift
  until "$@" >/dev/null 2>&1; do [ $SECONDS -lt $end ] || fail "timed out: $*"; sleep 0.5; done
}
polls() { sleep $(($1 * interval + 1)); }
mode() { docker exec "$id-registry" python -c "import urllib.request as u; u.urlopen('http://localhost:9000/$1')"; }

copy() { # FROM TO: for all platforms
  docker buildx imagetools create --progress quiet -t "localhost:$port/$2" "$1" >"$work/copy.log" 2>&1 || fail "can't copy $1: $(cat "$work/copy.log")"
}
push() { copy "localhost:$port/busybox:$1" "$2:latest"; } # VERSION REPO: points the repo's `latest` at a BusyBox version
revision() { k -n "$1" get deploy app -o jsonpath='{.metadata.annotations.deployment\.kubernetes\.io/revision}'; }
saved() { k -n "$1" get deploy app -o jsonpath='{.metadata.annotations.molt/deployed}'; }
runs() { k -n "$1" logs deploy/app 2>/dev/null | grep "BusyBox v$2" >/dev/null; }
at() { [ "$(revision "$1")" = "$2" ]; }
is_at() { at "$1" "$2" || fail "$1 is at revision $(revision "$1"), not $2"; }
has_saved() { [ -n "$(saved "$1")" ]; }
# Not with -q: kubectl fails if grep stops reading before its last line.
logged() { k -n molt logs deploy/molt | grep -F "$1" >/dev/null; }
can() { k auth can-i "$@" --as=system:serviceaccount:molt:molt 2>/dev/null || true; }
expect() { local want="$1"; shift; [ "$(can "$@")" = "$want" ] || fail "can-i $* is not $want"; }
ui_on() { h upgrade molt "$here/../../chart" -n molt --reuse-values --set ui.enabled=true --set image.tag=ui >/dev/null; }
password() { k -n molt get secret molt-login -o jsonpath='{.data.password}' | base64 -d; }

# The workloads of every kind
pod_of() { # NAME, without the pods of the Deployment that shares one
  k -n kinds get pod -l "app=$1" -o json | jq -r '.items[] | select(.metadata.ownerReferences[0].kind != "ReplicaSet") | "\(.metadata.name) \(.metadata.uid)"' | sort
}
up() { k -n kinds rollout status "$1" --timeout=5s; }
noted() { k -n kinds get "$1" -o jsonpath='{.metadata.annotations.molt/deployed}' | grep -q "$2"; }
FORCED="statefulset/set statefulset/part statefulset/manual daemonset/daemon daemonset/manual-daemon"
generation() { # KIND/NAME: how often its pods changed. That of a Deployment also counts new annotations.
  case "$1" in
    deployment/*) k -n kinds get "$1" -o jsonpath='{.metadata.annotations.deployment\.kubernetes\.io/revision}' ;;
    *) k -n kinds get "$1" -o jsonpath='{.metadata.generation}' ;;
  esac
}
version_in() { k -n kinds logs "$1" -c app 2>/dev/null | grep "BusyBox v$2" >/dev/null; }
start_kinds() {
  workload set --set kind=StatefulSet --set replicas=2
  workload part --set kind=StatefulSet --set replicas=2 --set updateStrategy.rollingUpdate.partition=1
  workload manual --set kind=StatefulSet --set updateStrategy.type=OnDelete
  workload daemon --set kind=DaemonSet
  workload manual-daemon --set kind=DaemonSet --set updateStrategy.type=OnDelete
  # The same name as the StatefulSet's, and a tag that says a version.
  k -n kinds create deployment set --image="$host/public/app:latest" -- sleep 100000 >/dev/null
  workload versions --set image="$host/private/versions:1.0.0" --set pull=IfNotPresent --set policy=minor --set pullSecrets='{pull}' --set init=true --set sidecar="$host/public/app:latest"
}
wait_kinds() {
  for w in statefulset/set statefulset/part daemonset/daemon deployment/versions; do until_ok 60 up "$w"; done
  until_ok 45 k -n kinds wait pod --all --for=condition=Ready --timeout=5s
}

say "Certificates"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=molt test CA" -keyout "$work/ca.key" -out "$work/ca.crt" \
  -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=$host" -keyout "$work/server.key" -out "$work/server.csr" 2>/dev/null
openssl x509 -req -in "$work/server.csr" -CA "$work/ca.crt" -CAkey "$work/ca.key" -CAcreateserial -days 2 -out "$work/server.crt" \
  -extfile <(printf 'subjectAltName=DNS:%s\nextendedKeyUsage=serverAuth\n' "$host") 2>/dev/null
chmod 644 "$work/server.key"
cat > "$work/registries.yaml" <<YAML
configs:
  "$host": { tls: { ca_file: /etc/molt-ca.crt } }
  "$host:5443": { tls: { ca_file: /etc/molt-ca.crt } }
YAML

say "Registry and K3s"
docker network create "$id" >/dev/null
docker run -d --name "$id-plain" --network "$id" --network-alias plain -p 127.0.0.1::5000 registry:2 >/dev/null
docker run -d --name "$id-registry" --network "$id" --network-alias "$host" -v "$work:/certs:ro" \
  -v "$here/registry.py:/registry.py:ro" python:3.14-alpine python /registry.py >/dev/null
docker run -d --name "$id-k3s" --privileged --network "$id" -p 127.0.0.1::6443 --tmpfs /run --tmpfs /var/run \
  -v "$work/ca.crt:/etc/molt-ca.crt:ro" -v "$work/registries.yaml:/etc/rancher/k3s/registries.yaml:ro" \
  "$k3s" server --disable traefik,servicelb,local-storage --tls-san 127.0.0.1 >/dev/null
port="$(docker port "$id-plain" 5000 | sed 's/.*://')"
until_ok 20 curl -fs "http://localhost:$port/v2/"
for version in 1.36 1.37; do copy "mirror.gcr.io/library/busybox:$version" "busybox:$version"; done
for repo in private/app public/app basic/app kinds/app; do push 1.36 "$repo"; done
version() { copy "localhost:$port/busybox:$1" "private/versions:$2"; } # BUSYBOX_VERSION TAG
version 1.36 1.0.0

# The image under test, plus the test's certificate authority.
docker create --name "$id-copy" "$image" >/dev/null
docker cp "$id-copy:/etc/ssl/certs/ca-certificates.crt" "$work/bundle.crt"; docker rm "$id-copy" >/dev/null
chmod u+w "$work/bundle.crt"; cat "$work/ca.crt" >> "$work/bundle.crt"
platform="$(docker image inspect "$image" --format '{{.Os}}/{{.Architecture}}')"
with_ca() { printf 'FROM %s\nCOPY bundle.crt /etc/ssl/certs/ca-certificates.crt\n' "$1" | docker build -q --platform "$platform" -t "$2" -f - "$work" >/dev/null; }
with_ca "$image" "$id"
with_ca "$ui_image" "$id:ui"

until_ok 45 docker exec "$id-k3s" test -s /etc/rancher/k3s/k3s.yaml
docker exec "$id-k3s" cat /etc/rancher/k3s/k3s.yaml | sed "s#https://.*:6443#https://$(docker port "$id-k3s" 6443)#" > "$work/kubeconfig"
chmod 600 "$work/kubeconfig"
until_ok 45 k get --raw /readyz
docker save --platform "$platform" "$id" "$id:ui" | docker exec -i "$id-k3s" ctr -n k8s.io images import --platform "$platform" - >/dev/null
address="$(docker inspect "$id-registry" --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}')"
printf '%s {\n  hosts {\n    %s %s\n  }\n}\n' "$host" "$address" "$host" > "$work/molt.server"
k -n kube-system create configmap coredns-custom --from-file="$work/molt.server" >/dev/null
until_ok 30 k -n kube-system get deploy coredns
k -n kube-system rollout restart deploy coredns >/dev/null

say "Apps: two kinds of private registry, a public one, one that is off, one outside molt's namespaces, and all kinds of workloads"
for ns in private public basic off outside kinds; do k create namespace "$ns" >/dev/null; done
k -n private create secret docker-registry pull --docker-server="$host" --docker-username=user --docker-password=secret >/dev/null
k -n kinds create secret docker-registry pull --docker-server="$host" --docker-username=user --docker-password=secret >/dev/null
k -n basic create secret docker-registry pull --docker-server="https://$host:5443" --docker-username=user --docker-password=secret >/dev/null
k -n private create secret generic other --from-literal=a=b >/dev/null
app() { h upgrade --install app "$here/app" -n "$@" >/dev/null; }
workload() { h upgrade --install "$1" "$here/app" -n kinds --set image="$host/kinds/app:latest" "${@:2}" >/dev/null; } # NAME OPTIONS...
app private --set image="$host/private/app:latest" --set pullSecrets='{pull}'
app basic --set image="$host:5443/basic/app:latest" --set pullSecrets='{pull}'
app public --set image="$host/public/app:latest"
app off --set image="$host/public/app:latest" --set policy=
app outside --set image="$host/public/app:latest"
if [ "$part" != updates ]; then start_kinds; fi
for ns in private public basic off outside; do until_ok 45 runs "$ns" 1.36; done
if [ "$part" != updates ]; then wait_kinds; fi

say "molt saves the digests it finds, without a rollout"
h install molt "$here/../../chart" -n molt --create-namespace --set image.repository="docker.io/library/$id" --set image.tag=latest \
  --set interval=$interval --set 'namespaces[0].name=private,namespaces[0].pullSecrets={pull}' \
  --set 'namespaces[1].name=basic,namespaces[1].pullSecrets={pull}' --set 'namespaces[2].name=public' --set 'namespaces[3].name=off' --set 'namespaces[4].name=kinds,namespaces[4].pullSecrets={pull}' >/dev/null
for ns in private basic public; do until_ok 45 has_saved "$ns"; is_at "$ns" 1; done
if [ "$part" != updates ]; then
  for w in $FORCED; do until_ok 45 noted "$w" "kinds/app:latest@sha256"; done
  until_ok 45 noted deployment/versions "private/versions:1.0.0@sha256"
  polls 2
  for w in $FORCED deployment/versions; do [ "$(generation "$w")" = 1 ] || fail "$w was rolled out"; done
  k -n molt logs deploy/molt
fi

if [ "$part" = updates ]; then

say "A push rolls out once, with the new image"
for repo in private/app public/app basic/app; do push 1.37 "$repo"; done
for ns in private basic public; do until_ok 45 at "$ns" 2; until_ok 45 runs "$ns" 1.37; done
polls 3
for ns in private basic public; do is_at "$ns" 2; done

say "A restart of molt rolls out nothing"
k -n molt delete pod --all --wait >/dev/null
k -n molt rollout status deploy/molt --timeout=60s >/dev/null
polls 3
for ns in private basic public; do is_at "$ns" 2; done

say "An upgrade with Helm keeps what molt saved, and causes only its own rollout"
before="$(saved public)"
app public --set image="$host/public/app:latest" --set note=two
until_ok 30 at public 3
polls 3
is_at public 3
[ "$(saved public)" = "$before" ] || fail "the saved digest changed"

say "Registry errors roll out nothing, and the missed push rolls out once afterwards"
mode drop
push 1.36 public/app
quiet() { # MODE MESSAGE: molt meets the error for the last app it looks at, and does nothing
  mode "$1"
  until_ok 45 logged "public/app: $2"
  is_at private 2; is_at basic 2; is_at public 3
}
quiet drop "HEAD https://$host/v2/public/app/manifests/latest: t"
quiet error "HEAD https://$host/v2/public/app/manifests/latest: HTTP 503"
quiet nodigest "https://$host/v2/public/app/manifests/latest: the registry sent no valid digest"
mode ok
until_ok 45 at public 4
until_ok 45 runs public 1.36
polls 3
is_at public 4; is_at private 2; is_at basic 2

say "molt left the others alone"
for ns in off outside; do is_at "$ns" 1; [ -z "$(saved "$ns")" ] || fail "$ns was touched"; done

say "Permissions"
expect yes list deployments.apps -n private
expect yes patch deployments.apps -n private
for kind in statefulsets daemonsets; do expect yes list "$kind.apps" -n private; expect yes patch "$kind.apps" -n private; done
expect yes get secret/pull -n private
for no in "get secret/other -n private" "list secrets -n private" "get secret/pull -n public" "delete deployments.apps -n private" \
  "create deployments.apps -n private" "list deployments.apps -n outside" "patch deployments.apps -n molt" "get secrets -A" "list pods -n private" "list services -n private" "list ingresses.networking.k8s.io -n private" "delete statefulsets.apps -n private" "list controllerrevisions.apps -n private"; do expect no $no; done

elif [ "$part" = kinds ]; then

say "StatefulSets and DaemonSets roll out as their strategy says"
for w in set part manual daemon manual-daemon; do pod_of "$w" > "$work/$w.before"; done
push 1.37 kinds/app
for w in $FORCED; do until_ok 45 eval "[ \"\$(generation $w)\" = 2 ]"; done
for pod in set-0 set-1 part-1; do until_ok 60 version_in "$pod" 1.37; done
until_ok 60 up daemonset/daemon
polls 2
for w in $FORCED; do [ "$(generation "$w")" = 2 ] || fail "$w rolled out more than once"; done
for w in manual manual-daemon; do [ "$(pod_of "$w")" = "$(cat "$work/$w.before")" ] || fail "$w lost a pod that OnDelete keeps"; done
[ "$(pod_of part | head -1)" = "$(head -1 "$work/part.before")" ] || fail "the partition didn't keep part-0"
for w in set daemon; do ! pod_of "$w" | grep -qFf "$work/$w.before" || fail "$w kept an old pod"; done
k -n kinds delete pod manual-0 --wait >/dev/null
until_ok 45 version_in manual-0 1.37

say "A policy moves to the newest version that it allows, and changes nothing else"
image_of() { k -n kinds get deployment versions -o jsonpath="{.spec.template.spec.$1}"; }
before="$(k -n kinds get deployment versions -o json | jq -S '.spec | del(.template.metadata.annotations)')"
# 1.9.0 comes last, so that a poll in between doesn't make two rollouts.
version 1.37 2.0.0; version 1.37 1.11.0-rc.1; version 1.37 1.11.0-alpine; version 1.37 1.10.0; version 1.37 1.9.0
until_ok 45 eval "[ \"\$(image_of 'containers[1].image')\" = $host/private/versions:1.10.0 ]"
until_ok 60 up deployment/versions
polls 2
after="$(k -n kinds get deployment versions -o json | jq -S '.spec | del(.template.metadata.annotations)')"
[ "$after" = "$(sed 's#private/versions:1.0.0#private/versions:1.10.0#' <<<"$before")" ] || { diff <(echo "$before") <(echo "$after") || true; fail "something else changed"; }
[ "$(image_of 'initContainers[0].image')" = "$host/private/versions:1.10.0" ] || fail "the init container has another version"
noted deployment/versions "$host/private/versions:1.10.0@sha256:[0-9a-f]*$" || fail "the version isn't saved"
k -n molt logs deploy/molt | grep "kinds/"
[ "$(generation deployment/set)" = 1 ] && ! noted deployment/set . || fail "the other one with the same name was touched"

say "A restart of molt changes none of them"
k -n molt delete pod --all --wait >/dev/null
k -n molt rollout status deploy/molt --timeout=60s >/dev/null
polls 3
for w in $FORCED deployment/versions; do [ "$(generation "$w")" = 2 ] || fail "$w was rolled out"; done

say "A pause holds both the version and pin until the next check after resume"
k -n kinds annotate deployment versions molt/paused=true molt/pin=true
version 1.36 1.12.0
polls 2
[ "$(image_of 'containers[1].image')" = "$host/private/versions:1.10.0" ] || fail "paused app changed"
k -n kinds annotate deployment versions molt/paused-
pinned() { image_of 'containers[1].image' | grep -Eq "^$host/private/versions:1.12.0@sha256:[0-9a-f]{64}$"; }
until_ok 45 pinned
until_ok 60 up deployment/versions
[ "$(image_of 'initContainers[0].image')" = "$(image_of 'containers[1].image')" ] || fail "init and app pins differ"
k -n kinds get deployment versions -o json | jq -e '.metadata.annotations["molt/previous"] | contains("1.10.0@sha256:")' >/dev/null
version 1.37 1.13.0
next_pin() { image_of 'containers[1].image' | grep -Eq "^$host/private/versions:1.13.0@sha256:[0-9a-f]{64}$"; }
until_ok 45 next_pin
until_ok 60 up deployment/versions

else

say "The webhook makes molt look at once, but only with its token"
! k -n molt get service,secret -o name | grep -v helm || fail "there is a Service or a Secret"
! h upgrade molt "$here/../../chart" -n molt --reuse-values --set webhook.enabled=true >/dev/null 2>&1 || fail "the webhook needs no secret"
token="$(openssl rand -hex 24)"
k -n molt create secret generic hook --from-literal=token="$token" >/dev/null
h upgrade molt "$here/../../chart" -n molt --reuse-values --set webhook.enabled=true,webhook.existingSecret=hook --set interval=3600 >/dev/null
k -n molt rollout status deploy/molt --timeout=60s >/dev/null
until_ok 15 logged "the webhook is on port 8081"
k -n molt get service -o name | grep -qx service/molt-webhook || fail "the webhook has no Service"
hook() { # TOKEN: through the Service, from another pod
  k -n public exec deploy/app -- sh -c "wget -S -O /dev/null -T 5 --header 'Authorization: Bearer $1' --post-data '{}' http://molt-webhook.molt.svc:8081/webhook 2>&1" | sed -n 's/.*HTTP\/1.1 \([0-9]*\).*/\1/p' | tail -1
}
sleep 2 # The poll at the start is over.
was="$(revision public)"
push 1.37 public/app
sleep 5
[ "$(hook wrong)" = 401 ] || fail "a wrong token is fine"
sleep 2
is_at public "$was"
[ "$(hook "$token")" = 202 ] || fail "the token is refused"
until_ok 10 at public $((was + 1))
until_ok 45 runs public 1.37
logged "someone asked for a check" || fail "the log says nothing"
! logged "$token" || fail "the log has the token"
push 1.36 public/app
sleep 2
[ "$(hook "$token")" = 202 ] || fail "the token is refused"
until_ok 45 at public $((was + 2))
until_ok 45 runs public 1.36
h upgrade molt "$here/../../chart" -n molt --reuse-values --set interval=$interval >/dev/null
k -n molt rollout status deploy/molt --timeout=60s >/dev/null

say "Without the page there is no port, and with it only for this machine"
page=""
forward() { # Sets `page` to where the running molt pod's port is on this machine.
  : > "$work/forward.log"
  k -n molt port-forward deploy/molt :8080 > "$work/forward.log" 2>&1 &
  until_ok 15 grep -q "Forwarding from 127" "$work/forward.log"
  page="http://localhost:$(sed -n 's/^Forwarding from 127.0.0.1:\([0-9]*\).*/\1/p' "$work/forward.log")"
}
forward
! curl -fs -m 5 "$page/" >/dev/null || fail "something answers"
! docker run --rm -e MOLT_UI_PORT=8080 "$image" > "$work/plain.log" 2>&1 || fail "molt without the page doesn't mind being asked for it"
grep -q "comes without the page" "$work/plain.log" || fail "it doesn't say why"
ui_on
k -n molt rollout status deploy/molt --timeout=60s >/dev/null
forward
code() { curl -s -m 5 -o /dev/null -w '%{http_code}' -b "$work/cookies" "$@" || true; }
touch "$work/cookies"
answers() { [ "$(code "$page/")" = "$1" ]; }
until_ok 15 answers 401

say "Only the generated password opens the page, and an upgrade keeps it"
secret="$(password)"
[ ${#secret} = 24 ] || fail "there is no good password"
ui_on
[ "$(password)" = "$secret" ] || fail "the password changed"
! curl -s "$page/" | grep -q public || fail "the page shows something without a login"
curl -s "$page/" > "$work/login"
grep -q "kubectl -n molt get secret molt-login " "$work/login" || fail "the login doesn't say where the password is"
! grep -qF "$secret" "$work/login" || fail "the login has the password"
log_in() { code "$page/login" -c "$work/cookies" --data-urlencode username=admin --data-urlencode "password=$1"; }
[ "$(log_in wrong)" = 401 ] || fail "a wrong password is fine"
[ "$(log_in "$secret")" = 303 ] || fail "the password is refused"
answers 200 || fail "the login doesn't hold"
curl -fsS -b "$work/cookies" "$page/settings" > "$work/settings"
grep -q 'Appearance' "$work/settings" || fail "Settings lacks appearance"
curl -fsS -b "$work/cookies" "$page/profile" > "$work/profile"
grep -q 'Log out' "$work/profile" || fail "the profile lacks logout"
# A list is all that the page may read, which is enough for the manifest of one object.
for item in deployment~app service~app ingress~app; do
  until_ok 15 curl -fsS -b "$work/cookies" -o "$work/object" "$page/object/public/$item"
  jq -e '.text | contains("name: app") and (contains("managedFields") | not)' "$work/object" >/dev/null || fail "$item has no manifest"
done
[ "$(code -b "$work/cookies" "$page/object/public/secret~app")" = 404 ] || fail "the page reads more than it shows"
[ "$(curl -s -o /dev/null -w '%{http_code}' "$page/object/public/deployment~app")" = 401 ] || fail "a manifest needs no login"
! logged "$secret" || fail "the log has the password"
[ "$(code -H "Host: evil.example" "$page/")" = 403 ] || fail "another name is answered"
[ "$(code "$page/assets/page.wasm")" = 200 ] || fail "the page has no WebAssembly"
for font in font-text font-mono; do [ "$(code "$page/assets/$font.woff2")" = 200 ] || fail "the page has no $font"; done
ip="$(k -n molt get pod -l app.kubernetes.io/name=molt -o jsonpath='{.items[0].status.podIP}')"
! docker exec "$id-k3s" wget -q -T 3 -O /dev/null "http://$ip:8080/" 2>/dev/null || fail "the page is open to the cluster"
expect yes list pods -n private
expect yes list replicasets.apps -n private
expect yes list services -n private
expect yes list ingresses.networking.k8s.io -n private
expect yes list events -n private
for no in "delete pods -n private" "get pods -n private" "list pods -n outside" "list secrets -n private" "watch pods -n private" "create pods/exec -n private"; do expect no $no; done

say "With a host, the page also has that name, and no other"
! k -n molt get ingress -o name | grep . || fail "there is an Ingress"
h upgrade molt "$here/../../chart" -n molt --reuse-values --set ui.host=molt.example >/dev/null
k -n molt rollout status deploy/molt --timeout=60s >/dev/null
[ "$(k -n molt get ingress molt -o jsonpath='{.spec.rules[0].host}')" = molt.example ] || fail "there is no Ingress"
ip="$(k -n molt get service molt -o jsonpath='{.spec.clusterIP}')"
inside() { # HOST STATUS, from outside molt's pod; wget fails on both
  local said; said="$(docker exec "$id-k3s" wget -S -T 3 -O /dev/null --header "Host: $1" "http://$ip:8080/" 2>&1 || true)"
  grep -q "HTTP/1.1 $2" <<<"$said"
}
until_ok 15 inside molt.example 401
inside evil.example 403 || fail "another name is answered"
h upgrade molt "$here/../../chart" -n molt --reuse-values --set ui.host= >/dev/null
k -n molt rollout status deploy/molt --timeout=60s >/dev/null
forward
until_ok 15 answers 401
[ "$(log_in "$secret")" = 303 ] || fail "the password is refused"

say "The page shows a rollout and a registry error while they happen"
push 1.37 kinds/app
for pod in set-0 set-1 part-1; do until_ok 60 version_in "$pod" 1.37; done
until_ok 60 up daemonset/daemon
curl -sN -b "$work/cookies" "$page/live" > "$work/live" &
shown() { grep -q "$1" "$work/live"; }
until_ok 15 shown '"loaded":true'
# This cluster has no Gateway API, which must not get in the way.
shown '"services":\[{"name":"app","reach":"ClusterIP","ports":\[80\]' || fail "the page has no Service"
shown '"ways":\[{"host":"app.example","path":"/","service":"app"}\]' || fail "the page has no Ingress"
before="$(saved public)"
push 1.37 public/app
until_ok 45 at public 4
until_ok 45 runs public 1.37
new="$(saved public)"; new="${new#*@}"
[ "$before" != "$(saved public)" ] || fail "the saved digest is the same"
until_ok 15 shown "\"revision\":4,\"at\":[0-9]*,\"by_molt\":true,\"restarted\":false,\"images\":\[{\"image\":\"$host/public/app:latest\",\"digest\":\"$new\""
# What the new pod says that it runs, and not only what molt asked for.
until_ok 15 shown "\"digest\":\"$new\",\"status\":\"Running\""
# Keys can move when the board gains fields. Check the values on the same object.
on_board() { grep '"loaded":true' "$work/live" | tail -1 | sed 's/^data: //' | jq -e "$1" >/dev/null; }
until_ok 15 on_board 'any(.apps[]; .space=="kinds" and .kind=="StatefulSet" and .name=="part" and .policy=="force" and .ready==2 and .wanted==2 and .held==1 and .hold=="partition 1")'
until_ok 15 on_board 'any(.apps[]; .space=="kinds" and .kind=="DaemonSet" and .name=="manual-daemon")'
real_pods() { for w in set part manual daemon manual-daemon versions; do k -n kinds get pod -l "app=$w" -o json; done | jq -r '.items[] | select(.metadata.ownerReferences[0].name | startswith("set-") | not) | .metadata.name' | sort; }
page_pods() { grep '"loaded":true' "$work/live" | tail -1 | sed 's/^data: //' | jq -r '.apps[] | select(.space == "kinds") | .rollouts[].pods[].name' | sort; }
all_pods() { [ "$(real_pods | grep -c .)" = 8 ] && [ "$(real_pods)" = "$(page_pods)" ]; }
until_ok 15 all_pods
[ "$(hook "$token")" = 202 ] || fail "there is no webhook next to the page"
[ "$(code "$page/apps/public/app/app")" = 200 ] || fail "a box of the tree has no page"
mode error
until_ok 45 shown "manifests/latest: HTTP 503"
mode ok
[ "$(code -X POST "$page/logout")" = 303 ] && answers 401 || fail "there is no way out"
[ "$(code "$page/settings")" = 401 ] || fail "Settings still works after logout"
until_ok 15 shown "^event: out"
! grep -qE "secret|dXNlcjpzZWNyZXQ=|$secret" "$work/live" || fail "the page shows a login"

say "SIGTERM stops molt at once, with someone looking at the page"
pod="$(k -n molt get pod -o name)"
start=$SECONDS; k -n molt delete "$pod" --wait >/dev/null
[ $((SECONDS - start)) -lt 10 ] || fail "took $((SECONDS - start)) s"

fi

say "Passed: $part"
