#Requires -Version 7.2
# Temporary files only. Never start/reload whkd, Komorebi or YASB.
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
$cli="$repo/komodesk.ps1"
$dir=Join-Path ([IO.Path]::GetTempPath()) ('komodesk-tests-'+[guid]::NewGuid().ToString('N'))
$previous=$env:LOCALAPPDATA
$originalRoot=$env:KOMODESK_ROOT
function Assert-Rejected([scriptblock]$Action,[string]$Message) {
    try { & $Action | Out-Null } catch { if ($_.Exception.Message -like "*$Message*") { return };throw }
    throw "Expected failure: $Message"
}
try {
    $env:LOCALAPPDATA=$dir
    $env:KOMODESK_ROOT=$dir
    $null=New-Item -ItemType Directory -Path "$dir/profiles/komorebi","$dir/profiles/yasb/widgets/CosmicWorkspaces","$dir/profiles/yasb/shared"
    foreach ($file in 'komorebi/komorebi.json','komorebi/whkdrc','yasb/widgets/CosmicWorkspaces/CosmicWorkspaces.qml','yasb/shared/CosmicFeedback.qml') {
        Copy-Item -LiteralPath "$repo/templates/$file" -Destination "$dir/profiles/$file"
    }
    $health=& $cli doctor -Json | ConvertFrom-Json
    if (!$health.OK -or $health.Keys -lt 1) { throw 'Missing bindings' }
    $paths=& $cli paths
    if ((& $cli topmost).FloatAlwaysOnTop -ne $false) { throw 'Pinning must default off' }
    Assert-Rejected { & $cli topmost yes -Apply } 'Use topmost'
    foreach ($case in @(
        @('keys','alt+q','alt+b','keys'),
        @('motion','press','152','press'),
        @('motion','hover','106','hover'),
        @('motion','pill','178','pill'),
        @('layout','alpha','218','layout'),
        @('layout','gap','7','layout'),
        @('layout','margin','8','layout'),
        @('pad','add','Test-Pad.exe','pad'),
        @('pad','remove','Weixin.exe','pad'),
        @('switch','off',$null,'layout'),
        @('topmost','on',$null,'layout')
    )) {
        $cmd,$arg,$value,$target=$case
        $file=$paths[$target]
        $start=(Get-FileHash -LiteralPath $file).Hash
        $preview=& $cli $cmd $arg $value -Json|ConvertFrom-Json
        if ($preview.Applied -or (Get-FileHash -LiteralPath $file).Hash -ne $start) { throw "Preview wrote $file" }
        $null=& $cli $cmd $arg $value -Apply
        if ((Get-FileHash -LiteralPath $file).Hash -eq $start) { throw "No change for $cmd $arg" }
        $null=& $cli doctor
        $null=& $cli undo $target -Apply
        if ((Get-FileHash -LiteralPath $file).Hash -ne $start) { throw "Undo mismatch $file" }
    }
    Assert-Rejected { & $cli keys Alt+Q Shift+Alt+T -Apply } 'duplicate'
    Assert-Rejected { & $cli keys Alt+Q Alt+Z -Apply } 'Reserved'
    $legacy=[IO.File]::ReadAllText($paths.layout) -replace '(?m)^\s*"float_always_on_top": false,',''
    [IO.File]::WriteAllText($paths.layout,$legacy)
    if ((& $cli topmost).FloatAlwaysOnTop -ne $false) { throw 'Legacy default must be off' }
    $null=& $cli topmost on -Apply
    if (!(& $cli topmost).FloatAlwaysOnTop -or !(& $cli switch).HideFloatsOnAltTab) { throw 'Independent settings' }
    $null=& $cli topmost off -Apply
    if ((& $cli topmost).FloatAlwaysOnTop -ne $false) { throw 'Disable pinning' }
    Assert-Rejected { & $cli keys Alt+Q Shift+Alt+Z -Apply } 'Reserved'
    Assert-Rejected { & $cli layout alpha 256 -Apply } 'integer'
    Assert-Rejected { & $cli motion pill -1 -Apply } 'integer'
    Assert-Rejected { & $cli pad add Weixin.exe -Apply } 'Found'
    $null=& $cli motion press 245 -Apply
    Add-Content -LiteralPath $paths.press '// subsequent edit'
    Assert-Rejected { & $cli undo press -Apply } 'changed after'
    Write-Host 'PASS previews, writes, JSON, byte-exact undo, conflicts, ranges and stale undo'
} finally {
    $env:LOCALAPPDATA=$previous
    $env:KOMODESK_ROOT=$originalRoot
    $base=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
    if ((Split-Path $dir) -eq $base -and (Split-Path $dir -Leaf) -match '^komodesk-tests-[a-f0-9]{32}$' -and (Test-Path -LiteralPath $dir)) {
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
}
