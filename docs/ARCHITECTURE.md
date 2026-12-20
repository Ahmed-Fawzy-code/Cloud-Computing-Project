# PlantRelay Architecture

> **Status labels used in this document**
> - **Verified locally** — implemented and exercised on this machine with real command output in `evidence/local/`.
> - **Deployed & verified on AWS** — executed on a real AWS Academy Learner Lab EC2 deployment on 2026-12-18; output in `evidence/aws/` and screenshots in `evidence/aws/screenshots/`.
> - **Not exercised** — designed and implemented, but not yet exercised on AWS (stated explicitly where relevant).

## 1. Diagram

![alt text](image.png)

Editable source: [`architecture.mmd`](architecture.mmd) (Mermaid). The SVG is the rendered diagram used in the report.

## 2. Design in one paragraph

PlantRelay is a single Flask application served by Gunicorn inside a Docker container. It talks to PostgreSQL in a second container over a private Compose bridge network; the database port is never published to the host. Users reach the application over HTTP through an Internet Gateway into a public subnet. Plant photos are stored as objects in a private, versioned Amazon S3 bucket; the application uploads/reads them with the EC2 instance-role credentials and serves them to browsers through short-lived presigned URLs. PostgreSQL files live on a separate EBS data volume mounted at `/mnt/plantrelay-data` and bind-mounted into the database container, so data survives container recreation, redeployment and instance stop/start. A private subnet with no Internet route exists for network isolation and future internal resources.

## 3. Components

| Component | Technology | Responsibility | Status |
|---|---|---|---|
| Browser UI | Server-rendered Jinja2 HTML, `style.css`, small `app.js` | Register/edit plants, record care, browse history, upload/replace/restore photos | Verified locally |
| `web` container | Python 3.12-slim, Flask 3.1, Gunicorn 27 (`gunicorn.conf.py`: 2 workers × 2 threads) | HTTP routes, validation, CSRF, image sniffing, watering-status calculation, storage abstraction | Verified locally |
| `db` container | `postgres:16-alpine` | Relational storage: `plants`, `care_logs` (FK with `ON DELETE CASCADE`) | Verified locally |
| Photo storage (local) | `LocalStorage` in `app/storage.py` | Timestamped version files under `uploads/plants/<id>/versions/` (Docker named volume `uploads` locally) | Verified locally |
| Photo storage (AWS) | `S3Storage` in `app/storage.py` via boto3 (SigV4) | Object per plant at `plants/<id>/photo`; SSE-S3; version listing; restore by server-side copy of an old version; delete all versions on plant deletion; presigned GET URLs | Deployed & verified on AWS (`us-east-1`; 2026-12-18) |
| Compose network | Docker bridge `plantrelay-internal` | Private DNS (`db`, `web`) and container-to-container traffic only | Verified locally and on EC2 |
| EC2 instance | Amazon Linux 2023, `t3.micro`, public subnet, public IPv4, key pair `vockey`, instance profile `LabInstanceProfile` | Runs Docker Engine + Compose plugin; hosts both containers | Deployed & verified (`i-0575cd12f6b1947bc`, 2026-12-18) |
| EBS data volume | 20 GiB `gp3`, same AZ, encrypted, attached `/dev/sdf`, ext4 | Hosts `postgres/` and `uploads/` directories bind-mounted into containers; persisted via `/etc/fstab` by filesystem UUID | Deployed & verified (`vol-07d5837f82a0fbbf6`, 2026-12-18) |
| EBS snapshots | `03-snapshot.sh`, `04-restore-verify.sh` | Point-in-time copy of the data volume; restore is verified on a **new** volume (including row counts) before any swap | Snapshot + restore-to-new-volume verified on AWS (`snap-072422ae4a122232f`); manual live-volume swap not exercised |
| S3 bucket | `plantrelay-photos-<account>-<region>` | Private photo object store with versioning, Block Public Access, SSE-S3 | Deployed & verified (`plantrelay-photos-751845968423-us-east-1`) |
| IAM | Pre-provisioned `LabInstanceProfile` / `LabRole` | Grants the EC2 workload temporary credentials via IMDS (hop limit 2 so containers can reach IMDS); no access keys stored on disk | Deployed & verified on AWS (Learner Lab pre-provisioned role; IMDSv2 required) |
| VPC & networking | VPC `10.0.0.0/16`, public `10.0.1.0/24`, private `10.0.2.0/24`, IGW, two route tables, one security group | Network isolation and controlled inbound access | Deployed & verified on AWS (public IP:5432 blocked, private route table local-only) |
| Automation | Numbered AWS scripts plus `connect.sh`, `check-resources.sh`, `deploy.sh`, `backup.sh`, `restore.sh`, and `reconnect.ps1` | Provision/deploy, read-only inventory, reconnect, database + EBS backup, restore verification/recovery, evidence collection, teardown | Initial scripts `01`–`05` executed against AWS; new toolkit passed syntax and read-only/dry-run checks; no new production deployment/backup/live restore was run; teardown `99` remains pending |

