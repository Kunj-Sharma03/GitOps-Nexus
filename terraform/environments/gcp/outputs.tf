# ==============================================================================
# GitOps Nexus - GCP Environment Outputs
# ==============================================================================

output "instance_name" {
  description = "GCP Compute Engine VM Name"
  value       = module.gitops_host.instance_name
}

output "zone" {
  description = "GCP Zone where the VM is running"
  value       = module.gitops_host.zone
}

output "public_ip" {
  description = "Static Public IPv4 address assigned to your GitOps Nexus GCP server"
  value       = module.gitops_host.public_ip
}

output "ssh_command" {
  description = "Ready-to-run SSH command to log in to your GCP server"
  value       = "ssh -i ${var.ssh_private_key_path} ${var.ssh_username}@${module.gitops_host.public_ip}"
}

output "gcloud_ssh_command" {
  description = "Fallback SSH command via gcloud CLI"
  value       = "gcloud compute ssh ${module.gitops_host.instance_name} --zone=${module.gitops_host.zone} --project=${var.gcp_project_id}"
}

output "application_http_url" {
  description = "Initial HTTP URL for accessing the server before SSL setup"
  value       = "http://${module.gitops_host.public_ip}"
}

output "deployment_instructions" {
  description = "Summary of next steps to deploy GitOps Nexus on GCP"
  value       = <<EOT
==============================================================================
GCP Server Provisioned!
==============================================================================
1. Point your DuckDNS domain (e.g. kunjdevgcp.duckdns.org) to:
   ${module.gitops_host.public_ip}

2. SSH into the server:
   ssh -i ${var.ssh_private_key_path} ${var.ssh_username}@${module.gitops_host.public_ip}

3. Wait until startup provisioning finishes (~2 min):
   tail -f /var/log/gitops-startup.log
   (Ready when /var/log/startup_complete.flag exists)

4. Clone your GitOps repository into ${var.app_dir}:
   git clone <YOUR_GIT_REPO_URL> ${var.app_dir}
   cd ${var.app_dir}

5. Configure environment secrets:
   cp .env.production.example .env
   nano .env

6. Deploy containers (starts on HTTP first):
   chmod +x deploy/deploy.sh deploy/setup-ssl.sh
   ./deploy/deploy.sh

7. Enable Let's Encrypt HTTPS:
   ./deploy/setup-ssl.sh <YOUR_DOMAIN> <YOUR_EMAIL>
==============================================================================
EOT
}
