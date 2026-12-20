# Test Plan

This plan maps the course's verification tests **T1–T8** to concrete checks, commands, evidence files and pass criteria. Results from actual runs are in [`TEST_RESULTS.md`](TEST_RESULTS.md).

Legend for the "Environment" column:

- **Local** — Docker Compose stack on the development machine (Windows 11, Docker Desktop, Docker Engine 29.9.3).
- **Local + moto** — pytest tests that simulate S3 with moto.
- **AWS (verified where marked)** — T1–T6 and T8 were executed on the Learner Lab deployment on 2026-12-18; see `docs/TEST_RESULTS.md` and `evidence/aws/`. Any unrun sub-test (for example EC2 stop/start, IAM write-denial probe or expired URL) remains explicitly marked unverified.

---

## 1. Verification tests T1–T8

| ID | Requirement tested | Environment | What to do | Evidence | Pass criterion |
|---|---|---|---|---|---|
| **T1** | Reachability + meaningful workflow | AWS and local **PASS** | Smoke test and user workflow exercised on the public IP; fresh health GET also returned 200 with S3 storage | `evidence/aws/07-app-http.txt`, `12-smoke-test.txt`, screenshots B–E (see screenshot address-bar caveats); `submission-2026-12-18/current-app-health.txt`; local `evidence/local/07-smoke-test.txt` | Actual app responds over public IP; smoke test 21/21; health reports database/status `ok`, storage `s3` |
| **T2** | Container cooperation | Local and AWS **PASS** | Inspect Compose health/logs and probe `web` → `db:5432` | Local `evidence/local/01-container-status.txt`, `02-network-isolation.txt`, `05-logs.txt`; AWS `evidence/aws/08-runtime-docker.txt`, `10-network-tests.txt` | Both services healthy; web reached PostgreSQL over Compose network |
| **T3** | Persistence after container recreation | Local and AWS **PASS for container recreation** | Locally, test `force-recreate` and `down/up`; on EC2, recreate `web` and compare record/photo hash | Local `evidence/local/03-persistence.txt`; AWS `evidence/aws/15-failure-recovery.txt` | Record remained and photo SHA-256 was unchanged; EC2 stop/start persistence was not tested (separate R4 point) |
| **T4** | S3 protection: version history + controlled access | Local + AWS **PASS** | Inspect versions, replace/restore a photo, inspect the 302, and request the raw object anonymously | Local tests in `evidence/local/06-pytest.txt`; AWS `05-s3-bucket.txt`, `11-s3-presigned-redirect.txt`, fresh `submission-2026-12-18/I-s3-bucket-configuration-cli.txt`/`E-photo-redirect-redacted.txt`, screenshots D/D2/E-redacted | Versioning enabled; all BPA flags true; SSE-S3; version restore demonstrated; anonymous raw URL 403; presigned path 302/200 with 300 s expiry |
| **T5** | Recovery: EBS snapshot restore | AWS **PASS (restore-to-new-volume)** | Snapshot with `--quiesce`; restore to a new volume and inspect PG version/row counts | `evidence/aws/13-snapshot.txt`, `14-restore-verify.txt`, `04-ebs-volumes.txt`; screenshots F and optional G | Snapshot completed; restore check passed (`PG_VERSION` 16, row counts verified); only temporary test volume was removed, live volume untouched |
| **T6** | Security: allowed and blocked paths + IAM evidence | Local and AWS **PASS for network/S3 access**; direct IAM write-denial probe not run | Allowed HTTP and web→db; blocked public 5432 and no host DB port; inspect private route and role | `evidence/local/02-network-isolation.txt`; AWS `02-network-vpc.txt`, `06-iam-role.txt`, `10-network-tests.txt`, fresh `J-vpc-subnets-security-group-cli.txt` | Rules and probes confirm boundaries; S3 unsigned access 403. No `iam:create-user`/`create-role` denial was attempted; do not claim that result. |
| **T7** | Automation with AWS CLI + reusable scripts | Initial `01`–`05` executed against AWS; new wrappers read-only/dry-run tested; teardown not run | Review actual deployment/evidence outputs; toolkit status/dry-run commands; do not rerun provisioning or teardown on the live account | `evidence/aws/01`–`15`, fresh `submission-2026-12-18/`, `docs/TEST_RESULTS.md` | Resource operations produced verifiable outputs. `99-teardown.sh` was deliberately not run, so a clean teardown result is not claimed. |
| **T8** | Operational failure: diagnose unhealthy/stopped container and recover | Local and AWS **PASS for DB outage/recovery**; app-process crash restart was local | Stop `db`; observe `/health` 503; inspect logs; start `db`; confirm 200. Local-only: crash Gunicorn to test restart counter | Local `evidence/local/04-failure-recovery.txt`; AWS `evidence/aws/15-failure-recovery.txt`; optional screenshot H | AWS DB outage was diagnosed and recovered; no claim that an EC2 app-process crash or stop/start was tested |

