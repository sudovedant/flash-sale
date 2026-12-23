# Flash sale

100 items, thousands of buyers, no overselling, even when a server dies mid-sale.

- [Project report (PDF)](docs/report.pdf)
- [Architecture, decisions and known limits](docs/architecture.md)
- [Demo guide](DEMO.md): show the whole system in about 18 minutes
- `app/` API, storefront and order worker
- `chart/` Helm chart, used for both local Kubernetes and GKE
- `monitoring/` Prometheus and a Grafana dashboard for the local cluster
- `infra/local` Terraform for the local cluster; `infra/gcp` Terraform for Google Cloud (validated, never deployed)
- `loadtest/` load and failure tests
- `.github/workflows/ci.yaml` runs the checks, a security scan, the load and crash tests, then the `drain` and `kill` tests on a temporary cluster

## Run it on local Kubernetes

You need Docker, `terraform`, `kubectl` and Helm 4. Create a three-node cluster:

```bash
terraform -chdir=infra/local init && terraform -chdir=infra/local apply
```

Deploy, then open http://localhost:9080:

```bash
./scripts/deploy-local.sh
```

Add monitoring, then open http://localhost:9030:

```bash
./scripts/deploy-monitoring.sh
```

### Tests

Each test starts a new sale and deletes the previous local orders.

To start a fresh sale of 100 items without a test:

```bash
./loadtest/cluster.sh new
```

Heavy traffic adds API pods:

```bash
./loadtest/cluster.sh scale
```

A node is emptied for maintenance, with no failed requests:

```bash
./loadtest/cluster.sh drain
```

A node dies mid-sale, and no accepted order is lost:

```bash
./loadtest/cluster.sh kill
```

Known vulnerabilities, unsafe settings and leaked secrets (needs only Docker):

```bash
./scripts/scan.sh
```

Remove the cluster:

```bash
terraform -chdir=infra/local destroy
```

## Run it without Kubernetes

Start it, then open http://localhost:8080:

```bash
docker compose up --build -d --wait
```

Send 5,000 buyers. The test fails unless exactly 100 orders are confirmed:

```bash
docker compose run --rm loadtest
```

Kill a worker mid-sale, in a separate temporary copy:

```bash
./loadtest/crash.sh
```

Reset the sale (deletes local data):

```bash
docker compose down -v
```

## Google Cloud

`infra/gcp` and `scripts/deploy-gcp.sh` describe the same system on GKE Autopilot and Cloud SQL. Terraform validates it, but **it has never been deployed**, so expect some fixes on the first run. It creates billable resources.

It also needs `gcloud`, the `gke-gcloud-auth-plugin` and a project with billing:

```bash
terraform -chdir=infra/gcp init && terraform -chdir=infra/gcp apply -var project_id=YOUR_PROJECT_ID -var admin_cidr=YOUR_IP/32
```

```bash
./scripts/deploy-gcp.sh
```
