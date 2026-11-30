# LactoLedger Infra — Runbook

Operational procedures for the Azure infra in `terraform/`. Read
ADR-001 through ADR-004 in this folder first if you have not — they
explain *why* things are built this way, this document explains *how*
to operate them.

---

## 1. First-time deploy

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# edit terraform.tfvars if your IP or key differ from the pre-filled values

az login
az account show   # confirm you're on the "Azure for Students" subscription

terraform init
terraform plan     # READ THIS OUTPUT before applying anything
terraform apply
```

`terraform apply` creates: a resource group, VNet/subnet, NSG (22 from
your IP only, 80/443 open, 3306 explicitly denied), a static public IP,
a NIC, and the VM itself with cloud-init provisioning.

Expect this to take a few minutes. When it finishes, note the outputs:

```bash
terraform output
```

## 2. Point DuckDNS at the VM

1. Go to https://www.duckdns.org, sign in, and claim the exact
   subdomain in `dns_hostname` (default: `lactoledger-project`).
2. Set its IP to the `public_ip_address` output value.
3. Verify propagation: `nslookup lactoledger-project.duckdns.org`
   (or your chosen hostname) — it should resolve to the static IP.

Caddy cannot obtain a Let's Encrypt certificate until this resolves
correctly from the public internet, so do this before expecting HTTPS
to work.

## 3. First SSH connection and secrets

Secrets are **never** typed or stored on the VM by Terraform or
cloud-init. They live in files on your own machine and are streamed to
the deploy script (§6). First confirm provisioning finished:

```bash
ssh azureuser@<public_ip_address>
cloud-init status --wait
cat /opt/lactoledger/stack.env     # non-secret; hostname and image prefix
```

Then, on your machine, copy `stack/backend.env.example` and
`stack/db.env.example` to a private folder (outside the repo) and fill in
every `CHANGE_ME`:
- `MYSQL_ROOT_PASSWORD`, `MYSQL_PASSWORD` (= `DB_PASSWORD`),
  `JWT_SECRET`: `openssl rand -base64 32` or longer
- `BANK_ACCOUNT_ENCRYPTION_KEY`, `PII_ENCRYPTION_KEY`,
  `PII_BLIND_INDEX_KEY`, `PROOF_ENCRYPTION_KEY`: each its own
  `openssl rand -base64 32`. Keep a safe offline copy; losing or changing
  one makes the data it protects unreadable
- `TEXTIT_API_KEY`: from your TextIt account
- pricing values: illustrative only until real DAPH data arrives
  (TBD-02/04)
- `JWT_EXPIRY_MINUTES`: TBD-06 is still open. Leave the line out unless
  you deliberately choose a value (never leave it blank)

**Never commit these files. Never paste real contents into chat, a
commit, or an issue.**

## 4. Deploy key (once, before the first deploy)

The deploy key pair is generated on **your machine**, never on the VM:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/lactoledger_deploy -C lactoledger-deploy
```

Put the contents of `lactoledger_deploy.pub` in `terraform.tfvars` as
`deploy_ssh_public_key` before the first `terraform apply`. cloud-init
installs it as

```
restrict,command="sudo -n /usr/local/sbin/lactoledger-deploy" <key>
```

so that key can only run the deploy script (no shell, no forwarding, no
docker group, no other sudo). Keep the private key outside the repo; if
you automate deploys, store it only as a CI secret.

For a VM that already exists (cloud-init does not re-run), add the same
line to `/home/deploy/.ssh/authorized_keys` as the admin user, and the
sudoers rule `deploy ALL=(root) NOPASSWD: /usr/local/sbin/lactoledger-deploy ""`
in `/etc/sudoers.d/lactoledger-deploy` (mode 0440, check with
`sudo visudo -cf`).

## 5. Temporary deploy SSH rule (per ADR-003)

The GitHub Actions deploy workflow is expected to run, at deploy time:

