#!/usr/bin/env bash
# restore.sh - inspect snapshots, safely verify one, or explicitly swap live EBS.
#
# Modes:
#   ./restore.sh --list
#   ./restore.sh --verify [--snapshot-id snap-...] [--dry-run]
#   ./restore.sh --replace-live --snapshot-id snap-... [--dry-run]
#
# --yes may skip the confirmation for verification only; live replacement
# always requires typing the exact word RESTORE.
#
# --verify delegates to the existing 04-restore-verify.sh. After explicit
# confirmation it creates a temporary volume, verifies the restored database,
# then removes that temporary volume; the live volume is not touched.
#
# --replace-live requires the exact confirmation word RESTORE. It stops EC2,
# attaches a new volume from the selected snapshot, and starts EC2 again. The
# original live volume is kept detached for rollback; it is never deleted.
# This operation causes downtime and will lose database writes newer than the
# selected snapshot. The restored volume and the kept original both incur cost.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/aws/lib.sh
source "$SCRIPT_DIR/lib.sh"

MODE="list"
SNAPSHOT_ID=""
AUTO_YES=0
DRY_RUN=0
MODE_SET=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --list)
      [[ "$MODE_SET" == "0" ]] || die "Choose only one mode: --list, --verify or --replace-live."
      MODE="list"; MODE_SET=1; shift ;;
    --verify)
      [[ "$MODE_SET" == "0" ]] || die "Choose only one mode: --list, --verify or --replace-live."
      MODE="verify"; MODE_SET=1; shift ;;
    --replace-live)
      [[ "$MODE_SET" == "0" ]] || die "Choose only one mode: --list, --verify or --replace-live."
      MODE="replace"; MODE_SET=1; shift ;;
    --snapshot-id)
      [[ $# -ge 2 ]] || die "--snapshot-id needs a value."
      SNAPSHOT_ID="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --yes) AUTO_YES=1; shift ;;
    -h|--help) sed -n '1,25p' "$0"; exit 0 ;;
    *) die "Unknown argument: $1 (use --list, --verify, --replace-live, --snapshot-id, --dry-run, --yes or --help)" ;;
  esac
done

if [[ "$MODE" == "replace" && "$AUTO_YES" == "1" ]]; then
  die "--yes cannot bypass confirmation for a live data-volume replacement; run interactively and type RESTORE."
fi

load_config
load_state
preflight_aws

if [[ "$MODE" == "list" ]]; then
  step "PlantRelay EBS snapshots (read-only)"
  awsc ec2 describe-snapshots --owner-ids self --filters "Name=tag:Project,Values=$PROJECT" \
    --query 'sort_by(Snapshots, &StartTime)[].[SnapshotId,State,VolumeId,VolumeSize,StartTime,Progress,Description]' \
    --output table
  exit 0
fi

require_cmd ssh
require_cmd curl
setup_ssh_opts
discover_infrastructure

if [[ -z "$SNAPSHOT_ID" ]]; then
  [[ -n "${LATEST_SNAPSHOT_ID:-}" ]] || die "No PlantRelay snapshot found. Run ./backup.sh first or pass --snapshot-id."
  SNAPSHOT_ID="$LATEST_SNAPSHOT_ID"
fi

snapshot_detail="$(awsc ec2 describe-snapshots --snapshot-ids "$SNAPSHOT_ID" \
  --query 'Snapshots[0].[SnapshotId,State,VolumeId,VolumeSize,Encrypted,StartTime,Tags[?Key==`Project`]|[0].Value,Tags[?Key==`Role`]|[0].Value]' \
  --output text 2>/dev/null || true)"
read -r found_id SNAPSHOT_STATE SNAPSHOT_SOURCE SNAPSHOT_SIZE SNAPSHOT_ENCRYPTED SNAPSHOT_TIME SNAPSHOT_PROJECT SNAPSHOT_ROLE <<<"$snapshot_detail"
[[ "$found_id" == "$SNAPSHOT_ID" ]] || die "Snapshot $SNAPSHOT_ID was not found or is not accessible."
[[ "$SNAPSHOT_STATE" == "completed" ]] || die "Snapshot $SNAPSHOT_ID is not completed (state: $SNAPSHOT_STATE)."
[[ "$SNAPSHOT_PROJECT" == "$PROJECT" && "$SNAPSHOT_ROLE" == "plantrelay-data" ]] \
  || die "Snapshot $SNAPSHOT_ID is not tagged as this project's PlantRelay data snapshot; refusing to use an unrelated snapshot."

if [[ "$MODE" == "verify" ]]; then
  [[ -n "${INSTANCE_ID:-}" && -n "${INSTANCE_AZ:-}" ]] || die "No existing PlantRelay instance/AZ found. Verification requires a running instance."
  [[ "$INSTANCE_STATE" == "running" ]] || die "EC2 instance $INSTANCE_ID is '$INSTANCE_STATE'; start it before verification."
  cat <<PLAN

