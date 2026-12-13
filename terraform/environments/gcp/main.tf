# ==============================================================================
# GitOps Nexus - GCP Production Environment Root
# ==============================================================================

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }

  # Optional: For production teams, configure GCS remote state here:
  # backend "gcs" {
  #   bucket = "my-gitops-nexus-tfstate"
  #   prefix = "prod/terraform.tfstate"
  # }
}

provider "google" {
  project = var.gcp_project_id
  region  = var.gcp_region
  zone    = var.gcp_zone
}

# ------------------------------------------------------------------------------
# 1. Render Startup Bootstrap Script
# ------------------------------------------------------------------------------
locals {
  rendered_startup_script = templatefile("${path.module}/templates/startup_script.sh.tpl", {
    swap_size_gb = var.swap_size_gb
    app_dir      = var.app_dir
    ssh_username = var.ssh_username
  })
}

# ------------------------------------------------------------------------------
# 2. Deploy Compute & Network Infrastructure via Module
# ------------------------------------------------------------------------------
module "gitops_host" {
  source = "../../modules/gcp-compute"

  project_id          = var.gcp_project_id
  region              = var.gcp_region
  zone                = var.gcp_zone
  environment         = var.environment
  name_prefix         = var.name_prefix
  machine_type        = var.machine_type
  boot_disk_size_gb   = var.boot_disk_size_gb
  ssh_username        = var.ssh_username
  ssh_public_key_path = var.ssh_public_key_path
  allowed_ssh_cidrs   = var.allowed_ssh_cidrs
  allocate_static_ip  = var.allocate_static_ip
  startup_script      = local.rendered_startup_script
  labels              = var.labels
}
