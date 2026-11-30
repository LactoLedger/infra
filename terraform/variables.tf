# LactoLedger Infra — Input variables
#
# Every value here traces back to an answer you gave in the pre-Terraform
# checklist. Defaults are set only where you explicitly confirmed one;
# anything security-sensitive has NO default, so a bare `terraform apply`
# without a tfvars file fails loudly instead of deploying something wrong.

# ---------------------------------------------------------------------------
# Naming & environment (C1, C2)
# ---------------------------------------------------------------------------

variable "name_prefix" {
  description = "Prefix applied to all resource names, per ubiquitous-language project naming (C1)."
  type        = string
  default     = "lactoledger"
}

variable "environment" {
  description = "Environment tag. Single demo environment per project decision (C2) — no staging/prod split in this pilot infra."
  type        = string
  default     = "demo"
}

# ---------------------------------------------------------------------------
# Region & sizing (A1)
# ---------------------------------------------------------------------------

variable "location" {
  description = <<-EOT
    Azure region. Confirmed as Central India (centralindia) — the only
    unrestricted, low-latency-to-Sri-Lanka region for Standard_B2ats_v2
    under this Azure for Students subscription (verified via
    `az vm list-skus --location centralindia --size Standard_B2ats_v2`,
    restrictions: []). Do not change without re-running that check for
    the new region — restrictions are per-subscription, not global.
  EOT
  type        = string
  default     = "centralindia"
}

variable "vm_size" {
  description = <<-EOT
    VM SKU. Standard_B2ats_v2 = 2 vCPU, 1 GiB RAM, AMD, no local temp
    disk. Chosen for minimum cost (Option D, ~$5-8/month) with 1 GiB
    swap compensating for the small RAM (see cloud-init.yaml.tftpl).
    KNOWN RISK (flagged, accepted by project owner): 1 GiB RAM is tight
    for Spring Boot + MySQL + Caddy together. The T4 memory-soak-test
    phase in the README is the gate that decides if this size survives
    contact with the real app. Bumping this to Standard_B2s (4 GiB,
    ~$30/month) is a one-line fix if T4 fails.
  EOT
  type        = string
  default     = "Standard_B2ats_v2"
}

# ---------------------------------------------------------------------------
# Disk (C4 — explicit override of original SSD default)
# ---------------------------------------------------------------------------

variable "os_disk_storage_account_type" {
  description = <<-EOT
    OS disk tier. Standard_LRS (HDD) per explicit instruction: "No.
    Please use the HDD. It's cost effective. The slowness is ok at this
    time." This compounds with swap-on-disk I/O — recorded as an
    accepted trade-off in ADR-002, not an oversight.
  EOT
  type        = string
  default     = "Standard_LRS"
}

variable "os_disk_size_gb" {
  description = "OS disk size in GB. 30 GB is enough for the OS, Docker images, MySQL data directory, and the Proof of Payment file store at pilot scale."
  type        = number
  default     = 30
}

# ---------------------------------------------------------------------------
# Networking / access (A2, B2, C6)
# ---------------------------------------------------------------------------

variable "admin_source_ip" {
  description = <<-EOT
    Your public IP address (NOT a LAN/private address), in CIDR form,
    e.g. "103.21.164.53/32". SSH (port 22) in the NSG is restricted to
    this address only. Obtained via `curl ifconfig.me`, confirmed as
    103.21.164.53. If your ISP changes your IP, update this variable
    and re-run `terraform apply` — that is the ONLY step needed to
    restore your SSH access; nothing else in the stack is affected.
  EOT
  type        = string
  # No default: forces the operator to state this deliberately every
  # time, since a stale IP silently locks you out rather than erroring.
}

variable "github_actions_deploy_cidr_placeholder" {
  description = <<-EOT
    Reserved. The GitHub Actions deploy workflow manages its OWN
    temporary NSG rule via the Azure CLI (add before deploy, remove
    after) rather than a static Terraform-managed rule, because the
    runner's IP is different on every run. See docs/RUNBOOK.md
    (section 5, "Temporary deploy SSH rule") for the exact az commands. This
    variable exists only so the design decision is documented next to
    the other network variables; it is not consumed by any resource.
  EOT
  type        = string
  default     = "managed-by-cicd-workflow-not-terraform"
}

