# IAM Matrix

> **Status (verified 2026-12-18):** the initial deployment used the pre-provisioned `LabInstanceProfile` / `LabRole`; read-only IAM queries, actual application S3 access, and anonymous S3-denial tests are recorded in `evidence/aws/06-iam-role.txt`, `05-s3-bucket.txt`, `11-s3-presigned-redirect.txt`, and the fresh submission evidence. Learner Lab custom IAM role/policy creation is restricted, so the attached role remains broader than the recommended least-privilege policy. A direct `iam:create-user`/`create-role` denial test was not attempted because it is a write operation and could create resources if permissions differ.

---

## 1. Identities

| Identity | Type | How it authenticates | Lifetime | What it is used for |
|---|---|---|---|---|
| **Team operator** (the member running `deploy/aws/*.sh`) | Federated/assumed IAM role provided by Learner Lab (e.g. `voc-cs-cl-...` / `LabRole` through lab federation) | Temporary credentials from **AWS Details → AWS CLI** exported as environment variables in the operator's terminal | Until the lab session ends (≤ 4 h); renewed each session | Running AWS CLI commands and the provisioning/snapshot/teardown scripts from the team's machine |
| **EC2 workload** | IAM role attached to the instance through an **instance profile** (`LabInstanceProfile`, role `LabRole`) | Temporary credentials delivered by the **Instance Metadata Service** (IMDSv2 only: `HttpTokens=required`; `HttpPutResponseHopLimit=2` so Docker containers can reach the metadata endpoint through the bridge) | Rotated automatically by AWS | The application's `S3Storage` (boto3 default credential chain) calling S3; `ops-check.sh` calling S3 on the instance |
| **Browser user** | Unauthenticated | None | — | HTTP requests to the public IP; receives short-lived presigned S3 URLs for photos |
| **Anonymous Internet client** | None | None | — | Must be denied on port 5432, denied on SSH (unless in `SSH_CIDR`), and denied direct access to S3 objects |

**No permanent AWS access keys** are created or embedded in the repository, `.env`, Docker image, or EC2 instance. The operator uses temporary Learner Lab credentials outside the repository (terminal environment or a local credential provider/file); the EC2 workload receives separate temporary role credentials from IMDSv2.

---

## 2. Operator / automation permission needs

Actions used by `deploy/aws/*.sh`. All are expected to be allowed by the lab role; if one is denied, the error is captured in the evidence and the runbook explains the workaround.

