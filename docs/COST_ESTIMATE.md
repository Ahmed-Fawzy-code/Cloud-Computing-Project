# Cost Estimate

**All dollar amounts in this document are [Estimated]** from public on-demand list prices for **us-east-1**, rounded. The PlantRelay AWS deployment was created and is currently kept running; no billing statement or Learner Lab credit balance was observed during this audit. Actual charges can differ due to lab credits, time running, storage and pricing changes. Recheck the official pricing links and Learner Lab balance before submission.

Currency: USD. Sizes and quantities come from the actual configuration in `deploy/aws/config.env.example` and the scripts.

---

## 1. What the deployment creates

| Resource | Configuration | Billed while… |
|---|---|---|
| EC2 instance `plantrelay-web` | `t3.micro`, Amazon Linux 2023, 1 instance | **running** (compute); stopped instances do not incur compute charges but see the notes |
| Public IPv4 address | 1 (auto-assigned; **changes** on stop/start) | allocated to a **running** instance (and small charge while stopped in some cases — see notes) |
| Root EBS volume | 8 GiB gp3 (created with the instance, deleted on termination) | exists (even if the instance is stopped) |
| Data EBS volume `plantrelay-data` | 20 GiB gp3, encrypted, same AZ | exists (even if the instance is stopped) |
| EBS snapshot `plantrelay-data-snapshot` | 1 snapshot of a 20 GiB volume; first snapshot is full, later ones incremental | exists |
| S3 bucket `plantrelay-photos-<account>-<region>` | Standard storage class, versioned, SSE-S3; a few photos (say 50 photos × 500 KB ≈ 25 MB, plus versions) | objects exist |
| VPC, subnets, IGW, route tables, security group | No NAT Gateway, no VPC endpoints, no load balancer | free |
| Data transfer | Inbound free; outbound to browsers = HTML + JSON; photos are served by **S3 presigned URLs** | usage-based |
| CloudWatch / logs | Docker container logs stay on the instance disk; no CloudWatch agent or log groups | not created |
| Elastic IP / NAT Gateway / RDS / ALB | **Not created** | — |

---

## 2. Unit price assumptions (us-east-1, on-demand list, approximate)

| Item | Assumed price | Notes |
|---|---|---|
| EC2 `t3.micro` Linux | **$0.0104 / hour** | ~$0.25/day if running 24 h; cheaper in practice because Learner Lab stops the instance when the session ends |
| Public IPv4 address (in-use) | **$0.005 / hour** | AWS began charging for public IPv4 addresses in 2024; ~$0.12/day |
| EBS gp3 storage | **$0.08 / GB-month** | 20 GiB → **$1.60/month**; 8 GiB → **$0.64/month** |
| EBS snapshot (Standard) | **$0.05 / GB-month** | 20 GiB first snapshot → **$1.00/month**; incremental later |
| S3 Standard storage | **$0.023 / GB-month** | 25 MB → **$0.0006/month** (effectively $0) |
| S3 requests (PUT/GET/LIST) | fractions of a cent per 1,000 | negligible for a course demo |
| S3 data transfer out | Free tier 100 GB/month, then ~$0.09/GB | a few hundred photo views are far below the free tier |
| NAT Gateway, ALB, RDS | not used | avoided deliberately (Learner Lab + cost) |

> These unit prices are **assumptions** for the calculation, not quotes. Check the pricing pages before quoting them in the report.

---

## 3. Scenarios

### Scenario A — One lab session (recommended): provision, test, snapshot, teardown same day

Assume the instance runs for **4 hours** (the Learner Lab session limit), one 20 GiB snapshot is kept for **1 day** before teardown, ~25 MB in S3 for 1 day.

| Item | Calculation | Cost |
|---|---|---|
| EC2 compute | 4 h × $0.0104 | $0.042 |
| Public IPv4 | 4 h × $0.005 | $0.020 |
| Root volume (8 GiB gp3) | $0.64 × 1/30 | $0.021 |
| Data volume (20 GiB gp3) | $1.60 × 1/30 | $0.053 |
| Snapshot (20 GiB, 1 day) | $1.00 × 1/30 | $0.033 |
| S3 storage (25 MB, 1 day) | ≈ $0.0006 × 1/30 | < $0.001 |
| Requests / transfer | negligible | ≈ $0.00 |
| **Total** | | **≈ $0.17** (well under $1) |

With teardown at the end of the day, the bill stops there.

### Scenario B — Leave it running for a 7-day project week

Assume the instance is running 24 h/day for 7 days (in practice Learner Lab stops it at session end, so this is an upper bound), one snapshot, 25 MB in S3.

| Item | Calculation | Cost |
|---|---|---|
| EC2 compute | 168 h × $0.0104 | $1.75 |
| Public IPv4 | 168 h × $0.005 | $0.84 |
| Root + data volumes | ($0.64 + $1.60) × 7/30 | $0.52 |
| Snapshot | $1.00 × 7/30 | $0.23 |
| S3 | negligible | < $0.01 |
| **Total** | | **≈ $3.35** |