```bash
# 1. Add a temporary rule scoped to the runner's current IP
RUNNER_IP=$(curl -s https://api.ipify.org)
az network nsg rule create \
  --resource-group lactoledger-demo-rg \
  --nsg-name lactoledger-demo-nsg \
  --name TempCiCdSsh \
  --priority 150 \
  --access Allow --protocol Tcp --direction Inbound \
  --source-address-prefixes "${RUNNER_IP}/32" \
  --destination-port-ranges 22

# 2. Deploy (docker compose pull && up -d, health check)

# 3. ALWAYS remove the rule, even if the deploy step failed
az network nsg rule delete \
  --resource-group lactoledger-demo-rg \
  --nsg-name lactoledger-demo-nsg \
  --name TempCiCdSsh
```

**If a workflow run is cancelled or crashes between steps 1 and 3**, a
stale rule can be left open. Check for it periodically:

```bash
az network nsg rule list \
  --resource-group lactoledger-demo-rg \
  --nsg-name lactoledger-demo-nsg \
  --query "[?name=='TempCiCdSsh']" -o table
```

If it exists and no deploy is currently running, delete it manually
with the command in step 3.

This requires an Azure service principal (Network Contributor, scoped
to the resource group only) stored in GitHub Secrets. Create it with:

```bash
az ad sp create-for-rbac \
  --name "lactoledger-github-actions" \
  --role "Network Contributor" \
  --scopes "/subscriptions/<sub-id>/resourceGroups/lactoledger-demo-rg"
```

Store the JSON output as a GitHub secret (e.g. `AZURE_CREDENTIALS`).
Never paste real output from this command into chat or a commit.

## 6. Deploying and operating the stack

All deploys go through one script on the VM, `lactoledger-deploy`,
reached only by the restricted deploy key (§4). On **your machine**, in
a private folder outside the repo, you keep: `backend.env` and `db.env`
(from `stack/*.env.example`; generate every secret with `openssl`, never
reuse or paste real values anywhere), `ghcr-user` and `ghcr-token` (a
GHCR read-only token), and `release.env`:

```
ACTION=deploy
BACKEND_TAG=<40-char git sha of the backend image>
FRONTEND_TAG=<40-char git sha of the frontend image>
```

Save the env files with LF line endings (not CRLF). Run the tar | ssh
command in Git Bash; Windows PowerShell can corrupt binary pipes. Send
them as a tar stream (no paths, regular files only):

```bash
tar -cf - release.env backend.env db.env ghcr-user ghcr-token \
  | ssh -i ~/.ssh/lactoledger_deploy deploy@<public_ip_address>
```

The last output line is `RESULT=deployed|rolled-back|failed|status`.
`ACTION=status` (only `release.env` needed) shows the releases and
container state; `ACTION=rollback` switches back to the previous release.
Rules the script enforces: the database credentials in `backend.env` and
`db.env` must match, `MAX_BODY_BYTES` must be at least `PROOF_MAX_BYTES`
+ 65536, and `db.env` and the four encryption keys must be identical to
the current release (changing them would make existing data unreadable).

Before a deploy or rollback over an existing release it takes a
`mysqldump` into `/opt/lactoledger/backups` (root only, newest 3 kept);
if the dump fails the deploy is aborted. If the new release fails its
health checks the previous release is brought back automatically (on a
first deploy, backend and web are stopped). **The database is never
restored automatically and volumes are never removed**: that would
discard Ledger entries made since the dump.

Check health from outside (drop `-k` once Caddy has a valid cert):

```bash
curl -k https://lactoledger-project.duckdns.org/api/v1/health
```

**Rollback does not roll back the schema.** Flyway is forward-only, so
the previous image may not work against a newer schema (ADR-005).

**Manual database restore: read this first.** Restoring a dump replaces
the database with its state at dump time and destroys every Ledger entry
written since. Only do it deliberately, with the backend stopped, after
copying the current state elsewhere if you can:

```bash
sudo -i    # releases/ is root-only
cd /opt/lactoledger/releases/current
docker compose --env-file compose.env stop backend web
gunzip -c /opt/lactoledger/backups/<dump>.sql.gz | docker compose \
  --env-file compose.env exec -T mysql sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -u root'
docker compose --env-file compose.env start backend web
exit
```

