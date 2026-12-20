#!/usr/bin/env bash
# shellcheck disable=SC2029  # intentional: see comments at the relevant lines
# 04-restore-verify.sh - restore the latest EBS snapshot to a NEW volume and
# verify that the PlantRelay data is intact (R4, T5).
#
# What it does (the live volume and running containers are NOT touched):
#   1. Creates a new EBS volume from the snapshot in the instance's AZ.
#   2. Attaches it to the instance as a temporary third disk (/dev/sdg).
#   3. Mounts it at /mnt/plantrelay-restore and lists the postgres/ and uploads/ folders.
#   4. Starts a temporary postgres:16-alpine container on the restored data and
#      runs read-only row-count queries (plants, care_logs, plants with photos).
#   5. Unmounts, detaches and (by default) deletes the temporary volume.
#
# Usage:
#   ./04-restore-verify.sh                              # latest snapshot from .snapshots.log
#   ./04-restore-verify.sh --snapshot-id snap-0123...   # a specific snapshot
#   ./04-restore-verify.sh --keep-volume                # keep the restored volume (for a manual swap)
#
# The output of a successful run is suitable as T5 evidence; 05-collect-evidence.sh
# also stores a copy under evidence/aws/.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/aws/lib.sh
source "$SCRIPT_DIR/lib.sh"

SNAPSHOT_ID=""
KEEP_VOLUME=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --snapshot-id)
      [[ $# -ge 2 ]] || die "--snapshot-id needs a value"
      SNAPSHOT_ID="$2"; shift 2 ;;
    --keep-volume) KEEP_VOLUME=1; shift ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) die "Unknown argument: $1 (use --snapshot-id, --keep-volume or --help)" ;;
  esac
done

load_config
load_state
preflight_aws
require_cmd ssh
setup_ssh_opts

[[ -n "${INSTANCE_ID:-}" ]] || die "No INSTANCE_ID in $STATE_FILE. Run ./01-provision.sh first."
[[ -n "${INSTANCE_AZ:-}" ]] || die "No INSTANCE_AZ in $STATE_FILE. Run ./01-provision.sh first."

if [[ -z "$SNAPSHOT_ID" ]]; then
  [[ -f "$SNAPSHOT_LOG" ]] || die "No snapshot log at $SNAPSHOT_LOG. Run ./03-snapshot.sh first or pass --snapshot-id."
  SNAPSHOT_ID="$(awk 'NF >= 2 { id = $2 } END { print id }' "$SNAPSHOT_LOG")"
  [[ -n "$SNAPSHOT_ID" ]] || die "No snapshot ID found in $SNAPSHOT_LOG. Run ./03-snapshot.sh first."
fi

PUBLIC_IP="$(refresh_public_ip)" || die "The instance must be running for the restore verification (SSH is needed)."

step "1/5 Checking snapshot $SNAPSHOT_ID"
SNAPSHOT_STATE="$(awsc ec2 describe-snapshots --snapshot-ids "$SNAPSHOT_ID" \
  --query 'Snapshots[0].State' --output text 2>/dev/null || true)"
[[ "$SNAPSHOT_STATE" == "completed" ]] || die "Snapshot $SNAPSHOT_ID is not in state 'completed' (got: ${SNAPSHOT_STATE:-not found})."

# Read the database user/name from the instance's .env (never printed).
DB_USER="$(ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" \
  "grep '^POSTGRES_USER=' '$APP_REMOTE_DIR/.env' | cut -d= -f2" 2>/dev/null || true)"
DB_NAME="$(ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" \
  "grep '^POSTGRES_DB=' '$APP_REMOTE_DIR/.env' | cut -d= -f2" 2>/dev/null || true)"
DB_USER="${DB_USER:-plantrelay}"
DB_NAME="${DB_NAME:-plantrelay}"
log "Snapshot is completed. Database identifiers for the check: user=$DB_USER db=$DB_NAME"

RESTORED_VOLUME_ID=""
cleanup_restored_volume() {
  if [[ "$KEEP_VOLUME" != "1" && -n "$RESTORED_VOLUME_ID" ]]; then
    log "Removing the temporary restored volume $RESTORED_VOLUME_ID..."
    awsc ec2 detach-volume --volume-id "$RESTORED_VOLUME_ID" >/dev/null 2>&1 || true
    awsc ec2 wait volume-available --volume-ids "$RESTORED_VOLUME_ID" 2>/dev/null || sleep 10
    if awsc ec2 delete-volume --volume-id "$RESTORED_VOLUME_ID" >/dev/null 2>&1; then
      log "Temporary restored volume deleted."
    else
      warn "Could not delete $RESTORED_VOLUME_ID - delete it manually (it is billable)."
    fi
  fi
}
trap cleanup_restored_volume EXIT

step "2/5 Creating a new volume from the snapshot in $INSTANCE_AZ"
RESTORED_VOLUME_ID="$(awsc ec2 create-volume \
  --snapshot-id "$SNAPSHOT_ID" \
  --availability-zone "$INSTANCE_AZ" \
  --volume-type "$EBS_VOLUME_TYPE" \
  --tag-specifications "ResourceType=volume,Tags=[{Key=Name,Value=$PROJECT-restore-verify},{Key=Project,Value=$PROJECT},{Key=Role,Value=restore-verify}]" \
  --query VolumeId --output text)"
log "Restored volume: $RESTORED_VOLUME_ID - waiting for available..."
awsc ec2 wait volume-available --volume-ids "$RESTORED_VOLUME_ID"

step "3/5 Attaching the restored volume to $INSTANCE_ID as /dev/sdg"
awsc ec2 attach-volume --volume-id "$RESTORED_VOLUME_ID" \
  --instance-id "$INSTANCE_ID" --device /dev/sdg >/dev/null
