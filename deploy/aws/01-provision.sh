#!/usr/bin/env bash
# shellcheck disable=SC2153,SC2016  # intentional: see comments at the relevant lines
# 01-provision.sh - create the PlantRelay AWS infrastructure (R1, R2, R4, R5).
#
# What this script creates (all in AWS_REGION, tagged Project=<PROJECT>):
#   * a VPC with DNS support enabled
#   * a public subnet  + route table with 0.0.0.0/0 -> Internet Gateway
#   * a private subnet + route table with NO route to the Internet Gateway
#   * an Internet Gateway attached to the VPC
#   * a security group: TCP 80 from anywhere, TCP 22 ONLY from SSH_CIDR,
#     and NO database port rule
#   * a private S3 bucket with versioning, Block Public Access and SSE-S3
#   * an Amazon Linux 2023 EC2 instance in the public subnet using the
#     pre-provisioned Learner Lab instance profile (no access keys on disk)
#   * a separate encrypted EBS data volume in the same AZ, attached to the
#     instance; first-boot cloud-init formats/mounts it at EBS_DATA_DIR
#
# Every created resource ID is written to deploy/aws/.state.env immediately, so
# a failed or partial run can always be cleaned up with 99-teardown.sh.
#
# Usage:
#   ./01-provision.sh          # shows the plan and asks for confirmation
#   ./01-provision.sh --yes    # skips the confirmation prompt
#
# Cost warning: this creates chargeable AWS resources. Run it only with
# permission, and run 99-teardown.sh when finished.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/aws/lib.sh
source "$SCRIPT_DIR/lib.sh"

AUTO_YES=0
for arg in "$@"; do
  case "$arg" in
    --yes) AUTO_YES=1 ;;
    -h|--help) sed -n '2,28p' "$0"; exit 0 ;;
    *) die "Unknown argument: $arg (use --yes or --help)" ;;
  esac
done

load_config
load_state
preflight_aws
require_cmd ssh
setup_ssh_opts

# ---------------------------------------------------------------------------
# Validate configuration before creating anything
# ---------------------------------------------------------------------------
if [[ -f "$STATE_FILE" ]] && grep -q '^INSTANCE_ID=' "$STATE_FILE"; then
  die "State file $STATE_FILE already contains a provisioned deployment (INSTANCE_ID=$INSTANCE_ID).
Run 99-teardown.sh first, or remove the state file if those resources no longer exist."
fi

[[ -n "${SSH_CIDR:-}" ]] || die "SSH_CIDR is empty in $CONFIG_FILE.
Find your public IP (curl https://checkip.amazonaws.com) and set SSH_CIDR=<your-ip>/32."
[[ "$SSH_CIDR" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}/[0-9]{1,2}$ ]] \
  || die "SSH_CIDR must look like 203.0.113.10/32 (got '$SSH_CIDR')."
[[ "$SSH_CIDR" != "0.0.0.0/0" ]] || die "SSH_CIDR must not be 0.0.0.0/0 - restrict SSH to your own IP."
[[ "$EBS_DATA_DIR" == "/mnt/plantrelay-data" ]] \
  || die "EBS_DATA_DIR must stay /mnt/plantrelay-data: instance/ebs-mount.sh and compose.aws.yaml use that path."
[[ "$STORAGE_BACKEND" == "s3" || "$STORAGE_BACKEND" == "local" ]] \
  || die "STORAGE_BACKEND must be 's3' or 'local'."

ACCOUNT_ID="$(awsc sts get-caller-identity --query Account --output text)"
CALLER_ARN="$(awsc sts get-caller-identity --query Arn --output text)"
AZ="${AWS_REGION}${AZ_SUFFIX}"
S3_BUCKET="${PROJECT}-photos-${ACCOUNT_ID}-${AWS_REGION}"
S3_BUCKET="$(printf '%s' "$S3_BUCKET" | tr '[:upper:]' '[:lower:]')"