Dumps do **not** include Proof of Payment files (`/opt/lactoledger/proofs/`
must be copied separately, ADR-004) and contain Ledger data in
**plaintext**; only the application-encrypted columns stay protected.
They sit on the same disk as the database, so they do not protect
against losing the VM. Treat them as sensitive.

## 7. T4 memory soak test (the gate for the whole VM-size decision)

Before trusting this VM for a viva demo, run it under light load for at
least an hour and watch memory behavior:

```bash
# on the VM, as the admin user
free -h
sudo docker stats --no-stream
watch -n 5 'free -h; echo; sudo docker stats --no-stream'
```

**What you're checking for:**
- Is swap usage climbing steadily (bad — a slow leak) or stable
  (acceptable)?
- Does any container get OOM-killed? Check with:
  `sudo docker inspect -f '{{.Name}} {{.State.OOMKilled}}' $(sudo docker ps -aq --filter label=com.docker.compose.project=lactoledger)`
- Does `/api/v1/health` stay responsive, even if slower than you'd like?

Run `stack/local-test.sh <backend-image> <frontend-image>` on your own
machine first; it uses throwaway secrets and checks health, headers and
OOM status, but it cannot reproduce the 1 GiB VM.

**If this test fails** (containers crash, swap thrashes badly, the app
becomes unusable): edit `terraform/variables.tf`, change `vm_size` to
`Standard_B2s` (2 vCPU, 4 GiB, ~$30/month), then:

```bash
terraform plan   # this WILL show the VM needs to be replaced
terraform apply  # WARNING: destroys and recreates the VM — see §9 below
```

## 8. Applying a Terraform change

Most variable changes (e.g. `admin_source_ip` after your IP changes)
apply cleanly in place:

```bash
terraform plan
terraform apply
```

**Changes that force VM replacement** (e.g. `vm_size`, `os_disk_storage_account_type`,
or anything cloud-init related due to the `ignore_changes = [custom_data]`
lifecycle rule in `vm.tf`) will show `-/+` in the plan output — read it
carefully. Replacing the VM:
- Loses everything not in a Docker named volume backed by durable
  storage outside the VM (which, per ADR-002/004, is everything —
  there is no such external storage in this design).
- Take a manual `mysqldump` and copy `/opt/lactoledger/proofs/` off the
  VM (e.g. `scp -r`) BEFORE running an apply that replaces the VM.

## 9. Destroying the infrastructure

```bash
terraform destroy
```

This is irreversible and deletes the resource group and everything in
it (VM, disk, network, public IP). **There is no backup by design
(ADR-002)** — anything on the VM's disk that you have not manually
copied elsewhere is gone permanently. Only run this deliberately, and
only after confirming you have what you need off the VM.

## 10. After the credits end

Azure for Students has no card on file, so when the $100 credit is
exhausted, paid services stop rather than billing you. Before that
happens:
- Take a final `mysqldump` and copy `/opt/lactoledger/proofs/` off the
  VM as a frozen demo snapshot.
- Optionally export the Docker images so the exact stack can be
  reconstructed elsewhere later (the stack is portable by design).
- Decide, well before the viva, whether the live VM needs to stay up
  through the defense date, and check the actual credit balance in
  Cost Management regularly rather than assuming the April 2027 figure
  holds without checking.

## 11. Known limitations (state these plainly if asked in the viva)

- No automated backups; no tested restore procedure (ADR-002).
- No database or Proof-of-Payment-directory encryption at the
  infrastructure layer; AES-256 (REQ-NF-SEC-3.1) must be satisfied at
  the *application* layer if this environment ever holds real PII
  (ADR-002, ADR-004).
- No high availability; a VM restart causes visible downtime.
- 1 GiB RAM is a tight fit for the full stack; swap compensates at the
  cost of performance under load (Option D, accepted trade-off).
- TBD-06 (JWT expiry), TBD-09 (SMS retry/backoff), TBD-14 (SMS failure
  response shape), and TBD-16 (bank account encryption) remain open
  and are NOT resolved by this infrastructure work.
