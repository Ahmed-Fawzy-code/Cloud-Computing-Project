# Test Results

**Last updated:** 2026-12-18

This file contains **only results that were actually observed**. Local results are in `evidence/local/`; AWS results from the real Learner Lab deployment on 2026-12-18 are in `evidence/aws/` and `evidence/aws/screenshots/`.

---

## 1. Summary

| Area | Result | Evidence |
|---|---|---|
| Automated pytest suite (unit + PostgreSQL integration + moto S3) | Historical full run **84 passed, 0 failed** (21.19 s); isolated final-audit rerun **84 passed** (8.39 s) | `evidence/local/06-pytest.txt`, `evidence/local/09-final-audit-tests.txt` |
| End-to-end HTTP smoke test (`smoke_test.py`) — local | **21 checks passed, 0 failed** | `evidence/local/07-smoke-test.txt` |
| Local Docker verification (`local_verify.py`: T2, T3, T6, T8 rehearsal) | **20 checks passed, 0 failed** | `evidence/local/01`–`05` |
| Operations check (`scripts/ops-check.sh`) | **RESULT: OK — no problems detected** | `evidence/local/08-ops-check.txt` |
| Image comparison (baseline vs optimized) | **1.76 GB → 325 MB; 188.2 s → 69.3 s** | `evidence/local/image-comparison.txt`, build logs |
| Original AWS/ops Bash scripts static validation | **ShellCheck 0.12.0: 0 findings; `bash -n`: syntax OK** | This file, §5 |
| Redeployment toolkit safety checks (submission pass, 2026-12-18) | **Bash syntax OK; read-only inventory/photo checks and dry runs passed; PowerShell parse passed** | `evidence/aws/submission-2026-12-18/`, §5 |
| AWS deployment on Learner Lab (`us-east-1`) | **Deployed and healthy** at `http://32.192.190.210/` (`storage: s3`); 4 real-world script fixes applied | `evidence/aws/01`–`11`, `00-deploy-output.txt` |
| End-to-end HTTP smoke test on EC2 | **21 checks passed, 0 failed** | `evidence/aws/12-smoke-test.txt` |
| AWS tests T1–T8 | **T1, T2, T3, T4, T5, T6, T8 passed**; T7 automation executed (`01`–`05`), teardown pending decision | This file, §6 |

Test environment for local results: Windows 11 development machine, Python 3.13.14 host (helper scripts only), Docker Engine 29.9.3, Docker Compose v5.7.0, `python:3.12-slim` app image, `postgres:16-alpine` database, 2026-12-17. AWS results: real AWS Academy Learner Lab account `751845968423`, region `us-east-1`, `t3.micro` Amazon Linux 2023, Docker 25.0.14, Docker Compose v5.8.1, buildx v0.39.1, 2026-12-18.

---

## 2. Automated tests

**Command**

```bash
docker compose -f compose.yaml -f compose.test.yaml run --rm --build web
```

This builds the `test` stage of the Dockerfile (442 MB) and runs `pytest -q -p no:cacheprovider` against the real PostgreSQL 16 container using a dedicated test database.

**Observed result**

```text
........................................................................ [ 85%]
............                                                             [100%]
84 passed in 21.19s
```

Exit code 0. Full historical console capture: `evidence/local/06-pytest.txt`.

**Final audit rerun (2026-12-18):** the default Compose test command first reported 42 passed and 42 setup errors because the existing local PostgreSQL volume's initialized password did not match the current Compose-interpolated value. The setup failed before fixture writes; the existing local DB was left intact. A unique disposable Compose project with a temporary random environment and new volume then passed **84/84 in 8.39 s**; its project/volume and temporary environment file were cleaned up. Summary: `evidence/local/09-final-audit-tests.txt`. This environment-specific mismatch is not presented as a passing default command.

Breakdown by file (all passing): `test_care.py`, `test_images.py`, `test_validation.py`, `test_plants.py`, `test_care_logs.py`, `test_health.py`, `test_security.py`, `test_storage_s3.py` (see `docs/TEST_PLAN.md` §2).