awsc ec2 wait volume-in-use --volume-ids "$RESTORED_VOLUME_ID"
log "Attached. Waiting for the disk to appear inside the instance..."

step "4/5 Mounting the restored volume and verifying the data"
verify_output=""
if ! verify_output="$(ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" \
  "DB_USER='$DB_USER' DB_NAME='$DB_NAME' bash -s" <<'REMOTE'
set -euo pipefail
RESTORE_MOUNT=/mnt/plantrelay-restore

# Find the third disk: neither the root disk nor the live data disk.
ROOT_SOURCE="$(findmnt -no SOURCE /)"
ROOT_DISK="$(lsblk -no PKNAME "$ROOT_SOURCE" | head -n 1 || true)"
[ -n "$ROOT_DISK" ] || ROOT_DISK="$(basename "$ROOT_SOURCE")"
DATA_SOURCE="$(findmnt -no SOURCE /mnt/plantrelay-data)"
DATA_DISK="$(lsblk -no PKNAME "$DATA_SOURCE" | head -n 1 || true)"
[ -n "$DATA_DISK" ] || DATA_DISK="$(basename "$DATA_SOURCE")"

DEV=""
for _ in $(seq 1 30); do
  for candidate in $(lsblk -dpno NAME,TYPE | awk '$2 == "disk" { print $1 }'); do
    base="$(basename "$candidate")"
    if [ "$base" != "$ROOT_DISK" ] && [ "$base" != "$DATA_DISK" ]; then
      DEV="$candidate"
      break
    fi
  done
  [ -n "$DEV" ] && break
  sleep 2
done
[ -n "$DEV" ] || { echo "ERROR: restored volume device did not appear inside the instance"; exit 1; }
echo "Restored device inside the instance : $DEV"
echo "Filesystem on restored device      : $(sudo blkid "$DEV" || true)"

sudo mkdir -p "$RESTORE_MOUNT"
sudo mount "$DEV" "$RESTORE_MOUNT"

CHECK_CONTAINER=plantrelay-restore-check
cleanup_remote() {
  docker rm -f "$CHECK_CONTAINER" >/dev/null 2>&1 || true
  sudo umount "$RESTORE_MOUNT" 2>/dev/null || true
}
trap cleanup_remote EXIT

echo
echo "--- Top-level contents of the restored volume ---"
ls -la "$RESTORE_MOUNT"
echo
echo "--- postgres/ data directory (first 12 entries) ---"
sudo ls -la "$RESTORE_MOUNT/postgres" | head -n 12
echo "PostgreSQL catalog version (PG_VERSION): $(sudo cat "$RESTORE_MOUNT/postgres/PG_VERSION")"
echo
echo "--- uploads/ directory ---"
sudo ls -la "$RESTORE_MOUNT/uploads" | head -n 12
echo "Files under uploads/: $(sudo find "$RESTORE_MOUNT/uploads" -type f | wc -l)"

echo
echo "--- Starting a temporary postgres:16-alpine container on the restored data ---"
docker run -d --name "$CHECK_CONTAINER" \
  -v "$RESTORE_MOUNT/postgres:/var/lib/postgresql/data" \
  postgres:16-alpine >/dev/null

ready=0
for _ in $(seq 1 45); do
  if docker exec "$CHECK_CONTAINER" pg_isready -U "$DB_USER" -d "$DB_NAME" >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 2
done
if [ "$ready" != "1" ]; then
  echo "ERROR: the restored PostgreSQL did not become ready. Container log:"
  docker logs --tail 25 "$CHECK_CONTAINER" || true
  exit 1
fi

echo "Row counts read from the restored volume:"
docker exec "$CHECK_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -tAc \
  "SELECT 'plants=' || count(*) FROM plants;"
docker exec "$CHECK_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -tAc \
  "SELECT 'care_logs=' || count(*) FROM care_logs;"
docker exec "$CHECK_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -tAc \
  "SELECT 'plants_with_photo=' || count(*) FROM plants WHERE photo_key IS NOT NULL;"
docker exec "$CHECK_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -tAc \
  "SELECT 'latest_plant=' || name FROM plants ORDER BY id DESC LIMIT 1;"

docker rm -f "$CHECK_CONTAINER" >/dev/null
sudo umount "$RESTORE_MOUNT"
trap - EXIT
echo
echo "RESTORE VERIFICATION PASSED"
REMOTE
)"; then
  printf '%s\n' "$verify_output"
  die "Restore verification FAILED - see the output above."
fi
printf '%s\n' "$verify_output"
[[ "$verify_output" == *"RESTORE VERIFICATION PASSED"* ]] || die "Restore verification did not report success."

step "5/5 Done"
if [[ "$KEEP_VOLUME" == "1" ]]; then
  cat <<KEEP

The restored volume $RESTORED_VOLUME_ID was kept (--keep-volume). It is still
attached as /dev/sdg and is billable - remember to delete it when finished.

Manual disaster recovery swap (only if you really need to replace the live data):
  1. aws ec2 stop-instances --instance-ids $INSTANCE_ID
  2. aws ec2 detach-volume --volume-id ${EBS_VOLUME_ID:-<live-data-volume>}
  3. aws ec2 attach-volume --volume-id $RESTORED_VOLUME_ID --instance-id $INSTANCE_ID --device $EBS_DEVICE_NAME
  4. aws ec2 start-instances --instance-ids $INSTANCE_ID
  The restored filesystem keeps the same UUID, so the /etc/fstab entry mounts it
  automatically and the containers restart with "restart: unless-stopped".
  The public IP changes after a stop/start - refresh it with ./02-deploy-app.sh.
KEEP
else
  log "Restore verified on a separate volume; the temporary volume was removed. The live volume was never modified."
fi
