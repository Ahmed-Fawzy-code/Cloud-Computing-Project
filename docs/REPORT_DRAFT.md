# PlantRelay: A Shared Plant-Care and Handover Tracker on AWS

**CSE363 Cloud Computing — Project Report (draft)**

| Team member | Student ID (from proposal) | Role |
|---|---|---|
| Ahmed Mohamed Fawzy | 23101889 | Solution Architect & Research Lead |
| Belal Ashraf Mostafa Zaki | 23101559 | AWS Compute & Networking Lead |
| Mahmoud Esmail Elsaid | 23101596 | IAM & Storage Lead |
| Ahmed Tharwat Abdelhamed | 23101351 | Docker & Deployment Lead |
| Abdelrahman Sameh Atta | 23101576 | AWS CLI, Automation & Cost Lead |
| Ahmed Mahmoud | 22101289 | Testing & Documentation Lead |

**Date:** December 2026

> **Status of this draft.** Local results are from real runs on 2026-12-17 (`evidence/local/`). The initial AWS deployment and automated checks ran against a real AWS Academy Learner Lab account in `us-east-1` on 2026-12-18; original evidence is in `evidence/aws/`, with fresh read-only CLI output in `evidence/aws/submission-2026-12-18/`. Actual screenshots A, E (redacted), F, I and J are now present and visually inspected. J's screenshot set does not visibly include the private subnet, though fresh CLI output documents it. Existing B/B2/C/D/D2 screenshots show their page content but omit browser address bars. G/H convenience screenshots and K/teardown are pending; K/teardown remain intentionally deferred while AWS resources are kept running. The team must complete final content review, contribution details, course-policy confirmation, signatures and page-count/format checks.

---

## Abstract

PlantRelay is a small cloud-hosted web application that helps a group of people share the care of plants and hand responsibility between caretakers without losing track of what was done. It supports two main workflows: registering a plant and recording care activities (with optional photographs), and retrieving or updating plant information, including care history and earlier versions of plant photos. The application is built with Python, Flask and PostgreSQL, packaged as a multi-stage Docker image, and deployed as two cooperating Docker Compose services — a web service and a database service — on an Amazon EC2 instance in a custom VPC. Structured data lives in PostgreSQL on a dedicated encrypted Amazon EBS volume; photographs live in a private, versioned Amazon S3 bucket and are served to browsers through short-lived presigned URLs. Infrastructure is created and removed with reusable AWS CLI scripts. Locally, the system passed 84 automated tests, a 21-check end-to-end HTTP smoke test, and a 20-check Docker verification covering container cooperation, network isolation, persistence and failure recovery. A measured image comparison showed that the optimised multi-stage image is 1.76 GB → 325 MB and builds in 188.2 s → 69.3 s compared with an unoptimised baseline. The system was then deployed to a real AWS Academy Learner Lab account in `us-east-1`: the application became reachable at `http://32.192.190.210/` with S3-backed photo storage, passed all 21 end-to-end smoke checks on EC2, demonstrated S3 version history and restore on the real bucket, and passed an EBS snapshot/restore verification to a new volume (6 plants and 13 care logs recovered) plus a database-outage recovery test (HTTP 503 → 200). Teardown is pending the team's keep/teardown decision after console screenshots are captured.

---

## 1. Introduction

### 1.1 Problem

Student clubs, shared flats and small offices often keep plants in shared spaces. When the person who usually waters them is away or hands over responsibility, information about which plant was watered and when, what species it is, where it stands, and what it looks like is scattered across chat messages and memory. A lightweight shared tracker solves this: every caretaker can see the current state of each plant, record what they did, and attach photos so that handover is unambiguous.

### 1.2 Objectives

1. Implement a usable application with two workflows: (a) register a plant and record care, and (b) retrieve/update plant information including photos and history.
2. Store structured data in a managed relational service (PostgreSQL in a container) and photographs as objects in Amazon S3, with versioning and controlled access.
3. Deploy the application on AWS within the AWS Academy Learner Lab constraints: one EC2 instance in a public subnet of a custom VPC, a private subnet with no Internet route, no NAT Gateway, no permanent access keys, and temporary session credentials.
4. Persist application data on an independent EBS volume, demonstrate backup by snapshot and restore to a new volume, and provide clean teardown.
5. Package the application with a student-authored Dockerfile and Docker Compose, and quantify at least two improvements over a baseline with a measured comparison.
6. Automate provisioning, deployment, snapshot/restore verification, evidence collection and teardown with reusable scripts.

### 1.3 Scope and non-goals

The brief does not require user accounts, so PlantRelay has no login; care records carry a free-text "Performed by" name. The application is a single-instance course deployment, not a high-availability production system: it has no load balancer, no TLS certificate, and no managed database service. These limitations are discussed in Section 9.

---

## 2. Requirements and Architecture

### 2.1 Functional requirements

