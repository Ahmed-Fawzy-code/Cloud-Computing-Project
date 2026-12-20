# AWS Deployment Runbook (AWS Academy Learner Lab)

> **Deployment status:** the initial PlantRelay deployment and automated AWS checks were executed in the AWS Academy Learner Lab on 2026-12-18 (`us-east-1`); the app health and S3 photo flow were verified. This runbook documents the initial provisioning/evidence workflow. The redeployment toolkit's read-only inventory and dry-run checks also pass, but its production deploy, backup creation and live-restore paths were not rerun during toolkit development. Do not mark a test or manual screenshot complete without the corresponding real output/evidence.

Target Region: `us-east-1` (or `us-west-2`), as permitted by the course brief.

---

## 0. Before you start

### 0.1 Checklist

| Item | How to check |
|---|---|
| Learner Lab session started (green dot) | AWS Academy → Modules → Launch AWS Academy Learner Lab → Start Lab |
| AWS CLI v2 installed | `aws --version` |
| Temporary lab credentials exported in **this** terminal | `aws sts get-caller-identity` prints your assumed-role ARN |
| Lab key file downloaded | Learner Lab → AWS Details → **Download PEM** (`labsuser.pem`) |
| Key saved outside the repository, path set in `config.env` | e.g. `~/.ssh/labsuser.pem` |
| A Bash shell | Git Bash / WSL on Windows, Terminal on Linux/macOS |
| Python 3.10+ (for `smoke_test.py`, `seed_demo.py`) | `python --version` |
| Only one team member runs provisioning at a time | Avoid creating duplicate resources |

### 0.2 Export temporary lab credentials

In the Learner Lab click **AWS Details → AWS CLI** and copy the lines into your terminal. They are temporary and expire when the lab session ends.

**Git Bash / WSL / Linux / macOS:**

```bash
export AWS_ACCESS_KEY_ID="ASIA..."
export AWS_SECRET_ACCESS_KEY="..."
export AWS_SESSION_TOKEN="..."
aws sts get-caller-identity
```

**PowerShell** (if you run AWS CLI commands directly in PowerShell):

```powershell
$env:AWS_ACCESS_KEY_ID="ASIA..."
$env:AWS_SECRET_ACCESS_KEY="..."
$env:AWS_SESSION_TOKEN="..."
aws sts get-caller-identity
```

Rules: never write these values into a file, script, screenshot or chat message; never create permanent access keys.

### 0.3 Prepare the SSH key

1. Download `labsuser.pem` from **AWS Details**.
2. Move it outside the repository, for example `~/.ssh/labsuser.pem`.
3. Restrict its permissions (OpenSSH refuses keys that are readable by other users):
   - Linux/macOS: `chmod 600 ~/.ssh/labsuser.pem`
   - Windows PowerShell:
     ```powershell
     icacls "$env:USERPROFILE\.ssh\labsuser.pem" /inheritance:r /grant:r "$($env:USERNAME):(R)"
     ```
4. Test later in step 2 — `02-deploy-app.sh` uses `-o BatchMode=yes -o StrictHostKeyChecking=accept-new`, so it will fail fast with a clear message if the key is wrong.

### 0.4 Create `deploy/aws/config.env`

```bash
cd deploy/aws
cp config.env.example config.env
```

Edit `config.env`:

| Setting | What to put |
|---|---|
| `AWS_REGION` | `us-east-1` (or `us-west-2`) |
| `SSH_CIDR` | **Required.** Your current public IP + `/32`. Find it with `curl https://checkip.amazonaws.com` (e.g. `203.0.113.10/32`). SSH is opened **only** to this address. |
| `SSH_KEY_PATH` | Path to your lab key, e.g. `~/.ssh/labsuser.pem` |
| `KEY_NAME` | `vockey` (Learner Lab default) — check EC2 → Key Pairs if unsure |
| `INSTANCE_TYPE` | `t3.micro` (x86_64; the script looks up the x86_64 Amazon Linux 2023 AMI) |
| `EBS_ENCRYPTED` | `true`; if volume creation fails with a KMS `AccessDenied`, set `false` only if your lab permits it and record the reason |
| everything else | Keep the defaults |

> **File permissions:** if Git marks the scripts as non-executable and you get `Permission denied`, run `chmod +x deploy/aws/*.sh scripts/ops-check.sh` once (or call them as `bash 01-provision.sh`). On Windows, run the scripts from **Git Bash** or **WSL**, not PowerShell.

`config.env` is git-ignored. It contains no secrets — never put credentials or passwords in it.

