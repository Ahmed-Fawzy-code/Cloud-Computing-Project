# PlantRelay — A Shared Plant-Care & Handover Tracker

**CSE363 Cloud Computing — course project (Team of 6)**

PlantRelay is a small web application for groups (student clubs, offices, shared flats) that look after plants together. It keeps a register of plants, a shared care history, and plant photos so that responsibility can be handed over between people without losing track of what was done.

| Workflow | What a user can do |
|---|---|
| **1. Register a plant and record its care** | Add a plant (name, species, location, light needs, watering interval, acquired date, notes, optional photo), record care activities (watering, fertilizing, pruning, repotting, misting, other) with who did it and when, optionally upload a photo. |
| **2. Retrieve and update plant information** | Dashboard sorted by watering urgency (never watered → overdue → due → OK), plant detail page with full care history, edit plant details, replace the photo, edit or delete individual care records, browse the photo version history and restore an earlier photo. |

Structured data (plants, care logs) is stored in **PostgreSQL**; photographs are stored as **objects** (a private, versioned **Amazon S3** bucket in the AWS deployment; a disk/Docker volume backend locally). The application runs as two cooperating **Docker Compose** services (`web` + `db`).

---

## Project status (read this first)

| Area | Status |
|---|---|
| Application MVP (workflows 1 & 2, validation, photo versioning/restore, care history) | **Implemented and verified locally** (84 automated tests, 21-check HTTP smoke test, 20-check Docker verification run). |
| Dockerfile, `.dockerignore`, `compose.yaml`, health checks, restart policies, non-root user, multi-stage build | **Implemented and verified locally** (measured image comparison: 1.76 GB → 325 MB). |
| Local persistence, network isolation, failure/recovery rehearsal | **Verified locally**; real outputs saved in [`evidence/local/`](evidence/local/). |
| AWS deployment scripts and reconnection toolkit (`deploy/aws/`), architecture, IAM matrix, cost estimate and runbooks | **Implemented.** See [`docs/AWS_REDEPLOYMENT_GUIDE.md`](docs/AWS_REDEPLOYMENT_GUIDE.md). Bash syntax checks and read-only AWS inventory/dry-run checks pass; production deploy, backup creation and live restore via the new wrappers were intentionally not run during toolkit development. |
| **Real AWS deployment + automated AWS checks (T1–T8 on Learner Lab)** | **Executed and verified on 2026-12-18** in `us-east-1`; the app health check and S3 photo checks passed. Remaining manual screenshots/evidence items are tracked in [`docs/EVIDENCE_CHECKLIST.md`](docs/EVIDENCE_CHECKLIST.md). |

> The AWS architecture diagram reflects the deployed design. Consult the evidence checklist for the remaining manual captures.

---

## Technology stack

| Layer | Choice | Why (short) |
|---|---|---|
| Web application | Python 3.12, Flask 3.1, Jinja2 server-rendered HTML, plain CSS + small vanilla JS | One language for backend and templates, easy to read, no separate frontend build step or Node.js toolchain |
| Production server | Gunicorn 27 (2 workers × 2 threads, gthread) | Standard WSGI server for Flask; configured in `gunicorn.conf.py` |
| Database | PostgreSQL 16 (`postgres:16-alpine`), SQLAlchemy 2 / Flask-SQLAlchemy, psycopg 3 | Relational data with foreign keys and transactions; Alpine image is small |
| Photos | Pluggable storage layer: `LocalStorage` (disk) or `S3Storage` (boto3; private bucket, versioning, SSE-S3, short-lived presigned URLs) | Same application code locally and on AWS; see `app/storage.py` |
| Forms & security | Flask-WTF CSRF protection, server-side validation, magic-byte image sniffing, CSP and security headers | No login is required by the brief; CSRF, upload validation and headers protect the shared app |
| Containers | Student-authored multi-stage `Dockerfile` (non-root `app` user), `compose.yaml` with `web` + `db`, `compose.aws.yaml` overlay, `compose.test.yaml` | R6 requirements; AWS overlay switches named volumes to EBS bind mounts |
| Tests | pytest 9 + moto (S3 mock) against a real PostgreSQL test database | 84 automated tests, no AWS account needed |
| AWS automation | AWS CLI v2 scripts in `deploy/aws/` | Reproducible provisioning, snapshot/restore verification, evidence collection, teardown |

Detailed engineering decisions, alternatives, sources and evidence labels are in [`docs/DECISIONS.md`](docs/DECISIONS.md).

---

## Repository structure

