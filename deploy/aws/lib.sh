#!/usr/bin/env bash
# Shared helper functions for the PlantRelay AWS deployment scripts.
# This file is sourced by the numbered scripts and the redeployment toolkit;
# do not run it directly.

# Resolve the script directory and repository root regardless of where the
# script is called from.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CONFIG_FILE="${PLANTRELAY_CONFIG:-$SCRIPT_DIR/config.env}"
STATE_FILE="${PLANTRELAY_STATE_FILE:-$SCRIPT_DIR/.state.env}"
SNAPSHOT_LOG="${PLANTRELAY_SNAPSHOT_LOG:-$SCRIPT_DIR/.snapshots.log}"

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
log()  { printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*"; }
step() { printf '\n[%s] === %s ===\n' "$(date -u +%H:%M:%S)" "$*"; }
warn() { printf '[%s] WARNING: %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; exit 1; }

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Required command '$1' is not installed or not on PATH."
}

# Ask a yes/no question. Returns success only when the user types "yes".
confirm() {
  local answer=""
  printf '%s\n' "$1"
  printf 'Type "yes" to continue: '
  read -r answer || true
  [[ "$answer" == "yes" ]]
}

# ---------------------------------------------------------------------------
# Configuration and state
# ---------------------------------------------------------------------------
load_config() {
  [[ -f "$CONFIG_FILE" ]] || die "Config file not found: $CONFIG_FILE
Copy deploy/aws/config.env.example to deploy/aws/config.env and edit the values first."
  # shellcheck disable=SC1090
  set -a
  # shellcheck source=/dev/null
  source "$CONFIG_FILE"
  set +a

  # Defaults for optional values.
  AWS_REGION="${AWS_REGION:-us-east-1}"
  PROJECT="${PROJECT:-plantrelay}"
  INSTANCE_TYPE="${INSTANCE_TYPE:-t3.micro}"
  KEY_NAME="${KEY_NAME:-vockey}"
  SSH_USER="${SSH_USER:-ec2-user}"
  IAM_INSTANCE_PROFILE="${IAM_INSTANCE_PROFILE:-LabInstanceProfile}"
  EBS_SIZE_GB="${EBS_SIZE_GB:-20}"
  EBS_VOLUME_TYPE="${EBS_VOLUME_TYPE:-gp3}"
  EBS_ENCRYPTED="${EBS_ENCRYPTED:-true}"
  EBS_DEVICE_NAME="${EBS_DEVICE_NAME:-/dev/sdf}"
  EBS_DATA_DIR="${EBS_DATA_DIR:-/mnt/plantrelay-data}"
  APP_PORT="${APP_PORT:-80}"
  STORAGE_BACKEND="${STORAGE_BACKEND:-s3}"
  S3_PRESIGN_EXPIRY="${S3_PRESIGN_EXPIRY:-300}"
  S3_PREFIX="${S3_PREFIX:-plants}"
  APP_REMOTE_DIR="${APP_REMOTE_DIR:-/opt/plantrelay}"
  export AWS_REGION
}

# Load resource IDs saved by earlier scripts (ignored if the file is missing).
load_state() {
  if [[ -f "$STATE_FILE" ]]; then
    # shellcheck disable=SC1090
    set -a
    # shellcheck source=/dev/null
    source "$STATE_FILE"
    set +a
  fi
}

# Add or replace one key in the state file.
state_set() {
  local key="$1" value="$2" tmp
  tmp="$(mktemp "${STATE_FILE}.XXXXXX")"
  if [[ -f "$STATE_FILE" ]]; then
    grep -v "^${key}=" "$STATE_FILE" >"$tmp" || true
  fi
  printf '%s=%s\n' "$key" "$value" >>"$tmp"
  mv "$tmp" "$STATE_FILE"
}

# Remove one key from the state file (used when a resource no longer exists).
state_unset() {
  local key="$1" tmp
  [[ -f "$STATE_FILE" ]] || return 0
  tmp="$(mktemp "${STATE_FILE}.XXXXXX")"
  grep -v "^${key}=" "$STATE_FILE" >"$tmp" || true
  mv "$tmp" "$STATE_FILE"
}

# ---------------------------------------------------------------------------
# AWS CLI setup and wrapper
# ---------------------------------------------------------------------------
# Make the AWS CLI discoverable in WSL when it was installed for the user.
ensure_aws_cli_on_path() {
  if ! command -v aws >/dev/null 2>&1 && [[ -x "$HOME/.local/bin/aws" ]]; then
    export PATH="$HOME/.local/bin:$PATH"
  fi
}

# If the operator keeps temporary lab CLI settings in ~/.plantrelay-aws/env.sh
# (path settings only - never secret values in the repo), load them when no
# credentials source has been selected yet. This file lives outside the repo.
maybe_load_aws_env() {
  if [[ -z "${AWS_SHARED_CREDENTIALS_FILE:-}" && -z "${AWS_ACCESS_KEY_ID:-}" \
        && -f "$HOME/.plantrelay-aws/env.sh" ]]; then
    # shellcheck disable=SC1091
    source "$HOME/.plantrelay-aws/env.sh"
  fi
  ensure_aws_cli_on_path
}

# AWS CLI wrapper: always non-interactive and pinned to the configured Region.
awsc() {
  aws --no-cli-pager --region "$AWS_REGION" "$@"
}

# Basic checks shared by every script that talks to AWS.
preflight_aws() {
  maybe_load_aws_env
  require_cmd aws
  local region_ok=0
  case "${AWS_REGION:-}" in
    us-east-1|us-west-2) region_ok=1 ;;
  esac
  [[ "$region_ok" == "1" ]] || die "AWS_REGION must be us-east-1 or us-west-2 (Learner Lab restriction); got '${AWS_REGION:-}'."

  if ! awsc sts get-caller-identity --query Arn --output text >/dev/null 2>&1; then
    die "AWS CLI is not authenticated (or the Learner Lab session expired).
Refresh the temporary lab credentials: Learner Lab -> AWS Details -> AWS CLI, then export
AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY / AWS_SESSION_TOKEN in this terminal (or update
the credentials file referenced by ~/.plantrelay-aws/env.sh), and run ./connect.sh to verify.
Temporary lab credentials only - never create or store permanent access keys."
  fi
}

