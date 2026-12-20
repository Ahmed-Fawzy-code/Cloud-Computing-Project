# Updated Course Requirements Verification

**Course:** CSE363 Cloud Computing  
**Primary authority:** `CSE363_Cloud_Computing_Project_Updated-1.pdf` (the updated course document takes priority over `Cloud Computing Project Proposal.docx`).  
**Audit basis:** repository source/docs, local test outputs, real AWS evidence in `evidence/aws/`, screenshots visually inspected on 2026-12-18, and read-only AWS CLI/HTTP checks.  
**Important boundary:** no AWS resource was changed, stopped, redeployed, or deleted during this final audit. `99-teardown.sh` was not run.

## Status meanings

- **Verified** — directly supported by source plus real test/CLI evidence.
- **Partial** — core implementation/evidence exists, but one stated criterion or demonstration remains unverified.
- **Documented / needs team confirmation** — artifact exists, but approval, actual member participation, or a team action cannot be verified from this repository.
- **Not evidenced** — no reliable proof was found. Do not claim completion until evidence is added.

## Project scope and learning outcomes

| Course requirement | Status | Evidence / implementation | Remaining issue |
|---|---|---|---|
| Address a concrete problem for a defined user group | **Verified in proposal and implementation** | `Cloud Computing Project Proposal.docx`; `docs/REPORT_DRAFT.md` §1; Flask application and dashboard | Team should confirm the final wording reflects the approved proposal. |
| MVP has at least two meaningful workflows: create/update and retrieve persistent information | **Verified** | Plant registration/edit and care-log workflows in `app/routes/plants.py`, `app/routes/care_logs.py`; smoke tests `evidence/local/07-smoke-test.txt` and `evidence/aws/12-smoke-test.txt` | None for the two workflows. |
| Persistent data and a legitimate object-storage use case | **Verified** | PostgreSQL models in `app/models.py`; S3/local storage abstraction in `app/storage.py`; real S3 photo evidence | See R4/R5 for specific recovery/access tests. |
| Explain architecture and shared-responsibility choices | **Verified in documentation; final team defense pending** | `docs/ARCHITECTURE.md`, `docs/DECISIONS.md`, `docs/IAM_MATRIX.md`, `docs/COST_ESTIMATE.md` | Team must review and be able to defend the design orally. |

## Compulsory technical requirements R1–R8

