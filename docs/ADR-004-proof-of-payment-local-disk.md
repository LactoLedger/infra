# ADR-004: Proof of Payment files stored on local VM disk

## Status
Accepted — 2026-09-27

## Context
Per KB §3 Rule 5 and REQ-FUNC-DISB.3, every Disbursement (BANK or CASH)
requires a mandatory Proof of Payment file (PDF or photo) before it can
reach `CONFIRMED` status and reduce the Farmer's Ledger balance. The
file itself must be encrypted at rest (REQ-NF-SEC-3.1) and, because a
`CONFIRMED` Disbursement is immutable (Invariant 6), its Proof of
Payment must be retained indefinitely.

Azure Blob Storage (with SAS URLs) was the natural managed alternative,
but was rejected here for the same reason as a managed database in
ADR-002: it is an extra billed resource for a cost-minimized demo
pilot, and the project owner's direction throughout this session has
been to keep everything on the single VM.

## Decision
Proof of Payment files are stored in `/opt/lactoledger/proofs/` on the
VM's OS disk — a directory that is:
- **Not served directly by Caddy.** There is no static file route to
  this path in the Caddyfile; files are only reachable through an
  authenticated backend endpoint that must check Collection Center
  ownership before returning a file (Invariant 8 / inquiry isolation).
- **`chmod 700`, owned by UID/GID 10001** (the backend container's user,
  which must write there) at the OS level; not root-owned, and not
  readable by other host users.
- **Application-encrypted before write**, not merely relying on disk
  encryption, since Azure disk-level encryption defaults were not
  verified for this subscription at time of writing (flagged, not
  assumed).

## Consequences
- **This is host-local state.** It ties Proof of Payment files to this
  one VM's disk, which is consistent with the single-VM architecture
  (ADR-002) but would need to change (e.g. to Blob Storage) before any
  future horizontal scaling, per REQ-NF-SCAL-6.1's intent. Documented
  as a known limitation, not a violation, since the requirement is
  about the *application* being stateless (JWT, no sessions), which it
  still is.
- **Included in the same "no backups" risk as ADR-002.** Losing the
  disk loses both the database AND the Proof of Payment evidence for
  every Disbursement ever confirmed — arguably worse than losing the
  database alone, since Invariant 6 makes these records permanent by
  design. If any manual pre-viva backup is taken (ADR-002's mitigation
  suggestion), it must include this directory, not just a
  `mysqldump`.
- Encryption-at-rest for this directory is implemented at the
  **application** layer (encrypt-before-write), which is a design
  commitment for the backend codebase, not something Terraform or
  cloud-init can enforce — noted here so it is not lost between the
  infra and application workstreams.

## Alternatives considered
- Azure Blob Storage, private container, SAS URLs — rejected on cost
  grounds for the pilot; would be the natural next step if scope
  expands past the academic demo.
- Encrypted LUKS volume as a separate attached disk — rejected as
  unnecessary complexity for a project already accepting "demo-grade"
  data durability per ADR-002.
