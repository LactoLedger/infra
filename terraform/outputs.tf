# LactoLedger Infra — Outputs
#
# Deliberately minimal and non-sensitive: no secrets, no private key
# material. Just enough for the operator to connect and to fill in the
# DuckDNS A record.

output "public_ip_address" {
  description = "Static public IP of the VM. Point the DuckDNS A record for var.dns_hostname at this address."
  value       = azurerm_public_ip.main.ip_address
}

output "ssh_command" {
  description = "Ready-to-use SSH command for the provisioning admin user."
  value       = "ssh ${var.admin_username}@${azurerm_public_ip.main.ip_address}"
}

output "dns_hostname" {
  description = "The hostname you must point at public_ip_address on DuckDNS before Caddy can obtain a TLS certificate."
  value       = var.dns_hostname
}

output "resource_group_name" {
  description = "Resource group containing all LactoLedger demo infra. Deleting this resource group deletes everything Terraform created here."
  value       = azurerm_resource_group.main.name
}

output "vm_name" {
  description = "Name of the VM, for use in `az vm` commands (e.g. start/deallocate) outside Terraform."
  value       = azurerm_linux_virtual_machine.app.name
}
