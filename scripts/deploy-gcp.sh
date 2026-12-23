#!/usr/bin/env bash
# Builds the app and deploys it to the GKE cluster created by Terraform.
set -euo pipefail
cd "$(dirname "$0")/.."
out() { terraform -chdir=infra/gcp output -raw "$1"; }

region=$(out region) image=$(out image) redis_password=$(out redis_password) tag=$(date +%Y%m%d-%H%M%S)
gcloud auth configure-docker "$region-docker.pkg.dev" --quiet
docker build --platform linux/amd64 --push -t "$image:$tag" app

gcloud container clusters get-credentials "$(out cluster)" --region "$region" --project "$(out project_id)"
kubectl create secret generic database --from-file=url=<(printf %s "$(out database_url)") \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl create secret generic redis --dry-run=client -o yaml \
  --from-file=password=<(printf %s "$redis_password") \
  --from-file=url=<(printf 'redis://:%s@redis:6379' "$redis_password") | kubectl apply -f -
helm upgrade --install flash-sale chart --set image="$image",tag="$tag" --rollback-on-failure --timeout 10m

ip=$(kubectl get service api -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
echo "Deployed $tag to http://$ip"
