#!/usr/bin/env bash
# Exercise the compiled controller with an isolated K3s API and simulated GitHub.
# No host Kubernetes credentials, external repositories or image pushes.
# UI=1 expects the UI image and also exercises login and protected sync/pause.
# SCALE=1 switches to 20 applications and samples memory with no active viewer.
set -euo pipefail
image="${1:?usage: git.sh IMAGE}"
here="$(cd "$(dirname "$0")" && pwd)"
id="molt-git-$$"
work="$(mktemp -d)"
cleanup() {
  if [ "$?" != 0 ]; then
    docker logs "$id" --tail 15 || true
    docker logs "$id-git" --tail 8 || true
    k get cm molt-sync-shop -o json | jq '.data | del(.inventory)' || true
  fi
  docker rm -fv "$id" "$id-api" "$id-git" >/dev/null 2>&1 || true
  docker network rm "$id" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT
k() { docker exec -i "$id-api" kubectl -n default "$@"; }
until_ok() {
  local end=$((SECONDS+60))
  until "$@" >/dev/null 2>&1; do
    if ((SECONDS >= end)); then echo "timeout: $*"; return 1; fi
    sleep 1
  done
}
mkdir "$work/fixture" "$work/account"
cd "$work/fixture"
sources='[{"name":"shop","namespace":"default","repo":"org/shop","path":"prod","existingSecret":"test","prune":true}]'
if [ "${SCALE:-0}" = 1 ]; then
  sources="$(jq -nc '[range(20) | {name:"app-\(.)",namespace:"default",repo:"org/app-\(.)",path:"prod",existingSecret:"test",prune:false}]')"
fi
jq -n --argjson sources "$sources" '{namespaces:[{name:"default"}], sources:$sources}' > ../values.json
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=test-ca -keyout ../ca.key -out ../ca.crt -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj /CN=api.github.com -keyout server.key -out server.csr 2>/dev/null
openssl x509 -req -in server.csr -CA ../ca.crt -CAkey ../ca.key -CAcreateserial -days 1 -out server.crt \
  -extfile <(printf 'subjectAltName=DNS:api.github.com\nextendedKeyUsage=serverAuth\n') 2>/dev/null
echo a > version
cat > a <<'YAML'
apiVersion: v1
kind: ConfigMap
metadata: {name: settings}
data: {mode: "safe"}
---
apiVersion: v1
kind: ConfigMap
metadata: {name: old}
YAML
cat > b <<'YAML'
apiVersion: v1
kind: ConfigMap
metadata: {name: settings}
data: {mode: "new"}
YAML
echo '---' > c
cat > workload <<'YAML'
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  annotations:
    molt/policy: minor
    molt/image-owner: registry
spec:
  replicas: 0
  selector: {matchLabels: {app: web}}
  template:
    metadata: {labels: {app: web}}
    spec:
      containers: [{name: web, image: 'example.org/web:stable'}]
YAML
cat workload >> a
cat workload >> b
if [ "${SCALE:-0}" = 1 ]; then
  cat > a <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: APPNAME}
spec:
  replicas: 0
  selector: {matchLabels: {app: APPNAME}}
  template:
    metadata: {labels: {app: APPNAME}}
    spec:
      containers: [{name: web, image: "example.org/app:1.2.3"}]
YAML
  for i in {1..9}; do
    printf '%s\n' --- 'apiVersion: v1' 'kind: ConfigMap' "metadata: {name: APPNAME-$i}" 'data: {mode: "safe"}' >> a
  done
fi
docker network create "$id" >/dev/null
docker run -d --name "$id-git" --network "$id" --network-alias api.github.com -v "$work/fixture:/fixture:ro" -v "$here/github.py:/test.py:ro" python:3.14-alpine python /test.py >/dev/null
docker run -d --name "$id-api" --network "$id" --privileged --tmpfs /run --tmpfs /var/run \
  "${K3S_IMAGE:-rancher/k3s:v1.36.2-k3s1}" server --disable-agent --disable traefik,servicelb,local-storage,metrics-server,coredns --tls-san "$id-api" >/dev/null
