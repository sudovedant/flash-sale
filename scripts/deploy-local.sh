#!/usr/bin/env bash
# Builds the app and deploys it to the local cluster created by infra/local.
# Extra arguments go to Helm, for example: --set saleStock=500
set -euo pipefail
cd "$(dirname "$0")/.."
out() { terraform -chdir=infra/local output -raw "$1"; }

KUBECONFIG=$(out kubeconfig) password=$(out db_password) redis_password=$(out redis_password) tag=$(date +%Y%m%d-%H%M%S)
export KUBECONFIG
docker build -q -t "flash-sale:$tag" app
for image in postgres:17-alpine redis:7-alpine; do
  docker image inspect "$image" >/dev/null 2>&1 || docker pull -q "$image"
done

# Copy the images straight onto the nodes, so no registry is needed.
for node in flash-sale-worker flash-sale-worker2; do
  docker save "flash-sale:$tag" postgres:17-alpine redis:7-alpine |
    docker exec -i "$node" ctr -n k8s.io images import - >/dev/null &
done
wait

kubectl create secret generic database --dry-run=client -o yaml \
  --from-file=password=<(printf %s "$password") \
  --from-file=url=<(printf 'postgres://sale:%s@postgres:5432/sale' "$password") | kubectl apply -f -
kubectl create secret generic redis --dry-run=client -o yaml \
  --from-file=password=<(printf %s "$redis_password") \
  --from-file=url=<(printf 'redis://:%s@redis:6379' "$redis_password") | kubectl apply -f -
helm upgrade --install flash-sale chart -f chart/values-local.yaml --set tag="$tag" \
  --rollback-on-failure --timeout 3m "$@"
echo "Deployed $tag to http://localhost:9080"
