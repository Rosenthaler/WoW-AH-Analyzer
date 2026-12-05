@echo off
rem Double-click to stop automatic AH data sync.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0uninstall.ps1"
pause