| Service | Actions | Used by | Purpose |
|---|---|---|---|
| STS | `sts:GetCallerIdentity` | `lib.sh` (`preflight_aws`), `05`, `99` | Verify credentials are present and temporary |
| EC2 (network) | `ec2:CreateVpc`, `ec2:ModifyVpcAttribute`, `ec2:CreateSubnet`, `ec2:ModifySubnetAttribute`, `ec2:CreateInternetGateway`, `ec2:AttachInternetGateway`, `ec2:CreateRouteTable`, `ec2:CreateRoute`, `ec2:AssociateRouteTable`, `ec2:CreateSecurityGroup`, `ec2:AuthorizeSecurityGroupIngress` | `01-provision.sh` | VPC, subnets, IGW, route tables, security group |
| EC2 (tags/describe) | `ec2:CreateTags`, `ec2:DescribeVpcs`, `ec2:DescribeSubnets`, `ec2:DescribeInternetGateways`, `ec2:DescribeRouteTables`, `ec2:DescribeSecurityGroups` | `01`, `05`, `99` | Name tags and evidence |
| EC2 (instance) | `ec2:RunInstances`, `ec2:DescribeImages`, `ec2:DescribeInstances`, `ec2:DescribeInstanceStatus`, `ec2:DescribeInstanceTypes` (if needed), `ec2:TerminateInstances`, `ec2:StopInstances`, `ec2:StartInstances` | `01`, `05`, `99`, runbook day-2 | Create/observe/stop/terminate the instance |
| SSM Parameter Store (public) | `ssm:GetParameter` on `/aws/service/ami-amazon-linux-latest/...` | `01-provision.sh` | Resolve the latest AL2023 AMI (fallback: `ec2:DescribeImages`) |
| IAM (read-only) | `iam:GetInstanceProfile`, `iam:ListInstanceProfilesForRole` (if needed), `iam:ListAttachedRolePolicies`, `iam:ListRolePolicies`, `iam:GetRole` | `05-collect-evidence.sh` | Document the pre-provisioned role used by the instance |
| EC2 (EBS) | `ec2:CreateVolume`, `ec2:AttachVolume`, `ec2:DescribeVolumes`, `ec2:DeleteVolume`, `ec2:CreateSnapshot`, `ec2:DescribeSnapshots`, `ec2:DeleteSnapshot`, `ec2:CreateTags` | `01`, `03`, `04`, `05`, `99` | Data volume, snapshots, restore-test volume |
| S3 | `s3:CreateBucket`, `s3:PutBucketVersioning`, `s3:PutBucketPublicAccessBlock`, `s3:PutBucketEncryption`, `s3:PutBucketTagging`, `s3:GetBucketVersioning`, `s3:GetBucketPublicAccessBlock`, `s3:GetEncryptionConfiguration`, `s3:GetBucketPolicyStatus`, `s3:ListBucketVersions`, `s3:ListBucket`, `s3:DeleteObjectVersion`, `s3:DeleteBucket`, `s3:HeadBucket` | `01`, `05`, `99` | Bucket creation with protection settings, evidence, teardown |
| IAM (write) — **not used** | `iam:CreateRole`, `iam:CreatePolicy`, `iam:AttachRolePolicy`, `iam:CreateInstanceProfile`, `iam:AddRoleToInstanceProfile`, `iam:PassRole` (PassRole is required by `RunInstances` only when the caller passes the existing instance profile — EC2 `RunInstances` with `iam:instance-profile` needs `iam:PassRole` on `LabRole`; Learner Lab's role normally permits this for the lab profile) | — | Deliberately avoided; custom roles are normally blocked in Learner Lab |
| KMS | Not called directly; `ec2:CreateVolume --encrypted` uses the AWS-managed key for EBS unless a KMS key is specified | `01-provision.sh` | If `AccessDenied` occurs, set `EBS_ENCRYPTED=false` and record the restriction |

---

## 3. EC2 workload permissions

### 3.1 What the deployed instance actually needs (target least privilege)

The application only needs access to the photo bucket:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "PlantRelayPhotoBucketList",
      "Effect": "Allow",
      "Action": ["s3:ListBucket", "s3:ListBucketVersions", "s3:GetBucketVersioning"],
      "Resource": "arn:aws:s3:::plantrelay-photos-<account-id>-<region>"
    },
    {
      "Sid": "PlantRelayPhotoObjects",
      "Effect": "Allow",
      "Action": [
        "s3:GetObject",
        "s3:GetObjectVersion",
        "s3:PutObject",
        "s3:DeleteObject",
        "s3:DeleteObjectVersion"
      ],
      "Resource": "arn:aws:s3:::plantrelay-photos-<account-id>-<region>/plants/*"
    }
  ]
}
```

Notes:
- `s3:GetObjectVersion` and `s3:DeleteObjectVersion` are needed for listing/restoring/removing previous versions.
- The restore operation uses `CopyObject` with `x-amz-copy-source` pointing at the **same bucket**, which requires `s3:GetObject`/`s3:GetObjectVersion` on the source and `s3:PutObject` on the destination — both covered above.
- No `s3:PutBucketPolicy`, `s3:PutBucketAcl`, `s3:DeleteBucket`, or wildcard `s3:*` is needed by the workload.
- No EC2, IAM, SSM or KMS permissions are needed by the application.

### 3.2 What the instance actually gets in Learner Lab

| Aspect | Reality in Learner Lab |
|---|---|
| Role | The lab's pre-provisioned `LabInstanceProfile` → `LabRole` is attached by `01-provision.sh` (`IAM_INSTANCE_PROFILE` in `config.env`) |
| Permissions | Broad lab role (typically includes S3 and much more); the team cannot narrow it because custom IAM creation is restricted |
| Consequence | The workload **can** access the photo bucket, but the role is **wider than least privilege**. This is a known lab limitation and must be stated in the report; the least-privilege policy above is the production recommendation |
| Mitigation | The instance is the only holder of the role; no access keys are stored on disk; IMDSv2 is required; the security group limits inbound access; the app never exposes role credentials to browsers (presigned URLs contain only a scoped, expiring signature) |
| Evidence to capture | `aws iam get-instance-profile --instance-profile-name LabInstanceProfile`; `aws iam list-attached-role-policies --role-name LabRole`; `aws iam list-role-policies --role-name LabRole`; `aws ec2 describe-instances ... MetadataOptions` → `05-collect-evidence.sh` writes these to `evidence/aws/06-iam-role.txt` and `03-ec2-instance.txt` |

---

## 4. S3 bucket access model

| Principal | Allowed? | How it is enforced / tested |
|---|---|---|
| EC2 workload (instance role) | **Yes** — read/write/list versions/delete versions on `plants/*` (and bucket listing if granted by the role) | Application uploads, reads, lists versions, restores and deletes; `05-collect-evidence.sh` uses the bucket from the operator side |
| Browser with a valid presigned URL (≤ 300 s) | **Yes** — `GetObject` on one object version, until expiry | `GET /plants/<id>/photo` → 302 → S3 200; screenshot E; after expiry → 403 |
| Browser / anyone with the raw object URL, no signature | **No** — HTTP 403 `AccessDenied` | `11-s3-presigned-redirect.txt` (unsigned request); Block Public Access prevents any accidental public ACL/policy |
| Anonymous `ListBucket` | **No** | Bucket is private; `s3:ListBucket` denied |
| Operator machine (lab credentials) | **Yes** — lifecycle/evidence/teardown | `01`, `05`, `99` |

Bucket settings (set by `01-provision.sh`, to be confirmed in evidence):
- Versioning: `Enabled`
- Block Public Access: `BlockPublicAcls`, `IgnorePublicAcls`, `BlockPublicPolicy`, `RestrictPublicBuckets` all `true`
- Default encryption: SSE-S3 (`AES256`)
- No bucket policy (private by default); `get-bucket-policy-status` should report no policy

---

## 5. Allowed / denied demonstration plan (T6)

The course asks for permission/denial evidence "where permitted." The following checks were observed in the real deployment:

| # | Attempt | Principal | Observed result | Evidence / status |
|---|---|---|---|---|
| 1 | `aws sts get-caller-identity` | Operator | Succeeded with an assumed Learner Lab role | `evidence/aws/01-aws-identity.txt` |
| 2 | `aws iam list-attached-role-policies --role-name LabRole` and read-only role/profile queries | Operator | Succeeded; pre-provisioned role/policies documented | `evidence/aws/06-iam-role.txt` |
| 3 | Anonymous request to the raw S3 photo object URL | Anonymous | HTTP 403 (denied) | `evidence/aws/11-s3-presigned-redirect.txt`; fresh redacted redirect evidence under `evidence/aws/submission-2026-12-18/` |
| 4 | Instance-profile S3 list and photo retrieval through the app | EC2 workload / browser | S3 list succeeded; app photo route returned 302 and the S3 object returned 200 | `check-resources.sh --photos` output (read-only) and prior AWS runtime evidence |
| 5 | Probe `<public IP>:5432` from operator machine | External client | Timed out (blocked) | `evidence/aws/10-network-tests.txt` |
| 6 | Web container → `db:5432`; host port mapping inspection | Web container / EC2 host | Connection succeeded internally; DB has no host-published port (`:0`, `{"5432/tcp":null}`) | `evidence/aws/10-network-tests.txt` |
| 7 | Direct denied IAM API call (`iam:create-user`/`create-role`) | Operator | Not attempted: it is a write operation and lab policies vary; no AccessDenied result is claimed | Remaining optional check; obtain instructor approval before attempting |
| 8 | Expired presigned URL after 300 s | Browser | Not retested in this final pass | Optional manual follow-up; fresh URLs are short-lived |

**Do not** delete the lab role or create users/access keys. Any IAM write test must be approved and must not risk creating billable or persistent resources.

---

## 6. Secrets handling rules

| Secret | Where it lives | Never |
|---|---|---|
| Lab temporary AWS credentials (`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`) | Operator terminal environment only | In files, screenshots, chat, shell history, `config.env`, `evidence/` |
| SSH private key `labsuser.pem` | Outside the repository (e.g. `~/.ssh/`), permissions restricted | In the repository or Docker build context |
| `APP_SECRET_KEY`, `POSTGRES_PASSWORD` (local) | `.env` (git-ignored, Docker-ignored) | Committed, logged, screenshotted |
| `APP_SECRET_KEY`, `POSTGRES_PASSWORD` (EC2) | `/opt/plantrelay/.env` generated on the instance (`umask 077`, random via `openssl rand`) | Printed by scripts; copied back to the operator machine |
| Presigned URL signatures | Browser address bar / redirect header only | Treated as long-lived secrets (they expire in 300 s); still redacted by `05-collect-evidence.sh` in evidence files |
| S3 object contents | Private bucket | Public ACLs, public bucket policy |

`.gitignore` excludes `.env`, `.env.*` (except `.env.example`), `deploy/aws/.state.env`, `deploy/aws/config.env`, `deploy/aws/.snapshots.log`, `.venv/`, and `evidence/private/`. `.dockerignore` excludes `.env`, `.git`, `evidence`, `docs`, `deploy`, `.venv` and caches, so secrets and keys never enter the image build context.

---

## 7. Status of IAM evidence

| Item | Status |
|---|---|
| Operator uses temporary credentials | **Verified** by STS assumed-role identity; credential values are not in the repository |
| Instance profile attached, IMDSv2 required with hop limit 2 | **Verified** in `03-ec2-instance.txt` and `06-iam-role.txt` |
| `LabRole` attached policies documented | **Verified** in `06-iam-role.txt`; role is broad because Learner Lab supplies it |
| Unsigned S3 access denied (403) | **Verified** in `11-s3-presigned-redirect.txt` |
| Instance-role S3 permission works | **Verified** through bucket list/photo route and `check-resources.sh --photos` |
| Explicit IAM API AccessDenied probe | **Not attempted** in this audit; permission policies vary and the call is a write operation |
| Custom least-privilege role | **Not available/used in Learner Lab** — scoped policy remains the production recommendation above |
| No permanent access keys created | **No permanent keys embedded or deployed**; verify team account history before signing if required |
