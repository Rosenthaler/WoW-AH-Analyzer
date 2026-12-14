# Downloads fresh AH data for the WoWAHTooltip addon from GitHub Pages.
#   sync.ps1         download once
#   sync.ps1 -Loop   keep running and download every 30 minutes (started at Windows login)
#   sync.ps1 -SetToken   save a GitHub token so the in-game watchlist reaches the phone alarms
# The game reads the file on login or /reload.
param([switch]$Loop, [int]$Minutes = 30, [switch]$SetToken)

$ErrorActionPreference = 'Stop'
$Url = 'https://rosenthaler.github.io/WoW-AH-Analyzer/data/WoWAHData.lua'
$CodeUrl = 'https://rosenthaler.github.io/WoW-AH-Analyzer/addon'
$AddonDir = Split-Path -Parent $PSScriptRoot
$Target = Join-Path $AddonDir 'Data.lua'
$Log = Join-Path $PSScriptRoot 'sync.log'
$GameDir = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $AddonDir))
$Repo = 'Rosenthaler/WoW-AH-Analyzer'
$PrivateDir = Join-Path $env:LOCALAPPDATA 'WoWAHTooltip'
$TokenFile = Join-Path $PrivateDir 'github-token.dat'
$WatchState = Join-Path $PrivateDir 'watch-pushed.txt'
$WatchBegin = '# --- Fra spillet: addonen styrer linjerne herunder (ret dem i spillet) ---'
$WatchEnd = '# --- Slut paa listen fra spillet ---'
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
        @{ Name = 'Recipes.lua'; Dir = $AddonDir; Check = 'WoWAH_Recipes = {' },
        @{ Name = 'Professions.lua'; Dir = $AddonDir; Check = 'WoWAHProf' },
        @{ Name = 'WoWAHTooltip.toc'; Dir = $AddonDir; Check = '## Interface:' },
        @{ Name = 'sync.ps1'; Dir = $PSScriptRoot; Check = 'function Sync-Once' }
    )
    $bust = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $selfUpdated = $false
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
            if ($f.Name -eq 'sync.ps1') { $selfUpdated = $true }
        } catch {
            Write-Log "Could not update $($f.Name): $($_.Exception.Message)"
            if (Test-Path $tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
        }
    }
    return $selfUpdated
}

# ---------- Watchlist: in-game list -> watchlist.txt in the repository ----------
# The addon keeps WoWAHTooltipDB.watchLines; the game writes it to
# WTF\Account\<account>\SavedVariables\WoWAHTooltip.lua on /reload and logout.
# Those lines replace a marked section of watchlist.txt; lines written on
# GitHub outside the section stay.

