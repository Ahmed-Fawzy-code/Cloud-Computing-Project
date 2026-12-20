<#
.SYNOPSIS
  Safely reconnect to the PlantRelay EC2 deployment from Windows PowerShell.
.DESCRIPTION
  Uses the AWS CLI in WSL (no credentials are embedded or displayed). If the
  instance is stopped, asks before starting it, waits for health checks, reads
  the new public IP, and probes /health. It runs the existing 02-deploy-app.sh
  only if the app remains unhealthy and the user approves that rebuild.
.PARAMETER DryRun
  Read-only inventory and plan. Does not start EC2 or deploy the app.
.PARAMETER SkipDeploy
  Never offer to redeploy if the health endpoint stays unavailable.
.PARAMETER Yes
  Skip the EC2 start confirmation. Does not automatically approve a rebuild.
.EXAMPLE
  .\reconnect.ps1 -DryRun
.EXAMPLE
  .\reconnect.ps1
#>
[CmdletBinding()]
param(
  [switch]$DryRun,
  [switch]$SkipDeploy,
  [switch]$Yes
)

$ErrorActionPreference = 'Stop'
$ToolkitDir = $PSScriptRoot
$ConfigPath = Join-Path $ToolkitDir 'config.env'
$StatePath = Join-Path $ToolkitDir '.state.env'

function Read-EnvFile([string]$Path) {
  $values = @{}
  if (-not (Test-Path -LiteralPath $Path)) { return $values }
  foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
    $trimmed = $line.Trim()
    if (-not $trimmed -or $trimmed.StartsWith('#')) { continue }
    $separator = $trimmed.IndexOf('=')
    if ($separator -lt 1) { continue }
    $key = $trimmed.Substring(0, $separator).Trim()
    $value = $trimmed.Substring($separator + 1).Trim()
    $values[$key] = $value
  }
  return $values
}

function ConvertTo-BashLiteral([string]$Value) {
  $singleQuote = "'"
  $escapedQuote = "'" + "\" + "'" + "'"
  return $singleQuote + $Value.Replace($singleQuote, $escapedQuote) + $singleQuote
}

function ConvertTo-WslPath([string]$Path) {
  $fullPath = [System.IO.Path]::GetFullPath($Path)
  if ($fullPath -match '^([A-Za-z]):\\(.*)$') {
    $drive = $Matches[1].ToLowerInvariant()
    $tail = $Matches[2].Replace('\', '/')
    return "/mnt/$drive/$tail"
  }
  throw "Path '$fullPath' is not on a Windows drive mounted at /mnt in WSL."
}

function Invoke-WslScript([string]$Body) {
  $tempFile = Join-Path $env:TEMP ("plantrelay-reconnect-{0}.sh" -f [guid]::NewGuid().ToString('N'))
  try {
    $header = @'
#!/usr/bin/env bash
set -euo pipefail
if [[ -f "$HOME/.plantrelay-aws/env.sh" ]]; then
  source "$HOME/.plantrelay-aws/env.sh"
fi
export PATH="$HOME/.local/bin:$PATH"
'@
    [System.IO.File]::WriteAllText($tempFile, $header + "`n" + $Body + "`n", [System.Text.UTF8Encoding]::new($false))
    $linuxTemp = ConvertTo-WslPath $tempFile
    $output = & wsl.exe -- bash $linuxTemp 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
      $message = ($output | Out-String).Trim()
      throw "WSL command failed (exit $exitCode). $message"
    }
    return ($output | Out-String).Trim()
  }
  finally {
    if (Test-Path -LiteralPath $tempFile) { Remove-Item -LiteralPath $tempFile -Force }
  }
}

function Invoke-AwsJson([string[]]$Arguments) {
  $bashArgs = @('aws', '--no-cli-pager', '--region', $Region) + $Arguments + @('--output', 'json')
  $quoted = ($bashArgs | ForEach-Object { ConvertTo-BashLiteral ([string]$_) }) -join ' '
  $json = Invoke-WslScript "command -v aws >/dev/null 2>&1 || { echo 'AWS CLI was not found inside WSL.' >&2; exit 127; }`n$quoted"
  if (-not $json) { return $null }
  return ($json | ConvertFrom-Json)
}

function Confirm-Action([string]$Message) {
  if ($Yes) { return $true }
  $answer = Read-Host "$Message [y/N]"
  return ($answer -match '^(y|yes)$')
}

