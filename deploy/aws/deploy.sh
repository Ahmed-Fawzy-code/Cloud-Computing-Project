#!/usr/bin/env bash
# deploy.sh - safely reuse PlantRelay AWS resources, then build/deploy the app.
#
# Existing resources are discovered from .state.env and Project tags. A fully
# absent deployment can be provisioned by the existing 01-provision.sh. A
# partial deployment is deliberately not auto-provisioned: 01-provision.sh is
# a first-run script, so blindly rerunning it could create duplicates. Review
# the inventory and repair only the missing resource(s) before retrying.
#
# Usage:
#   ./deploy.sh                 # plan, ask, then provision/redeploy
#   ./deploy.sh --dry-run       # read-only plan (no state or AWS changes)
#   ./deploy.sh --yes           # skip confirmation (explicit automation)
#   ./deploy.sh --help
#
# The deployment reuses 01-provision.sh and 02-deploy-app.sh. It never tears
# down or deletes resources. Rebuilding the app updates the running stack.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/aws/lib.sh
source "$SCRIPT_DIR/lib.sh"

DRY_RUN=0
AUTO_YES=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --yes) AUTO_YES=1 ;;
    -h|--help) sed -n '2,21p' "$0"; exit 0 ;;
    *) die "Unknown argument: $arg (use --dry-run, --yes or --help)" ;;
  esac
done

load_config
load_state
preflight_aws
require_cmd bash
require_cmd curl
require_cmd ssh
require_cmd tar
[[ -f "$REPO_ROOT/app/__init__.py" ]] || die "Run this script from a complete copy of the PlantRelay repository."

step "Read-only discovery of existing PlantRelay resources"
discover_infrastructure
check_s3_bucket_config

managed_count=0
for value in "${VPC_ID:-}" "${PUBLIC_SUBNET_ID:-}" "${PRIVATE_SUBNET_ID:-}" \
             "${IGW_ID:-}" "${PUBLIC_ROUTE_TABLE_ID:-}" "${PRIVATE_ROUTE_TABLE_ID:-}" \
             "${SG_ID:-}" "${INSTANCE_ID:-}" "${EBS_VOLUME_ID:-}"; do
  [[ -n "$value" ]] && managed_count=$((managed_count + 1))
done
[[ "${S3_BUCKET_EXISTS:-0}" == "1" ]] && managed_count=$((managed_count + 1))

infra_issues=()
if [[ -n "${VPC_ID:-}" ]]; then
  actual_vpc_cidr="$(awsc ec2 describe-vpcs --vpc-ids "$VPC_ID" --query 'Vpcs[0].CidrBlock' --output text 2>/dev/null || true)"
  [[ "$actual_vpc_cidr" == "$VPC_CIDR" ]] || infra_issues+=("VPC CIDR is $actual_vpc_cidr, expected $VPC_CIDR")
fi
if [[ -n "${PUBLIC_SUBNET_ID:-}" ]]; then
  [[ "${PUBLIC_SUBNET_CIDR_ACTUAL:-}" == "$PUBLIC_SUBNET_CIDR" ]] || infra_issues+=("public subnet CIDR differs from config.env")
  [[ "${PUBLIC_SUBNET_MAP_PUBLIC:-}" == "True" ]] || infra_issues+=("public subnet does not auto-assign public IPv4 addresses")
fi
if [[ -n "${PRIVATE_SUBNET_ID:-}" ]]; then
  [[ "${PRIVATE_SUBNET_CIDR_ACTUAL:-}" == "$PRIVATE_SUBNET_CIDR" ]] || infra_issues+=("private subnet CIDR differs from config.env")
fi
if [[ -n "${IGW_ID:-}" && "${IGW_ATTACHED:-0}" != "1" ]]; then
  infra_issues+=("Internet Gateway is not attached to the discovered VPC")
fi
if [[ -n "${PUBLIC_ROUTE_TABLE_ID:-}" ]] && { [[ "${PUBLIC_RT_HAS_IGW:-0}" != "1" ]] || [[ "${PUBLIC_RT_ASSOCIATED:-0}" != "1" ]]; }; then
  infra_issues+=("public route table is missing the IGW default route or public subnet association")