| ID | Updated-course criterion | Status | Evidence and implementation | Remaining issue |
|---|---|---|---|---|
| R1.1 | Launch/configure Linux EC2; document AMI, type, Region/AZ and rationale | **Verified** | `evidence/aws/03-ec2-instance.txt`; fresh `evidence/aws/submission-2026-12-18/A-ec2-instance-and-ebs-cli.txt`; `docs/ARCHITECTURE.md` §10 | Rationale: `us-east-1` selected because the Learner Lab `vockey` key pair was available there. |
| R1.2 | Run the actual application on EC2 and provide a reachable endpoint | **Verified** | `evidence/aws/07-app-http.txt`, `12-smoke-test.txt`; fresh `current-app-health.txt`; screenshots B/B2/C | B/B2/C screenshots omit browser address bars; matching HTTP evidence proves the endpoint. |
| R1.3 | Document server bootstrap/installation | **Verified** | `deploy/aws/instance/user-data.sh`, `instance/ebs-mount.sh`, `docs/AWS_DEPLOYMENT_RUNBOOK.md`, `docs/ARCHITECTURE.md` | None identified. |
| R1.4 | Allow only necessary inbound ports and restrict administration | **Verified** | `evidence/aws/02-network-vpc.txt`, `10-network-tests.txt`; screenshot `J2_Security_Group.png`; fresh J CLI evidence | TCP 80 is public, TCP 22 is restricted to the documented `/32`, and there is no 5432 ingress rule. |
| R2.1 | Custom VPC with public/private subnet, CIDRs, routes, IGW and traffic path | **Verified** | `evidence/aws/02-network-vpc.txt`; `submission-2026-12-18/J-vpc-subnets-security-group-cli.txt`; `docs/ARCHITECTURE.md` §5/§10 | `J1_VPC_Subnets.png` does not visibly include the private subnet; CLI evidence does. |
| R2.2 | Create custom networking when permitted; public subnet hosts Compose; private subnet has no IGW route; no NAT required | **Verified** | VPC/subnet/route CLI output; `evidence/aws/10-network-tests.txt`; `docs/ARCHITECTURE.md` | Private subnet is intentionally reserved and not used by the MVP, as the course describes. |
| R2.3 | Database isolated at Compose and security-group levels; no published DB port | **Verified** | `compose.yaml` has no DB `ports:`; `10-network-tests.txt` shows `:0`, `{"5432/tcp":null}`, and SG rules | None identified. |
| R2.4 | At least one allowed and two blocked paths, with expected/actual results | **Verified** | `10-network-tests.txt`: HTTP 80 allowed; web→db allowed; external `<IP>:5432` timeout; no host DB port; private route local-only. Local blocked host probes are in `evidence/local/02-network-isolation.txt`. | No separate SSH attempt from an unauthorized source was performed; the required blocked DB paths are evidenced. |
| R2.5 | Document any lab restriction/approved alternative | **Documented; instructor approval not evidenced** | `docs/IAM_MATRIX.md`, `docs/ARCHITECTURE.md`, `docs/REPORT_DRAFT.md` describe the unused isolated private subnet/no NAT and broad lab role | If the instructor required formal approval for any alternative, attach that approval. |
| R3.1 | IAM permission matrix for operator, EC2 workload and S3 | **Verified** | `docs/IAM_MATRIX.md`; `evidence/aws/06-iam-role.txt` | None identified for the matrix. |
| R3.2 | Least privilege/instance role where permitted; explain role vs embedded keys | **Partial** | EC2 uses `LabInstanceProfile`/`LabRole`, IMDSv2 required; IAM matrix includes a scoped target policy; no credentials in app/source | The pre-provisioned role is broad. Learner Lab restricts custom policies; report the least-privilege gap. |
| R3.3 | Demonstrate allowed and, where permitted, denied access; provide equivalent documented test if IAM writes restricted | **Partial** | Allowed instance-role S3 listing/photo read; anonymous raw S3 object request returns 403; policies documented in `06-iam-role.txt` | No direct `iam:create-user`/`create-role` AccessDenied call was attempted. It is a write operation and may create an identity if allowed; request instructor approval before testing. |
| R3.4 | Never commit credentials/secrets/private keys | **Configuration present; Git status not verifiable** | `.gitignore` and `.dockerignore` exclude `.env`, AWS state/config and key-bundle suffixes; private key is outside the project; `evidence/private/` is ignored | Git is not installed and the folder is not a Git repository, so tracked/staged-file verification could not be done. |
| R4.1 | Separate EBS data volume, same AZ, format/mount and document path | **Verified** | `04-ebs-volumes.txt`, `09-ebs-mount.txt`, screenshot `A2_EBS_Volume.png`, fresh A CLI file; `instance/ebs-mount.sh` | Screenshot does not visibly show encryption, but CLI output does. |
| R4.2 | Bind-mount meaningful persistent container data | **Verified** | `compose.aws.yaml`; `09-ebs-mount.txt`; `04-restore-verify.txt` | None identified. |
| R4.3 | Demonstrate survival after container recreation and EC2 stop/start when feasible | **Partial** | EC2 web-container recreation retained plant data/photo hash in `15-failure-recovery.txt`; UUID/fstab setup documented | EC2 stop/start was not tested; it was intentionally not attempted in this audit to keep the live service untouched. |
| R4.4 | Create EBS snapshot and verify restore to a new volume | **Verified** | `13-snapshot.txt`, `14-restore-verify.txt`: completed snapshot, `PG_VERSION=16`, 6 plants/13 care logs, restore passed; screenshot `F_EBS_Snapshot.png` | Live-volume replacement was not tested and is not required for the demonstrated restore-to-new-volume test. |
| R5.1 | S3 bucket has a clear use case | **Verified** | Plant photos at `plants/<id>/photo`; `app/storage.py`; real bucket evidence | None identified. |
| R5.2 | Upload/retrieve objects, enable versioning, demonstrate prior version | **Verified** | Smoke test, S3 version list, D/D2 screenshots; version restore is implemented in `S3Storage` | Current screenshot D2 has four versions; the redacted E screenshot proves photo rendering. |
| R5.3 | Controlled access with presigned URL or role; keep Block Public Access | **Verified** | `05-s3-bucket.txt`, `11-s3-presigned-redirect.txt`, fresh I/E CLI evidence, screenshot I2 and redacted E | Original E screenshot was moved to ignored `evidence/private/`; only the redacted copy belongs in submission archives. |
| R5.4 | Explain S3 vs EBS choice | **Verified** | `docs/ARCHITECTURE.md` storage model and `docs/DECISIONS.md` D1/D3 | None identified. |
| R6.1 | Student-authored Dockerfile and `.dockerignore` | **Verified** | `Dockerfile`, `.dockerignore`, `docs/DECISIONS.md` D2 | None identified. |
| R6.2 | `compose.yaml` runs at least two cooperating services with real purpose | **Verified** | `compose.yaml`: Flask/Gunicorn web + PostgreSQL 16; health dependency and internal network | None identified. |
| R6.3 | Compose networking; avoid unnecessary internal port publication | **Verified** | `compose.yaml` network `plantrelay-internal`, no DB port; local/AWS tests | None identified. |
| R6.4 | Environment variables, `.env.example`, persistence, restart and health checks | **Verified** | `.env.example`, Compose, Dockerfile, `app/config.py`; test output | Actual `.env` files are excluded from Git/Docker contexts. |
| R6.5 | Build/start/logs/troubleshoot/recreate/clean deployment from repository | **Mostly verified** | `00-deploy-output.txt`, `08-runtime-docker.txt`, `15-failure-recovery.txt`, runbook, smoke test | Git repository/history is missing because Git is not installed; repository-link accessibility to course staff is not established. |
| R6.6 | Two improvements and measured comparison | **Verified locally** | `docs/DECISIONS.md` D2; `evidence/local/image-comparison.txt`: 1.76 GB→325 MB, 188.2 s→69.3 s; non-root runtime | Measurement is machine-specific, as documented. |
| R7.1 | At least three meaningful AWS CLI operations across two AWS services | **Verified** | `deploy/aws/01`–`05`; new A/F/I/J read-only CLI evidence spans EC2, EBS, S3, VPC, IAM | None identified. |
| R7.2 | At least one reusable script/sequence with comments, inputs, outputs, safe handling, no credentials | **Verified** | Numbered scripts and new wrappers; `lib.sh`; `docs/AWS_REDEPLOYMENT_GUIDE.md`; Bash syntax and dry-run checks | Mutating paths of new wrappers were not exercised in this audit. |
| R7.3 | Explain one CLI advantage and one limitation vs Console | **Not explicitly documented** | CLI evidence and scripts show repeatability | Add a short comparison paragraph to the final report: scripts are repeatable/auditable; CLI is less visual and requires careful quoting/credentials. |
| R8.1 | Capture EC2 status/metrics, Docker status/health and logs | **Verified** | `03-ec2-instance.txt`, `08-runtime-docker.txt`, `09-ebs-mount.txt`, `15-failure-recovery.txt`; current A/health evidence | CloudWatch metrics/alarms not used; course allows console status checks, docker stats/ps/logs where CloudWatch is restricted. |
| R8.2 | Demonstrate failure, diagnosis and recovery | **Verified** | EC2 DB outage → HTTP 503 → logs/status → restart → HTTP 200 in `15-failure-recovery.txt`; local Gunicorn crash/restart in `evidence/local/04-failure-recovery.txt` | EC2 application-process crash restart was not separately demonstrated. |
| R8.3 | Estimated-cost table for EC2/EBS/S3/snapshot/network; assumptions and Region | **Verified as estimate** | `docs/COST_ESTIMATE.md`, prices labeled estimated, region `us-east-1` | No actual bill or Learner Lab credit balance was available; team should review current prices/credits. |
| R8.4 | Hidden charges and tested cleanup checklist | **Partial** | Cost doc lists hidden charges and teardown steps; `99-teardown.sh` is explicit and destructive | Cleanup was deliberately not run because instructions require resources to remain running; no clean-teardown result is claimed. |