variable "public_ip_allocation_method" {
  description = "Static, confirmed (C6) — required so the DuckDNS A record stays valid across VM restarts. NOTE: verify current Azure pricing for Static Standard-SKU public IPs against your subscription before relying on this being free; Basic-SKU static IPs have historically had a small hourly charge."
  type        = string
  default     = "Static"
}

# ---------------------------------------------------------------------------
# SSH access (A3, C8)
# ---------------------------------------------------------------------------

variable "ssh_public_key" {
  description = "Public SSH key (OpenSSH format, e.g. contents of id_ed25519.pub) for the provisioning admin user. NEVER put a private key here."
  type        = string
  # No default: must be supplied explicitly in terraform.tfvars.
}

variable "deploy_ssh_public_key" {
  description = <<-EOT
    Public SSH key (OpenSSH, one line) for the restricted 'deploy' user.
    Generate the keypair on YOUR machine (docs/RUNBOOK.md section 4); the
    private key never goes in Terraform. cloud-init installs it as
    `restrict,command="sudo -n /usr/local/sbin/lactoledger-deploy" <key>`.
  EOT
  type        = string
  # No default: a missing key must fail loudly.

  validation {
    condition     = can(regex("^(ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|ssh-rsa) [A-Za-z0-9+/]+={0,3}( [A-Za-z0-9@._-]+)?$", var.deploy_ssh_public_key))
    error_message = "deploy_ssh_public_key must be a single-line OpenSSH public key (ssh-ed25519, ecdsa-sha2-* or ssh-rsa), optionally followed by a plain comment."
  }
}

variable "image_prefix" {
  description = "Registry path prefix for the app images. Images are <prefix>/lactoledger-backend:<sha> and <prefix>/lactoledger-frontend:<sha>."
  type        = string
  default     = "ghcr.io/lactoledger"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9./_-]*[a-z0-9]$", var.image_prefix))
    error_message = "image_prefix must be lowercase, without a trailing slash (e.g. ghcr.io/lactoledger)."
  }
}

variable "admin_username" {
  description = "Provisioning admin username (C8). Used only for initial setup and break-glass access; day-to-day deploys use the separate, more restricted 'deploy' user created by cloud-init."
  type        = string
  default     = "azureuser"
}

# ---------------------------------------------------------------------------
# DNS (A4)
# ---------------------------------------------------------------------------

variable "dns_hostname" {
  description = <<-EOT
    The single DuckDNS hostname serving both frontend and backend
    (option (a) confirmed: one origin, backend under /api). You must
    create/claim this exact name at https://www.duckdns.org and, after
    the first `terraform apply`, point its A record at the
    `public_ip_address` output. Terraform does NOT manage DuckDNS itself
    (no official, actively-maintained Terraform provider was verified
    for it at time of writing) — this is a manual one-time step,
    documented in docs/RUNBOOK.md.
  EOT
  type        = string
  default     = "lactoledger-project.duckdns.org"
}

# ---------------------------------------------------------------------------
# Application (D1, D4)
# ---------------------------------------------------------------------------

variable "backend_internal_port" {
  description = "Port Spring Boot listens on inside the Docker network. Never published to the public internet directly — only Caddy (443/80) is internet-facing; Caddy reverse-proxies /api/* to this port over the internal Docker network."
  type        = number
  default     = 8080
}

variable "timezone" {
  description = "VM system timezone. UTC confirmed (D4) — all server timestamps, logs, and PDPA consent-log entries are UTC; convert to Asia/Colombo only at the UI layer."
  type        = string
  default     = "UTC"
}

# ---------------------------------------------------------------------------
# Swap (Option D, C5)
# ---------------------------------------------------------------------------

variable "swap_size_mb" {
  description = "Swapfile size in MB, created by cloud-init on the OS disk (this VM size has no local temp disk to use instead). 1024 = 1 GiB per Option D decision."
  type        = number
  default     = 1024
}

variable "swappiness" {
  description = "vm.swappiness sysctl value. Kept low (10) to reduce unnecessary swapping — this is a burstable VM, and excess swap I/O also burns CPU credits, which would throttle the VM further. Not zero, because some swap use is the entire point of Option D."
  type        = number
  default     = 10
}
