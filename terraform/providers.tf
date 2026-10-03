# LactoLedger Infra — Provider configuration

provider "azurerm" {
  features {
    virtual_machine {
      # Explicit, deliberate choice: when `terraform destroy` removes the
      # VM, also delete its OS disk. Without this, deleting a VM can leave
      # an orphaned (still-billed) disk behind — an easy way to quietly
      # burn student credit on a resource nobody is using.
      delete_os_disk_on_deletion = true
    }
  }
}

# No subscription_id / tenant_id hardcoded here: this provider block
# relies on `az login` having set your active subscription context
# (confirmed via `az account show` during the pre-flight checklist).
# This keeps the codebase free of any account-identifying values.
