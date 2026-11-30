# LactoLedger Infra — the VM
#
# Single Standard_B2ats_v2 Linux VM running the entire demo stack
# (MySQL + Spring Boot backend + Caddy) via Docker Compose, per ADR-002
# ("single VM, no managed services, no HA — explicitly accepted
# trade-off for a solo-developer academic pilot").

locals {
  # Files from ../stack/ are embedded base64 so they stay byte-exact.
  cloud_init = templatefile("${path.module}/cloud-init.yaml.tftpl", {
    swap_size_mb            = var.swap_size_mb
    swappiness              = var.swappiness
    timezone                = var.timezone
    dns_hostname            = var.dns_hostname
    image_prefix            = var.image_prefix
    deploy_ssh_public_key   = var.deploy_ssh_public_key
    stack_compose_b64       = filebase64("${path.module}/../stack/docker-compose.yml")
    stack_caddyfile_b64     = filebase64("${path.module}/../stack/Caddyfile")
    stack_env_example_b64   = filebase64("${path.module}/../stack/stack.env.example")
    backend_env_example_b64 = filebase64("${path.module}/../stack/backend.env.example")
    db_env_example_b64      = filebase64("${path.module}/../stack/db.env.example")
    deploy_script_b64       = filebase64("${path.module}/../stack/lactoledger-deploy")
  })
}

# Azure custom data is limited to 64 KB. Fail at plan time, not at boot.
resource "terraform_data" "custom_data_size_guard" {
  lifecycle {
    precondition {
      condition     = length(base64encode(local.cloud_init)) <= 65535
      error_message = "cloud-init custom data exceeds Azure's 64 KB limit; shrink the files in stack/."
    }
  }
}

resource "azurerm_linux_virtual_machine" "app" {
  name                = "${var.name_prefix}-${var.environment}-vm"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  size                = var.vm_size

  admin_username                  = var.admin_username
  disable_password_authentication = true

  network_interface_ids = [
    azurerm_network_interface.main.id,
  ]

  admin_ssh_key {
    username   = var.admin_username
    public_key = var.ssh_public_key
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = var.os_disk_storage_account_type
    disk_size_gb         = var.os_disk_size_gb
  }

  # Ubuntu 24.04 LTS (C3). LTS chosen for the longest support window
  # available to a project that may sit untouched between viva prep
  # sessions.
  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  custom_data = base64encode(local.cloud_init)

  depends_on = [terraform_data.custom_data_size_guard]

  tags = {
    project     = "LactoLedger"
    environment = var.environment
  }

  lifecycle {
    # cloud-init only runs on FIRST boot. If you change a value that
    # feeds into cloud-init.yaml.tftpl (e.g. swap_size_mb) after the VM
    # already exists, Terraform cannot silently "update" custom_data on
    # a running VM — Azure does not support that. This explicit
    # ignore_changes documents that reality instead of letting Terraform
    # show a confusing perpetual diff. To apply a cloud-init change,
    # `terraform taint azurerm_linux_virtual_machine.app` and re-apply
    # (this DESTROYS AND RECREATES the VM — see the warning in
    # docs/RUNBOOK.md before ever running that command).
    ignore_changes = [custom_data]
  }
}