```text
plantRelay/
├── app/                         Flask application package
│   ├── __init__.py              App factory, security headers, error handlers, template filters
│   ├── config.py                Environment-driven configuration
│   ├── models.py                Plant and CareLog models
│   ├── care.py                  Care types, light needs, watering-due calculation
│   ├── validation.py            Form parsing and validation (plants, care logs)
│   ├── images.py                Image magic-byte sniffing and upload validation
│   ├── storage.py               LocalStorage and S3Storage (versioning, presign, restore)
│   ├── init_db.py               Creates tables at container start (with DB retry loop)
│   ├── routes/                  main (dashboard, /health), plants, care_logs
│   ├── templates/               Jinja2 templates
│   └── static/                  style.css, app.js
├── tests/                       pytest suite (unit + integration + moto S3 tests)
├── scripts/
│   ├── smoke_test.py            End-to-end HTTP smoke test (standard library only)
│   ├── seed_demo.py             Seeds synthetic demo plants through the web forms
│   ├── local_verify.py          Local rehearsal of T2/T3/T6/T8 -> evidence/local/
│   └── ops-check.sh             Read-only operations health snapshot
├── deploy/aws/                  AWS CLI deployment automation (runbook: docs/AWS_DEPLOYMENT_RUNBOOK.md)
│   ├── config.env.example       Configuration template (no secrets)
│   ├── lib.sh                   Shared AWS, discovery, SSH and recovery helpers
│   ├── connect.sh               Read-only AWS CLI / Learner Lab connection check
│   ├── check-resources.sh       Read-only AWS inventory; optional S3 photo checks
│   ├── deploy.sh                Confirmed, guarded provisioning/redeployment wrapper
│   ├── backup.sh                Local PostgreSQL dump + EBS snapshot wrapper
│   ├── restore.sh               Snapshot listing, verification and confirmed live restore
│   ├── reconnect.ps1            Windows PowerShell -> WSL instance recovery helper
│   ├── 01-provision.sh          VPC, subnets, IGW, routes, SG, S3 bucket, EC2, EBS volume
│   ├── 02-deploy-app.sh         Copy app over SSH, preserve remote .env, compose up --build
│   ├── 03-snapshot.sh           EBS snapshot (optionally --quiesce the database)
│   ├── 04-restore-verify.sh     Restore snapshot to a NEW volume and verify the data
│   ├── 05-collect-evidence.sh   Collect non-sensitive AWS + runtime evidence -> evidence/aws/
│   ├── 99-teardown.sh           Separate destructive cleanup (not used by reconnect toolkit)
│   └── instance/                First-boot cloud-init fragment and EBS mount script
├── docker/Dockerfile.baseline   Unoptimised single-stage image used only for the measured comparison
├── docs/                        Architecture, deployment/redeployment guides, tests, cost, IAM, report draft ...
├── evidence/local/              REAL outputs from local verification (see below)
├── Dockerfile                   Multi-stage production image (builder -> test -> runtime)
├── compose.yaml                 Local stack: db + web
├── compose.aws.yaml             AWS overlay: EBS bind mounts
├── compose.test.yaml            Test overlay: runs pytest in the test stage
├── gunicorn.conf.py, wsgi.py    WSGI entry point and Gunicorn configuration
├── requirements.txt / requirements-dev.txt
├── .env.example                 Environment template (no secrets)
├── .dockerignore, .gitignore
└── README.md
```

---

## Quick start (local, Docker Compose)

### Prerequisites

- **Docker Desktop** (Windows/macOS) or **Docker Engine + Compose v2** (Linux), with the daemon running. Check with `docker --version` and `docker compose version`.
- **Python 3.10+** on the host — only for the helper scripts (`smoke_test.py`, `seed_demo.py`, `local_verify.py`). The application itself runs entirely inside Docker.
- Free host port **8000** (change `APP_PORT` in `.env` if needed).
- For the AWS part only: AWS CLI v2, an SSH client, and the Learner Lab key file. See the runbook.

### 1. Create your local `.env`

```powershell
# Windows PowerShell
copy .env.example .env
python -c "import secrets; print(secrets.token_hex(32))"   # paste into APP_SECRET_KEY
python -c "import secrets; print(secrets.token_hex(16))"   # paste into POSTGRES_PASSWORD
```

```bash
# Linux / macOS
cp .env.example .env
python3 -c "import secrets; print(secrets.token_hex(32))"  # paste into APP_SECRET_KEY
python3 -c "import secrets; print(secrets.token_hex(16))"  # paste into POSTGRES_PASSWORD
```

Keep the local defaults `APP_PORT=8000` and `STORAGE_BACKEND=local`. **Never commit `.env`** — it is listed in `.gitignore`; only `.env.example` belongs in the repository.

