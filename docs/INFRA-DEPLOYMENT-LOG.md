# LactoLedger — Azure Infrastructure Deployment Log

**Status:** First deployment cycle complete — database layer verified
working, then deliberately destroyed (§9) to validate the cloud-init fix
(§5.5) on a clean VM. Next `terraform apply` will be the first
first-boot test of the corrected `users:` block.
**Infra codebase:** `lactoledger-infra/terraform/` (Terraform, Azure
provider), provisioned via `cloud-init.yaml.tftpl`.
**Related documents:** `docs/ADR-001` through `ADR-004`, `docs/RUNBOOK.md`
(in the `lactoledger-infra` repo). This log records what actually
happened during the first real deployment; the RUNBOOK records the
intended steady-state procedure. Where they diverge, this log is the
source of truth for _why_, and the RUNBOOK/cloud-init have already been
updated to reflect the fix.

---

## 1. Purpose of this document

This is a first-person account of standing up the LactoLedger demo
infrastructure on Azure, including the exact commands run, the problems
hit along the way, their root causes, and the fixes applied — both the
live/manual fix (to unblock the running VM) and the code fix (so the
same problem doesn't recur on a future `terraform apply`).

It exists for three reasons:

1. **Reproducibility** — anyone (including future-me) should be able to
   follow this and reach the same working state.
2. **Viva defense** — this project is assessed in part on engineering
   process, not just the finished artifact. A documented bug, root
   cause, and fix is stronger evidence of competence than a silent
   workaround.
3. **Living document** — if a new issue is found during later infra
   work (e.g. the T4 memory soak test, CI/CD deploy key setup,
   TLS/DuckDNS), it gets added here in the same format, not lost in
   chat history.

**No secrets appear in this document.** Passwords, API keys, and the
private SSH key are referred to by name only, never by value.

---

## 2. Environment and decisions in force

These were settled before any `terraform apply` and are recorded in
full in the infra repo's ADRs. Summarized here for context:

| Decision                                 | Value                                                          | ADR     |
| ---------------------------------------- | -------------------------------------------------------------- | ------- |
| Cloud provider                           | Microsoft Azure (Azure for Students credits)                   | ADR-001 |
| Region                                   | Central India (`centralindia`)                                 | ADR-002 |
| VM size                                  | `Standard_B2ats_v2` (2 vCPU, 1 GiB RAM, no local temp disk)    | ADR-002 |
| OS disk                                  | 30 GB, `Standard_LRS` (HDD, not SSD) — explicit cost choice    | ADR-002 |
| Memory strategy                          | 1 GiB swapfile on the OS disk, swappiness=10 ("Option D")      | ADR-002 |
| Database                                 | Self-hosted MySQL in Docker (no managed DB service)            | ADR-002 |
| Backups/encryption at rest (infra layer) | **Explicitly out of scope** — demo-grade, not production-grade | ADR-002 |
| Proof of Payment storage                 | Local VM disk, app-private directory                           | ADR-004 |
| CI/CD                                    | GitHub Actions (Jenkins evaluated and rejected — RAM budget)   | ADR-003 |
| DNS                                      | Single DuckDNS hostname, `lactoledger-project.duckdns.org`     | —       |
| Terraform state                          | Local, gitignored (no remote backend)                          | —       |

Full reasoning for each is in the ADRs — not repeated here.

---

## 3. Pre-flight checks (run once, before first `apply`)

### 3.1 Confirm Azure subscription and allowed regions

Azure for Students subscriptions restrict which regions and VM SKUs are
usable, and the restriction is per-subscription, not global — it must
be checked directly rather than assumed from documentation.

```bash
az account show --query "{name:name, id:id, state:state}" -o table
```

Expected: `name` = `Azure for Students`, `state` = `Enabled`.

```bash
az policy assignment list --query "[].{name:displayName, params:parameters}" -o json
```

This revealed the subscription's allowed regions:
`uaenorth`, `centralindia`, `malaysiawest`, `southeastasia`,
`indonesiacentral`.

### 3.2 Confirm the target VM size is actually available in each region

A region appearing in the allowed list does **not** guarantee a given
VM SKU is provisionable there — that's a separate, per-SKU restriction.

```bash
az vm list-skus --location <region> --size Standard_B2ats_v2 \
  --resource-type virtualMachines \
  --query "[].{name:name, restrictions:restrictions}" -o json
```

Run once per candidate region. An empty `restrictions: []` means
usable; a `NotAvailableForSubscription` reason code means blocked.

**Result for this subscription:**

| Region             | `Standard_B2ats_v2` available?            |
| ------------------ | ----------------------------------------- |
| `uaenorth`         | ❌ `NotAvailableForSubscription` (zone 2) |
| `centralindia`     | ✅ `restrictions: []`                     |
| `malaysiawest`     | ✅ `restrictions: []`                     |
| `southeastasia`    | ❌ `NotAvailableForSubscription` (zone 3) |
| `indonesiacentral` | ✅ `restrictions: []`                     |

**Central India was chosen** among the three viable options for
geographic proximity to Sri Lanka (ADR-002).

### 3.3 Confirm local tooling versions

```bash
terraform -version
az version
ssh -V
git --version
```

Versions in use at time of writing: Terraform `1.15.4` (Windows), Azure
CLI `2.90.0`, OpenSSH for Windows `9.5p2`, Git `2.53.0`. Terraform's own
update nag (latest was `1.16.4`) was ignored — nothing in the codebase
needs the newer version.

### 3.4 Get the public IP for the SSH firewall rule

```bash
curl ifconfig.me
```

**Note — this changed mid-session.** First reading: `103.21.164.53`.
Later, after reconnecting to the network, it had changed to
`103.21.164.192`. This is expected on a residential/mobile ISP
connection and is covered in §6.3 below — not a bug, but worth
planning for: expect to re-check this value and re-apply whenever SSH
access unexpectedly stops working.

### 3.5 Generate an SSH keypair — **RSA, not ed25519**

**This is the first real finding of the deployment**, not a
pre-existing instruction. The infra codebase was originally handed an
`ed25519` public key (a reasonable, modern default), but:

```
Error: - the provided ssh-ed25519 SSH key is not supported. Only RSA SSH
keys are supported by Azure
```

**Root cause:** `azurerm_linux_virtual_machine`'s `admin_ssh_key` block
only accepts RSA keys. This is an Azure platform constraint, not a
Terraform or `azurerm` provider limitation.

**Fix:** generate an RSA key specifically for this VM:

```bash
ssh-keygen -t rsa -b 4096 -f ~/.ssh/lactoledger_rsa -C "lactoledger-vm"
```

(On Windows, substitute `$env:USERPROFILE\.ssh\lactoledger_rsa` for the
path, or use Git Bash's `~/.ssh/...` form.)

Get the public key to paste into `terraform.tfvars`:

```bash
ssh-keygen -y -f ~/.ssh/lactoledger_rsa
```

**Lesson for next time:** when generating SSH keys for any Azure Linux
VM via `azurerm_linux_virtual_machine`, default to RSA from the start.
Don't assume ed25519 will work just because it's accepted everywhere
else (GitHub, most other cloud providers, OpenSSH itself).

---

## 4. First-time deploy sequence

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# edit terraform.tfvars: set admin_source_ip (from §3.4) and
# ssh_public_key (from §3.5)

az login
az account show   # confirm correct subscription is active

terraform init
terraform plan     # read the full output before applying anything
terraform apply    # type 'yes' when prompted
```

`terraform plan` on a correct configuration shows **8 resources to
add, 0 to change, 0 to destroy**:
`azurerm_resource_group`, `azurerm_virtual_network`, `azurerm_subnet`,
`azurerm_network_security_group`,
`azurerm_subnet_network_security_group_association`,
`azurerm_public_ip`, `azurerm_network_interface`,
`azurerm_linux_virtual_machine`.

**What to check in the plan output before applying:**

- `azurerm_network_security_group` → `AllowSSHFromAdminOnly` rule's
  `source_address_prefix` matches your current IP from §3.4, not a
  stale or wildcard value
- `azurerm_linux_virtual_machine` → `size` = `Standard_B2ats_v2`,
  `location` = `centralindia`, `admin_ssh_key.public_key` starts with
  `ssh-rsa` (not `ssh-ed25519`)
- `azurerm_public_ip` → `allocation_method` = `Static`

`terraform apply` took a few minutes (VM boot + cloud-init). Outputs:

```bash
terraform output
```

Gives `public_ip_address`, `ssh_command`, `dns_hostname`,
`resource_group_name`, `vm_name`.

---

## 5. Finding #2: SSH connection refused — `azureuser` was never created

This was the most significant issue found during deployment, and it
required a multi-step diagnosis because the symptom (a generic
`Permission denied (publickey)`) could plausibly have had several
different causes. The full diagnostic path is recorded here because
the _process_ is as reusable as the fix — the next infra problem may
not be this exact bug, but the same systematic elimination approach
applies.

### 5.1 Symptom

```bash
ssh azureuser@<public_ip>
# azureuser@<ip>: Permission denied (publickey).
```

### 5.2 Diagnostic path (in the order actually followed)

**Check 1 — Windows file permissions on the private key.**
OpenSSH on Windows silently refuses to use a private key with overly
permissive ACLs (e.g. inherited `Everyone:(F)` from the parent
folder), and fails with the same generic "Permission denied" message
as an actual auth rejection — this is a well-known Windows OpenSSH
quirk and was the first, most probable cause to rule out.

```powershell
icacls lactoledger_rsa
```

Found: `Everyone:(I)(F)` — confirmed too-open permissions. Fixed with:

```powershell
icacls lactoledger_rsa /inheritance:r
icacls lactoledger_rsa /grant:r "<DOMAIN>\<username>:(R)"
```

**Caution hit during this step:** the first attempt used
`"$($env:USERNAME):(R)"` without the machine/domain prefix, which
silently failed to grant access and left the file owned by **only**
`NT AUTHORITY\SYSTEM` — i.e. the fix locked the user out of their own
file. Confirmed by `icacls` showing just the SYSTEM entry and SSH then
failing even earlier, with `Load key "lactoledger_rsa": Permission
denied` (a different, more specific error than before — useful signal
that this was now a _local_ file-access problem, not a remote auth
rejection). **Fixed by re-running `/grant:r` with the full
domain-qualified account name** (`DESKTOP-<hostname>\<username>`,
exactly as shown in the original `icacls` output), not a shorthand.

**Lesson:** on Windows, always use the fully-qualified account name
(as printed by a prior `icacls` call) when granting ACLs — environment
variable shorthand can silently resolve incorrectly.

**Check 2 — network reachability.**
After fixing permissions, a retry produced a _different_ error:

```
ssh: connect to host <ip> port 22: Connection timed out
```

This is a distinct failure mode from "Permission denied" — it means
the TCP handshake itself never completed, which happens _before_ any
key exchange. Ruled out key/auth issues entirely and pointed at the
network path (NSG, VM power state, or local network).

Checked, in order:

```bash
curl ifconfig.me   # compare against terraform.tfvars' admin_source_ip
az vm get-instance-view --resource-group <rg> --name <vm> \
  --query "instanceView.statuses[?starts_with(code,'PowerState')].displayStatus" -o tsv
az network nsg rule list --resource-group <rg> --nsg-name <nsg> -o table
```

**Found the actual cause of this particular timeout:** the public IP
had changed (§3.4/§6.3) since `terraform.tfvars` was last applied, so
the NSG was correctly, silently dropping SSH packets from the new IP.
A security-group deny looks exactly like a network timeout from the
client side — it does not produce a rejection message. Updating
`admin_source_ip` in `terraform.tfvars` and re-running `terraform
apply` resolved it (this did not require VM replacement — only the
NSG rule changed).

**Check 3 — back to "Permission denied (publickey)", now with network
and local-key issues ruled out.**
At this point the keys needed to be positively confirmed as matching,
rather than assumed:

```bash
ssh-keygen -y -f lactoledger_rsa
# compare byte-for-byte against terraform.tfvars' ssh_public_key value
```

**Result: they matched exactly.** This ruled out a key-mismatch cause
entirely and meant the problem was server-side.

**Check 4 — verbose SSH to see the actual protocol exchange:**

```bash
ssh -vvv -i lactoledger_rsa azureuser@<ip>
```

Key finding in the output: the TCP connection succeeded, key exchange
succeeded, the client _offered_ the public key, and the **server
rejected it outright** with no further negotiation attempt — i.e. the
server had no record of accepting this key for this user, despite
Terraform's `admin_ssh_key` block supposedly having configured exactly
that.

**Check 5 — ask Azure directly, bypassing SSH and Terraform state:**

```bash
az vm show --resource-group <rg> --name <vm> \
  --query "osProfile.linuxConfiguration.ssh.publicKeys" -o json
```

This confirmed Azure's control plane had the _correct_ public key on
record, at the expected path (`/home/azureuser/.ssh/authorized_keys`).
So the key was correctly configured at the Azure API level — the
failure had to be in what actually happened on the VM's filesystem
during first boot.

**Check 6 — inspect the VM directly via `az vm run-command`, bypassing
SSH entirely** (this is the key diagnostic technique: when SSH itself
is the thing that's broken, use the Azure control-plane's command
execution instead of trying to SSH further):

```bash
az vm run-command invoke --resource-group <rg> --name <vm> \
  --command-id RunShellScript \
  --scripts "ls -la /home/azureuser/ && ls -la /home/azureuser/.ssh/ && cat /home/azureuser/.ssh/authorized_keys"
```

Result:

```
ls: cannot access '/home/azureuser/': No such file or directory
```

**Root cause found: the `azureuser` account did not exist on the VM at
all** — no home directory, no user record, nothing. Azure's control
plane _believed_ it had configured the key correctly (because it had
told cloud-init to do so), but the account itself was never created.

**Check 7 — confirm why, and scope the damage:**

```bash
az vm run-command invoke --resource-group <rg> --name <vm> \
  --command-id RunShellScript \
  --scripts "cat /etc/passwd | grep -E 'azureuser|deploy' && ls -la /home/ && cloud-init status --long"
```

Result: `/etc/passwd` listed **only** the `deploy` user — the one
explicitly defined in `cloud-init.yaml.tftpl`'s `users:` block.
`cloud-init status --long` reported `status: done` with no errors,
confirming cloud-init itself completed successfully — this was not a
wholesale provisioning failure, only a missing-user problem.

### 5.3 Root cause

`cloud-init.yaml.tftpl`'s `users:` block listed only `deploy`:

```yaml
users:
  - name: deploy
    ...
```

**cloud-init's behavior: once a `users:` list is present at all, it
replaces the datasource's default user-provisioning entirely, unless
the literal string `default` is included as one of the list entries.**
Azure's `admin_username`/`admin_ssh_key` (set in `vm.tf`, which creates
the `azureuser` account) is provisioned through that same
default-user mechanism at boot time — so by defining a custom
`users:` list without `default`, the original cloud-init file
unintentionally **disabled** `azureuser`'s creation entirely, even
though Terraform/Azure had correctly configured its intended key.

The original file's own comment (now corrected) had assumed
`admin_username`/`admin_ssh_key` were provisioned independently of
cloud-init's `users:` module. That assumption was wrong for this
image/datasource combination.

### 5.4 Live fix (to unblock the already-running VM)

Since the VM Agent (and thus `run-command`) was functional, the
account was created directly, bypassing SSH and without needing to
rebuild the VM:

```bash
az vm run-command invoke --resource-group <rg> --name <vm> \
  --command-id RunShellScript \
  --scripts "useradd -m -s /bin/bash -G sudo azureuser && \
    mkdir -p /home/azureuser/.ssh && \
    echo '<the RSA public key>' > /home/azureuser/.ssh/authorized_keys && \
    chmod 700 /home/azureuser/.ssh && \
    chmod 600 /home/azureuser/.ssh/authorized_keys && \
    chown -R azureuser:azureuser /home/azureuser/.ssh && \
    echo 'azureuser ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/azureuser && \
    chmod 440 /etc/sudoers.d/azureuser"
```

This matched exactly what cloud-init _should_ have produced: a home
directory, correctly-permissioned `.ssh`, the same public key already
confirmed correct in §5.2 Check 3/5, and passwordless sudo (matching
what `admin_username` on an Azure Linux VM normally grants).

After this, SSH connected successfully:

```bash
ssh -i lactoledger_rsa azureuser@<ip>
# → Welcome to Ubuntu 24.04.5 LTS ...
```

A subsequent `sudo reboot` and reconnect confirmed the fix persists
correctly across a reboot (the account is a normal, permanent
filesystem change — not something that only lasted until next boot).

### 5.5 Code fix (so this doesn't recur on a future `apply`)

`cloud-init.yaml.tftpl`'s `users:` block was corrected to:

```yaml
users:
  - default
  - name: deploy
    groups: [docker]
    shell: /bin/bash
    sudo: false
    lock_passwd: true
    ssh_authorized_keys:
      - "REPLACE_WITH_DEPLOY_PUBLIC_KEY_AFTER_CI_SETUP"
```

Adding the `default` entry restores cloud-init's normal behavior of
also provisioning the datasource's default admin account
(`azureuser`, via Azure's `admin_username`/`admin_ssh_key`) alongside
the custom `deploy` user.

**This fix is already committed to the infra codebase.** It was
validated by re-parsing the YAML (confirming the `users:` list
resolves to `['default', {name: 'deploy', ...}]`) before being
delivered — not yet re-tested against a live `terraform destroy` +
`apply` cycle, since doing so was unnecessary once the live VM was
already fixed via §5.4 and a rebuild would have thrown away verified
working state for no benefit.

**Important caveat:** cloud-init only runs on a VM's _first_ boot.
`vm.tf` has `lifecycle { ignore_changes = [custom_data] }`, so editing
`cloud-init.yaml.tftpl` and re-running `terraform apply` against the
**existing** VM does **not** retroactively apply this fix — it only
takes effect on a VM that is destroyed and recreated, or on any
genuinely new deployment. The current, already-fixed-by-hand VM does
not need this change applied to it.

### 5.6 General lesson for future infra work

When cloud-init's `users:` module is used to define any custom
account, **always include `default` in the list** unless the explicit
intent is to disable the platform's standard admin-account
provisioning. This applies beyond Azure — the same cloud-init
behavior is documented generally, not as an Azure-specific quirk, so
it would apply equally to a future AWS or GCP migration using the same
cloud-init file.

---

## 6. Verification steps performed after the fix

Once SSH access was restored, the following were checked to confirm
the rest of provisioning was intact (i.e. that the bug in §5 was
narrowly scoped to the missing user account, not a wider cloud-init
failure):

```bash
free -h              # confirm swap
cat /etc/fstab | grep swap
ls -la /swapfile
sudo ufw status
sudo docker ps -a
docker --version
```

**Results, all correct:**

- Swap: `1.0Gi` total, present in `/etc/fstab`, `/swapfile` owned
  `root:root` mode `600` — matches Option D's intended configuration
  (ADR-002), and confirmed to **survive a reboot** (checked again
  after `sudo reboot`, still showed `Swap usage: 0%` used but
  `1.0Gi` available — i.e. present and ready, just not under memory
  pressure yet since nothing besides MySQL was running).
- UFW: exactly `22/tcp`, `80/tcp`, `443/tcp` allowed (IPv4 and IPv6) —
  matches the NSG posture (ADR-002's defense-in-depth design).
- Docker: `29.8.2` installed, daemon running, no containers yet
  (expected — backend image is still a placeholder at this stage).

### 6.1 MySQL container verification

The database layer is the first part of the actual application stack
to be brought up and tested, since it requires no backend application
code to validate — only the pre-written `docker-compose.yml` and a
filled-in `.env`.

**Before starting MySQL**, the secrets template was filled in:

```bash
sudo nano /opt/lactoledger/.env
```

Generated strong random values for `MYSQL_ROOT_PASSWORD` and
`MYSQL_PASSWORD` with:

```bash
openssl rand -base64 32
```

(run twice, once per value). `JWT_SECRET`, `NOTIFYLK_*`, and
`PRICING_*` were left as `CHANGE_ME` placeholders — they don't block
the database layer, only the (not-yet-existing) backend container.

**Started only the MySQL service** (not the full stack, since
`backend` is still a placeholder image):

```bash
cd /opt/lactoledger
sudo docker compose up -d mysql
sudo docker compose ps
```

Result: `lactoledger-mysql-1`, status transitioned from
`health: starting` to `healthy` within the expected window (the
`mysqladmin ping` healthcheck in `docker-compose.yml`).

**Connected and verified**, from inside the container (MySQL is
deliberately not exposed to the host or the internet — ADR-002):

```bash
sudo docker exec -it $(sudo docker compose ps -q mysql) mysql -u root -p
```

```sql
SHOW DATABASES;
-- confirmed: lactoledger database present (auto-created from
-- MYSQL_DATABASE in .env)
SELECT User, Host FROM mysql.user;
-- confirmed: lactoledger_app present with Host = '%' (reachable from
-- other containers on the Docker network, correct for cross-container
-- access from the future backend container)
```

Also confirmed the application-level account works (not just root):

```bash
sudo docker exec -it $(sudo docker compose ps -q mysql) mysql -u lactoledger_app -p lactoledger
```

(First attempt failed with `Access denied` — a password-entry typo,
not a configuration problem; the retry succeeded.)

**Conclusion: the database layer is fully functional and verified
end-to-end**, independent of any backend application code.

### 6.2 What has NOT been verified yet (explicitly out of scope at this stage)

- Backend container — blocked on real Spring Boot application code and
  a published image (currently a placeholder:
  `REPLACE_WITH_ghcr.io/lactoledger/backend:TAG` in
  `docker-compose.yml`)
- Caddy / TLS — not started; depends on the backend being real (no
  point proxying to a placeholder), and the DuckDNS A record has not
  yet been pointed at the VM's static IP
- GitHub Actions CI/CD deploy key — not generated yet (RUNBOOK §4);
  depends on the backend/frontend repos having buildable code
- T4 memory soak test (RUNBOOK §7) — not yet run under real
  application load; only idle-state memory has been observed so far

### 6.3 Operational note: the admin IP changes between sessions

Observed directly during this deployment: the public IP in
`admin_source_ip` went from `103.21.164.53` to `103.21.164.192`
between work sessions on the same network. Each time SSH stops working
with a **timeout** (not a permission error), re-check
`curl ifconfig.me` against `terraform.tfvars` first, before assuming
anything else is wrong — this was, in practice, the single fastest
diagnostic to run and should be the first check going forward, not a
later one.

---

## 7. Outstanding items (as of this log's last update)

1. **Confirm the private SSH key was never committed to git history.**
   A private key (`lactoledger_rsa`) was briefly staged in the repo's
   working tree before being added to `.gitignore`. Whether it reached
   an actual commit before being ignored was not yet confirmed as of
   this writing. Required check:
   ```bash
   git log --all --oneline -- vm/lactoledger_rsa
   ```
   If this returns any commit, the key must be treated as compromised
   (even on a private repo) and **regenerated**, with
   `terraform.tfvars` and the deployed `authorized_keys` updated to
   match — simpler and more reliable than attempting to scrub git
   history.
2. Commit the fixed `cloud-init.yaml.tftpl` (§5.5) to the infra repo,
   if not already done.
3. Resume RUNBOOK.md from §4 onward once backend/frontend application
   code exists.

---

## 8. Tearing down the infrastructure (`terraform destroy`)

This section documents an actual teardown performed on 2026-10-03,
after the database layer (§6.1) had already been verified working.
**Reason for destroying at this point:** no backend/frontend code
existed yet, so no application data was at risk, and the fixed
`cloud-init.yaml.tftpl` (§5.5) had not yet been tested against a real
first boot — the existing VM only worked because of the manual
`run-command` patch in §5.4. Destroying and re-applying is the only way
to confirm the code fix actually works, rather than trusting that it
would.

### 8.1 What destroying this infrastructure throws away

Per ADR-002 and ADR-004, this stack has **no backup of any kind** —
this is a deliberate, accepted trade-off for a demo/pilot project, not
an oversight, but it means destroy is **unconditionally irreversible**.
At the time of this teardown, the following was lost:

- The `lactoledger` MySQL database (schema/users only — no application
  data existed yet, since no backend was deployed)
- Everything under `/opt/lactoledger/`, including the `.env` file with
  the `MYSQL_ROOT_PASSWORD`/`MYSQL_PASSWORD` values generated in §6.1
- The manually-created `azureuser` account and the `run-command` fixes
  from §5.4 (expected to be superseded by the code fix on next
  `apply`, so not a loss in practice)
- The VM's static public IP (`20.204.42.233` at time of writing) — a
  **new** static IP is issued on the next `apply`. No DuckDNS record
  had been pointed at it yet, so this caused no breakage, but it would
  on any future teardown performed _after_ DNS is configured (RUNBOOK
  §9, "After the credits end" has related guidance — update the
  DuckDNS A record any time the VM is recreated).

**Before destroying**, if there is ever anything on the VM worth
keeping, copy it off first — for example, to preserve generated
secrets rather than regenerating them:

```bash
ssh -i lactoledger_rsa azureuser@<public_ip> "sudo cat /opt/lactoledger/.env" > env-backup-local-only.txt
```

Keep this file **out of git entirely** (not even gitignored-and-present
— don't create it inside the repo working tree) and delete it once no
longer needed. At the time of this teardown, no such backup was taken,
since the `.env` values were placeholders / freshly-generated and
easily regenerated on the next deploy.

### 8.2 Commands actually run

**Step 1 — preview, no changes made:**

```bash
cd terraform
terraform plan -destroy
```

Confirmed the plan listed exactly the 8 resources from the original
`apply` (resource group, VNet, subnet, NSG, NSG association, public
IP, NIC, VM) and nothing unexpected or untracked.

**Step 2 — destroy:**

```bash
terraform destroy
```

Terraform re-displays the destroy plan and requires typing `yes`
(exactly that word — anything else cancels) at the confirmation
prompt. There is no `-auto-approve` used here, deliberately, so a
destroy is never accidental.

**Step 3 — confirm it actually completed:**

```bash
az group show --name lactoledger-demo-rg
```

Expected: a `ResourceGroupNotFound` error. If the group still shows as
existing, the destroy did not fully complete — check `terraform
destroy`'s own output for errors before assuming success.

As a second check, since this was the first time this exact teardown
had been run and its reliability wasn't yet established:

```bash
az resource list --resource-group lactoledger-demo-rg -o table
```

This should also error once the group is gone.

### 8.3 Result

Clean destroy — all 8 resources removed, resource group confirmed
gone via `az group show`. Billing for the VM, disk, and static IP
stopped immediately. `terraform.tfstate` was left in place (not
deleted) and now reflects zero managed resources; it is required for
any future `terraform plan`/`apply` against this configuration and
was not treated as disposable.

### 8.4 Redeploying after this teardown

Identical to the original first-time deploy (§4):

```bash
terraform apply
```

This is expected to be the **first real test of the §5.5 cloud-init
fix** — on a genuinely fresh VM, `azureuser` should be created
correctly on first boot, with no `az vm run-command` patch required.
If that assumption turns out to be wrong, it becomes a new finding
under §9 using the template there, and §5.5's fix would need to be
revisited (not just re-applied as-is).

A new static public IP will be issued; update any external reference
to the old IP (none existed at time of writing, since DNS/TLS setup
had not yet begun).

---

## 9. Template for adding a new finding to this log

When a new infra issue is found and fixed, add a new numbered section
under §10 (create it if it doesn't exist yet) using this shape, so the
document stays consistent:

```markdown
### N.N Finding: <short title>

**Symptom:** <exact error text or observed behavior>

**Diagnostic steps taken, in order:**

1. ...
2. ...

**Root cause:** <what was actually wrong, and why>

**Live fix (if applicable):** <exact commands run against the running
resource, if the fix needed to happen before a code fix could be
rolled out>

**Code fix:** <the change made to the Terraform/cloud-init source, or
"N/A — operational only">

**Lesson for next time:** <the generalizable takeaway, not just this
specific instance>
```