| ID | Requirement |
|---|---|
| F1 | Register a plant with name, species, location, light needs, watering interval (days), acquired date, notes and an optional photo. |
| F2 | View a dashboard of all plants sorted by watering urgency (never watered → overdue → due today → OK), with a clear status label for each plant. |
| F3 | View a plant's details, photo, care history and next watering status. |
| F4 | Record a care activity (watering, fertilizing, pruning, repotting, misting, other) with date/time and who performed it; optionally attach a photo. |
| F5 | Edit plant details; replace the photo; edit or delete individual care records. |
| F6 | Browse earlier versions of a plant's photo and restore an earlier version as the current photo. |
| F7 | Delete a plant, removing its care records and all stored photo versions. |
| F8 | Expose a health endpoint (`GET /health`) reporting application and database status. |

### 2.2 Non-functional requirements

- **Security:** CSRF protection on all state-changing forms; upload validation by content (magic bytes) and extension; no inline scripts/styles (strict CSP); no database port exposed to the host or the Internet; private S3 bucket with Block Public Access; short-lived presigned URLs; no permanent AWS keys.
- **Reliability:** container health checks; ordered startup (`depends_on: condition: service_healthy`); restart policy; automatic reconnection when the database returns; data on an independent volume with snapshot backup.
- **Operability and cost:** readable logs, a health endpoint, an operations snapshot script, documented runbook, and complete teardown.

### 2.3 Architecture

Figure 1 (`docs/architecture.svg`, editable source `docs/architecture.mmd`) shows the deployed AWS architecture. The design is summarised below; component details and data flows are in `docs/ARCHITECTURE.md`.

**Request path.** A caretaker's browser sends HTTP requests to the EC2 instance's public IPv4 address. Traffic enters the VPC `10.0.0.0/16` through an Internet Gateway into the public subnet `10.0.1.0/24`, whose route table sends `0.0.0.0/0` to the IGW. The security group allows inbound TCP 80 from anywhere and TCP 22 only from the administrator's `SSH_CIDR`; there is no inbound rule for 5432. Docker publishes host port 80 to the `web` container's port 8000, where Gunicorn serves the Flask application.

**Container cooperation.** Compose runs two services on a user-defined bridge network `plantrelay-internal`. The `web` service (multi-stage `python:3.12-slim` image, non-root user `app`) connects to PostgreSQL at `db:5432` over this network. The `db` service (`postgres:16-alpine`) has no `ports:` mapping, so PostgreSQL is unreachable from the host or the Internet; only containers on the Compose network can connect. Compose starts `web` only after the `db` health check (`pg_isready`) passes, and both services define health checks and `restart: unless-stopped`.

**Storage split.** Structured data (plants, care logs) is stored in PostgreSQL, whose data directory is bind-mounted from a dedicated 20 GiB encrypted `gp3` EBS volume at `/mnt/plantrelay-data/postgres`. The volume is created in the same Availability Zone as the instance, formatted ext4 by cloud-init on first boot, mounted by filesystem UUID via `/etc/fstab`, and survives instance stop/start and termination. Photographs are stored in a private S3 bucket (`plantrelay-photos-<account>-<region>`) with versioning enabled, Block Public Access enabled, default SSE-S3 encryption and no bucket policy. The `web` container accesses S3 using temporary credentials from the attached instance profile via IMDSv2; browsers never receive AWS credentials, only presigned URLs valid for 300 seconds.

**Private subnet.** A second subnet `10.0.2.0/24` has a route table containing only the VPC-local route: no route to the Internet Gateway and no NAT Gateway (not available in Learner Lab). It is not used by the MVP and exists to satisfy the network-isolation requirement and to reserve space for future internal resources.

**Automation.** The numbered scripts in `deploy/aws/` provide provisioning, deployment, snapshot/restore verification, evidence collection and teardown. The reusable `connect.sh`, `check-resources.sh`, `deploy.sh`, `backup.sh`, `restore.sh` and `reconnect.ps1` wrappers add read-only inventory, guarded reuse, backups and recovery. The wrappers passed Bash syntax checks and read-only/dry-run validation; their production deploy/backup/live-restore actions were not run during the submission pass. Cloud-init on first boot installs Docker Engine and the Compose plugin and runs the EBS mount helper.

### 2.4 Technology choices

| Layer | Choice | Reason |
|---|---|---|
| Backend | Python 3.12, Flask 3.1, Gunicorn 27 | Simple, well documented; server-rendered templates avoid a separate frontend toolchain |
| Database | PostgreSQL 16 (`postgres:16-alpine`), SQLAlchemy 2 / Flask-SQLAlchemy, psycopg 3 | Relational integrity (foreign keys, cascade), transactions, small official image |
| Photo storage | Storage abstraction: local filesystem (development) or Amazon S3 (AWS) via boto3 | Same application code locally and in the cloud; local tests need no AWS account |
| Forms and security | Flask-WTF (CSRF), server-side validation, magic-byte image sniffing, strict CSP | No login required by the brief; protect the shared app against common web abuse |
| Containers | Multi-stage `Dockerfile` (`builder` → `test` → `runtime`), `compose.yaml`, `compose.aws.yaml`, `compose.test.yaml` | Meets Docker requirements; AWS overlay swaps named volumes for EBS bind mounts |
| Tests | pytest 9 + moto (S3 mock) against real PostgreSQL | 84 automated tests without an AWS account |

---

## 3. Implementation

### 3.1 Application

