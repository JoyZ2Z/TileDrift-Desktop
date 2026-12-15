#Requires -Version 5.1
[CmdletBinding()]
param([switch]$Check, [string]$Root = (Join-Path $env:LOCALAPPDATA 'KomoDesk'), [switch]$Json)
$ErrorActionPreference = 'Stop'
$rootPath = [IO.Path]::GetFullPath($Root)
$blockers = @()
$notes = @()
if ([Environment]::OSVersion.Version.Build -lt 22000 -or
    "$env:PROCESSOR_ARCHITEW6432$env:PROCESSOR_ARCHITECTURE" -notmatch '^AMD64') {
    $blockers += 'Use Windows 11 x64.'
}
if (Test-Path -LiteralPath $rootPath) { $blockers += 'Target exists. Verify the installed version or choose a new -Root.' }
if ($rootPath.Length -gt 140) { $blockers += 'Choose a shorter -Root (140 characters maximum).' }
$session = [Diagnostics.Process]::GetCurrentProcess().SessionId
$active = @(Get-Process -Name komorebi,yasb,whkd,KomorebiTouchpadPan,KomorebiStartup,YasbStartup -ErrorAction SilentlyContinue |
    Where-Object SessionId -eq $session | Select-Object -ExpandProperty ProcessName -Unique)
if ($active.Count) { $blockers += "Active components: $($active -join ', '). Stop your existing setup before activation." }
try {
    $tasks = @(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object TaskName -in 'Komorebi DWM','YASB Reborn')
    if ($tasks.Count) { $blockers += 'Existing sign-in tasks detected. Use the previous installation to remove them before switching.' }
} catch { $blockers += 'Could not check sign-in tasks. Retry as the interactive desktop user.' }
$pwsh = Test-Path -LiteralPath "$env:ProgramFiles\PowerShell\7\pwsh.exe"
$winget = [bool](Get-Command winget.exe -ErrorAction SilentlyContinue)
$ahk = (Test-Path -LiteralPath "$env:ProgramFiles\AutoHotkey\v2\AutoHotkey64.exe") -or
    (Test-Path -LiteralPath "$env:LOCALAPPDATA\Programs\AutoHotkey\v2\AutoHotkey64.exe")
if (!$pwsh -and !$winget) { $blockers += 'Install PowerShell 7 x64 or WinGet first.' }
if (!$pwsh -and $winget) { $notes += 'Setup will install PowerShell 7 using WinGet.' }
if (!$ahk) { $notes += 'Optional for Scratchpad, Alt+Z and Alt+drag: winget install --exact --id AutoHotkey.AutoHotkey' }
$notes += 'First build requires internet and may install Rust and Visual Studio Build Tools. Compiler and network readiness are checked during setup.'
$result = [ordered]@{ product='TileDrift Desktop'; root=$rootPath; canStartInstall=($blockers.Count -eq 0)
    powerShell7=$pwsh; winget=$winget; autoHotkeyV2=$ahk; blockers=$blockers; notes=$notes }
if ($Json) { $result | ConvertTo-Json -Depth 4 }
else {
    Write-Output "TileDrift Desktop  |  $rootPath"
    foreach ($line in $blockers) { Write-Output "BLOCKED  $line" }
    foreach ($line in $notes) { Write-Output "NOTE     $line" }
    if (!$blockers.Count) { Write-Output 'Ready to start setup. No changes made.' }
}
if ($blockers.Count) { exit 2 }