# ---------------------------------------------------------------------------
# SSH helpers
# ---------------------------------------------------------------------------
# SSH options shared by all remote commands.
# shellcheck disable=SC2034  # SSH_OPTS is used by the scripts that source this file
setup_ssh_opts() {
  [[ -n "${SSH_KEY_PATH:-}" ]] || die "SSH_KEY_PATH is not set in $CONFIG_FILE"
  # Expand a leading ~ manually (the value comes from config.env, not the shell).
  case "$SSH_KEY_PATH" in
    "~/"*) SSH_KEY_PATH="$HOME/${SSH_KEY_PATH#\~/}" ;;
  esac
  [[ -r "$SSH_KEY_PATH" ]] || die "SSH private key not found or not readable: $SSH_KEY_PATH
Download the lab key pair from the Learner Lab and update SSH_KEY_PATH in $CONFIG_FILE."
  SSH_OPTS=(
    -i "$SSH_KEY_PATH"
    -o BatchMode=yes
    -o ConnectTimeout=10
    -o StrictHostKeyChecking=accept-new
    -o UserKnownHostsFile="$SCRIPT_DIR/.known_hosts"
  )
}

# Refresh PUBLIC_IP from the EC2 API (the public IPv4 address changes whenever
# the instance is stopped and started). Prints the address; returns 1 if the
# instance is not running.
refresh_public_ip() {
  local state ip
  state="$(awsc ec2 describe-instances --instance-ids "$INSTANCE_ID" \
    --query 'Reservations[0].Instances[0].State.Name' --output text)"
  if [[ "$state" != "running" ]]; then
    warn "Instance $INSTANCE_ID is '$state', not running."
    return 1
  fi
  ip="$(awsc ec2 describe-instances --instance-ids "$INSTANCE_ID" \
    --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)"
  if [[ -z "$ip" || "$ip" == "None" ]]; then
    warn "Instance $INSTANCE_ID has no public IPv4 address (public subnet auto-assign failed?)."
    return 1
  fi
  state_set PUBLIC_IP "$ip"
  printf '%s' "$ip"
}

# Run a shell script on the EC2 instance over SSH.
remote_bash() {
  local script="$1"
  ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" "bash -s" <<<"$script"
}

# Compose command used on the EC2 instance.
REMOTE_COMPOSE="docker compose -f compose.yaml -f compose.aws.yaml"

# ===========================================================================
# Redeployment toolkit helpers
# ===========================================================================

# --- small text helpers ----------------------------------------------------
_lines()      { printf '%s\n' "${1:-}" | sed '/^[[:space:]]*$/d'; }
_first_line() { _lines "${1:-}" | head -n 1; }
_line_count() { _lines "${1:-}" | wc -l | tr -d ' '; }

# Normalize an AWS CLI text scalar: empty and the literal "None" both mean
# "no value" for the fields we read.
_clean_scalar() {
  local v="${1:-}"
  [[ "$v" == "None" ]] && v=""
  printf '%s' "$v"
}

# ---------------------------------------------------------------------------
# Runtime helpers
# ---------------------------------------------------------------------------
# Detect this machine's public IPv4 address (used only for the SSH CIDR check).
detect_public_ip() {
  local ip="" url
  for url in https://checkip.amazonaws.com https://api.ipify.org; do
    ip="$(curl -fsS --max-time 8 "$url" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
      printf '%s' "$ip"
      return 0
    fi
  done
  return 1
}

# Persist a new SSH_CIDR value in config.env (local file, no secrets).
update_config_ssh_cidr() {
  local new_cidr="$1" tmp
  [[ -f "$CONFIG_FILE" ]] || return 0
  tmp="$(mktemp "${CONFIG_FILE}.XXXXXX")"
  if grep -q '^SSH_CIDR=' "$CONFIG_FILE"; then
    sed "s|^SSH_CIDR=.*|SSH_CIDR=$new_cidr|" "$CONFIG_FILE" >"$tmp"
  else
    cp "$CONFIG_FILE" "$tmp"
    printf '\nSSH_CIDR=%s\n' "$new_cidr" >>"$tmp"
  fi
  mv "$tmp" "$CONFIG_FILE"
  chmod 600 "$CONFIG_FILE" 2>/dev/null || true
  log "Updated SSH_CIDR in $CONFIG_FILE to $new_cidr"
}

# Start a stopped EC2 instance and wait until it is running and healthy.
ensure_instance_running() {
  [[ -n "${INSTANCE_ID:-}" ]] || die "No INSTANCE_ID in $STATE_FILE - provision the infrastructure first."
  local state
  state="$(awsc ec2 describe-instances --instance-ids "$INSTANCE_ID" \
    --query 'Reservations[0].Instances[0].State.Name' --output text 2>/dev/null || echo "not-found")"
  case "$state" in
    running)
      log "Instance $INSTANCE_ID is already running."
      ;;
    pending)
      log "Instance $INSTANCE_ID is starting; waiting for status checks..."
      awsc ec2 wait instance-running --instance-ids "$INSTANCE_ID"
      awsc ec2 wait instance-status-ok --instance-ids "$INSTANCE_ID"
      ;;
    stopped|stopping)
      if [[ "$state" == "stopping" ]]; then
        log "Instance $INSTANCE_ID is stopping; waiting for it to stop..."
        awsc ec2 wait instance-stopped --instance-ids "$INSTANCE_ID"
      fi
      log "Instance $INSTANCE_ID is stopped. Starting it (usually 1-2 minutes)..."
      awsc ec2 start-instances --instance-ids "$INSTANCE_ID" >/dev/null
      awsc ec2 wait instance-running --instance-ids "$INSTANCE_ID"
      awsc ec2 wait instance-status-ok --instance-ids "$INSTANCE_ID"
      log "Instance $INSTANCE_ID is running again."
      ;;
    not-found|terminated|shutting-down)
      die "Instance $INSTANCE_ID is '$state'. Run ./deploy.sh (or ./check-resources.sh --repair) to recreate it."
      ;;
    *)
      die "Instance $INSTANCE_ID is in unexpected state '$state'."
      ;;
  esac
}

# Wait until SSH to the instance works. Returns 1 on timeout.
wait_for_ssh() {
  local attempts="${1:-30}" pause="${2:-4}"
  local _
  for _ in $(seq 1 "$attempts"); do
    if ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" "true" >/dev/null 2>&1; then
      return 0
    fi
    sleep "$pause"
  done
  return 1
}