The application is a Flask app factory (`app/__init__.py`) with three route modules: `main` (dashboard and `/health`), `plants` (register, detail, edit, delete, photo upload/view/history/restore) and `care_logs` (add, edit, delete). Two SQLAlchemy models represent `Plant` and `CareLog`; care logs reference a plant with `ON DELETE CASCADE`. The care module computes each plant's watering status from its watering interval and its latest watering log, and the dashboard sorts plants by urgency.

Validation is centralised in `app/validation.py` (field presence, length limits, interval range, whitelisted care types, UTC date/time parsing). Image uploads are checked in `app/images.py`: the first bytes must match JPEG, PNG or WebP magic signatures, and the file extension must agree with the detected format; SVG, GIF, empty files and files over `MAX_UPLOAD_MB` are rejected. All forms carry Flask-WTF CSRF tokens. Responses include a strict Content-Security-Policy without inline scripts or styles, `X-Frame-Options: DENY`, `X-Content-Type-Options: nosniff` and `Referrer-Policy: same-origin`.

### 3.2 Photo storage abstraction

`app/storage.py` defines a common interface with two implementations.

- **`LocalStorage`** stores each photo as a timestamped file under `uploads/plants/<id>/versions/`. The newest file is current; restoring an older version copies its bytes into a new timestamped file, keeping the complete history. Deleting a plant removes its whole directory.
- **`S3Storage`** stores each plant's photo at the stable key `plants/<id>/photo` with `ServerSideEncryption=AES256`. Because the key is stable and bucket versioning is on, each replacement creates a new S3 object version. Listing versions uses `list_object_versions`; restoring an old version issues a server-side `CopyObject` with `CopySource.VersionId` set to the old version, which creates a new current version while preserving all earlier ones. Deleting a plant removes every version and delete marker of the key. Viewing a photo returns a `302` redirect to a presigned GET URL generated with AWS Signature Version 4 and a 300-second expiry; responses use `Cache-Control: no-store`. The boto3 client is configured explicitly with `signature_version="s3v4"` plus bounded connect/read timeouts and standard retries, because the default configuration produced legacy SigV2 presigned URLs in `us-east-1` during development.

The backend is selected by `STORAGE_BACKEND` (`local` or `s3`).

### 3.3 Containers and Compose

`Dockerfile` has three stages. The `builder` stage creates a virtual environment in `/opt/venv` from `requirements.txt`. The `test` stage additionally installs `requirements-dev.txt` and is used only by `compose.test.yaml` to run pytest. The `runtime` stage starts from `python:3.12-slim`, copies the virtual environment and application code, creates a non-root user `app` (uid 1001), owns `/app/uploads` to it, declares a `HEALTHCHECK` against `/health`, and starts the application via `init_db` followed by Gunicorn (`gunicorn.conf.py`: 2 workers × 2 threads, gthread). `.dockerignore` excludes `.env`, `.git`, `.venv`, caches, evidence, docs and deployment scripts while keeping `tests/` and `requirements-dev.txt` so the test stage works.

`compose.yaml` defines the `plantrelay` project with two services on the `plantrelay-internal` network: `db` (no ports, `pg_isready` health check, named volume `pgdata`) and `web` (built from the `runtime` target, `init: true`, port `${APP_PORT:-8000}:8000`, named volume `uploads`, depends on `db` being healthy, health check via Python `urllib` to `/health`, `restart: unless-stopped`). `compose.aws.yaml` overrides only the volumes with bind mounts from `${EBS_DATA_DIR:-/mnt/plantrelay-data}`. `compose.test.yaml` selects the `test` target and runs pytest.

### 3.4 AWS automation

- **`01-provision.sh`** creates the VPC, public and private subnets, Internet Gateway, route tables and associations, security group, S3 bucket (versioning, Block Public Access, SSE-S3, tags), EC2 instance (latest Amazon Linux 2023 x86_64 AMI via SSM public parameter, `t3.micro`, key `vockey`, instance profile `LabInstanceProfile`, IMDSv2 required with hop limit 2, 8 GiB gp3 root volume), and a separate encrypted 20 GiB gp3 EBS volume in the same AZ attached as `/dev/sdf`. Resource IDs are written incrementally to a git-ignored state file. Cloud-init user-data installs Docker Engine, the Compose plugin, configures log rotation, runs the EBS mount helper (`instance/ebs-mount.sh`) and creates a bootstrap-done sentinel.
- **`02-deploy-app.sh`** refreshes the public IP, waits for SSH and the sentinel, copies application files with `tar` over SSH, generates `/opt/plantrelay/.env` with random secrets on the instance (only if absent), and runs `docker compose -f compose.yaml -f compose.aws.yaml up -d --build`, then polls `/health`.
- **`03-snapshot.sh`** snapshots the data volume, optionally stopping `db` briefly (`--quiesce`) for filesystem consistency, waits for `completed` and logs the snapshot ID.
- **`04-restore-verify.sh`** creates a **new** volume from the snapshot in the same AZ, attaches it as a temporary third device, mounts it, inspects `PG_VERSION` and directories, starts a temporary `postgres:16-alpine` container on the restored files, runs read-only row-count queries, then detaches and deletes the temporary volume unless `--keep-volume` is given. The live volume is never modified.
- **`05-collect-evidence.sh`** captures non-sensitive AWS and runtime evidence (identity, network configuration, instance, volumes, snapshots, S3 settings and versions, IAM role, HTTP checks, Docker status, EBS mount, allowed/blocked probes, redacted presigned redirect) into `evidence/aws/`.
- **`99-teardown.sh`** deletes the instance, EBS volumes (data and temporary restore volumes), snapshots, S3 bucket (every version and delete marker), security group, route tables, subnets, Internet Gateway and VPC, with an explicit typed confirmation.
- **`scripts/ops-check.sh`** prints a read-only operational snapshot (Compose status, `/health`, `docker stats`, disk/EBS usage, S3 versioning when on EC2, recent logs).

