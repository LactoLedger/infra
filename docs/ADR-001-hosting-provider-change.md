# ADR-001: Hosting provider change — DigitalOcean to Azure

## Status
Accepted — 2026-09-27

## Context
The project instructions and SRS §2.4 originally fixed hosting as
DigitalOcean (Basic Droplet + Managed MySQL, ~$21/month), justified by
a GitHub Student Developer Pack DigitalOcean credit partnership.

That partnership has since ended (confirmed by the project owner). The
project owner separately holds an Azure for Students subscription with
$100 credit, confirmed valid until April 2027 (per project owner,
unverified against Microsoft's general terms, which state 12 months
from activation — the project owner's own portal figure should be
treated as authoritative for their account).

## Decision
Move hosting to Microsoft Azure. Architecture intent is preserved: a
single Linux VM running Docker Compose, in place of DigitalOcean's
Droplet, with no managed database service (see ADR-002 for why).

## Consequences
- SRS §2.4 deployment target line must be updated (see the redline at
  the end of this document).
- REQ-NF-SEC-3.x, REQ-NF-RELY-5.x, REQ-NF-SCAL-6.1 are unaffected —
  they describe required properties of the system, not the cloud
  vendor.
- Azure for Students restricts deployable regions per-subscription
  (confirmed: uaenorth, centralindia, malaysiawest, southeastasia,
  indonesiacentral for this subscription — see ADR-002 for the region
  choice among these).
- Because Azure for Students has no card on file, the VM will simply
  stop working when credit is exhausted, rather than incurring a
  surprise charge. This is documented as a known end-of-life path, not
  a defect (see docs/RUNBOOK.md, "After the credits end").

## SRS redline
> **§2.4 Deployment Target** — Microsoft Azure (single Linux VM,
> Docker Compose), funded by Azure for Students credits. Original
> proposal target was DigitalOcean (~$21/month); see ADR-001.
