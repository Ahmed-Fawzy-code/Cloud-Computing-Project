#!/usr/bin/env bash
# check-resources.sh - read-only inventory of the PlantRelay AWS deployment.
#
# It validates every resource recorded in .state.env, looks up tagged resources
# that are missing from the state file, and reports what exists, what is
# missing and what differs from config.env. It NEVER creates, changes or
# deletes AWS resources, and it never prints secrets.
#
# Usage:
#   ./check-resources.sh              # read-only inventory report
#   ./check-resources.sh --photos     # also check S3 photo access (uses SSH)
#   ./check-resources.sh --sync-state # also update local .state.env with the
#                                     # discovered IDs (local file only)
#   ./check-resources.sh --help
#
# Exit codes: 0 = all managed resources present and healthy, 1 = missing
# resources or mismatches found (run ./deploy.sh to repair/redeploy).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/aws/lib.sh
source "$SCRIPT_DIR/lib.sh"

SYNC_STATE=0
CHECK_PHOTOS=0
for arg in "$@"; do
  case "$arg" in
    --sync-state) SYNC_STATE=1 ;;
    --photos) CHECK_PHOTOS=1 ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) die "Unknown argument: $arg (use --sync-state, --photos or --help)" ;;
  esac
done

load_config
load_state
preflight_aws
discover_infrastructure

PROBLEMS=0
MISMATCHES=()
MISSING_COUNT=0

line() { printf '  [%-4s] %-22s %s\n' "$1" "$2" "$3"; }
ok()   { line "OK"   "$1" "$2"; }
info() { line "INFO" "$1" "$2"; }
warn_item() { line "WARN" "$1" "$2"; }
miss() {
  line "MISS" "$1" "$2"
  MISSING_COUNT=$((MISSING_COUNT + 1))
  PROBLEMS=$((PROBLEMS + 1))
}
mismatch() {
  line "FAIL" "$1" "$2"
  MISMATCHES+=("$1: $2")
  PROBLEMS=$((PROBLEMS + 1))
}
section() { printf '\n%s\n' "$1"; }
for duplicate in "${DUPLICATE_WARNINGS[@]}"; do
  mismatch "Duplicate resources" "$duplicate"
done

CALLER_ARN="$(awsc sts get-caller-identity --query Arn --output text 2>/dev/null || true)"

cat <<HEADER

PlantRelay AWS resource inventory (read-only)
=============================================
Account        : ${ACCOUNT_ID:-unknown}
Caller         : ${CALLER_ARN:-unknown}
Region / AZ    : $AWS_REGION / ${AZ:-$AWS_REGION$AZ_SUFFIX}
Project tag    : $PROJECT
State file     : $STATE_FILE
Config file    : $CONFIG_FILE
HEADER

# ---------------------------------------------------------------------------
# Networking
# ---------------------------------------------------------------------------
section "Networking"
if [[ -n "${VPC_ID:-}" ]]; then
  VPC_CIDR_ACTUAL="$(awsc ec2 describe-vpcs --vpc-ids "$VPC_ID" \
    --query 'Vpcs[0].CidrBlock' --output text 2>/dev/null || true)"
  ok "VPC" "$VPC_ID ($VPC_CIDR_ACTUAL)"
  if [[ -n "${VPC_CIDR:-}" && "$VPC_CIDR_ACTUAL" != "$VPC_CIDR" ]]; then
    mismatch "VPC" "CIDR $VPC_CIDR_ACTUAL differs from config.env VPC_CIDR=$VPC_CIDR (not changed automatically)"
  fi
else
  miss "VPC" "not found (tag Project=$PROJECT)"
fi

if [[ -n "${PUBLIC_SUBNET_ID:-}" ]]; then
  if [[ "${PUBLIC_SUBNET_CIDR_ACTUAL:-}" == "${PUBLIC_SUBNET_CIDR:-}" ]]; then
    ok "Public subnet" "$PUBLIC_SUBNET_ID ($PUBLIC_SUBNET_CIDR_ACTUAL, $PUBLIC_SUBNET_AZ, auto-assign public IP: $PUBLIC_SUBNET_MAP_PUBLIC)"
  else
    mismatch "Public subnet" "$PUBLIC_SUBNET_ID has CIDR ${PUBLIC_SUBNET_CIDR_ACTUAL:-?} but config.env expects $PUBLIC_SUBNET_CIDR (not changed automatically)"
  fi
  if [[ "${PUBLIC_SUBNET_MAP_PUBLIC:-}" != "True" ]]; then
    mismatch "Public subnet" "MapPublicIpOnLaunch is '${PUBLIC_SUBNET_MAP_PUBLIC:-unknown}' (review and correct this setting before deploying)"
  fi
