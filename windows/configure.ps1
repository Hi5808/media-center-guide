# Step 2 of 2: wire everything together (safe to re-run).
#  - Transmission: download-only (stop at ratio 0, no upload)
#  - Sonarr/Radarr: root folders + Transmission download client
#  - Prowlarr: push indexers to Sonarr/Radarr + add the public indexers
#  - Homepage dashboard: generated with real API keys
#  - Optional auto-import scheduled task (-AutoImport)
param([switch]$AutoImport)
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $here

$envMap = @{}
Get-Content .env | Where-Object { $_ -match '^\s*([^#=]+)=(.*)$' } | ForEach-Object { $envMap[$Matches[1].Trim()] = $Matches[2].Trim() }
$dlUser = $envMap.DL_USER; $dlPass = $envMap.DL_PASS
$lanIp = ($envMap.HOMEPAGE_ALLOWED_HOSTS -split ',')[-1] -replace ':7575', ''

function Get-ApiKey($container) {
    for ($i = 0; $i -lt 30; $i++) {
        $xml = docker exec $container cat /config/config.xml 2>$null
        if ($xml -match '<ApiKey>([0-9a-f]+)</ApiKey>') { return $Matches[1] }
        Start-Sleep 2
    }
    throw "No API key from $container yet - is it running? (docker ps)"
}
function Api($method, $url, $key, $body) {
    $p = @{ Method = $method; Uri = $url; Headers = @{ "X-Api-Key" = $key }; ContentType = "application/json" }
    if ($body) { $p.Body = ($body | ConvertTo-Json -Depth 10) }
    Invoke-RestMethod @p
}

$sonarrKey = Get-ApiKey sonarr
$radarrKey = Get-ApiKey radarr
$prowlarrKey = Get-ApiKey prowlarr
Write-Host "API keys found."

# --- Transmission: download-only via RPC (works no matter where its config lives) ---
$tUrl = "http://localhost:9091/transmission/rpc"
$cred = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${dlUser}:${dlPass}"))
$sid = $null
try { Invoke-WebRequest -UseBasicParsing $tUrl -Headers @{ Authorization = "Basic $cred" } | Out-Null }
catch { $sid = $_.Exception.Response.Headers["X-Transmission-Session-Id"] }
$tBody = @{ method = "session-set"; arguments = @{
    "seedRatioLimited" = $true; "seedRatioLimit" = 0; "idle-seeding-limit-enabled" = $true; "idle-seeding-limit" = 1
    "speed-limit-up-enabled" = $true; "speed-limit-up" = 0; "download-dir" = "/data/torrents" } } | ConvertTo-Json
