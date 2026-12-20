# Fresh AWS CLI submission evidence — 2026-12-18

Generated from read-only AWS CLI describe/get/list calls against the live PlantRelay deployment. No AWS resources were created, changed, stopped, or deleted by this collection. The current health probe was an HTTP GET.

- `A-ec2-instance-and-ebs-cli.txt`: instance, status checks, and attached EBS volumes (A).
- `F-ebs-snapshot-cli.txt`: actual snapshot state/details (F).
- `I-s3-bucket-configuration-cli.txt`: bucket region, versioning, Block Public Access, encryption, policy status, and object key/size listing (I).
- `J-vpc-subnets-security-group-cli.txt`: VPC, subnets, IGW, route tables and security group ingress/egress (J).
- `E-photo-redirect-redacted.txt`: current photo-route HTTP 302 to the S3 presigned host; credential, session-token and signature values are redacted before storage.
- `current-app-health.txt`: current app `/health` response.

These are CLI/HTTP text evidence files, not console/browser screenshots. See `docs/EVIDENCE_CHECKLIST.md` for screenshot status and manual capture instructions. No presigned URL or AWS credential values are stored in this folder.