## 4. Data flows

1. **Page request (AWS target):** browser → `http://<EC2 public IPv4>/` → Internet Gateway → public route table → EC2 security group (TCP 80 allowed) → Docker published port `80:8000` → Gunicorn → Flask → PostgreSQL at `db:5432` over the Compose network → HTML response. TCP 22 is allowed only from `SSH_CIDR` for administration; there is no inbound rule for 5432.
2. **Register a plant / record care:** the browser submits a CSRF-protected form. `app/validation.py` validates and normalises fields (UTC timestamps); SQLAlchemy writes to PostgreSQL inside a transaction. A care log of type `watering` immediately changes the dashboard's watering status.
3. **Photo upload:** the upload is size-limited (`MAX_CONTENT_LENGTH`, default 5 MB), checked by magic bytes and extension (`app/images.py`; SVG/GIF/unknown content rejected), then stored through the storage abstraction. With `STORAGE_BACKEND=s3`, `S3Storage.save_photo` uploads to the stable key `plants/<id>/photo` with `ServerSideEncryption=AES256`; S3 versioning keeps the previous object versions automatically.
4. **Photo view:** `GET /plants/<id>/photo` streams the local file (local backend) or returns a `302` redirect to a presigned S3 URL valid for `S3_PRESIGN_EXPIRY` seconds (default 300 s, SigV4). The response carries `Cache-Control: no-store`, and the Content-Security-Policy allows images from `'self'`, `data:` and `https:`.
5. **Photo version history and restore:** the history page lists S3 object versions (or local timestamped version files). Restoring an older version is implemented as a server-side `CopyObject` with `CopySource.VersionId` and `MetadataDirective="COPY"`, which creates a **new** current version from the old bytes while every earlier version remains available. Locally the old file is copied to a new timestamped version file. Deleting a plant deletes all care logs (cascade) and every stored photo version.
6. **Snapshot and restore (verified):** `03-snapshot.sh` created the completed EBS snapshot on 2026-12-18 with `--quiesce`. `04-restore-verify.sh` restored it to a **new** volume in the same AZ, attached it as a temporary third disk, mounted it, started a temporary `postgres:16-alpine` container on the restored data, and ran read-only row-count queries. It then cleaned up only that temporary verification volume; the live volume was not modified. The newer `restore.sh --replace-live` recovery workflow was not executed against production.
7. **Deployment flow:** `01-provision.sh` creates networking, bucket, instance and volume, and stores IDs in `deploy/aws/.state.env`. Cloud-init installs Docker and the Compose plugin and runs `plantrelay-ebs-mount` (from `instance/ebs-mount.sh`). `02-deploy-app.sh` waits for the bootstrap sentinel, copies only application files with `tar` over SSH, generates `.env` on the instance with fresh random secrets, and runs `docker compose -f compose.yaml -f compose.aws.yaml up -d --build`.

## 5. Network design

