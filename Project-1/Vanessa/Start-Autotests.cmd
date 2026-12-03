@echo off
chcp 65001 >nul
start "VoltMarket UI tests" /min "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -File "%~dp0Run-Vanessa.ps1" -Panel