fi
if [[ -n "${PRIVATE_ROUTE_TABLE_ID:-}" ]] && { [[ "${PRIVATE_RT_ASSOCIATED:-0}" != "1" ]] || [[ "${PRIVATE_RT_DEFAULT_ROUTES:-0}" != "0" ]]; }; then
  infra_issues+=("private route table is not associated correctly or has a default route; inspect it manually")
fi
if [[ -n "${SG_ID:-}" ]]; then
  [[ "${SG_ALLOWS_HTTP:-0}" == "1" ]] || infra_issues+=("security group does not allow HTTP/80 from the public internet")
  [[ "${SG_HAS_DB_RULE:-0}" == "0" ]] || infra_issues+=("security group exposes a database port or all-traffic rule; review manually")
fi
if [[ -n "${INSTANCE_ID:-}" ]]; then
  [[ "$INSTANCE_IAM_PROFILE" == *"/$IAM_INSTANCE_PROFILE" ]] || infra_issues+=("EC2 instance profile does not match $IAM_INSTANCE_PROFILE")
  [[ -n "${INSTANCE_AZ:-}" && "$INSTANCE_AZ" == "$AZ" ]] || infra_issues+=("EC2 instance is not in planned AZ $AZ; preserve its current placement and review manually")
fi
if [[ -n "${EBS_VOLUME_ID:-}" ]]; then
  [[ "$EBS_STATE" == "in-use" ]] || infra_issues+=("data volume state is $EBS_STATE; deployment requires the existing data volume to be attached")
  if [[ "$EBS_STATE" == "in-use" ]]; then
    [[ "$EBS_ATTACHED_INSTANCE" == "$INSTANCE_ID" ]] || infra_issues+=("data volume is attached to a different instance")
    [[ "$EBS_ATTACHED_DEVICE" == "$EBS_DEVICE_NAME" ]] || infra_issues+=("data volume device differs from EBS_DEVICE_NAME")
  fi
  [[ "$EBS_AZ" == "$INSTANCE_AZ" ]] || infra_issues+=("data volume and instance are in different AZs")
  [[ "$EBS_SIZE" == "$EBS_SIZE_GB" ]] || infra_issues+=("data volume size differs from EBS_SIZE_GB")
  [[ "$EBS_TYPE" == "$EBS_VOLUME_TYPE" ]] || infra_issues+=("data volume type differs from EBS_VOLUME_TYPE")
  config_encrypted="$(grep -m1 '^EBS_ENCRYPTED=' "$CONFIG_FILE" 2>/dev/null | cut -d= -f2- | tr '[:upper:]' '[:lower:]' || true)"
  [[ "${config_encrypted:-true}" == "${EBS_ENCRYPTED,,}" ]] || infra_issues+=("data volume encryption differs from EBS_ENCRYPTED")
fi
if [[ "${S3_BUCKET_EXISTS:-0}" == "1" ]]; then
  [[ "$S3_BUCKET" == "$S3_BUCKET_EXPECTED" ]] || infra_issues+=("bucket name differs from expected $S3_BUCKET_EXPECTED; manual config review required")
  [[ "$S3_CONFIG_OK" == "1" ]] || infra_issues+=("S3 bucket security settings are not the expected versioned/private/SSE-S3 configuration")
fi

