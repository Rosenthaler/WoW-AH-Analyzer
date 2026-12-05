# Stops the background sync and removes it from Windows startup.
$lnkPath = Join-Path ([Environment]::GetFolderPath('Startup')) 'WoW AH Tooltip sync.lnk'
if (Test-Path $lnkPath) { Remove-Item $lnkPath -Force; Write-Host 'Startup shortcut removed.' }
Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" |
    Where-Object { $_.CommandLine -like '*WoWAHTooltip*sync.ps1*-Loop*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force; Write-Host "Stopped sync process $($_.ProcessId)." }
Write-Host 'Automatic sync is off. The addon keeps the data it already has.'
