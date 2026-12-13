# ==============================================================================
# GitOps Nexus - GCP Compute Module Outputs
# ==============================================================================

output "instance_id" {
  description = "The unique numeric ID of the provisioned Compute Engine instance"
  value       = google_compute_instance.server.instance_id
}

output "instance_name" {
  description = "The name of the provisioned Compute Engine instance"
  value       = google_compute_instance.server.name
}

output "zone" {
  description = "The GCP zone where the instance is deployed"
  value       = google_compute_instance.server.zone
}

output "public_ip" {
  description = "The public IPv4 address of the GCP host (static IP if enabled, otherwise ephemeral)"
  value       = var.allocate_static_ip ? google_compute_address.static_ip[0].address : google_compute_instance.server.network_interface[0].access_config[0].nat_ip
}

output "private_ip" {
  description = "The internal VPC IPv4 address of the Compute Engine instance"
  value       = google_compute_instance.server.network_interface[0].network_ip
}

output "network_tag" {
  description = "The network tag applied to the instance and firewall rules"
  value       = local.network_tag
}
