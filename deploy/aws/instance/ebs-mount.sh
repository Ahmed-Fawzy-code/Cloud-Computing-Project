#!/usr/bin/env bash
# Format (first boot only) and mount the PlantRelay EBS data volume.
#
# Run as root on the EC2 instance. Idempotent: safe to run again at any time.
# The first-boot cloud-init script installs this file as
# /usr/local/sbin/plantrelay-ebs-mount and runs it once.
#
# What it does:
#   1. Finds the attached data disk (the whole disk that is not the root disk).
#   2. Creates an ext4 filesystem on it if it has none yet.
#   3. Adds an /etc/fstab entry by filesystem UUID, so the volume is mounted
#      automatically after every reboot and after a snapshot restore.
#   4. Creates the postgres/ and uploads/ folders with the exact owner UIDs
#      that the containers expect.
set -euo pipefail

DATA_DIR="/mnt/plantrelay-data"
POSTGRES_UID=70      # "postgres" user inside postgres:16-alpine
POSTGRES_GID=70
APP_UID=1001         # "app" user inside the PlantRelay runtime image
APP_GID=1001
# 01-provision.sh attaches the data volume after the instance passes its EC2
# status checks (often 3-5 minutes after launch), so wait long enough for the
# attach instead of failing on the first boot.
WAIT_SECONDS="${EBS_WAIT_SECONDS:-600}"

# --- 1. Locate the data disk ------------------------------------------------
ROOT_SOURCE="$(findmnt -no SOURCE /)"
ROOT_DISK_NAME="$(lsblk -no PKNAME "$ROOT_SOURCE" | head -n 1 || true)"
if [[ -z "$ROOT_DISK_NAME" ]]; then
  # Root filesystem sits directly on a whole disk (no partition table).
  ROOT_DISK_NAME="$(basename "$ROOT_SOURCE")"
fi

DEVICE=""
for ((i = 0; i < WAIT_SECONDS; i += 2)); do
  while read -r disk; do
    [[ -n "$disk" ]] || continue
    if [[ "$(basename "$disk")" != "$ROOT_DISK_NAME" ]]; then
      DEVICE="$disk"
      break
    fi
  done < <(lsblk -dpno NAME,TYPE | awk '$2 == "disk" { print $1 }')
  [[ -n "$DEVICE" ]] && break
  sleep 2
done

if [[ -z "$DEVICE" ]]; then
  echo "[ebs-mount] ERROR: no data disk found after ${WAIT_SECONDS}s." >&2
  echo "[ebs-mount] Attach the EBS volume to this instance (device /dev/sdf) and run again." >&2
  exit 1
fi
echo "[ebs-mount] data device: $DEVICE"

# --- 2. Create a filesystem on first use only -------------------------------
if ! blkid "$DEVICE" >/dev/null 2>&1; then
  echo "[ebs-mount] no filesystem found - creating ext4 on $DEVICE (one-time)"
  mkfs.ext4 -L plantrelay-data -q "$DEVICE"
fi

UUID="$(blkid -s UUID -o value "$DEVICE")"
if [[ -z "$UUID" ]]; then
  echo "[ebs-mount] ERROR: could not read the filesystem UUID of $DEVICE" >&2
  exit 1
fi

# --- 3. Mount and persist in /etc/fstab -------------------------------------
mkdir -p "$DATA_DIR"

# Mount by UUID: NVMe device names can change between boots, and a volume
# restored from a snapshot keeps the same filesystem UUID.
if ! grep -q "UUID=$UUID" /etc/fstab; then
  echo "UUID=$UUID $DATA_DIR ext4 defaults,nofail 0 2" >> /etc/fstab
  echo "[ebs-mount] added /etc/fstab entry for UUID=$UUID"
fi

if ! mountpoint -q "$DATA_DIR"; then
  mount "$DATA_DIR"
fi
echo "[ebs-mount] mounted $DATA_DIR ($(findmnt -no SOURCE,FSTYPE "$DATA_DIR"))"

# --- 4. Application directories and ownership -------------------------------
mkdir -p "$DATA_DIR/postgres" "$DATA_DIR/uploads"
chown "$POSTGRES_UID:$POSTGRES_GID" "$DATA_DIR/postgres"
chmod 700 "$DATA_DIR/postgres"
chown "$APP_UID:$APP_GID" "$DATA_DIR/uploads"
chmod 750 "$DATA_DIR/uploads"
echo "[ebs-mount] data directories ready under $DATA_DIR"
