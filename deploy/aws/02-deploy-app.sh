#!/usr/bin/env bash
# shellcheck disable=SC2029  # intentional: see comments at the relevant lines
# 02-deploy-app.sh - copy PlantRelay to the EC2 instance and start the stack.
#
# Steps:
#   1. Refresh the instance's public IP (it changes after every stop/start).
#   2. Wait for SSH and for the first-boot setup (Docker + EBS mount) to finish.
#   3. Copy the application files to APP_REMOTE_DIR with tar over SSH
#      (no Git remote is required; secrets and local files are never sent).
#   4. Create .env on the instance with freshly generated random secrets
#      (only if .env does not exist yet, so redeploys keep the database password).
#   5. Run: docker compose -f compose.yaml -f compose.aws.yaml up -d --build
#   6. Poll http://<public-ip>/health until the app is ready and print the URL.
#
# Usage:
#   ./02-deploy-app.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/aws/lib.sh
source "$SCRIPT_DIR/lib.sh"

load_config
load_state
preflight_aws
require_cmd ssh
require_cmd tar
require_cmd curl
setup_ssh_opts

[[ -n "${INSTANCE_ID:-}" ]] || die "No INSTANCE_ID in $STATE_FILE. Run ./01-provision.sh first."
[[ -n "${S3_BUCKET:-}" ]] || die "No S3_BUCKET in $STATE_FILE. Run ./01-provision.sh first."
[[ -f "$REPO_ROOT/app/__init__.py" ]] || die "Run this script from a complete copy of the PlantRelay repository."

step "1/5 Resolving the current public IP of instance $INSTANCE_ID"
PUBLIC_IP="$(refresh_public_ip)" || die "Cannot deploy: the instance is not running or has no public IP.
Start it in the Learner Lab / EC2 console and run this script again."
log "Instance $INSTANCE_ID is running at $PUBLIC_IP"

step "2/5 Waiting for SSH and the first-boot setup"
ssh_ready=0
for _ in $(seq 1 30); do
  if ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" "true" >/dev/null 2>&1; then
    ssh_ready=1
    break
  fi
  sleep 4
done
[[ "$ssh_ready" == "1" ]] || die "SSH to $SSH_USER@$PUBLIC_IP failed.
Check that SSH_CIDR in $CONFIG_FILE still matches your current public IP and that SSH_KEY_PATH is the lab key."

log "SSH works. Waiting for cloud-init (Docker install + EBS mount) - up to 6 minutes..."
bootstrap_ready=0
for _ in $(seq 1 72); do
  if ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" "test -f /var/lib/plantrelay-bootstrap-done" >/dev/null 2>&1; then
    bootstrap_ready=1
    break
  fi
  sleep 5
done
if [[ "$bootstrap_ready" != "1" ]]; then
  warn "First-boot setup did not finish. Last lines of /var/log/plantrelay-bootstrap.log:"
  ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" "sudo tail -n 30 /var/log/plantrelay-bootstrap.log" || true
  die "Bootstrap incomplete. Inspect the log above on the instance."
fi

# Confirm the EBS data volume is mounted and Docker Compose is available.
ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" \
  "set -e; mountpoint -q '$EBS_DATA_DIR' || { echo '$EBS_DATA_DIR is not mounted'; exit 1; }; docker compose version >/dev/null; df -h '$EBS_DATA_DIR' | tail -n 1"
log "Bootstrap complete: $EBS_DATA_DIR is mounted and Docker Compose is available"

step "3/5 Copying the application files to $APP_REMOTE_DIR on the instance"
# Only application files are sent. Local secrets (.env), virtualenvs, evidence,
# docs and deployment state never leave this machine.
tar -czf - -C "$REPO_ROOT" \
  app wsgi.py gunicorn.conf.py \
  requirements.txt requirements-dev.txt \
  Dockerfile .dockerignore compose.yaml compose.aws.yaml \
  scripts/ops-check.sh scripts/smoke_test.py scripts/seed_demo.py \
  | ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" \
    "sudo mkdir -p '$APP_REMOTE_DIR' && sudo chown '$SSH_USER:$SSH_USER' '$APP_REMOTE_DIR' && tar -xzf - -C '$APP_REMOTE_DIR'"
