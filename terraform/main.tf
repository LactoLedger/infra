# LactoLedger Infra — Resource Group

resource "azurerm_resource_group" "main" {
  name     = "${var.name_prefix}-${var.environment}-rg"
  location = var.location

  tags = {
    project     = "LactoLedger"
    environment = var.environment
    managed_by  = "terraform"
  }
}
