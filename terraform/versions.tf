# LactoLedger Infra — Terraform & provider version pins
#
# Pinning matters here because this is a solo, part-time project (WIP=1):
# an unpinned provider that changes behavior between `apply` runs months
# apart is a debugging session you do not have time for during a viva
# crunch. Verify these against your installed versions before first use:
#   terraform -version
#   (the azurerm version below is checked against the Terraform Registry
#    at https://registry.terraform.io/providers/hashicorp/azurerm/latest)
#
# Your `terraform -version` output showed v1.15.4 installed (latest at
# time of writing was 1.16.4). This config only requires >= 1.7.0 for the
# language features used (optional object attributes, moved blocks are
# NOT used here), so 1.15.4 is fine. Upgrade when convenient, not urgently.

terraform {
  required_version = ">= 1.7.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 3.116"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Local state, confirmed (C7). Kept out of git via .gitignore.
  # Rationale (ADR-003): remote state (Azure Storage) is a second billed
  # resource to manage for a single-developer demo project. If the local
  # state file is lost, recovery is `terraform import` per-resource or a
  # clean re-apply — acceptable for a project this size, not for a team.
  backend "local" {
    path = "terraform.tfstate"
  }
}