has_missing=0
(( ${#MISSING_RESOURCES[@]} == 0 )) || has_missing=1

cat <<PLAN

PlantRelay deployment plan
--------------------------
Region / AZ       : $AWS_REGION / $AZ
Existing resources: $managed_count managed resource group(s) found
Missing resources : ${MISSING_RESOURCES[*]:-none}
App storage       : $STORAGE_BACKEND
Action            :
PLAN
if (( managed_count == 0 )); then
  printf '  First deployment: invoke 01-provision.sh, then deploy with 02-deploy-app.sh.\n'
elif (( has_missing == 1 )); then
  printf '  Partial deployment: stop before provisioning to avoid duplicates; repair missing resources manually, then rerun.\n'
else
  printf '  Reuse existing resources; refresh instance address; build and health-check the app.\n'
fi
if (( ${#infra_issues[@]} > 0 )); then
  printf '\nInfrastructure mismatches (no changes made):\n'
  for issue in "${infra_issues[@]}"; do printf '  - %s\n' "$issue"; done
fi
if (( ${#DUPLICATE_WARNINGS[@]} > 0 )); then
  printf '\nDuplicate-resource warnings:\n'
  for issue in "${DUPLICATE_WARNINGS[@]}"; do printf '  - %s\n' "$issue"; done
fi
printf '\n'

if (( DRY_RUN == 1 )); then
  printf 'Dry run complete: no AWS resources, local state files, or application files were changed.\n'
  exit 0
fi

if (( ${#DUPLICATE_WARNINGS[@]} > 0 )); then
  die "Ambiguous duplicate resources were found. No deployment action was taken. Resolve the duplicate matches listed above, then rerun."
fi
if (( managed_count > 0 && has_missing == 1 )); then
  die "Partial infrastructure detected. No deployment action was taken. Run ./check-resources.sh, review the missing resource(s), and repair them before retrying; this avoids duplicate resources."
fi
if (( managed_count > 0 && ${#infra_issues[@]} > 0 )); then
  die "Infrastructure mismatches detected. No deployment action was taken. Resolve the listed topology/security/storage issues and retry."
fi

if (( AUTO_YES == 0 )); then
  if (( managed_count == 0 )); then
    confirm "This provisions new chargeable AWS resources. Continue?" \
      || die "Aborted by user. No AWS resources were changed."
  else
    confirm "This may start a stopped instance and rebuild/restart the PlantRelay app on the existing deployment. Continue?" \
      || die "Aborted by user. No AWS resources or app files were changed."
  fi
fi

if (( managed_count == 0 )); then
  # Clear stale resource IDs from a previously removed deployment so the
  # first-run provisioner does not mistake them for an active instance.
  sync_discovered_state
  step "Provisioning the first deployment (existing numbered provisioner)"
  # The outer deploy prompt already captured confirmation.
  bash "$SCRIPT_DIR/01-provision.sh" --yes
  load_state
else
  # Update local IDs only after the user accepted the plan. This does not
  # modify AWS; it allows a deployment with a missing/stale state file to reuse
  # the resources just discovered by tags.
  sync_discovered_state
  if [[ "${SYNC_CHANGES:-0}" != "0" ]]; then
    log "Refreshed $SYNC_CHANGES local deployment state value(s)."
  fi
fi

# A stop/start or a mobile ISP can change either the instance IP or admin IP.
# Opening SSH is restricted to the detected /32 and requires its own prompt.
load_state
if [[ -n "${INSTANCE_ID:-}" ]]; then
  discover_infrastructure
  if [[ -n "${SG_ID:-}" ]]; then
    ensure_ssh_access
  fi
  if [[ "${INSTANCE_STATE:-}" == "stopped" || "${INSTANCE_STATE:-}" == "stopping" ]]; then
    if (( AUTO_YES == 0 )); then
      confirm "Start EC2 instance $INSTANCE_ID? Instance runtime charges resume." \
        || die "Aborted before starting the instance."
    fi
    ensure_instance_running
  elif [[ "${INSTANCE_STATE:-}" != "running" && "${INSTANCE_STATE:-}" != "pending" ]]; then
    die "Instance $INSTANCE_ID is in state '${INSTANCE_STATE:-unknown}'. No start/deploy attempted."
  fi
fi

step "Deploying application using the existing app deploy script"
bash "$SCRIPT_DIR/02-deploy-app.sh"

# Refresh and verify that the application is using its instance role for S3.
load_config
load_state
setup_ssh_opts
PUBLIC_IP="$(refresh_public_ip)" || die "Deployment finished, but the instance address could not be refreshed."
if [[ "$STORAGE_BACKEND" == "s3" ]]; then
  step "Checking instance-profile access to the configured photo bucket"
  if check_instance_s3_access; then
    log "Instance role can list the configured S3 photo prefix."
  else
    die "The web container could not list the S3 photo bucket. Check the instance profile and bucket policy/permissions; no credentials were printed."
  fi
  check_photo_http "http://$PUBLIC_IP" || warn "No working photo was found through the public route. The app is healthy; upload a photo or review the S3 object permissions."
fi

cat <<SUMMARY

Deployment completed.

  Application : http://$PUBLIC_IP/
  Health      : http://$PUBLIC_IP/health
  S3 bucket   : ${S3_BUCKET:-not configured}

Existing resources were reused. No AWS resource was deleted.
SUMMARY
