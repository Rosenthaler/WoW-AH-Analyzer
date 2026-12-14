# Downloads fresh AH data for the WoWAHTooltip addon from GitHub Pages.
#   sync.ps1         download once
#   sync.ps1 -Loop   keep running and download every 30 minutes (started at Windows login)
# It also sends the in-game watchlist alarms to your phone through ntfy.sh
# (topic set in game with /ahtt ntfy <topic>), while this PC is on.
# The game reads the file on login or /reload.
param([switch]$Loop, [int]$Minutes = 30)

$ErrorActionPreference = 'Stop'
$Url = 'https://rosenthaler.github.io/WoW-AH-Analyzer/data/WoWAHData.lua'
$CodeUrl = 'https://rosenthaler.github.io/WoW-AH-Analyzer/addon'
$AddonDir = Split-Path -Parent $PSScriptRoot
$Target = Join-Path $AddonDir 'Data.lua'
$Log = Join-Path $PSScriptRoot 'sync.log'
$GameDir = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $AddonDir))
$Dashboard = 'https://rosenthaler.github.io/WoW-AH-Analyzer/'
$AlarmState = Join-Path $PSScriptRoot 'alarms.json'
$ae = [char]0xE6; $aa = [char]0xE5   # Danish letters for the phone messages (this file stays ASCII)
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

