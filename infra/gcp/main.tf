terraform {
  required_version = ">= 1.6"
  required_providers {
    google = { source = "hashicorp/google", version = "~> 7.0" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

variable "project_id" { type = string }

variable "admin_cidr" {
  type        = string
  description = "The only addresses that may manage the cluster, for example 203.0.113.7/32"
}
variable "region" {
  type    = string
  default = "us-central1"
}

provider "google" {
  project = var.project_id
  region  = var.region
}

resource "google_project_service" "apis" {
  for_each = toset([
    "artifactregistry.googleapis.com",
    "compute.googleapis.com",
    "container.googleapis.com",
    "servicenetworking.googleapis.com",
    "sqladmin.googleapis.com",
  ])
  service            = each.value
  disable_on_destroy = false
}

# Network

resource "google_compute_network" "vpc" {
  name                    = "flash-sale"
  auto_create_subnetworks = false
  depends_on              = [google_project_service.apis]
}

resource "google_compute_subnetwork" "gke" {
  name                     = "flash-sale-gke"
  network                  = google_compute_network.vpc.id
  ip_cidr_range            = "10.10.0.0/20"
  private_ip_google_access = true
}

# Private path from the VPC to Cloud SQL, so the database has no public address.
resource "google_compute_global_address" "sql_range" {
  name          = "flash-sale-sql"
  network       = google_compute_network.vpc.id
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  prefix_length = 20
}

resource "google_service_networking_connection" "sql" {
  network                 = google_compute_network.vpc.id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.sql_range.name]
  deletion_policy         = "ABANDON"
}

# Kubernetes

resource "google_artifact_registry_repository" "images" {
  repository_id = "flash-sale"
  format        = "DOCKER"
  location      = var.region
  depends_on    = [google_project_service.apis]
}

# Nodes get only what they need, not the broad default service account.
resource "google_service_account" "nodes" {
  account_id = "flash-sale-nodes"
}

resource "google_project_iam_member" "nodes" {
  project = var.project_id
  role    = "roles/container.defaultNodeServiceAccount"
  member  = google_service_account.nodes.member
}

resource "google_artifact_registry_repository_iam_member" "nodes" {
  repository = google_artifact_registry_repository.images.name
  location   = var.region
  role       = "roles/artifactregistry.reader"
  member     = google_service_account.nodes.member
}

resource "google_container_cluster" "gke" {
  name                = "flash-sale"
  location            = var.region
  enable_autopilot    = true
  network             = google_compute_network.vpc.id
  subnetwork          = google_compute_subnetwork.gke.id
  deletion_protection = false # POC only
  ip_allocation_policy {}
  master_authorized_networks_config {
    cidr_blocks { cidr_block = var.admin_cidr }
  }

  cluster_autoscaling {
    auto_provisioning_defaults {
      service_account = google_service_account.nodes.email
      oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    }
  }
  depends_on = [google_project_iam_member.nodes]
}

# Database

resource "random_id" "sql" {
  byte_length = 2 # Cloud SQL names cannot be reused straight after deletion.
}

resource "google_sql_database_instance" "pg" {
  name                = "flash-sale-${random_id.sql.hex}"
  database_version    = "POSTGRES_17"
  deletion_protection = false # POC only

  settings {
    edition           = "ENTERPRISE"
    tier              = "db-g1-small"
    availability_type = "ZONAL" # REGIONAL adds a standby and roughly doubles the cost.
    ip_configuration {
      ipv4_enabled    = false
      private_network = google_compute_network.vpc.id
      ssl_mode        = "ENCRYPTED_ONLY"
    }
    backup_configuration {
      enabled                        = true
      point_in_time_recovery_enabled = true
    }
  }
  depends_on = [google_service_networking_connection.sql]
}

resource "google_sql_database" "sale" {
  name     = "sale"
  instance = google_sql_database_instance.pg.name
}

resource "random_password" "sale" {
  length  = 32
  special = false
}

resource "google_sql_user" "sale" {
  name            = "sale"
  instance        = google_sql_database_instance.pg.name
  password        = random_password.sale.result
  deletion_policy = "ABANDON" # Removed together with the instance.
}

resource "random_password" "redis" {
  length  = 32
  special = false
}

output "region" { value = var.region }
output "project_id" { value = var.project_id }
output "cluster" { value = google_container_cluster.gke.name }
output "image" {
  value = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images.repository_id}/app"
}
output "database_url" {
  value     = "postgres://sale:${random_password.sale.result}@${google_sql_database_instance.pg.private_ip_address}:5432/sale?sslmode=no-verify"
  sensitive = true
}
output "redis_password" {
  value     = random_password.redis.result
  sensitive = true
}
