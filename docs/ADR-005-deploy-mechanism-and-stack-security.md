# ADR-005: Restricted deploy user, DB traffic on the Docker network, one HSTS value

## Status
Accepted — 2026-11-30

## Context
The stack (MySQL, backend, Caddy web tier) runs on one VM (ADR-002) and
must be deployable by a key that can be stored somewhere less trusted
than the admin's own machine (e.g. CI), without that key becoming root.

## Decision
1. **Database traffic stays on the internal Docker network** (no published
   port) and the backend connects with `sslMode=REQUIRED`. This encrypts
   the connection but does **not verify the server's identity** (that
   would need `VERIFY_CA`/`VERIFY_IDENTITY` and a provisioned CA). It is
   accepted because the only peer reachable on that network is the MySQL
   container. `sslMode=DISABLED` must never be used.
2. **Restricted deploy user.** `deploy` has no groups (not `docker`), a
   locked password, and one SSH key installed as
   `restrict,command="sudo -n /usr/local/sbin/lactoledger-deploy"`. A
   sudoers entry allows only that script with no arguments. The script
   accepts a size-capped tar of five fixed filenames, parses it strictly
   (never sourced/eval'd), builds image names only from the root-owned
   `stack.env` prefix plus a 40-hex tag, and never prints secrets. The
   key pair is generated on the owner's machine.
3. **One HSTS max-age: 30 days (2592000 s)**, defined once in `stack.env`
   and passed to both the backend and the web image. Caddy adds no
   headers on `/api` responses, so the browser sees a single
   `Strict-Transport-Security` header.
4. **Flyway is forward-only.** Rolling back to the previous image does
   not roll back the database schema, so a rollback can fail if a newer
   migration is incompatible with the older code. The deploy script
   therefore never restores the database automatically (it would discard
   Ledger entries); it only takes a pre-deploy dump.

## Consequences
- A leaked deploy key can redeploy arbitrary images from the configured
  registry prefix to this VM, but cannot get a shell or read other files.
  The tar stream carries secrets, so it must only travel over SSH.
- Pre-deploy dumps (newest 3, root-only, same disk) are a convenience,
  not a backup regime: they exclude Proof of Payment files and hold
  Ledger data in plaintext. This does not change ADR-002's position.
- TBD-37 (encryption at rest) is not resolved here.