# Poll a health endpoint. Prints the JSON body and returns 0 on HTTP 2xx.
wait_for_health() {
  local url="$1" timeout="${2:-180}" deadline=$((SECONDS + timeout)) health=""
  while (( SECONDS < deadline )); do
    if health="$(curl -fsS --max-time 5 "$url" 2>/dev/null)"; then
      printf '%s' "$health"
      return 0
    fi
    sleep 3
  done
  return 1
}

# CIDRs allowed on a TCP port in a security group (one per line).
sg_ingress_cidrs() {
  local sg="$1" port="$2" q
  q="SecurityGroups[0].IpPermissions[?FromPort<=\`$port\` && ToPort>=\`$port\`].IpRanges[].CidrIp"
  awsc ec2 describe-security-groups --group-ids "$sg" --query "$q" --output text 2>/dev/null \
    | tr '\t' '\n' | sed '/^$/d;/^None$/d' || true
}

# CIDRs allowed by an all-traffic (protocol -1) rule, if any.
sg_all_traffic_cidrs() {
  local sg="$1"
  awsc ec2 describe-security-groups --group-ids "$sg" \
    --query 'SecurityGroups[0].IpPermissions[?IpProtocol==`-1`].IpRanges[].CidrIp' --output text 2>/dev/null \
    | tr '\t' '\n' | sed '/^$/d;/^None$/d' || true
}

# Make sure the security group allows SSH from the current public IP.
# Adds the new rule first, then removes the old port-22 rules, and updates
# SSH_CIDR in config.env. Asks for confirmation unless AUTO_YES=1.
ensure_ssh_access() {
  [[ -n "${SG_ID:-}" ]] || return 0
  local ip cidr allowed old do_update=0
  if ! ip="$(detect_public_ip)"; then
    warn "Could not detect this machine's public IP; skipping the SSH security-group check."
    return 0
  fi
  cidr="$ip/32"
  allowed="$(sg_ingress_cidrs "$SG_ID" 22 | tr '\n' ' ' | sed 's/[[:space:]]*$//')"

  if [[ " $allowed " == *" $cidr "* ]]; then
    if [[ -n "${SSH_CIDR:-}" && "$SSH_CIDR" != "$cidr" ]]; then
      warn "config.env SSH_CIDR=$SSH_CIDR differs from your current public IP ($cidr), but the security group already allows $cidr."
    else
      log "SSH security group allows your current public IP ($cidr)."
    fi
    return 0
  fi

  warn "Your current public IP ($cidr) is NOT allowed on port 22 of $SG_ID (allowed: ${allowed:-none})."
  if [[ "${AUTO_YES:-0}" == "1" ]]; then
    do_update=1
  elif confirm "Update security group $SG_ID to allow SSH from $cidr (replacing existing port-22 rules)?"; then
    do_update=1
  fi
  [[ "$do_update" == "1" ]] || die "SSH is not allowed from $cidr. Update SSH_CIDR / the security group and re-run."

  awsc ec2 authorize-security-group-ingress --group-id "$SG_ID" --ip-permissions \
    "[{\"IpProtocol\":\"tcp\",\"FromPort\":22,\"ToPort\":22,\"IpRanges\":[{\"CidrIp\":\"$cidr\",\"Description\":\"SSH from the administrator IP only\"}]}]" >/dev/null
  for old in $allowed; do
    [[ "$old" == "$cidr" ]] && continue
    awsc ec2 revoke-security-group-ingress --group-id "$SG_ID" --ip-permissions \
      "[{\"IpProtocol\":\"tcp\",\"FromPort\":22,\"ToPort\":22,\"IpRanges\":[{\"CidrIp\":\"$old\"}]}]" >/dev/null 2>&1 \
      || warn "Could not revoke the old SSH rule for $old (remove it manually if needed)."
  done
  update_config_ssh_cidr "$cidr"
  SSH_CIDR="$cidr"; export SSH_CIDR
  log "SSH rule updated: port 22 now allows only $cidr."
}

# ===========================================================================
# Read-only resource discovery
# ===========================================================================
# discover_infrastructure validates every ID recorded in .state.env and fills
# gaps by looking up resources tagged Project=$PROJECT (and by their Name tag).
# It never creates, modifies or deletes AWS resources. It sets the usual
# ID variables plus the detail variables used by check-resources.sh.
discover_infrastructure() {
  ACCOUNT_ID="${ACCOUNT_ID:-$(awsc sts get-caller-identity --query Account --output text 2>/dev/null || true)}"
  AZ="${AWS_REGION}${AZ_SUFFIX:-a}"
  S3_BUCKET_EXPECTED="$(printf '%s' "${PROJECT}-photos-${ACCOUNT_ID}-${AWS_REGION}" | tr '[:upper:]' '[:lower:]')"
  DUPLICATE_WARNINGS=()

  _discover_vpc
  _discover_subnets
  _discover_igw
  _discover_route_tables
  _discover_sg
  _discover_instance
  _discover_volume
  _discover_snapshots
  _discover_bucket

  if [[ -z "${AMI_ID:-}" && -n "${INSTANCE_IMAGE_ID:-}" ]]; then
    AMI_ID="$INSTANCE_IMAGE_ID"
  fi

  MISSING_RESOURCES=()
  [[ -n "${VPC_ID:-}" ]]                   || MISSING_RESOURCES+=(VPC)
  [[ -n "${PUBLIC_SUBNET_ID:-}" ]]         || MISSING_RESOURCES+=(PUBLIC_SUBNET)
  [[ -n "${PRIVATE_SUBNET_ID:-}" ]]        || MISSING_RESOURCES+=(PRIVATE_SUBNET)
  [[ -n "${IGW_ID:-}" ]]                   || MISSING_RESOURCES+=(INTERNET_GATEWAY)
  [[ -n "${PUBLIC_ROUTE_TABLE_ID:-}" ]]    || MISSING_RESOURCES+=(PUBLIC_ROUTE_TABLE)
  [[ -n "${PRIVATE_ROUTE_TABLE_ID:-}" ]]   || MISSING_RESOURCES+=(PRIVATE_ROUTE_TABLE)
  [[ -n "${SG_ID:-}" ]]                    || MISSING_RESOURCES+=(SECURITY_GROUP)
  [[ -n "${INSTANCE_ID:-}" ]]              || MISSING_RESOURCES+=(EC2_INSTANCE)
  [[ -n "${EBS_VOLUME_ID:-}" ]]            || MISSING_RESOURCES+=(EBS_DATA_VOLUME)
  [[ "${S3_BUCKET_EXISTS:-0}" == "1" ]]    || MISSING_RESOURCES+=(S3_BUCKET)
}

