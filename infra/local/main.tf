terraform {
  required_version = ">= 1.6"
  required_providers {
    kind   = { source = "tehcyx/kind", version = "~> 0.9" }
    helm   = { source = "hashicorp/helm", version = "~> 3.0" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

resource "kind_cluster" "sale" {
  name            = "flash-sale"
  wait_for_ready  = true
  kubeconfig_path = abspath("${path.module}/kubeconfig") # Leaves ~/.kube/config alone.

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    node {
      role = "control-plane"
      extra_port_mappings {
        container_port = 30080
        host_port      = 9080
        listen_address = "127.0.0.1"
      }
      extra_port_mappings { # Grafana
        container_port = 30300
        host_port      = 9030
        listen_address = "127.0.0.1"
      }
    }
    # Databases stay on one node because local disks cannot move between nodes.
    node {
      role   = "worker"
      labels = { tier = "data" }
    }
    node {
      role = "worker"
    }
  }
}

provider "helm" {
  kubernetes = {
    host                   = kind_cluster.sale.endpoint
    client_certificate     = kind_cluster.sale.client_certificate
    client_key             = kind_cluster.sale.client_key
    cluster_ca_certificate = kind_cluster.sale.cluster_ca_certificate
  }
}

# The autoscaler reads CPU use from here. GKE includes it already.
resource "helm_release" "metrics_server" {
  name       = "metrics-server"
  namespace  = "kube-system"
  repository = "https://kubernetes-sigs.github.io/metrics-server/"
  chart      = "metrics-server"
  version    = "3.13.0"
  set = [{
    name  = "args[0]"
    value = "--kubelet-insecure-tls" # kind nodes use self-signed certificates.
  }]
}

resource "random_password" "sale" {
  length  = 32
  special = false
}

resource "random_password" "redis" {
  length  = 32
  special = false
}

output "kubeconfig" { value = kind_cluster.sale.kubeconfig_path }
output "db_password" {
  value     = random_password.sale.result
  sensitive = true
}
output "redis_password" {
  value     = random_password.redis.result
  sensitive = true
}
