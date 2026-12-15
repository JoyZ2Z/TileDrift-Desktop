#Requires -Version 7.2
param([Parameter(Mandatory)][string] $Root, [switch] $Built)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../scripts/Startup.ps1"
Assert-DesktopPayload -Root $Root -ProfilesOnly:(!$Built)
if ($Built) {
    $manifest = Get-Content -Raw -LiteralPath "$Root/runtime/desktop-core.json" | ConvertFrom-Json -AsHashtable
    foreach ($name in 'Hotkeys','BarLauncher','Client','HiddenClient') {
        if ($manifest[$name] -notmatch '^[a-f0-9]{64}$') { throw "Missing desktop checksum for $name" }
    }
    foreach ($file in 'Restore-Startup.ps1','Remove-Startup.ps1','scripts/Startup.ps1','scripts/Touchpad.ps1') {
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
        @{ $probe = $tiled } | ConvertTo-Json -Compress |
            & "$PSHOME/pwsh.exe" -NonInteractive -NoLogo -NoProfile -WindowStyle Hidden -File $helper -ConfigPath $config
        if ($LASTEXITCODE) { throw 'Mode helper failed' }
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
