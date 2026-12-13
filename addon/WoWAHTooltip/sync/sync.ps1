# Downloads fresh AH data for the WoWAHTooltip addon from GitHub Pages.
#   sync.ps1         download once
#   sync.ps1 -Loop   keep running and download every 30 minutes (started at Windows login)
# The game reads the file on login or /reload.
param([switch]$Loop, [int]$Minutes = 30)

$ErrorActionPreference = 'Stop'
$Url = 'https://rosenthaler.github.io/WoW-AH-Analyzer/data/WoWAHData.lua'
$CodeUrl = 'https://rosenthaler.github.io/WoW-AH-Analyzer/addon'
$AddonDir = Split-Path -Parent $PSScriptRoot
$Target = Join-Path $AddonDir 'Data.lua'
$Log = Join-Path $PSScriptRoot 'sync.log'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Write-Log($msg) {
    $line = '{0:yyyy-MM-dd HH:mm}  {1}' -f (Get-Date), $msg
    Write-Host $line
    try {
        Add-Content -Path $Log -Value $line -Encoding UTF8
        $all = Get-Content -Path $Log -Encoding UTF8
        if ($all.Count -gt 500) { $all | Select-Object -Last 300 | Set-Content -Path $Log -Encoding UTF8 }
    } catch { }
}

# Keeps the addon's own files up to date from the dashboard. A file is only
# replaced when the download looks right. New code is used after /reload
# (a changed .toc needs a game restart).
function Update-Code {
    $files = @(
        @{ Name = 'WoWAHTooltip.lua'; Dir = $AddonDir; Check = 'WoWAH_Data' },
        @{ Name = 'WoWAHTooltip.toc'; Dir = $AddonDir; Check = '## Interface:' },
        @{ Name = 'sync.ps1'; Dir = $PSScriptRoot; Check = 'function Sync-Once' }
    )
    $bust = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    foreach ($f in $files) {
        $target = Join-Path $f.Dir $f.Name
        $tmp = "$target.download"
        try {
            Invoke-WebRequest -Uri "$CodeUrl/$($f.Name)?t=$bust" -OutFile $tmp -UseBasicParsing -TimeoutSec 60
            if (-not (Select-String -Path $tmp -SimpleMatch $f.Check -Quiet)) { throw 'unexpected content' }
            if ((Test-Path $target) -and ((Get-FileHash $tmp).Hash -eq (Get-FileHash $target).Hash)) {
                Remove-Item $tmp -Force
                continue
            }
            Move-Item -Path $tmp -Destination $target -Force
            Write-Log "Updated $($f.Name)."
        } catch {
            Write-Log "Could not update $($f.Name): $($_.Exception.Message)"
            if (Test-Path $tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
        }
    }
}

function Sync-Once {
    Update-Code
    $tmp = "$Target.download"
    try {
        $bust = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        Invoke-WebRequest -Uri "$($Url)?t=$bust" -OutFile $tmp -UseBasicParsing -TimeoutSec 60
        $head = Get-Content -Path $tmp -TotalCount 3 -Encoding UTF8
        if (-not ($head -match '^WoWAH_Data = \{')) { throw 'the downloaded file does not look like AH data' }
        if ((Test-Path $Target) -and ((Get-FileHash $tmp).Hash -eq (Get-FileHash $Target).Hash)) {
            Remove-Item $tmp -Force
            Write-Log 'No new data.'
            return
        }
        Move-Item -Path $tmp -Destination $Target -Force
        Write-Log ('Updated Data.lua ({0:N0} KB). Type /reload in game to use it.' -f ((Get-Item $Target).Length / 1KB))
    } catch {
        Write-Log "Download failed: $($_.Exception.Message)"
        if (Test-Path $tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
    }
}

if (-not $Loop) { Sync-Once; return }

# Only one background loop at a time.
$mutex = New-Object System.Threading.Mutex($false, 'Global\WoWAHTooltipSync')
if (-not $mutex.WaitOne(0)) { Write-Host 'The sync loop is already running.'; return }
Write-Log "Sync loop started (every $Minutes min)."
while ($true) {
    Sync-Once
    Start-Sleep -Seconds ($Minutes * 60)
}