_discover_vpc() {
  local id="${VPC_ID:-}" found="" out n
  if [[ -n "$id" ]]; then
    found="$(awsc ec2 describe-vpcs --vpc-ids "$id" --query 'Vpcs[0].VpcId' --output text 2>/dev/null || true)"
    [[ "$found" == vpc-* ]] || found=""
  fi
  if [[ -z "$found" ]]; then
    out="$(awsc ec2 describe-vpcs --filters "Name=tag:Project,Values=$PROJECT" \
      --query 'Vpcs[].VpcId' --output text 2>/dev/null | tr '\t' '\n' | sed '/^$/d;/^None$/d')" || true
    n="$(_line_count "$out")"
    if (( n > 1 )); then
      DUPLICATE_WARNINGS+=("Multiple VPCs tagged Project=$PROJECT found ($(_lines "$out" | tr '\n' ' ')); using $(_first_line "$out")")
    fi
    found="$(_first_line "$out")"
  fi
  VPC_ID="$found"
}

_discover_subnets() {
  local pub="${PUBLIC_SUBNET_ID:-}" priv="${PRIVATE_SUBNET_ID:-}" check sid vpc rows
  PUBLIC_SUBNET_ID=""
  PRIVATE_SUBNET_ID=""
  [[ -n "${VPC_ID:-}" ]] || return 0

  if [[ -n "$pub" ]]; then
    check="$(awsc ec2 describe-subnets --subnet-ids "$pub" \
      --query 'Subnets[0].[SubnetId,VpcId]' --output text 2>/dev/null || true)"
    read -r sid vpc <<<"$check" || true
    [[ "$sid" == "$pub" && "$vpc" == "$VPC_ID" ]] && PUBLIC_SUBNET_ID="$pub"
  fi
  if [[ -n "$priv" ]]; then
    check="$(awsc ec2 describe-subnets --subnet-ids "$priv" \
      --query 'Subnets[0].[SubnetId,VpcId]' --output text 2>/dev/null || true)"
    read -r sid vpc <<<"$check" || true
    [[ "$sid" == "$priv" && "$vpc" == "$VPC_ID" ]] && PRIVATE_SUBNET_ID="$priv"
  fi

  if [[ -z "$PUBLIC_SUBNET_ID" || -z "$PRIVATE_SUBNET_ID" ]]; then
    rows="$(awsc ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC_ID" \
      --query 'Subnets[].[SubnetId,CidrBlock,Tags[?Key==`Name`]|[0].Value]' --output text 2>/dev/null || true)"
    while IFS=$'\t' read -r sid cidr name; do
      [[ -n "$sid" && "$sid" != "None" ]] || continue
      if [[ -z "$PUBLIC_SUBNET_ID" ]] && { [[ "$cidr" == "${PUBLIC_SUBNET_CIDR:-}" ]] || [[ "$name" == "$PROJECT-public-subnet" ]]; }; then
        PUBLIC_SUBNET_ID="$sid"
      fi
      if [[ -z "$PRIVATE_SUBNET_ID" ]] && { [[ "$cidr" == "${PRIVATE_SUBNET_CIDR:-}" ]] || [[ "$name" == "$PROJECT-private-subnet" ]]; }; then
        PRIVATE_SUBNET_ID="$sid"
      fi
    done <<<"$rows"
  fi

  PUBLIC_SUBNET_CIDR_ACTUAL=""
  PUBLIC_SUBNET_AZ=""
  PUBLIC_SUBNET_MAP_PUBLIC=""
  if [[ -n "$PUBLIC_SUBNET_ID" ]]; then
    local row
    row="$(awsc ec2 describe-subnets --subnet-ids "$PUBLIC_SUBNET_ID" \
      --query 'Subnets[0].[CidrBlock,AvailabilityZone,MapPublicIpOnLaunch]' --output text 2>/dev/null || true)"
    IFS=$'\t' read -r PUBLIC_SUBNET_CIDR_ACTUAL PUBLIC_SUBNET_AZ PUBLIC_SUBNET_MAP_PUBLIC <<<"$row" || true
    PUBLIC_SUBNET_CIDR_ACTUAL="$(_clean_scalar "$PUBLIC_SUBNET_CIDR_ACTUAL")"
    PUBLIC_SUBNET_AZ="$(_clean_scalar "$PUBLIC_SUBNET_AZ")"
    PUBLIC_SUBNET_MAP_PUBLIC="$(_clean_scalar "$PUBLIC_SUBNET_MAP_PUBLIC")"
  fi

  PRIVATE_SUBNET_CIDR_ACTUAL=""
  PRIVATE_SUBNET_AZ=""
  if [[ -n "$PRIVATE_SUBNET_ID" ]]; then
    local row
    row="$(awsc ec2 describe-subnets --subnet-ids "$PRIVATE_SUBNET_ID" \
      --query 'Subnets[0].[CidrBlock,AvailabilityZone,MapPublicIpOnLaunch]' --output text 2>/dev/null || true)"
    IFS=$'\t' read -r PRIVATE_SUBNET_CIDR_ACTUAL PRIVATE_SUBNET_AZ _ <<<"$row" || true
    PRIVATE_SUBNET_CIDR_ACTUAL="$(_clean_scalar "$PRIVATE_SUBNET_CIDR_ACTUAL")"
    PRIVATE_SUBNET_AZ="$(_clean_scalar "$PRIVATE_SUBNET_AZ")"
  fi
}

