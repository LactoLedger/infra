# LactoLedger Infra — Networking: VNet, Subnet, NSG, Public IP, NIC
#
# Firewall posture (per project instructions §8 and §9):
#   - 22 (SSH): admin_source_ip ONLY. GitHub Actions adds/removes its own
#     temporary rule at deploy time (see docs/RUNBOOK.md) — Terraform does
#     NOT manage that rule, because the runner's IP changes every run and
#     baking it into state would cause needless diffs/drift.
#   - 80 (HTTP): open, redirects to HTTPS at the Caddy layer.
#   - 443 (HTTPS): open, the only real entry point to the app.
#   - 3306 (MySQL): NEVER exposed. MySQL runs in a container reachable
#     only on the internal Docker network — there is no NSG rule for it
#     because there must never be a reason to add one.
#   - Everything else: implicit deny (Azure NSG default).

resource "azurerm_virtual_network" "main" {
  name                = "${var.name_prefix}-${var.environment}-vnet"
  address_space       = ["10.20.0.0/16"]
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name

  tags = {
    project     = "LactoLedger"
    environment = var.environment
  }
}

resource "azurerm_subnet" "app" {
  name                 = "${var.name_prefix}-app-subnet"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.20.1.0/24"]
}

resource "azurerm_network_security_group" "main" {
  name                = "${var.name_prefix}-${var.environment}-nsg"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name

  security_rule {
    name                       = "AllowSSHFromAdminOnly"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "22"
    source_address_prefix      = var.admin_source_ip
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "AllowHTTP"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "80"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "AllowHTTPS"
    priority                   = 120
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }

  # Explicit deny for MySQL's default port, belt-and-braces on top of the
  # implicit default-deny. This makes the "never expose 3306" invariant
  # visible in the Terraform diff/plan output for anyone reviewing it
  # (including you, in six months, during dissertation write-up).
  security_rule {
    name                       = "DenyMySQLFromInternet"
    priority                   = 200
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "3306"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }

  tags = {
    project     = "LactoLedger"
    environment = var.environment
  }
}

resource "azurerm_subnet_network_security_group_association" "app" {
  subnet_id                 = azurerm_subnet.app.id
  network_security_group_id = azurerm_network_security_group.main.id
}

resource "azurerm_public_ip" "main" {
  name                = "${var.name_prefix}-${var.environment}-pip"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  allocation_method   = var.public_ip_allocation_method
  sku                 = "Standard" # Standard SKU required for Static allocation

  tags = {
    project     = "LactoLedger"
    environment = var.environment
  }
}

resource "azurerm_network_interface" "main" {
  name                = "${var.name_prefix}-${var.environment}-nic"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name

  ip_configuration {
    name                          = "internal"
    subnet_id                     = azurerm_subnet.app.id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.main.id
  }

  tags = {
    project     = "LactoLedger"
    environment = var.environment
  }
}
