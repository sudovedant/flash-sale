# Architecture

The system runs on a local three-node Kubernetes cluster that Terraform creates.

```mermaid
flowchart TB
    buyer([Buyers])
    tf([Terraform]) -->|creates| cluster
    deploy([scripts/deploy-local.sh]) -->|image and Helm chart| cluster

    subgraph cluster [Local Kubernetes cluster, kind]
        svc[Service<br/>localhost:9080]
        subgraph n2 [Worker node 2]
            api2[API and storefront]
            w2[Order worker]
        end
        subgraph n1 [Worker node 1, data]
            api1[API and storefront]
            w1[Order worker]
            redis[(Redis<br/>stock gate and order stream)]
            pg[(PostgreSQL<br/>source of truth)]
        end
    end

    buyer --> svc
    svc --> api1
    svc --> api2
    api1 -->|1. reserve and enqueue atomically| redis
    api2 -->|1. reserve and enqueue atomically| redis
    redis -->|2. deliver at least once| w1
    redis -->|2. deliver at least once| w2
    w1 -->|3. save order and take stock| pg
    w2 -->|3. save order and take stock| pg
```

The API scales from 2 to 6 pods on CPU use. It removes one pod at a time, so the last two stay on different nodes. A third node, not shown, runs the Kubernetes control plane.

## How an order stays correct

| Risk | Protection |
|---|---|
| Two buyers take the last item | One Lua script in Redis checks stock, reserves it and enqueues the order as a single step |
| A buyer retries | The order ID is the idempotency key, so a repeat never takes a second item |
| A worker dies mid-order | The message stays unacknowledged; another worker claims it after 10 seconds |
| A message is delivered twice | The order ID is the primary key; the insert and stock update share one transaction |
| Redis has the wrong count | PostgreSQL never lets stock go below zero; the extra order is rejected |
| A node dies | API and worker pods must be split across nodes, so one copy of each keeps running |
| An API pod is removed | It keeps serving for 5 seconds, then asks clients to reconnect, then stops |
| A bad release | New pods must be ready before old ones go; Helm rolls back on failure |

## Monitoring

Prometheus finds the API and worker pods by itself and reads their metrics every 5 seconds. The metrics use a separate port that the public service does not expose. Grafana shows stock, saved and waiting orders, request results, response times and pods per node.

A node is killed at 04:00:00. Orders keep being accepted and saved, and all 10,000 are accounted for:

![Dashboard while a node is killed](images/node-killed.jpg)

About 12,000 requests per second scale the API from 2 to 6 pods:

![Dashboard while the API scales](images/scaling.jpg)

- **Unaccounted orders** is the number to watch: accepted, but neither saved nor queued. It must settle at 0.
- Metrics come from inside the pods. Requests sent to a dead node appear in the load test results, not here.
- Metrics are kept for one day and are lost if Prometheus restarts. There are no alerts yet.

## Key decisions

| Decision | Why | Trade-off |
|---|---|---|
| Local cluster (kind) | Free, repeatable, and still real multi-node Kubernetes | All nodes share one computer |
| Terraform for the cluster, Helm for the app | Infrastructure and releases change at different speeds | Two tools to run |
| Redis Streams, not a separate queue | Reserving stock and queueing the order happen in one atomic step | Tied to Redis |
| Redis writes every change to disk | Accepted orders survive a restart | Slower writes |
| One image for API and worker | One build and one version to deploy | Both ship together |

## Moving to Google Cloud

`infra/gcp` is validated by Terraform but **has never been deployed**. The application and chart stay the same.

| Local | Google Cloud |
|---|---|
| kind | GKE Autopilot, regional |
| PostgreSQL pod | Cloud SQL, private address only |
| Images copied onto nodes | Artifact Registry |
| Local port | Network load balancer |

Before production it also needs HTTPS, remote Terraform state, Secret Manager, a Cloud SQL standby and verified database certificates.

## Known limits

- **PostgreSQL and Redis are single instances on one node.** Losing that node stops the sale until it returns. Losing its disk loses the data.
- **If PostgreSQL is down,** running API pods still accept orders and Redis holds them. New pods cannot start.
- **The database password is in the local Terraform state file.** Git ignores that file.
- **Continuous delivery stops at testing.** GitHub Actions deploys to a temporary cluster, not to a lasting environment.
- **Out of scope:** user accounts, payments and per-buyer limits.