Read-only live-data impact: none.
Verification plan:
  Snapshot       : $SNAPSHOT_ID ($SNAPSHOT_TIME, $SNAPSHOT_SIZE GiB)
  Source volume  : $SNAPSHOT_SOURCE
  Instance       : $INSTANCE_ID ($INSTANCE_AZ)
  Temporary EBS  : created from snapshot, attached for verification, and then
                   deleted by 04-restore-verify.sh after successful cleanup.
  Live volume    : $EBS_VOLUME_ID (not stopped, detached, or modified)
PLAN
  if (( DRY_RUN == 1 )); then
    printf '\nDry run complete: no volume was created or attached.\n'
    exit 0
  fi
  if (( AUTO_YES == 0 )); then
    confirm "Create a billable temporary EBS volume for verification, then delete that temporary volume after the checks?" \
      || die "Aborted by user. No AWS resources were changed."
  fi
  sync_discovered_state
  bash "$SCRIPT_DIR/04-restore-verify.sh" --snapshot-id "$SNAPSHOT_ID"
  exit 0
fi

# Live replacement path. Nothing is changed before the exact confirmation.
[[ -n "${INSTANCE_ID:-}" && -n "${INSTANCE_AZ:-}" ]] || die "No existing PlantRelay EC2 instance/AZ was found."
[[ -n "${EBS_VOLUME_ID:-}" ]] || die "No existing PlantRelay data volume was found."
[[ "$EBS_STATE" == "in-use" && "$EBS_ATTACHED_INSTANCE" == "$INSTANCE_ID" ]] \
  || die "Live data volume is not attached to $INSTANCE_ID; refusing an ambiguous swap."
[[ "$EBS_AZ" == "$INSTANCE_AZ" ]] || die "Live data volume and instance AZ do not match."
[[ "$EBS_ATTACHED_DEVICE" == "$EBS_DEVICE_NAME" ]] \
  || die "Live volume is attached as ${EBS_ATTACHED_DEVICE:-unknown}, not configured device $EBS_DEVICE_NAME."
[[ "$INSTANCE_STATE" == "running" || "$INSTANCE_STATE" == "stopped" ]] \
  || die "Instance is in state '${INSTANCE_STATE:-unknown}'; only running or stopped instances can be restored."

ORIGINAL_VOLUME_ID="$EBS_VOLUME_ID"
ORIGINAL_INSTANCE_STATE="$INSTANCE_STATE"
RESTORED_VOLUME_ID=""
OLD_DETACHED=0
NEW_ATTACHED=0

cat <<PLAN

LIVE RESTORE - DESTRUCTIVE TO CURRENT DATABASE CONTENTS
-------------------------------------------------------
Snapshot       : $SNAPSHOT_ID ($SNAPSHOT_TIME, $SNAPSHOT_SIZE GiB, encrypted=$SNAPSHOT_ENCRYPTED)
Snapshot source: $SNAPSHOT_SOURCE
Instance       : $INSTANCE_ID ($INSTANCE_AZ, currently $ORIGINAL_INSTANCE_STATE)
Current volume : $ORIGINAL_VOLUME_ID ($EBS_SIZE GiB, attached at $EBS_ATTACHED_DEVICE)
Restored volume: a new EBS volume from $SNAPSHOT_ID

The instance will be stopped and restarted. The new snapshot volume will
replace the current data disk. Database changes after the snapshot timestamp
will be lost from the active app. The original volume will be detached and
kept (not deleted) for rollback, and will remain billable. The new restored
volume is also billable. No S3 objects or existing snapshots will be deleted.
PLAN

if (( DRY_RUN == 1 )); then
  printf '\nDry run complete: no volume or instance state was changed.\n'
  exit 0
fi

printf '\nTo authorize the live disk swap, type exactly RESTORE: '
answer=""
read -r answer || true
[[ "$answer" == "RESTORE" ]] || die "Confirmation did not match. No AWS resources were changed."

rollback_original_volume() {
  warn "Attempting to put the original data volume back; the restored volume will be kept for inspection."
  local current_state=""
  current_state="$(awsc ec2 describe-instances --instance-ids "$INSTANCE_ID" \
    --query 'Reservations[0].Instances[0].State.Name' --output text 2>/dev/null || true)"
  if [[ "$current_state" == "running" ]]; then
    awsc ec2 stop-instances --instance-ids "$INSTANCE_ID" >/dev/null 2>&1 || true
    awsc ec2 wait instance-stopped --instance-ids "$INSTANCE_ID" >/dev/null 2>&1 || true
  fi
  if [[ "$NEW_ATTACHED" == "1" ]]; then
    awsc ec2 detach-volume --volume-id "$RESTORED_VOLUME_ID" >/dev/null 2>&1 || true
    awsc ec2 wait volume-available --volume-ids "$RESTORED_VOLUME_ID" >/dev/null 2>&1 || true
  fi
  if [[ "$OLD_DETACHED" == "1" ]]; then
    awsc ec2 attach-volume --volume-id "$ORIGINAL_VOLUME_ID" --instance-id "$INSTANCE_ID" \
      --device "$EBS_DEVICE_NAME" >/dev/null 2>&1 || true
    awsc ec2 wait volume-in-use --volume-ids "$ORIGINAL_VOLUME_ID" >/dev/null 2>&1 || true
  fi
  awsc ec2 start-instances --instance-ids "$INSTANCE_ID" >/dev/null 2>&1 || true
  awsc ec2 wait instance-running --instance-ids "$INSTANCE_ID" >/dev/null 2>&1 || true
  warn "Rollback was attempted. Verify EC2 and EBS attachment state in the AWS console before proceeding."
}

