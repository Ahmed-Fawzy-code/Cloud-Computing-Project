#!/usr/bin/env bash
# 99-teardown.sh - delete every AWS resource created by 01-provision.sh (R8 cleanup).
#
# Deletion order matters:
#   EC2 instance -> EBS volumes -> snapshots -> S3 bucket (all versions) ->
#   security group -> route tables -> subnets -> Internet Gateway -> VPC
#
# Usage:
#   ./99-teardown.sh          # shows what will be deleted and asks you to type "delete-plantrelay"
#   ./99-teardown.sh --yes    # skips the confirmation prompt
#
# This is irreversible. Snapshots and the S3 bucket (including every object
# version) are deleted. Make sure you have collected all evidence first.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/aws/lib.sh
source "$SCRIPT_DIR/lib.sh"

AUTO_YES=0
for arg in "$@"; do
  case "$arg" in
    --yes) AUTO_YES=1 ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) die "Unknown argument: $arg (use --yes or --help)" ;;
  esac
done

load_config
load_state
preflight_aws

if [[ ! -f "$STATE_FILE" ]]; then
  die "No state file at $STATE_FILE - nothing to tear down.
If resources still exist, delete them in the AWS Console (EC2, EBS, S3) or with the AWS CLI."
fi

ACCOUNT_ID="$(awsc sts get-caller-identity --query Account --output text)"
CANDIDATE_BUCKET="$PROJECT-photos-$ACCOUNT_ID-$AWS_REGION"

cat <<INVENTORY
Resources recorded in $STATE_FILE that will be deleted:
  EC2 instance          : ${INSTANCE_ID:-<none>}
  EBS data volume       : ${EBS_VOLUME_ID:-<none>}
  S3 bucket + all objects: ${S3_BUCKET:-$CANDIDATE_BUCKET}
  Security group        : ${SG_ID:-<none>}
  Public route table    : ${PUBLIC_ROUTE_TABLE_ID:-<none>}
  Private route table   : ${PRIVATE_ROUTE_TABLE_ID:-<none>}
  Public subnet         : ${PUBLIC_SUBNET_ID:-<none>}
  Private subnet        : ${PRIVATE_SUBNET_ID:-<none>}
  Internet Gateway      : ${IGW_ID:-<none>}
  VPC                   : ${VPC_ID:-<none>}
  Snapshots             : every snapshot tagged Project=$PROJECT and those in .snapshots.log
  Temporary restore volumes: any volume tagged Project=$PROJECT, Role=restore-verify
INVENTORY

if [[ "$AUTO_YES" != "1" ]]; then
  printf 'Type "delete-plantrelay" to delete these resources permanently: '
  read -r answer || true
  [[ "$answer" == "delete-plantrelay" ]] || die "Aborted by user. Nothing was deleted."
fi

# ---------------------------------------------------------------------------
step "1/9 Terminating the EC2 instance"
if [[ -n "${INSTANCE_ID:-}" ]]; then
  INSTANCE_STATE="$(awsc ec2 describe-instances --instance-ids "$INSTANCE_ID" \
    --query 'Reservations[0].Instances[0].State.Name' --output text 2>/dev/null || echo "not-found")"
  if [[ "$INSTANCE_STATE" == "not-found" ]]; then
    warn "Instance $INSTANCE_ID no longer exists - skipping."
  else
    awsc ec2 terminate-instances --instance-ids "$INSTANCE_ID" >/dev/null || warn "Could not terminate $INSTANCE_ID."
    log "Waiting for instance $INSTANCE_ID to terminate..."
    awsc ec2 wait instance-terminated --instance-ids "$INSTANCE_ID" || warn "Timed out waiting for termination - check the console."
    log "Instance terminated."
  fi
else
  log "No instance recorded - skipping."
fi

