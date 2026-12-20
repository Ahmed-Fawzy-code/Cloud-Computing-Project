#!/usr/bin/env bash
# shellcheck disable=SC2016  # intentional: see comments at the relevant lines
# ops-check.sh - read-only operational health snapshot for PlantRelay (R8).
#
# Shows: Compose service status, the /health endpoint, container resource use,
# disk usage (EBS mount on EC2), S3 bucket versioning (on EC2) and recent logs.
# Nothing is changed or restarted.
#
# Usage (same script works locally and on the EC2 instance):
#   bash scripts/ops-check.sh                 # local: from the repository root
#   bash scripts/ops-check.sh                 # EC2:   from /opt/plantrelay
#
# Exit code: 0 = all checks look good, 1 = at least one problem was detected.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "$SCRIPT_DIR/../compose.yaml" ]]; then
  ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
elif [[ -f "$SCRIPT_DIR/compose.yaml" ]]; then
  ROOT="$SCRIPT_DIR"
else
  echo "ERROR: cannot find compose.yaml near $SCRIPT_DIR" >&2
  exit 1
fi
cd "$ROOT" || exit 1

EBS_DIR="/mnt/plantrelay-data"
COMPOSE=(docker compose -f compose.yaml)
MODE="local"
if [[ -f compose.aws.yaml ]] && mountpoint -q "$EBS_DIR" 2>/dev/null; then
  COMPOSE+=(-f compose.aws.yaml)
  MODE="aws (EBS bind mounts)"
fi

# Read one KEY=VALUE from .env without executing the file.
env_value() {
  local key="$1" default="${2:-}"
  if [[ -f .env ]]; then
    local value
    # tr -d '\r' makes the script work with Windows (CRLF) .env files too.
    value="$(grep -E "^${key}=" .env | tail -n 1 | cut -d= -f2- | tr -d '\r' || true)"
    if [[ -n "$value" ]]; then
      printf '%s' "$value"
      return
    fi
  fi
  printf '%s' "$default"
}

APP_PORT_VALUE="$(env_value APP_PORT 8000)"
STORAGE_BACKEND_VALUE="$(env_value STORAGE_BACKEND local)"
S3_BUCKET_VALUE="$(env_value S3_BUCKET "")"
# OPS_CHECK_HOST can be overridden (e.g. when running this check from another container).
HEALTH_HOST="${OPS_CHECK_HOST:-127.0.0.1}"
HEALTH_URL="http://${HEALTH_HOST}:${APP_PORT_VALUE}/health"
ISSUES=0

issue() { ISSUES=$((ISSUES + 1)); printf '  [ISSUE] %s\n' "$*"; }

printf '=====================================================================\n'
printf 'PlantRelay operations check\n'
printf 'Time      : %s (UTC)\n' "$(date -u +%FT%TZ)"
printf 'Host      : %s\n' "$(hostname 2>/dev/null || echo unknown)"
printf 'Directory : %s\n' "$ROOT"
printf 'Mode      : %s\n' "$MODE"
printf '=====================================================================\n'

echo
echo '--- 1. Compose services -------------------------------------------------'
PS_OUTPUT="$("${COMPOSE[@]}" ps 2>&1)"
echo "$PS_OUTPUT"
RUNNING="$(echo "$PS_OUTPUT" | grep -cE 'Up|running' || true)"
HEALTHY="$(echo "$PS_OUTPUT" | grep -c '(healthy)' || true)"
if [[ "$HEALTHY" -lt 2 ]]; then
  issue "expected 2 healthy containers (web + db), found $HEALTHY (running: $RUNNING)"
fi

echo
echo "--- 2. Application health endpoint ($HEALTH_URL) ---"
HEALTH_BODY="$(curl -fsS --max-time 5 "$HEALTH_URL" 2>&1)"
HEALTH_RC=$?
if [[ "$HEALTH_RC" -eq 0 ]]; then
  echo "HTTP 200: $HEALTH_BODY"
else
  echo "$HEALTH_BODY"
  issue "/health did not return HTTP 200"
fi

echo
echo '--- 3. Container resource snapshot (docker stats --no-stream) -----------'
docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}\t{{.PIDs}}' 2>&1 || true

echo
echo '--- 4. Disk usage -------------------------------------------------------'
if [[ "$MODE" == aws* ]]; then
  echo "\$ findmnt $EBS_DIR"
  findmnt "$EBS_DIR" 2>&1 || issue "$EBS_DIR is not mounted"
  echo "\$ df -h $EBS_DIR /"
  df -h "$EBS_DIR" / 2>&1 || true
else
  echo "\$ df -h ."
  df -h . 2>&1 || true
fi
echo "\$ docker system df"
docker system df 2>&1 || true

echo
echo '--- 5. Photo storage ----------------------------------------------------'
echo "Storage backend (from .env): $STORAGE_BACKEND_VALUE"
if [[ "$MODE" == aws* && "$STORAGE_BACKEND_VALUE" == "s3" ]]; then
  if command -v aws >/dev/null 2>&1 && [[ -n "$S3_BUCKET_VALUE" ]]; then
    REGION_VALUE="$(env_value AWS_REGION us-east-1)"
    echo "S3 bucket: $S3_BUCKET_VALUE ($REGION_VALUE) - using the EC2 instance profile"
    echo -n 'Bucket versioning : '
    aws --no-cli-pager --region "$REGION_VALUE" s3api get-bucket-versioning --bucket "$S3_BUCKET_VALUE" --query 'Status' --output text 2>&1 || issue "could not read S3 bucket versioning"
    echo -n 'Object versions   : '
    aws --no-cli-pager --region "$REGION_VALUE" s3api list-object-versions --bucket "$S3_BUCKET_VALUE" --query 'length(Versions || `[]`)' --output text 2>&1 || issue "could not list S3 object versions"
    echo -n 'Presigned expiry  : '
    echo "$(env_value S3_PRESIGN_EXPIRY 300) seconds"
  else
    echo "(aws CLI or S3_BUCKET not available - skipping S3 check)"
  fi
else
  echo "(local mode or local storage backend - S3 check skipped)"
fi

echo
echo '--- 6. Recent web logs (last 12 lines) ----------------------------------'
"${COMPOSE[@]}" logs --tail 12 web 2>&1 || true

echo
echo '--- 7. Recent db logs (last 8 lines) ------------------------------------'
"${COMPOSE[@]}" logs --tail 8 db 2>&1 || true

echo
printf '=====================================================================\n'
if [[ "$ISSUES" -eq 0 ]]; then
  echo 'RESULT: OK - no problems detected.'
  exit 0
fi
echo "RESULT: $ISSUES problem(s) detected - see [ISSUE] lines above."
exit 1