step "Creating a new volume from the selected snapshot"
RESTORED_VOLUME_ID="$(awsc ec2 create-volume --snapshot-id "$SNAPSHOT_ID" \
  --availability-zone "$INSTANCE_AZ" --volume-type "$EBS_VOLUME_TYPE" \
  --tag-specifications "ResourceType=volume,Tags=[{Key=Name,Value=$PROJECT-data-restored},{Key=Project,Value=$PROJECT},{Key=Role,Value=plantrelay-data}]" \
  --query VolumeId --output text)"
log "New restored volume: $RESTORED_VOLUME_ID (original volume remains untouched so far)."
if ! awsc ec2 wait volume-available --volume-ids "$RESTORED_VOLUME_ID"; then
  die "Restored volume did not become available. It was not attached; inspect and remove it manually if appropriate: $RESTORED_VOLUME_ID"
fi

if [[ "$ORIGINAL_INSTANCE_STATE" == "running" ]]; then
  step "Stopping EC2 before changing the attached data disk"
  if ! awsc ec2 stop-instances --instance-ids "$INSTANCE_ID" >/dev/null \
    || ! awsc ec2 wait instance-stopped --instance-ids "$INSTANCE_ID"; then
    die "Could not stop EC2. The original volume remains attached; newly created volume $RESTORED_VOLUME_ID was not deleted."
  fi
fi

step "Detaching the original data volume (keeping it for rollback)"
if ! awsc ec2 detach-volume --volume-id "$ORIGINAL_VOLUME_ID" >/dev/null \
  || ! awsc ec2 wait volume-available --volume-ids "$ORIGINAL_VOLUME_ID"; then
  rollback_original_volume
  die "Could not detach the original volume. The original volume was not deleted; inspect both volumes before retrying."
fi
OLD_DETACHED=1

step "Attaching the restored volume at $EBS_DEVICE_NAME"
if ! awsc ec2 attach-volume --volume-id "$RESTORED_VOLUME_ID" --instance-id "$INSTANCE_ID" \
  --device "$EBS_DEVICE_NAME" >/dev/null \
  || ! awsc ec2 wait volume-in-use --volume-ids "$RESTORED_VOLUME_ID"; then
  rollback_original_volume
  die "Could not attach the restored volume. The original volume rollback was attempted; verify the attachments in AWS."
fi
NEW_ATTACHED=1

# Update only local state after AWS confirms the restored volume is attached.
state_set EBS_PRE_RESTORE_VOLUME_ID "$ORIGINAL_VOLUME_ID"
state_set EBS_VOLUME_ID "$RESTORED_VOLUME_ID"
state_set RESTORE_SNAPSHOT_ID "$SNAPSHOT_ID"

step "Starting EC2 with the restored data volume"
if ! awsc ec2 start-instances --instance-ids "$INSTANCE_ID" >/dev/null \
  || ! awsc ec2 wait instance-running --instance-ids "$INSTANCE_ID" \
  || ! awsc ec2 wait instance-status-ok --instance-ids "$INSTANCE_ID"; then
  warn "The instance did not reach running/healthy status. Original volume $ORIGINAL_VOLUME_ID is kept detached; restored volume is $RESTORED_VOLUME_ID."
  die "Restore swap completed, but EC2 startup failed. Inspect EC2 and EBS in the console; do not delete either volume."
fi

PUBLIC_IP="$(refresh_public_ip)" || die "Instance started, but its public IP could not be refreshed. The active volume is $RESTORED_VOLUME_ID."
log "Instance restarted at $PUBLIC_IP. Waiting for the app health endpoint..."
health=""
deadline=$((SECONDS + 360))
while (( SECONDS < deadline )); do
  if health="$(curl -fsS --max-time 6 "http://$PUBLIC_IP/health" 2>/dev/null)"; then
    break
  fi
  sleep 4
done
if [[ -z "$health" ]]; then
  warn "The app did not become healthy within 6 minutes. Do not delete either volume."
  warn "Active restored volume: $RESTORED_VOLUME_ID; original rollback volume: $ORIGINAL_VOLUME_ID (detached)."
  die "Inspect cloud-init/container logs and EBS mounts before any further recovery action."
fi

cat <<SUMMARY

Live restore completed and the app health endpoint responded.

  Application           : http://$PUBLIC_IP/
  Health                : http://$PUBLIC_IP/health -> $health
  Active restored volume: $RESTORED_VOLUME_ID
  Kept rollback volume  : $ORIGINAL_VOLUME_ID (detached; billable; NOT deleted)
  Snapshot              : $SNAPSHOT_ID
  Local state           : $STATE_FILE updated to the restored volume

The old volume is intentionally retained. Verify the app and data before
manually deciding whether it is safe to remove that old volume.
SUMMARY
