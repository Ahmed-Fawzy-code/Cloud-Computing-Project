# Research Decisions

This document records the genuine engineering decisions made while building PlantRelay. For each decision it lists the alternatives considered, the criteria used, the choice, the reasoning, the evidence available, and its status.

**Evidence labels used throughout** (as required by the brief):

| Label | Meaning |
|---|---|
| **[Measured]** | A number produced by an experiment actually run on this machine or in the local Docker stack, with output saved in `evidence/`. |
| **[Estimated]** | A calculated or projected number that has not been measured (for example AWS cost projections). |
| **[Opinion]** | A judgement based on experience or reasoning, not a measurement. |

**Status of AWS-related decisions:** the initial AWS deployment and tests were executed in the real Learner Lab environment on 2026-12-18. D1, D3 and D4 have corresponding real S3/EBS/network evidence. The separate redeployment toolkit's mutating paths were intentionally not run during the later audit. Individual evidence rows distinguish measured results from estimates and opinions.

**Sources note:** the links in the tables point to the official documentation of the products involved (AWS, Docker, PostgreSQL). The workspace's web search was unavailable while this document was finalised, so please open the links once before submission to confirm they still resolve; the technical claims below are either standard, long-standing documented behaviour or measured locally.

---

## D1. Where to store plant photos: private versioned S3 + short-lived presigned URLs

**Problem.** Photographs are binary files that grow without bound, are replaced when a caretaker uploads a better picture, and must remain accessible after a handover. The course brief requires object storage, versioning, controlled access and demonstration of retrieving a previous version (R5, T4).

**Alternatives**

| Option | How it would work | Main drawback |
|---|---|---|
| A. Store photos as `BYTEA` in PostgreSQL | One database, one backup mechanism | Database size and backup/restore time grow with photos; every image download passes through the database and the app; no object versioning concept |
| B. Store photos on the EC2/EBS disk only | Reuse `LocalStorage` unchanged | Photos are tied to one filesystem; no version history; serving large files consumes app bandwidth; no separation between structured data and objects |
| C. S3 bucket with public-read objects | Simplest possible read path | Anyone with a URL can read every photo forever; fails the "controlled access" requirement |
| **D. Private S3 bucket, versioning on, SSE-S3, app-generated short-lived presigned URLs** | App writes `plants/<id>/photo`; reads redirect (302) to a presigned GET URL valid for 300 s; old versions listed and restored via server-side copy | Slightly more code (storage abstraction, redirect route, version listing); requires IAM permissions for the workload |

**Criteria.** Data durability and independence from a single instance; versioning/restore; least-privilege access; no photo bytes through the app on every view; same application code for local development; feasibility inside Learner Lab (no public bucket, no permanent keys).

**Decision.** Option **D**. Implemented in `app/storage.py`:
- `S3Storage.save_photo()` uploads to the stable key `plants/<id>/photo` with `ServerSideEncryption="AES256"`. Because the key is stable and bucket versioning is enabled, each replacement automatically creates a new S3 object version while older versions remain.
- `S3Storage.get_photo_url()` returns `generate_presigned_url("get_object", ExpiresIn=S3_PRESIGN_EXPIRY)` (default **300 s**). The route `GET /plants/<id>/photo` responds with `302` to that URL and `Cache-Control: no-store`.
- `S3Storage.list_photo_versions()` lists versions of the plant key; `restore_photo_version()` performs a `CopyObject` with `CopySource={"Bucket":..., "Key":..., "VersionId": old_version}` and `MetadataDirective="COPY"`, creating a **new** current version from the old bytes rather than deleting anything.
- `S3Storage.delete_photo()` deletes every version and delete marker of the key when a plant is deleted.
- `LocalStorage` implements the same interface with timestamped files, so local development and tests do not need AWS.
- The bucket is created with Block Public Access (all four flags), versioning enabled and default SSE-S3; there is **no** bucket policy granting public reads (`deploy/aws/01-provision.sh`).

**Why presigned URLs instead of proxying the bytes through Flask?** A presigned URL delegates the download to S3 while still requiring a valid, expiring signature derived from the instance role's temporary credentials. The application does not have to stream large objects, and an unsigned request to the object URL is rejected. A short expiry limits the damage if a URL is copied out of the address bar or browser history. [Opinion, supported by official documentation]