log "Files copied"

step "4/5 Preparing the environment file on the instance"
remote_env_setup="$(cat <<REMOTE
set -euo pipefail
cd '$APP_REMOTE_DIR'
if [ -f .env ]; then
  echo 'Keeping the existing .env (database password and app secret stay unchanged).'
else
  umask 077
  {
    echo 'APP_ENV=production'
    echo "APP_SECRET_KEY=\$(openssl rand -hex 24)"
    echo 'APP_PORT=$APP_PORT'
    echo 'POSTGRES_DB=plantrelay'
    echo 'POSTGRES_USER=plantrelay'
    echo "POSTGRES_PASSWORD=\$(openssl rand -hex 16)"
    echo 'STORAGE_BACKEND=$STORAGE_BACKEND'
    echo 'UPLOAD_DIR=/app/uploads'
    echo 'S3_BUCKET=$S3_BUCKET'
    echo 'S3_PREFIX=plants'
    echo 'AWS_REGION=$AWS_REGION'
    echo 'S3_PRESIGN_EXPIRY=$S3_PRESIGN_EXPIRY'
    echo 'MAX_UPLOAD_MB=5'
    echo 'GUNICORN_WORKERS=2'
    echo 'GUNICORN_THREADS=2'
    echo 'EBS_DATA_DIR=$EBS_DATA_DIR'
  } > .env
  echo 'Generated .env on the instance with fresh random secrets.'
fi
REMOTE
)"
printf '%s\n' "$remote_env_setup" | ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" "bash -s"

step "5/5 Building and starting the Compose stack (first build takes several minutes)"
if ! ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" \
  "cd '$APP_REMOTE_DIR' && $REMOTE_COMPOSE up -d --build"; then
  warn "docker compose up failed. Diagnostics from the instance:"
  ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" \
    "cd '$APP_REMOTE_DIR' && $REMOTE_COMPOSE ps -a && $REMOTE_COMPOSE logs --tail 40" || true
  die "Deployment failed - see the diagnostics above."
fi

log "Waiting for http://$PUBLIC_IP/health ..."
deadline=$((SECONDS + 240))
health=""
while ((SECONDS < deadline)); do
  if health="$(curl -fsS --max-time 5 "http://$PUBLIC_IP/health" 2>/dev/null)"; then
    break
  fi
  health=""
  sleep 3
done
if [[ -z "$health" ]]; then
  warn "The health endpoint did not respond within 4 minutes. Diagnostics from the instance:"
  ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" \
    "cd '$APP_REMOTE_DIR' && $REMOTE_COMPOSE ps -a && $REMOTE_COMPOSE logs --tail 40 web" || true
  die "Application did not become healthy."
fi

log "Health response: $health"
compact_health="${health// /}"
if [[ "$compact_health" != *'"storage":"'"$STORAGE_BACKEND"'"'* ]]; then
  warn "Health response does not report storage=$STORAGE_BACKEND. Check STORAGE_BACKEND in $APP_REMOTE_DIR/.env on the instance."
fi

cat <<SUMMARY

PlantRelay is deployed and healthy.

  Application : http://$PUBLIC_IP/
  Health      : http://$PUBLIC_IP/health
  Photo store : $STORAGE_BACKEND  (S3 bucket: $S3_BUCKET, presigned URL expiry: ${S3_PRESIGN_EXPIRY}s)
  SSH         : ssh -i "$SSH_KEY_PATH" $SSH_USER@$PUBLIC_IP

Next steps:
  python scripts/smoke_test.py --base-url http://$PUBLIC_IP
  python scripts/seed_demo.py --base-url http://$PUBLIC_IP     # optional synthetic demo data
  ./03-snapshot.sh                                              # EBS snapshot (after data exists)
  ./05-collect-evidence.sh                                      # collect cloud + runtime evidence

Remember: stopping and starting the instance changes its public IP. Run
./02-deploy-app.sh again (or ./05-collect-evidence.sh) to refresh it.
SUMMARY
