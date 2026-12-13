# ==============================================================================
# GitOps Nexus - GCP Compute Module Variables
# ==============================================================================

variable "project_id" {
  description = "GCP Project ID where resources will be created"
  type        = string
}

variable "region" {
  description = "GCP region (e.g., asia-south1)"
  type        = string
  default     = "asia-south1"
}

variable "zone" {
  description = "GCP zone (e.g., asia-south1-a)"
  type        = string
  default     = "asia-south1-a"
}

variable "environment" {
  description = "Deployment environment name (e.g., prod, dev, staging)"
  type        = string
  default     = "prod"
}

variable "name_prefix" {
  description = "Prefix used for naming GCP resources"
  type        = string
  default     = "gitops-nexus"
}

variable "machine_type" {
  description = "Compute Engine machine type (e.g., e2-medium for 2 vCPU, 4 GB RAM)"
  type        = string
  default     = "e2-medium"
}

variable "boot_disk_size_gb" {
  description = "Size of the boot Persistent Disk in GB"
  type        = number
  default     = 40
}

variable "boot_disk_type" {
  description = "Boot Persistent Disk type (pd-balanced is recommended general-purpose SSD)"
  type        = string
  default     = "pd-balanced"
}

variable "boot_image" {
  description = "GCP OS image family/project for the boot disk"
  type        = string
  default     = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
}

variable "ssh_username" {
  description = "Linux username associated with the SSH public key in VM metadata"
  type        = string
  default     = "ubuntu"
}

variable "ssh_public_key_path" {
  description = "Local path to your SSH public key file (e.g., '~/.ssh/gitops-gcp.pub')"
  type        = string
}

variable "allowed_ssh_cidrs" {
  description = "List of IPv4 CIDR blocks allowed to access SSH on port 22. For maximum security, set to your public IP (e.g., ['203.0.113.25/32'])."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "network" {
  description = "GCP VPC network name or self-link"
  type        = string
  default     = "default"
}

variable "allocate_static_ip" {
  description = "Whether to reserve and attach a regional static external IPv4 address"
  type        = bool
  default     = true
}

variable "startup_script" {
  description = "Rendered startup bootstrap script passed to the Compute Engine instance"
  type        = string
  default     = ""
}

variable "labels" {
  description = "Additional lowercase labels to apply to GCP resources"
  type        = map(string)
  default     = {}
}