**Why a 300-second expiry?** Long enough for a caretaker to view the page and open a photo; short enough that a leaked link is useless within minutes. The page reloads through the app to obtain a fresh URL. It is configurable with `S3_PRESIGN_EXPIRY`. [Opinion]

**Why server-side copy to restore?** It keeps the complete version history intact (the restore itself is a new version, so it can be undone) and avoids downloading and re-uploading the object. [Opinion]

**Evidence**

| Item | Label | Where |
|---|---|---|
| Local backend stores timestamped versions, restore copies old bytes to a new current version, delete removes all versions | **[Measured]** | `tests/test_plants.py`, `scripts/smoke_test.py` (21/21 checks), `evidence/local/07-smoke-test.txt` |
| S3 backend against moto: versioning, SSE-S3 header, presigned URL uses SigV4 and contains `X-Amz-Expires`, restore copies the requested `VersionId`, delete removes all versions | **[Measured]** | `tests/test_storage_s3.py` (part of the 84 passing tests, `evidence/local/06-pytest.txt`) |
| Real S3 bucket: versioning `Enabled`, all Block Public Access flags true, SSE-S3, anonymous object request 403, presigned redirect and object delivery verified | **[Measured on AWS]** | `evidence/aws/05-s3-bucket.txt`, `11-s3-presigned-redirect.txt`, `submission-2026-12-18/I-s3-bucket-configuration-cli.txt`, `E-photo-redirect-redacted.txt`, screenshot D2 and redacted E |
| S3 storage cost for a few hundred photos | **[Estimated]** | `docs/COST_ESTIMATE.md` |

**Limitation / honest note.** moto is a high-fidelity mock, not S3. It validates request shape and logic, not AWS permissions or network behaviour. Real S3 settings, the app-role list path, photo redirect/delivery and anonymous 403 were also verified in the deployed bucket (T4). [Measured on AWS]

**Sources (official)**
- Amazon S3 User Guide — Using versioning in S3 buckets: https://docs.aws.amazon.com/AmazonS3/latest/userguide/Versioning.html
- Amazon S3 User Guide — Sharing objects with presigned URLs: https://docs.aws.amazon.com/AmazonS3/latest/userguide/using-presigned-url.html
- Amazon S3 User Guide — Blocking public access to your Amazon S3 storage: https://docs.aws.amazon.com/AmazonS3/latest/userguide/access-control-block-public-access.html
- Amazon S3 User Guide — Protecting data with server-side encryption: https://docs.aws.amazon.com/AmazonS3/latest/userguide/serv-side-encryption.html
- Amazon S3 API — Signature Version 4 authentication: https://docs.aws.amazon.com/AmazonS3/latest/API/sig-v4-authenticating-requests.html

---

## D2. Container image design: multi-stage `python:3.12-slim` with a non-root runtime

**Problem.** The brief requires a student-authored Dockerfile, `.dockerignore`, at least two cooperating services and **two** image/runtime improvements, with at least **one measured comparison** against a baseline (R6). The application must also include a test runner stage without shipping dev dependencies in production.

**Alternatives**

| Option | Description | Assessment |
|---|---|---|
| **Baseline** (provided in `docker/Dockerfile.baseline`) | `FROM python:3.12` (full Debian image), single stage, installs everything as root, copies everything including tests and dev requirements, runs Gunicorn directly | Works, but very large and runs as root |
| Single-stage `python:3.12-slim` as root | Smaller base but still one stage, root user, dev tools in final image | Partial improvement |
| Alpine Python + musl wheels | Very small base | `psycopg[binary]`, `cryptography`-style dependencies and build tooling on musl can be painful or slow to build; our database is already Alpine via the official `postgres:16-alpine` image, and the team's priority was a reliable, readable build. [Opinion] |
| Distroless | Smallest attack surface | Harder to debug (no shell), more friction for a student team; not justified for the project |
| **Chosen: 3-stage build** — `builder` (venv in `/opt/venv`), `test` (adds dev requirements for CI/tests), `runtime` (`python:3.12-slim`, copies only `/opt/venv` and app code, creates non-root user `app` uid 1001, `HEALTHCHECK`, `init: true` in Compose) | Clear separation; final image has no compilers, no test files, no dev packages; non-root | More Dockerfile lines; requires a `.dockerignore` that keeps `tests/` and `requirements-dev.txt` so the `test` stage still works |