**Note on the S3 tests:** `test_storage_s3.py` uses `moto` to simulate S3. It proves the application's S3 code (versioning, SSE-S3 header, key naming, SigV4 presigned URL format, version restore via server-side copy, delete-all-versions) is correct against the S3 API model. Real AWS permissions and networking were additionally verified on the real bucket in T4 (`evidence/aws/05-s3-bucket.txt`, `11-s3-presigned-redirect.txt`).

---

## 3. End-to-end HTTP smoke test

**Command**

```bash
python scripts/smoke_test.py --cleanup
```

**Observed result:** `21 checks passed, 0 failed` (exit code 0). Capture: `evidence/local/07-smoke-test.txt`.

Checks performed against the running app at `http://localhost:8000`:

- `/health` 200 and dashboard 200
- register a plant with a generated PNG photo through the CSRF-protected multipart form
- plant listed on the dashboard and detail page shows name and photo
- photo served with the right content type
- add a watering care log; shown in history; watering status on dashboard updated
- edit plant details
- replace photo with a second image (new version created)
- photo history lists two versions
- restore the first version; current photo bytes match version 1 again; history now has three entries
- delete the plant; redirect; detail page returns 404; dashboard no longer lists it

---

## 4. Local Docker verification (rehearsal for T2, T3, T6, T8)

**Command** (local stack running, port 8000):

```bash
python scripts/local_verify.py
```

Final run: **20/20 checks passed**, exit code 0. Raw outputs are the five files in `evidence/local/01`–`05`.

### T2 — Container cooperation (`01-container-status.txt`, `02-network-isolation.txt`, `05-logs.txt`)

| Check | Observed | Result |
|---|---|---|
| Compose services | `plantrelay-db-1` (`postgres:16-alpine`) `Up (healthy)`, `plantrelay-web-1` (`plantrelay-web:local`) `Up (healthy)` | PASS |
| `GET /health` | HTTP 200 `{"database":"ok","status":"ok","storage":"local","time":"2026-12-17T13:52:20+00:00"}` | PASS |
| One-shot resource snapshot | web 142.3 MiB / 21.33 % CPU at startup; db 21.0 MiB / 0.06 % | recorded |
| Web → db over Compose network | `connected to db:5432 from web container, peer = ('172.18.0.2', 5432)` | PASS |
| Logs | Gunicorn 27.0.1 listening on 8000, 2 gthread workers, `[init_db] database tables are ready.`, HTTP access logs; PostgreSQL 16.16 startup logs | PASS |

### T6 — Network isolation (local part) (`02-network-isolation.txt`)

| Path | Observed | Result |
|---|---|---|
| `docker compose port db 5432` | prints `:0` (Compose v5 notation for "no host port published"), exit 0 | PASS (no published port) |
| `docker inspect <db> --format '{{json .NetworkSettings.Ports}}'` | `{"5432/tcp":null}` | PASS |
| Host → `127.0.0.1:5432` | `TimeoutError: timed out` | PASS (blocked) |
| Host → `localhost:5432` | `TimeoutError: timed out` | PASS (blocked) |
| `web` container → `db:5432` | connected, peer `172.18.0.2:5432` | PASS (allowed) |

The AWS part of T6 was also verified on the real instance — see §6.

### T3 — Persistence across container recreation (`03-persistence.txt`)

A temporary plant with a generated photo (74 bytes, SHA-256 `379e570c…a65101`) was created through the web UI.

| Step | Observed | Result |
|---|---|---|
| Register test plant with photo | plant id 8 created; photo readable | PASS |
| `docker compose up -d --force-recreate web` | healthy again after **6.2 s** | PASS |
| Plant detail after recreation | HTTP 200, name present | PASS |
| Photo after recreation | HTTP 200, 74 bytes, identical SHA-256 | PASS |
| `docker compose down` then `up -d` | healthy again after **5.3 s** | PASS |
| Plant record after full restart | HTTP 200, name present | PASS |
| Photo after full restart | HTTP 200, identical SHA-256 | PASS |
| Delete test plant | removed cleanly | PASS |