else
  miss "Public subnet" "not found"
fi

if [[ -n "${PRIVATE_SUBNET_ID:-}" ]]; then
  if [[ "${PRIVATE_SUBNET_CIDR_ACTUAL:-}" == "${PRIVATE_SUBNET_CIDR:-}" ]]; then
    ok "Private subnet" "$PRIVATE_SUBNET_ID ($PRIVATE_SUBNET_CIDR_ACTUAL, $PRIVATE_SUBNET_AZ)"
  else
    mismatch "Private subnet" "$PRIVATE_SUBNET_ID has CIDR ${PRIVATE_SUBNET_CIDR_ACTUAL:-?} but config.env expects $PRIVATE_SUBNET_CIDR (not changed automatically)"
  fi
else
  miss "Private subnet" "not found"
fi

if [[ -n "${IGW_ID:-}" ]]; then
  if [[ "${IGW_ATTACHED:-0}" == "1" ]]; then
    ok "Internet gateway" "$IGW_ID attached to $VPC_ID"
  else
    mismatch "Internet gateway" "$IGW_ID exists but is not attached to $VPC_ID (review and attach it deliberately before deploying)"
  fi
else
  miss "Internet gateway" "not found"
fi

if [[ -n "${PUBLIC_ROUTE_TABLE_ID:-}" ]]; then
  if [[ "${PUBLIC_RT_HAS_IGW:-0}" == "1" && "${PUBLIC_RT_ASSOCIATED:-0}" == "1" ]]; then
    ok "Public route table" "$PUBLIC_ROUTE_TABLE_ID 0.0.0.0/0 -> $PUBLIC_RT_GATEWAY, associated with $PUBLIC_SUBNET_ID"
  else
    detail="0.0.0.0/0 gateway: ${PUBLIC_RT_GATEWAY:-none}; associated with public subnet: ${PUBLIC_RT_ASSOCIATED:-0}"
    mismatch "Public route table" "$PUBLIC_ROUTE_TABLE_ID $detail (review and correct it before deploying)"
  fi
else
  miss "Public route table" "not found"
fi

if [[ -n "${PRIVATE_ROUTE_TABLE_ID:-}" ]]; then
  if [[ "${PRIVATE_RT_ASSOCIATED:-0}" == "1" && "${PRIVATE_RT_DEFAULT_ROUTES:-0}" == "0" ]]; then
    ok "Private route table" "$PRIVATE_ROUTE_TABLE_ID local route only (no Internet route), associated with $PRIVATE_SUBNET_ID"
  else
    detail="associated with private subnet: ${PRIVATE_RT_ASSOCIATED:-0}; 0.0.0.0/0 routes: ${PRIVATE_RT_DEFAULT_ROUTES:-?}"
    mismatch "Private route table" "$PRIVATE_ROUTE_TABLE_ID $detail (expected local route only; review manually)"
  fi
else
  miss "Private route table" "not found"
fi

if [[ -n "${SG_ID:-}" ]]; then
  sg_parts=()
  if [[ "${SG_ALLOWS_HTTP:-0}" == "1" ]]; then
    sg_parts+=("HTTP 80 from 0.0.0.0/0")
  else
    sg_parts+=("HTTP 80 NOT open")
  fi
  sg_parts+=("SSH 22 from ${SG_SSH_CIDRS:-none}")
  if [[ "${SG_HAS_DB_RULE:-0}" == "1" ]]; then
    sg_parts+=("DATABASE PORT RULE PRESENT")
  else
    sg_parts+=("no DB port rule")
  fi
  if [[ "${SG_ALLOWS_HTTP:-0}" == "1" && "${SG_HAS_DB_RULE:-0}" == "0" ]]; then
    ok "Security group" "$SG_ID (${sg_parts[*]})"
  else
    mismatch "Security group" "$SG_ID (${sg_parts[*]})"
  fi
  if [[ -n "${SG_ALL_TRAFFIC_CIDRS:-}" ]]; then
    mismatch "Security group" "$SG_ID allows ALL traffic from $SG_ALL_TRAFFIC_CIDRS (remove that rule manually)"
  fi
  if [[ -n "${SSH_CIDR:-}" && "${SG_SSH_CIDRS:-}" != "$SSH_CIDR" ]]; then
    warn_item "Security group" "SSH rules (${SG_SSH_CIDRS:-none}) differ from config.env SSH_CIDR=$SSH_CIDR"
  fi
