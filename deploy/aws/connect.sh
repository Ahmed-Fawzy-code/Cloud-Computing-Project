#!/usr/bin/env bash
# connect.sh - verify the AWS CLI, temporary Learner Lab credentials, session,
# identity and configured Region for the PlantRelay deployment toolkit.
#
# It is read-only: it never creates, changes or deletes AWS resources and it
# never prints access keys, secret keys or session tokens.
#
# Usage:
#   ./connect.sh          # run all connection checks
#   ./connect.sh --help
#
# Exit codes: 0 = connected and usable, 1 = a check failed.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/aws/lib.sh
source "$SCRIPT_DIR/lib.sh"

for arg in "$@"; do
  case "$arg" in
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) die "Unknown argument: $arg (use --help)" ;;
  esac
done

PROBLEMS=0
ok()   { printf '  [ OK ]   %s\n' "$*"; }
note() { printf '  [INFO]   %s\n' "$*"; }
bad()  { printf '  [FAIL]   %s\n' "$*"; PROBLEMS=$((PROBLEMS + 1)); }
warn_item() { printf '  [WARN]   %s\n' "$*"; }

printf '\nPlantRelay AWS connection check\n'
printf '================================\n'

# ---------------------------------------------------------------------------
# 1. AWS CLI installed?
# ---------------------------------------------------------------------------
maybe_load_aws_env
if command -v aws >/dev/null 2>&1; then
  aws_version="$(aws --version 2>&1 | head -n 1)"
  ok "AWS CLI installed: $aws_version"
else
  bad "AWS CLI is not installed or not on PATH."
  cat <<'HINT'
           Install AWS CLI v2 (https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html)
           or use WSL/Linux where it is installed. If it lives in ~/.local/bin, run:
             export PATH="$HOME/.local/bin:$PATH"
           or source the helper file that selects the lab credentials:
             . "$HOME/.plantrelay-aws/env.sh"
HINT
  printf '\nResult: NOT CONNECTED\n'
  exit 1
fi

# ---------------------------------------------------------------------------
# 2. Configuration (region / project / key) - read before the region check.
# ---------------------------------------------------------------------------
CONFIG_STATUS="present"
if [[ -f "$CONFIG_FILE" ]]; then
  load_config
  ok "Configuration file: $CONFIG_FILE"
else
  CONFIG_STATUS="missing"
  warn_item "Configuration file not found: $CONFIG_FILE"
  warn_item "Copy config.env.example to config.env before deploying (see docs/AWS_REDEPLOYMENT_GUIDE.md)."
  AWS_REGION="${AWS_REGION:-us-east-1}"
  PROJECT="${PROJECT:-plantrelay}"
  KEY_NAME="${KEY_NAME:-vockey}"
  SSH_KEY_PATH="${SSH_KEY_PATH:-}"
  S3_PREFIX="${S3_PREFIX:-plants}"
fi

# ---------------------------------------------------------------------------
# 3. Credentials configured? (never print their values)
# ---------------------------------------------------------------------------
creds_source=""
if [[ -n "${AWS_ACCESS_KEY_ID:-}" && -n "${AWS_SECRET_ACCESS_KEY:-}" ]]; then
  creds_source="environment variables (temporary lab credentials)"
elif aws configure get aws_access_key_id >/dev/null 2>&1; then
  creds_source="AWS CLI credentials file (${AWS_SHARED_CREDENTIALS_FILE:-~/.aws/credentials})"
fi

if [[ -n "$creds_source" ]]; then
  ok "AWS credentials configured via $creds_source"
else
  bad "No AWS credentials found (no environment variables and no CLI credentials file)."
  cat <<'HINT'
           In the Learner Lab: AWS Details -> AWS CLI -> copy the three export lines
           into this terminal (or update the credentials file used by
           ~/.plantrelay-aws/env.sh). Never commit or paste them into a file in the repo.
HINT
fi

token_present=0
[[ -n "${AWS_SESSION_TOKEN:-}" ]] && token_present=1
if [[ "$token_present" == "0" ]] && aws configure get aws_session_token >/dev/null 2>&1; then
  token_present=1
fi
if [[ "$token_present" == "1" ]]; then
  ok "Temporary session token present (value not displayed)"
else
  warn_item "No session token detected. Learner Lab credentials are temporary and include one; permanent keys are not expected here."
fi

# ---------------------------------------------------------------------------
# 4. Region configuration
# ---------------------------------------------------------------------------
case "${AWS_REGION:-}" in
  us-east-1|us-west-2) ok "Configured Region: $AWS_REGION (permitted by Learner Lab)" ;;
  *) bad "AWS_REGION='${AWS_REGION:-}' is not us-east-1 or us-west-2 (Learner Lab restriction)." ;;
esac
cli_region="$(aws configure get region 2>/dev/null || true)"
if [[ -n "$cli_region" && "$cli_region" != "$AWS_REGION" ]]; then
  warn_item "AWS CLI default region is '$cli_region' but config.env uses '$AWS_REGION'; all toolkit commands pin --region '$AWS_REGION'."