---

## 2. Automated test suite (`tests/`)

Run with:

```bash
docker compose -f compose.yaml -f compose.test.yaml run --rm --build web
```

The `test` stage of the Dockerfile installs `requirements-dev.txt` and runs `pytest -q -p no:cacheprovider`. `tests/conftest.py` creates and drops a dedicated database `<POSTGRES_DB>_test` inside the running `db` container, so application data is never touched.

| File | Focus | Representative cases |
|---|---|---|
| `tests/test_care.py` | Watering-status logic (pure unit tests) | never watered; overdue by days; due today; OK with next date; ordering of dashboard sections; label pluralisation |
| `tests/test_images.py` | Upload content validation | PNG/JPEG/WebP accepted; extension mismatch rejected; SVG rejected; GIF rejected; empty file rejected; oversize rejected |
| `tests/test_validation.py` | Form parsing and validation | required name; length limits; interval range; date/time parsing as UTC; care-type whitelist; invalid `performed_by` |
| `tests/test_plants.py` | Plant routes + photo lifecycle | register with and without photo; validation error re-renders with input; edit; replace photo creates a new version; history lists versions; restore makes old bytes current; delete cascades care logs and removes photo versions; 404 for unknown plant |
| `tests/test_care_logs.py` | Care-log routes | add watering/fertilizing/etc.; edit; delete; history ordering; watering status updates on the dashboard; invalid plant id |
| `tests/test_health.py` | `/health` contract | 200 + `"database":"ok"` when reachable; 503 + `"database":"error"` when DB fails |
| `tests/test_security.py` | Web hardening | CSP and security headers present; POST without CSRF token → 400; POST with token accepted; custom 404; `nosniff` |
| `tests/test_storage_s3.py` | S3 backend with moto | bucket versioning; upload uses SSE-S3; key layout `plants/<id>/photo`; presigned URL is SigV4 and contains `X-Amz-Expires`; version listing; restore copies the requested version; delete removes all versions and delete markers |

Helpers in `tests/helpers.py` generate valid minimal images (PNG/JPEG/WebP) and build multipart form payloads.

---

## 3. HTTP smoke test (`scripts/smoke_test.py`)

An end-to-end script using only the Python standard library, suitable for local and AWS runs:

```bash
python scripts/smoke_test.py                         # http://localhost:8000
python scripts/smoke_test.py --base-url http://<EC2 IP> --cleanup
```

It performs 21 checks: dashboard and `/health`; CSRF-protected plant registration with a generated PNG photo; plant appears on dashboard; detail page and photo; care log added and shown; edit plant; replace photo (version 2); photo history lists two versions; restore version 1 (new current bytes equal version 1, history grows); delete and verify 404 and cleanup. Exit code 0 only if all checks pass.

---

## 4. Local Docker verification (`scripts/local_verify.py`)

Rehearses T2, T3, T6 and T8 against the real local stack and writes the evidence files. **Local only — never run on EC2.** It creates a temporary plant with a generated photo and deletes it at the end.

| Check group | What is exercised | Evidence file |
|---|---|---|
| Container status | `docker compose ps`, `/health` | `evidence/local/01-container-status.txt` |
| Network isolation | DB port unpublished; host cannot connect; web can connect | `evidence/local/02-network-isolation.txt` |
| Persistence | `--force-recreate web`, then `down` + `up -d`; record and photo hash unchanged | `evidence/local/03-persistence.txt` |
| Failure/recovery | Kill Gunicorn master → auto-restart; stop `db` → `/health` 503 → start `db` → 200 | `evidence/local/04-failure-recovery.txt` |
| Logs | Recent `web`/`db` logs and `/health` | `evidence/local/05-logs.txt` |

