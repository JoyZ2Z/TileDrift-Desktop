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
. "$PSScriptRoot/scripts/Native.ps1"
$record = Get-Content -LiteralPath (Join-Path $Root 'previous-touchpad.json') -Raw | ConvertFrom-Json -AsHashtable
Assert-PortableTouchpadRecord $record
if (!$PSCmdlet.ShouldProcess($Root, 'Restore logon tasks and touchpad settings for this installation')) { return }
Set-PortableStartup $Root $record -NoStart:$NoStart
if ($NoStart) { Write-Host "Startup configured for $Root. Launch deferred." }