### 0.5 What will be created (and what it costs)

`01-provision.sh` creates: 1 VPC, 2 subnets, 1 Internet Gateway, 2 route tables, 1 security group, 1 private S3 bucket, 1 EC2 `t3.micro` instance (8 GiB root volume), 1 EBS `gp3` data volume (20 GiB, same AZ), and later 1 snapshot. Nothing is created until you confirm (type `yes`). See `docs/COST_ESTIMATE.md` for the cost estimate and `docs/IAM_MATRIX.md` for permissions.

> Learner Lab sessions last up to **4 hours**; when the session ends the instance is stopped and any unsaved session state is lost. EBS and S3 data persist. Budget your session: provisioning + deploy + tests + snapshot/restore normally fits comfortably in one session; otherwise stop the instance when done for the day and re-run `./02-deploy-app.sh` next session (it refreshes the new public IP).

---

## 1. Provision the infrastructure

```bash
cd deploy/aws
./01-provision.sh
```

Review the printed plan and type `yes`. Duration: roughly 4–7 minutes (most of it waiting for `instance-status-ok`).

**What you should see (abridged):**

```text
[..] === 1/7 Creating VPC, subnets, Internet Gateway and route tables ===
[..] VPC: vpc-...
...
[..] === 6/7 Creating and attaching the EBS data volume ===
[..] Data volume: vol-... (20 GiB gp3 in us-east-1a) - waiting for available...
[..] Data volume attached as /dev/sdf (cloud-init will format and mount it at /mnt/plantrelay-data)

Resources created (saved in .../deploy/aws/.state.env):
  ...
```

- All resource IDs are saved immediately in `deploy/aws/.state.env` (git-ignored). If a step fails, the script tells you; fix the cause and re-run `./99-teardown.sh` before trying again.
- **Wait ~2–4 minutes after this step**: cloud-init is still installing Docker and mounting the EBS volume. `02-deploy-app.sh` waits for the `/var/lib/plantrelay-bootstrap-done` sentinel automatically.

📸 **Screenshot moment A — right after provisioning:** open the EC2 console (Region = your `AWS_REGION`) → **Instances** → select `plantrelay-web`. The screenshot must show: instance state `Running`, instance type `t3.micro`, Availability Zone, the public IPv4 address, the security group name, and the `LabInstanceProfile` IAM role. Also capture **Storage → Volumes** showing the 20 GiB `plantrelay-data` volume attached to the instance in the same AZ. (Details: `docs/EVIDENCE_CHECKLIST.md`.)

---

## 2. Deploy the application

```bash
./02-deploy-app.sh
```

What it does: refreshes the public IP → waits for SSH and cloud-init → copies only the application files to `/opt/plantrelay` → generates `/opt/plantrelay/.env` with fresh random secrets (only if missing) → runs `docker compose -f compose.yaml -f compose.aws.yaml up -d --build` → polls `/health`.

First run duration: roughly 5–10 minutes (Docker image build on `t3.micro`).

**What you should see at the end:**

```text
[..] Health response: {"database":"ok","status":"ok","storage":"s3","time":"..."}

PlantRelay is deployed and healthy.

  Application : http://<PUBLIC_IP>/
  Health      : http://<PUBLIC_IP>/health
  Photo store : s3  (S3 bucket: plantrelay-photos-..., presigned URL expiry: 300s)
```

`"storage":"s3"` confirms the S3 backend is active. If it says `local`, check `.env` on the instance.

**In the browser:** open `http://<PUBLIC_IP>/`. You should see the PlantRelay dashboard.

📸 **Screenshot moment B — deployed app:** browser address bar showing `http://<PUBLIC_IP>/` with the dashboard; then a plant detail page after you register a plant with a photo and record care (see step 3).

---

## 3. Verify the two main workflows on AWS (T1)

Keep the smoke-test plant so that the S3 bucket contains real objects for the evidence.

```bash
cd ../..                                   # back to the repository root
python scripts/smoke_test.py --base-url http://<PUBLIC_IP>
python scripts/seed_demo.py --base-url http://<PUBLIC_IP>     # optional demo data
```

Expected: `21 checks passed, 0 failed` from the smoke test. The script prints the smoke-test plant id (e.g. `plant id 1`). Note this id for step 6.

**Manual checks in the browser** (this is also the T1 evidence):