elif [[ -z "$cli_region" ]]; then
  note "No default region in the AWS CLI config; the toolkit pins --region '$AWS_REGION' explicitly."
fi
if [[ "$CONFIG_STATUS" == "present" ]]; then
  region_probe="$(aws --no-cli-pager --region "$AWS_REGION" ec2 describe-regions \
    --region-names "$AWS_REGION" --query 'Regions[0].RegionName' --output text 2>/dev/null || true)"
  if [[ "$region_probe" == "$AWS_REGION" ]]; then
    ok "Region '$AWS_REGION' is reachable with these credentials."
  else
    warn_item "Could not confirm Region '$AWS_REGION' with ec2:DescribeRegions (permissions or network); continuing with the STS check."
  fi
fi

# ---------------------------------------------------------------------------
# 5. Identity and Learner Lab session (sts:GetCallerIdentity)
# ---------------------------------------------------------------------------
errfile="$(mktemp)"
trap 'rm -f "$errfile"' EXIT

identity=""
if identity="$(aws --no-cli-pager --region "$AWS_REGION" sts get-caller-identity \
      --query '[Account,Arn,UserId]' --output text 2>"$errfile")"; then
  account="$(printf '%s\n' "$identity" | awk -F'\t' '{print $1}')"
  arn="$(printf '%s\n' "$identity" | awk -F'\t' '{print $2}')"
  user_id="$(printf '%s\n' "$identity" | awk -F'\t' '{print $3}')"
  ok "STS identity verified:"
  printf '             Account : %s\n' "$account"
  printf '             ARN     : %s\n' "$arn"
  printf '             UserId  : %s\n' "$user_id"

  if [[ "$arn" == *":assumed-role/voclabs/"* ]]; then
    ok "Learner Lab session is ACTIVE (assumed-role/voclabs temporary credentials)."
  else
    warn_item "STS works, but this is not the Learner Lab assumed-role (voclabs). If you are not in the lab, make sure these credentials may create EC2/S3 resources."
  fi
else
  err_text="$(cat "$errfile" 2>/dev/null || true)"
  err_code="$(printf '%s' "$err_text" | grep -oE '\([A-Za-z0-9]+\)' | head -n 1 | tr -d '()' || true)"
  case "$err_text" in
    *ExpiredToken*|*"token included in the request is expired"*|*"security token included in the request is expired"*)
      bad "Learner Lab session has EXPIRED (ExpiredToken)."
      printf '           Click Start Lab, then AWS Details -> AWS CLI and refresh the three credentials.\n'
      ;;
    *InvalidClientTokenId*|*UnrecognizedClientException*|*SignatureDoesNotMatch*)
      bad "AWS rejected the credentials (${err_code:-invalid token}). They are invalid or expired."
      printf '           Refresh the temporary credentials from Learner Lab -> AWS Details -> AWS CLI.\n'
      ;;
    *NoCredentials*|*"Unable to locate credentials"*)
      bad "No AWS credentials were found (NoCredentials)."
      printf '           Export the three Learner Lab CLI variables or update the credentials file, then retry.\n'
      ;;
    *)
      bad "STS GetCallerIdentity failed${err_code:+ (AWS error code: $err_code)}."
      printf '           Check the lab session, credentials and network, then run: aws sts get-caller-identity\n'
      ;;
  esac
fi

# ---------------------------------------------------------------------------
# 6. Lab key pair and SSH key file (warnings only)
# ---------------------------------------------------------------------------
if [[ "$CONFIG_STATUS" == "present" ]]; then
  keypair="$(aws --no-cli-pager --region "$AWS_REGION" ec2 describe-key-pairs \
    --key-names "$KEY_NAME" --query 'KeyPairs[0].KeyName' --output text 2>/dev/null || true)"
  if [[ "$keypair" == "$KEY_NAME" ]]; then
    ok "EC2 key pair '$KEY_NAME' exists in $AWS_REGION."
  else
    warn_item "EC2 key pair '$KEY_NAME' was not found in $AWS_REGION; provisioning a new instance would fail."
  fi

  if [[ -n "${SSH_KEY_PATH:-}" ]]; then
    key_path="$SSH_KEY_PATH"
    case "$key_path" in "~/"*) key_path="$HOME/${key_path#\~/}" ;; esac
    if [[ -r "$key_path" ]]; then
      ok "SSH private key is readable: $key_path"
    else
      warn_item "SSH private key is not readable: $key_path (deployment needs it for SSH)."
    fi
  else
    warn_item "SSH_KEY_PATH is not set in config.env (deployment needs the lab private key)."
  fi
fi

# ---------------------------------------------------------------------------
# Result
# ---------------------------------------------------------------------------
printf '\n'
if (( PROBLEMS == 0 )); then
  printf 'Result: CONNECTED - AWS CLI, temporary credentials, session and Region are usable.\n'
  printf 'Next:   ./check-resources.sh   (inventory/recovery)   ./deploy.sh   (provision + deploy)\n\n'
  exit 0
fi
printf 'Result: NOT CONNECTED - fix the FAIL item(s) above and run ./connect.sh again.\n\n'
exit 1