**Criteria.** Final image size (transfer, pull time, attack surface); clean build time; least privilege (non-root); reproducible separation of dev and runtime dependencies; readability for a beginner team.

**Decision.** The 3-stage build in `Dockerfile`, with the unoptimised baseline kept in `docker/Dockerfile.baseline` **only** for the measurement. Two improvements are combined and reported separately:

1. **Smaller base image + multi-stage dependency isolation** (`python:3.12` full → `python:3.12-slim`, virtualenv copied from the builder stage, only runtime requirements in the final stage, `.dockerignore` excludes `.venv`, `.git`, evidence, docs, caches).
2. **Non-root runtime user** (`app`, uid 1001) plus a container `HEALTHCHECK` and Gunicorn process management. Non-root is a security improvement rather than a size improvement; it is deliberately listed separately so the size figure is not overstated.

**Measured comparison [Measured].** Same machine, same day, both built with `--no-cache`; full logs in `evidence/local/image-build-baseline.log` and `image-build-optimized.log`, summary in `evidence/local/image-comparison.txt`.

| Metric | Baseline (`docker/Dockerfile.baseline`) | Optimized (`Dockerfile`) | Change |
|---|---|---|---|
| Base image | `python:3.12` (full Debian) | `python:3.12-slim` | — |
| Stages | 1 | 3 (builder → test → runtime) | — |
| User | root | `app` (uid 1001) | Non-root |
| Image size | **1.76 GB** (1,682.4 MB) | **325 MB** (310.1 MB) | **−81.5 %** (≈5.4× smaller) |
| Clean build time (`--no-cache`) | **188.2 s** | **69.3 s** | **−63.2 %** |
| Filesystem layers | 11 | 8 | −3 |
| Test image (`compose.test.yaml`, target `test`) | — | 442 MB (421.3 MB) | Kept out of runtime image |

*Conditions:* Docker Engine 29.9.3, linux/amd64, Windows host, 2026-12-17 local time. Build times depend on network speed and CPU and will differ on other machines; image sizes are deterministic for the same base tags at the time of measurement. Base image tags such as `python:3.12-slim` move over time, so a later rebuild may produce slightly different sizes. [Opinion on variability]

**Interpretation.** The size reduction is mostly the full `python:3.12` base (~1 GB) versus `-slim` (~130 MB) plus excluding build tooling and dev packages from the final stage. The build time reduction follows from pulling a much smaller base and installing fewer packages. The test stage adds ~117 MB to the separate test image, which is never deployed to EC2.

**Trade-off accepted.** `-slim` uses glibc, so `psycopg[binary]` wheels install without compiling; this was chosen over Alpine for the web image for reliability. [Opinion]

**Sources (official)**
- Docker Docs — Multi-stage builds: https://docs.docker.com/build/building/multi-stage/
- Docker Docs — Dockerfile reference (including `HEALTHCHECK`, `USER`, `COPY --from`): https://docs.docker.com/reference/dockerfile/
- Docker Docs — Building best practices: https://docs.docker.com/build/building/best-practices/
- Docker Hub — `python` official image (image variants: `slim`, `alpine`): https://hub.docker.com/_/python
- Docker Docs — `.dockerignore` files: https://docs.docker.com/build/concepts/context/#dockerignore-files

---

## D3. Persistence on AWS: a dedicated EBS data volume bind-mounted into the containers

**Problem.** R4 requires a separate, persistent cloud storage service used by the running application, with data surviving container recreation, restart and — for the database — instance replacement. Learner Lab has constraints: no NAT Gateway, sessions last 4 hours, and EBS volumes must be in the same Availability Zone as the instance.

**Alternatives**