**AWS CLI compared with the Console (R7).** CLI advantage: a documented command or script can be repeated, reviewed and captured as text, which supports reproducibility and automated inventory. Limitation: commands require careful parameter/credential configuration and provide less visual context than the Console; errors can be terse and destructive calls need extra safeguards. This project uses confirmation prompts, read-only inventory and dry-run modes for the new wrappers.

---

## 4. Research Decisions and Measured Comparison

The full record — alternatives, criteria, sources and evidence labels — is in `docs/DECISIONS.md`. This section summarises the main decisions.

### 4.1 Photo storage: private versioned S3 with presigned URLs (D1)

**Alternatives:** storing images as `BYTEA` in PostgreSQL (bloats the database and backups, streams every image through the app); keeping images on EBS only (no object versioning or independent durability); a public-read bucket (uncontrolled access).

**Decision:** store photos in S3 at `plants/<id>/photo` with versioning, Block Public Access, SSE-S3 and no bucket policy. The application reads and writes with the instance role; browsers receive 300-second SigV4 presigned URLs. Restoring an old version is a server-side copy that creates a new current version, preserving history. *Reasoning [Opinion]:* this separates large immutable-ish objects from relational data, keeps the bucket private, and avoids proxying image bytes through the application.

**Evidence:** the S3 code path passed moto-based tests (versioning, SSE-S3 header, SigV4 presigned URL format, version restore, delete-all-versions) and the local backend passed versioning/restore tests and the smoke test. Real S3 behaviour was verified on 2026-12-18: bucket versioning `Enabled`; all four Block Public Access flags `true`; default encryption `AES256` (SSE-S3); no bucket policy (`NoSuchBucketPolicy`); object versions listed (3 versions of `plants/1/photo`, 4 of `plants/2/photo`, 1 each for demo plants 4–7); the photo route returns `302` to a presigned URL with `X-Amz-Expires=300`; an unsigned request to the raw object URL returns **HTTP 403** (`evidence/aws/05-s3-bucket.txt`, `11-s3-presigned-redirect.txt`; screenshots D, D2).

### 4.2 Container image optimisation with a measured comparison (D2)

**Improvements:** (1) replace the full `python:3.12` single-stage root build with a three-stage `python:3.12-slim` build that copies only a virtual environment and application code into the runtime stage; (2) run as a non-root user (`app`, uid 1001) and add a container health check.

**Measurement [Measured]:** both images were built on the same machine on 2026-12-17 with `--no-cache` (Docker Engine 29.9.3, linux/amd64). Logs are in `evidence/local/image-build-baseline.log` and `image-build-optimized.log`; the summary is in `evidence/local/image-comparison.txt`.

| Metric | Baseline (`docker/Dockerfile.baseline`) | Optimised (`Dockerfile`) | Change |
|---|---|---|---|
| Base image | `python:3.12` (full) | `python:3.12-slim` | — |
| Stages | 1 | 3 (`builder`, `test`, `runtime`) | — |
| Runtime user | root | `app` (uid 1001) | Non-root |
| Image size | 1.76 GB (1,682.4 MB) | 325 MB (310.1 MB) | **−81.5 %** |
| Clean build time | 188.2 s | 69.3 s | **−63.2 %** |
| Filesystem layers | 11 | 8 | −3 |

The separate test image is 442 MB and is never deployed. Build times are machine- and network-dependent; image sizes depend on the base tags at build time.

### 4.3 Persistence: dedicated EBS volume with bind mounts (D3)

**Alternatives:** Docker named volume on the instance's root disk (tied to the instance lifecycle, no independent snapshot); Amazon RDS (managed but adds cost, quotas and moves the database out of the required Compose architecture); EFS (more expensive, unnecessary).

**Decision:** a separate encrypted 20 GiB `gp3` EBS volume in the same AZ, mounted at `/mnt/plantrelay-data` by UUID and bind-mounted into `db` and `web` by the `compose.aws.yaml` overlay. Snapshots are taken with `03-snapshot.sh` and verified by restoring to a new volume with `04-restore-verify.sh`. Locally, the same overlay mechanism was rehearsed with named volumes. On AWS the live volume `vol-07d5837f82a0fbbf6` (`us-east-1a`, encrypted) was snapshotted with `--quiesce` to `snap-072422ae4a122232f`; the snapshot reached `completed` (100%, 20 GiB) in under a minute. `04-restore-verify.sh` created a new volume in `us-east-1a`, attached it as `/dev/nvme2n1`, mounted it, confirmed `PG_VERSION` 16 and row counts `plants=6`, `care_logs=13`, `plants_with_photo=6`, `latest_plant=Peace Lily`, printed `RESTORE VERIFICATION PASSED`, then deleted the temporary volume; the live volume was never modified (`evidence/aws/13-snapshot.txt`, `14-restore-verify.txt`).