### 2. Build and start

```bash
docker compose up -d --build
docker compose ps
```

Both services must become `(healthy)`:

```text
NAME               SERVICE   STATUS                    PORTS
plantrelay-db-1    db        Up ... (healthy)          5432/tcp
plantrelay-web-1   web       Up ... (healthy)          0.0.0.0:8000->8000/tcp
```

Open **http://localhost:8000**. The first start takes a little while because the image is built and PostgreSQL initialises the database.

### 3. Optional: load synthetic demo data

```bash
python scripts/seed_demo.py
```

This registers four example plants (Basil, Snake Plant, Golden Pothos, Peace Lily) through the normal web forms, with generated illustration "photos" and varied care states (overdue, healthy, never watered).

### 4. Optional: end-to-end HTTP smoke test

```bash
python scripts/smoke_test.py              # keeps the test plant for inspection
python scripts/smoke_test.py --cleanup    # deletes the test plant afterwards
```

The script uses only the Python standard library. It exercises CSRF-protected forms, multipart upload, photo versioning and restore, care logs and deletion — 21 checks.

---

## Running the tests

```bash
# Full automated suite (unit + PostgreSQL integration + moto S3 tests) in the test stage image
docker compose -f compose.yaml -f compose.test.yaml run --rm --build web
```

Expected result: `84 passed`. The suite uses a separate database `<POSTGRES_DB>_test` inside the running `db` container, so local application data is never modified.

| Test group | File | What it covers |
|---|---|---|
| Watering-due logic | `tests/test_care.py` | never/due/overdue/OK states, sorting, singular/plural labels |
| Image validation | `tests/test_images.py` | PNG/JPEG/WebP magic bytes, extension mismatch, SVG/GIF/empty/oversize rejection |
| Form validation | `tests/test_validation.py` | plant and care-log fields, date/time parsing, limits |
| Plant routes | `tests/test_plants.py` | register, edit, validation errors, photo upload, version history + restore, delete |
| Care-log routes | `tests/test_care_logs.py` | add/edit/delete, history order, status updates |
| Health endpoint | `tests/test_health.py` | 200 when the database is reachable, 503 when it is not |
| Security | `tests/test_security.py` | CSP/security headers, CSRF rejection and acceptance, 404 page |
| S3 storage backend | `tests/test_storage_s3.py` | moto-simulated S3: versioning, SSE-S3, presigned URL format (SigV4), restore, delete all versions |

More detail: [`docs/TEST_PLAN.md`](docs/TEST_PLAN.md) and [`docs/TEST_RESULTS.md`](docs/TEST_RESULTS.md).

### Local Docker verification 

With the local stack running:

```bash
python scripts/local_verify.py
```

It intentionally recreates containers and briefly stops the database. Real outputs are written to `evidence/local/01-container-status.txt` … `05-logs.txt`. **Never run this script on the EC2 instance.**

### Operations snapshot

```bash
bash scripts/ops-check.sh
```

On Windows without Git Bash, run it inside a container that has the Docker socket mounted:

```powershell
docker run --rm -e OPS_CHECK_HOST=host.docker.internal -v /var/run/docker.sock:/var/run/docker.sock -v "${PWD}:/app" -w /app docker:cli sh -c "apk add --no-cache bash curl >/dev/null 2>&1; bash scripts/ops-check.sh"
```

---

## Configuration reference

All settings are environment variables (see `.env.example`). Compose passes the relevant ones to the containers.

| Variable | Default | Used by | Purpose |
|---|---|---|---|
| `APP_ENV` | `production` | app | Environment label |
| `APP_SECRET_KEY` | — (required) | app | Signs session cookies / CSRF tokens; generate a long random value |
| `APP_PORT` | `8000` | compose | Host port mapped to container port 8000 (set `80` on EC2) |
| `POSTGRES_DB` / `POSTGRES_USER` | `plantrelay` | db, web | Database name and role |
| `POSTGRES_PASSWORD` | — (required) | db, web | Database password (letters/digits recommended; generated on EC2) |
| `STORAGE_BACKEND` | `local` | app | `local` (disk) or `s3` (Amazon S3) |
| `UPLOAD_DIR` | `/app/uploads` | app | Photo directory when `STORAGE_BACKEND=local` |
| `S3_BUCKET` | empty | app | Bucket name for photos (required when `STORAGE_BACKEND=s3`) |
| `S3_PREFIX` | `plants` | app | Key prefix inside the bucket (`plants/<plant id>/photo`) |
| `AWS_REGION` | `us-east-1` | app, compose | Region for the S3 client (also read by the AWS SDK credential chain) |
| `S3_PRESIGN_EXPIRY` | `300` | app | Lifetime of presigned photo URLs in seconds (short-lived on purpose) |
| `MAX_UPLOAD_MB` | `5` | app | Maximum photo upload size |
| `GUNICORN_WORKERS` / `GUNICORN_THREADS` | `2` / `2` | web | Gunicorn worker and thread counts |
| `EBS_DATA_DIR` | `/mnt/plantrelay-data` | `compose.aws.yaml` | EBS mount point used for the bind mounts on EC2 |