This demonstrates named-volume persistence locally. The same check was executed on EC2 against the EBS bind mounts in §6 (T3 passed: identical photo SHA-256 after recreating `web`); survival across an instance stop/start was not exercised.

### T8 — Failure diagnosis and recovery (`04-failure-recovery.txt`)

| Scenario | Observed | Result |
|---|---|---|
| **App process crash:** SIGKILL to the Gunicorn master inside `web` (via `docker compose exec`) | container exited; Docker restarted it due to `restart: unless-stopped`; `RestartCount` went **0 → 1**; `/health` returned 200 again after **6.4 s** | PASS |
| **Database outage:** `docker compose stop db` | `/health` returned **HTTP 503** `{"database":"error","status":"unavailable",...}` (observed after 4.0 s) | PASS |
| Diagnosis via logs | web access log shows `GET /health ... 503`; db log shows shutdown; `docker compose ps` shows db stopped | PASS |
| **Recovery:** `docker compose start db` | `/health` returned 200 again after **1.2 s** without restarting `web` (`pool_pre_ping` reconnected) | PASS |
| Final state | both containers `(healthy)` | PASS |

**Finding recorded during testing:** `docker compose kill web` is treated by Compose as an explicit stop, so the `unless-stopped` policy deliberately does **not** restart the container. The first version of the crash test used `compose kill` and did not recover; the test was corrected to crash the process from inside the container, which is what a real application crash looks like to Docker. This is documented in `docs/DECISIONS.md` D5.

### Operations check (`08-ops-check.txt`)

`bash scripts/ops-check.sh` executed inside a `docker:cli` container with the host Docker socket and `OPS_CHECK_HOST=host.docker.internal` (because the script runs inside a container on this Windows machine; on EC2 or Linux it is run directly):

```text
--- 2. Application health endpoint ---
HTTP 200: {"database":"ok","status":"ok","storage":"local","time":"2026-12-17T14:02:03+00:00"}
...
RESULT: OK - no problems detected.
```

---

## 5. Static validation of scripts

| Check | Tool | Result |
|---|---|---|
| Original AWS/ops Bash syntax (`01`–`05`, `99`, `lib.sh`, `instance/*.sh`, `scripts/ops-check.sh`) | `bash -n` (GNU bash 5 in `bash:5` container) | Original set: 10/10 syntax OK |
| Generated cloud-init user-data (assembled by `01-provision.sh` logic, 5,531 bytes) | `bash -n` | syntax OK; starts with `#!/bin/bash`; embeds `/usr/local/sbin/plantrelay-ebs-mount` and creates `/var/lib/plantrelay-bootstrap-done` |
| ShellCheck on the original AWS/ops script set | `koalaman/shellcheck:stable` v0.12.0, `-x` for sourced `lib.sh` | exit 0, no findings for the original set (intentional remote command/JMESPath patterns were documented) |
| ShellCheck on `instance/user-data.sh` as a bash fragment (`-s bash`) | ShellCheck 0.12.0 | exit 0 |
| New toolkit Bash files (`lib.sh`, `connect.sh`, `check-resources.sh`, `deploy.sh`, `backup.sh`, `restore.sh`) | WSL Bash `bash -n` | syntax OK; ShellCheck was unavailable during this pass |
| Toolkit integration checks | Real AWS read-only queries and local dry-run modes | `connect.sh`, `check-resources.sh` (+ `--photos`), `deploy.sh --dry-run`, `backup.sh --dry-run`, restore list/verify/live-swap dry runs passed; no production mutation |

**Live validation:** the scripts were subsequently executed against real AWS on 2026-12-18 (`01`–`05`). The live run exposed four issues that static checks could not catch and that were fixed in the repository: `/opt/plantrelay` ownership (`02-deploy-app.sh`), `ec2-user` Docker group membership and buildx ≥ 0.17 on AL2023 (`instance/user-data.sh`), `sudo` for reading/mounting the restored volume (`04-restore-verify.sh`), and following the S3 presigned redirect in the smoke test (`scripts/smoke_test.py`). See `docs/ARCHITECTURE.md` §10 and the `00-*-attempt*.txt` logs.