### 4.4 Network isolation (D4)

**Decision:** the `db` service publishes no host port; the security group has no 5432 rule (only 80 from anywhere and 22 from `SSH_CIDR`); the private subnet's route table contains only the VPC-local route and no NAT Gateway exists. Locally it was measured that `docker compose port db 5432` reports no published port (`:0`), `docker inspect` shows `{"5432/tcp":null}`, connections from the host to `127.0.0.1:5432` and `localhost:5432` time out, while the `web` container connects to `db:5432` (`172.18.0.2:5432`). On AWS the same probes were repeated: a TCP connection from the administrator machine to `32.192.190.210:5432` timed out (blocked), HTTP on port 80 returned 200, `docker compose port db 5432` printed `:0`, `docker inspect` showed `{"5432/tcp":null}`, the security group allowed only TCP 80 from `0.0.0.0/0` and TCP 22 from `156.212.52.62/32`, and the private route table `rtb-0528dc5931457d85e` contained only `10.0.0.0/16 → local` (`evidence/aws/10-network-tests.txt`, `02-network-vpc.txt`).

### 4.5 Health checks and recovery (D5)

**Decision:** `restart: unless-stopped`, `depends_on` with `service_healthy`, a `/health` endpoint that executes `SELECT 1` and returns 503 when the database is unavailable, SQLAlchemy `pool_pre_ping`, and a connection-retry loop in `init_db`. *Finding:* `docker compose kill web` is treated as an explicit stop and is not restarted by the policy; a real crash was simulated by killing the Gunicorn master inside the container, after which Docker restarted the container (`RestartCount` 0 → 1, healthy again in 6.4 s). Stopping `db` produced HTTP 503 within 4.0 s; after `docker compose start db`, `/health` returned 200 again in 1.2 s without restarting `web`.

### 4.6 SigV4 presigning (D6) and upload validation (D7)

Presigned URLs are generated with an explicitly SigV4-configured boto3 client so the format does not depend on the region or boto3 defaults. Uploads are validated by magic bytes and extension rather than extension alone, blocking disguised HTML/SVG content without adding image-processing dependencies. No user accounts are implemented (not required by the brief); this is stated as a limitation.

---

## 5. Testing and Results

### 5.1 Test approach

Testing combines automated pytest tests, an end-to-end HTTP smoke test, a Docker rehearsal script that exercises the infrastructure-level requirements locally, and an AWS verification run following the runbook. The mapping to the course's verification tests T1–T8 is in `docs/TEST_PLAN.md`; raw outputs are in `evidence/local/` (real, 2026-12-17) and `evidence/aws/` (real Learner Lab run, 2026-12-18).

### 5.2 Automated test suite

Running the test stage against a real PostgreSQL 16 container produced **84 passed in 21.19 s** (`evidence/local/06-pytest.txt`). The suite covers watering-status logic, image validation, form validation, plant and care-log routes, the health endpoint contract (200/503), security headers and CSRF rejection, and the S3 backend against moto (versioning, SSE-S3, SigV4 presigned URL format, version restore, deletion of all versions).

### 5.3 End-to-end smoke test

`scripts/smoke_test.py` uses only the Python standard library and drives the running application through real HTTP forms with CSRF tokens and multipart uploads: register a plant with a photo, add a care log, edit the plant, replace the photo, list versions, restore the first version, delete the plant and confirm 404. Result: **21 checks passed, 0 failed** (`evidence/local/07-smoke-test.txt`).

### 5.4 Local Docker verification (T2, T3, T6, T8 rehearsal)

`scripts/local_verify.py` produced **20/20 passing checks**:

| Area | Result | Evidence |
|---|---|---|
| T2 Cooperation | Both services healthy; `/health` 200; web → db:5432 connected (`172.18.0.2:5432`); logs show Gunicorn + PostgreSQL startup | `01-container-status.txt`, `02-network-isolation.txt`, `05-logs.txt` |
| T6 Isolation (local) | No published DB port (`:0`, `{"5432/tcp":null}`); host connections to 5432 time out; web reaches db | `02-network-isolation.txt` |
| T3 Persistence | Plant + photo (identical SHA-256) survived `web` recreation (healthy in 6.2 s) and `docker compose down` + `up -d` (healthy in 5.3 s) | `03-persistence.txt` |
| T8 Failure/recovery | App crash → automatic restart in 6.4 s (`RestartCount` 0 → 1); db stop → 503 within 4.0 s → db start → 200 in 1.2 s | `04-failure-recovery.txt` |
| Operations check | `scripts/ops-check.sh` → `RESULT: OK` | `08-ops-check.txt` |

### 5.5 Image measurement

Reported in Section 4.2 and `docs/DECISIONS.md` D2: baseline 1.76 GB / 188.2 s vs optimised 325 MB / 69.3 s.

### 5.6 Static validation of automation scripts