else
  miss "Security group" "not found"
fi

# ---------------------------------------------------------------------------
# Compute and storage
# ---------------------------------------------------------------------------
section "Compute and storage"
if [[ -n "${INSTANCE_ID:-}" ]]; then
  iam_ok=0
  [[ "$INSTANCE_IAM_PROFILE" == *"/$IAM_INSTANCE_PROFILE" ]] && iam_ok=1
  if [[ "${INSTANCE_STATE:-}" == "running" ]]; then
    ok "EC2 instance" "$INSTANCE_ID running at ${INSTANCE_PUBLIC_IP:-no public IP} (${INSTANCE_AZ:-?}, profile ${INSTANCE_IAM_PROFILE:-none})"
  elif [[ "${INSTANCE_STATE:-}" == "stopped" || "${INSTANCE_STATE:-}" == "stopping" ]]; then
    info "EC2 instance" "$INSTANCE_ID is ${INSTANCE_STATE} (deploy.sh / reconnect.ps1 will start it; public IP changes on start)"
  else
    info "EC2 instance" "$INSTANCE_ID is ${INSTANCE_STATE:-unknown}"
  fi
  if [[ "$iam_ok" != "1" ]]; then
    mismatch "EC2 instance" "instance profile '${INSTANCE_IAM_PROFILE:-none}' does not match config.env IAM_INSTANCE_PROFILE=$IAM_INSTANCE_PROFILE"
  fi
  if [[ -n "${INSTANCE_AZ:-}" && -n "${AZ:-}" && "$INSTANCE_AZ" != "$AZ" ]]; then
    warn_item "EC2 instance" "instance AZ $INSTANCE_AZ differs from planned AZ $AZ"
  fi
else
  miss "EC2 instance" "not found (tag Project=$PROJECT, non-terminated)"
fi