---

## 6. AWS tests T1–T8 — executed on real AWS (2026-12-18)

Deployment: account `751845968423`, region `us-east-1`, AZ `us-east-1a`, instance `i-0575cd12f6b1947bc` (`t3.micro`, AL2023, public IP `32.192.190.210`), EBS data volume `vol-07d5837f82a0fbbf6` (20 GiB gp3, encrypted), bucket `plantrelay-photos-751845968423-us-east-1`, `LabInstanceProfile`/`LabRole`. The region is `us-east-1` because the lab key pair `vockey` existed only there.

| Test | Environment | Status | Observed result / evidence |
|---|---|---|---|
| T1 Reachability + workflow on EC2 public IP | AWS | **PASS** | `/health` → HTTP 200 `{"database":"ok","status":"ok","storage":"s3",...}`; dashboard HTTP 200; `smoke_test.py --cleanup` → **21 checks passed, 0 failed** (register with photo, care log, edit, replace photo, restore version, delete). `07-app-http.txt`, `12-smoke-test.txt`, `12b-seed-demo.txt`, screenshots B, B2, C |
| T2 Container cooperation on EC2 | AWS | **PASS** | `docker compose ps`: `plantrelay-db-1` and `plantrelay-web-1` both `Up (healthy)`; `web` image 208 MB; `docker stats` web 178.2 MiB / db 46.3 MiB; web → `db:5432` connected (`172.18.0.2:5432`). `08-runtime-docker.txt`, `10-network-tests.txt` |
| T3 Persistence after container recreation on EC2 (EBS bind mounts) | AWS | **PASS** | `docker compose up -d --force-recreate web`: healthy in 5 s; plant id 2 detail HTTP 200; photo SHA-256 identical before/after (`3b47342c…1d2b20`). `15-failure-recovery.txt` |
| T4 S3 version history, Block Public Access, SSE-S3, presigned URL, 403 unsigned | AWS | **PASS** | Versioning `Enabled`; all 4 Block Public Access flags `true`; SSE-S3 `AES256`; no bucket policy (`NoSuchBucketPolicy`); object versions listed (3 for `plants/1/photo`, 4 for `plants/2/photo` after the screenshot restore, 1 each for demo plants 4–7); photo route → `302` to presigned URL with `X-Amz-Expires=300`; unsigned raw object URL → **HTTP 403**. `05-s3-bucket.txt`, `11-s3-presigned-redirect.txt`, screenshots D, D2 |
| T5 EBS snapshot + restore to new volume + row counts | AWS | **PASS** | `03-snapshot.sh --quiesce` → `snap-072422ae4a122232f` `completed` (20 GiB, encrypted); `04-restore-verify.sh` created new volume, attached as `/dev/nvme2n1`, mounted, `PG_VERSION: 16`, row counts `plants=6`, `care_logs=13`, `plants_with_photo=6`, `latest_plant=Peace Lily`; **RESTORE VERIFICATION PASSED**; temporary volume deleted; live volume untouched. `13-snapshot.txt`, `14-restore-verify.txt` |
| T6 Blocked path to `<public IP>:5432`, allowed port 80, private route table, IAM role | AWS | **PASS** | Public `32.192.190.210:5432` → `TimeoutError: timed out` (blocked); port 80 → HTTP 200; `docker compose port db 5432` → `:0`; `docker inspect` → `{"5432/tcp":null}`; SG ingress only TCP 80 from `0.0.0.0/0` and TCP 22 from `156.212.52.62/32`; private route table `rtb-0528dc5931457d85e` has only `10.0.0.0/16 → local` (no IGW/NAT); `LabInstanceProfile` → `LabRole`, IMDSv2 required. `02-network-vpc.txt`, `06-iam-role.txt`, `10-network-tests.txt` |
| T7 CLI automation produces verifiable results; teardown clean | AWS | **PASS (execution)**; teardown pending decision | `01`–`05` executed end-to-end against AWS and wrote `evidence/aws/`; four live-run fixes documented above. `99-teardown.sh` has not been run yet — pending the team's keep/teardown decision (do not mark teardown clean until `16-teardown.txt` exists) |
| T8 Failure/recovery on EC2 (`stop db` → 503 → diagnose → `start db` → 200) | AWS | **PASS** | `docker compose stop db` → `/health` **HTTP 503** `{"database":"error","status":"unavailable",...}` immediately; web log shows `GET /health ... 503`; `ps -a` shows db `Exited (0)`; `start db` → HTTP 200 `{"database":"ok","status":"ok","storage":"s3",...}`; both containers recovered. `15-failure-recovery.txt` |