The original AWS/operations Bash scripts and generated cloud-init user-data passed `bash -n`; ShellCheck 0.12.0 reported no findings for that original set (with documented exceptions for literal remote commands and JMESPath backticks). Those numbered scripts were executed against AWS (`01`–`05`). The live run exposed four issues that were fixed in the repository: `/opt/plantrelay` ownership (`02-deploy-app.sh`), `ec2-user` Docker group membership and installing buildx v0.39.1 on AL2023 (`instance/user-data.sh`), `sudo` for reading/mounting the restored volume (`04-restore-verify.sh`), and following the S3 presigned redirect in the smoke test (`scripts/smoke_test.py`). During this submission pass, `lib.sh` and the six new Bash toolkit scripts passed `bash -n`; ShellCheck was unavailable, so no lint result is claimed for the new scripts. Read-only AWS inventory/photo checks, deploy/backup/restore dry runs, PowerShell syntax parsing, and reconnect health verification passed. No production deploy, database backup, or live volume swap was run. Failed initial-attempt logs remain in `evidence/aws/00-*-attempt*.txt`.

### 5.7 AWS verification results (T1–T8)

Real deployment: account `751845968423`, region `us-east-1` (chosen because the lab key pair `vockey` existed only there), AZ `us-east-1a`, instance `i-0575cd12f6b1947bc` (`t3.micro`, AL2023, public IP `32.192.190.210`), EBS data volume `vol-07d5837f82a0fbbf6`, bucket `plantrelay-photos-751845968423-us-east-1`, `LabInstanceProfile`/`LabRole`.

| Test | Result | Observed values | Evidence |
|---|---|---|---|
| T1 Reachability + workflow | **Pass** | `/health` HTTP 200 with `"storage":"s3"`; dashboard HTTP 200; smoke test on EC2 **21 checks passed, 0 failed**; 4 demo plants seeded with photos and care history | `07-app-http.txt`, `12-smoke-test.txt`, `12b-seed-demo.txt`, screenshots B, B2, C |
| T2 Container cooperation | **Pass** | both containers `Up (healthy)`; web image 208 MB; `web` → `db:5432` connected at `172.18.0.2:5432`; web 178.2 MiB / db 46.3 MiB | `08-runtime-docker.txt`, `10-network-tests.txt` |
| T3 Persistence after recreate | **Pass** | `up -d --force-recreate web` healthy in 5 s; plant id 2 detail HTTP 200; photo SHA-256 unchanged (`3b47342c…1d2b20`) | `15-failure-recovery.txt` |
| T4 S3 protection | **Pass** | versioning `Enabled`; all 4 Block Public Access flags `true`; SSE-S3 `AES256`; no bucket policy; 3 versions of `plants/1/photo`, 4 of `plants/2/photo`; presigned redirect `X-Amz-Expires=300`; unsigned raw object URL → HTTP **403** | `05-s3-bucket.txt`, `11-s3-presigned-redirect.txt`, screenshots D, D2 |
| T5 Snapshot + restore | **Pass** | `snap-072422ae4a122232f` `completed` (20 GiB, encrypted); restored to a new volume; `PG_VERSION` 16; `plants=6`, `care_logs=13`, `plants_with_photo=6`; `RESTORE VERIFICATION PASSED`; temp volume deleted; live volume untouched | `13-snapshot.txt`, `14-restore-verify.txt` |
| T6 Security paths + IAM | **Pass** | public `:5432` timed out (blocked); port 80 HTTP 200; `port db 5432` → `:0`; `{"5432/tcp":null}`; SG only 80 (`0.0.0.0/0`) and 22 (`156.212.52.62/32`); private route table local-only; `LabInstanceProfile` → `LabRole`, IMDSv2 required | `02-network-vpc.txt`, `06-iam-role.txt`, `10-network-tests.txt` |
| T7 CLI automation | **Pass (execution); teardown pending decision** | `01`–`05` executed against AWS and produced `evidence/aws/01`–`15`; four live-run fixes recorded; `99-teardown.sh` not yet run | all `evidence/aws/` |
| T8 Operational failure | **Pass** | `stop db` → `/health` HTTP 503 immediately with `{"database":"error","status":"unavailable"}`; web log shows 503; `start db` → HTTP 200 `{"database":"ok","status":"ok","storage":"s3"}` | `15-failure-recovery.txt` |

**Submission-pass live check (read-only, 2026-12-18 14:53 UTC):** AWS CLI reported the EC2 instance `running` with both instance and system status `ok`; the HTTP health endpoint returned 200 with database/status `ok` and storage `s3`. Fresh outputs are in `evidence/aws/submission-2026-12-18/A-ec2-instance-and-ebs-cli.txt` and `current-app-health.txt`. No start/stop, redeploy, or AWS resource mutation was performed for this check.

Screenshots A1/A2, redacted E, F, I1–I3 and J1/J2 are now present in `evidence/aws/screenshots/`. E's original unredacted capture was moved to ignored `evidence/private/`; the submission copy masks the full signed query. The J screenshots show the VPC/public subnet/security group but do not visibly show the private subnet; fresh CLI evidence supplies that detail. Existing B/B2/C/D/D2 screenshots show valid app content but omit browser bars. Optional G/H and K/teardown remain pending; no teardown was performed.

