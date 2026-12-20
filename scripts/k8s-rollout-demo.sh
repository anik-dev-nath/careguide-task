#!/usr/bin/env bash
#
# Drives a rolling update and a rollback while counting requests through the
# ingress, so "zero downtime" is a measurement rather than a claim.

set -euo pipefail

namespace=hello-devops
deployment=hello-devops
container=app
ingress_host=app.localhost
url=http://127.0.0.1:8088/
new_version=${1:-1.1.0}
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

work=$(mktemp -d)
codes="$work/codes.txt"
stop="$work/stop"
probe_pid=

cleanup() {
  touch "$stop" 2>/dev/null || true
  [ -n "$probe_pid" ] && wait "$probe_pid" 2>/dev/null
  rm -rf "$work"
}
trap cleanup EXIT

probe() {
  while [ ! -f "$stop" ]; do
    curl -s -o /dev/null -w '%{http_code}\n' --max-time 3 \
      -H "Host: ${ingress_host}" "$url" >>"$codes" 2>/dev/null || echo 000 >>"$codes"
    sleep 0.1
  done
}

report() {
  local label=$1 total non200
  total=$(wc -l <"$codes")
  non200=$(grep -cv '^200$' "$codes" || true)
  printf '%s: %s requests, %s not 200\n' "$label" "$total" "$non200"
}

echo "== current state"
kubectl -n "$namespace" get deployment "$deployment" -o wide
kubectl -n "$namespace" get pods -o wide

echo
echo "== building and importing hello-devops:${new_version}"
docker build --quiet \
  --build-arg VERSION="$new_version" \
  -t "hello-devops:${new_version}" "$repo_root" >/dev/null
k3d image import "hello-devops:${new_version}" -c hello-devops >/dev/null 2>&1

echo
echo "== starting the request probe"
: >"$codes"
probe &
probe_pid=$!
sleep 3

echo
echo "== rolling update to ${new_version}"
kubectl -n "$namespace" set image "deployment/${deployment}" \
  "${container}=hello-devops:${new_version}"
kubectl -n "$namespace" annotate "deployment/${deployment}" \
  "kubernetes.io/change-cause=roll forward to ${new_version}" --overwrite >/dev/null
kubectl -n "$namespace" rollout status "deployment/${deployment}" --timeout=300s
report "after roll forward"

echo
echo "== rolling back"
kubectl -n "$namespace" rollout undo "deployment/${deployment}"
kubectl -n "$namespace" rollout status "deployment/${deployment}" --timeout=300s
report "after rollback"

sleep 3
touch "$stop"
wait "$probe_pid" 2>/dev/null || true
probe_pid=

echo
echo "== rollout history"
kubectl -n "$namespace" rollout history "deployment/${deployment}"

echo
echo "== running image after the rollback"
kubectl -n "$namespace" get deployment "$deployment" \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'

echo
echo "== result"
report "total across both operations"
if [ "$(grep -cv '^200$' "$codes" || true)" -eq 0 ]; then
  echo "zero failed requests through the ingress"
else
  echo "some requests did not return 200, see the count above"
  sort "$codes" | uniq -c | sort -rn | head
fi