## Independent research and engineering decisions

| Course requirement | Status | Evidence | Remaining issue |
|---|---|---|---|
| At least three decisions; alternatives, criteria, sources, choice and limitations | **Verified in documentation** | `docs/DECISIONS.md` D1–D7 (S3/EBS, Docker, persistence, network, health/recovery, SigV4, authentication/upload validation) | Team must review/correct source links and be prepared to defend decisions. |
| At least one measured experiment; label measured/estimated/opinion | **Verified** | D2 image size/build time comparison, labels in `DECISIONS.md`, local evidence | AWS dollar costs remain estimates, not actual billing. |

## Milestones, deliverables and team requirements

| Requirement | Status | Evidence | Remaining issue |
|---|---|---|---|
| Exactly six members with responsibilities | **Documented from proposal** | Original proposal and `docs/CONTRIBUTION_LOG.md` list six names/IDs/roles | The actual work each person did has not been confirmed by the individuals. |
| Milestone A: 1–2 page proposal and architecture approval | **Proposal document present; approval/submission not evidenced** | `Cloud Computing Project Proposal.docx` | Team must attach approval/submission evidence if required. |
| Milestone B: local multi-container checkpoint and EC2/VPC setup presentation | **Technical artifacts verified; presentation not evidenced** | Local tests, AWS evidence, test results | No presentation/checkpoint receipt was found. |
| Milestone C: source, README, architecture, cloud evidence, 5–10 page report, tests, cost, references, contributions and AI declaration | **Partial; final report/package being prepared** | Project source, README, architecture and evidence exist | Final report/export, repository link/history, contribution sign-off, AI policy/signatures and final archive checks remain. |
| Contribution log with each member/task/date/commit/evidence and sign-off | **Not complete** | `docs/CONTRIBUTION_LOG.md` has proposed roles | Actual contributions, dates, commit/evidence records and signatures must be filled by the team; do not infer them from assigned roles. |
| AI-assistance declaration | **Draft present** | `docs/AI_ASSISTANCE_DECLARATION.md` | Each member must check course policy and sign. |
| 12–15 minute live demonstration; all members participate and answer questions | **Not evidenced** | Course PDF §9 | Team must schedule and perform the demonstration. |