| Option | Description | Assessment |
|---|---|---|
| A. Docker named volume on the instance's root disk | Zero extra setup (what the local stack does) | Data shares the root volume's lifecycle; if the instance is terminated, the root volume is gone unless "Delete on termination" is disabled; cannot snapshot the data independently of the OS; weak demonstration of R4 |
| B. Amazon RDS for PostgreSQL in the private subnet | Managed database, automated backups | Needs a DB subnet group spanning two AZs or one; free-tier/trial credits in Learner Lab are limited and RDS is relatively expensive; the private subnet has no Internet route so the instance would need RDS connectivity through VPC routing (possible within the VPC) but the team would lose direct control over the `postgres:16` container that is part of the R6 Compose requirement; more moving parts than a 6-person course project needs |
| C. Amazon EFS mounted on EC2 | Shared POSIX filesystem across AZs | More expensive per GB than EBS for small data; PostgreSQL on NFS requires care; overkill for a single instance |
| **D. Separate encrypted 20 GiB gp3 EBS data volume, same AZ, ext4, mounted at `/mnt/plantrelay-data` by UUID, bind-mounted into `db` and `web` via `compose.aws.yaml`** | Independent lifecycle and snapshot; survives instance termination; keeps the two-service Compose design; cheap | Single-AZ and single-instance attached; manual mount script (provided) |

**Criteria.** Independent backup/restore with a visible snapshot workflow (T5); data must survive container recreation and stop/start; must survive instance replacement; must work with `docker compose`; cost; Learner Lab restrictions (no NAT, same-AZ volumes, no permanent credentials).

**Decision.** Option **D**.
- `deploy/aws/01-provision.sh` creates a separate `gp3` volume in the **instance's AZ**, tags it `Project=plantrelay`, `Name=plantrelay-data`, and attaches it as `/dev/sdf`.
- Cloud-init runs `/usr/local/sbin/plantrelay-ebs-mount` (`deploy/aws/instance/ebs-mount.sh`): waits for the device (handling Nitro `/dev/nvmeXn1` naming), formats ext4 **only if no filesystem exists** (label `plantrelay-data`), mounts by UUID, adds an `/etc/fstab` entry using `nofail`, creates `postgres/` (owner uid 70, the `postgres` user in `postgres:16-alpine`) and `uploads/` (owner uid 1001, `app`).
- `compose.aws.yaml` is an **overlay** on `compose.yaml`: it replaces the named volumes `pgdata` and `uploads` with bind mounts from `${EBS_DATA_DIR:-/mnt/plantrelay-data}/postgres` and `.../uploads`, and keeps everything else identical. That is why the same application, image and tests work locally and on EC2.
- `03-snapshot.sh` snapshots the data volume (optionally `--quiesce` to stop the `db` container briefly for filesystem consistency). `04-restore-verify.sh` restores the snapshot to a **new** volume in the same AZ, attaches it as a temporary third device, mounts it read-only for inspection, starts a throwaway `postgres:16-alpine` container on the restored files, prints row counts, then detaches and deletes the temporary volume unless `--keep-volume` is given. The live volume is never modified.
- The root volume (8 GiB) only holds the OS and Docker images; the data volume is separate.

**Why bind mount rather than a Docker volume driver plugin?** Bind mounts make the EBS mount point explicit and inspectable (`findmnt`, `lsblk`, `docker inspect` shows the host path), work with the standard Docker Engine without third-party plugins, and are easy to explain in a report. [Opinion]

**Why is the database still a container rather than RDS?** R6 requires at least two cooperating Docker services; keeping PostgreSQL in Compose preserves that architecture, keeps the local and AWS environments identical, and avoids RDS cost/quotas in Learner Lab. The trade-off is that the team is responsible for backups (snapshots) and patching the container image. [Opinion]

**Evidence**