# ---------------------------------------------------------------------------
# Show the plan and ask for confirmation (creates chargeable resources)
# ---------------------------------------------------------------------------
cat <<PLAN
PlantRelay provisioning plan
--------------------------------
AWS caller      : $CALLER_ARN
Account ID      : $ACCOUNT_ID
Region / AZ     : $AWS_REGION / $AZ
VPC             : $VPC_CIDR
Public subnet   : $PUBLIC_SUBNET_CIDR  (0.0.0.0/0 -> Internet Gateway)
Private subnet  : $PRIVATE_SUBNET_CIDR  (no route to the Internet Gateway)
Security group  : TCP 80 from 0.0.0.0/0, TCP 22 from $SSH_CIDR only, no database port
EC2 instance    : $INSTANCE_TYPE, Amazon Linux 2023 (x86_64), key pair '$KEY_NAME'
Instance profile: $IAM_INSTANCE_PROFILE (pre-provisioned by Learner Lab)
EBS data volume : ${EBS_SIZE_GB} GiB $EBS_VOLUME_TYPE in $AZ, attached as $EBS_DEVICE_NAME, mounted at $EBS_DATA_DIR
S3 bucket       : $S3_BUCKET (private, versioning on, SSE-S3)
App storage     : $STORAGE_BACKEND
PLAN

if [[ "$AUTO_YES" != "1" ]]; then
  confirm "This creates chargeable AWS resources in your Learner Lab account. Continue?" \
    || die "Aborted by user. Nothing was created."
fi

# ---------------------------------------------------------------------------
# Cleanup traps
# ---------------------------------------------------------------------------
USER_DATA_FILE="$(mktemp)"
cleanup_temp() { rm -f "$USER_DATA_FILE"; }
trap cleanup_temp EXIT
trap 'die "Provisioning failed at line $LINENO. Resources created so far are recorded in $STATE_FILE.
Fix the problem, or run 99-teardown.sh to remove what was created."' ERR

# ---------------------------------------------------------------------------
# Build the cloud-init user-data file
#   header + instance/user-data.sh + embedded instance/ebs-mount.sh
# ---------------------------------------------------------------------------
{
  printf '%s\n' '#!/bin/bash' '# Generated by deploy/aws/01-provision.sh - do not edit.' \
    'set -euxo pipefail' 'exec > >(tee -a /var/log/plantrelay-bootstrap.log) 2>&1'
  cat "$SCRIPT_DIR/instance/user-data.sh"
  printf '\n# ---- install and run the EBS data-volume mount script ----\n'
  printf '%s\n' "cat > /usr/local/sbin/plantrelay-ebs-mount <<'EBS_MOUNT_SCRIPT_EOF'"
  cat "$SCRIPT_DIR/instance/ebs-mount.sh"
  printf '%s\n' 'EBS_MOUNT_SCRIPT_EOF'
  printf '%s\n' 'chmod +x /usr/local/sbin/plantrelay-ebs-mount' \
    '/usr/local/sbin/plantrelay-ebs-mount' \
    'touch /var/lib/plantrelay-bootstrap-done' \
    'echo "== PlantRelay bootstrap finished: $(date -u +%FT%TZ) =="'
} >"$USER_DATA_FILE"

# ---------------------------------------------------------------------------
# 1. VPC and networking (R2)
# ---------------------------------------------------------------------------
step "1/7 Creating VPC, subnets, Internet Gateway and route tables"
VPC_ID="$(awsc ec2 create-vpc --cidr-block "$VPC_CIDR" \
  --tag-specifications "ResourceType=vpc,Tags=[{Key=Name,Value=$PROJECT-vpc},{Key=Project,Value=$PROJECT}]" \
  --query 'Vpc.VpcId' --output text)"
state_set VPC_ID "$VPC_ID"
log "VPC: $VPC_ID"
awsc ec2 modify-vpc-attribute --vpc-id "$VPC_ID" --enable-dns-support >/dev/null
awsc ec2 modify-vpc-attribute --vpc-id "$VPC_ID" --enable-dns-hostnames >/dev/null

IGW_ID="$(awsc ec2 create-internet-gateway \
  --tag-specifications "ResourceType=internet-gateway,Tags=[{Key=Name,Value=$PROJECT-igw},{Key=Project,Value=$PROJECT}]" \
  --query 'InternetGateway.InternetGatewayId' --output text)"