| Item | Value / rule | Purpose |
|---|---|---|
| VPC | `10.0.0.0/16` (configurable), DNS support + hostnames enabled | Isolated network for the project |
| Public subnet | `10.0.1.0/24` in `<region>a`, `MapPublicIpOnLaunch` | Hosts the EC2 instance (requirement R2) |
| Public route table | `0.0.0.0/0 → Internet Gateway`, associated with the public subnet | Inbound/outbound Internet path |
| Private subnet | `10.0.2.0/24` in `<region>a` | Isolation requirement; reserved for future internal resources |
| Private route table | **Only** the automatic VPC-local route; associated with the private subnet; **no route to the IGW**, no NAT Gateway | Ensures the private subnet has no Internet path |
| Internet Gateway | Attached to the VPC | Entry point for HTTP/SSH |
| Security group | Inbound: TCP 80 from `0.0.0.0/0`; TCP 22 from `SSH_CIDR` only. **No database rule.** Egress: default allow (needed for Docker Hub, GitHub, S3, package repositories) | Least-privilege inbound access |
| Compose network | `plantrelay-internal` (bridge); only `web` and `db` attached | Database reachable only by `web` |
| Database port | `db` service has no `ports:` mapping; PostgreSQL listens on 5432 only inside the network | Requirement R2 / R6 |

**Blocked paths that the verification tests demonstrate (T6):**

1. Administrator machine → `<public IP>:5432` — blocked because no security-group rule and no published host port exist.
2. Host / external network → database container — `docker compose port db 5432` reports no published port and `docker inspect` shows `{"5432/tcp":null}`.
3. Private subnet → Internet Gateway — the private route table contains only the local route.

**Allowed paths:** web container → `db:5432` over the Compose network; administrator machine → HTTP 80; administrator machine → SSH 22 from `SSH_CIDR` only.

Locally, the same Compose network isolation was verified (`evidence/local/02-network-isolation.txt`): host connection to `127.0.0.1:5432` timed out, no host port binding exists for the db container, and `web` connected to `db:5432` at `172.18.0.2:5432`.

## 6. Storage model (R4 explanation)

| Layer | What it is | What it holds in PlantRelay | Survives container recreation? | Survives instance stop/start? | Survives instance termination? |
|---|---|---|---|---|---|
| Container writable layer | Files written inside a container's own filesystem | Nothing important (app code is read-only in the image; Python caches disabled) | No | No | No |
| Docker named volumes (`pgdata`, `uploads`) | Docker-managed directories on the host disk, referenced by name | PostgreSQL data and local photo files **in the local development stack** | Yes | Yes (same host) | No (deleted with `docker compose down -v` or host loss) |
| Bind mount from EBS | A host directory mapped into a container path | On EC2, `compose.aws.yaml` replaces the named volumes with `/mnt/plantrelay-data/postgres → /var/lib/postgresql/data` and `/mnt/plantrelay-data/uploads → /app/uploads` | Yes | Yes | Yes, as long as the EBS volume is kept (`DeleteOnTermination=false` because it is a separate volume) |
| EBS data volume | Network-attached block storage in one AZ | ext4 filesystem mounted at `/mnt/plantrelay-data`, holding `postgres/` and `uploads/` | Yes | Yes (mounted by UUID from `/etc/fstab`) | Yes (separate volume; must be deleted manually or by teardown) |
| EBS snapshot | Point-in-time copy of the EBS volume | Backup of database and uploads; restored to a **new** volume for verification/recovery | Yes | Yes | Yes (until deleted) |
| Amazon S3 | Object storage | Plant photographs (`plants/<id>/photo`) with every version | Yes | Yes | Yes (bucket persists independently of EC2) |

Why S3 for photos and EBS for database files: photos are independent objects that grow without bound, benefit from S3 durability/versioning/presigned access and can be served without routing bytes through the application; PostgreSQL needs a POSIX filesystem with low-latency block access, which EBS provides to exactly one instance in its AZ. See `docs/DECISIONS.md` (D2).

## 7. Security design

