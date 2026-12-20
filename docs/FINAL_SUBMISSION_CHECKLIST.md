# Final Submission Checklist — PlantRelay / CSE363

This checklist follows `CSE363_Cloud_Computing_Project_Updated-1.pdf`; that
updated course document takes priority over the original proposal. Status is
based on files/evidence reviewed during the final audit. A checked box means
there is repository evidence for the item, not that every teammate has signed
or that the course has accepted the submission.

## Report and documentation

- [x] `docs/final/PlantRelay_Final_Report.docx` generated and opened successfully in Word.
- [x] `docs/final/PlantRelay_Final_Report.pdf` generated and parsed successfully; cover, report body, references and appendices inspected.
- [x] Actual implementation, AWS architecture, real test results, limitations
  and screenshot status are documented in the project docs.
- [x] `docs/REQUIREMENTS_VERIFICATION.md` maps updated-course criteria to
  implementation/evidence and explicitly records gaps.
- [x] Report body page count verified: 9 pages, excluding the cover, references
  and screenshot appendices (within the 5–10-page target).
- [ ] Team reviews report wording, citations, presentation and final content.
- [ ] Supervisor/advisor details are filled only if the course requires them;
  none were supplied in the project files.

## AWS evidence and screenshots

- [x] Real CLI/HTTP evidence for EC2/EBS, snapshot, S3, VPC/routes/SG, the
  latest successful health check, and a redacted photo redirect is in
  `evidence/aws/submission-2026-12-18/`.
- [x] A1/A2, redacted E, F, I1–I3 and J1/J2 screenshots exist and were visually
  inspected. The unredacted E original is quarantined under ignored
  `evidence/private/`; archives must include only the redacted E copy.
- [ ] If screenshot-only proof is required, recapture B/B2/C/D/D2 with browser
  address bars; their existing page screenshots do not include browser chrome.
- [ ] If screenshot-only proof is required, capture a J view that visibly
  includes the private subnet as well as the VPC/route information; current CLI
  evidence shows both subnets.
- [ ] Optional G/H terminal screenshots may be added; text evidence already
  covers restore verification and DB outage/recovery.
- [x] No K/teardown evidence was created; AWS resources remain running as
  instructed.

## Source, tests and reproducibility

- [x] Required application, test, Docker, deployment and recovery source files
  are present.
- [x] Base, AWS-overlay and test-overlay Compose configurations parse successfully.
- [x] Existing results are documented: 84 automated tests, 21/21 local and AWS
  smoke tests, 20/20 local verification; T1–T6/T8 evidence is available as
  described in `docs/TEST_RESULTS.md`.
- [x] Latest successful read-only AWS inventory/health check is recorded in `evidence/aws/submission-2026-12-18/` (14:53 UTC). The later 17:05 UTC recheck was blocked by unavailable AWS credentials and an HTTP timeout; no resources were changed. See `final-readonly-recheck-attempt.txt`.
- [ ] Git is not installed and there is no `.git` directory. Install Git or use
  an approved Git host/repository workflow, initialize/create the repository,
  verify `git status` and ignored secret paths, and provide teaching-staff access.
  Do not push secrets.
- [ ] Teammates review the code and can explain it during the live presentation.

## Security, contribution and declarations

- [x] `.gitignore` and `.dockerignore` exclude `.env`, AWS configuration/state,
  caches and private-key bundles; `evidence/private/` is excluded.
- [x] No production credentials/private SSH key were placed in submission files.
- [x] Public database port 5432 is not exposed; S3 Block Public Access is enabled;
  E contains a redacted presigned URL.
- [ ] Each team member completes their actual contribution and date/evidence in
  `docs/CONTRIBUTION_LOG.md`, then signs. Proposed roles are not proof of actual
  work.
- [ ] Each member verifies AI use against course policy and signs
  `docs/AI_ASSISTANCE_DECLARATION.md`.
- [ ] Confirm any required instructor approval for chargeable AWS resources and
  the schedule for keeping/stopping the deployment.

## Backups and operations

- [x] `backups/PlantRelay_Complete_Backup.zip` built; listing and integrity/secret
  checks passed; SHA-256 is in `backups/SHA256SUMS.txt`.
- [x] `backups/PlantRelay_Submission_Package.zip` built; listing and
  integrity/secret checks passed; SHA-256 is in `backups/SHA256SUMS.txt`.
- [x] Both archives exclude `.env`, `deploy/aws/config.env`, state files, private
  keys, `.venv`, caches and the unredacted E screenshot; only the redacted E
  screenshot is included. See listings and `backups/README.md`.
- [x] No teardown was run. The live deployment remained running during the audit.
- [ ] After final submission and only with team/instructor authorization, decide
  whether to stop the instance or run the destructive `99-teardown.sh` workflow.

## Presentation

- [ ] Schedule and deliver the 12–15 minute demo required by the course.
- [ ] All six members participate and can answer questions beyond assigned roles.