state_set IGW_ID "$IGW_ID"
awsc ec2 attach-internet-gateway --internet-gateway-id "$IGW_ID" --vpc-id "$VPC_ID" >/dev/null
log "Internet Gateway: $IGW_ID (attached)"

PUBLIC_SUBNET_ID="$(awsc ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block "$PUBLIC_SUBNET_CIDR" \
  --availability-zone "$AZ" \
  --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=$PROJECT-public-subnet},{Key=Project,Value=$PROJECT}]" \
  --query 'Subnet.SubnetId' --output text)"
state_set PUBLIC_SUBNET_ID "$PUBLIC_SUBNET_ID"
# Instances launched in the public subnet receive a public IPv4 address.
awsc ec2 modify-subnet-attribute --subnet-id "$PUBLIC_SUBNET_ID" --map-public-ip-on-launch >/dev/null
log "Public subnet:  $PUBLIC_SUBNET_ID ($PUBLIC_SUBNET_CIDR, $AZ)"

PRIVATE_SUBNET_ID="$(awsc ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block "$PRIVATE_SUBNET_CIDR" \
  --availability-zone "$AZ" \
  --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=$PROJECT-private-subnet},{Key=Project,Value=$PROJECT}]" \
  --query 'Subnet.SubnetId' --output text)"
state_set PRIVATE_SUBNET_ID "$PRIVATE_SUBNET_ID"
log "Private subnet: $PRIVATE_SUBNET_ID ($PRIVATE_SUBNET_CIDR, $AZ)"

# Public route table: local route (automatic) + default route to the IGW.
PUBLIC_ROUTE_TABLE_ID="$(awsc ec2 create-route-table --vpc-id "$VPC_ID" \
  --tag-specifications "ResourceType=route-table,Tags=[{Key=Name,Value=$PROJECT-public-rt},{Key=Project,Value=$PROJECT}]" \
  --query 'RouteTable.RouteTableId' --output text)"
state_set PUBLIC_ROUTE_TABLE_ID "$PUBLIC_ROUTE_TABLE_ID"
awsc ec2 create-route --route-table-id "$PUBLIC_ROUTE_TABLE_ID" \
  --destination-cidr-block 0.0.0.0/0 --gateway-id "$IGW_ID" >/dev/null
awsc ec2 associate-route-table --route-table-id "$PUBLIC_ROUTE_TABLE_ID" \
  --subnet-id "$PUBLIC_SUBNET_ID" >/dev/null
log "Public route table:  $PUBLIC_ROUTE_TABLE_ID (0.0.0.0/0 -> $IGW_ID)"

# Private route table: associated with the private subnet, and deliberately
# given NO route to the Internet Gateway (and no NAT Gateway). Only the
# automatic VPC-local route exists.
PRIVATE_ROUTE_TABLE_ID="$(awsc ec2 create-route-table --vpc-id "$VPC_ID" \
  --tag-specifications "ResourceType=route-table,Tags=[{Key=Name,Value=$PROJECT-private-rt},{Key=Project,Value=$PROJECT}]" \
  --query 'RouteTable.RouteTableId' --output text)"
state_set PRIVATE_ROUTE_TABLE_ID "$PRIVATE_ROUTE_TABLE_ID"
awsc ec2 associate-route-table --route-table-id "$PRIVATE_ROUTE_TABLE_ID" \
  --subnet-id "$PRIVATE_SUBNET_ID" >/dev/null
log "Private route table: $PRIVATE_ROUTE_TABLE_ID (local route only - no Internet route)"

# ---------------------------------------------------------------------------
# 2. Security group
# ---------------------------------------------------------------------------
step "2/7 Creating the web security group"
SG_ID="$(awsc ec2 create-security-group \
  --group-name "$PROJECT-web-sg" \
  --description "PlantRelay web tier: HTTP from anywhere, SSH from admin CIDR only, no database port" \
  --vpc-id "$VPC_ID" \
  --tag-specifications "ResourceType=security-group,Tags=[{Key=Name,Value=$PROJECT-web-sg},{Key=Project,Value=$PROJECT}]" \
  --query GroupId --output text)"