- **No secrets in the repository or image:** `.env` is git-ignored and Docker-ignored; `.env.example` contains placeholders only. On EC2, `.env` is generated on the instance with `openssl rand` and `umask 077`.
- **No long-lived AWS credentials:** the EC2 workload uses `LabInstanceProfile` via IMDSv2 (`HttpTokens=required`, `HttpPutResponseHopLimit=2`). Lab CLI credentials are temporary and never written into scripts.
- **Private bucket:** Block Public Access (all four settings), SSE-S3, versioning. Access is only through the application role or a short-lived presigned URL. The unsigned object URL returns 403.
- **Short-lived presigned URLs:** default 300 s, created on demand by the photo route; responses are `Cache-Control: no-store`.
- **Upload safety:** extension whitelist, magic-byte sniffing, extension/content match, empty-file rejection, `MAX_CONTENT_LENGTH` limit (413 handler), SVG rejected; files are never served as HTML (photos are served with a sniffed image MIME type and `X-Content-Type-Options: nosniff`).
- **Web hardening:** CSRF tokens on every POST (Flask-WTF), `SESSION_COOKIE_HTTPONLY`, `SESSION_COOKIE_SAMESITE=Lax`, Content-Security-Policy (`default-src 'self'; img-src 'self' data: https:; style-src 'self'; script-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'self'`), `X-Frame-Options: DENY`, `Referrer-Policy: same-origin`, custom 404/400/413/500 pages.
- **Least-privilege network:** only ports 80 and restricted 22 are reachable; database has no host port and no security-group rule.
- **Least-privilege IAM target:** a scoped policy for the photo bucket is documented in `docs/IAM_MATRIX.md`; Learner Lab normally restricts custom IAM, so the pre-provisioned `LabRole` is used and the restriction is reported honestly.

## 8. Failure handling and recovery

| Failure | Behaviour | Evidence |
|---|---|---|
| Web process crashes | Docker `restart: unless-stopped` restarts the container; `/health` recovers | Local: recovery in 6.4 s, `RestartCount` 0 → 1 (`evidence/local/04-failure-recovery.txt`) |
| Database container stops | `/health` returns HTTP 503 `{"database":"error"}`; the web container stays up; SQLAlchemy `pool_pre_ping` reconnects when the database returns | Local: 503 observed, recovery to 200 in 1.2 s after `docker compose start db` |
| Web container recreated / stack restarted | PostgreSQL data and photo files persist in the volumes | Local: record + photo SHA-256 unchanged after `--force-recreate` and after `docker compose down` + `up -d` |
| Instance reboot / stop-start | EBS volume mounts by UUID via `/etc/fstab`; Docker starts at boot; containers with `restart: unless-stopped` come back; public IPv4 changes and is refreshed by `02-deploy-app.sh` | Not exercised on AWS (fstab entry and restart policy verified in `09-ebs-mount.txt`/`08-runtime-docker.txt`; a stop/start was not performed) |
| Data corruption / bad change | Restore latest EBS snapshot to a new volume, verify row counts, then swap or recover manually | Verified on AWS to a new volume (`13-snapshot.txt`, `14-restore-verify.txt`: `plants=6`, `care_logs=13`, `PG_VERSION 16`); live-volume swap not exercised |
| Photo accidentally replaced | Earlier S3 object versions remain; the history page restores a chosen version as a new current version | Verified locally and on real S3 (`05-s3-bucket.txt` lists 4 versions for `plants/2/photo`; screenshot `D2-restored-version.png`) |

## 9. Local vs AWS deployment

| Aspect | Local (`compose.yaml`) | AWS (`compose.yaml` + `compose.aws.yaml`) |
|---|---|---|
| Host port | `${APP_PORT:-8000}` → 8000 | `80` → 8000 |
| Database data | Named volume `pgdata` | EBS bind mount `/mnt/plantrelay-data/postgres` |
| Uploads | Named volume `uploads` | EBS bind mount `/mnt/plantrelay-data/uploads` |
| Photo storage | `STORAGE_BACKEND=local` | `STORAGE_BACKEND=s3` (private versioned bucket) |
| Credentials | `.env` on the developer machine | `.env` generated on the instance; AWS access via instance profile |
| TLS | None (HTTP on localhost) | None in the MVP (HTTP on the EC2 public IP; see limitations) |

## 10. Deployed AWS inventory (observed 2026-12-18, `us-east-1`)

Region `us-east-1` was used because the Learner Lab key pair `vockey` existed only in `us-east-1` (no key pairs existed in `us-west-2`). All IDs below are from the real deployment; evidence is in `evidence/aws/`.