---

## 6. Security and IAM

- **Credentials:** the operator uses temporary Learner Lab CLI credentials, kept outside the repository and refreshed when the lab session expires; the EC2 workload uses the pre-provisioned instance profile through IMDSv2 (hop limit 2 so containers can reach IMDS). No permanent access keys or credentials are embedded in source, the image, or the submitted repository.
- **Least privilege:** the workload only needs read/write/list-versions/delete-versions on `plants/*` in its photo bucket (policy in `docs/IAM_MATRIX.md`). Learner Lab normally does not permit creating custom roles, so the broad lab role is used; this gap is documented honestly.
- **Data protection:** S3 bucket private with Block Public Access and SSE-S3; presigned URLs expire after 300 s; unsigned object requests returned HTTP 403 on the real bucket. The EBS data volume is encrypted and is not reachable over the network.
- **Application hardening:** CSRF tokens on all POSTs, magic-byte upload validation, SVG rejection, upload size limit with a 413 handler, strict CSP, frame denial, `nosniff`, no secrets in templates or logs.
- **Network:** only TCP 80 and restricted SSH 22 are reachable from outside; PostgreSQL has no host port and no security-group rule; the private subnet has no Internet route.

---

## 7. Cost Analysis

The detailed estimate is in `docs/COST_ESTIMATE.md`. **All figures are [Estimated]** from public us-east-1 list prices; the actual Learner Lab billing figure was not available/verified. Main cost drivers: `t3.micro` compute (~$0.0104/h), public IPv4 (~$0.005/h), 8 GiB + 20 GiB gp3 volumes (~$2.24/month if kept), one 20 GiB snapshot (~$1.00/month) and negligible S3 storage for course-scale photos. A single 4-hour session with same-day teardown costs roughly **$0.17**; leaving everything running for a month costs roughly **$14.50**. The design avoids NAT Gateway, load balancer and RDS charges, and `99-teardown.sh` removes every billable resource including all S3 versions (teardown still pending the team's decision).

---

## 8. Operations and Recovery

Day-2 operations are documented in `docs/AWS_DEPLOYMENT_RUNBOOK.md`: stopping the instance to save credit, starting it again (the public IP changes and `02-deploy-app.sh` refreshes it), updating the SSH rule when the administrator's IP changes, viewing logs, and running `scripts/ops-check.sh` on the instance. Failure handling was rehearsed locally (Section 5.4) and repeated on EC2 for T8: stopping `db` returned HTTP 503 immediately, the web log showed the 503, and `docker compose start db` restored HTTP 200. Recovery of data relies on EBS snapshots restored to a new volume and verified before use (T5 passed on AWS); recovery of photos relies on S3 versioning (restore as a new current version, demonstrated on the real bucket) and on the bucket's independent lifecycle.

---

## 9. Limitations and Future Work

1. **No authentication or authorisation.** Anyone who can reach the site can view and edit plants. Suitable for a course demonstration of a shared club tool; real use would require accounts, roles and audit logging.
2. **Single instance, single AZ.** No high availability; an instance or AZ failure interrupts service until restart or restore. Production would use an Auto Scaling group across AZs, an Application Load Balancer and RDS in private subnets.
3. **No HTTPS.** Traffic to the EC2 public IP is plain HTTP; presigned S3 URLs use HTTPS. Production would add Route 53, ACM and an ALB or CloudFront.
4. **Public IPv4 changes on stop/start.** Handled by scripts; a production deployment would use DNS.
5. **Broad lab IAM role.** The pre-provisioned `LabRole` is wider than least privilege because Learner Lab restricts custom IAM; the scoped policy is documented as the target.
6. **Single shared photo per plant.** Photos attached to care logs are stored through the same storage layer but are not shown as a per-log gallery; only the plant's current photo and its version history are browsed.
7. **UTC everywhere.** Times are stored and displayed in UTC to avoid ambiguity between caretakers.
8. **`LabRole` is broad and moto is not S3.** Real S3 behaviour was subsequently verified on the AWS bucket (versioning, SSE-S3, presigned URL, 403 unsigned, version restore), but the workload still runs under the pre-provisioned broad lab role.
9. **Image build timings are machine-specific.**
10. **Some screenshot and teardown items remain.** A1/A2, redacted E, F, I1–I3 and J1/J2 are captured. The J screenshots do not visibly show the private subnet, and B/B2/C/D/D2 omit browser address bars; CLI/HTTP text evidence supplies those details. Optional G/H and K/teardown remain pending because resources are being kept running.

---

## 10. Conclusion

PlantRelay delivers both required workflows as a working Flask/PostgreSQL application packaged in a small, non-root, multi-stage container and deployed as two cooperating Compose services. Locally, 84 automated tests, 21 end-to-end smoke checks and 20 Docker verification checks passed, including network isolation, persistence across container recreation, automatic crash recovery and database-outage recovery. The measured image comparison quantified the optimisation (1.76 GB → 325 MB, 188.2 s → 69.3 s). The AWS design separates structured data on a dedicated encrypted EBS volume from versioned photo objects in a private S3 bucket, restricts database access at the Docker, security-group and subnet levels, and automates provisioning, snapshot/restore verification, evidence collection and teardown. On the real AWS Academy Learner Lab deployment (`us-east-1`, 2026-12-18), the application was reachable at `http://32.192.190.210/` with S3 storage, passed 21/21 smoke checks on EC2, demonstrated S3 version history and restore on the real bucket with unsigned access denied (HTTP 403), restored a completed EBS snapshot to a new volume and verified 6 plants and 13 care logs, and recovered from a database outage (HTTP 503 → 200). Teardown and the remaining AWS console screenshots remain pending the team's decision after the demonstration.

---

## References

1. Flask documentation — https://flask.palletsprojects.com/
2. SQLAlchemy 2.0 documentation — https://docs.sqlalchemy.org/en/20/
3. PostgreSQL 16 documentation — https://www.postgresql.org/docs/16/
4. Docker Docs — Multi-stage builds — https://docs.docker.com/build/building/multi-stage/
5. Docker Docs — Dockerfile reference — https://docs.docker.com/reference/dockerfile/
6. Docker Docs — Compose file reference — https://docs.docker.com/reference/compose-file/
7. Docker Docs — Start containers automatically (restart policies) — https://docs.docker.com/engine/containers/start-containers-automatically/
8. Docker Docs — Networking overview — https://docs.docker.com/engine/network/
9. Docker Docs — Bind mounts — https://docs.docker.com/engine/storage/bind-mounts/
10. Amazon S3 User Guide — Versioning — https://docs.aws.amazon.com/AmazonS3/latest/userguide/Versioning.html
11. Amazon S3 User Guide — Presigned URLs — https://docs.aws.amazon.com/AmazonS3/latest/userguide/using-presigned-url.html
12. Amazon S3 User Guide — Block Public Access — https://docs.aws.amazon.com/AmazonS3/latest/userguide/access-control-block-public-access.html
13. Amazon S3 User Guide — Server-side encryption — https://docs.aws.amazon.com/AmazonS3/latest/userguide/serv-side-encryption.html
14. Amazon S3 API — Signature Version 4 query parameters — https://docs.aws.amazon.com/AmazonS3/latest/API/sigv4-query-string-auth.html
15. Amazon EBS User Guide — https://docs.aws.amazon.com/ebs/latest/userguide/what-is-ebs.html
16. Amazon EBS User Guide — Snapshots — https://docs.aws.amazon.com/ebs/latest/userguide/ebs-snapshots.html
17. Amazon VPC User Guide — Internet gateways — https://docs.aws.amazon.com/vpc/latest/userguide/VPC_Internet_Gateway.html
18. Amazon VPC User Guide — Route tables — https://docs.aws.amazon.com/vpc/latest/userguide/VPC_Route_Tables.html
19. Amazon VPC User Guide — Security groups — https://docs.aws.amazon.com/vpc/latest/userguide/vpc-security-groups.html
20. Amazon EC2 User Guide — Instance metadata and user data — https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/ec2-instance-metadata.html
21. Amazon EC2 User Guide — IAM roles for Amazon EC2 — https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/iam-roles-for-amazon-ec2.html
22. boto3 documentation — botocore Config — https://botocore.amazonaws.com/v1/documentation/api/latest/reference/config.html
23. OWASP Cheat Sheet Series — File Upload Cheat Sheet — https://cheatsheetseries.owasp.org/cheatsheets/File_Upload_Cheat_Sheet.html
24. OWASP Cheat Sheet Series — CSRF Prevention Cheat Sheet — https://cheatsheetseries.owasp.org/cheatsheets/Cross-Site_Request_Forgery_Prevention_Cheat_Sheet.html
25. AWS pricing pages — EC2 (https://aws.amazon.com/ec2/pricing/on-demand/), EBS (https://aws.amazon.com/ebs/pricing/), S3 (https://aws.amazon.com/s3/pricing/), VPC (https://aws.amazon.com/vpc/pricing/)

*Source links point to official documentation; web search was unavailable during the final documentation pass, so re-check the URLs before submission.*

---

## Appendix A — Figures and evidence index

| Item | Location |
|---|---|
| AWS architecture diagram | `docs/architecture.svg` (source `docs/architecture.mmd`) |
| Detailed architecture description | `docs/ARCHITECTURE.md` |
| Research decisions | `docs/DECISIONS.md` |
| Test plan and results | `docs/TEST_PLAN.md`, `docs/TEST_RESULTS.md` |
| AWS runbook and evidence checklist | `docs/AWS_DEPLOYMENT_RUNBOOK.md`, `docs/EVIDENCE_CHECKLIST.md` |
| IAM matrix and cost estimate | `docs/IAM_MATRIX.md`, `docs/COST_ESTIMATE.md` |
| Local evidence (real) | `evidence/local/` |
| AWS evidence (real CLI output and captured app screenshots; console screenshots pending) | `evidence/aws/`, `evidence/aws/submission-2026-12-18/` |

## Appendix B — Team contributions and AI assistance

See `docs/CONTRIBUTION_LOG.md` (to be confirmed and signed by each member) and `docs/AI_ASSISTANCE_DECLARATION.md` (to be reviewed and signed by the team).