state_set SG_ID "$SG_ID"
awsc ec2 authorize-security-group-ingress --group-id "$SG_ID" --ip-permissions \
  '[{"IpProtocol":"tcp","FromPort":80,"ToPort":80,"IpRanges":[{"CidrIp":"0.0.0.0/0","Description":"Public HTTP to the PlantRelay web app"}]}]' >/dev/null
awsc ec2 authorize-security-group-ingress --group-id "$SG_ID" --ip-permissions \
  "[{\"IpProtocol\":\"tcp\",\"FromPort\":22,\"ToPort\":22,\"IpRanges\":[{\"CidrIp\":\"$SSH_CIDR\",\"Description\":\"SSH from the administrator IP only\"}]}]" >/dev/null
log "Security group: $SG_ID (80 from 0.0.0.0/0, 22 from $SSH_CIDR; nothing else)"

# ---------------------------------------------------------------------------
# 3. Private S3 bucket for photos (R5)
# ---------------------------------------------------------------------------
step "3/7 Creating the S3 photo bucket"
if [[ "$AWS_REGION" == "us-east-1" ]]; then
  awsc s3api create-bucket --bucket "$S3_BUCKET" >/dev/null
else
  awsc s3api create-bucket --bucket "$S3_BUCKET" \
    --create-bucket-configuration "LocationConstraint=$AWS_REGION" >/dev/null
fi
state_set S3_BUCKET "$S3_BUCKET"
awsc s3api put-bucket-versioning --bucket "$S3_BUCKET" \
  --versioning-configuration Status=Enabled
awsc s3api put-public-access-block --bucket "$S3_BUCKET" \
  --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
awsc s3api put-bucket-encryption --bucket "$S3_BUCKET" \
  --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
awsc s3api put-bucket-tagging --bucket "$S3_BUCKET" \
  --tagging "TagSet=[{Key=Project,Value=$PROJECT}]" >/dev/null
log "S3 bucket: $S3_BUCKET (versioning enabled, Block Public Access enabled, SSE-S3)"

# ---------------------------------------------------------------------------
# 4. Amazon Linux 2023 AMI
# ---------------------------------------------------------------------------
step "4/7 Looking up the latest Amazon Linux 2023 AMI"
AMI_ID="$(awsc ssm get-parameter \
  --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 \
  --query 'Parameter.Value' --output text 2>/dev/null || true)"
if [[ -z "$AMI_ID" || "$AMI_ID" == "None" ]]; then
  warn "SSM parameter lookup failed; falling back to describe-images."
  AMI_ID="$(awsc ec2 describe-images --owners amazon \
    --filters "Name=name,Values=al2023-ami-2023.*-x86_64" "Name=state,Values=available" \
    --query 'sort_by(Images, &CreationDate)[-1].ImageId' --output text)"
fi
[[ "$AMI_ID" == ami-* ]] || die "Could not determine an Amazon Linux 2023 AMI id."
state_set AMI_ID "$AMI_ID"
log "AMI: $AMI_ID"

# ---------------------------------------------------------------------------
# 5. EC2 instance in the public subnet (R1)
# ---------------------------------------------------------------------------
step "5/7 Launching the EC2 instance"
INSTANCE_ID="$(awsc ec2 run-instances \
  --image-id "$AMI_ID" \
  --instance-type "$INSTANCE_TYPE" \
  --count 1 \
  --key-name "$KEY_NAME" \
  --security-group-ids "$SG_ID" \
  --subnet-id "$PUBLIC_SUBNET_ID" \
  --iam-instance-profile "Name=$IAM_INSTANCE_PROFILE" \
  --metadata-options "HttpTokens=required,HttpPutResponseHopLimit=2" \
  --block-device-mappings '[{"DeviceName":"/dev/xvda","Ebs":{"VolumeSize":8,"VolumeType":"gp3","DeleteOnTermination":true,"Encrypted":true}}]' \
  --user-data "file://$USER_DATA_FILE" \
  --tag-specifications \
    "ResourceType=instance,Tags=[{Key=Name,Value=$PROJECT-web},{Key=Project,Value=$PROJECT}]" \
    "ResourceType=volume,Tags=[{Key=Name,Value=$PROJECT-root},{Key=Project,Value=$PROJECT}]" \
  --query 'Instances[0].InstanceId' --output text)"