_discover_igw() {
  local id="${IGW_ID:-}" found="" out atts v s
  IGW_ATTACHED=0
  if [[ -n "$id" ]]; then
    found="$(awsc ec2 describe-internet-gateways --internet-gateway-ids "$id" \
      --query 'InternetGateways[0].InternetGatewayId' --output text 2>/dev/null || true)"
    [[ "$found" == igw-* ]] || found=""
  fi
  if [[ -z "$found" ]]; then
    out="$(awsc ec2 describe-internet-gateways --filters "Name=tag:Project,Values=$PROJECT" \
      --query 'InternetGateways[].InternetGatewayId' --output text 2>/dev/null | tr '\t' '\n' | sed '/^$/d;/^None$/d')" || true
    if [[ -z "$out" && -n "${VPC_ID:-}" ]]; then
      out="$(awsc ec2 describe-internet-gateways --filters "Name=attachment.vpc-id,Values=$VPC_ID" \
        --query 'InternetGateways[].InternetGatewayId' --output text 2>/dev/null | tr '\t' '\n' | sed '/^$/d;/^None$/d')" || true
    fi
    found="$(_first_line "$out")"
  fi
  IGW_ID="$found"

  if [[ -n "$IGW_ID" && -n "${VPC_ID:-}" ]]; then
    atts="$(awsc ec2 describe-internet-gateways --internet-gateway-ids "$IGW_ID" \
      --query 'InternetGateways[0].Attachments[].[VpcId,State]' --output text 2>/dev/null || true)"
    while read -r v s; do
      if [[ "$v" == "$VPC_ID" && ( "$s" == "available" || "$s" == "attached" ) ]]; then
        IGW_ATTACHED=1
      fi
    done <<<"$atts"
  fi
}

_discover_route_tables() {
  local pub="${PUBLIC_ROUTE_TABLE_ID:-}" priv="${PRIVATE_ROUTE_TABLE_ID:-}"
  local check rtid vpc rows assoc_subnets
  PUBLIC_ROUTE_TABLE_ID=""
  PRIVATE_ROUTE_TABLE_ID=""
  PUBLIC_RT_HAS_IGW=0
  PUBLIC_RT_GATEWAY=""
  PUBLIC_RT_ASSOCIATED=0
  PRIVATE_RT_ASSOCIATED=0
  PRIVATE_RT_DEFAULT_ROUTES=0
  [[ -n "${VPC_ID:-}" ]] || return 0

  if [[ -n "$pub" ]]; then
    check="$(awsc ec2 describe-route-tables --route-table-ids "$pub" \
      --query 'RouteTables[0].[RouteTableId,VpcId]' --output text 2>/dev/null || true)"
    read -r rtid vpc <<<"$check" || true
    [[ "$rtid" == "$pub" && "$vpc" == "$VPC_ID" ]] && PUBLIC_ROUTE_TABLE_ID="$pub"
  fi
  if [[ -n "$priv" ]]; then
    check="$(awsc ec2 describe-route-tables --route-table-ids "$priv" \
      --query 'RouteTables[0].[RouteTableId,VpcId]' --output text 2>/dev/null || true)"
    read -r rtid vpc <<<"$check" || true
    [[ "$rtid" == "$priv" && "$vpc" == "$VPC_ID" ]] && PRIVATE_ROUTE_TABLE_ID="$priv"
  fi

  if [[ -z "$PUBLIC_ROUTE_TABLE_ID" || -z "$PRIVATE_ROUTE_TABLE_ID" ]]; then
    rows="$(awsc ec2 describe-route-tables --filters "Name=vpc-id,Values=$VPC_ID" \
      --query 'RouteTables[].[RouteTableId,Tags[?Key==`Name`]|[0].Value,Associations[?!Main].SubnetId|[0]]' --output text 2>/dev/null || true)"
    while IFS=$'\t' read -r rtid name assoc; do
      [[ -n "$rtid" && "$rtid" != "None" ]] || continue
      if [[ -z "$PUBLIC_ROUTE_TABLE_ID" ]] && { [[ "$name" == "$PROJECT-public-rt" ]] || { [[ -n "${PUBLIC_SUBNET_ID:-}" ]] && [[ "$assoc" == "$PUBLIC_SUBNET_ID" ]]; }; }; then
        PUBLIC_ROUTE_TABLE_ID="$rtid"
      fi
      if [[ -z "$PRIVATE_ROUTE_TABLE_ID" ]] && { [[ "$name" == "$PROJECT-private-rt" ]] || { [[ -n "${PRIVATE_SUBNET_ID:-}" ]] && [[ "$assoc" == "$PRIVATE_SUBNET_ID" ]]; }; }; then
        PRIVATE_ROUTE_TABLE_ID="$rtid"
      fi
    done <<<"$rows"
  fi

  if [[ -n "$PUBLIC_ROUTE_TABLE_ID" ]]; then
    PUBLIC_RT_GATEWAY="$(awsc ec2 describe-route-tables --route-table-ids "$PUBLIC_ROUTE_TABLE_ID" \
      --query 'RouteTables[0].Routes[?DestinationCidrBlock==`0.0.0.0/0`].GatewayId | [0]' --output text 2>/dev/null || true)"
    PUBLIC_RT_GATEWAY="$(_clean_scalar "$PUBLIC_RT_GATEWAY")"
    [[ "$PUBLIC_RT_GATEWAY" == igw-* ]] && PUBLIC_RT_HAS_IGW=1
    if [[ -n "${PUBLIC_SUBNET_ID:-}" ]]; then
      assoc_subnets="$(awsc ec2 describe-route-tables --route-table-ids "$PUBLIC_ROUTE_TABLE_ID" \
        --query 'RouteTables[0].Associations[?!Main].SubnetId' --output text 2>/dev/null || true)"
      if grep -qF -- "$PUBLIC_SUBNET_ID" <<<"$assoc_subnets"; then PUBLIC_RT_ASSOCIATED=1; fi
    fi
  fi

  if [[ -n "$PRIVATE_ROUTE_TABLE_ID" ]]; then
    if [[ -n "${PRIVATE_SUBNET_ID:-}" ]]; then
      assoc_subnets="$(awsc ec2 describe-route-tables --route-table-ids "$PRIVATE_ROUTE_TABLE_ID" \
        --query 'RouteTables[0].Associations[?!Main].SubnetId' --output text 2>/dev/null || true)"
      if grep -qF -- "$PRIVATE_SUBNET_ID" <<<"$assoc_subnets"; then PRIVATE_RT_ASSOCIATED=1; fi
    fi
    PRIVATE_RT_DEFAULT_ROUTES="$(awsc ec2 describe-route-tables --route-table-ids "$PRIVATE_ROUTE_TABLE_ID" \
      --query 'length(RouteTables[0].Routes[?DestinationCidrBlock==`0.0.0.0/0`])' --output text 2>/dev/null || echo 0)"
    [[ "$PRIVATE_RT_DEFAULT_ROUTES" =~ ^[0-9]+$ ]] || PRIVATE_RT_DEFAULT_ROUTES=0
  fi
}

