# Step 1 of 2: bring the media center up on Windows 11 with Docker Desktop.
# Run from an ADMIN PowerShell inside the repo's windows\ folder:
#   Set-ExecutionPolicy -Scope Process Bypass -Force
#   .\install.ps1 -DataRoot D:\Media
param(
    [string]$DataRoot = "C:\Media",
    [string]$DlUser = "admin",
    [string]$DlPass = "",
    [string]$TimeZone = "Pacific/Honolulu"
)
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $here

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Run this from an Administrator PowerShell (needed for the firewall rules)."
}
try { docker info *> $null; if ($LASTEXITCODE -ne 0) { throw } } catch {
    throw "Docker isn't running. Start Docker Desktop, wait for 'Engine running', then re-run."
}

if (-not $DlPass) {
    $sec = Read-Host "Pick a Transmission password" -AsSecureString
    $DlPass = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
}

# LAN IP of this PC (the interface that has the default route), for the Roku and the dashboard links.
$lanIp = (Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq "Up" } |
          Select-Object -First 1).IPv4Address.IPAddress
Write-Host "This PC's LAN IP: $lanIp"

# One data tree: staging + library (+ category folders Sonarr/Radarr download into).
foreach ($d in "torrents", "torrents\tv-sonarr", "torrents\radarr", "media\tv", "media\movies") {
    New-Item -ItemType Directory -Force -Path (Join-Path $DataRoot $d) | Out-Null
}
New-Item -ItemType Directory -Force -Path (Join-Path $here "config\homepage") | Out-Null

$dataFwd = ($DataRoot -replace '\\', '/')
$cfgFwd = ((Join-Path $here "config") -replace '\\', '/')
@"
PUID=1000
PGID=1000
TZ=$TimeZone
CONFIG_ROOT=$cfgFwd
DATA_ROOT=$dataFwd
BIND_IP=0.0.0.0
DL_USER=$DlUser
DL_PASS=$DlPass
HOMEPAGE_ALLOWED_HOSTS=localhost:7575,127.0.0.1:7575,${lanIp}:7575
"@ | Set-Content -Encoding ascii (Join-Path $here ".env")

# Windows Firewall: allow the web UIs from the home network only (Private profile).
$ports = 8096, 7575, 8989, 7878, 9696, 9091, 5055
Get-NetFirewallRule -DisplayName "Media Center*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName "Media Center (web UIs)" -Direction Inbound -Protocol TCP `
    -LocalPort $ports -Profile Private -Action Allow | Out-Null
New-NetFirewallRule -DisplayName "Media Center (torrent peers)" -Direction Inbound -Protocol TCP `
    -LocalPort 51413 -Profile Private,Public -Action Allow | Out-Null
$net = Get-NetConnectionProfile | Where-Object { $_.IPv4Connectivity -eq "Internet" } | Select-Object -First 1
if ($net -and $net.NetworkCategory -ne "Private") {
    Write-Host "Setting network '$($net.Name)' to Private so the Roku can reach Jellyfin."
    Set-NetConnectionProfile -InterfaceIndex $net.InterfaceIndex -NetworkCategory Private
}

$compose = @("compose", "--env-file", ".env", "-f", "..\docker-compose\compose.yaml", "-f", "compose.windows.yaml")
& docker @compose --profile extras pull
& docker @compose --profile extras up -d
if ($LASTEXITCODE -ne 0) { throw "docker compose up failed" }

Write-Host "`nUp. Next:"
Write-Host "  1. Open http://localhost:8096 and finish the Jellyfin setup wizard (see README step 4)."
Write-Host "  2. Run .\configure.ps1"