| Resource | Name / configuration | Actual ID / value after deployment |
|---|---|---|
| Region / AZ | `us-east-1` / `us-east-1a` | `us-east-1` / `us-east-1a` |
| VPC | `plantrelay-vpc`, `10.0.0.0/16` | `vpc-0f17421600cc06767` |
| Public subnet | `plantrelay-public-subnet`, `10.0.1.0/24`, route `0.0.0.0/0` → IGW | `subnet-064cfd48b4bfce433` |
| Private subnet | `plantrelay-private-subnet`, `10.0.2.0/24`, route table local-only (no IGW/NAT) | `subnet-0144cf2870535be59` |
| Internet Gateway | `plantrelay-igw` | `igw-0c2d6a5dbd27a3b4a` |
| Route tables | `plantrelay-public-rt`, `plantrelay-private-rt` | `rtb-0bddded350b0c4406` (public), `rtb-0528dc5931457d85e` (private) |
| Security group | `plantrelay-web-sg`: TCP 80 from `0.0.0.0/0`, TCP 22 from `156.212.52.62/32`, no database rule | `sg-005550287e46ed876` |
| EC2 instance | `plantrelay-web`, `t3.micro`, AL2023, `running`, status checks `ok` | `i-0575cd12f6b1947bc` |
| AMI | Latest AL2023 x86_64 from SSM public parameter | `ami-00f520ee0512d18fc` |
| Public endpoint | `http://32.192.190.210/` | `http://32.192.190.210/` (`/health` → `{"database":"ok","status":"ok","storage":"s3"}`) |
| EBS data volume | `plantrelay-data`, 20 GiB gp3, encrypted, `us-east-1a`, attached `/dev/sdf` (`/dev/nvme1n1`), ext4 at `/mnt/plantrelay-data` | `vol-07d5837f82a0fbbf6` |
| Snapshot | `plantrelay-data-snapshot`, completed, 20 GiB, encrypted | `snap-072422ae4a122232f` |
| S3 bucket | `plantrelay-photos-751845968423-us-east-1`: private, versioning Enabled, all 4 Block Public Access flags true, SSE-S3 (AES256), no bucket policy | `plantrelay-photos-751845968423-us-east-1` |
| Instance profile | `LabInstanceProfile` → `LabRole` (Learner Lab pre-provisioned), IMDSv2 required (`HttpTokens: required`, hop limit 2) | `arn:aws:iam::751845968423:instance-profile/LabInstanceProfile` |
| Account / caller | Temporary Learner Lab assumed role (`voclabs`) | Account `751845968423` |

### Real-world deployment fixes applied to the scripts during this run

The first live run surfaced four issues that static checks could not; all were fixed in the repository and the deployment then succeeded:

1. `02-deploy-app.sh`: `/opt/plantrelay` is created with `sudo` and chowned to `ec2-user` (AL2023 login users cannot write to `/opt`).
2. `instance/user-data.sh`: `ec2-user` is added to the `docker` group, and the official `buildx` plugin (v0.39.1) is installed because AL2023's Docker package ships buildx 0.12, older than Compose v5's minimum 0.17.
3. `04-restore-verify.sh`: `sudo` is used to read the restored `postgres/` directory (mode 700, uid 70) and to mount/unmount the restored volume.
4. `scripts/smoke_test.py`: photo checks follow the cross-origin 302 redirect to the S3 presigned URL before comparing bytes (local backend still returns 200 directly).

## 11. Known limitations and future work

- **Single instance, single AZ.** No automatic failover; an instance or AZ outage takes the app offline until the instance restarts or the snapshot is restored to a new instance. Acceptable for the course scope and Learner Lab; production would use an Auto Scaling group across AZs behind an Application Load Balancer, with RDS for PostgreSQL in private subnets.
- **No TLS/domain.** The MVP is served over HTTP on the public IP. A production deployment would add Route 53 + ACM + an ALB (or CloudFront) for HTTPS.
- **No authentication.** The brief does not require user accounts; “performed by” is free text. Authentication and per-user permissions are the first functional extension.
- **EC2 public IP changes on stop/start.** Documented and handled by refreshing the address in scripts; a production design would use an Elastic IP or DNS name.
- **Presigned URLs depend on the instance clock and role session.** They expire after 300 s by design; a browser that keeps a photo tab open longer reloads through the application.
- **`LabRole` is broad.** Learner Lab typically prevents creating scoped IAM roles; the least-privilege policy in `docs/IAM_MATRIX.md` is the target if custom IAM becomes available.
- **Local Docker Desktop measurements** (build time) are machine-specific.
