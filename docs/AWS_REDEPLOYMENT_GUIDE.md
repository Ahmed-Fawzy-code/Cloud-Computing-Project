# PlantRelay AWS Redeployment and Recovery Guide

This toolkit reconnects to an existing PlantRelay AWS deployment, refreshes the
EC2 public IP after a stop/start, deploys the current application, and creates
or restores backups. It is designed for AWS Academy Learner Lab and reuses the
numbered scripts in `deploy/aws/`.

> **Safety:** these are real, potentially billable AWS resources. The toolkit
> never runs `99-teardown.sh` and does not automatically delete existing AWS
> resources. `connect.sh`, `check-resources.sh`, and `--dry-run` modes are
> read-only. Starting EC2, deploying the app, creating snapshots, and replacing
> live storage require an explicit command and confirmation. A live restore
> loses database writes newer than its snapshot.

## Quick commands

Run Bash commands from WSL/Linux in the repository's `deploy/aws` directory.
On this Windows machine, the project is under `C:\Users\Belal\Desktop\plantRelay`;
in WSL that is typically `/mnt/c/Users/Belal/Desktop/plantRelay`.

### Reconnect and verify the existing deployment

1. Start the Learner Lab in AWS Academy and refresh the temporary CLI credentials
   (see [Credentials](#1-start-the-lab-and-refresh-temporary-credentials)).
2. In WSL:

   ```bash
   cd /mnt/c/Users/Belal/Desktop/plantRelay/deploy/aws
   bash ./connect.sh
   bash ./check-resources.sh
   ```

3. If all expected resources are present, redeploy the app to the existing EC2
   instance when needed:

   ```bash
   bash ./deploy.sh
   ```

   Review the plan and type `yes`. The script reuses the existing network,
   bucket, instance and EBS data disk, then invokes `02-deploy-app.sh`. The
   remote `.env` and persistent database are preserved. The app is rebuilt and
   restarted, so use this when you intend to deploy/update the running app.

### Reconnect from Windows PowerShell

`reconnect.ps1` uses the AWS CLI and temporary credentials configured inside
WSL; it does not read or print credential values.

```powershell
cd C:\Users\Belal\Desktop\plantRelay\deploy\aws
.\reconnect.ps1 -DryRun
.\reconnect.ps1
```

The first command only inspects the instance and prints a plan. The second asks
before starting a stopped instance. After EC2 passes status checks, the helper
refreshes the saved public IP and checks `/health`. It does **not** rebuild an
already healthy app. If the health check still fails, it asks before calling
`02-deploy-app.sh`. If SSH from your current network is blocked, the Bash deploy
script offers a restricted update for your current public IP (`/32`); approve
only if that is your intended network.

If PowerShell blocks local scripts, do not change the machine-wide execution
policy. Run the Bash commands from WSL instead, or use a process-scoped policy
approved for your environment.

## 1. Start the lab and refresh temporary credentials

1. Open AWS Academy Learner Lab and click **Start Lab**. Wait for the session
   indicator to show that it is active.
2. Open **AWS Details → AWS CLI** and copy the current temporary CLI credential
   exports into the WSL terminal where the toolkit will run. They are temporary
   and expire when the lab session ends.
3. Verify the session without displaying credential values:

   ```bash
   aws sts get-caller-identity
   ```

   The ARN should be an active Learner Lab assumed role. Or run
   `bash ./connect.sh`, which checks AWS CLI, STS identity, region and the
   configured EC2 key pair without printing access keys, secret keys or tokens.

Some WSL setups use a private helper under `~/.plantrelay-aws/` to select the
credentials file and AWS CLI path. The toolkit sources `env.sh` when available.
Keep that helper, credentials file and PEM key **outside the repository**. When
the lab expires, replace the values in that external credentials file with the
new AWS CLI values; never paste credentials into `config.env`, a script, a
screenshot, Git, or chat. Do not create permanent IAM access keys.

## 2. Check resources before deployment

```bash
cd /mnt/c/Users/Belal/Desktop/plantRelay/deploy/aws
bash ./check-resources.sh
```

This is an AWS read-only inventory. It validates saved IDs and looks for
resources tagged `Project=plantrelay`, checks the instance, network, security
group, data disk and private/versioned S3 bucket, and probes the public health
endpoint when EC2 is running. It reports duplicate matches and discrepancies
rather than silently choosing to delete or replace anything.

Optional checks:

```bash
bash ./check-resources.sh --photos
bash ./check-resources.sh --sync-state
```

- `--photos` also uses SSH and HTTP to verify the instance role can list the
  configured photo prefix and that a current plant photo can be served. It does
  not modify AWS or app data.
- `--sync-state` updates only the local, git-ignored `.state.env` with resource
  IDs found in AWS. It does not modify AWS resources.

If the output reports a **partial deployment**, `deploy.sh` stops rather than
running the first-time provisioner and creating duplicate VPCs, buckets or
instances. Review the missing resource and repair it deliberately, then rerun
`check-resources.sh`. If there are no managed resources at all, `deploy.sh`
shows a first-deployment plan and asks before invoking `01-provision.sh`.

## 3. Deploy or redeploy

Inspect the plan without changing anything:

```bash
bash ./deploy.sh --dry-run
```

Deploy after reviewing the plan:

```bash
bash ./deploy.sh
```

The script discovers resources first. On a complete deployment it refreshes
local state from discovery, checks the network/storage configuration, asks
before an operation that can start EC2 or rebuild the app, then reuses
`02-deploy-app.sh` to:

- refresh the current EC2 public IPv4 address;
- wait for SSH and first-boot setup when needed;
- send only application files (not local `.env`, keys or AWS credentials);
- keep the existing remote `.env` and generated application secrets;
- build and start the Compose stack with the AWS EBS overlay;
- wait for `/health` and verify database and configured storage health;
- check the EC2 instance profile's S3 photo-prefix access when S3 is selected.

Use `--yes` only when intentionally skipping the interactive confirmation:

```bash
bash ./deploy.sh --yes
```

`--yes` does not make partial infrastructure safe: incomplete/mismatched
infrastructure still fails closed. It also approves any restricted SSH rule
update needed for the detected public IP.

## 4. Back up the database and EBS data

Preview the planned backup:

```bash
bash ./backup.sh --dry-run
```

Create both backups:

```bash
bash ./backup.sh
```

The script asks before proceeding, streams `pg_dump` from the running database
through SSH, compresses it locally, and creates an EBS snapshot using the
existing `03-snapshot.sh`. The database dump is saved outside the repository by
default at `~/.plantrelay-aws/backups/plantrelay-db-<UTC timestamp>.sql.gz`.
It is application data: keep it private and store a protected copy somewhere
separate. Set `PLANTRELAY_BACKUP_DIR` to use another local destination.

By default, the SQL dump is transactionally consistent while the EBS snapshot
is crash-consistent. Add `--quiesce` to briefly stop the database only while
the EBS snapshot is taken; the existing snapshot script restarts it afterward:

```bash
bash ./backup.sh --quiesce
```

Snapshot storage and the EBS data volume remain billable. `backup.sh` never
deletes an earlier dump, volume, or snapshot. For a non-interactive run, use
`--yes` only when the backup and possible temporary DB stop are intended.

## 5. Restore or verify a snapshot

List PlantRelay snapshots (read-only):

```bash
bash ./restore.sh --list
```

Verify a snapshot on a temporary volume without touching the live data disk:

```bash
bash ./restore.sh --verify --snapshot-id snap-0123456789abcdef0 --dry-run
bash ./restore.sh --verify --snapshot-id snap-0123456789abcdef0
```

The second command asks before creating a temporary EBS volume and running the
existing `04-restore-verify.sh`. That script mounts the restored copy,
checks PostgreSQL data, and removes only the temporary verification volume
when it finishes successfully. The live volume and app are not stopped or
changed. The temporary resource is billable while it exists.

To intentionally replace the live database volume from a snapshot, first
confirm the snapshot is correct and recent. Preview the impact:

```bash
bash ./restore.sh --replace-live --snapshot-id snap-0123456789abcdef0 --dry-run
```

Then run the live restore:

```bash
bash ./restore.sh --replace-live --snapshot-id snap-0123456789abcdef0
```

It always requires typing `RESTORE` (the high-risk live swap cannot be bypassed with `--yes`). It stops EC2,
creates a new volume from the snapshot in the instance AZ, detaches the current
data volume, attaches the restored volume, and starts the instance. Writes made
after the snapshot time are absent from the active database. The old volume is
kept detached for rollback; it is **not** deleted. Both volumes can be billed
until you inspect the app/data and decide what to do. Do not remove the old
volume until you have verified the restored app and have an independent backup.
If the restored app does not become healthy, inspect EC2/EBS and logs before
attempting another swap; do not delete either volume.

## 6. Costs and avoiding duplicate resources

- A running EC2 instance incurs compute charges/uses Learner Lab credits.
  Starting it again resumes those costs.
- Stopping EC2 releases its public IPv4 address; the address usually changes
  after the next start. EBS volumes, EBS snapshots and S3 objects persist and
  may continue to incur storage charges while EC2 is stopped.
- New snapshots and restored/verification volumes are additional billable AWS
  resources. Review the script's plan and confirmation before approving.
- `check-resources.sh` uses the local state file and `Project=plantrelay` tags
  to find existing resources. `deploy.sh` will not rerun first-time provisioning
  over a partial deployment.
- No toolkit command automatically tears down existing resources. In
  particular, do **not** run `99-teardown.sh` for reconnect/redeployment; it is
  a separate, destructive cleanup workflow that deletes app resources and
  versioned S3 objects.

For current cost assumptions and the full initial deployment procedure, see
[`COST_ESTIMATE.md`](COST_ESTIMATE.md) and
[`AWS_DEPLOYMENT_RUNBOOK.md`](AWS_DEPLOYMENT_RUNBOOK.md).

## 7. Files and credential safety

- `deploy/aws/config.env` contains non-secret deployment settings and is
  git-ignored. Never put passwords, AWS key material or PEM contents in it.
- `deploy/aws/.state.env`, `.snapshots.log` and `.known_hosts` are local and
  git-ignored.
- `connect.sh` reports whether a temporary session token exists but never its
  value. Scripts do not run shell tracing (`set -x`) around credentials.
- The PEM file, Learner Lab credential file and helper environment file must
  remain outside the repository and have restrictive access permissions.
- The local SQL backup contains user data; do not commit it or share it
  unprotected.

## 8. Troubleshooting

| Symptom | Likely cause | What to do |
|---|---|---|
| `ExpiredToken`, `InvalidClientTokenId`, or `NoCredentials` | Lab session ended or temporary credentials are stale | Start the lab, refresh the three AWS CLI values in your terminal/external WSL credentials file, rerun `connect.sh`. |
| `AWS CLI was not found inside WSL` | AWS CLI is not on WSL's PATH | Install/configure AWS CLI in WSL or update the external `~/.plantrelay-aws/env.sh` PATH setting. |
| `SSH ... failed` | Current public IP is not allowed, wrong PEM path, or lab key mismatch | Use `check-resources.sh`; approve the restricted SSH `/32` update when prompted; verify `SSH_KEY_PATH` and `SSH_USER` in `config.env`. Never share the PEM. |
| `Partial infrastructure detected` | Some resources remain, but the first-time provisioner would create duplicates | Do not rerun `01-provision.sh` blindly. Review `check-resources.sh` and repair only the missing resource. |
| `/health` does not return database `ok` | Compose/DB startup issue or EBS mount problem | Review `docker compose ps` and logs over SSH; check `/var/lib/plantrelay-bootstrap-done` and `/mnt/plantrelay-data` mount on the instance. Run `deploy.sh` only after reviewing its plan. |
| Health says `storage=local` but S3 is expected | Remote `.env`, bucket or instance profile config mismatch | Check `STORAGE_BACKEND`, `S3_BUCKET`, `AWS_REGION` in the remote app configuration and verify the EC2 instance profile. Never paste `.env` contents into chat. |
| Photos are missing after reconnect | App has no photo-bearing plants, or S3 read/version access is unavailable | Run `check-resources.sh --photos`; check bucket objects/versioning and instance-role access without making the bucket public. |
| Restore has finished but health fails | Snapshot/data issue or boot/mount problem | Keep both the restored and old volumes. Inspect EC2 and EBS attachments, then examine bootstrap and Compose logs; do not delete a volume until recovery is verified. |

For initial provisioning, application tests, evidence collection and manual AWS
console screenshots, see [`AWS_DEPLOYMENT_RUNBOOK.md`](AWS_DEPLOYMENT_RUNBOOK.md)
and [`EVIDENCE_CHECKLIST.md`](EVIDENCE_CHECKLIST.md).