### Scenario C — Forgotten resources for a full month (what NOT to do)

| Item | Monthly cost |
|---|---|
| EC2 running 730 h | $7.59 |
| Public IPv4 730 h | $3.65 |
| Root volume 8 GiB | $0.64 |
| Data volume 20 GiB | $1.60 |
| One snapshot of 20 GiB | $1.00 |
| S3 25 MB | < $0.01 |
| **Total** | **≈ $14.50 / month** |

If the instance is **stopped** but not terminated, compute and public IPv4 charges mostly stop, but the two EBS volumes and the snapshot continue: **≈ $3.24/month** until deleted. Several forgotten snapshots or restore-test volumes each add about **$1.60–$2.60/month**.

These are estimates, not actual charges. The course requires responsible cost awareness and a cleanup plan. The cleanup script is documented, but was intentionally not run for this audit because the current instruction is to keep the AWS deployment running. While EC2 remains running, compute and public IPv4 usage may continue; EBS volumes, snapshots and S3 storage persist and may incur storage charges. The team must later decide when authorized cleanup should occur.

---

## 4. Cost drivers and how the design keeps them low

| Design choice | Cost effect |
|---|---|
| Single `t3.micro` instance; no ALB, no Auto Scaling, no RDS | Avoids the largest fixed monthly charges |
| No NAT Gateway | NAT Gateway has an hourly charge plus data processing; explicitly avoided and not permitted in Learner Lab |
| Photos in S3 with presigned URLs instead of streaming through EC2 | S3 storage is pennies at course scale; presigned downloads do not consume EC2 CPU/bandwidth and S3 outbound has a 100 GB/month free tier |
| `python:3.12-slim` multi-stage image (325 MB vs 1.76 GB baseline) | Faster pulls from Docker Hub; less root-disk usage; smaller layer cache |
| Docker daemon log rotation configured in cloud-init | Prevents container logs from filling the 8 GiB root volume (which would require a larger volume) |
| Separate 20 GiB gp3 data volume (smallest practical size) | Keeps snapshots cheap; data volume independent of instance lifecycle |
| `gp3` instead of `gp2` | gp3 is cheaper per GB at this size and has baseline performance independent of size |
| Teardown script deletes instance, volumes, snapshots, **all S3 versions**, and network resources | Prevents the "forgotten resources" scenario |

---

## 5. Hidden / easily forgotten charges

1. **EBS volumes and snapshots survive instance termination** if not deleted — the data volume is separate from the instance, and snapshots are independent. `99-teardown.sh` deletes both; always confirm in the console.
2. **S3 versions accumulate.** Every photo replacement creates a new version, and deleting an object only adds a delete marker unless **all versions** are removed. `99-teardown.sh` loops over versions and delete markers before deleting the bucket. A bucket that is not empty cannot be deleted.
3. **Restore-test volumes.** `04-restore-verify.sh` creates a temporary 20 GiB volume and deletes it at the end; if the script is interrupted, the volume is tagged `Project=plantrelay, Role=restore-verify` and removed by `99-teardown.sh` or manually.
4. **Snapshots taken repeatedly** each add incremental storage. Keep one or two for evidence and delete the rest.
5. **Stopped ≠ free.** A stopped instance still bills its EBS volumes and snapshots.
6. **Public IPv4** is charged per hour while in use and the address changes after stop/start — there is no Elastic IP in this design (Elastic IPs carry their own charge when not associated).
7. **Learner Lab session end.** When the 4-hour session ends, the lab typically stops the instance; compute charges stop, storage charges continue against the lab credit.
8. **Data transfer out** from EC2/S3 beyond free tiers is charged; irrelevant at course scale, but avoid publishing large files.

---

## 6. Cleanup checklist (R8)

After collecting evidence:

- [ ] Run `deploy/aws/99-teardown.sh` and type `delete-plantrelay`
- [ ] EC2 → Instances: no `plantrelay-web`
- [ ] EC2 → Volumes: no `plantrelay-data` and no `restore-verify` volumes
- [ ] EC2 → Snapshots: no `plantrelay-data-snapshot` (owned by self)
- [ ] EC2 → Security Groups / VPCs: `plantrelay-vpc` gone
- [ ] S3: `plantrelay-photos-...` bucket gone
- [ ] Learner Lab → **End Lab** at the end of the session
- [ ] (Optional) AWS Billing → Cost Explorer / Bills: confirm no ongoing PlantRelay charges the next day

The script removes `deploy/aws/.state.env` when teardown completes so a stale state file cannot mislead a later run.

---

## 7. Sources (official pricing pages — re-check before quoting)

- Amazon EC2 On-Demand pricing: https://aws.amazon.com/ec2/pricing/on-demand/
- Amazon EBS pricing: https://aws.amazon.com/ebs/pricing/
- Amazon S3 pricing: https://aws.amazon.com/s3/pricing/
- Amazon VPC pricing (public IPv4, NAT Gateway): https://aws.amazon.com/vpc/pricing/
- AWS Academy Learner Lab — student lab credit and session limits are described inside the lab; follow the course's own instructions.