| Item | Label | Where |
|---|---|---|
| Local rehearsal: plant record and photo bytes survive `web` container recreation and `docker compose down` + `up -d` with named volumes | **[Measured]** | `evidence/local/03-persistence.txt` |
| Snapshot → restore to a new volume → row counts → cleanup | **[Measured on AWS]** | `evidence/aws/13-snapshot.txt`, `14-restore-verify.txt`; snapshot `completed`, restore check passed and temporary test volume was cleaned up; live volume was not swapped |
| EBS mount, fstab and container mount source on EC2 | **[Measured on AWS]** | `evidence/aws/09-ebs-mount.txt`, `04-ebs-volumes.txt`, fresh `submission-2026-12-18/A-ec2-instance-and-ebs-cli.txt` |
| EBS volume + snapshot cost | **[Estimated]** | `docs/COST_ESTIMATE.md` |

**Sources (official)**
- Amazon EBS User Guide — What is Amazon Elastic Block Store?: https://docs.aws.amazon.com/ebs/latest/userguide/what-is-ebs.html
- Amazon EBS User Guide — Amazon EBS snapshots: https://docs.aws.amazon.com/ebs/latest/userguide/ebs-snapshots.html
- Amazon EBS User Guide — Create an Amazon EBS volume / Attach a volume to an instance: https://docs.aws.amazon.com/ebs/latest/userguide/ebs-creating-volume.html and https://docs.aws.amazon.com/ebs/latest/userguide/ebs-attaching-volume.html
- Docker Docs — Bind mounts: https://docs.docker.com/engine/storage/bind-mounts/
- PostgreSQL Docker Official Image (PGDATA, postgres user uid 70 in Alpine): https://hub.docker.com/_/postgres

---

## D4. Network isolation: no published database port, no database security-group rule, a private subnet with no Internet route

**Problem.** R2 requires a public and a private subnet, controlled access, and isolation of the database; the database must not be reachable from the Internet. Learner Lab forbids NAT Gateways (cost/limits) and the private subnet must therefore have no route to the Internet Gateway.

**Alternatives**

| Option | Assessment |
|---|---|
| Publish `5432:5432` on the host and restrict it with a security group | Works, but relies on two controls being correct; any host firewall misconfiguration or `0.0.0.0/0` SG edit exposes the DB; fails the "private network only" principle |
| Host networking for the containers | Loses Compose DNS isolation; database listens on the host; rejected |
| Put the EC2 instance in the private subnet and use a NAT Gateway | NAT Gateway is not available/affordable in Learner Lab and the brief forbids relying on it; also the app would not be reachable from the Internet without a load balancer |
| Put the database on RDS in the private subnet | More managed, but see D3 (cost, Compose requirement) |
| **Chosen: EC2 + Compose stack in the public subnet; `db` has no `ports:` mapping and is attached only to the private Compose bridge `plantrelay-internal`; security group allows only TCP 80 from `0.0.0.0/0` and TCP 22 from `SSH_CIDR`; private subnet exists with a route table containing only the VPC-local route** | Defence in depth: the database is unreachable from outside the EC2 host at the Docker level, at the security-group level, and it is not on a publicly routable interface. The private subnet demonstrates the isolation requirement and is ready for a future internal resource |

**Decision.** As in the last row. The security group has no rule for 5432. The `db` service in `compose.yaml` has no `ports:` key. `web` reaches PostgreSQL at `db:5432` over the Compose network only. The private subnet is not used by the MVP (there is no NAT Gateway and no route to the IGW), and the documentation says so explicitly rather than pretending something runs there.