The database connection is assembled from `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER`, `DB_PASSWORD` (or a full `DATABASE_URL`); `compose.yaml` sets these for the `web` service. The database container has **no `ports:` section** and is only reachable on the private Compose network.

---

## AWS deployment (Learner Lab)

> **Status: deployed and verified.**  Console screenshots are in `evidence/aws/screenshots/`; fresh CLI evidence is in `evidence`. The redeployment wrappers' production mutation paths have not been re-run, and teardown remains intentionally pending.

| Step | Command | Result |
|---|---|---|
| 0 | Prepare `deploy/aws/config.env` (copy `config.env.example`) | Region, `SSH_CIDR`, key path, sizing |
| 1 | `./01-provision.sh` | VPC (public + private subnet, IGW, route tables), security group, S3 bucket (versioning + Block Public Access + SSE), EC2 (AL2023, `t3.micro`, `LabInstanceProfile`), 20 GiB EBS data volume in the same AZ |
| 2 | `./02-deploy-app.sh` | Waits for cloud-init, copies the app, generates `.env` with random secrets on the instance, runs `docker compose -f compose.yaml -f compose.aws.yaml up -d --build`, checks `/health` |
| 3 | `python scripts/smoke_test.py --base-url http://<PUBLIC_IP>` | Real end-to-end workflow on EC2 |
| 4 | `./03-snapshot.sh` | EBS snapshot, recorded in `deploy/aws/.snapshots.log` |
| 5 | `./04-restore-verify.sh` | Restores the snapshot to a **new** volume and verifies the database rows |
| 6 | `./05-collect-evidence.sh --plant-id <id>` | Non-sensitive AWS/runtime evidence in `evidence/aws/` |
| 7 | `./99-teardown.sh` | Deletes every created resource (asks for confirmation) |

Full instructions, prerequisites (AWS CLI v2, temporary Learner Lab credentials, `labsuser.pem`, `config.env`), expected outputs, screenshot moments and troubleshooting: **[`docs/AWS_DEPLOYMENT_RUNBOOK.md`](docs/AWS_DEPLOYMENT_RUNBOOK.md)**.

Architecture (deployed): [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) · diagram [`docs/architecture.svg`](docs/architecture.svg).

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `Set POSTGRES_PASSWORD in .env` / `Set APP_SECRET_KEY in .env` when running Compose | `.env` missing or incomplete | Copy `.env.example` to `.env` and fill both values |
| `web` container restarts, logs show `[init_db] ... connection refused` | `db` not ready yet | `compose.yaml` waits for `db` healthy and `init_db` retries 30 × 2 s; check `docker compose logs db` and `docker compose ps` |
| Port 8000 already in use | Another process uses the port | Change `APP_PORT=8001` in `.env`, then `docker compose up -d` and open http://localhost:8001 |
| “That photo is too large. The maximum size is 5 MB.” | Upload exceeded `MAX_UPLOAD_MB` | Use a smaller image or raise `MAX_UPLOAD_MB` (and rebuild/restart) |
| “The file extension does not match the actual image format.” | Renamed file (e.g. PNG called `.jpg`) | Use a real JPG, PNG or WebP file with the matching extension; SVG is rejected on purpose |
| `Form could not be verified` (HTTP 400) | CSRF token missing/expired (e.g. session cookie cleared) | Reload the page and submit the form again |
| `/health` returns HTTP 503 `{"database":"error"}` | Database container stopped/unreachable | `docker compose ps`, `docker compose start db`, check `docker compose logs db`; the app reconnects automatically (`pool_pre_ping`) |
| `docker compose build` fails downloading packages | No internet access or transient network error | Check connectivity and rerun; the builder stage caches completed layers |
| AWS: `Unable to locate credentials` | Learner Lab CLI credentials not exported in this terminal | Click **AWS Details → AWS CLI** in the lab and paste the three `export`/`$env:` lines (they expire when the lab session ends) |
| AWS: `InvalidKeyPair.NotFound` | Key pair name differs from `KEY_NAME` | In Learner Lab the key pair is `vockey`; check EC2 → Key Pairs |
| AWS: SSH times out | `SSH_CIDR` no longer matches your public IP | Replace the port-22 ingress rule with your new IP (runbook :“Your IP address changed”) and update `SSH_CIDR` in `config.env` |
| AWS: application unreachable after stopping/starting the instance | The public IPv4 address changed | Run `./02-deploy-app.sh` again (it refreshes `PUBLIC_IP` in `.state.env`) |
| AWS: `02-deploy-app.sh` says bootstrap incomplete | cloud-init still installing Docker, or it failed | `ssh -i <key> ec2-user@<ip> "sudo tail -n 50 /var/log/plantrelay-bootstrap.log"` |
| AWS: photos fail with `StorageError` / health shows `local` instead of `s3` | Instance profile lacks S3 permissions or bucket/region mismatch | Check `06-iam-role.txt` evidence, `aws s3api get-bucket-versioning --bucket <bucket>`, and `.env` on the instance (`sudo cat /opt/plantrelay/.env` — do not share it) |
| AWS: `create-volume` fails with KMS `AccessDenied` | Encryption with the default KMS key is restricted | Set `EBS_ENCRYPTED=false` in `config.env`  and re-run from a clean state |