until_ok k get --raw /readyz
helm template molt "$here/../../chart" -s templates/serviceaccount.yaml -s templates/rbac.yaml -s templates/sources.yaml $([ "${UI:-0}" = 1 ] && echo -s templates/repositories.yaml) \
  --set ui.enabled="$([ "${UI:-0}" = 1 ] && echo true || echo false)" --set ui.controls="$([ "${UI:-0}" = 1 ] && echo true || echo false)" --set ui.repositories="$([ "${UI:-0}" = 1 ] && echo true || echo false)" -f ../values.json | k apply -f -
k create token molt > ../account/token
docker exec "$id-api" cat /var/lib/rancher/k3s/server/tls/server-ca.crt > ../account/ca.crt
chmod 644 ../account/* ../ca.crt
run() {
  docker run -d --name "$id" --network "$id" --read-only --memory 64m \
    -v "$work/account:/var/run/secrets/kubernetes.io/serviceaccount:ro" \
    -v "$work/ca.crt:/etc/ssl/certs/ca-certificates.crt:ro" \
    -e KUBERNETES_SERVICE_HOST="$id-api" -e KUBERNETES_SERVICE_PORT=6443 -e MOLT_INTERVAL="${2:-2}" -e MOLT_NAMESPACES=default \
    --env-file ../tokens -e MOLT_SOURCES="$(jq -c --argjson heal "$1" 'map(. + {selfHeal:$heal})' <<< "$sources")" "$image" >/dev/null
}
state() { [ "$(k get cm molt-sync-shop -o jsonpath='{.data.state}')" = "$1" ]; }
value() { [ "$(k get cm settings -o jsonpath='{.data.mode}')" = "$1" ]; }
for i in {0..19}; do echo "MOLT_GIT_TOKEN_$i=test"; done > ../tokens
if [ "${UI:-0}" = 1 ]; then
  echo "MOLT_UI_PASSWORD=testonly-password" >> ../tokens
  echo "MOLT_UI_CONTROLS=true" >> ../tokens
  echo "MOLT_UI_REPOSITORIES=default/molt-repositories" >> ../tokens
fi
run false
if [ "${SCALE:-0}" = 1 ]; then
  synced() { k get cm -o json | jq -e '[.items[] | select(.data.state == "Synced")] | length == 20'; }
  until_ok synced
  echo '20 Git applications, each with a scaled-down Deployment and nine ConfigMaps'
  for i in {1..8}; do docker stats --no-stream --format '{{.MemUsage}} {{.CPUPerc}}' "$id"; done
  docker run --rm --pid="container:$id" python:3.14-alpine grep -E 'Vm(HWM|RSS)' /proc/1/status
  synced
  exit 0
fi
until_ok state Synced
value safe
k patch cm settings --type merge -p '{"data":{"mode":"manual"}}'
until_ok state OutOfSync
value manual
[ "$(k get cm molt-sync-shop -o jsonpath='{.data.author} {.data.message}')" = "Robin commit a" ]
if [ "${UI:-0}" = 1 ]; then
  k scale deployment web --replicas=1
  # Without a time, as Kubernetes also has them.
  k create -f - <<'YAML'
apiVersion: v1
kind: Event
metadata: {name: web-warning}
involvedObject: {apiVersion: apps/v1, kind: Deployment, name: web, namespace: default}
type: Warning
reason: TestWarning
message: something is odd
YAML
  before="$(until_ok k get pod -l app=web -o name; k get pod -l app=web -o name | head -1)"
  docker run --rm -i --network="container:$id" python:3.14-alpine python - <<'PYTHON'
import http.client, json, urllib.parse, re, time
def call(path, form, cookie=''):
    conn = http.client.HTTPConnection('127.0.0.1', 8080)
    conn.request("POST" if form else "GET", path, urllib.parse.urlencode(form), {
        "Cookie":cookie, "Origin":"http://127.0.0.1:8080",
        "Content-Type":"application/x-www-form-urlencoded"})
    r = conn.getresponse()
    return r.status, r.getheader('Set-Cookie'), r.read().decode()
status, cookie, _ = call('/login', dict(username="admin", password="testonly-password"))
assert status == 303, status
cookie = cookie.split(';')[0]
status, _, html = call('/apps/default/git~shop', {}, cookie)
token = re.search(r'name="token"[^>]*value="([0-9a-f]+)"', html).group(1)
form = dict(space="default", name="web", kind="Deployment", token=token)
for _ in range(40):
    html = call('/apps/default/git~shop', {}, cookie)[2]
    pod = re.search(r'/apps/default/git~shop/(web-[0-9a-f]+-[a-z0-9]{5})"', html)
    if pod and 'TestWarning' in call('/apps/default/git~shop/deployment~web', {}, cookie)[2]: break
    time.sleep(1)
else: raise SystemExit('no pod with its warning')
assert call('/control', {**form, 'kind':'Pod', 'name':'web-1', 'action':'delete'}, cookie)[0] == 404
for change in [dict(kind='Pod', name=pod.group(1), action='delete'), dict(action='restart'), dict(action='check')]:
    result = call('/control', {**form, **change}, cookie)
    assert result[0] == 200, result
form.update(name="shop", kind="Git", action="sync")
assert call('/control', form)[0] == 401
result = call('/control', form, cookie)
assert result[0] == 200, result
form.update(name="web", kind="Deployment", action="pause")
# The restart and the sync still change it, and molt then asks to look again first.
for _ in range(20):
    result = call('/control', form, cookie)
    if result[0] != 409: break
    time.sleep(0.5)
assert result[0] == 200, result
for path in ['/apps/default/git~shop', '/apps/default/git~shop/configmap~settings']:
    status, _, html = call(path, {}, cookie)
    assert status == 200 and 'ConfigMap' in html and 'org/shop' in html, path
# The details have the object itself, and nothing that the page doesn't show.
assert call('/object/default/configmap~settings', {})[0] == 401
for item, want in [('configmap~settings', 'mode: '), ('deployment~web', 'image: example.org/web'), ('configmap~molt-sync-shop', None), ('secret~test', None)]:
    status, _, text = call('/object/default/' + item, {}, cookie)
    assert (want in json.loads(text)['text'] and 'managedFields' not in text) if want else status == 404, (item, status, text)
PYTHON
  k get deployment web -o json | jq -e '.spec.template.metadata.annotations["kubectl.kubernetes.io/restartedAt"]'
  [ -z "$(k get "$before" --ignore-not-found -o name)" ]
else
  k annotate cm molt-sync-shop molt/request=now
  k annotate deployment web molt/paused=true
fi
until_ok value safe
docker rm -f "$id" >/dev/null
run true
k patch cm settings --type merge -p '{"data":{"mode":"manual"}}'
until_ok value safe
k set image deployment/web web=example.org/web:canary
echo b > version
until_ok value new
until_ok state Synced
k get deploy web -o json | jq -e '.metadata.annotations["molt/paused"] == "true" and .spec.template.spec.containers[0].image == "example.org/web:canary"'
[ -z "$(k get cm old --ignore-not-found -o name)" ]
echo c > version
until_ok state Error
value new
# With an hour between checks, only the watch can be what notices.
echo b > version
docker rm -f "$id" >/dev/null
run true 3600
until_ok state Synced
sleep 3
for try in 1 2 3; do
  k patch cm settings --type merge -p '{"data":{"mode":"manual"}}'
  for i in {1..20}; do value new && break; sleep 0.1; done
  value new || { echo "repair $try took too long"; exit 1; }
  sleep 1
done
k delete deployment web
for i in {1..30}; do k get deploy web >/dev/null 2>&1 && break; sleep 0.1; done
k get deploy web
# A pause keeps repairs away, and its end brings them back.
k annotate cm molt-sync-shop molt/paused=true --overwrite
sleep 1
k patch cm settings --type merge -p '{"data":{"mode":"manual"}}'
sleep 2
value manual
state OutOfSync
k annotate cm molt-sync-shop molt/paused=false --overwrite
for i in {1..30}; do value new && break; sleep 0.1; done
value new
echo a > version
k annotate cm molt-sync-shop molt/request=later --overwrite
for i in {1..30}; do value safe && break; sleep 0.1; done
value safe
before="$(docker logs "$id-git" 2>&1 | grep -c commits/main)"
sleep 5
[ "$(docker logs "$id-git" 2>&1 | grep -c commits/main)" = "$before" ]
if [ "${UI:-0}" = 1 ]; then
  cat > "$work/page.py" <<'PYTHON'
import http.client, re, sys, urllib.parse
def call(path, form, cookie=''):
    conn = http.client.HTTPConnection('127.0.0.1', 8080, timeout=90)
    conn.request("POST" if form else "GET", path, urllib.parse.urlencode(form), {
        "Cookie": cookie, "Origin": "http://127.0.0.1:8080", "Content-Type": "application/x-www-form-urlencoded"})
    r = conn.getresponse()
    return r.status, r.getheader('Set-Cookie'), r.read().decode()
cookie = call('/login', dict(username="admin", password="testonly-password"))[1].split(';')[0]
html = call('/add', {}, cookie)[2]
token = re.search(r'name="token"[^>]*value="([0-9a-f]+)"', html).group(1)
want, form = int(sys.argv[1]), dict(urllib.parse.parse_qsl(sys.argv[2]))
status, _, text = call('/control', {"token": token, **form}, cookie)
assert status == want, (status, text)
page = call('/apps/default/git~extra', {}, cookie)[2] + call('/edit/default/extra', {}, cookie)[2]
assert 'value="test"' not in page and 'org/extra' in page or status != 200 or form['action'] == 'remove', page
PYTHON
  page() { docker run --rm -i --network="container:$id" python:3.14-alpine python - "$@" < "$work/page.py"; }
  add='action=save&name=extra&space=default&repo=https://github.com/org/extra.git&branch=main&path=/prod/'
  page 422 "$add&credential=wrong"
  page 409 "${add/name=extra/name=shop}&credential=test"
  page 400 "${add/space=default/space=kube-system}&credential=test"
  page 200 "$add&credential=test"
  extra() { [ "$(k get cm molt-sync-extra -o jsonpath='{.data.state}')" = "$1" ]; }
  until_ok extra OutOfSync
  [ -z "$(k get cm extra --ignore-not-found -o name)" ]
  # The same name can't be added twice, and the token stays when it isn't sent again.
  page 409 "$add&credential=test"
  page 200 "$add&old=extra&auto=on&heal=on"
  until_ok extra Synced
  k get cm extra
  # Both come back with molt, and the new one is watched like the other.
  docker rm -f "$id" >/dev/null
  run true 3600
  until_ok k annotate cm molt-sync-extra molt/request=now --overwrite
  sleep 5
  k delete cm extra
  for i in {1..50}; do k get cm extra >/dev/null 2>&1 && break; sleep 0.1; done
  k get cm extra
  page 409 'action=remove&kind=Git&space=default&name=shop&old=shop&confirm=shop'
  page 200 'action=remove&kind=Git&space=default&name=extra&confirm=extra'
  gone() { [ -z "$(k get cm molt-sync-extra --ignore-not-found -o name)" ]; }
  until_ok gone
  k get cm extra molt-sync-shop
  [ "$(k get secret molt-repositories -o json | jq '.data // {} | length')" = 0 ]
  state Synced
fi
echo "Git sync, manual repair, restart, self-healing, prune, empty-source guard and immediate repairs passed"
