# Evidence Checklist (R1–R8, T1–T8)

This is the single checklist for what to capture, **when** to take each screenshot, and what each screenshot must visibly contain. Evidence is split into:

- **Already collected (local, real):** `evidence/local/` — see §1.
- **Collected on AWS (real deployment, 2026-12-18, `us-east-1`):** screenshots A1/A2, redacted E, F, I1–I3 and J1/J2 are present alongside B, B2, C, D and D2. Fresh read-only CLI evidence for A/F/I/J/E and the latest successful health check is in `evidence/aws/submission-2026-12-18/`; a later recheck attempt is documented there. J's subnet screenshot shows the public subnet but not the private one; CLI evidence verifies both. B/B2/C/D/D2 have no address bars. G/H convenience screenshots and K/teardown remain pending; K is intentionally deferred while AWS resources are kept running.

> Never screenshot AWS credentials, `.env` files, private keys, or the Learner Lab "AWS Details" panel while the CLI credentials are visible. Account IDs and resource IDs are fine. Always redact presigned URL credentials, session tokens and signatures; never submit a usable presigned URL.

---

## 1. Local evidence already saved (2026-12-17)

| File | What it proves | Tests |
|---|---|---|
| `evidence/local/01-container-status.txt` | Both Compose services `(healthy)`; `/health` 200; resource snapshot | T2, R6 |
| `evidence/local/02-network-isolation.txt` | DB port not published; host cannot reach 5432; web can reach `db:5432` | T6, R2 |
| `evidence/local/03-persistence.txt` | Plant + photo survive `web` recreation and `down`/`up`; identical SHA-256 | T3, R4 rehearsal |
| `evidence/local/04-failure-recovery.txt` | Crash → auto-restart in 6.4 s (`RestartCount` 0→1); DB stop → 503 → start → 200 in 1.2 s | T8 |
| `evidence/local/05-logs.txt` | Recent web/db logs and health output | T2, T8 |
| `evidence/local/06-pytest.txt` | `84 passed in 21.19s` | automated tests |
| `evidence/local/07-smoke-test.txt` | `21 checks passed, 0 failed` end-to-end | T1 rehearsal |
| `evidence/local/08-ops-check.txt` | `ops-check.sh` → `RESULT: OK` | R8 rehearsal |
| `evidence/local/image-comparison.txt` + two build logs | 1.76 GB / 188.2 s → 325 MB / 69.3 s; 11 → 8 layers | R6, research measurement |
| `evidence/local/seed-demo` (not a file — demo plants live in the local DB) | Four synthetic demo plants | demo |

