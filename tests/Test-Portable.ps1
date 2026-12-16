#Requires -Version 7.2
param([Parameter(Mandatory)][string] $Root, [switch] $Built)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../scripts/Startup.ps1"
. "$PSScriptRoot/../scripts/Native.ps1"
Assert-DesktopPayload -Root $Root -ProfilesOnly:(!$Built)
$bindings = Get-Content -Raw -LiteralPath "$Root/runtime/AltResize.ahk"
if (!$bindings.Contains('$#SC029::PadChord("cycle", "SC029")') -or !$bindings.Contains('"content":"Cycle"')) {
    throw 'Scratchpad MRU binding missing from the staged script.'
}
foreach ($fragment in '$!+z::MinimizePair.press(true)', 'DeskQuery("MinimizeContext")', '"type":"ToggleWorkspaceMinimize"') {
    if (!$bindings.Contains($fragment)) { throw "Staged minimize binding missing: $fragment" }
}
$bar = Get-Content -Raw -LiteralPath "$Root/profiles/yasb/widgets/Taskbar/Taskbar.qml"
if (!$bar.Contains('if (inPad && collapsed)') -or $bar.Contains('@@RUNTIME@@')) {
    throw 'Unexpected staged Scratchpad widget.'
}
if ($Built) {
    $manifest = Get-Content -Raw -LiteralPath "$Root/runtime/desktop-core.json" | ConvertFrom-Json -AsHashtable
    if ($manifest.Contract -cne 'desktop-core-v5') { throw 'Old desktop contract' }
    $motion = Get-DesktopMotionIdentity $Root
    foreach ($key in $motion.Keys) {
        if ($manifest.Motion[$key] -ne $motion[$key]) { throw "Unexpected installed motion profile: $key" }
    }
    foreach ($name in 'Hotkeys','Whkd','StartupScript','Runtime','BarHost','BarLauncher','Client','HiddenClient','Komorebi','WindowAction') {
        if ($manifest[$name] -notmatch '^[a-f0-9]{64}$') { throw "Missing desktop checksum for $name" }
    }
    foreach ($file in 'Restore-Startup.ps1','Remove-Startup.ps1','scripts/Startup.ps1','scripts/Touchpad.ps1','scripts/Native.ps1','runtime/AltResize.ahk') {
        if ((Get-FileHash -LiteralPath "$Root/$file").Hash -ne (Get-FileHash -LiteralPath "$PSScriptRoot/../$file").Hash) {
            throw "Unexpected bundled recovery script: $file"
        }
    }
    $result = & "$Root/Restore-Startup.ps1" -VerifyOnly 6>&1 | Out-String
    if (!$result.Contains([IO.Path]::GetFullPath($Root))) { throw 'Bundled recovery verified the wrong installation' }
}
$check = Join-Path ([IO.Path]::GetTempPath()) ('desktop-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $check | Out-Null
try {
    $config = Join-Path $check 'komorebi.json'
    Copy-Item -LiteralPath "$Root/profiles/komorebi/komorebi.json" -Destination $config
    $rules = (Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable).scratchpad_rules
    $saved = ConvertTo-Json -InputObject $rules -Depth 20 -Compress
    $helper = Join-Path $Root 'profiles/komorebi/save-komorebi-window-modes.ps1'
    $probe = 'ModeTest' + [guid]::NewGuid().ToString('N') + '.exe'
    foreach ($tiled in $true,$false) {
        $decision = @{ $probe = $tiled } | ConvertTo-Json -Compress
        $null = Invoke-HiddenProgram "$PSHOME/pwsh.exe" @('-NonInteractive','-NoLogo','-NoProfile','-File',$helper,'-ConfigPath',$config) -InputText $decision -TimeoutMs 15000
        $content = Get-Content -Raw -LiteralPath $config
        $roundtrip = ($content | ConvertFrom-Json -AsHashtable).scratchpad_rules
        if ((ConvertTo-Json -InputObject $roundtrip -Depth 20 -Compress) -cne $saved) { throw 'Mode helper changed Scratchpad rules' }
        if ($content.Contains($probe) -ne $tiled) { throw 'Mode mismatch' }
    }
    $blocked = $false
    try { Assert-DesktopPayload -Root $check }
    catch {
        $blocked = $_.Exception.Message.Contains('AltResize.ahk') -and
            $_.Exception.Message.Contains('CosmicMonitor.qml') -and
            $_.Exception.Message.Contains('CosmicFeedback.qml') -and
            $_.Exception.Message.Contains('CosmicIconMotion.qml') -and
            $_.Exception.Message.Contains('Taskbar/Taskbar.qml') -and
            $_.Exception.Message.Contains('save-komorebi-window-modes.ps1') -and
            $_.Exception.Message.Contains('komorebic-no-console.exe') -and
            $_.Exception.Message.Contains('profiles/yasb/config.yaml')
    }
    if (!$blocked) { throw 'Preflight failed to report missing dependencies' }
    Write-Host 'Payload, temporary rule roundtrip and incomplete installation guard passed.'
} finally {
    foreach ($name in 'komorebi.json', 'komorebi.json.mode-memory.previous') {
        $file = Join-Path $check $name
        if (Test-Path -LiteralPath $file -PathType Leaf) { Remove-Item -LiteralPath $file }
    }
    [IO.Directory]::Delete($check)
}