# ---------------------------------------------------------------------------
step "2/9 Deleting EBS volumes (data volume + temporary restore volumes)"
while IFS= read -r volume_id; do
  [[ -n "$volume_id" ]] || continue
  state="$(awsc ec2 describe-volumes --volume-ids "$volume_id" --query 'Volumes[0].State' --output text 2>/dev/null || echo "missing")"
  if [[ "$state" == "missing" ]]; then
    log "Volume $volume_id already deleted."
    continue
  fi
  if [[ "$state" != "available" ]]; then
    log "Waiting for volume $volume_id to become available (state: $state)..."
    awsc ec2 wait volume-available --volume-ids "$volume_id" || warn "Volume $volume_id is still $state."
  fi
  if awsc ec2 delete-volume --volume-id "$volume_id" 2>/dev/null; then
    log "Deleted volume $volume_id."
  else
    warn "Could not delete volume $volume_id - delete it manually (it is billable)."
  fi
done < <(
  {
    [[ -n "${EBS_VOLUME_ID:-}" ]] && printf '%s\n' "$EBS_VOLUME_ID"
    awsc ec2 describe-volumes --filters "Name=tag:Project,Values=$PROJECT" \
      --query 'Volumes[].VolumeId' --output text 2>/dev/null | tr '\t' '\n' || true
  } | sed '/^$/d' | sort -u
)

# ---------------------------------------------------------------------------
step "3/9 Deleting EBS snapshots"
while IFS= read -r snapshot_id; do
  [[ -n "$snapshot_id" ]] || continue
  if awsc ec2 delete-snapshot --snapshot-id "$snapshot_id" 2>/dev/null; then
    log "Deleted snapshot $snapshot_id."
  else
    warn "Could not delete snapshot $snapshot_id (already deleted?)."
  fi
done < <(
  {
    if [[ -f "$SNAPSHOT_LOG" ]]; then awk 'NF >= 2 { print $2 }' "$SNAPSHOT_LOG"; fi
    awsc ec2 describe-snapshots --owner-ids self --filters "Name=tag:Project,Values=$PROJECT" \
      --query 'Snapshots[].SnapshotId' --output text 2>/dev/null | tr '\t' '\n' || true
  } | sed '/^$/d' | sort -u
)

# ---------------------------------------------------------------------------
step "4/9 Emptying and deleting the S3 bucket (every version and delete marker)"
BUCKET_TO_DELETE="${S3_BUCKET:-$CANDIDATE_BUCKET}"
if awsc s3api head-bucket --bucket "$BUCKET_TO_DELETE" 2>/dev/null; then
  while :; do
    markers="$(awsc s3api list-object-versions --bucket "$BUCKET_TO_DELETE" --max-keys 500 \
      --query 'DeleteMarkers[].{Key:Key,VersionId:VersionId}' --output json 2>/dev/null || echo '[]')"
    if [[ "$markers" != "[]" && -n "$markers" ]]; then
      awsc s3api delete-objects --bucket "$BUCKET_TO_DELETE" \
        --delete "{\"Objects\": $markers, \"Quiet\": true}" >/dev/null
      continue
    fi
    versions="$(awsc s3api list-object-versions --bucket "$BUCKET_TO_DELETE" --max-keys 500 \
      --query 'Versions[].{Key:Key,VersionId:VersionId}' --output json 2>/dev/null || echo '[]')"
    if [[ "$versions" != "[]" && -n "$versions" ]]; then
      awsc s3api delete-objects --bucket "$BUCKET_TO_DELETE" \
        --delete "{\"Objects\": $versions, \"Quiet\": true}" >/dev/null
      continue
    fi
    break
  done
  if awsc s3api delete-bucket --bucket "$BUCKET_TO_DELETE" 2>/dev/null; then
    log "Deleted bucket $BUCKET_TO_DELETE."
  else
    warn "Could not delete bucket $BUCKET_TO_DELETE - delete it manually."
  fi
else
  log "Bucket $BUCKET_TO_DELETE does not exist (already deleted) - skipping."
fi

# ---------------------------------------------------------------------------
step "5/9 Deleting the security group"
if [[ -n "${SG_ID:-}" ]]; then
  sg_deleted=0
  for _ in $(seq 1 12); do
    if awsc ec2 delete-security-group --group-id "$SG_ID" 2>/dev/null; then
      sg_deleted=1
      break
    fi
    sleep 5
  done
  if [[ "$sg_deleted" == "1" ]]; then
    log "Deleted security group $SG_ID."
  else
    warn "Could not delete security group $SG_ID (still in use or already deleted)."
  fi