# Downloads $Uri to $OutFile only when the server has something newer than
# $Since (a local file's time), compressed. Returns $false when nothing changed.
function Get-Remote([string]$Uri, [string]$OutFile, $Since) {
    $req = [Net.HttpWebRequest]::Create($Uri)
    $req.AutomaticDecompression = [Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate
    $req.Timeout = 120000
    $req.ReadWriteTimeout = 120000
    $req.UserAgent = 'WoWAHTooltip-sync'
    if ($Since) { $req.IfModifiedSince = $Since }
    try {
        $resp = $req.GetResponse()
    } catch {
        $e = $_.Exception
        while ($e -and -not ($e -is [Net.WebException])) { $e = $e.InnerException }
        if ($e -and $e.Response -and [int]$e.Response.StatusCode -eq 304) { return $false }
        throw
    }
    $fs = $null
    try {
        $fs = [IO.File]::Create($OutFile)
        $resp.GetResponseStream().CopyTo($fs)
    } finally {
        if ($fs) { $fs.Close() }
        $resp.Close()
    }
    return $true
}

function Get-Since([string]$Path) {
    if (Test-Path $Path) { return (Get-Item $Path).LastWriteTime }
    return $null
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
    $selfUpdated = $false
    foreach ($f in $files) {
        $target = Join-Path $f.Dir $f.Name
        $tmp = "$target.download"
        try {
            if (-not (Get-Remote "$CodeUrl/$($f.Name)" $tmp (Get-Since $target))) { continue }
            if (-not (Select-String -Path $tmp -SimpleMatch $f.Check -Quiet)) { throw 'unexpected content' }
            if ((Test-Path $target) -and ((Get-FileHash $tmp).Hash -eq (Get-FileHash $target).Hash)) {
                Remove-Item $tmp -Force
                (Get-Item $target).LastWriteTime = Get-Date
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

function Sync-Once {
    $selfUpdated = Update-Code
    $tmp = "$Target.download"
    try {
        $placeholder = (Test-Path $Target) -and ((Get-Item $Target).Length -lt 1KB)
        if (-not (Get-Remote $Url $tmp $(if ($placeholder) { $null } else { Get-Since $Target }))) {
            Write-Log 'No new data.'
        } else {
            $head = Get-Content -Path $tmp -TotalCount 3 -Encoding UTF8
            if (-not ($head -match '^WoWAH_Data = \{')) { throw 'the downloaded file does not look like AH data' }
            Move-Item -Path $tmp -Destination $Target -Force
            Write-Log ('Updated Data.lua ({0:N0} KB). Click "Hent nye priser" in the AH panel or type /reload in game to use it.' -f ((Get-Item $Target).Length / 1KB))
        }
    } catch {
        Write-Log "Download failed: $($_.Exception.Message)"
        if (Test-Path $tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
    }
    Check-Alarms
    return $selfUpdated
}

# ---------- Phone alarms for the in-game watchlist ----------
# The addon keeps WoWAHTooltipDB.watchLines ("key;maxprice;minqty;name;character")
# and WoWAHTooltipDB.ntfy (topic). The game writes them to
# WTF\Account\<account>\SavedVariables\WoWAHTooltip.lua on /reload and logout.

function Get-SavedVariables {
    $files = Get-ChildItem -Path (Join-Path $GameDir 'WTF\Account\*\SavedVariables\WoWAHTooltip.lua') -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending
    if (-not $files) { return $null }
    return $files[0]
}

function Read-Watch($file) {
    $text = Get-Content -Path $file.FullName -Raw -Encoding UTF8
    $topic = $null
    $m = [regex]::Match($text, '\["ntfy"\]\s*=\s*"([A-Za-z0-9_\-]+)"')
    if ($m.Success) { $topic = $m.Groups[1].Value }
    $watch = @()
    $m = [regex]::Match($text, '\["watchLines"\]\s*=\s*\{(.*?)\n\s*\}', 'Singleline')
    if ($m.Success) {
        foreach ($s in [regex]::Matches($m.Groups[1].Value, '"([^"]*)"')) {
            $p = $s.Groups[1].Value -split ';'
            if ($p.Count -ge 4 -and $p[0] -match '^\d+(:\d+)?$') {
                $watch += [pscustomobject]@{ Key = $p[0]; Price = [double]$p[1]; Qty = [int]$p[2]; Name = $p[3]
                                             Char = $(if ($p.Count -ge 5) { $p[4] } else { '' }) }
            }
        }
    }
    return @{ Topic = $topic; Watch = $watch }
}

# Cheapest price and quantity now for the given keys, from Data.lua.
function Read-Prices([string[]]$keys) {
    $want = @{}
    foreach ($k in $keys) { $want[$k] = $true }
    $out = @{}
    $ts = $null
    if (-not (Test-Path $Target)) { return @{ Prices = $out; Ts = $null } }
    foreach ($line in [IO.File]::ReadLines($Target)) {
        if (-not $ts -and $line -match '^\s*ts = (\d+),') { $ts = [long]$Matches[1]; continue }
        if ($line -match '^\s*\["?(\d+(?::\d+)?)"?\]=\{([^}]*)\}') {
            if (-not $want.ContainsKey($Matches[1])) { continue }
            $f = $Matches[2] -split ','
            $cur = if ($f.Count -ge 6 -and $f[4] -ne 'nil') { [double]$f[4] } else { $null }
            $qty = if ($f.Count -ge 6 -and $f[5] -ne 'nil') { [int]$f[5] } else { 0 }
            $out[$Matches[1]] = @{ Cur = $cur; Qty = $qty }
        }
    }
    return @{ Prices = $out; Ts = $ts }
}

function Format-Money([double]$copper) {
    $c = [long][math]::Round($copper)
    $g = [math]::Floor($c / 10000); $s = [math]::Floor($c / 100) % 100; $k = $c % 100
    $parts = @()
    if ($g -gt 0) { $parts += "${g}g" }
    if ($s -gt 0) { $parts += "${s}s" }
    if ($k -gt 0 -and $g -eq 0) { $parts += "${k}c" }
    if (-not $parts) { return '0c' }
    return ($parts -join ' ')
}

function Send-Push([string]$Topic, [string]$Title, [string]$Message) {
    $body = @{ topic = $Topic; title = $Title; message = $Message; tags = @('moneybag'); click = $Dashboard } | ConvertTo-Json
    Invoke-RestMethod -Uri 'https://ntfy.sh/' -Method Post -ContentType 'application/json; charset=utf-8' `
        -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 30 -UserAgent 'WoWAHTooltip-sync' | Out-Null
}

function Read-AlarmState {
    $state = @{ topic = $null; sig = $null; sent = @{} }
    if (Test-Path $AlarmState) {
        try {
            $j = Get-Content -Path $AlarmState -Raw -Encoding UTF8 | ConvertFrom-Json
            $state.topic = $j.topic
            $state.sig = $j.sig
            if ($j.sent) { foreach ($p in $j.sent.PSObject.Properties) { $state.sent[$p.Name] = [double]$p.Value } }
        } catch { }
    }
    return $state
}

# Runs after each download and every minute in between; does the work only
# when the price file or the game's saved list changed.
function Check-Alarms {
    $sv = Get-SavedVariables
    if (-not $sv) { return }
    $sig = '{0}|{1}' -f $sv.LastWriteTimeUtc.Ticks, $(if (Test-Path $Target) { (Get-Item $Target).LastWriteTimeUtc.Ticks } else { 0 })
    $state = Read-AlarmState
    if ($state.sig -eq $sig) { return }
    try {
        $w = Read-Watch $sv
        if (-not $w.Topic) { $state.sig = $sig; Save-AlarmState $state; return }
        if ($w.Topic -ne $state.topic) {
            Send-Push $w.Topic 'WoW AH: telefon-alarmer virker' ("Du f${aa}r besked her, n${aa}r en vare p${aa} din watchlist kommer til salg til din pris. Varer p${aa} listen: {0}." -f $w.Watch.Count)
            Write-Log "Phone alarms set up for ntfy topic $($w.Topic) (test message sent)."
            $state.topic = $w.Topic
            $state.sent = @{}
        }
        if ($w.Watch.Count -gt 0) {
            $data = Read-Prices ($w.Watch | ForEach-Object { $_.Key })
            $age = if ($data.Ts) { [math]::Round(([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $data.Ts) / 60) } else { $null }
            $sent = @{}
            foreach ($x in $w.Watch) {
                $p = $data.Prices[$x.Key]
                if (-not $p -or $null -eq $p.Cur -or $p.Cur -gt $x.Price -or $p.Qty -lt $x.Qty) { continue }
                $id = "$($x.Key)@$($x.Price)"
                $last = $state.sent[$id]
                if ($last -and $p.Cur -gt $last * 0.9) { $sent[$id] = $last; continue }
                $msg = "Billigste nu {0} (din gr${ae}nse {1}), {2} stk. til salg." -f (Format-Money $p.Cur), (Format-Money $x.Price), $p.Qty
                if ($null -ne $age) { $msg += " Priser fra for $age min. siden." }
                if ($x.Char) { $msg += " Watchlist: $($x.Char -replace '-.*$', '')." }
                Send-Push $w.Topic ("{0}: {1}" -f $x.Name, (Format-Money $p.Cur)) $msg
                Write-Log "Alarm sent: $($x.Name) at $(Format-Money $p.Cur)."
                $sent[$id] = $p.Cur
            }
            $state.sent = $sent
        }
        $state.sig = $sig
        Save-AlarmState $state
    } catch {
        Write-Log "Phone alarms failed: $($_.Exception.Message)"
    }
}

function Save-AlarmState($state) {
    @{ topic = $state.topic; sig = $state.sig; sent = $state.sent } | ConvertTo-Json | Set-Content -Path $AlarmState -Encoding UTF8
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
    # Check for a changed in-game watchlist every minute between downloads.
    for ($i = 0; $i -lt $Minutes; $i++) {
        Start-Sleep -Seconds 60
        Check-Alarms
    }
}