**Optional local screenshots you can still take (good for the report's "local verification" section):**

1. `evidence/local/screenshots/01-dashboard.png` — open `http://localhost:8000/` after `python scripts/seed_demo.py`; dashboard with watering-status groups and cards.
2. `evidence/local/screenshots/02-plant-detail.png` — open a plant with care history and photo.
3. `evidence/local/screenshots/03-photo-history.png` — open **Photo history** for a plant with ≥2 versions, showing version list and Restore buttons.
4. `evidence/local/screenshots/04-docker-compose-ps.png` — terminal with `docker compose ps` showing both `(healthy)`.
5. `evidence/local/screenshots/05-pytest.png` — terminal showing `84 passed`.
6. `evidence/local/screenshots/06-health-503.png` — optional: `/health` 503 while db stopped (the text evidence 04 already covers it).

(These are optional; the text evidence already exists.)

---

## 2. AWS evidence files produced by the scripts

Run from `deploy/aws/` after deployment (see runbook). Files `01`–`15` and `12b` exist from the 2026-12-18 deployment (see `evidence/aws/README.md`); `16-teardown.txt` is intentionally not produced while the resources are being kept running.

### Fresh CLI evidence gathered for this submission pass

These files were generated from AWS CLI `describe`/`get`/`list` calls and an HTTP GET on 2026-12-18. They supplement (do not replace) the requested console screenshots. No AWS resources were changed. The last successful health check was at 14:53 UTC; a later recheck at 17:05 UTC could not authenticate to AWS and the public health request timed out. The failed attempt is recorded below and did not change resources.

| File | Proves | Screenshot status |
|---|---|---|
| `evidence/aws/submission-2026-12-18/A-ec2-instance-and-ebs-cli.txt` | EC2 state/type/AZ/IP/profile/status checks and attached root + data EBS volumes | A1/A2 screenshots present and visually inspected |
| `evidence/aws/submission-2026-12-18/F-ebs-snapshot-cli.txt` | Snapshot ID, `completed` state, source data volume, size, encryption, progress and timestamp | F screenshot present and visually inspected |
| `evidence/aws/submission-2026-12-18/I-s3-bucket-configuration-cli.txt` | Bucket region, versioning, all four Block Public Access settings, SSE-S3, policy status, photo keys/sizes | I1–I3 screenshots present and visually inspected |
| `evidence/aws/submission-2026-12-18/J-vpc-subnets-security-group-cli.txt` | VPC/subnets/IGW/routes and exact security-group ingress/egress | J1/J2 screenshots present; private subnet is CLI-only in current screenshot set |
| `evidence/aws/submission-2026-12-18/E-photo-redirect-redacted.txt` | HTTP 302 to the S3 photo URL; credential, session-token and signature values redacted | Redacted E screenshot present and visually inspected |
| `evidence/aws/submission-2026-12-18/current-app-health.txt` | Latest successful `/health` HTTP 200 with database and S3 storage `ok` (14:53 UTC) | Not a screenshot |
| `evidence/aws/submission-2026-12-18/final-readonly-recheck-attempt.txt` | Later recheck attempt; AWS credentials unavailable and public `/health` request timed out; no AWS changes | Not a screenshot |

| File | Produced by | Proves |
|---|---|---|
| `evidence/aws/01-aws-identity.txt` | `05-collect-evidence.sh` | Temporary assumed-role credentials in use |
| `evidence/aws/02-network-vpc.txt` | `05` | VPC, public + private subnets, IGW, route tables (public → IGW; private → local only), SG (80, 22 from SSH_CIDR, no 5432) |
| `evidence/aws/03-ec2-instance.txt` | `05` | Instance type, AZ, public/private IP, AMI, key name, `LabInstanceProfile`, IMDSv2 options, block devices (root + data volume), status checks |
| `evidence/aws/04-ebs-volumes.txt` | `05` | 20 GiB gp3 encrypted data volume attached in the same AZ; snapshots; snapshot log |
| `evidence/aws/05-s3-bucket.txt` | `05` | Versioning `Enabled`, Block Public Access all true, SSE-S3, no bucket policy, object versions listed |
| `evidence/aws/06-iam-role.txt` | `05` | `LabInstanceProfile` → `LabRole`, attached/managed policies (honest capture) |
| `evidence/aws/07-app-http.txt` | `05` | `/health` 200 with `"storage":"s3"`, dashboard 200, headers |
| `evidence/aws/08-runtime-docker.txt` | `05` | Compose `ps` healthy, `docker stats`, image size, recent logs |
| `evidence/aws/09-ebs-mount.txt` | `05` | `findmnt`/`df`/`lsblk`/fstab for `/mnt/plantrelay-data`; container bind-mount source; Docker versions |
| `evidence/aws/10-network-tests.txt` | `05` | Allowed web→db, allowed HTTP, **blocked** public-IP:5432, `port db 5432` → `:0`, no SG rule for 5432, private route table local-only |
| `evidence/aws/11-s3-presigned-redirect.txt` | `05 --plant-id N` | 302 to presigned URL with `X-Amz-Expires=300` (signature redacted); unsigned raw object URL → 403 |
| `evidence/aws/12-smoke-test.txt` | runbook §3 (`smoke_test.py --base-url ...`) | 21/21 checks on the EC2 public URL |
| `evidence/aws/13-snapshot.txt` | runbook §4 (`03-snapshot.sh --quiesce \| tee`) | Snapshot created, state `completed` |
| `evidence/aws/14-restore-verify.txt` | runbook §5 (`04-restore-verify.sh \| tee`) | Restored to NEW volume; PG_VERSION 16; row counts; `RESTORE VERIFICATION PASSED`; temp volume cleaned |
| `evidence/aws/15-failure-recovery.txt` | runbook §7 (copy terminal output) | DB stop → 503 → logs → start → 200; T3 recreate check output |
| `evidence/aws/16-teardown.txt` (recommended) | runbook §9 (`99-teardown.sh 2>&1 \| tee`) | Deletion of every resource + manual checklist |

---

## 3. AWS screenshots — exact moments and required content

Save to `evidence/aws/screenshots/` with the names below. Take each screenshot **immediately after the step indicated**, while the relevant state is still true.

| # | File name | When to take it (exact moment) | Must visibly show |
|---|---|---|---|
| **A** | `A1_EC2_Instance.png`, `A2_EBS_Volume.png` | Captured from AWS Console while deployment was running | **A1** visibly shows `plantrelay-web`, Running, `t3.micro`, status checks 3/3, AZ and public IP; the details pane shows VPC/subnet and `LabRole`. Key pair/profile full names are better supported by `submission-2026-12-18/A-ec2-instance-and-ebs-cli.txt`. **A2** shows `plantrelay-data`, 20 GiB gp3, In-use, us-east-1a, attachment and `/dev/sdf`; encryption is supported by CLI. Both screenshot files are present. |
| **B** | `B-dashboard-public-ip.png` | Captured from the public endpoint after deployment | Dashboard and plant cards are visible, but the screenshot has no browser chrome/address bar; public-IP proof is in `evidence/aws/07-app-http.txt` and `submission-2026-12-18/current-app-health.txt`. Recapture with browser bar if screenshot-only proof is required. |
| **B2** | `B2-health-s3.png` | Captured from the health endpoint | JSON shows status/database `ok` and storage `s3`; the address bar is not included. `current-app-health.txt` records the endpoint and HTTP 200 response. |
| **C** | `C-plant-detail.png` | Captured from the AWS-hosted plant detail page | Photo, plant fields, watering status, care history and **Photo history** link are visible. No browser address bar is included; endpoint proof is in `07-app-http.txt` and smoke-test evidence. |
| **D** | `D-photo-history-versions.png` | Captured on the AWS photo-history page | Three S3 versions and Restore actions are visible; no browser address bar. Supporting S3/version evidence is in `05-s3-bucket.txt` and `11-s3-presigned-redirect.txt`. |
| **D2** | `D2-restored-version.png` | Captured after a real photo-version restore | Four versions are visible with a new current version and prior versions still available; no browser address bar. |
| **E** | `E-presigned-url-redacted.png` | Original browser capture was reviewed; a redacted copy was made for submission | The actual S3 photo, browser address bar and bucket host/object path are visible. The signed query is covered and labeled redacted, so no signing/session values are included. `submission-2026-12-18/E-photo-redirect-redacted.txt` independently records the real 302, `X-Amz-Expires=300`, and redacted credential/token/signature fields. Original unredacted capture is quarantined under ignored `evidence/private/` and excluded from archives. |
| **F** | `F_EBS_Snapshot.png` | Captured from EC2 → Elastic Block Store → Snapshots | Snapshot ID, `Completed`/100%, 20 GiB, source data volume, encryption and time are visible. Fresh CLI detail is in `submission-2026-12-18/F-ebs-snapshot-cli.txt`. |
| **G** | `G-restore-verify.png` | At the end of `./04-restore-verify.sh` output | Terminal showing restored device, `PG_VERSION: 16`, row counts, `RESTORE VERIFICATION PASSED`, and temporary volume cleanup (the `14-restore-verify.txt` file is the primary evidence; this screenshot is a convenience). |
| **H** | `H-failure-recovery.png` | During runbook §7, after `start db` recovers: terminal showing the sequence | `curl -i /health` → `HTTP/1.1 503`, the web log lines showing 503, then `curl -s /health` → `{"database":"ok",...}` and/or `docker compose ps` showing both `(healthy)`. |
| **I** | `I1_S3_Properties-1.png`, `I1_S3_Properties-2.png`, `I2_S3_Permissions.png`, `I3_S3_Objects-1.png`–`I3_S3_Objects-3.png` | Captured from the bucket console | Properties images show `us-east-1`, Versioning Enabled and SSE-S3. Permissions image shows Block Public Access On with all four settings selected. Objects images show `plants/`, plant prefixes and a `photo` object. Fresh API details are in `submission-2026-12-18/I-s3-bucket-configuration-cli.txt`. Group verified. |
| **J** | `J1_VPC.png`, `J1_VPC_Subnets.png`, `J2_Security_Group.png` | Captured from VPC console | `J1_VPC` shows `plantrelay-vpc` and CIDR; `J1_VPC_Subnets` shows the public subnet and route, but **does not visibly show the private subnet**. `J2` clearly shows only HTTP 80 and restricted SSH 22, no 5432. Fresh CLI output verifies both subnets/routes in `submission-2026-12-18/J-vpc-subnets-security-group-cli.txt`; recapture a view showing the private subnet if a screenshot-only complete group is required. |
| **K** | `K-teardown-clean.png` (optional; intentionally deferred) | Only after a separately approved teardown, if the team later chooses it | Proves all resources were deleted. **Do not take this now:** the current instruction is to keep the AWS resources running and not execute teardown. |

### Screenshot tips

- **Windows:** `Win + Shift + S` (Snipping Tool) → save PNG into `evidence/aws/screenshots/`. **macOS:** `Cmd + Shift + 4`. **Linux:** Spectacle / GNOME Screenshot.
- Capture the **browser address bar** together with the page content for B, B2, C, D, D2 and E so the public IP or redirect host is provable.
- For E, blur/redact values of `X-Amz-Signature`, `X-Amz-Credential` and `X-Amz-Security-Token`; never submit a usable presigned URL or temporary session token.
- If the public IP changes (instance stop/start), retake B/B2/C or note the new IP in the report.
- Do **not** include terminal windows with `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`, `.env` contents, private keys or the Learner Lab credential panel.

### Optional remaining captures

A1/A2, the redacted E, F, I1–I3 and J1/J2 are already present and visually inspected. Do not overwrite them with newly invented or simulated captures. If screenshot-only proof is explicitly required, the useful recaptures are B/B2/C/D/D2 with browser address bars and a J subnet view that includes the private subnet. Current text evidence already supports the public endpoint and both subnet routes. G/H are optional convenience captures; the restore and failure-recovery text outputs are the primary evidence.

The later read-only health recheck was blocked because AWS CLI credentials were unavailable in WSL and the public endpoint timed out. If a fresh status is needed, reconnect valid Learner Lab credentials and repeat only read-only `describe`/`get`/`list` calls and HTTP GETs. Do not perform teardown or capture K: the current requirement is to keep the AWS resources running.

---

## 4. Requirement → evidence map (R1–R8)

| Requirement | What the brief asks for | Evidence to submit | Status |
|---|---|---|---|
| **R1 — EC2** | EC2 instance in the learner lab running the app | `A1_EC2_Instance.png`, fresh A CLI file, `07-app-http.txt`, `12-smoke-test.txt`, B/B2 | **Deployed and verified**; A1/A2 exist. B/B2 omit address bars; CLI/HTTP evidence records the public address. |
| **R2 — VPC and network isolation** | VPC with public + private subnet; controlled access; DB not publicly reachable | `02-network-vpc.txt`, `10-network-tests.txt`, fresh J CLI file, `J1_VPC*.png`, `J2_Security_Group.png` | **Verified on AWS**; J screenshots exist, but private subnet is not visible in the screenshot set (CLI shows it). |
| **R3 — IAM** | Role attached to EC2, least-privilege reasoning, no permanent keys, permission/denial evidence | `06-iam-role.txt`, `03-ec2-instance.txt`, `01-aws-identity.txt`, anonymous S3 403, `docs/IAM_MATRIX.md` | **Partial**: role and allowed/anonymous-denied S3 paths verified; direct IAM write-denial probe not run, and `LabRole` is broader than least privilege. |
| **R4 — EBS** | Separate EBS volume used by the app, same AZ, persistence, snapshot/restore | `04-ebs-volumes.txt`, `09-ebs-mount.txt`, A2/F screenshots, `13-snapshot.txt`, `14-restore-verify.txt` | **Snapshot/restore-to-new-volume verified**; A2/F screenshots exist. EC2 stop/start persistence not exercised; G screenshot is optional. |
| **R5 — S3** | Object storage for photos, versioning, controlled access, restore previous version | `05-s3-bucket.txt`, `11-s3-presigned-redirect.txt`, fresh I/E CLI files, I screenshots, D/D2/E-redacted | **Verified on AWS**; original E image is quarantined, redacted E is submission-safe. |
| **R6 — Docker** | Student Dockerfile, `.dockerignore`, Compose ≥2 services, image/runtime improvements + measured comparison | `Dockerfile`, `docker/Dockerfile.baseline`, `.dockerignore`, `compose.yaml`, local/AWS runtime evidence | **Done and measured locally; runtime verified on EC2.** |
| **R7 — AWS CLI** | At least three operations over two services and one reusable script; compare CLI/Console | `deploy/aws/`, original `01`–`15` evidence, fresh CLI evidence, report draft | **Initial scripts executed;** new toolkit read-only/dry-run tested; teardown not run. CLI/Console comparison is now stated in report draft. |
| **R8 — Operations, reliability, cost** | Metrics/status, logs, failure/recovery, estimated costs and tested cleanup | `08-runtime-docker.txt`, `15-failure-recovery.txt`, `docs/COST_ESTIMATE.md`, cleanup instructions | **Health, logs and DB recovery verified;** actual bill not checked; teardown/cleanup test not performed by instruction; H/K screenshots remain optional/pending. |

---

## 5. Test → evidence map (T1–T8)

| Test | Primary evidence | Screenshots |
|---|---|---|
| T1 Reachability + workflow | `07-app-http.txt`, `12-smoke-test.txt` | B, B2, C |
| T2 Container cooperation | `01-container-status.txt`, `05-logs.txt` (local); `08-runtime-docker.txt`, `10-network-tests.txt` (AWS) | — |
| T3 Persistence after recreation | `03-persistence.txt` (local); recreate `web` on EC2 and record in `15-failure-recovery.txt` | — |
| T4 S3 versioning + controlled access | `05-s3-bucket.txt`, `11-s3-presigned-redirect.txt`, `06-pytest.txt` (moto) | D, D2, E, I |
| T5 EBS snapshot restore | `13-snapshot.txt`, `14-restore-verify.txt`, `04-ebs-volumes.txt` | F, G |
| T6 Security paths + IAM | `02-network-vpc.txt`, `06-iam-role.txt`, `10-network-tests.txt`, local `02-network-isolation.txt` | J |
| T7 CLI automation | `evidence/aws/01`–`15`, fresh `evidence/aws/submission-2026-12-18/`; `.state.env` stays private | A–G (console screenshots A/F remain pending) |
| T8 Operational failure | `04-failure-recovery.txt` (local), `15-failure-recovery.txt` (AWS), `08-ops-check.txt` | H |

---

## 6. Final submission checklist

- [x] 84 automated tests passed locally (`evidence/local/06-pytest.txt`)
- [x] Smoke test 21/21 locally and on AWS (`evidence/local/07-smoke-test.txt`, `evidence/aws/12-smoke-test.txt`)
- [x] Local verification 20/20 (`evidence/local/01`–`05`)
- [x] Image comparison evidence present (`evidence/local/image-comparison.txt`, build logs)
- [x] Initial AWS run and automated checks completed; real evidence `evidence/aws/01`–`15` plus fresh read-only CLI evidence in `evidence/aws/submission-2026-12-18/` reviewed for secrets
- [x] Screenshots A1/A2, redacted E, F, I1–I3 and J1/J2 exist and were visually inspected; B, B2, C, D, D2 also exist. B/B2/C/D/D2 lack browser bars, and J's image does not show the private subnet (CLI evidence covers it). [ ] Recapture those views if screenshot-only proof is required; G/H are optional.
- [x] `docs/ARCHITECTURE.md` inventory uses real deployment IDs and describes the deployed architecture
- [x] `docs/TEST_RESULTS.md` includes observed AWS results and separately identifies the new toolkit's read-only/dry-run validation
- [x] `docs/final/PlantRelay_Final_Report.docx` and `.pdf` were generated and inspected; the body is 9 pages excluding cover/references/appendices.
- [ ] `docs/REPORT_DRAFT.md` and the final report need final team review and any course-required formatting
- [ ] `docs/CONTRIBUTION_LOG.md` reviewed and signed by every member
- [ ] `docs/AI_ASSISTANCE_DECLARATION.md` reviewed against course policy and signed by every member
- [ ] Git is not installed in this environment, so `git status`/ignore verification and repository initialization could not be performed; `.gitignore` and `.dockerignore` were inspected and contain environment/state exclusions
- [ ] Teardown/`16-teardown.txt`/K are intentionally deferred: current instruction is to keep every AWS resource running and do not execute `99-teardown.sh`
- [ ] Report exported to PDF/DOCX and submitted per course instructions
