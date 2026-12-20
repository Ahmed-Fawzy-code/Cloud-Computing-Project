# PlantRelay Backup and Submission Archives

## Archives

- `PlantRelay_Complete_Backup.zip` contains the allowlisted project source, all project documentation (including preserved drafts), local/AWS evidence and screenshots, and report artifacts.
- `PlantRelay_Submission_Package.zip` contains the application/deployment source and tests, submission-facing documentation, final DOCX/PDF report and its source, and local/AWS evidence/screenshots.

Both archives exclude `.env`, `deploy/aws/config.env`, AWS state/known-host/snapshot-log files, private-key bundles, Python virtual environments/caches, private evidence (including the original unredacted E screenshot), and nested backup outputs. The submission package includes only `evidence/aws/screenshots/E-presigned-url-redacted.png`.

## Validation

Each archive was opened and every entry stream was read successfully. Archive path checks, a text-content scan for AWS key/token/private-key/presigned-query patterns, and the redacted-E inclusion check passed. The one AWS-looking ID exempted from the key scan is the public fake test fixture `AKIAIOSFODNN7EXAMPLE` in `tests/test_storage_s3.py`; it is not a credential. File listings are in the matching `.files.txt` files; hashes are in `SHA256SUMS.txt`.

The last successful AWS health check is at 14:53 UTC; a later read-only recheck was blocked by unavailable AWS credentials and an HTTP timeout. No live AWS resources were changed for this packaging pass. Team signatures, contribution confirmation, repository creation, and the live demonstration remain team tasks.