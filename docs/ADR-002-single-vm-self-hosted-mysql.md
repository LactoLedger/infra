# ADR-002: Single VM, self-hosted MySQL, no HA, demo-grade backups

## Status
Accepted — 2026-09-27

## Context
Cost minimization is the dominant constraint (project owner: "we should
use minimum monthly credits", "avoid extra charges"). The purpose of
this infra is to have LactoLedger up and demonstrable at the final-year
viva, not to run a production dairy-cooperative system indefinitely.

Managed MySQL (Azure Database for MySQL Flexible Server) and a larger
VM were both considered and rejected on cost grounds. A
`Standard_B2ats_v2` VM (2 vCPU, 1 GiB RAM, no local temp disk) plus a
1 GiB swapfile was chosen instead (project owner's explicit "Option D").

Region: **Central India** — of the five regions unrestricted for this
Azure for Students subscription (uaenorth, centralindia, malaysiawest,
southeastasia, indonesiacentral), `Standard_B2ats_v2` is confirmed
available (empty `restrictions` in `az vm list-skus`) in centralindia,
malaysiawest, and indonesiacentral, but NOT in uaenorth or
southeastasia (both showed `NotAvailableForSubscription` for at least
one zone). Central India was chosen among the three viable options for
its geographic proximity to Sri Lanka.

## Decision
1. **One VM runs everything**: MySQL, the Spring Boot backend, and
   Caddy, all as Docker containers, via Docker Compose. No managed
   database, no load balancer, no second VM, no Kubernetes.
2. **MySQL is self-hosted** in a container with no host-port exposure
   (no `0.0.0.0:3306` binding). The Azure NSG additionally has an
   explicit deny rule for port 3306 as defense in depth.
3. **OS disk is Standard HDD (`Standard_LRS`)**, not SSD, per explicit
   project owner instruction, accepting slower I/O — which compounds
   with swap-on-disk — as a deliberate cost/performance trade-off.
4. **Backups and encryption-at-rest for the self-hosted MySQL instance
   are explicitly OUT OF SCOPE for this infra layer**, per project
   owner instruction: "don't think of the MySQL backups and encryption
   ... this is the demo platform for VIVA." This is a conscious
   acceptance of risk for a pilot/demo system, not an oversight.

## Consequences
- **REQ-NF-SEC-3.1 (AES-256 at rest) is NOT satisfied at the
  infrastructure layer by this decision.** If any PII or bank-account
  data is seeded into this demo environment, that requirement is
  unmet unless satisfied at the *application* layer instead (e.g.
  column-level encryption for `bank_account_number`, which is TBD-16
  and remains open regardless of hosting choice). This ADR does not
  resolve TBD-16 — flagging it again here, as required by project
  instructions §1, so it is not silently lost.
- **No backup/restore capability exists.** A disk failure, a bad
  `docker compose down -v`, or an accidental `rm` loses all Ledger
  data with no recovery path. This is acceptable for demo data
  recreated before a viva; it would NOT be acceptable for any real
  Farmer's financial data. This distinction must be stated explicitly
  in the dissertation's evaluation/limitations section.
- **No high availability.** A VM reboot, Azure maintenance event, or
  crash causes visible downtime. REQ-NF-SCAL-6.1 (stateless app tier)
  is still technically satisfied by the *application* — it holds no
  server-side session state — but Proof of Payment files stored on
  local disk (see ADR-004) are host-local state, which would block
  actually scaling horizontally if this were ever more than a single
  VM. Documented as a known limitation.
- Recommended mitigation, at minimum before the viva: a manual,
  ad hoc `mysqldump` taken shortly before the demo, kept off the VM
  (e.g. on the project owner's own machine), purely as a "restore the
  demo if something breaks the night before" safety net — not
  presented as a PDPA-compliant backup regime.

## Alternatives considered
- Azure Database for MySQL Flexible Server (managed, automated
  backups, encryption at rest by default) — rejected on cost grounds
  for this pilot; documented here so the trade-off is visible if
  scope ever expands beyond the academic pilot.
- A second, smaller VM dedicated to backups — rejected as unnecessary
  DevOps overhead for a system explicitly scoped as a demo.