fi

# ---------------------------------------------------------------------------
step "6/9 Deleting route tables"
for rt_id in "${PUBLIC_ROUTE_TABLE_ID:-}" "${PRIVATE_ROUTE_TABLE_ID:-}"; do
  [[ -n "$rt_id" ]] || continue
  associations="$(awsc ec2 describe-route-tables --route-table-ids "$rt_id" \
    --query 'RouteTables[0].Associations[?!Main].AssociationId' --output text 2>/dev/null || true)"
  for assoc in $associations; do
    [[ "$assoc" == "None" ]] && continue
    awsc ec2 disassociate-route-table --association-id "$assoc" >/dev/null 2>&1 || true
  done
  if awsc ec2 delete-route-table --route-table-id "$rt_id" 2>/dev/null; then
    log "Deleted route table $rt_id."
  else
    warn "Could not delete route table $rt_id (already deleted?)."
  fi
done

# ---------------------------------------------------------------------------
step "7/9 Deleting subnets"
for subnet_id in "${PUBLIC_SUBNET_ID:-}" "${PRIVATE_SUBNET_ID:-}"; do
  [[ -n "$subnet_id" ]] || continue
  subnet_deleted=0
  for _ in $(seq 1 12); do
    if awsc ec2 delete-subnet --subnet-id "$subnet_id" 2>/dev/null; then
      subnet_deleted=1
      break
    fi
    sleep 5
  done
  if [[ "$subnet_deleted" == "1" ]]; then
    log "Deleted subnet $subnet_id."
  else
    warn "Could not delete subnet $subnet_id (already deleted or still has network interfaces)."
  fi
done

# ---------------------------------------------------------------------------
step "8/9 Detaching and deleting the Internet Gateway"
if [[ -n "${IGW_ID:-}" && -n "${VPC_ID:-}" ]]; then
  awsc ec2 detach-internet-gateway --internet-gateway-id "$IGW_ID" --vpc-id "$VPC_ID" >/dev/null 2>&1 || true
  if awsc ec2 delete-internet-gateway --internet-gateway-id "$IGW_ID" 2>/dev/null; then
    log "Deleted Internet Gateway $IGW_ID."
  else
    warn "Could not delete Internet Gateway $IGW_ID (already deleted?)."
  fi
fi

# ---------------------------------------------------------------------------
step "9/9 Deleting the VPC"
if [[ -n "${VPC_ID:-}" ]]; then
  vpc_deleted=0
  for _ in $(seq 1 12); do
    if awsc ec2 delete-vpc --vpc-id "$VPC_ID" 2>/dev/null; then
      vpc_deleted=1
      break
    fi
    sleep 5
  done
  if [[ "$vpc_deleted" == "1" ]]; then
    log "Deleted VPC $VPC_ID."
  else
    warn "Could not delete VPC $VPC_ID. Check for leftover resources in the VPC (network interfaces, default security group) and delete them, then run 'aws ec2 delete-vpc --vpc-id $VPC_ID'."
  fi
fi

# ---------------------------------------------------------------------------
step "Teardown finished"
if [[ "${vpc_deleted:-0}" == "1" || -z "${VPC_ID:-}" ]]; then
  rm -f "$STATE_FILE" "$SNAPSHOT_LOG" "$SCRIPT_DIR/.known_hosts"
  log "Removed local state files ($STATE_FILE)."
else
  warn "Some resources may remain. State file $STATE_FILE was kept so you can re-run this script."
fi

cat <<'NOTE'

Cleanup checklist - also verify manually:
  [ ] EC2 console -> Instances: no running/stopped PlantRelay instance
  [ ] EC2 console -> Volumes: no PlantRelay volumes (available or in-use)
  [ ] EC2 console -> Snapshots: no PlantRelay snapshots
  [ ] EC2 console -> Security groups / VPCs: PlantRelay VPC removed
  [ ] S3 console: the PlantRelay bucket is gone
  [ ] Learner Lab -> click "End Lab" when the session is over (resets the lab account)
NOTE