---

## Teardown

**Local** (keeps named volumes and data):

```bash
docker compose down
```

**Local, destructive** — also deletes the `pgdata` and `uploads` volumes:

```bash
docker compose down -v
```

**AWS** — deletes the instance, EBS volumes, snapshots, S3 bucket (all versions), security group, route tables, subnets, Internet Gateway and VPC:

```bash
cd deploy/aws
./99-teardown.sh          # shows the inventory and asks you to type "delete-plantrelay"
```

The script prints a manual console checklist at the end. Always confirm in the EC2 and S3 consoles that nothing remains, and click **End Lab** when the lab session is finished.

---

## Evidence and documentation

| Document | Contents |
|---|---|
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Components, data flows, network design, storage model, target vs verified status |
| [`docs/AWS_DEPLOYMENT_RUNBOOK.md`](docs/AWS_DEPLOYMENT_RUNBOOK.md) | Step-by-step EC2/EBS/S3 deployment, verification and troubleshooting |
| [`docs/TEST_RESULTS.md`](docs/TEST_RESULTS.md) | Actual local results (with evidence file references); AWS tests marked pending |
| [`docs/DECISIONS.md`](docs/DECISIONS.md) | Research decisions with alternatives, criteria, sources, evidence labels, measurements |
| [`docs/COST_ESTIMATE.md`](docs/COST_ESTIMATE.md) | EC2/EBS/S3/snapshot/network estimates, assumptions, hidden charges, cleanup checklist |
| [`docs/IAM_MATRIX.md`](docs/IAM_MATRIX.md) | Permission matrix for team, EC2 workload and S3; allowed/denied demonstration plan |
| [`docs/REPORT_DRAFT.md`](docs/REPORT_DRAFT.md) | Technical report draft (~5–10 pages) with clearly marked fields to complete after deployment |
| `evidence/local/` | Real local evidence: container status, network isolation, persistence, failure/recovery, logs, pytest, smoke test, ops check, image comparison |
| `evidence/aws/` | Populated by `05-collect-evidence.sh` and the runbook after the real deployment (currently contains only a placeholder README and an empty `screenshots/` folder) |

---

## Team

| Member | Role  |
|---|---|
| Ahmed Mohamed Fawzy | Solution Architect & Research Lead |
| Belal Ashraf Mostafa Zaki | AWS Compute & Networking Lead |
| Mahmoud Esmail Elsaid | IAM & Storage Lead |
| Ahmed Tharwat Abdelhamed | Docker & Deployment Lead |
| Abdelrahman Sameh Atta | AWS CLI, Automation & Cost Lead |
| Ahmed Mahmoud | Testing & Documentation Lead |

See [`docs/CONTRIBUTION_LOG.md`](docs/CONTRIBUTION_LOG.md).

---

## Notes and limitations

- **Single-instance design.** The EC2 instance is a single point of failure; EBS snapshots protect the data, not uptime. This is a deliberate cost/complexity trade-off for Learner Lab.
- **moto is not S3.** The S3 backend is tested locally against moto (including versioning, SSE-S3, presigned URL format and restore). Real S3 behaviour is verified only after the AWS deployment step (`docs/TEST_PLAN.md`, T4).
- **Docker Desktop on Windows** was used for the local measurements; timings will differ on other machines.
