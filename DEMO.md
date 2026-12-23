# Demo guide

Shows the whole system in about 18 minutes: infrastructure, a purchase, a blocked intruder, a failed release and a node dying mid-sale.
Run every command from the project folder.

## Before the demo

Do this about 20 minutes early.

**1. Start Docker Desktop** and wait until it says it is running.

**2. Open a terminal and prepare it.** Do this in every new terminal window:

```bash
cd ~/Desktop/vultr-tech-eval
source ~/cloud-tools/env.sh
export KUBECONFIG=$PWD/infra/local/kubeconfig
```

The second line is only for a Mac where `terraform` and `helm` live in `~/cloud-tools`. Elsewhere, skip it.

**3. Check the cluster.** All three nodes should say `Ready`:

```bash
kubectl get nodes
```

If the connection is refused, the nodes are stopped, which is normal after a restart. Start them, wait a minute and check again:

```bash
docker start flash-sale-control-plane flash-sale-worker flash-sale-worker2
```

If there is no cluster yet, create it and add monitoring:

```bash
terraform -chdir=infra/local init
terraform -chdir=infra/local apply
./scripts/deploy-local.sh
./scripts/deploy-monitoring.sh
```

**4. Start a fresh sale of 100 items.** It takes up to a minute and deletes the previous local orders:

```bash
./loadtest/cluster.sh new
```

**5. Open these tabs:**

- Store: http://localhost:9080
- Dashboard: http://localhost:9030 (use a wide window, or the charts stack in one column)
- Code and CI: https://github.com/sudovedant/flash-sale/actions
- Architecture diagram: page 2 of [docs/report.pdf](docs/report.pdf)

## The demo

### 1. The design (2 minutes)

Show the architecture diagram and follow the numbers: **1** the API reserves an item in Redis, **2** a worker takes the order from the queue, **3** the worker saves it in PostgreSQL.

### 2. The infrastructure (2 minutes)

What Terraform created:

```bash
terraform -chdir=infra/local state list
```

What Helm installed:

```bash
helm list -A
```

Where everything runs. The two `api` pods are on different nodes, and so are the two `worker` pods:

```bash
kubectl get pods -o wide
```

### 3. Buy something (2 minutes)

Click **Buy one** in the store. The count drops to 99 and the order is confirmed.

The same order in PostgreSQL:

```bash
kubectl exec postgres-0 -- psql -U sale -d sale -c 'SELECT * FROM orders'
```

The stock in Redis:

```bash
kubectl exec redis-0 -- redis-cli GET sale:stock
```

### 4. A retry does not buy twice (1 minute)

Run this **twice**. Both times the order is accepted, but the stock drops only once:

```bash
curl -X PUT http://localhost:9080/api/orders/22222222-2222-4222-8222-222222222222; echo
curl http://localhost:9080/api/stats; echo
```

### 5. An intruder is blocked (2 minutes)

Start an unrelated pod and try to reach both databases. After about 8 seconds, both say `blocked`:

```bash
kubectl run intruder --rm -i --restart=Never --image=redis:7-alpine --command -- sh -c 'for db in "redis 6379" "postgres 5432"; do nc -z -w 4 $db && echo "$db: open" || echo "$db: blocked"; done'
```

Even inside the Redis pod, a command without the password is refused with `NOAUTH`:

```bash
kubectl exec redis-0 -- env -u REDISCLI_AUTH redis-cli GET sale:stock
```

### 6. A bad release (2 minutes)

Release a version that does not exist. Keep the store open and buy another item while it fails:

```bash
helm upgrade flash-sale chart --reuse-values --set tag=broken --rollback-on-failure --timeout 30s
```

After about 30 seconds it ends with `UPGRADE FAILED ... has been rolled back`. **That error is the expected result.** The store worked the whole time, and the history shows the rollback:

```bash
helm history flash-sale
```

### 7. Kill a node during a sale (5 minutes)

Keep the dashboard visible. This starts a new sale of 10,000 items, sends 500 requests per second, then kills a node. It takes about two and a half minutes:

```bash
./loadtest/cluster.sh kill
```

While it runs, look at:

- **API pods up, by node** drops from 2 to 1 when the node dies
- **Orders: accepted and saved** slows for about 45 seconds, until Kubernetes notices the dead node, then climbs to 10,000
- **Unaccounted orders** ends at 0

At the end:

- `http_req_failed` is around 10%: requests that hit the dead node, then worked on retry
- `sold exactly the stock` and `every accepted order was saved` have a ✓
- The last lines include `PASS: kill`

### 8. CI and limits (2 minutes)

Show the latest run in GitHub Actions. Every push builds new clusters and repeats the node tests.

Then show the limits on page 8 of the report. The main one: PostgreSQL and Redis are single copies on one node, so losing that node stops the sale.

## If there is more time

| Show | Command | Expect |
|---|---|---|
| Traffic adds API pods | `./loadtest/cluster.sh scale` | 2 pods become 6, no failed requests. About 2 minutes, and heavy on a laptop: close other apps |
| Maintenance on a node | `./loadtest/cluster.sh drain` | No failed requests |
| Security scan | `./scripts/scan.sh` | Ends with `PASS: scan`. Needs internet |
| A worker crashes holding orders | `./loadtest/crash.sh` | Its orders are recovered. Uses a separate temporary copy, not the cluster |

## If something goes wrong

| Problem | Fix |
|---|---|
| `terraform` or `helm` not found | Repeat step 2 of the preparation |
| `kubectl` connects to `localhost:8080` and is refused | `KUBECONFIG` is not set: repeat step 2 |
| Store shows 0 left | `./loadtest/cluster.sh new` |
| Both `api` pods on one node after the kill test | This can happen, because Kubernetes does not move pods back. `./loadtest/cluster.sh new` |
| The cluster will not recover | `terraform -chdir=infra/local destroy`, then create it again as in step 3 |

**Backup without Kubernetes.** Opens the same store on http://localhost:8080:

```bash
docker compose up --build -d --wait
```

5,000 buyers for 100 items:

```bash
docker compose run --rm loadtest
```

Remove it, including its data:

```bash
docker compose down -v
```

## Afterwards

Stop the cluster but keep it:

```bash
docker stop flash-sale-worker2 flash-sale-worker flash-sale-control-plane
```