Invoke-RestMethod -Method Post $tUrl -Body $tBody -ContentType "application/json" `
    -Headers @{ Authorization = "Basic $cred"; "X-Transmission-Session-Id" = "$sid" } | Out-Null
Write-Host "Transmission: download-only set."

# --- Sonarr / Radarr ---
function Setup-Arr($name, $port, $key, $root, $catField, $cat) {
    $base = "http://localhost:$port/api/v3"
    if (-not ((Api GET "$base/rootfolder" $key) | Where-Object path -eq $root)) {
        Api POST "$base/rootfolder" $key @{ path = $root } | Out-Null
    }
    if (-not ((Api GET "$base/downloadclient" $key) | Where-Object name -eq "Transmission")) {
        Api POST "$base/downloadclient?forceSave=true" $key @{
            enable = $true; protocol = "torrent"; priority = 1; name = "Transmission"
            implementation = "Transmission"; configContract = "TransmissionSettings"
            fields = @(
                @{ name = "host"; value = "transmission" }, @{ name = "port"; value = 9091 },
                @{ name = "urlBase"; value = "/transmission/" }, @{ name = "username"; value = $dlUser },
                @{ name = "password"; value = $dlPass }, @{ name = $catField; value = $cat },
                @{ name = "useSsl"; value = $false })
        } | Out-Null
    }
    Write-Host "${name}: root folder $root + Transmission client OK."
}
Setup-Arr Sonarr 8989 $sonarrKey "/data/media/tv" "tvCategory" "tv-sonarr"
Setup-Arr Radarr 7878 $radarrKey "/data/media/movies" "movieCategory" "radarr"

# --- Prowlarr: apps ---
$pBase = "http://localhost:9696/api/v1"
$apps = Api GET "$pBase/applications" $prowlarrKey
foreach ($a in @(@{ n = "Sonarr"; u = "http://sonarr:8989"; k = $sonarrKey }, @{ n = "Radarr"; u = "http://radarr:7878"; k = $radarrKey })) {
    if ($apps | Where-Object name -eq $a.n) { continue }
    $schema = (Api GET "$pBase/applications/schema" $prowlarrKey) | Where-Object implementation -eq $a.n
    $schema.name = $a.n; $schema | Add-Member -Force syncLevel "fullSync"
    foreach ($f in $schema.fields) {
        switch ($f.name) { "prowlarrUrl" { $f.value = "http://prowlarr:9696" } "baseUrl" { $f.value = $a.u } "apiKey" { $f.value = $a.k } }
    }
    Api POST "$pBase/applications?forceSave=true" $prowlarrKey $schema | Out-Null
}
Write-Host "Prowlarr: linked to Sonarr + Radarr."

# --- Prowlarr: public indexers (same set as vivo) ---
$have = (Api GET "$pBase/indexer" $prowlarrKey).definitionName
$allSchemas = Api GET "$pBase/indexer/schema" $prowlarrKey
foreach ($def in "thepiratebay", "yts", "limetorrents", "nyaasi", "knaben") {
    if ($have -contains $def) { continue }
    $s = $allSchemas | Where-Object definitionName -eq $def | Select-Object -First 1
    if (-not $s) { Write-Host "  (indexer $def not available, skipping)"; continue }
    $s.enable = $true; $s | Add-Member -Force appProfileId 1
    try { Api POST "$pBase/indexer?forceSave=true" $prowlarrKey $s | Out-Null; Write-Host "  + indexer $($s.name)" }
    catch { Write-Host "  ! indexer $def failed: $($_.Exception.Message)" }
}
Api POST "$pBase/command" $prowlarrKey @{ name = "ApplicationIndexerSync" } | Out-Null

# --- Homepage ---
$hp = Join-Path $here "config\homepage"
Copy-Item ..\config-examples\homepage-settings.yaml (Join-Path $hp "settings.yaml") -Force
Copy-Item ..\config-examples\homepage-widgets.yaml (Join-Path $hp "widgets.yaml") -Force
$svc = Get-Content ..\config-examples\homepage-services.yaml -Raw
$svc = $svc -replace '<TAILSCALE_IP>', $lanIp -replace '<SONARR_API_KEY>', $sonarrKey `
            -replace '<RADARR_API_KEY>', $radarrKey -replace '<PROWLARR_API_KEY>', $prowlarrKey `
            -replace '<DL_USER>', $dlUser -replace '<DL_PASS>', $dlPass
# Inside the homepage container, other services are reached by container name.
$svc = $svc -replace 'http://(localhost|127\.0\.0\.1):8096', 'http://jellyfin:8096' `
            -replace 'http://(localhost|127\.0\.0\.1):8989', 'http://sonarr:8989' `
            -replace 'http://(localhost|127\.0\.0\.1):7878', 'http://radarr:7878' `
            -replace 'http://(localhost|127\.0\.0\.1):9696', 'http://prowlarr:9696' `
            -replace 'http://(localhost|127\.0\.0\.1):9091', 'http://transmission:9091' `
            -replace 'http://(localhost|127\.0\.0\.1):5055', 'http://seerr:5055'
Set-Content -Encoding utf8 (Join-Path $hp "services.yaml") $svc
docker restart homepage | Out-Null
Write-Host "Homepage: http://${lanIp}:7575  (add Jellyfin/Seerr API keys to config\homepage\services.yaml for their widgets)"

# --- Optional: auto-import of manually added torrents every 5 min ---
if ($AutoImport) {
    $script = Join-Path $here "autoimport.ps1"
    @"
foreach (`$x in @(@(8989, '$sonarrKey', 'DownloadedEpisodesScan'), @(7878, '$radarrKey', 'DownloadedMoviesScan'))) {
    `$body = @{ name = `$x[2]; path = '/data/torrents'; importMode = 'Copy' } | ConvertTo-Json
    try { Invoke-RestMethod -Method Post -Uri "http://localhost:`$(`$x[0])/api/v3/command" -Headers @{ 'X-Api-Key' = `$x[1] } -ContentType 'application/json' -Body `$body | Out-Null } catch {}
}
"@ | Set-Content -Encoding utf8 $script
    $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`""
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 5)
    Register-ScheduledTask -TaskName "MediaAutoImport" -Action $action -Trigger $trigger -Force | Out-Null
    Write-Host "Auto-import task registered (every 5 min)."
}

Write-Host "`nDone. Roku: install the Jellyfin channel, server = http://${lanIp}:8096"