---

## 5. Image measurement procedure (R6 / research requirement)

```bash
docker build --no-cache -f docker/Dockerfile.baseline -t plantrelay-web:baseline . 2>&1 | tee evidence/local/image-build-baseline.log
docker build --no-cache -t plantrelay-web:local . 2>&1 | tee evidence/local/image-build-optimized.log
docker image ls plantrelay-web
docker image inspect plantrelay-web:baseline --format '{{len .RootFS.Layers}}'
docker image inspect plantrelay-web:local --format '{{len .RootFS.Layers}}'
```

Pass criterion: both builds succeed; size and clean build time are recorded in `evidence/local/image-comparison.txt`; the optimized image is smaller and faster. Results: see `docs/DECISIONS.md` D2 and `docs/TEST_RESULTS.md`.

---

## 6. AWS verification procedure and observed status

The initial AWS run followed [`AWS_DEPLOYMENT_RUNBOOK.md`](AWS_DEPLOYMENT_RUNBOOK.md) on 2026-12-18; observed outcomes are in `docs/TEST_RESULTS.md` and `evidence/aws/`. The command sequence below is retained for reproducibility, not an instruction to rerun mutating commands against the currently running deployment. Capture remaining screenshots using [`EVIDENCE_CHECKLIST.md`](EVIDENCE_CHECKLIST.md).

| Order | Action | Tests covered |
|---|---|---|
| 1 | `01-provision.sh`; take screenshot A | T7, R1, R2, R4 |
| 2 | `02-deploy-app.sh`; open the dashboard | T1, T2, T7 |
| 3 | `smoke_test.py --base-url http://<IP>` + manual photo history/restore/presigned URL checks; screenshots B–E | T1, T4 |
| 4 | Recreate `web` on EC2 (`docker compose ... up -d --force-recreate web`), verify plant + photo still there | T3 |
| 5 | `03-snapshot.sh --quiesce`; screenshot F | T5, T7 |
| 6 | `04-restore-verify.sh`; screenshot G | T5 |
| 7 | `05-collect-evidence.sh --plant-id <id>` | T2, T4, T6, T7 |
| 8 | Failure/recovery commands from runbook §7; screenshot H | T8 |
| 9 | `99-teardown.sh`; verify consoles are empty; screenshot of clean state (optional) | T7, R8 — **not executed**; intentionally deferred while resources are kept running |

---

## 7. Security / negative test matrix

| Case | Expected | Covered by |
|---|---|---|
| POST without CSRF token | HTTP 400, “Form could not be verified” | `tests/test_security.py`, local manual check |
| Upload SVG renamed `.png` | Rejected with validation message | `tests/test_images.py` |
| Upload PNG renamed `.jpg` | Rejected (“extension does not match the actual image format”) | `tests/test_images.py` |
| Upload > `MAX_UPLOAD_MB` | HTTP 413 handled, flashed message | `tests/test_images.py` + app 413 handler |
| Unknown plant id | Custom 404 page | `tests/test_plants.py`, `test_security.py` |
| Host → `127.0.0.1:5432` | Timeout/refused locally | `evidence/local/02-network-isolation.txt` |
| Internet → `<public IP>:5432` | Timeout | **Observed on AWS** (`evidence/aws/10-network-tests.txt`) |
| Unsigned S3 object GET | HTTP 403 | Moto test and **real AWS** (`11-s3-presigned-redirect.txt`) |
| Presigned URL after expiry | Expected HTTP 403 from S3 | Not specifically retested after expiry; manual check remains optional |

---

## 8. Test data and cleanliness

- Automated tests use their own `<POSTGRES_DB>_test` database, dropped after the run.
- `smoke_test.py` creates a plant named “Smoke Test Plant” (with timestamp) and deletes it with `--cleanup`.
- `local_verify.py` creates and deletes its own test plant.
- `seed_demo.py` creates four clearly labelled synthetic demo plants with generated illustrations; no real personal data.
- `05-collect-evidence.sh` never prints `.env` and redacts presigned URL signatures.
