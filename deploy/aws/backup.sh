#!/usr/bin/env bash
# backup.sh - create a local PostgreSQL dump and an EBS data-volume snapshot.
#
# The SQL dump is streamed over SSH into a private file outside the repository
# (default: ~/.plantrelay-aws/backups). The existing 03-snapshot.sh creates and
# records the EBS snapshot. Neither action deletes or replaces live data.
#
# Usage:
#   ./backup.sh                 # DB dump + crash-consistent EBS snapshot
#   ./backup.sh --quiesce       # also briefly stop DB during EBS snapshot
#   ./backup.sh --dry-run       # read-only plan
#   ./backup.sh --yes           # skip confirmation
#
# Override the local backup location with PLANTRELAY_BACKUP_DIR. The SQL dump
# contains application data; keep it private and copy it to secure storage.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/aws/lib.sh
source "$SCRIPT_DIR/lib.sh"

DRY_RUN=0
AUTO_YES=0
QUIESCE=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --yes) AUTO_YES=1 ;;
    --quiesce) QUIESCE=1 ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) die "Unknown argument: $arg (use --dry-run, --quiesce, --yes or --help)" ;;
  esac
done

load_config
load_state
preflight_aws
require_cmd ssh
require_cmd curl
require_cmd gzip
require_cmd mktemp
setup_ssh_opts

step "Read-only discovery of the database host and EBS data volume"
discover_infrastructure
[[ -n "${INSTANCE_ID:-}" ]] || die "No PlantRelay EC2 instance found. Run ./check-resources.sh first."
[[ "${INSTANCE_STATE:-}" == "running" ]] || die "EC2 instance $INSTANCE_ID is '${INSTANCE_STATE:-unknown}'. Start it before running a backup."
[[ -n "${EBS_VOLUME_ID:-}" ]] || die "No PlantRelay data volume found."
[[ "$EBS_STATE" == "in-use" && "$EBS_ATTACHED_INSTANCE" == "$INSTANCE_ID" ]] \
  || die "Data volume $EBS_VOLUME_ID is not attached to $INSTANCE_ID; refusing to snapshot an unexpected disk."
[[ "${INSTANCE_AZ:-}" == "$EBS_AZ" ]] || die "Instance and data volume are not in the same AZ."

PUBLIC_IP="${INSTANCE_PUBLIC_IP:-}"
[[ -n "$PUBLIC_IP" ]] || die "The running instance has no public IP."
BACKUP_DIR="${PLANTRELAY_BACKUP_DIR:-$HOME/.plantrelay-aws/backups}"
TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
BACKUP_FILE="$BACKUP_DIR/plantrelay-db-$TIMESTAMP.sql.gz"

cat <<PLAN

PlantRelay backup plan
----------------------
Instance        : $INSTANCE_ID ($PUBLIC_IP)
Database        : PostgreSQL dump streamed over SSH; the password is not read or printed
Local dump      : $BACKUP_FILE (private, outside the repository)
EBS volume      : $EBS_VOLUME_ID ($EBS_SIZE GiB, $EBS_AZ)
EBS snapshot    : created by 03-snapshot.sh; snapshot storage is billable
DB quiesce      : $([[ "$QUIESCE" == "1" ]] && printf 'yes (brief DB stop during snapshot)' || printf 'no (dump is consistent; EBS snapshot is crash-consistent)')

No existing DB dump, EBS volume or snapshot will be deleted or overwritten.
PLAN

if (( DRY_RUN == 1 )); then
  printf '\nDry run complete: no database files or AWS resources were changed.\n'
  exit 0
fi

if (( AUTO_YES == 0 )); then
  confirm "Create a private local database dump and a new billable EBS snapshot?" \
    || die "Aborted by user. No backup file or AWS snapshot was created."
fi

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR" 2>/dev/null || true
umask 077
TEMP_DUMP="$(mktemp "$BACKUP_DIR/.plantrelay-db-$TIMESTAMP.XXXXXX.sql.gz")"
cleanup_temp_dump() {
  [[ -n "${TEMP_DUMP:-}" && -f "$TEMP_DUMP" ]] && rm -f -- "$TEMP_DUMP"
}
trap cleanup_temp_dump EXIT

step "Streaming PostgreSQL dump to the local private backup file"
if ! ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" \
  "cd '$APP_REMOTE_DIR' && $REMOTE_COMPOSE exec -T db sh -lc 'exec pg_dump -U \"\$POSTGRES_USER\" \"\$POSTGRES_DB\"'" \
  | gzip -c >"$TEMP_DUMP"; then
  die "Database dump failed. The temporary file will be removed; no EBS snapshot was requested."
fi
if ! gzip -t "$TEMP_DUMP"; then
  die "Database dump was not a valid gzip stream. The temporary file will be removed."
fi
[[ -s "$TEMP_DUMP" ]] || die "Database dump is empty; refusing to keep an invalid backup."
mv -- "$TEMP_DUMP" "$BACKUP_FILE"
TEMP_DUMP=""
chmod 600 "$BACKUP_FILE" 2>/dev/null || true
DUMP_BYTES="$(wc -c <"$BACKUP_FILE" | tr -d '[:space:]')"
log "Database dump saved: $BACKUP_FILE ($DUMP_BYTES compressed bytes). No password or credentials were printed."

step "Creating the EBS snapshot with the existing snapshot script"
if (( QUIESCE == 1 )); then
  bash "$SCRIPT_DIR/03-snapshot.sh" --quiesce
else
  bash "$SCRIPT_DIR/03-snapshot.sh"
fi

cat <<SUMMARY

Backup complete.

  Database dump : $BACKUP_FILE
  EBS volume    : $EBS_VOLUME_ID
  Snapshot log  : $SNAPSHOT_LOG

The SQL dump is on this computer only. Store a protected copy somewhere
separate before relying on it as disaster recovery. The EBS snapshot is in AWS
and remains billable until you remove it yourself.
SUMMARY