function Invoke-PhotoCheck([string]$ToolkitPath) {
  $pathLiteral = ConvertTo-BashLiteral $ToolkitPath
  $body = @'
cd __TOOLKIT_PATH__
bash ./check-resources.sh --photos
'@
  $body = $body.Replace('__TOOLKIT_PATH__', $pathLiteral)
  try {
    $result = Invoke-WslScript $body
    Write-Host $result
  }
  catch {
    Write-Host "Photo availability check could not complete: $($_.Exception.Message)" -ForegroundColor Yellow
  }
}

function Get-InstanceRows($Response) {
  $rows = @()
  foreach ($reservation in $Response.Reservations) {
    foreach ($instance in $reservation.Instances) {
      $rows += $instance
    }
  }
  return $rows
}

function Get-InstanceInfo([string]$InstanceId, [string]$Project) {
  if ($InstanceId) {
    try {
      $response = Invoke-AwsJson @('ec2', 'describe-instances', '--instance-ids', $InstanceId)
      $matches = @(Get-InstanceRows $response | Where-Object { $_.State.Name -notin @('terminated', 'shutting-down') })
      if ($matches.Count -gt 0) { return $matches[0] }
    }
    catch {
      Write-Host 'The saved instance ID was not found; looking for a non-terminated instance tagged for this project.' -ForegroundColor Yellow
    }
  }

  $response = Invoke-AwsJson @(
    'ec2', 'describe-instances',
    '--filters', "Name=tag:Project,Values=$Project", 'Name=instance-state-name,Values=pending,running,stopping,stopped',
    '--query', 'Reservations[].Instances[]'
  )
  $matches = @($response | Where-Object { $_.State.Name -notin @('terminated', 'shutting-down') })
  if ($matches.Count -eq 0) { throw "No non-terminated PlantRelay EC2 instance found in $Region." }
  if ($matches.Count -gt 1) { Write-Host "Found $($matches.Count) matching instances; selecting the running instance if one exists." -ForegroundColor Yellow }
  $running = @($matches | Where-Object { $_.State.Name -eq 'running' })
  if ($running.Count -gt 0) { return $running[0] }
  return $matches[0]
}

if (-not (Test-Path -LiteralPath $ConfigPath)) {
  throw "Missing $ConfigPath. Copy config.env.example to config.env and configure the deployment first."
}
$config = Read-EnvFile $ConfigPath
$state = Read-EnvFile $StatePath
$Region = if ($config['AWS_REGION']) { $config['AWS_REGION'] } else { 'us-east-1' }
$Project = if ($config['PROJECT']) { $config['PROJECT'] } else { 'plantrelay' }
$ExpectedStorage = if ($config['STORAGE_BACKEND']) { $config['STORAGE_BACKEND'] } else { 's3' }
if ($Region -notin @('us-east-1', 'us-west-2')) { throw "Unsupported Learner Lab Region '$Region'." }

Write-Host "`nPlantRelay reconnect check (AWS commands run in WSL; credential values are never displayed)" -ForegroundColor Cyan
Write-Host "Region: $Region   Project: $Project"

# Map the toolkit directory once, for the eventual call to the existing Bash deploy script.
$ToolkitWsl = ConvertTo-WslPath $ToolkitDir
$null = & wsl.exe -- true 2>$null
if ($LASTEXITCODE -ne 0) { throw 'WSL is required for this Windows helper. Install/start WSL and configure the AWS CLI there.' }

$identity = Invoke-AwsJson @('sts', 'get-caller-identity')
Write-Host "AWS identity verified: account $($identity.Account) ($($identity.Arn))"

$instance = Get-InstanceInfo ([string]$state['INSTANCE_ID']) $Project
$instanceId = [string]$instance.InstanceId
$instanceState = [string]$instance.State.Name
$publicIp = [string]$instance.PublicIpAddress
Write-Host "Instance: $instanceId   State: $instanceState   Current public IP: $(if ($publicIp) { $publicIp } else { '(none)' })"

if ($DryRun) {
  if ($instanceState -in @('stopped', 'stopping')) {
    Write-Host 'Plan: start the instance, wait for status checks, refresh the public IP, and check /health.'
  } else {
    Write-Host 'Plan: wait for the instance if pending, refresh the public IP, and check /health.'
  }
  Write-Host 'Dry run: no AWS resources or local deployment state were changed.'
  exit 0
}