state_set INSTANCE_ID "$INSTANCE_ID"
log "Instance: $INSTANCE_ID ($INSTANCE_TYPE) - waiting for running + status checks..."

awsc ec2 wait instance-running --instance-ids "$INSTANCE_ID"
awsc ec2 wait instance-status-ok --instance-ids "$INSTANCE_ID"

INSTANCE_AZ="$(awsc ec2 describe-instances --instance-ids "$INSTANCE_ID" \
  --query 'Reservations[0].Instances[0].Placement.AvailabilityZone' --output text)"
state_set INSTANCE_AZ "$INSTANCE_AZ"
[[ "$INSTANCE_AZ" == "$AZ" ]] || die "Instance AZ '$INSTANCE_AZ' differs from planned AZ '$AZ'."
PUBLIC_IP="$(refresh_public_ip)" || die "The instance has no public IPv4 address."
log "Instance is running at $PUBLIC_IP (AZ $INSTANCE_AZ)"

# ---------------------------------------------------------------------------
# 6. Separate EBS data volume in the same AZ (R4)
# ---------------------------------------------------------------------------
step "6/7 Creating and attaching the EBS data volume"
volume_args=(
  ec2 create-volume
  --availability-zone "$AZ"
  --size "$EBS_SIZE_GB"
  --volume-type "$EBS_VOLUME_TYPE"
  --tag-specifications "ResourceType=volume,Tags=[{Key=Name,Value=$PROJECT-data},{Key=Project,Value=$PROJECT},{Key=Role,Value=plantrelay-data}]"
)
if [[ "$EBS_ENCRYPTED" == "true" ]]; then
  volume_args+=(--encrypted)
fi
EBS_VOLUME_ID="$(awsc "${volume_args[@]}" --query VolumeId --output text)"
state_set EBS_VOLUME_ID "$EBS_VOLUME_ID"
log "Data volume: $EBS_VOLUME_ID (${EBS_SIZE_GB} GiB $EBS_VOLUME_TYPE in $AZ) - waiting for available..."
awsc ec2 wait volume-available --volume-ids "$EBS_VOLUME_ID"

awsc ec2 attach-volume --volume-id "$EBS_VOLUME_ID" \
  --instance-id "$INSTANCE_ID" --device "$EBS_DEVICE_NAME" >/dev/null
awsc ec2 wait volume-in-use --volume-ids "$EBS_VOLUME_ID"
log "Data volume attached as $EBS_DEVICE_NAME (cloud-init will format and mount it at $EBS_DATA_DIR)"

# ---------------------------------------------------------------------------
# 7. Save state and print the summary
# ---------------------------------------------------------------------------
step "7/7 Provisioning complete"
state_set PROVISIONED 1
state_set PROVISIONED_AT "$(date -u +%FT%TZ)"

cat <<SUMMARY

Resources created (saved in $STATE_FILE):
  Region / AZ          : $AWS_REGION / $INSTANCE_AZ
  VPC                  : $VPC_ID ($VPC_CIDR)
  Public subnet        : $PUBLIC_SUBNET_ID ($PUBLIC_SUBNET_CIDR)  -> public route table $PUBLIC_ROUTE_TABLE_ID
  Private subnet       : $PRIVATE_SUBNET_ID ($PRIVATE_SUBNET_CIDR) -> private route table $PRIVATE_ROUTE_TABLE_ID (no IGW route)
  Internet Gateway     : $IGW_ID
  Security group       : $SG_ID
  EC2 instance         : $INSTANCE_ID ($INSTANCE_TYPE) at $PUBLIC_IP
  EBS data volume      : $EBS_VOLUME_ID (${EBS_SIZE_GB} GiB, $INSTANCE_AZ)
  S3 bucket            : $S3_BUCKET
  AMI                  : $AMI_ID

The instance is still running its first-boot setup (Docker install + EBS mount),
which usually takes 2-4 minutes. Next step:

  ./02-deploy-app.sh
SUMMARY
