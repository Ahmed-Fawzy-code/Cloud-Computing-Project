#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2028,SC2029  # intentional: JMESPath backticks, literal echo, remote command strings
# 05-collect-evidence.sh - collect non-sensitive AWS + runtime evidence (T1, T2, T4, T6, T7, R8).
#
# Writes timestamped text files to evidence/aws/. Nothing here is destructive:
# it only describes resources, reads logs and performs reachability probes.
#
# No secrets are captured: environment files, access keys and presigned URL
# signatures are never written to the evidence files (the presigned redirect
# check redacts the signature).
#
# Usage:
#   ./05-collect-evidence.sh                     # refresh public IP automatically
#   ./05-collect-evidence.sh --plant-id 1        # also capture the presigned photo redirect for plant 1
#
# Tip: run scripts/smoke_test.py and scripts/seed_demo.py against the public
# URL first, so the S3 version listing and logs show real activity.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/aws/lib.sh
source "$SCRIPT_DIR/lib.sh"

PHOTO_PLANT_ID=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --plant-id)
      [[ $# -ge 2 ]] || die "--plant-id needs a value"
      PHOTO_PLANT_ID="$2"; shift 2 ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) die "Unknown argument: $1 (use --plant-id N or --help)" ;;
  esac
done

load_config
load_state
preflight_aws
require_cmd ssh
require_cmd curl
setup_ssh_opts

[[ -n "${INSTANCE_ID:-}" ]] || die "No INSTANCE_ID in $STATE_FILE. Run ./01-provision.sh first."

EVIDENCE_DIR="$REPO_ROOT/evidence/aws"
mkdir -p "$EVIDENCE_DIR"

ev_header() {
  printf 'Generated: %s (UTC)\n' "$(date -u +%FT%TZ)"
  printf 'Title    : %s\n' "$1"
  printf 'Region   : %s\n\n' "$AWS_REGION"
}

# capture <filename> <title> <command...> - run one command and store its output.
capture() {
  local filename="$1" title="$2"
  shift 2
  local out="$EVIDENCE_DIR/$filename"
  {
    ev_header "$title"
    printf '$ %s\n\n' "$*"
    "$@" 2>&1 || printf '\n[command exited with code %s]\n' "$?"
  } >"$out"
  log "wrote evidence/aws/$filename"
}

# Run a command on the EC2 instance.
remote() {
  ssh "${SSH_OPTS[@]}" "$SSH_USER@$PUBLIC_IP" "$1"
}

# TCP reachability probe used for the blocked-path tests. Prints a verdict line.
probe_tcp() {
  local host="$1" port="$2"
  local py=""
  if command -v python3 >/dev/null 2>&1; then py="python3"; elif command -v python >/dev/null 2>&1; then py="python"; fi
  if [[ -n "$py" ]]; then
    "$py" - "$host" "$port" <<'PY'
import socket, sys
host, port = sys.argv[1], int(sys.argv[2])
sock = socket.socket()
sock.settimeout(5)
try:
    sock.connect((host, port))
    print(f"RESULT: connected to {host}:{port} (UNEXPECTED - the path should be blocked)")
except OSError as exc:
    print(f"RESULT: could not connect to {host}:{port} -> {type(exc).__name__}: {exc} (path is blocked as expected)")
finally:
    sock.close()
PY
  else
    if timeout 5 bash -c "exec 3<>/dev/tcp/$host/$port" 2>/dev/null; then
      echo "RESULT: connected to $host:$port (UNEXPECTED - the path should be blocked)"
    else
      echo "RESULT: could not connect to $host:$port (path is blocked as expected)"
    fi
  fi
}

step "Refreshing the instance public IP"
PUBLIC_IP="$(refresh_public_ip)" || die "The instance is not running. Start it and run this script again."
log "Instance $INSTANCE_ID is at $PUBLIC_IP"

# ---------------------------------------------------------------------------
step "Collecting AWS configuration evidence"
# ---------------------------------------------------------------------------
capture "01-aws-identity.txt" "AWS CLI caller identity (temporary Learner Lab credentials)" \
  awsc sts get-caller-identity

{
  ev_header "VPC, subnets, Internet Gateway, route tables and security group"
  echo '$ aws ec2 describe-vpcs --vpc-ids <VPC_ID>'
  awsc ec2 describe-vpcs --vpc-ids "${VPC_ID:-}" 2>&1 || true
  echo
  echo '$ aws ec2 describe-subnets --filters Name=vpc-id,Values=<VPC_ID>'
  awsc ec2 describe-subnets --filters "Name=vpc-id,Values=${VPC_ID:-}" \
    --query 'Subnets[].{Name:Tags[?Key==`Name`]|[0].Value,SubnetId:SubnetId,CidrBlock:CidrBlock,AvailabilityZone:AvailabilityZone,MapPublicIpOnLaunch:MapPublicIpOnLaunch,RouteTableId:Associations[0].RouteTableId}' \
    --output table 2>&1 || true
  echo
  echo '$ aws ec2 describe-internet-gateways --filters Name=attachment.vpc-id,Values=<VPC_ID>'
  awsc ec2 describe-internet-gateways --filters "Name=attachment.vpc-id,Values=${VPC_ID:-}" \
    --query 'InternetGateways[].{InternetGatewayId:InternetGatewayId,Attachments:Attachments[].State}' \
    --output table 2>&1 || true
  echo
  echo '$ aws ec2 describe-route-tables --filters Name=vpc-id,Values=<VPC_ID>'
  echo '   (public table has 0.0.0.0/0 -> igw-...; private table has ONLY the local VPC route)'
  awsc ec2 describe-route-tables --filters "Name=vpc-id,Values=${VPC_ID:-}" \
    --query 'RouteTables[].{Name:Tags[?Key==`Name`]|[0].Value,RouteTableId:RouteTableId,AssociatedSubnets:Associations[?!Main].SubnetId|[],Routes:Routes[].{Destination:DestinationCidrBlock,Target:GatewayId||NatGatewayId||LocalGatewayId||TransitGatewayId}}' \
    --output json 2>&1 || true
  echo
  echo '$ aws ec2 describe-security-groups --group-ids <SG_ID>'
  echo '   (only TCP 80 from 0.0.0.0/0 and TCP 22 from SSH_CIDR - no database rule)'
  awsc ec2 describe-security-groups --group-ids "${SG_ID:-}" \
    --query 'SecurityGroups[].{GroupName:GroupName,GroupId:GroupId,Ingress:IpPermissions[].{Protocol:IpProtocol,FromPort:FromPort,ToPort:ToPort,Ranges:IpRanges[].CidrIp},Egress:IpPermissionsEgress[].{Protocol:IpProtocol,Ranges:IpRanges[].CidrIp}}' \
    --output json 2>&1 || true
} >"$EVIDENCE_DIR/02-network-vpc.txt"
log "wrote evidence/aws/02-network-vpc.txt"

{
  ev_header "EC2 instance configuration and status checks"
  echo '$ aws ec2 describe-instances --instance-ids <INSTANCE_ID> (selected fields)'
  awsc ec2 describe-instances --instance-ids "${INSTANCE_ID:-}" \
    --query 'Reservations[0].Instances[0].{InstanceId:InstanceId,State:State.Name,InstanceType:InstanceType,ImageId:ImageId,AvailabilityZone:Placement.AvailabilityZone,SubnetId:SubnetId,VpcId:VpcId,PrivateIp:PrivateIpAddress,PublicIp:PublicIpAddress,KeyName:KeyName,IamInstanceProfile:IamInstanceProfile.Arn,MetadataOptions:MetadataOptions,BlockDevices:BlockDeviceMappings[].{Device:DeviceName,VolumeId:Ebs.VolumeId,DeleteOnTermination:Ebs.DeleteOnTermination}}' \
    --output json 2>&1 || true
  echo
  echo '$ aws ec2 describe-instance-status --instance-ids <INSTANCE_ID> --include-all-instances'
  awsc ec2 describe-instance-status --instance-ids "${INSTANCE_ID:-}" --include-all-instances \
    --query 'InstanceStatuses[].{InstanceId:InstanceId,AvailabilityZone:AvailabilityZone,InstanceState:InstanceState.Name,InstanceStatus:InstanceStatus.Status,SystemStatus:SystemStatus.Status}' \
    --output json 2>&1 || true
} >"$EVIDENCE_DIR/03-ec2-instance.txt"
log "wrote evidence/aws/03-ec2-instance.txt"

{
  ev_header "EBS data volume and snapshots (same AZ as the instance)"
  echo '$ aws ec2 describe-volumes --filters Name=tag:Project,Values=<PROJECT>'
  awsc ec2 describe-volumes --filters "Name=tag:Project,Values=$PROJECT" \
    --query 'Volumes[].{Name:Tags[?Key==`Name`]|[0].Value,VolumeId:VolumeId,State:State,SizeGiB:Size,VolumeType:VolumeType,AvailabilityZone:AvailabilityZone,Encrypted:Encrypted,Attachments:Attachments[].{InstanceId:InstanceId,Device:Device,State:State}}' \
    --output json 2>&1 || true
  echo
  echo '$ aws ec2 describe-snapshots --owner-ids self --filters Name=tag:Project,Values=<PROJECT>'
  awsc ec2 describe-snapshots --owner-ids self --filters "Name=tag:Project,Values=$PROJECT" \
    --query 'Snapshots[].{SnapshotId:SnapshotId,State:State,VolumeId:VolumeId,VolumeSizeGiB:VolumeSize,StartTime:StartTime,Description:Description}' \
    --output json 2>&1 || true
  echo
  echo '--- Snapshot log (deploy/aws/.snapshots.log) ---'
  if [[ -f "$SNAPSHOT_LOG" ]]; then cat "$SNAPSHOT_LOG"; else echo "(no snapshots taken yet)"; fi
} >"$EVIDENCE_DIR/04-ebs-volumes.txt"
log "wrote evidence/aws/04-ebs-volumes.txt"

{
  ev_header "S3 photo bucket: versioning, Block Public Access, encryption, object versions"
  echo '$ aws s3api get-bucket-versioning --bucket <S3_BUCKET>'
  awsc s3api get-bucket-versioning --bucket "${S3_BUCKET:-}" 2>&1 || true
  echo
  echo '$ aws s3api get-public-access-block --bucket <S3_BUCKET>'
  awsc s3api get-public-access-block --bucket "${S3_BUCKET:-}" 2>&1 || true
  echo
  echo '$ aws s3api get-bucket-encryption --bucket <S3_BUCKET>'
  awsc s3api get-bucket-encryption --bucket "${S3_BUCKET:-}" 2>&1 || true
  echo
  echo '$ aws s3api get-bucket-policy-status --bucket <S3_BUCKET>  (expected: NoSuchBucketPolicy - the bucket is private)'
  awsc s3api get-bucket-policy-status --bucket "${S3_BUCKET:-}" 2>&1 || true
  echo
  echo '$ aws s3api list-object-versions --bucket <S3_BUCKET> (summarised)'
  awsc s3api list-object-versions --bucket "${S3_BUCKET:-}" \
    --query '{Versions: Versions[].{Key:Key,VersionId:VersionId,IsLatest:IsLatest,Size:Size,LastModified:LastModified}, DeleteMarkers: DeleteMarkers[].{Key:Key,VersionId:VersionId}}' \
    --output json 2>&1 || true
} >"$EVIDENCE_DIR/05-s3-bucket.txt"
log "wrote evidence/aws/05-s3-bucket.txt"

{
  ev_header "IAM: instance profile used by EC2 (Learner Lab pre-provisioned role)"
  echo 'Note: Learner Lab normally blocks iam:CreateRole / CreatePolicy. The workload uses the'
  echo 'pre-provisioned LabInstanceProfile / LabRole; no access keys are stored on the instance.'
  echo
  echo '$ aws iam get-instance-profile --instance-profile-name <IAM_INSTANCE_PROFILE>'
  awsc iam get-instance-profile --instance-profile-name "$IAM_INSTANCE_PROFILE" \
    --query 'InstanceProfile.{InstanceProfileName:InstanceProfileName,Arn:Arn,Roles:Roles[].{RoleName:RoleName,Arn:Arn}}' \
    --output json 2>&1 || true
  echo
  echo '$ aws iam list-attached-role-policies --role-name LabRole'
  awsc iam list-attached-role-policies --role-name LabRole 2>&1 || true
  echo
  echo '$ aws iam list-role-policies --role-name LabRole'
  awsc iam list-role-policies --role-name LabRole 2>&1 || true
  echo
  echo '$ aws iam get-role --role-name LabRole (selected fields)'
  awsc iam get-role --role-name LabRole \
    --query 'Role.{RoleName:RoleName,Arn:Arn,CreateDate:CreateDate,MaxSessionDuration:MaxSessionDuration}' \
    --output json 2>&1 || true
} >"$EVIDENCE_DIR/06-iam-role.txt"
log "wrote evidence/aws/06-iam-role.txt"

# ---------------------------------------------------------------------------
step "Collecting application and runtime evidence"
# ---------------------------------------------------------------------------
{
  ev_header "Public application endpoints (T1 reachability)"
  echo '$ curl -fsS http://<PUBLIC_IP>/health'
  curl -fsS --max-time 10 "http://$PUBLIC_IP/health" 2>&1 || echo "[health request failed]"
  echo
  echo
  echo '$ curl -fsS -o /dev/null -w "HTTP %{http_code}, %{size_download} bytes, %{time_total}s\n" http://<PUBLIC_IP>/'
  curl -fsS --max-time 10 -o /dev/null -w 'HTTP %{http_code}, %{size_download} bytes, %{time_total}s\n' "http://$PUBLIC_IP/" 2>&1 || echo "[dashboard request failed]"
  echo
  echo '$ curl -fsSI http://<PUBLIC_IP>/ (response headers)'
  curl -fsSI --max-time 10 "http://$PUBLIC_IP/" 2>&1 || true
} >"$EVIDENCE_DIR/07-app-http.txt"
log "wrote evidence/aws/07-app-http.txt"

{
  ev_header "Docker Compose status, health, resources and recent logs on EC2 (T2, R8)"
  echo '$ docker compose -f compose.yaml -f compose.aws.yaml ps'
  remote "cd '$APP_REMOTE_DIR' && $REMOTE_COMPOSE ps" 2>&1 || true
  echo
  echo '$ docker stats --no-stream'
  remote "docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}\t{{.PIDs}}'" 2>&1 || true
  echo
  echo '$ docker images plantrelay-web:local'
  remote "docker images plantrelay-web:local --format 'table {{.Repository}}:{{.Tag}}\t{{.Size}}\t{{.CreatedSince}}'" 2>&1 || true
  echo
  echo '$ docker compose logs --tail 25 web'
  remote "cd '$APP_REMOTE_DIR' && $REMOTE_COMPOSE logs --tail 25 web" 2>&1 || true
  echo
  echo '$ docker compose logs --tail 15 db'
  remote "cd '$APP_REMOTE_DIR' && $REMOTE_COMPOSE logs --tail 15 db" 2>&1 || true
} >"$EVIDENCE_DIR/08-runtime-docker.txt"
log "wrote evidence/aws/08-runtime-docker.txt"

{
  ev_header "EBS data volume mounted in the instance and used by the containers (R4)"
  echo '$ findmnt /mnt/plantrelay-data'
  remote "findmnt /mnt/plantrelay-data" 2>&1 || true
  echo
  echo '$ df -h /mnt/plantrelay-data /'
  remote "df -h /mnt/plantrelay-data /" 2>&1 || true
  echo
  echo '$ lsblk -l -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT'
  remote "lsblk -l -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT" 2>&1 || true
  echo
  echo '$ grep plantrelay-data /etc/fstab'
  remote "grep plantrelay-data /etc/fstab" 2>&1 || true
  echo
  echo '$ ls -ld /mnt/plantrelay-data/postgres /mnt/plantrelay-data/uploads'
  remote "ls -ld /mnt/plantrelay-data/postgres /mnt/plantrelay-data/uploads" 2>&1 || true
  echo
  echo '$ docker inspect <db container> mount for /var/lib/postgresql/data'
  remote "cd '$APP_REMOTE_DIR' && docker inspect \$(docker compose -f compose.yaml -f compose.aws.yaml ps -q db) --format '{{range .Mounts}}{{.Type}} {{.Source}} -> {{.Destination}} (rw={{.RW}}){{println}}{{end}}'" 2>&1 || true
  echo
  echo '$ systemctl is-active docker; docker --version; docker compose version'
  remote "systemctl is-active docker; docker --version; docker compose version" 2>&1 || true
} >"$EVIDENCE_DIR/09-ebs-mount.txt"
log "wrote evidence/aws/09-ebs-mount.txt"

{
  ev_header "Network path tests on EC2 (R2, T6): allowed and blocked paths"
  echo 'Expected results:'
  echo '  * web container -> db:5432 over the Compose network : ALLOWED'
  echo '  * administrator machine -> <PUBLIC_IP>:80 (HTTP)     : ALLOWED'
  echo '  * administrator machine -> <PUBLIC_IP>:5432          : BLOCKED (no security group rule, no published port)'
  echo '  * host -> database container port mapping            : NONE ({"5432/tcp":null})'
  echo
  echo '--- Allowed path 1: web container connects to db:5432 over the private Compose network ---'
  echo '$ docker compose exec -T web python -c "socket.create_connection((\"db\", 5432), 3)"'
  remote "cd '$APP_REMOTE_DIR' && $REMOTE_COMPOSE exec -T web python -c \"import socket; s=socket.create_connection(('db', 5432), 3); print('connected to db:5432 from the web container, peer =', s.getpeername()); s.close()\"" 2>&1 || true
  echo
  echo '--- Allowed path 2: administrator machine reaches the public HTTP endpoint ---'
  echo "\$ curl -fsS -o /dev/null -w 'HTTP %{http_code}\\n' http://$PUBLIC_IP/health"
  curl -fsS --max-time 10 -o /dev/null -w 'HTTP %{http_code}\n' "http://$PUBLIC_IP/health" 2>&1 || echo "[HTTP request failed]"
  echo
  echo '--- Blocked path 1: administrator machine tries to reach PostgreSQL on the public IP ---'
  echo "\$ probe_tcp $PUBLIC_IP 5432"
  probe_tcp "$PUBLIC_IP" 5432
  echo
  echo '--- Blocked path 2: database container has no published host port ---'
  echo '$ docker compose port db 5432'
  remote "cd '$APP_REMOTE_DIR' && $REMOTE_COMPOSE port db 5432" 2>&1 || true
  echo '$ docker inspect <db container> --format "{{json .NetworkSettings.Ports}}"'
  remote "docker inspect \$(cd '$APP_REMOTE_DIR' && $REMOTE_COMPOSE ps -q db) --format '{{json .NetworkSettings.Ports}}'" 2>&1 || true
  echo
  echo '--- Blocked path 3: private subnet route table has no Internet Gateway route ---'
  echo '$ aws ec2 describe-route-tables --route-table-ids <PRIVATE_ROUTE_TABLE_ID>'
  awsc ec2 describe-route-tables --route-table-ids "${PRIVATE_ROUTE_TABLE_ID:-}" \
    --query 'RouteTables[].{RouteTableId:RouteTableId,Routes:Routes[].{Destination:DestinationCidrBlock,Gateway:GatewayId}}' \
    --output json 2>&1 || true
  echo
  echo '--- Security group ingress rules (no database port) ---'
  awsc ec2 describe-security-groups --group-ids "${SG_ID:-}" \
    --query 'SecurityGroups[].IpPermissions[].{Protocol:IpProtocol,FromPort:FromPort,ToPort:ToPort,Cidrs:IpRanges[].CidrIp}' \
    --output json 2>&1 || true
} >"$EVIDENCE_DIR/10-network-tests.txt"
log "wrote evidence/aws/10-network-tests.txt"

{
  ev_header "S3 controlled access: photo route redirects to a short-lived presigned URL (T4)"
  if [[ -n "$PHOTO_PLANT_ID" ]]; then
    echo "\$ curl -fsSI http://$PUBLIC_IP/plants/$PHOTO_PLANT_ID/photo  (X-Amz-Signature redacted)"
    curl -fsSI --max-time 10 "http://$PUBLIC_IP/plants/$PHOTO_PLANT_ID/photo" 2>&1 \
      | sed -E 's/(X-Amz-Signature=)[0-9A-Fa-f]+/\1<redacted>/g; s/(X-Amz-Credential=)[^&]+/\1<redacted>/g; s/(X-Amz-Security-Token=)[^&]+/\1<redacted>/g' || true
    echo
    echo 'Expected: HTTP 302 with Location pointing at https://<bucket>.s3.<region>.amazonaws.com/plants/<id>/photo'
    echo 'and X-Amz-Expires=<S3_PRESIGN_EXPIRY> (short-lived, signed with the EC2 instance-role credentials).'
  else
    echo "(Skipped: re-run with --plant-id <id> for a plant that has a photo.)"
  fi
  echo
  echo '--- Bucket is private: an unsigned request to the object URL is denied ---'
  if [[ -n "${S3_BUCKET:-}" && -n "$PHOTO_PLANT_ID" ]]; then
    echo "\$ curl -s -o /dev/null -w 'HTTP %{http_code}\\n' https://$S3_BUCKET.s3.$AWS_REGION.amazonaws.com/plants/$PHOTO_PLANT_ID/photo"
    curl -s --max-time 10 -o /dev/null -w 'HTTP %{http_code}\n' \
      "https://$S3_BUCKET.s3.$AWS_REGION.amazonaws.com/plants/$PHOTO_PLANT_ID/photo" 2>&1 || true
    echo 'Expected: HTTP 403 (AccessDenied) without a valid presigned signature.'
  fi
} >"$EVIDENCE_DIR/11-s3-presigned-redirect.txt"
log "wrote evidence/aws/11-s3-presigned-redirect.txt"

cat <<DONE

Evidence written to evidence/aws/ (generated from real AWS API responses and the running instance).
Files:
  01-aws-identity.txt        07-app-http.txt
  02-network-vpc.txt         08-runtime-docker.txt
  03-ec2-instance.txt        09-ebs-mount.txt
  04-ebs-volumes.txt         10-network-tests.txt
  05-s3-bucket.txt           11-s3-presigned-redirect.txt
  06-iam-role.txt

Reminder: screenshots (EC2 console, S3 console, browser app) must be taken by
you - see docs/EVIDENCE_CHECKLIST.md for exactly what each screenshot must show.
DONE
