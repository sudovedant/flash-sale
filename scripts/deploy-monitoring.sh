#!/usr/bin/env bash
# Adds Prometheus and Grafana to the local cluster.
set -euo pipefail
cd "$(dirname "$0")/.."
KUBECONFIG=$(terraform -chdir=infra/local output -raw kubeconfig); export KUBECONFIG
images=(prom/prometheus:v3.5.0 grafana/grafana:12.1.1)
for image in "${images[@]}"; do
  docker image inspect "$image" >/dev/null 2>&1 || docker pull -q "$image"
done
docker save "${images[@]}" | docker exec -i flash-sale-worker ctr -n k8s.io images import - >/dev/null
helm upgrade --install monitoring monitoring --namespace monitoring --create-namespace \
  --rollback-on-failure --timeout 3m >/dev/null
echo "Grafana: http://localhost:9030"