1. Open the smoke-test plant (or register a new plant with a photo of your choice).
2. Edit the plant, upload a **different** photo.
3. Open **Photo history** → you should see the current photo and the previous version(s), each with an S3 version id.
4. Click **Restore** on the previous version → the old photo becomes current again and a new version appears at the top.
5. Record a care activity (e.g. watering) and check that the watering status on the dashboard changes.
6. Open the photo in a new browser tab and check the address bar: it is a long `https://plantrelay-photos-....s3.....amazonaws.com/plants/<id>/photo?X-Amz-Algorithm=...&X-Amz-Expires=300&...` presigned URL. Reloading the page more than 5 minutes later generates a fresh URL.

📸 **Screenshot moment C:** plant detail page with photo, care history and “Photo history” link; **Screenshot D:** Photo history page showing current + previous versions and the Restore button; **Screenshot E:** browser address bar showing the presigned S3 URL (signature visible is fine — it is short-lived; it expires in 300 s).

Save the smoke-test output: `python scripts/smoke_test.py --base-url http://<PUBLIC_IP> > evidence/aws/12-smoke-test.txt` (rerun if you want it stored).

---

## 4. Create an EBS snapshot (T5 part 1)

```bash
cd deploy/aws
./03-snapshot.sh --quiesce
```

`--quiesce` stops the `db` container for a few seconds so the filesystem snapshot is consistent, then starts it again automatically. Without `--quiesce` the snapshot is crash-consistent while the app keeps running.

Duration: usually 1–5 minutes for 20 GiB with little data. The script waits until the snapshot state is `completed`, prints a table, and appends the snapshot ID to `deploy/aws/.snapshots.log`.

📸 **Screenshot moment F:** EC2 console → **Elastic Block Store → Snapshots** showing `plantrelay-data-snapshot` with state `Completed`, the source volume, size and time — or keep the CLI output table (save it: `./03-snapshot.sh --quiesce 2>&1 | tee ../../evidence/aws/13-snapshot.txt`).

---

## 5. Restore the snapshot to a NEW volume and verify the data (T5 part 2)

```bash
./04-restore-verify.sh | tee ../../evidence/aws/14-restore-verify.txt
```

What it does: creates a new volume from the snapshot → attaches it as a temporary third disk (`/dev/sdg`) → mounts it at `/mnt/plantrelay-restore` → lists `postgres/` and `uploads/` → starts a temporary `postgres:16-alpine` container on the restored data → runs row-count queries → unmounts, detaches and deletes the temporary volume. The live data volume and running containers are not touched.

**Expected output (key lines):**

```text
Restored device inside the instance : /dev/nvme2n1
Filesystem on restored device      : /dev/nvme2n1: UUID="..." TYPE="ext4"
...
PostgreSQL catalog version (PG_VERSION): 16
...
Row counts read from the restored volume:
plants=4
care_logs=11
plants_with_photo=4
latest_plant=...
...
RESTORE VERIFICATION PASSED
```

(The row counts depend on how many plants/care logs existed when the snapshot was taken — compare them with what you see in the running app.)

📸 **Screenshot moment G:** terminal output showing the restored-volume listing, the `PG_VERSION`, the row counts and `RESTORE VERIFICATION PASSED` (the `14-restore-verify.txt` file covers this too).

If the temporary volume was left behind for any reason, it is tagged `Project=plantrelay, Role=restore-verify` and `99-teardown.sh` deletes it.

---

## 6. Collect AWS evidence

```bash
./05-collect-evidence.sh --plant-id <smoke-test plant id>
```

This writes `evidence/aws/01-aws-identity.txt` … `11-s3-presigned-redirect.txt` with real API responses: VPC/subnets/routes/SG, EC2 instance + status checks, EBS volumes + snapshots, S3 versioning/Block Public Access/encryption/object versions, IAM role info, `/health`, Docker status/logs/stats, EBS mount info, network allowed/blocked probes and the presigned redirect (signature redacted).

**Review the files before sharing:** confirm no secrets or private information appear (the script never reads `.env` and redacts signatures).

---

## 7. Operational failure, diagnosis and recovery on EC2 (T8)

Run these on the instance over SSH (the public IP is in `deploy/aws/.state.env`):

```bash
IP=<PUBLIC_IP>
KEY=~/.ssh/labsuser.pem
ssh -i $KEY ec2-user@$IP "cd /opt/plantrelay && docker compose -f compose.yaml -f compose.aws.yaml ps"
```

**Failure A — database stops:** stop the `db` container, observe `/health` fail, diagnose with logs, recover:

```bash
ssh -i $KEY ec2-user@$IP "cd /opt/plantrelay && docker compose -f compose.yaml -f compose.aws.yaml stop db"
curl -i http://$IP/health                      # expect HTTP 503 {"database":"error","status":"unavailable"}
ssh -i $KEY ec2-user@$IP "cd /opt/plantrelay && docker compose -f compose.yaml -f compose.aws.yaml logs --tail 15 web"
ssh -i $KEY ec2-user@$IP "cd /opt/plantrelay && docker compose -f compose.yaml -f compose.aws.yaml start db"
sleep 5; curl -s http://$IP/health             # expect HTTP 200 {"database":"ok",...}
```

**Failure B — application process crashes (optional):** the container restarts automatically (`restart: unless-stopped`). The local rehearsal did this by killing the Gunicorn master inside the container; on EC2 you can observe the same with:

```bash
ssh -i $KEY ec2-user@$IP "docker kill --signal=SIGKILL \$(cd /opt/plantrelay && docker compose -f compose.yaml -f compose.aws.yaml ps -q web)"
sleep 8; ssh -i $KEY ec2-user@$IP "cd /opt/plantrelay && docker compose -f compose.yaml -f compose.aws.yaml ps"
```

> Note: `docker kill` is an explicit stop request — Docker's restart policy does **not** restart a container killed that way. To see the automatic restart, crash the app process from inside the container instead (the local `scripts/local_verify.py` shows the exact command). For T8 evidence, Failure A (database down → 503 → diagnosed → recovered) is the most realistic and sufficient failure.

Capture the outputs into `evidence/aws/15-failure-recovery.txt` (copy the terminal output or redirect each command with `| tee -a`).

📸 **Screenshot moment H:** terminal showing `curl -i http://<IP>/health` returning `503`, the web log lines around the outage, then `200` after `docker compose ... start db`; and/or `docker compose ps` showing both services healthy.

---

## 8. Day-2 operations

### Stop for the day (save credits)

```bash
cd deploy/aws
source lib.sh && load_config && load_state && preflight_aws
aws --no-cli-pager --region "$AWS_REGION" ec2 stop-instances --instance-ids "$INSTANCE_ID"
```

EBS, the snapshot and S3 persist; the public IPv4 address is released while stopped (and changes on next start). Container runtime state is preserved on the EBS/root disks, and the containers restart when the instance starts again.

### Start again

```bash
aws --no-cli-pager --region "$AWS_REGION" ec2 start-instances --instance-ids "$INSTANCE_ID"
aws --no-cli-pager --region "$AWS_REGION" ec2 wait instance-status-ok --instance-ids "$INSTANCE_ID"
./02-deploy-app.sh          # refreshes PUBLIC_IP, re-syncs files, keeps .env, ensures the stack is healthy
```

### Run the operations check on the instance

```bash
ssh -i ~/.ssh/labsuser.pem ec2-user@<PUBLIC_IP> "cd /opt/plantrelay && bash scripts/ops-check.sh"
```

It prints Compose status, `/health`, `docker stats`, EBS disk usage, S3 bucket versioning/version count (via the instance role) and recent logs.

### Your IP address changed (SSH times out)

The security group allows port 22 only from `SSH_CIDR`. Replace the old rule:

```bash
source lib.sh && load_config && load_state && preflight_aws
NEW_CIDR="$(curl -s https://checkip.amazonaws.com)/32"
OLD_CIDR="<the old CIDR from config.env>"
aws --no-cli-pager --region "$AWS_REGION" ec2 revoke-security-group-ingress --group-id "$SG_ID" \
  --ip-permissions "[{\"IpProtocol\":\"tcp\",\"FromPort\":22,\"ToPort\":22,\"IpRanges\":[{\"CidrIp\":\"$OLD_CIDR\"}]}]"
aws --no-cli-pager --region "$AWS_REGION" ec2 authorize-security-group-ingress --group-id "$SG_ID" \
  --ip-permissions "[{\"IpProtocol\":\"tcp\",\"FromPort\":22,\"ToPort\":22,\"IpRanges\":[{\"CidrIp\":\"$NEW_CIDR\",\"Description\":\"SSH from the administrator IP only\"}]}]"
```

Then update `SSH_CIDR` in `config.env` to the new value.

### View logs

```bash
ssh -i ~/.ssh/labsuser.pem ec2-user@<PUBLIC_IP> \
  "cd /opt/plantrelay && docker compose -f compose.yaml -f compose.aws.yaml logs --tail 50 web"
```

Cloud-init log (first-boot problems): `sudo tail -n 50 /var/log/plantrelay-bootstrap.log`.

