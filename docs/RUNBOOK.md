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

```bash
ssh azureuser@<public_ip_address>
```

(Or use the exact `ssh_command` output value.)

Once connected:

```bash
sudo nano /opt/lactoledger/.env
```

Fill in every `CHANGE_ME` value:
- `MYSQL_ROOT_PASSWORD`, `MYSQL_PASSWORD` — generate strong random
  values, e.g. `openssl rand -base64 32`
- `JWT_SECRET` — likewise, a long random value
- `JWT_EXPIRY_MINUTES` — TBD-06 is still open (SRS Appendix G); pick a
  reasonable placeholder (e.g. 60) and remember this is a flagged
  assumption, not a resolved decision
- `NOTIFYLK_USER_ID`, `NOTIFYLK_API_KEY`, `NOTIFYLK_SENDER_ID` — from
  your Notify.lk account
- `PRICING_BASE_RATE`, `PRICING_TIER_CONFIG` — illustrative values only
  until real DAPH data arrives (TBD-02/04); never hardcode these in
  application code, only here

**Never commit this file. Never paste its real contents into chat, a
commit, or an issue.**

## 4. GitHub Actions deploy key (once, before first CI/CD deploy)

On the VM, as the admin user:

```bash
sudo -u deploy ssh-keygen -t ed25519 -f /home/deploy/.ssh/id_ed25519 -N ""
sudo cat /home/deploy/.ssh/id_ed25519.pub
```

Add the printed public key to `/home/deploy/.ssh/authorized_keys`
(replacing the `REPLACE_WITH_DEPLOY_PUBLIC_KEY_AFTER_CI_SETUP`
placeholder cloud-init left there):

```bash
sudo nano /home/deploy/.ssh/authorized_keys
```

Then copy the **private** key (`id_ed25519`, no `.pub`) into the GitHub
repo's Actions secrets (e.g. `DEPLOY_SSH_KEY`) for both the `backend`
and `frontend` repos, or a shared org-level secret if your GitHub plan
supports it. Never store the private key anywhere else.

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

## 6. Starting the application stack

Once a real backend image exists (pushed to GHCR by CI), replace the
placeholder in `/opt/lactoledger/docker-compose.yml`:

```bash
sudo nano /opt/lactoledger/docker-compose.yml
# replace: image: "REPLACE_WITH_ghcr.io/lactoledger/backend:TAG"
```

Then:

```bash
cd /opt/lactoledger
sudo docker compose up -d
sudo docker compose ps
```

Check health:

```bash
curl -k https://lactoledger-project.duckdns.org/api/actuator/health
```

(Once Caddy has a valid cert, drop `-k`.)

## 7. T4 memory soak test (the gate for the whole VM-size decision)

Before trusting this VM for a viva demo, run it under light load for at
least an hour and watch memory behavior:

```bash
# on the VM
free -h
sudo docker stats --no-stream
watch -n 5 'free -h; echo; sudo docker stats --no-stream'
```

**What you're checking for:**
- Is swap usage climbing steadily (bad — a slow leak) or stable
  (acceptable)?
- Does any container get OOM-killed? Check with:
  `sudo docker inspect <container> --format='{{.State.OOMKilled}}'`
- Does the app stay responsive, even if slower than you'd like?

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
