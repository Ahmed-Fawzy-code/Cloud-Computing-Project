#!/usr/bin/env bash
# shellcheck disable=SC2029  # intentional: see comments at the relevant lines
# 03-snapshot.sh - create an EBS snapshot of the PlantRelay data volume (R4, T5).
#
# Usage:
#   ./03-snapshot.sh              # snapshot while the app keeps running (crash-consistent)
#   ./03-snapshot.sh --quiesce    # briefly stop the db container first (cleaner snapshot)
#
# The snapshot ID is appended to deploy/aws/.snapshots.log so that
# 04-restore-verify.sh can pick the latest one and 99-teardown.sh can delete it.
#
# Snapshots of a 20 GiB volume with a small amount of data normally finish in
# a few minutes (only changed blocks are stored). Snapshot storage is billed
# per GB-month until the snapshot is deleted.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/aws/lib.sh
source "$SCRIPT_DIR/lib.sh"

QUIESCE=0
for arg in "$@"; do
  case "$arg" in
    --quiesce) QUIESCE=1 ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) die "Unknown argument: $arg (use --quiesce or --help)" ;;
  esac
done

load_config
load_state
preflight_aws
require_cmd ssh
require_cmd curl
setup_ssh_opts

[[ -n "${EBS_VOLUME_ID:-}" ]] || die "No EBS_VOLUME_ID in $STATE_FILE. Run ./01-provision.sh first."
[[ -n "${INSTANCE_ID:-}" ]] || die "No INSTANCE_ID in $STATE_FILE. Run ./01-provision.sh first."

TIMESTAMP="$(date -u +%Y%m%d-%H%M%S)"
DESCRIPTION="$PROJECT data volume snapshot $TIMESTAMP"

restart_db_after_quiesce() {
  if [[ "$QUIESCE" == "1" && -n "${PUBLIC_IP:-}" ]]; then
    log "Starting the db container again..."
    ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" \
      "cd '$APP_REMOTE_DIR' && $REMOTE_COMPOSE start db" || warn "Could not start db - check the instance."
    for _ in $(seq 1 30); do
      if curl -fsS --max-time 5 "http://$PUBLIC_IP/health" >/dev/null 2>&1; then
        log "Application is healthy again: http://$PUBLIC_IP/health"
        return 0
      fi
      sleep 2
    done
    warn "The application did not report healthy after restarting db - check 'docker compose ps' on the instance."
  fi
}

if [[ "$QUIESCE" == "1" ]]; then
  PUBLIC_IP="$(refresh_public_ip)" || die "The instance must be running to quiesce the database."
  log "Stopping the db container briefly for a consistent snapshot..."
  ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" \
    "cd '$APP_REMOTE_DIR' && $REMOTE_COMPOSE stop db"
  # Whatever happens next, bring the database back up before exiting.
  trap restart_db_after_quiesce EXIT
else
  warn "The database stays online during this snapshot (crash-consistent). Use --quiesce for a stopped-writer snapshot."
fi

step "Creating snapshot of volume $EBS_VOLUME_ID"
SNAPSHOT_ID="$(awsc ec2 create-snapshot \
  --volume-id "$EBS_VOLUME_ID" \
  --description "$DESCRIPTION" \
  --tag-specifications "ResourceType=snapshot,Tags=[{Key=Name,Value=$PROJECT-data-snapshot},{Key=Project,Value=$PROJECT},{Key=Role,Value=plantrelay-data}]" \
  --query SnapshotId --output text)"
log "Snapshot created: $SNAPSHOT_ID - waiting until completed (usually a few minutes)..."

awsc ec2 wait snapshot-completed --snapshot-ids "$SNAPSHOT_ID"

printf '%s %s %s\n' "$(date -u +%FT%TZ)" "$SNAPSHOT_ID" "$DESCRIPTION" >>"$SNAPSHOT_LOG"

awsc ec2 describe-snapshots --snapshot-ids "$SNAPSHOT_ID" \
  --query 'Snapshots[0].{SnapshotId:SnapshotId,State:State,VolumeId:VolumeId,VolumeSizeGiB:VolumeSize,StartTime:StartTime,Progress:Progress,Encrypted:Encrypted,Description:Description}' \
  --output table

cat <<SUMMARY

Snapshot $SNAPSHOT_ID is completed and recorded in $SNAPSHOT_LOG.

Verify restoration to a NEW volume (does not touch the live volume):
  ./04-restore-verify.sh --snapshot-id $SNAPSHOT_ID
SUMMARY
