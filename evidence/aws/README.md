# AWS evidence (real Learner Lab deployment, 2026-12-18)

Deployed to AWS Academy Learner Lab account `751845968423`, region `us-east-1`, AZ `us-east-1a`, on 2026-12-18. All files below were produced from the real deployment; failed intermediate attempts are kept as `00-*-attempt*.txt` for honesty.

| File | Produced by | Status |
|---|---|---|
| `00-provision-output.txt`, `00-deploy-output.txt`, `00-collect-evidence-output.txt` | `01-provision.sh`, `02-deploy-app.sh`, `05-collect-evidence.sh` | Collected |
| `00-deploy-output-attempt1..3.txt`, `00-restore-verify-attempt1.txt` | Failed attempts before the four live-run script fixes | Kept |
| `01-aws-identity.txt` … `11-s3-presigned-redirect.txt` | `deploy/aws/05-collect-evidence.sh --plant-id 2` | Collected |
| `submission-2026-12-18/` | Read-only AWS CLI queries + HTTP GETs during submission review |  collection succeeded: A/F/I/J CLI evidence, E redirect with sensitive values redacted, and health at 14:53 UTC. A 17:05 UTC recheck was blocked by unavailable AWS credentials and an HTTP timeout; attempt documented without resource changes. |
| `12-smoke-test.txt` | `python3 scripts/smoke_test.py --base-url http://32.192.190.210 --cleanup` | 21/21 passed |
| `12b-seed-demo.txt` | `python3 scripts/seed_demo.py --base-url http://32.192.190.210` | 4 demo plants created |
| `13-snapshot.txt` | `deploy/aws/03-snapshot.sh --quiesce` | `snap-072422ae4a122232f` completed |
| `14-restore-verify.txt` | `deploy/aws/04-restore-verify.sh` | `RESTORE VERIFICATION PASSED` |
| `15-failure-recovery.txt` | T3 recreate + T8 outage/recovery on EC2 | Passed |
| `16-teardown.txt` | `deploy/aws/99-teardown.sh` | **Pending the team's keep/teardown decision** |
| `screenshots/B-dashboard-public-ip.png`, `B2-health-s3.png`, `C-plant-detail.png`, `D-photo-history-versions.png`, `D2-restored-version.png` | Captured from the public endpoint via headless Firefox/Selenium | Present; B/B2/C/D/D2 screenshots do not include a browser address bar, so use their matching HTTP/CLI evidence for URL proof or recapture if required |
| `screenshots/A1_EC2_Instance.png`, `A2_EBS_Volume.png` | AWS Console | Present and inspected; instance key pair/profile details are supplemented by CLI evidence |
| `screenshots/E-presigned-url-redacted.png` | Redacted copy of actual browser capture | Present and inspected; signed query values are obscured. Original unredacted capture is quarantined under ignored `evidence/private/` and excluded from packages |
| `screenshots/F_EBS_Snapshot.png`, `I1_S3_Properties-1.png`, `I1_S3_Properties-2.png`, `I2_S3_Permissions.png`, `I3_S3_Objects-1.png`–`I3_S3_Objects-3.png`, `J1_VPC.png`, `J1_VPC_Subnets.png`, `J2_Security_Group.png` | AWS Console | Present and inspected; J subnet screenshot shows the public subnet but not the private subnet, which is confirmed by fresh CLI evidence |
| G/H convenience screenshots and K teardown screenshot | Terminal/console | G/H are optional convenience captures; K and `16-teardown.txt` are intentionally deferred while AWS resources remain running. |

Before committing any file from this folder, review it for secrets: no `.env` contents, no AWS secret keys or session tokens, no private key material. Presigned URL signatures, credentials and security tokens in `11-s3-presigned-redirect.txt` are redacted; the files were scanned for the operator's temporary credentials and lab key.
