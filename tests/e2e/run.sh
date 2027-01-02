#!/usr/bin/env bash
# Runs molt's two images in a throwaway K3s next to a registry that fails on demand, and removes it all
# afterwards. Needs Docker, Helm, kubectl and openssl.
#
#   tests/e2e/run.sh molt:dev molt:dev-ui          KEEP=1 leaves everything running for a look around.
set -euo pipefail

image="${1:?usage: tests/e2e/run.sh IMAGE UI_IMAGE}"
ui_image="${2:?usage: tests/e2e/run.sh IMAGE UI_IMAGE}"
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
runs() { k -n "$1" logs deploy/app 2>/dev/null | grep -q "BusyBox v$2"; }
at() { [ "$(revision "$1")" = "$2" ]; }
is_at() { at "$1" "$2" || fail "$1 is at revision $(revision "$1"), not $2"; }
has_saved() { [ -n "$(saved "$1")" ]; }
logged() { k -n molt logs deploy/molt | grep -qF "$1"; }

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
for repo in private/app public/app basic/app; do push 1.36 "$repo"; done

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

say "Apps: two kinds of private registry, a public one, one that is off, one outside molt's namespaces"
for ns in private public basic off outside; do k create namespace "$ns" >/dev/null; done
k -n private create secret docker-registry pull --docker-server="$host" --docker-username=user --docker-password=secret >/dev/null
k -n basic create secret docker-registry pull --docker-server="https://$host:5443" --docker-username=user --docker-password=secret >/dev/null
k -n private create secret generic other --from-literal=a=b >/dev/null
app() { h upgrade --install app "$here/app" -n "$@" >/dev/null; }
app private --set image="$host/private/app:latest" --set pullSecrets='{pull}'
app basic --set image="$host:5443/basic/app:latest" --set pullSecrets='{pull}'
app public --set image="$host/public/app:latest"
app off --set image="$host/public/app:latest" --set policy=
app outside --set image="$host/public/app:latest"
for ns in private public basic off outside; do until_ok 45 runs "$ns" 1.36; done

say "molt saves the digests it finds, without a rollout"
h install molt "$here/../../chart" -n molt --create-namespace --set image.repository="docker.io/library/$id" --set image.tag=latest \
  --set interval=$interval --set 'namespaces[0].name=private,namespaces[0].pullSecrets={pull}' \
  --set 'namespaces[1].name=basic,namespaces[1].pullSecrets={pull}' --set 'namespaces[2].name=public' --set 'namespaces[3].name=off' >/dev/null
for ns in private basic public; do until_ok 45 has_saved "$ns"; is_at "$ns" 1; done
k -n molt logs deploy/molt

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
can() { k auth can-i "$@" --as=system:serviceaccount:molt:molt 2>/dev/null || true; }
expect() { local want="$1"; shift; [ "$(can "$@")" = "$want" ] || fail "can-i $* is not $want"; }
expect yes list deployments.apps -n private
expect yes patch deployments.apps -n private
expect yes get secret/pull -n private
for no in "get secret/other -n private" "list secrets -n private" "get secret/pull -n public" "delete deployments.apps -n private" \
  "create deployments.apps -n private" "list deployments.apps -n outside" "patch deployments.apps -n molt" "get secrets -A" "list pods -n private" "list services -n private" "list ingresses.networking.k8s.io -n private"; do expect no $no; done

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
! k -n molt get service,secret -o name | grep -v helm || fail "there is a Service or a Secret"
! docker run --rm -e MOLT_UI_PORT=8080 "$image" > "$work/plain.log" 2>&1 || fail "molt without the page doesn't mind being asked for it"
grep -q "comes without the page" "$work/plain.log" || fail "it doesn't say why"
ui_on() { h upgrade molt "$here/../../chart" -n molt --reuse-values --set ui.enabled=true --set image.tag=ui >/dev/null; }
password() { k -n molt get secret molt-login -o jsonpath='{.data.password}' | base64 -d; }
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
! k -n molt logs deploy/molt | grep -qF "$secret" || fail "the log has the password"
[ "$(code -H "Host: evil.example" "$page/")" = 403 ] || fail "another name is answered"
[ "$(code "$page/assets/page.wasm")" = 200 ] || fail "the page has no WebAssembly"
for font in font-text font-mono; do [ "$(code "$page/assets/$font.woff2")" = 200 ] || fail "the page has no $font"; done
ip="$(k -n molt get pod -l app.kubernetes.io/name=molt -o jsonpath='{.items[0].status.podIP}')"
! docker exec "$id-k3s" wget -q -T 3 -O /dev/null "http://$ip:8080/" 2>/dev/null || fail "the page is open to the cluster"
expect yes list pods -n private
expect yes list replicasets.apps -n private
expect yes list services -n private
expect yes list ingresses.networking.k8s.io -n private
for no in "get pods -n private" "list pods -n outside" "list secrets -n private" "watch pods -n private" "create pods/exec -n private"; do expect no $no; done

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
curl -sN -b "$work/cookies" "$page/live" > "$work/live" &
shown() { grep -q "$1" "$work/live"; }
until_ok 15 shown '"loaded":true'
# This cluster has no Gateway API, which must not get in the way.
shown '"services":\[{"name":"app","reach":"ClusterIP","ports":\[80\]' || fail "the page has no Service"
shown '"ways":\[{"host":"app.example","path":"/","service":"app"}\]' || fail "the page has no Ingress"
before="$(saved public)"
push 1.37 public/app
until_ok 45 at public 5
until_ok 45 runs public 1.37
new="$(saved public)"; new="${new#*@}"
[ "$before" != "$(saved public)" ] || fail "the saved digest is the same"
until_ok 15 shown "\"revision\":5,\"at\":[0-9]*,\"by_molt\":true,\"images\":\[{\"image\":\"$host/public/app:latest\",\"digest\":\"$new\""
# What the new pod says that it runs, and not only what molt asked for.
until_ok 15 shown "\"digest\":\"$new\",\"status\":\"Running\""
[ "$(code "$page/apps/public/app/app")" = 200 ] || fail "a box of the tree has no page"
mode error
until_ok 45 shown "manifests/latest: HTTP 503"
mode ok
[ "$(code -X POST "$page/logout")" = 303 ] && answers 401 || fail "there is no way out"
until_ok 15 shown "^event: out"
! grep -qE "secret|dXNlcjpzZWNyZXQ=|$secret" "$work/live" || fail "the page shows a login"

say "SIGTERM stops molt at once, with someone looking at the page"
pod="$(k -n molt get pod -o name)"
start=$SECONDS; k -n molt delete "$pod" --wait >/dev/null
[ $((SECONDS - start)) -lt 10 ] || fail "took $((SECONDS - start)) s"

say "Passed"
