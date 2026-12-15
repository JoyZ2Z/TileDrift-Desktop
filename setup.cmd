@echo off
setlocal
if /i "%~1"=="-Check" goto check
if exist "%ProgramFiles%\PowerShell\7\pwsh.exe" goto run
winget install --exact --id Microsoft.PowerShell --accept-package-agreements --accept-source-agreements
if errorlevel 1 exit /b 1
:run
"%ProgramFiles%\PowerShell\7\pwsh.exe" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%~dp0Install.ps1" %*
exit /b %errorlevel%

:check
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%~dp0scripts\Test-Setup.ps1" %*
exit /b %errorlevel%
