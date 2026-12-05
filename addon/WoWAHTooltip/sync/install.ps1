# Sets up automatic AH data sync: downloads once now, then starts a hidden
# background loop that refreshes the data every 30 minutes, and adds a shortcut
# to the Windows Startup folder so the loop starts again at every login.
$ErrorActionPreference = 'Stop'
$sync = Join-Path $PSScriptRoot 'sync.ps1'
$psArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$sync`" -Loop"

Write-Host 'Downloading AH data ...'
& $sync

$startup = [Environment]::GetFolderPath('Startup')
$lnkPath = Join-Path $startup 'WoW AH Tooltip sync.lnk'
$shell = New-Object -ComObject WScript.Shell
$lnk = $shell.CreateShortcut($lnkPath)
$lnk.TargetPath = (Get-Command powershell.exe).Source
$lnk.Arguments = $psArgs
$lnk.WorkingDirectory = $PSScriptRoot
$lnk.WindowStyle = 7   # minimized
$lnk.Description = 'Refreshes AH data for the WoWAHTooltip addon every 30 minutes'
$lnk.Save()
Write-Host "Startup shortcut created: $lnkPath"

Start-Process -FilePath powershell.exe -ArgumentList $psArgs -WindowStyle Hidden
Write-Host ''
Write-Host 'Done. The data now refreshes every 30 minutes in the background.'
Write-Host 'In game: log in or type /reload to load new data. /ahtt shows the status.'
