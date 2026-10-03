# ADR-003: CI/CD via GitHub Actions, Jenkins evaluated and rejected

## Status
Accepted — 2026-09-27

## Context
Project instructions §8 names GitHub Actions as the intended CI/CD
tool. The project owner asked for an explicit comparison against
Docker + Jenkins before committing.

The decisive constraint: the target VM
(`Standard_B2ats_v2`, 1 GiB RAM) has no spare memory for a CI server.
Jenkins alone typically requires several hundred MB to 1 GB+ of RAM,
which would compete directly with the application stack (MySQL +
Spring Boot + Caddy) already tightly budgeted against that same 1 GiB
(see ADR-002 and terraform/cloud-init.yaml.tftpl memory limits).

| Criterion | GitHub Actions | Docker + Jenkins |
|---|---|---|
| Extra infra cost | $0 for the scope needed | Needs a second host (the VM cannot spare the RAM) |
| RAM competition with the app | None (runs on GitHub's infra) | Would starve MySQL/Spring Boot on this VM |
| Setup effort | Small YAML files in-repo | Install, plugin management, Jenkinsfile, ongoing patching |
| Security surface | Managed by GitHub; secrets in GitHub Secrets | Self-managed server, a known attack target if internet-facing |
| Fit with solo, part-time, WIP=1 | Yes | No — adds a system to maintain |

## Decision
Use **GitHub Actions** for both the CI workflow (build, jqwik property
tests, PIT mutation gate, dependency scan) and the CD workflow (build
image, push to GHCR, deploy over SSH).

Jenkins is not deployed. This ADR itself is the artifact standing in
for it in the dissertation's tool-comparison discussion.

## Deploy access design
The CD workflow needs SSH access to the VM, but the NSG restricts port
22 to the project owner's single static IP (see network.tf). GitHub
Actions runners do not have a fixed IP range narrow enough to
allowlist permanently without materially widening the attack surface.

Decision (confirmed by project owner): the deploy workflow
**temporarily** opens an NSG rule scoped to the runner's current public
IP immediately before deploying, and **removes it** immediately after,
using an Azure service principal stored in GitHub Secrets. See
docs/RUNBOOK.md, "Temporary deploy SSH rule", for the exact `az`
commands and the associated risk if a workflow run is interrupted
before cleanup (the rule must be checked for and removed manually in
that case).

## Consequences
- No standing SSH access exists from GitHub's IP ranges — the window
  is open only for the duration of an actual deploy.
- The deploy workflow requires an Azure service principal with
  `Network Contributor` scoped to the resource group (NOT a
  subscription-wide role) — least privilege, so a leaked GitHub secret
  cannot touch other resources.
- If a workflow is cancelled mid-run, a stale NSG rule could be left
  open. The runbook includes a manual check-and-remove step for this
  case.