_discover_sg() {
  local id="${SG_ID:-}" found="" out gid vpc
  SG_ALLOWS_HTTP=0
  SG_SSH_CIDRS=""
  SG_HAS_DB_RULE=0
  SG_ALL_TRAFFIC_CIDRS=""
  [[ -n "${VPC_ID:-}" ]] || { SG_ID=""; return 0; }

  if [[ -n "$id" ]]; then
    found="$(awsc ec2 describe-security-groups --group-ids "$id" \
      --query 'SecurityGroups[0].[GroupId,VpcId]' --output text 2>/dev/null || true)"
    read -r gid vpc <<<"$found" || true
    if [[ "$gid" == "$id" && "$vpc" == "$VPC_ID" ]]; then
      found="$gid"
    else
      found=""
    fi
  fi
  if [[ -z "$found" ]]; then
    out="$(awsc ec2 describe-security-groups --filters \
      "Name=vpc-id,Values=$VPC_ID" "Name=group-name,Values=$PROJECT-web-sg" \
      --query 'SecurityGroups[].GroupId' --output text 2>/dev/null | tr '\t' '\n' | sed '/^$/d;/^None$/d')" || true
    found="$(_first_line "$out")"
  fi
  SG_ID="$found"
  [[ -n "$SG_ID" ]] || return 0

  if sg_ingress_cidrs "$SG_ID" 80 | grep -qxF '0.0.0.0/0'; then SG_ALLOWS_HTTP=1; fi
  SG_SSH_CIDRS="$(sg_ingress_cidrs "$SG_ID" 22 | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
  SG_ALL_TRAFFIC_CIDRS="$(sg_all_traffic_cidrs "$SG_ID" | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
  if [[ -n "$(sg_ingress_cidrs "$SG_ID" 5432)" || -n "$SG_ALL_TRAFFIC_CIDRS" ]]; then
    SG_HAS_DB_RULE=1
  fi
}

_set_instance_fields() {
  INSTANCE_ID="$1"
  INSTANCE_STATE="$2"
  INSTANCE_PUBLIC_IP="$(_clean_scalar "${3:-}")"
  INSTANCE_PRIVATE_IP="$(_clean_scalar "${4:-}")"
  INSTANCE_AZ="$(_clean_scalar "${5:-}")"
  INSTANCE_IAM_PROFILE="$(_clean_scalar "${6:-}")"
  INSTANCE_IMAGE_ID="$(_clean_scalar "${7:-}")"
  INSTANCE_LAUNCH_TIME="$(_clean_scalar "${8:-}")"
}

_discover_instance() {
  local id="${INSTANCE_ID:-}" rows iid st ip pip az iam img lt chosen="" count=0
  INSTANCE_STATE=""
  INSTANCE_PUBLIC_IP=""
  INSTANCE_PRIVATE_IP=""
  INSTANCE_AZ=""
  INSTANCE_IAM_PROFILE=""
  INSTANCE_IMAGE_ID=""
  INSTANCE_LAUNCH_TIME=""

  if [[ -n "$id" ]]; then
    rows="$(awsc ec2 describe-instances --instance-ids "$id" \
      --query 'Reservations[].Instances[].[InstanceId,State.Name,PublicIpAddress,PrivateIpAddress,Placement.AvailabilityZone,IamInstanceProfile.Arn,ImageId,LaunchTime]' \
      --output text 2>/dev/null || true)"
    while read -r iid st ip pip az iam img lt; do
      [[ "$iid" == "$id" ]] || continue
      case "$st" in terminated|shutting-down) continue ;; esac
      chosen="$iid"
      _set_instance_fields "$iid" "$st" "$ip" "$pip" "$az" "$iam" "$img" "$lt"
    done <<<"$rows"
  fi

  if [[ -z "$chosen" ]]; then
    rows="$(awsc ec2 describe-instances \
      --filters "Name=tag:Project,Values=$PROJECT" \
                "Name=instance-state-name,Values=pending,running,stopping,stopped" \
      --query 'Reservations[].Instances[].[InstanceId,State.Name,PublicIpAddress,PrivateIpAddress,Placement.AvailabilityZone,IamInstanceProfile.Arn,ImageId,LaunchTime]' \
      --output text 2>/dev/null || true)"
    while read -r iid st ip pip az iam img lt; do
      [[ -n "$iid" && "$iid" != "None" ]] || continue
      count=$((count + 1))
      if [[ -z "$chosen" ]] || { [[ "$st" == "running" ]] && [[ "$INSTANCE_STATE" != "running" ]]; }; then
        chosen="$iid"
        _set_instance_fields "$iid" "$st" "$ip" "$pip" "$az" "$iam" "$img" "$lt"
      fi
    done <<<"$rows"
    if (( count > 1 )); then
      DUPLICATE_WARNINGS+=("Multiple non-terminated EC2 instances tagged Project=$PROJECT found; using $chosen")
    fi
  fi
  INSTANCE_ID="$chosen"
}

_set_volume_fields() {
  EBS_VOLUME_ID="$1"
  EBS_STATE="$2"
  EBS_SIZE="$3"
  EBS_TYPE="$4"
  EBS_AZ="$5"
  EBS_ENCRYPTED="$6"
  EBS_ATTACHED_INSTANCE="$(_clean_scalar "${7:-}")"
  EBS_ATTACHED_DEVICE="$(_clean_scalar "${8:-}")"
  EBS_ROLE="$(_clean_scalar "${9:-}")"
  EBS_NAME="$(_clean_scalar "${10:-}")"
}

