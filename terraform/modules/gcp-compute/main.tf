# ==============================================================================
# GitOps Nexus - GCP Compute Module Main Resources
# ==============================================================================

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }
}

locals {
  network_tag = "${var.name_prefix}-${var.environment}"

  # GCP labels only allow lowercase letters, digits, hyphens, and underscores.
  common_labels = merge(
    {
      project     = "gitops-nexus"
      environment = lower(var.environment)
      managed_by  = "terraform"
    },
    var.labels
  )

  ssh_public_key = trimspace(file(pathexpand(var.ssh_public_key_path)))
}

# ------------------------------------------------------------------------------
# 1. Dedicated Static External IPv4 Address
# ------------------------------------------------------------------------------
resource "google_compute_address" "static_ip" {
  count        = var.allocate_static_ip ? 1 : 0
  name         = "${var.name_prefix}-${var.environment}-ip"
  project      = var.project_id
  region       = var.region
  address_type = "EXTERNAL"
}

# ------------------------------------------------------------------------------
# 2. VPC Firewall Rules
# ------------------------------------------------------------------------------
resource "google_compute_firewall" "allow_ssh" {
  name      = "${var.name_prefix}-${var.environment}-allow-ssh"
  project   = var.project_id
  network   = var.network
  direction = "INGRESS"

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges = var.allowed_ssh_cidrs
  target_tags   = [local.network_tag]
}

resource "google_compute_firewall" "allow_http_https" {
  name      = "${var.name_prefix}-${var.environment}-allow-http-https"
  project   = var.project_id
  network   = var.network
  direction = "INGRESS"

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }

  source_ranges = ["0.0.0.0/0"]
  target_tags   = [local.network_tag]
}

# ------------------------------------------------------------------------------
# 3. Compute Engine VM Instance
# ------------------------------------------------------------------------------
resource "google_compute_instance" "server" {
  name                      = "${var.name_prefix}-${var.environment}-server"
  project                   = var.project_id
  zone                      = var.zone
  machine_type              = var.machine_type
  tags                      = [local.network_tag]
  labels                    = local.common_labels
  allow_stopping_for_update = true

  boot_disk {
    auto_delete = true
    initialize_params {
      image = var.boot_image
      size  = var.boot_disk_size_gb
      type  = var.boot_disk_type
    }
  }

  network_interface {
    network = var.network
    access_config {
      nat_ip = var.allocate_static_ip ? google_compute_address.static_ip[0].address : null
    }
  }

  metadata = {
    ssh-keys = "${var.ssh_username}:${local.ssh_public_key}"
  }

  metadata_startup_script = var.startup_script

  lifecycle {
    ignore_changes = [metadata_startup_script]
  }
}