function Get-Token {
    if (-not (Test-Path $TokenFile)) { return $null }
    $secure = Get-Content -Path $TokenFile | ConvertTo-SecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

function Get-GameWatchLines {
    $files = Get-ChildItem -Path (Join-Path $GameDir 'WTF\Account\*\SavedVariables\WoWAHTooltip.lua') -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending
    if (-not $files) { return $null }
    $text = Get-Content -Path $files[0].FullName -Raw -Encoding UTF8
    $m = [regex]::Match($text, '\["watchLines"\]\s*=\s*\{(.*?)\n\s*\}', 'Singleline')
    if (-not $m.Success) {
        if ($text -match '\["watchLines"\]\s*=\s*\{\s*\}') { return ,@() }
        return $null
    }
    $lines = @()
    foreach ($s in [regex]::Matches($m.Groups[1].Value, '"((?:[^"\\]|\\.)*)"')) {
        $lines += ($s.Groups[1].Value -replace '\\(.)', '$1')
    }
    return ,$lines
}

function Merge-Watchlist([string]$old, [string[]]$lines) {
    $section = @($WatchBegin) + $lines + @($WatchEnd)
    $out = New-Object System.Collections.Generic.List[string]
    $inside = $false
    $done = $false
    foreach ($l in ($old -replace "`r", '') -split "`n") {
        if ($l -eq $WatchBegin) { $inside = $true; continue }
        if ($inside) {
            if ($l -eq $WatchEnd) { $inside = $false; foreach ($x in $section) { $out.Add($x) }; $done = $true }
            continue
        }
        $out.Add($l)
    }
    while ($out.Count -gt 0 -and $out[$out.Count - 1] -eq '') { $out.RemoveAt($out.Count - 1) }
    if (-not $done) { $out.Add(''); foreach ($x in $section) { $out.Add($x) } }
    return (($out -join "`n") + "`n")
}

function Sync-Watchlist {
    $lines = Get-GameWatchLines
    if ($null -eq $lines) { return }
    $wanted = ($lines -join "`n")
    if ((Test-Path $WatchState) -and ((Get-Content -Path $WatchState -Raw -Encoding UTF8) -replace "`r", '').TrimEnd() -eq $wanted.TrimEnd()) { return }
    $token = Get-Token
    if (-not $token) {
        if (-not $script:warnedToken) { Write-Log 'Watchlist from the game not sent: no GitHub token (run sync.ps1 -SetToken).'; $script:warnedToken = $true }
        return
    }
    $headers = @{ Authorization = "Bearer $token"; Accept = 'application/vnd.github+json'; 'User-Agent' = 'WoWAHTooltip-sync' }
    $api = "https://api.github.com/repos/$Repo/contents/watchlist.txt"
    try {
        $old = ''
        $sha = $null
        try {
            $cur = Invoke-RestMethod -Uri "$($api)?ref=main" -Headers $headers -TimeoutSec 60
            $old = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(($cur.content -replace '\s', '')))
            $sha = $cur.sha
        } catch {
            if (-not ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404)) { throw }
        }
        $new = Merge-Watchlist $old $lines
        if ($new -ne ($old -replace "`r", '')) {
            $body = @{ message = "Watchlist from the game ($($lines.Count) items)"; branch = 'main'
                       content = [Convert]::ToBase64String((New-Object System.Text.UTF8Encoding($false)).GetBytes($new)) }
            if ($sha) { $body.sha = $sha }
            $json = $body | ConvertTo-Json
            Invoke-RestMethod -Uri $api -Method Put -Headers $headers -ContentType 'application/json' `
                -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec 60 | Out-Null
            Write-Log "Watchlist sent to GitHub ($($lines.Count) items from the game)."
        }
        if (-not (Test-Path $PrivateDir)) { New-Item -ItemType Directory -Path $PrivateDir | Out-Null }
        Set-Content -Path $WatchState -Value $wanted -Encoding UTF8
    } catch {
        Write-Log "Could not send the watchlist: $($_.Exception.Message)"
    }
}

function Restart-Loop {
    Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*sync.ps1*-Loop*' -and $_.ProcessId -ne $PID } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 1
    Start-Process -FilePath powershell.exe -WindowStyle Hidden -ArgumentList `
        "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`" -Loop"
}

if ($SetToken) {
    Write-Host 'Paste a GitHub fine-grained token with "Contents: Read and write" on'
    Write-Host "$Repo. It is stored encrypted for your Windows user only:"
    Write-Host $TokenFile
    $secure = Read-Host 'Token' -AsSecureString
    if (-not (Test-Path $PrivateDir)) { New-Item -ItemType Directory -Path $PrivateDir | Out-Null }
    $secure | ConvertFrom-SecureString | Set-Content -Path $TokenFile
    $token = Get-Token
    try {
        $r = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo" -TimeoutSec 60 `
            -Headers @{ Authorization = "Bearer $token"; 'User-Agent' = 'WoWAHTooltip-sync' }
        if ($r.permissions -and -not $r.permissions.push) { Write-Host 'Warning: the token cannot write to the repository.' }
        else { Write-Host 'Token works.' }
    } catch { Write-Host "Warning: GitHub did not accept the token: $($_.Exception.Message)" }
    if (Test-Path $WatchState) { Remove-Item $WatchState -Force }
    Sync-Watchlist
    Restart-Loop
    Write-Host 'Done. The background sync now also sends your in-game watchlist.'
    return
}

function Sync-Once {
    $selfUpdated = Update-Code
    $tmp = "$Target.download"
    try {
        $bust = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        Invoke-WebRequest -Uri "$($Url)?t=$bust" -OutFile $tmp -UseBasicParsing -TimeoutSec 60
        $head = Get-Content -Path $tmp -TotalCount 3 -Encoding UTF8
        if (-not ($head -match '^WoWAH_Data = \{')) { throw 'the downloaded file does not look like AH data' }
        if ((Test-Path $Target) -and ((Get-FileHash $tmp).Hash -eq (Get-FileHash $Target).Hash)) {
            Remove-Item $tmp -Force
            Write-Log 'No new data.'
        } else {
            Move-Item -Path $tmp -Destination $Target -Force
            Write-Log ('Updated Data.lua ({0:N0} KB). Type /reload in game to use it.' -f ((Get-Item $Target).Length / 1KB))
        }
    } catch {
        Write-Log "Download failed: $($_.Exception.Message)"
        if (Test-Path $tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
    }
    Sync-Watchlist
    return $selfUpdated
}

if (-not $Loop) { Sync-Once | Out-Null; return }

# Only one background loop at a time.
$mutex = New-Object System.Threading.Mutex($false, 'Global\WoWAHTooltipSync')
if (-not $mutex.WaitOne(0)) { Write-Host 'The sync loop is already running.'; return }
Write-Log "Sync loop started (every $Minutes min)."
while ($true) {
    if (Sync-Once) {
        # New sync code: start it and stop this copy.
        Write-Log 'Restarting the sync loop with the new code.'
        $mutex.ReleaseMutex()
        Start-Process -FilePath powershell.exe -WindowStyle Hidden -ArgumentList `
            "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`" -Loop"
        return
    }
    # Check the in-game watchlist every minute between downloads.
    for ($i = 0; $i -lt $Minutes; $i++) {
        Start-Sleep -Seconds 60
        Sync-Watchlist
    }
}