_discover_volume() {
  local id="${EBS_VOLUME_ID:-}" rows vid st size vtype az enc att_inst att_dev role name
  local chosen="" count=0
  EBS_STATE=""
  EBS_SIZE=""
  EBS_TYPE=""
  EBS_AZ=""
  EBS_ENCRYPTED=""
  EBS_ATTACHED_INSTANCE=""
  EBS_ATTACHED_DEVICE=""
  EBS_ROLE=""
  EBS_NAME=""

  if [[ -n "$id" ]]; then
    rows="$(awsc ec2 describe-volumes --volume-ids "$id" \
      --query 'Volumes[].[VolumeId,State,Size,VolumeType,AvailabilityZone,Encrypted,Attachments[0].InstanceId,Attachments[0].Device,Tags[?Key==`Role`]|[0].Value,Tags[?Key==`Name`]|[0].Value]' \
      --output text 2>/dev/null || true)"
    while IFS=$'\t' read -r vid st size vtype az enc att_inst att_dev role name; do
      [[ "$vid" == "$id" ]] || continue
      case "$st" in deleting|deleted) continue ;; esac
      chosen="$vid"
      _set_volume_fields "$vid" "$st" "$size" "$vtype" "$az" "$enc" "$att_inst" "$att_dev" "$role" "$name"
    done <<<"$rows"
  fi

  if [[ -z "$chosen" ]]; then
    rows="$(awsc ec2 describe-volumes --filters "Name=tag:Project,Values=$PROJECT" \
      --query 'Volumes[].[VolumeId,State,Size,VolumeType,AvailabilityZone,Encrypted,Attachments[0].InstanceId,Attachments[0].Device,Tags[?Key==`Role`]|[0].Value,Tags[?Key==`Name`]|[0].Value]' \
      --output text 2>/dev/null || true)"
    while IFS=$'\t' read -r vid st size vtype az enc att_inst att_dev role name; do
      [[ -n "$vid" && "$vid" != "None" ]] || continue
      [[ "$role" == "plantrelay-data" || "$name" == "$PROJECT-data" ]] || continue
      case "$st" in deleting|deleted) continue ;; esac
      count=$((count + 1))
      if [[ -z "$chosen" ]] || { [[ -n "${INSTANCE_ID:-}" ]] && [[ "$att_inst" == "$INSTANCE_ID" ]] && [[ "$EBS_ATTACHED_INSTANCE" != "$INSTANCE_ID" ]]; }; then
        chosen="$vid"
        _set_volume_fields "$vid" "$st" "$size" "$vtype" "$az" "$enc" "$att_inst" "$att_dev" "$role" "$name"
      fi
    done <<<"$rows"
    if (( count > 1 )); then
      DUPLICATE_WARNINGS+=("Multiple data volumes tagged Project=$PROJECT (Role=plantrelay-data) found; using $chosen")
    fi
  fi
  EBS_VOLUME_ID="$chosen"
}

_discover_snapshots() {
  SNAPSHOT_ROWS=""
  SNAPSHOT_IDS=""
  SNAPSHOT_COUNT=0
  LATEST_SNAPSHOT_ID=""
  LATEST_SNAPSHOT_STATE=""
  local rows logged
  rows="$(awsc ec2 describe-snapshots --owner-ids self --filters "Name=tag:Project,Values=$PROJECT" \
    --query 'Snapshots[].[SnapshotId,State,VolumeId,StartTime,Progress,VolumeSize,Tags[?Key==`Role`]|[0].Value]' \
    --output text 2>/dev/null || true)"
  SNAPSHOT_ROWS="$rows"
  SNAPSHOT_IDS="$(_lines "$rows" | awk -F'\t' '{print $1}')"
  SNAPSHOT_COUNT="$(_line_count "$SNAPSHOT_IDS")"

  if [[ -f "$SNAPSHOT_LOG" ]]; then
    logged="$(awk 'NF >= 2 { id = $2 } END { print id }' "$SNAPSHOT_LOG" 2>/dev/null || true)"
    [[ -n "$logged" ]] && LATEST_SNAPSHOT_ID="$logged"
  fi
  if [[ -n "$LATEST_SNAPSHOT_ID" ]]; then
    LATEST_SNAPSHOT_STATE="$(awsc ec2 describe-snapshots --snapshot-ids "$LATEST_SNAPSHOT_ID" \
      --query 'Snapshots[0].State' --output text 2>/dev/null || true)"
    if [[ "$LATEST_SNAPSHOT_STATE" != "completed" ]]; then
      LATEST_SNAPSHOT_ID=""
      LATEST_SNAPSHOT_STATE=""
    fi
  fi
  if [[ -z "$LATEST_SNAPSHOT_ID" && -n "$SNAPSHOT_IDS" ]]; then
    LATEST_SNAPSHOT_ID="$(printf '%s\n' "$rows" | awk -F'\t' '$2=="completed" {print $4"\t"$1}' | sort | tail -n 1 | cut -f2)"
    if [[ -n "$LATEST_SNAPSHOT_ID" ]]; then
      LATEST_SNAPSHOT_STATE="completed"
    fi
  fi
}

_discover_bucket() {
  local candidate
  S3_BUCKET_EXPECTED="$(printf '%s' "${PROJECT}-photos-${ACCOUNT_ID}-${AWS_REGION}" | tr '[:upper:]' '[:lower:]')"
  candidate="${S3_BUCKET:-$S3_BUCKET_EXPECTED}"
  S3_BUCKET_EXISTS=0

  if [[ -n "$candidate" ]] && awsc s3api head-bucket --bucket "$candidate" >/dev/null 2>&1; then
    S3_BUCKET="$candidate"
    S3_BUCKET_EXISTS=1
  elif [[ "$candidate" != "$S3_BUCKET_EXPECTED" ]] \
       && awsc s3api head-bucket --bucket "$S3_BUCKET_EXPECTED" >/dev/null 2>&1; then
    S3_BUCKET="$S3_BUCKET_EXPECTED"
    S3_BUCKET_EXISTS=1
  else
    S3_BUCKET="$candidate"
  fi
}

# Check the bucket's security configuration (read-only). Sets S3_* variables
# and S3_CONFIG_OK=1 when versioning, BPA, SSE-S3 and "no public policy" hold.
check_s3_bucket_config() {
  S3_VERSIONING="NotEnabled"
  S3_BPA_RAW=""
  S3_BPA_OK=0
  S3_ENCRYPTION=""
  S3_POLICY_ABSENT=0
  S3_CONFIG_OK=0
  [[ "${S3_BUCKET_EXISTS:-0}" == "1" ]] || return 0

  local v err
  v="$(awsc s3api get-bucket-versioning --bucket "$S3_BUCKET" \
    --query 'Status' --output text 2>/dev/null || true)"
  [[ -n "$v" && "$v" != "None" ]] && S3_VERSIONING="$v"

  S3_BPA_RAW="$(awsc s3api get-public-access-block --bucket "$S3_BUCKET" \
    --query 'PublicAccessBlockConfiguration.[BlockPublicAcls,IgnorePublicAcls,BlockPublicPolicy,RestrictPublicBuckets]' \
    --output text 2>/dev/null || true)"
  [[ "$S3_BPA_RAW" == $'True\tTrue\tTrue\tTrue' ]] && S3_BPA_OK=1

  S3_ENCRYPTION="$(awsc s3api get-bucket-encryption --bucket "$S3_BUCKET" \
    --query 'ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm' \
    --output text 2>/dev/null || true)"
  [[ "$S3_ENCRYPTION" == "None" ]] && S3_ENCRYPTION=""

  err="$(awsc s3api get-bucket-policy --bucket "$S3_BUCKET" 2>&1 >/dev/null || true)"
  if [[ -z "$err" ]]; then
    S3_POLICY_ABSENT=0
  elif grep -q 'NoSuchBucketPolicy' <<<"$err"; then
    S3_POLICY_ABSENT=1
  fi

  if [[ "$S3_VERSIONING" == "Enabled" && "$S3_BPA_OK" == "1" \
        && "$S3_ENCRYPTION" == "AES256" && "$S3_POLICY_ABSENT" == "1" ]]; then
    S3_CONFIG_OK=1
  fi
}

