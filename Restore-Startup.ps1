#Requires -Version 7.2
[CmdletBinding(SupportsShouldProcess)]
param([string] $Root = (Join-Path $env:LOCALAPPDATA KomoDesk), [switch] $NoStart, [switch] $VerifyOnly)

$ErrorActionPreference = 'Stop'
# The copy shipped with a desktop belongs to that installation, including custom roots.
if (!$PSBoundParameters.ContainsKey('Root') -and (Test-Path -LiteralPath "$PSScriptRoot/profiles" -PathType Container)) {
    $Root = $PSScriptRoot
}
$Root = [IO.Path]::GetFullPath($Root)
. "$PSScriptRoot/scripts/Startup.ps1"
. "$PSScriptRoot/scripts/Touchpad.ps1"
# Verify the existing build before querying or changing any logon tasks.
Assert-DesktopPayload -Root $Root -Restoring:(!$VerifyOnly)
if ($VerifyOnly) {
    Write-Host "Desktop build, Scratchpad hotkeys and required bar files verified at $Root. No startup settings changed."
    return
}
$actions = Get-PortableStartupActions $Root
$owned = @{}
foreach ($name in $actions.Keys) { $owned[$name] = Get-OwnedPortableTask $Root $name }
$record = Get-Content -LiteralPath (Join-Path $Root 'previous-touchpad.json') -Raw | ConvertFrom-Json -AsHashtable
if (!$record.Applied) { throw 'This installation has no saved touchpad settings. Run setup.cmd to install the current version.' }
if (!$PSCmdlet.ShouldProcess($Root, 'Restore logon tasks and touchpad settings for this installation')) { return }

$before = Get-PortableTouchpadSettings $record.Applied.Keys
$rollback = [ordered]@{}
$applyingTouchpad = $false
try {
    foreach ($name in $actions.Keys) {
        $task = $owned[$name]
        $action = $actions[$name]
        if ($task) {
            $current = $task.Actions[0]
            $different = $current.Execute -ne $action.Execute -or $current.Arguments -ne $action.Arguments -or
                $current.WorkingDirectory -ne $action.WorkingDirectory
            $priorityChanged = $task.Settings.Priority -ne 4
            if (!$different -and !$priorityChanged -and $task.Settings.Enabled) { continue }
            $rollback[$name] = Export-ScheduledTask -TaskPath '\' -TaskName $name
            if ($different -or $priorityChanged) {
                $settings = $task.Settings
                $settings.Priority = 4
                $null = Set-ScheduledTask -TaskPath '\' -TaskName $name -Action $action -Settings $settings
            }
            if (!$task.Settings.Enabled) { $null = Enable-ScheduledTask -TaskPath '\' -TaskName $name }
        } else {
            $null = Register-PortableStartupTask $name $action
            $rollback[$name] = $null
        }
    }
    $applyingTouchpad = $true
    Set-PortableTouchpadSettings $record.Applied
} catch {
    try {
        if ($applyingTouchpad) { Set-PortableTouchpadSettings $before }
    } finally {
        foreach ($name in $rollback.Keys) {
            if ($rollback[$name]) {
                $null = Register-ScheduledTask -TaskPath '\' -TaskName $name -Xml $rollback[$name] -Force
            } else {
                Unregister-ScheduledTask -TaskPath '\' -TaskName $name -Confirm:$false
            }
        }
    }
    throw
}
if (!$NoStart) {
    foreach ($name in $actions.Keys) {
        $task = Get-ScheduledTask -TaskPath '\' -TaskName $name
        if ($task.State -ne 'Running') { Start-ScheduledTask -InputObject $task }
    }
    Wait-DesktopReady $Root
} else { Write-Host "Startup configured for $Root. Launch deferred." }