## Minimum demonstration tests T1–T8

| Test | Status | Actual evidence | Remaining issue |
|---|---|---|---|
| T1 — Reachability and workflow | **Pass** | EC2 HTTP smoke test 21/21; health 200; B/B2/C; current health file | Existing B/B2/C captures omit browser address bars; HTTP evidence records the public endpoint. |
| T2 — Container cooperation | **Pass** | `08-runtime-docker.txt`, `10-network-tests.txt`; both containers healthy and web→db succeeds | None identified. |
| T3 — Persistence | **Pass for container recreation** | AWS `15-failure-recovery.txt` has same plant/photo hash after web recreation; local volume tests | EC2 stop/start persistence not exercised. |
| T4 — Storage protection | **Pass** | S3 versioning/restore, anonymous 403, presigned redirect; D/D2 and redacted E | Presigned-expiry-after-300s test not repeated. |
| T5 — Recovery | **Pass** | Snapshot completed; restore-to-new-volume and row counts; F screenshot | No live-volume swap attempted. |
| T6 — Security | **Pass for network boundaries/S3 access** | Allowed paths and blocked public 5432/no DB host port; role evidence | No direct IAM API `AccessDenied` test; do not claim one. |
| T7 — Automation | **Pass for initial `01`–`05` execution; cleanup untested** | AWS evidence outputs, scripts and state | Teardown not run; new wrappers only syntax/read-only/dry-run tested. |
| T8 — Operational failure | **Pass for DB outage/recovery** | EC2 stop DB→503→logs→start DB→200; local app-process crash restart | EC2 app-process crash path not separately run. |

## Lab constraints, ethics and safety

| Requirement | Status | Evidence / remaining action |
|---|---|---|
| Learner Lab Regions/session limits and cost constraints documented | **Documented** | `docs/AWS_DEPLOYMENT_RUNBOOK.md`, `docs/COST_ESTIMATE.md`; check current lab balance with the team. |
| Use temporary credentials and keep secrets/private keys out of source control | **Configuration and scans support this; Git status unavailable** | `.gitignore`, `.dockerignore`, `evidence/private/README.md`; Git is not installed, so a `git status` audit cannot be made. |
| No public DB, private S3, no credentials in images/evidence | **Verified** | SG/Compose output, S3 settings and 403; E screenshot is redacted; unredacted E original quarantined outside evidence submissions. |
| Obtain instructor authorization for chargeable resources | **Not evidenced in repository** | Team must verify/retain any required approval; this audit did not mutate AWS. |
| AWS resource cleanup | **Intentionally not completed** | Keep-running instruction overrides cleanup for this task; resources may continue incurring charges. |

## Audit conclusion

The project implements and has evidence for the core application, Docker, EC2/VPC, S3, EBS, snapshot-restore-to-new-volume, AWS CLI and failure-recovery requirements. The most material remaining submission gaps are: complete the report and archives; create a Git repository/link when Git is available; confirm actual individual contributions, policy and signatures; address the untested EC2 stop/start and direct IAM-denial probes only if authorized/feasible; capture a J view that includes the private subnet if screenshot-only evidence is required; and do not claim cleanup/teardown while resources remain running.