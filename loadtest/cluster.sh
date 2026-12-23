#!/usr/bin/env bash
# Runs one test on the local cluster. Each starts a NEW sale and deletes the previous local orders.
#   new    only starts a fresh sale of 100 items, for a demo
#   scale  heavy traffic adds API pods
#   drain  planned maintenance empties a node, with no failed requests
#   kill   a node dies during the sale; some requests fail, but no order is lost
set -euo pipefail
cd "$(dirname "$0")/.."
test=${1:?Usage: loadtest/cluster.sh new|scale|drain|kill}
KUBECONFIG=$(terraform -chdir=infra/local output -raw kubeconfig); export KUBECONFIG
node=flash-sale-worker2 # Holds no databases.

pods() { kubectl get pods -o custom-columns=POD:.metadata.name,PHASE:.status.phase,NODE:.spec.nodeName; }

case $test in
  new)   stock=100 ;;
  scale) stock=100   load="--rps 12000 --vus 50 --duration 50s" failed=0 reuse=1 ;;
  drain) stock=5000  load="--rps 300 --vus 50 --duration 40s"   failed=0 ;;
  kill)  stock=10000 load="--rps 500 --vus 50 --duration 110s"  failed=0.2 ;; # Kubernetes needs about 50 seconds to notice a dead node.
  *) echo "Unknown test: $test" >&2; exit 1 ;;
esac

helm uninstall flash-sale --wait --ignore-not-found >/dev/null
# Old pods can outlive a killed node. One of them could set up the new sale with the old stock.
kubectl wait pod -l 'app in (api, worker, postgres, redis)' --for=delete --timeout=120s >/dev/null
kubectl delete pvc data-redis-0 data-postgres-0 --ignore-not-found >/dev/null
./scripts/deploy-local.sh --set saleStock=$stock >/dev/null
# Helm is satisfied with one ready API pod; the autoscaler adds the second shortly after.
kubectl wait deploy/api deploy/worker --for=jsonpath='{.status.readyReplicas}'=2 --timeout=90s >/dev/null
[ "$test" != scale ] || until kubectl get hpa api --no-headers | grep -v unknown >/dev/null; do sleep 2; done
pods
[ "$test" != new ] || { echo "Fresh sale: http://localhost:9080"; exit 0; }

# shellcheck disable=SC2086
docker run --rm --network kind -e BASE_URL=http://flash-sale-control-plane:30080 -e MAX_FAILED=$failed -e REUSE_CONNECTIONS="${reuse:-}" \
  -v "$PWD/loadtest/sale.js:/sale.js:ro" grafana/k6:1.0.0 run --quiet $load /sale.js 2>&1 |
  grep -E 'confirmed|✓|✗|↳|http_reqs|http_req_failed\.|thresholds' & k6=$!

case $test in
  scale) for _ in 1 2 3 4; do sleep 12; kubectl get hpa api --no-headers; done ;;
  drain)
    trap 'kubectl uncordon $node >/dev/null' EXIT
    sleep 8; kubectl drain $node --ignore-daemonsets --delete-emptydir-data 2>&1 | tail -1 ;;
  kill)
    trap 'docker start $node >/dev/null; sleep 5; kubectl wait --for=condition=Ready node/$node --timeout=90s
      kubectl -n kube-system wait pod --field-selector spec.nodeName=$node --for=condition=Ready --timeout=90s >/dev/null
      docker exec flash-sale-control-plane conntrack -D -p tcp --state SYN_SENT >/dev/null 2>&1 || true' EXIT
    # The last line forgets connections to the dead pod. All test buyers share one address, so they would be reused.
    sleep 8
    pod=$(kubectl get pods -l app=api --field-selector spec.nodeName=$node -o jsonpath='{.items[0].metadata.name}')
    served=$(kubectl exec "$pod" -- wget -qO- localhost:9100 | awk '/^order_request_seconds_count/ {n += $2} END {print n + 0}')
    [ "$served" -gt 0 ] || { echo "FAIL: $pod served nothing, so killing its node proves nothing."; exit 1; }
    echo "$pod has served $served orders"
    docker kill $node >/dev/null; echo "Killed $node" ;;
esac

if ! wait $k6; then echo "FAIL: $test"; exit 1; fi
echo "PASS: $test"
pods