if [[ -n "${EBS_VOLUME_ID:-}" ]]; then
  # Discovery replaces EBS_ENCRYPTED with AWS's actual value. Read the
  # configured value from config.env for a meaningful comparison.
  enc_actual="$(printf '%s' "$EBS_ENCRYPTED" | tr '[:upper:]' '[:lower:]')"
  enc_cfg="$(grep -m1 '^EBS_ENCRYPTED=' "$CONFIG_FILE" 2>/dev/null | cut -d= -f2- | tr '[:upper:]' '[:lower:]' || true)"
  enc_cfg="${enc_cfg:-true}"
  ebs_problems=()
  [[ "$EBS_STATE" == "in-use" || "$EBS_STATE" == "available" ]] || ebs_problems+=("state=$EBS_STATE")
  [[ -n "${INSTANCE_ID:-}" && "$EBS_ATTACHED_INSTANCE" == "$INSTANCE_ID" ]] || ebs_problems+=("attached to ${EBS_ATTACHED_INSTANCE:-nothing} (expected $INSTANCE_ID)")
  [[ "$EBS_ATTACHED_DEVICE" == "$EBS_DEVICE_NAME" ]] || ebs_problems+=("device ${EBS_ATTACHED_DEVICE:-none} (expected $EBS_DEVICE_NAME)")
  [[ "$EBS_SIZE" == "$EBS_SIZE_GB" ]] || ebs_problems+=("size ${EBS_SIZE} GiB (config $EBS_SIZE_GB)")
  [[ "$EBS_TYPE" == "$EBS_VOLUME_TYPE" ]] || ebs_problems+=("type $EBS_TYPE (config $EBS_VOLUME_TYPE)")
  [[ "$enc_actual" == "$enc_cfg" ]] || ebs_problems+=("encrypted=$EBS_ENCRYPTED (config $enc_cfg)")
  if [[ -n "${INSTANCE_AZ:-}" && "$EBS_AZ" != "$INSTANCE_AZ" ]]; then
    ebs_problems+=("AZ $EBS_AZ (instance AZ $INSTANCE_AZ)")
  fi
  if (( ${#ebs_problems[@]} == 0 )); then
    ok "EBS data volume" "$EBS_VOLUME_ID $EBS_SIZE GiB $EBS_TYPE encrypted=$EBS_ENCRYPTED attached to $EBS_ATTACHED_INSTANCE as $EBS_ATTACHED_DEVICE ($EBS_AZ)"
  elif [[ "$EBS_STATE" == "available" && "$EBS_ATTACHED_INSTANCE" == "" ]]; then
    mismatch "EBS data volume" "$EBS_VOLUME_ID is available (not attached) - attach it to $INSTANCE_ID after confirming the volume/device mapping"
  else
    mismatch "EBS data volume" "$EBS_VOLUME_ID ${ebs_problems[*]}"
  fi
else
  miss "EBS data volume" "not found (tag Project=$PROJECT, Role=plantrelay-data)"
fi

if (( ${SNAPSHOT_COUNT:-0} > 0 )); then
  info "Snapshots" "$SNAPSHOT_COUNT snapshot(s) tagged Project=$PROJECT; latest ${LATEST_SNAPSHOT_ID:-unknown} (${LATEST_SNAPSHOT_STATE:-unknown})"
else
  info "Snapshots" "none tagged Project=$PROJECT yet (run ./backup.sh to create one)"
fi

# ---------------------------------------------------------------------------
# S3 photo storage
# ---------------------------------------------------------------------------
section "S3 photo storage"
check_s3_bucket_config
if [[ "${S3_BUCKET_EXISTS:-0}" == "1" ]]; then
  if [[ "$S3_BUCKET" == "$S3_BUCKET_EXPECTED" ]]; then
    ok "Bucket" "$S3_BUCKET (exists, matches expected name)"
  else
    warn_item "Bucket" "$S3_BUCKET exists; expected name is $S3_BUCKET_EXPECTED"
  fi
  [[ "$S3_VERSIONING" == "Enabled" ]] \
    && ok "Versioning" "Enabled" \
    || mismatch "S3 versioning" "is '$S3_VERSIONING' (expected Enabled)"
  [[ "$S3_BPA_OK" == "1" ]] \
    && ok "Block Public Access" "all four settings enabled" \
    || mismatch "S3 public access" "Block Public Access is not fully enabled (${S3_BPA_RAW:-unset})"
  [[ "$S3_ENCRYPTION" == "AES256" ]] \
    && ok "Encryption" "SSE-S3 (AES256)" \
    || mismatch "S3 encryption" "is '${S3_ENCRYPTION:-none}' (expected AES256)"
  [[ "$S3_POLICY_ABSENT" == "1" ]] \
    && ok "Bucket policy" "none (private bucket, access only via IAM role/presigned URLs)" \
    || mismatch "S3 bucket policy" "a bucket policy exists (review manually; the lab bucket should be private)"
  s3_photo_summary
else
  miss "S3 bucket" "$S3_BUCKET does not exist (expected $S3_BUCKET_EXPECTED)"
fi

# ---------------------------------------------------------------------------
# Application health and SSH access
# ---------------------------------------------------------------------------
section "Application and SSH access"
APP_URL=""
if [[ -n "${INSTANCE_ID:-}" && "${INSTANCE_STATE:-}" == "running" && -n "${INSTANCE_PUBLIC_IP:-}" ]]; then
  APP_URL="http://$INSTANCE_PUBLIC_IP"
  health="$(curl -fsS --max-time 8 "$APP_URL/health" 2>/dev/null || true)"
  if [[ -n "$health" ]]; then
    compact="${health// /}"
    if [[ "$compact" == *'"status":"ok"'* && "$compact" == *'"database":"ok"'* && "$compact" == *'"storage":"'"$STORAGE_BACKEND"'"'* ]]; then
      ok "Health endpoint" "$APP_URL/health -> $health"
    else
      mismatch "Health endpoint" "$APP_URL/health returned $health (expected database=ok, storage=$STORAGE_BACKEND)"
    fi
  else
    mismatch "Health endpoint" "$APP_URL/health did not respond (run ./deploy.sh or ./reconnect.ps1)"
  fi
else
  info "Health endpoint" "skipped (instance is not running)"
fi

if [[ -n "${SG_ID:-}" ]]; then
  if current_ip="$(detect_public_ip 2>/dev/null)"; then
    current_cidr="$current_ip/32"
    if [[ " ${SG_SSH_CIDRS:-} " == *" $current_cidr "* ]]; then
      ok "SSH from this machine" "$current_cidr is allowed on port 22 of $SG_ID"
    else
      mismatch "SSH from this machine" "$current_cidr is NOT allowed on port 22 of $SG_ID (allowed: ${SG_SSH_CIDRS:-none}); ./deploy.sh or ./reconnect.ps1 can update the rule with confirmation"
    fi
  else
    warn_item "SSH from this machine" "could not detect the public IP of this machine"
  fi
fi

key_path="${SSH_KEY_PATH:-}"
case "$key_path" in "~/"*) key_path="$HOME/${key_path#\~/}" ;; esac
if [[ -n "$key_path" && -r "$key_path" ]]; then
  ok "SSH private key" "readable: $key_path"
else
  warn_item "SSH private key" "not readable: ${key_path:-not set in config.env}"
fi

# ---------------------------------------------------------------------------
# Optional deeper photo checks (SSH to the instance)
# ---------------------------------------------------------------------------
if [[ "$CHECK_PHOTOS" == "1" ]]; then
  section "Photo availability checks (--photos)"
  if [[ "${S3_BUCKET_EXISTS:-0}" != "1" ]]; then
    warn_item "Photos" "skipped: bucket does not exist"
  elif [[ "${INSTANCE_STATE:-}" != "running" || -z "${INSTANCE_PUBLIC_IP:-}" ]]; then
    warn_item "Photos" "skipped: instance is not running (instance-role and HTTP checks need it)"
  else
    PUBLIC_IP="$INSTANCE_PUBLIC_IP"
    setup_ssh_opts
    s3_out="$(check_instance_s3_access 2>&1 || true)"
    keycount="$(printf '%s\n' "$s3_out" | grep -oE 'KeyCount=[0-9]+' | tail -n 1 || true)"
    if [[ -n "$keycount" ]]; then
      ok "Instance role S3 access" "web container can list s3://$S3_BUCKET/$S3_PREFIX/ ($keycount)"
    else
      mismatch "Instance role S3 access" "web container could not list the bucket: $(printf '%s' "$s3_out" | tail -n 1)"
    fi
    if photo_out="$(check_photo_http "$APP_URL" 2>&1)"; then
      ok "Photo HTTP route" "${photo_out#*: }"
    else
      mismatch "Photo HTTP route" "${photo_out#*: }"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# Optional state sync (local file only)
# ---------------------------------------------------------------------------
if [[ "$SYNC_STATE" == "1" ]]; then
  section "Local state file"
  sync_discovered_state
  if [[ "${SYNC_CHANGES:-0}" == "0" ]]; then
    info "State file" "already up to date ($STATE_FILE)"
  else
    info "State file" "updated $SYNC_CHANGES key(s) in $STATE_FILE from discovered resources (no AWS changes)"
  fi
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
printf '\nSummary\n-------\n'
if (( ${#DUPLICATE_WARNINGS[@]} > 0 )); then
  printf 'Duplicate resource warnings:\n'
  for w in "${DUPLICATE_WARNINGS[@]}"; do printf '  - %s\n' "$w"; done
else
  printf 'Duplicate resource warnings : none\n'
fi

if (( MISSING_COUNT > 0 )); then
  printf 'Missing resources           : %s (%s)\n' "$MISSING_COUNT" "${MISSING_RESOURCES[*]}"
else
  printf 'Missing resources           : none\n'
fi

if (( ${#MISMATCHES[@]} > 0 )); then
  printf 'Mismatches / problems       : %s\n' "${#MISMATCHES[@]}"
  for m in "${MISMATCHES[@]}"; do printf '  - %s\n' "$m"; done
else
  printf 'Mismatches / problems       : none\n'
fi

if (( PROBLEMS == 0 )); then
  printf '\nStatus: READY - every managed resource exists and matches config.env.\n'
  if [[ -n "$APP_URL" ]]; then
    printf 'App URL: %s/\n' "$APP_URL"
  fi
  printf 'Next:   ./deploy.sh          (redeploy/update the app on the existing resources)\n'
  printf '        ./reconnect.ps1      (after an EC2 stop/start: start, refresh IP, verify)\n\n'
  exit 0
fi

printf '\nStatus: ATTENTION NEEDED - %s problem(s) found. Nothing was changed by this script.\n' "$PROBLEMS"
if (( MISSING_COUNT > 0 )); then
  printf 'Next:   ./deploy.sh          (reuses existing resources and creates only what is missing, after confirmation)\n'
else
  printf 'Next:   review/repair the listed infrastructure issues deliberately; ./deploy.sh fails closed until checks pass\n'
fi
printf '        ./check-resources.sh --sync-state   (refresh local .state.env from what exists)\n\n'
exit 1