**Fresh live status check (read-only, 2026-12-18 14:53 UTC):** EC2 remained `running`, EC2 and system status checks were both `ok`, and `GET /health` returned HTTP 200 with `database=ok`, `status=ok`, `storage=s3`. Raw CLI/HTTP output is in `evidence/aws/submission-2026-12-18/`. No deploy, stop/start, snapshot creation, or restore was performed for this check.

### Local rehearsal status against the same tests

| Test | Local status | AWS status |
|---|---|---|
| T1 | **Verified locally** | **Passed on AWS** (21/21 smoke checks) |
| T2 | **Verified locally** | **Passed on AWS** |
| T3 | **Verified locally** (named volumes) | **Passed on AWS** (EBS bind mounts; stop/start not exercised) |
| T4 | **Verified locally** (moto + local backend) | **Passed on AWS** (real S3 versioning, presigned URL, 403) |
| T5 | **Not applicable locally** | **Passed on AWS** (snapshot + restore to new volume) |
| T6 | **Network isolation verified locally** | **Passed on AWS** (SG, blocked 5432, private route table, IAM) |
| T7 | **Not applicable locally**; scripts linted | **Executed on AWS** (`01`–`05`); teardown pending decision |
| T8 | **Verified locally** | **Passed on AWS** (503 → recovery) |

---

## 7. Image measurement results

See `docs/DECISIONS.md` D2 for the full table and interpretation. Raw evidence: `evidence/local/image-comparison.txt`, `evidence/local/image-build-baseline.log`, `evidence/local/image-build-optimized.log`.

```text
Baseline  (python:3.12 full, single stage, runs as root): 1.76 GB (188.2 s clean build)
Optimized (python:3.12-slim, multi-stage, non-root app):  325 MB (69.3 s clean build)
plantrelay-web:test: 442 MB
```

---

## 8. How to reproduce everything locally

```bash
# 1. Configure
cp .env.example .env         # fill APP_SECRET_KEY and POSTGRES_PASSWORD

# 2. Start the stack
docker compose up -d --build
docker compose ps            # both services (healthy)

# 3. Automated tests
docker compose -f compose.yaml -f compose.test.yaml run --rm --build web

# 4. Smoke test
python scripts/smoke_test.py --cleanup

# 5. Local Docker verification (recreates containers, briefly stops db)
python scripts/local_verify.py

# 6. Optional demo data
python scripts/seed_demo.py

# 7. Operations snapshot
bash scripts/ops-check.sh    # on Windows see README for the docker:cli variant
```

Expected: 84 passed; 21/21 smoke checks; 20/20 local verification checks; ops check OK.

---

## 9. Honesty notes

- The console capture of the pytest run contains harmless PowerShell stderr lines from `docker compose` ("Container plantrelay-db-1 Running"); the pytest summary itself is `84 passed in 21.19s`.
- Timings depend on the machine; the values above are from this development machine on 2026-12-17.
- The `08-ops-check.txt` run was executed inside a container on the Windows host, hence the `host.docker.internal` health URL; the script itself defaults to `127.0.0.1` on a normal host or EC2.
- The initial AWS deployment and tests are real results from 2026-12-18; a fresh read-only health/resource check on 2026-12-18 again confirmed the instance running, status checks `ok`, `/health` HTTP 200 and S3 storage. See `evidence/aws/submission-2026-12-18/`. The new wrappers' production deploy, database dump/snapshot creation, actual EC2 stop/start, and live EBS replacement were intentionally not executed during this submission pass.