switch ($instanceState) {
  'running' { Write-Host 'The instance is already running.' }
  'pending' {
    Write-Host 'Waiting for the instance to finish starting...'
    $null = Invoke-AwsJson @('ec2', 'wait', 'instance-running', '--instance-ids', $instanceId)
  }
  'stopping' {
    Write-Host 'Waiting for the instance to stop before starting it...'
    $null = Invoke-AwsJson @('ec2', 'wait', 'instance-stopped', '--instance-ids', $instanceId)
    if (-not (Confirm-Action "Start $instanceId? EC2 runtime charges resume.")) { throw 'Cancelled before starting EC2.' }
    $null = Invoke-AwsJson @('ec2', 'start-instances', '--instance-ids', $instanceId)
    $null = Invoke-AwsJson @('ec2', 'wait', 'instance-running', '--instance-ids', $instanceId)
  }
  'stopped' {
    if (-not (Confirm-Action "Start $instanceId? EC2 runtime charges resume.")) { throw 'Cancelled before starting EC2.' }
    $null = Invoke-AwsJson @('ec2', 'start-instances', '--instance-ids', $instanceId)
    $null = Invoke-AwsJson @('ec2', 'wait', 'instance-running', '--instance-ids', $instanceId)
  }
  default { throw "Instance is in state '$instanceState'; reconnect did not change it." }
}

Write-Host 'Waiting for EC2 status checks...'
$null = Invoke-AwsJson @('ec2', 'wait', 'instance-status-ok', '--instance-ids', $instanceId)
$instance = Get-InstanceInfo $instanceId $Project
$publicIp = [string]$instance.PublicIpAddress
if (-not $publicIp) { throw "Instance $instanceId is running but has no public IPv4 address." }

# Refresh only the local state file's PUBLIC_IP value; it contains resource IDs,
# not credentials. The existing deploy script also refreshes this value itself.
$ipLiteral = ConvertTo-BashLiteral $publicIp
$toolkitLiteral = ConvertTo-BashLiteral $ToolkitWsl
$stateBody = "cd $toolkitLiteral`nsource ./lib.sh`nstate_set PUBLIC_IP $ipLiteral"
$null = Invoke-WslScript $stateBody
Write-Host "Current public IP: $publicIp"

# Check the public health endpoint before considering a rebuild.
$health = $null
$healthDeadline = (Get-Date).AddMinutes(3)
while ((Get-Date) -lt $healthDeadline) {
  try {
    $response = Invoke-WebRequest -Uri "http://$publicIp/health" -TimeoutSec 8 -UseBasicParsing
    if ($response.StatusCode -eq 200) {
      $health = $response.Content | ConvertFrom-Json
      if ($health.status -eq 'ok' -and $health.database -eq 'ok' -and $health.storage -eq $ExpectedStorage) { break }
    }
  }
  catch { }
  Start-Sleep -Seconds 4
}

if ($health -and $health.status -eq 'ok' -and $health.database -eq 'ok' -and $health.storage -eq $ExpectedStorage) {
  Write-Host "PlantRelay is healthy: http://$publicIp/health ($($health | ConvertTo-Json -Compress))" -ForegroundColor Green
  Write-Host "Application: http://$publicIp/"
  Invoke-PhotoCheck $ToolkitWsl
  exit 0
}

Write-Host "The health endpoint did not become healthy at http://$publicIp/health." -ForegroundColor Yellow
if ($SkipDeploy) { throw 'Health check failed. -SkipDeploy was supplied, so no rebuild was attempted.' }
if (-not (Confirm-Action 'Run the existing 02-deploy-app.sh to sync/build/restart the app? It preserves the remote .env and EBS data but rebuilds containers.')) {
  throw 'App is not healthy. No rebuild was run; inspect the instance and rerun when ready.'
}

$toolkitLiteral = ConvertTo-BashLiteral $ToolkitWsl
$deployBody = @'
cd __TOOLKIT_PATH__
source ./lib.sh
load_config
load_state
preflight_aws
discover_infrastructure
sync_discovered_state
load_state
if [[ -n "$SG_ID" ]]; then ensure_ssh_access; fi
bash ./02-deploy-app.sh
'@
$deployBody = $deployBody.Replace('__TOOLKIT_PATH__', $toolkitLiteral)
$deployOutput = Invoke-WslScript $deployBody
Write-Host $deployOutput
Write-Host "`nReconnect completed. Application: http://$publicIp/" -ForegroundColor Green
Invoke-PhotoCheck $ToolkitWsl
