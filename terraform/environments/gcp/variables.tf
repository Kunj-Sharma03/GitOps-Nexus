# ==============================================================================
# GitOps Nexus - GCP Environment Variables
# ==============================================================================

variable "gcp_project_id" {
  description = "Your Google Cloud Project ID (e.g., gitops-nexus-prod)"
  type        = string
}

variable "gcp_region" {
  description = "GCP region to deploy into (e.g., asia-south1 for Mumbai, asia-southeast1 for Singapore)"
  type        = string
  default     = "asia-south1"
}

variable "gcp_zone" {
  description = "GCP zone inside the selected region (e.g., asia-south1-a)"
  type        = string
  default     = "asia-south1-a"
}

variable "environment" {
  description = "Environment identifier (e.g., prod, staging, dev)"
  type        = string
  default     = "prod"
}

variable "name_prefix" {
  description = "Prefix prepended to resource names"
  type        = string
  default     = "gitops-nexus"
}

variable "machine_type" {
  description = "Compute Engine machine type. 'e2-medium' (2 vCPU, 4 GB RAM, ~$30/mo) is recommended for the $300 credit; 'e2-standard-2' (2 vCPU, 8 GB RAM, ~$50/mo) offers extra headroom."
  type        = string
  default     = "e2-medium"
}

variable "boot_disk_size_gb" {
  description = "Size of the boot SSD disk in GB"
  type        = number
  default     = 40
}

variable "swap_size_gb" {
  description = "Size of the automated swapfile in GB (2 GB recommended as an OOM safety buffer)"
  type        = number
  default     = 2
}

variable "app_dir" {
  description = "Target application folder on the remote Linux host"
  type        = string
  default     = "/opt/gitops-nexus"
}

variable "ssh_username" {
  description = "Linux username created/configured on the VM for SSH access"
  type        = string
  default     = "ubuntu"
}

variable "ssh_public_key_path" {
  description = "Local path to your SSH public key file (e.g., '~/.ssh/gitops-gcp.pub')"
  type        = string
  default     = "~/.ssh/gitops-gcp.pub"
}

variable "ssh_private_key_path" {
  description = "Local path to your SSH private key file (e.g., '~/.ssh/gitops-gcp') used in outputs"
  type        = string
  default     = "~/.ssh/gitops-gcp"
}

variable "allowed_ssh_cidrs" {
  description = "Allowed IPv4 CIDR blocks for SSH. Default allows all ('0.0.0.0/0'). For tighter security, set to ['YOUR_IP/32']."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "allocate_static_ip" {
  description = "Whether to reserve a static external IP so the address stays fixed across VM restarts"
  type        = bool
  default     = true
}

variable "labels" {
  description = "Custom lowercase labels to attach to all GCP resources"
  type        = map(string)
  default = {
    project     = "gitops-nexus"
    environment = "production"
    managed_by  = "terraform"
  }
}