**Consequence of the private subnet having no Internet route.** Any future resource placed there could reach other VPC addresses (for example the EC2 instance's private IP) but not the Internet. That is exactly what "private subnet" should mean here. The EC2 instance is in the public subnet because it must be reachable from the caretakers' browsers and must pull Docker images and install packages during bootstrap. [Opinion]

**Evidence**

| Item | Label | Where |
|---|---|---|
| Local stack: `docker compose port db 5432` prints `:0` (unpublished); `docker inspect` shows `{"5432/tcp":null}`; host connections to `127.0.0.1:5432` and `localhost:5432` time out; `web` connects to `db:5432` at `172.18.0.2:5432` | **[Measured]** | `evidence/local/02-network-isolation.txt` |
| AWS: VPC/subnets/routes/SG, HTTP allowed, public 5432 timeout, web → db success, no DB host port, private route local-only | **[Measured on AWS]** | `evidence/aws/02-network-vpc.txt`, `10-network-tests.txt`, fresh `submission-2026-12-18/J-vpc-subnets-security-group-cli.txt` |

**Sources (official)**
- Amazon VPC User Guide — Internet gateways: https://docs.aws.amazon.com/vpc/latest/userguide/VPC_Internet_Gateway.html
- Amazon VPC User Guide — Route tables: https://docs.aws.amazon.com/vpc/latest/userguide/VPC_Route_Tables.html
- Amazon VPC User Guide — Control traffic to resources using security groups: https://docs.aws.amazon.com/vpc/latest/userguide/vpc-security-groups.html
- Amazon VPC User Guide — Subnets: https://docs.aws.amazon.com/vpc/latest/userguide/configure-subnets.html
- Docker Docs — Networking overview (user-defined bridge networks, embedded DNS): https://docs.docker.com/engine/network/
- Docker Docs — Port publishing and mapping: https://docs.docker.com/engine/network/port-publishing/

---

## D5. Health checks, startup ordering and restart policy

**Problem.** The two containers depend on each other. The web app must not start serving before PostgreSQL is ready; a crashed application process should come back without manual intervention; a database outage should be visible and should recover automatically when the database returns; the brief requires health checks and a restart policy (R6, R8).

**Alternatives**

| Option | Assessment |
|---|---|
| `depends_on: [db]` only (start order, not readiness) | Web may start before PostgreSQL is accepting connections; relies on app retries |
| `depends_on` with `condition: service_healthy` + a real healthcheck | Deterministic startup ordering; Compose waits for PostgreSQL's `pg_isready` |
| No app-level `/health` | Container health check would only check the port is open; a broken DB connection would go unnoticed |
| Restart policy `always` | Also restarts containers that were explicitly stopped (for example `docker compose stop db` would fight the operator) |
| **Chosen: `restart: unless-stopped`; `db` healthcheck `pg_isready`; `web` healthcheck `GET /health` (Python `urllib`, no extra tools in image); `web` `depends_on: db: service_healthy`; `/health` executes `SELECT 1` and returns 200 or 503; SQLAlchemy `pool_pre_ping=True`; `init_db` retries the connection; Compose `init: true`** | Startup is ordered, runtime failures are visible, recovery is automatic after a crash or a DB restart, and explicit operator stops are respected |

**Decision.** As in the last row. Two details worth recording:

- **`docker compose kill web` is not a crash.** During the rehearsal, killing the container with Compose marked it as manually stopped, so `restart: unless-stopped` correctly did **not** restart it. To test the restart policy honestly, the Gunicorn master process was killed from *inside* the container (`os.kill(pid, SIGKILL)`); Docker observed the main process exit and restarted the container. This is a genuine finding and is documented so the team does not misinterpret the policy.
- **`depends_on` is not a substitute for application retries.** `app/init_db.py` still retries connecting to the database for up to ~60 s, which covers slow first-time PostgreSQL initialisation and restarts.

**Evidence [Measured]**

| Check | Result | Where |
|---|---|---|
| Crash Gunicorn master inside `web` → container restarted, `RestartCount` 0 → 1, `/health` 200 again | recovery in **6.4 s** | `evidence/local/04-failure-recovery.txt` |
| `docker compose stop db` → `/health` returned **503** `{"database":"error","status":"unavailable"}`; `docker compose start db` → 200 | detected in 4.0 s, recovered **1.2 s** after restart (connection re-established with `pool_pre_ping`) | `evidence/local/04-failure-recovery.txt` |
| `web` forced recreation → healthy | 6.2 s | `evidence/local/03-persistence.txt` |
| `docker compose down` + `up -d` → healthy | 5.3 s | `evidence/local/03-persistence.txt` |
| Both containers show `(healthy)` in `docker compose ps` | Pass | `evidence/local/01-container-status.txt`, `08-ops-check.txt` |

**Sources (official)**
- Docker Docs — Compose file reference, `healthcheck` and `depends_on`: https://docs.docker.com/reference/compose-file/services/
- Docker Docs — Restart policies in Compose (`restart: unless-stopped`): https://docs.docker.com/reference/compose-file/services/#restart
- Docker Docs — Start containers automatically (restart policies): https://docs.docker.com/engine/containers/start-containers-automatically/
- Docker Docs — Compose `init` and `docker compose up --wait`: https://docs.docker.com/reference/cli/docker/compose/up/
- SQLAlchemy 2.0 Documentation — Connection pooling (`pool_pre_ping`): https://docs.sqlalchemy.org/en/20/core/pooling.html

---

## D6. Sign presigned URLs explicitly with AWS Signature Version 4

**Problem.** During development, presigned URLs generated by the default boto3 configuration for the `us-east-1` region used the legacy **Signature Version 2** query format (`AWSAccessKeyId=...&Signature=...&Expires=...`). SigV2 is legacy, is not supported in newer regions, and behaves differently from what the S3 documentation describes for current presigned URLs. If the team deploys in `us-west-2`, the default might differ from `us-east-1`, producing environment-dependent URL formats.

**Alternatives**

| Option | Assessment |
|---|---|
| Rely on boto3's default signature selection | Works in some regions; produces SigV2 in `us-east-1` with the default config; inconsistent between regions; legacy format |
| Manually construct presigned URLs with `botocore` auth classes | More control, more code to maintain, easy to get wrong |
| **Chosen: construct the boto3 S3 client with `Config(signature_version="s3v4", connect_timeout=5, read_timeout=15, retries={"max_attempts": 3, "mode": "standard"})`** | Always SigV4 (`X-Amz-Algorithm=AWS4-HMAC-SHA256`, `X-Amz-Expires`), consistent across regions, bounded timeouts so a storage outage does not hang a web worker indefinitely |

**Decision.** `S3Storage` in `app/storage.py` creates its client with that `botocore.config.Config`. A unit test (`tests/test_storage_s3.py`) asserts that the generated presigned URL uses the SigV4 query parameters and contains `X-Amz-Expires=<S3_PRESIGN_EXPIRY>`.

**Why does this matter for the short-lived expiry?** With SigV4 the expiry is carried in `X-Amz-Expires` and signed together with the URL; with SigV2 it was the `Expires` epoch timestamp. The test makes sure the deployed behaviour is the documented modern one.

**Evidence**

| Item | Label | Where |
|---|---|---|
| Presigned URL format in moto tests (SigV4, expiry parameter) | **[Measured]** | `tests/test_storage_s3.py`, `evidence/local/06-pytest.txt` |
| Real EC2 photo route returned 302 to S3 with `X-Amz-Expires=300`; image served; signed query values redacted in evidence copy | **[Measured on AWS]** | `evidence/aws/11-s3-presigned-redirect.txt`, `submission-2026-12-18/E-photo-redirect-redacted.txt`, `screenshots/E-presigned-url-redacted.png` |

**Sources (official)**
- Amazon S3 User Guide — Authenticating requests: Using query parameters (AWS Signature Version 4): https://docs.aws.amazon.com/AmazonS3/latest/API/sigv4-query-string-auth.html
- Amazon S3 User Guide — Sharing objects with presigned URLs (including expiry limits): https://docs.aws.amazon.com/AmazonS3/latest/userguide/using-presigned-url.html
- boto3 documentation — `botocore.config.Config` (`signature_version`, timeouts, retries): https://botocore.amazonaws.com/v1/documentation/api/latest/reference/config.html

---

## D7. No user accounts; validate uploads by content, not just by extension

**Problem.** The brief describes shared plant care and handover without asking for a login system. The app is on the public Internet in the AWS deployment, so anyone could try to upload a malicious file or submit forms from another site.

**Alternatives for authentication**

| Option | Assessment |
|---|---|
| Build user accounts (registration, login, password hashing, sessions, roles) | Significant extra scope not requested by the brief; the team's six roles are already fully occupied; would need email/reset flows to be genuinely safe; risk of shipping weak auth |
| HTTP Basic Auth in front of everything | Protects the whole app including the public dashboard the brief wants instructors to see; not a real multi-user model |
| **No accounts, with "Performed by" as free text and documented as a limitation; shared-secret-style protections (CSRF, upload validation, security headers) applied** | Matches the brief; honest limitation stated in README, report and future work |

**Alternatives for upload validation**

| Option | Assessment |
|---|---|
| Trust the file extension | Trivial to bypass (`evil.html` renamed `x.png`) |
| Use Pillow to decode and re-encode | Strongest, but adds a large dependency and changes user images (re-encoding loses metadata/quality, may strip EXIF orientation) |
| **Chosen: read the first bytes and match magic signatures for JPEG, PNG and WebP; require the extension to match the detected format; reject SVG, GIF, empty and oversize files; serve with the sniffed MIME type and `X-Content-Type-Options: nosniff`** | Blocks HTML/SVG/script content disguised as images without image processing dependencies; simple and testable |

**Decision.** No login (documented limitation), with CSRF protection on every POST (Flask-WTF), `SESSION_COOKIE_HTTPONLY`, `SameSite=Lax`, a strict Content-Security-Policy without inline scripts/styles, `X-Frame-Options: DENY`, `Referrer-Policy: same-origin`, `MAX_CONTENT_LENGTH` with a 413 handler, and the magic-byte validation above.

**Evidence [Measured]**
- `tests/test_security.py`: CSP/security headers present, CSRF token missing → 400, valid token accepted, custom 404.
- `tests/test_images.py`: PNG/JPEG/WebP accepted by magic bytes; extension mismatch rejected; SVG, GIF, empty file and oversize file rejected.
- `scripts/smoke_test.py` submits every form with a real CSRF token and exercises a real multipart upload.
- All part of the 84 passing tests (`evidence/local/06-pytest.txt`).

**Sources (official)**
- OWASP Cheat Sheet Series — File Upload Cheat Sheet: https://cheatsheetseries.owasp.org/cheatsheets/File_Upload_Cheat_Sheet.html
- OWASP Cheat Sheet Series — Cross-Site Request Forgery Prevention Cheat Sheet: https://cheatsheetseries.owasp.org/cheatsheets/Cross-Site_Request_Forgery_Prevention_Cheat_Sheet.html
- Flask-WTF documentation — CSRF protection: https://flask-wtf.readthedocs.io/en/1.2.x/csrf/
- MDN Web Docs — Content Security Policy (CSP): https://developer.mozilla.org/en-US/docs/Web/HTTP/CSP
- Flask documentation — Handling application errors / `MAX_CONTENT_LENGTH`: https://flask.palletsprojects.com/en/stable/patterns/errorpages/

---

## Summary of decisions and status

| # | Decision | Evidence type | Status |
|---|---|---|---|
| D1 | Private versioned S3 bucket + SSE-S3 + 300 s SigV4 presigned URLs; server-side copy restore | Moto/local tests and real AWS bucket/photo tests | **Verified locally and on AWS** |
| D2 | Multi-stage `python:3.12-slim`, non-root runtime; 1.76 GB → 325 MB, 188.2 s → 69.3 s | **[Measured]** | Done locally; runtime image/container also observed on EC2 |
| D3 | Dedicated encrypted 20 GiB gp3 EBS data volume, bind-mounted; snapshot → restore to new volume | Local named-volume rehearsal and real snapshot/restore | **Verified on AWS**; live volume replacement and EC2 stop/start not exercised |
| D4 | No published DB port, no DB security-group rule, private subnet with no IGW route and no NAT | Local tests and real AWS path/route checks | **Verified locally and on AWS** |
| D5 | Health checks, `depends_on: service_healthy`, `restart: unless-stopped`, `/health` 503 on DB loss, `pool_pre_ping` | **[Measured]** locally; AWS DB outage/recovery also observed | **Verified locally and AWS**; app-process crash restart was local |
| D6 | Explicit SigV4 presigner config + bounded timeouts/retries | Moto tests and real AWS presigned redirect/photo retrieval | **Verified locally and on AWS** |
| D7 | No accounts (documented limitation); CSRF + magic-byte upload validation + CSP/security headers | **[Measured]** locally | Verified locally; selected HTTP/security properties verified on AWS |

All measured numbers above come from `evidence/local/`; the one comparison required by the brief is **D2**.
