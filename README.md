# LactoLedger — Infrastructure (Terraform)

Infrastructure-as-code for the LactoLedger demo environment: a single
Azure Linux VM running MySQL, the Spring Boot backend, and Caddy via
Docker Compose. Built for a cost-minimized, solo-developer academic
pilot — see `docs/ADR-*.md` for why each decision was made this way,
and `docs/RUNBOOK.md` for how to operate it day to day.

## What this creates

| Resource | Purpose |
|---|---|
| Resource Group | Container for everything below; `terraform destroy` removes it all |
| VNet + Subnet | Private network for the VM |
| Network Security Group | Firewall: 22 (your IP only), 80, 443 allowed; 3306 explicitly denied |
| Static Public IP | Stable address for the DuckDNS A record |
| Network Interface | Attaches the VM to the subnet and public IP |
| Linux VM (`Standard_B2ats_v2`) | Runs MySQL + Spring Boot + Caddy via Docker Compose, provisioned by cloud-init |

**Not created here, and deliberately so** (see the ADRs): a managed
database, object storage for Proof of Payment files, a load balancer,
a second VM for CI/CD, or any backup infrastructure.

## Prerequisites

- Terraform >= 1.7.0 (you have 1.15.4 — fine, no need to upgrade for this)
- Azure CLI, logged in (`az login`) with the "Azure for Students"
  subscription active
- An SSH keypair (`ssh-keygen -t ed25519`)
- A DuckDNS account and a claimed subdomain

## Quick start

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# review/edit terraform.tfvars — your IP and SSH key are pre-filled
# from the values you provided; update admin_source_ip if your IP
# has changed since

terraform init
terraform plan
terraform apply
```

Then follow `docs/RUNBOOK.md` starting at "Point DuckDNS at the VM".

## Cost summary (verify current pricing before relying on these)

| Item | Estimate | Notes |
|---|---|---|
| `Standard_B2ats_v2` VM | ~$5-8/month | Central India pricing; verify in the Azure Portal calculator |
| OS disk (30 GB, Standard HDD) | A few dollars/month | Explicit HDD choice for cost, per project owner |
| Static Public IP (Standard SKU) | Small, possibly a few dollars/month | Verify current Azure pricing for your subscription type |
| MySQL, backups, encryption | $0 | Self-hosted, not managed — see ADR-002 for the trade-off this implies |
| Object storage for Proof of Payment | $0 | Stored on the VM disk instead — see ADR-004 |

Set a budget alert in Azure Cost Management before your first
`terraform apply` — this is free and is your safety net against
surprises, even though credit exhaustion just disables services rather
than charging you.

## Repository layout

```
infra/
├── terraform/
│   ├── versions.tf                    # Terraform + provider version pins
│   ├── providers.tf                   # azurerm provider config
│   ├── variables.tf                   # every input, documented and traced to your answers
│   ├── main.tf                        # resource group
│   ├── network.tf                     # VNet, subnet, NSG, public IP, NIC
│   ├── vm.tf                          # the VM + cloud-init wiring
│   ├── cloud-init.yaml.tftpl          # first-boot provisioning script
│   ├── outputs.tf                     # public IP, SSH command, hostname
│   ├── terraform.tfvars.example       # copy to terraform.tfvars and fill in
│   └── .gitignore                     # excludes state, tfvars, plan files
├── stack/                             # what runs on the VM (embedded into cloud-init)
│   ├── docker-compose.yml             # mysql + backend + web
│   ├── Caddyfile                      # web tier config (imports the image's snippet)
│   ├── lactoledger-deploy             # root-only deploy script, run via the restricted deploy key
│   ├── local-test.sh                  # local smoke test with throwaway secrets
│   ├── *.env.example                  # stack, backend and db settings (real *.env are ignored)
│   └── .gitignore
├── .gitattributes                     # LF line endings for stack/, *.sh, *.tftpl
└── docs/
    ├── ADR-001-hosting-provider-change.md
    ├── ADR-002-single-vm-self-hosted-mysql.md
    ├── ADR-003-cicd-github-actions.md
    ├── ADR-004-proof-of-payment-local-disk.md
    ├── ADR-005-deploy-mechanism-and-stack-security.md
    └── RUNBOOK.md                      # operational procedures
```

## Known limitations — read before the viva

This infra makes several explicit cost-driven trade-offs: no automated
backups, no infra-layer encryption at rest, no high availability, and
a memory-constrained VM compensated by swap. Every one of these is
documented as a *deliberate, accepted* decision in the ADRs, not an
oversight — because a reviewer asking "why doesn't this have backups?"
deserves "here is the ADR where that was decided and why" rather than
silence. See `docs/RUNBOOK.md` §11 for the full list.

## Outstanding TBDs this infra does NOT resolve

Per project instructions §1, these remain genuinely open and this
codebase only isolates them behind configuration, never bakes in a
silent answer:

- **TBD-06** (JWT expiry length) — left as an env var, no value chosen here
- **TBD-09** (SMS retry/backoff) — application-layer concern, not infra
- **TBD-14** (SMS failure response shape) — application-layer concern
- **TBD-16** (bank account encryption approach) — ADR-002/004 flag
  that infra-layer encryption is absent; the application-layer
  decision is still yours to make
