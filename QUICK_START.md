# PlantRelay Quick Start

This guide covers local development and the existing AWS Academy deployment. AWS commands can create billable resources; review each plan and cost warning. The current AWS deployment is already running. Do not rerun provisioning, redeploy, stop, or restore unless you intend to change the live service.

## Run locally

### Prerequisites

- Docker Desktop (Windows) or Docker Engine + Compose v2.
- Python 3.10+ only for helper scripts; the application runs in containers.
- Available local port 8000.

### Configure and start

From the repository root in PowerShell:

```powershell
Copy-Item .env.example .env
python -c "import secrets; print(secrets.token_hex(32))"
python -c "import secrets; print(secrets.token_hex(16))"
```

Put the first generated value into `APP_SECRET_KEY` and the second into
`POSTGRES_PASSWORD` in the local `.env`. Do not paste either value into source
files, evidence or chat. The `.env` is ignored by Git and Docker build context.
Keep local defaults `APP_PORT=8000` and `STORAGE_BACKEND=local`.

Start the stack:

```powershell
docker compose up -d --build
docker compose ps
```

Open <http://localhost:8000>. Both `web` and `db` should become healthy.

Optional synthetic demo data and safe tests:

```powershell
python scripts/seed_demo.py
python scripts/smoke_test.py --cleanup
docker compose -f compose.yaml -f compose.test.yaml run --rm --build web
```

The test stage uses a separate `<POSTGRES_DB>_test` database. `scripts/local_verify.py`
intentionally recreates local containers and stops the local DB briefly; run it
only on the development machine, never on EC2.

## Connect to AWS Academy

1. Start the Learner Lab and wait until it is active.
2. In AWS Details → AWS CLI, refresh the temporary CLI credentials in your
   WSL terminal or the private local credential provider that WSL uses.
4. From WSL, enter the AWS scripts folder and verify the session:

   ```bash
   cd /mnt/c/Users/Belal/Desktop/plantRelay/deploy/aws
   bash ./connect.sh
   ```

`connect.sh` checks AWS CLI, STS identity, region and the configured key pair; it
never prints secret keys or tokens. If credentials expire, refresh them from
AWS Details and run it again.

## Check resources and redeploy

Inventory is read-only:

```bash
bash ./check-resources.sh
bash ./check-resources.sh --photos
```

The second command  checks the instance-role S3 listing and a photo route.
To preview a deployment without changes:

```bash
bash ./deploy.sh --dry-run
```

To intentionally deploy/update the app on the existing, complete infrastructure:

```bash
bash ./deploy.sh
```

Review and confirm its plan. It reuses existing resources and the current remote
`.env`/EBS data. It rebuilds and restarts Compose containers. If a partial or
mismatched infrastructure is found, the wrapper stops instead of blindly
creating duplicates; review `check-resources.sh` and repair the missing item
only after confirming its identity. Do not run `01-provision.sh` over existing
resources.

### Reconnect after EC2 has been stopped

In Windows PowerShell:

```powershell
cd C:\Users\Belal\Desktop\plantRelay\deploy\aws
.\reconnect.ps1 -DryRun
.\reconnect.ps1
```

The helper runs AWS commands in WSL using the WSL credential setup, asks before
starting EC2, waits for status checks, refreshes the public IP and tests
`/health`. It does not rebuild an already healthy app; it asks before calling
`02-deploy-app.sh` if health remains unavailable. Running EC2, EBS and snapshot
storage may incur charges. Stopping an instance reduces compute charges but
EBS, snapshots and S3 remain, and the public IP changes at the next start.

## Back up and restore

Preview first:

```bash
bash ./backup.sh --dry-run
```

Create a PostgreSQL dump and a new EBS snapshot:

```bash
bash ./backup.sh
```

The script asks for confirmation. The compressed SQL dump is stored outside the
repository by default under `~/.plantrelay-aws/backups/`; it contains application
data, so keep it private. The EBS snapshot remains in AWS and may incur storage
charges. `--quiesce` briefly stops the DB during snapshot creation and should be
used only when that interruption is acceptable.

List and verify snapshots without replacing the live data disk:

```bash
bash ./restore.sh --list
bash ./restore.sh --verify --snapshot-id snap-<snapshot-id> --dry-run
bash ./restore.sh --verify --snapshot-id snap-<snapshot-id>
```

A live volume replacement is a separate, disruptive action. It stops EC2,
replaces the attached data disk with a snapshot-derived volume, and loses
writes made after the snapshot. It always requires typing `RESTORE`; the old
data volume is retained for rollback and continues to cost money. Do not use
this workflow unless the team explicitly approves it:

```bash
bash ./restore.sh --replace-live --snapshot-id snap-<snapshot-id> --dry-run
bash ./restore.sh --replace-live --snapshot-id snap-<snapshot-id>
```

## Avoid unnecessary AWS charges

- Stop EC2 when compute is not needed. Stopped
  instances keep their EBS volumes, snapshots and S3 data.
- Review snapshot and temporary restore-volume costs.
- The current service has no NAT Gateway, load balancer, RDS or Elastic IP.
- Use `check-resources.sh` before creating infrastructure. The redeployment
  wrapper intentionally refuses ambiguous partial deployments.
- `99-teardown.sh` permanently removes resources and versioned S3 objects. Run it only after the team/instructor has approved cleanup and the evidence has been submitted. No teardown has been run for this audit.