# Write discovered IDs into .state.env (local file only, never AWS changes).
# Missing resources have their stale keys removed so provisioning recreates
# them. Sets SYNC_CHANGES to the number of local state updates.
sync_discovered_state() {
  local changed=0
  _state_update() {
    local key="$1" value="${2:-}" current
    current="$(grep -m1 "^${key}=" "$STATE_FILE" 2>/dev/null | cut -d= -f2- || true)"
    if [[ "$current" != "$value" ]]; then
      if [[ -n "$value" ]]; then state_set "$key" "$value"; else state_unset "$key"; fi
      return 0
    fi
    return 1
  }

  if _state_update VPC_ID "${VPC_ID:-}"; then changed=$((changed + 1)); fi
  if _state_update IGW_ID "${IGW_ID:-}"; then changed=$((changed + 1)); fi
  if _state_update PUBLIC_SUBNET_ID "${PUBLIC_SUBNET_ID:-}"; then changed=$((changed + 1)); fi
  if _state_update PRIVATE_SUBNET_ID "${PRIVATE_SUBNET_ID:-}"; then changed=$((changed + 1)); fi
  if _state_update PUBLIC_ROUTE_TABLE_ID "${PUBLIC_ROUTE_TABLE_ID:-}"; then changed=$((changed + 1)); fi
  if _state_update PRIVATE_ROUTE_TABLE_ID "${PRIVATE_ROUTE_TABLE_ID:-}"; then changed=$((changed + 1)); fi
  if _state_update SG_ID "${SG_ID:-}"; then changed=$((changed + 1)); fi
  if _state_update S3_BUCKET "${S3_BUCKET:-}"; then changed=$((changed + 1)); fi
  if _state_update INSTANCE_ID "${INSTANCE_ID:-}"; then changed=$((changed + 1)); fi
  if _state_update INSTANCE_AZ "${INSTANCE_AZ:-}"; then changed=$((changed + 1)); fi
  if _state_update EBS_VOLUME_ID "${EBS_VOLUME_ID:-}"; then changed=$((changed + 1)); fi
  if _state_update AMI_ID "${AMI_ID:-}"; then changed=$((changed + 1)); fi
  if _state_update PUBLIC_IP "${INSTANCE_PUBLIC_IP:-}"; then changed=$((changed + 1)); fi
  SYNC_CHANGES="$changed"
}

# ---------------------------------------------------------------------------
# S3 / photo availability checks
# ---------------------------------------------------------------------------
# Summarize current photo objects and object versions. Sets S3_CURRENT_OBJECTS
# and S3_TOTAL_VERSIONS and prints a compact table.
s3_photo_summary() {
  local current rows total
  current="$(awsc s3api list-objects-v2 --bucket "$S3_BUCKET" --prefix "$S3_PREFIX/" \
    --query 'Contents[].[Key,Size]' --output text 2>/dev/null || true)"
  rows="$(awsc s3api list-object-versions --bucket "$S3_BUCKET" --prefix "$S3_PREFIX/" \
    --query 'Versions[].[Key,IsLatest,Size]' --output text 2>/dev/null || true)"
  S3_CURRENT_OBJECTS="$(_line_count "$current")"
  S3_TOTAL_VERSIONS="$(_line_count "$rows")"
  printf '  Current photo objects : %s\n' "$S3_CURRENT_OBJECTS"
  printf '  Total object versions : %s\n' "$S3_TOTAL_VERSIONS"
  if [[ -n "$current" ]]; then
    printf '  Objects:\n'
    printf '%s\n' "$current" | awk -F'\t' '{printf "    %-28s %s bytes\n", $1, $2}'
  else
    printf '  Objects               : (none yet)\n'
  fi
}

# Verify that the instance role can list the photo bucket from inside the web
# container (this is the same credential path the application uses).
check_instance_s3_access() {
  local out
  out="$(ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" \
    "cd '$APP_REMOTE_DIR' && $REMOTE_COMPOSE exec -T web python -c \"import boto3; c=boto3.client('s3', region_name='$AWS_REGION'); r=c.list_objects_v2(Bucket='$S3_BUCKET', Prefix='$S3_PREFIX/', MaxKeys=1000); print('KeyCount=%d' % r.get('KeyCount', 0))\"" \
    2>&1 || true)"
  printf '%s\n' "$out"
  grep -q 'KeyCount=' <<<"$out"
}

# Probe a plant photo through the public app URL (follows the 302 redirect to
# the short-lived S3 presigned URL; the URL/signature is never printed).
check_photo_http() {
  local base="$1" plant_id="${2:-}" html first final
  if [[ -z "$plant_id" ]]; then
    html="$(curl -fsS --max-time 10 "$base/" 2>/dev/null || true)"
    plant_id="$(printf '%s' "$html" | grep -oE '/plants/[0-9]+/photo' | head -n 1 | grep -oE '[0-9]+' || true)"
  fi
  if [[ -z "$plant_id" ]]; then
    printf '  Photo route          : no plant with a photo found on the dashboard (nothing to probe)\n'
    return 0
  fi
  first="$(curl -s -o /dev/null --max-time 10 -w '%{http_code}' "$base/plants/$plant_id/photo" 2>/dev/null || true)"
  final="$(curl -fsSL --max-time 20 -o /dev/null -w '%{http_code} %{content_type} %{size_download}' \
    "$base/plants/$plant_id/photo" 2>/dev/null || true)"
  printf '  Photo route          : plant %s -> HTTP %s -> %s\n' "$plant_id" "${first:-000}" "${final:-request failed}"
  [[ "$final" == 200\ * ]]
}

# --- TOOLKIT DISCOVERY END ---