---

## 9. Teardown

When all evidence is collected (and the instructor has seen the deployment):

```bash
cd deploy/aws
./99-teardown.sh
```

It prints the inventory and requires you to type `delete-plantrelay`. It then terminates the instance, deletes the EBS volumes (data + any temporary restore volumes), the snapshot(s), the S3 bucket with **every object version**, the security group, route tables, subnets, Internet Gateway and VPC, and removes the local state files.

Afterwards confirm manually:

- [ ] EC2 → Instances: no `plantrelay-web` instance
- [ ] EC2 → Volumes: no PlantRelay volumes
- [ ] EC2 → Snapshots: no `plantrelay-data-snapshot`
- [ ] EC2 → Security Groups / VPCs: no PlantRelay VPC
- [ ] S3: the `plantrelay-photos-...` bucket is gone
- [ ] Learner Lab → **End Lab** when the session is over

If teardown reports a leftover resource (for example the VPC still has a network interface), delete it in the console and re-run `./99-teardown.sh` (it is safe to re-run).

---

## 10. AWS-specific troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `Unable to locate credentials` / `ExpiredToken` | Lab credentials missing or the session ended | Re-copy the CLI credentials from **AWS Details** into the terminal |
| `InvalidKeyPair.NotFound` | `KEY_NAME` is not `vockey` | Check EC2 → Key Pairs in the lab and update `config.env` |
| `01-provision.sh`: `UnauthorizedOperation` on `iam:*` or KMS | Learner Lab restricts some IAM/KMS actions | The scripts never create IAM roles. For `create-volume --encrypted`, set `EBS_ENCRYPTED=false` and record the restriction |
| SSH: `Permission denied (publickey)` | Wrong key file or wrong user | Use the `labsuser.pem` from **AWS Details** and user `ec2-user` |
| SSH: `UNPROTECTED PRIVATE KEY FILE` (Windows) | Key permissions too open | Run the `icacls` command from section 0.3 |
| `02-deploy-app.sh`: “SSH ... failed” | `SSH_CIDR` does not match your current IP | See “Your IP address changed” |
| `02-deploy-app.sh`: “First-boot setup did not finish” | cloud-init still running or failed (no internet, Docker Hub/GitHub unreachable) | SSH in and read `/var/log/plantrelay-bootstrap.log`; check the instance has a public IP and the public route table has `0.0.0.0/0 → igw` |
| `02-deploy-app.sh`: health never becomes ready | Build or container start problem | The script prints `docker compose ps` and `logs --tail 40 web` automatically |
| App reachable from the instance but not from your browser | Port 80 closed or instance has no public IP | Check the security group rule for TCP 80 from `0.0.0.0/0`, the public subnet route table, and the instance's public IPv4 |
| Photos fail (`StorageError`) or `/health` shows `"storage":"local"` | Instance profile lacks S3 permissions, wrong bucket/region, or `.env` not regenerated | Check `evidence/aws/06-iam-role.txt`, `S3_BUCKET`/`AWS_REGION` in `/opt/plantrelay/.env`, and `aws s3api head-bucket --bucket <bucket>` from the instance |
| `03-snapshot.sh` is slow | Normal for the first snapshot of a volume | Wait; `wait snapshot-completed` polls until done |
| `04-restore-verify.sh`: temp postgres not ready | Restored data needs crash recovery or the snapshot was taken mid-write | Re-run `./03-snapshot.sh --quiesce` and verify again |
| Everything works but the public IP changed after a restart | Expected in Learner Lab (no Elastic IP) | Run `./02-deploy-app.sh` again |

---

## 11. Command summary (one session)

```bash
# 0. prerequisites: lab credentials exported, labsuser.pem saved, config.env edited
cd deploy/aws
./01-provision.sh                              # ~5 min  -> .state.env
./02-deploy-app.sh                             # ~8 min  -> http://<IP>/ healthy, storage=s3
cd ../..
python scripts/smoke_test.py --base-url http://<IP> > evidence/aws/12-smoke-test.txt
cd deploy/aws
./03-snapshot.sh --quiesce 2>&1 | tee ../../evidence/aws/13-snapshot.txt
./04-restore-verify.sh 2>&1 | tee ../../evidence/aws/14-restore-verify.txt
./05-collect-evidence.sh --plant-id <id>       # -> evidence/aws/01..11
# T8 failure/recovery commands (section 7)     -> evidence/aws/15-failure-recovery.txt
./99-teardown.sh                               # at the very end
```
