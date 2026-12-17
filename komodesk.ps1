#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Position=0)][string] $Command='help',
    [Parameter(Position=1)][string] $Name,
    [Parameter(Position=2)][string] $Value,
    [string] $Root=$env:KOMODESK_ROOT,
    [switch] $Apply,
    [switch] $Json
)
$ErrorActionPreference='Stop'
if ($Command -in 'help','--help') {
    @"
komodesk doctor | paths                 Check local files or show their locations
komodesk keys [Alt+Q [Alt+B]]           Show or rebind a whkd chord
komodesk motion [pill|hover|press [ms]] YASB timing (0..1000 ms)
komodesk layout [alpha|gap|margin [n]]  Opacity (0..255) or padding (0..100)
komodesk topmost [on|off]               Pin floats (experimental) or minimize on return to tiles (default)
komodesk switch [on|off]                In pinned mode, hide floats on Alt+Tab to a tile
komodesk pad [add|remove app.exe]       Automatic Scratchpad rules
komodesk undo keys|layout|pad|pill|hover|press
-Root <installation or repo>  -Json  -Apply
Preview by default. Undo restores the last edit per file.
"@
    return
}
function Show-Result($data) {
    if ($Json) { ConvertTo-Json -InputObject $data -Depth 40 }
    else { $data }
}
function Get-Digest([byte[]] $Bytes) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes))
}
function Get-Chord([string] $chord) {
    $parts = $chord.Trim().ToLowerInvariant() -split '\s*\+\s*'
    $key = $parts[-1]
    if ($parts.Count -lt 2 -or $key -notmatch '^([a-z0-9]|left|right|up|down|return|space|tab|f[1-9]|f1[0-2]|oem_(1|4|6|plus|minus))$') {
        throw "Unsupported shortcut '$chord'. Use e.g. Alt+Shift+B."
    }
    $mods = $parts[0..($parts.Count-2)]
    $ordered = @('alt','ctrl','shift' | Where-Object { $_ -in $mods })
    if ($ordered.Count -ne $mods.Count) { throw 'Use Alt, Ctrl or Shift once per chord.' }
    ($ordered + $key) -join ' + '
}
function Get-Bindings($text) {
    foreach ($m in [regex]::Matches($text,'(?m)^[ \t]*(?<chord>\w+(?:[ \t]*\+[ \t]*\w+)+)[ \t]*:[ \t]*(?<cmd>[^\r\n]+)')) {
        $p = $m.Groups['chord']
        [pscustomobject]@{ Key=(Get-Chord $p.Value); Action=$m.Groups['cmd'].Value; Offset=$p.Index; Length=$p.Length }
    }
}
function Get-SettingMatch($text,$key) {
    $patterns = @{
        pill='duration:\s*komorebiWorkspaces\.quiet\s*\?\s*0\s*:\s*(?<value>\d+)'
        hover='NumberAnimation\s*\{\s*duration:\s*(?<value>\d+);\s*easing\.type:\s*Easing\.OutCubic'
        press='from:\s*1;\s*to:\s*0;\s*duration:\s*(?<value>\d+)'
        alpha='"transparency_alpha"\s*:\s*(?<value>\d+)'
        gap='"default_container_padding"\s*:\s*(?<value>\d+)'
        margin='"default_workspace_padding"\s*:\s*(?<value>\d+)'
    }
    $hits = [regex]::Matches($text,$patterns[$key])
    if ($hits.Count -ne 1) { throw "Expected exactly one '$key' setting. Check this profile version." }
    $hits[0].Groups['value']
}
function Get-PadRows($rules) {
    if ($rules -isnot [array]) { throw 'Missing scratchpad_rules array.' }
    for ($i=0; $i -lt $rules.Count; $i++) {
        $exes = @($rules[$i] | Where-Object { $_.kind -eq 'Exe' -and $_.matching_strategy -eq 'Equals' })
        $exe = if ($exes.Count -eq 1) { $exes[0].id } else { '' }
        [pscustomobject]@{ Index=$i; Exe=$exe; Rule=ConvertTo-Json -InputObject $rules[$i] -Depth 20 -Compress }
    }
}
function Set-ApplicationRule($text,$operation,$exe) {
    if ($operation -notin 'add','remove' -or $exe -notmatch '^[\p{L}\p{N}_. -]+\.exe$' -or $exe -ne $exe.Trim()) {
        throw 'Use pad add app.exe or pad remove app.exe. Supply the executable name only.'
    }
    $rules = ($text | ConvertFrom-Json -AsHashtable).scratchpad_rules
    $rows = @(Get-PadRows $rules)
    $found = @($rows | Where-Object Exe -eq $exe)
    if (($operation -eq 'add' -and $found.Count) -or ($operation -eq 'remove' -and $found.Count -ne 1)) {
        throw "Found $($found.Count) rules for $exe. Add needs none and remove needs exactly one."
    }
    $items = [Collections.Generic.List[object]]::new()
    foreach ($row in $rows) {
        if ($operation -eq 'remove' -and $row.Exe -eq $exe) { continue }
        $items.Add($rules[$row.Index])
    }
    if ($operation -eq 'add') { $items.Add([ordered]@{kind='Exe';id=$exe;matching_strategy='Equals'}) }
    $doc = [Text.Json.JsonDocument]::Parse([string]$text,[Text.Json.JsonDocumentOptions]::new())
    try { $raw=$doc.RootElement.GetProperty('scratchpad_rules').GetRawText() } finally { $doc.Dispose() }
    $hit = [regex]::Matches($text,'"scratchpad_rules"\s*:\s*(?=\[)')
    if ($hit.Count -ne 1) { throw 'Ambiguous Scratchpad section.' }
    $pos=$hit[0].Index+$hit[0].Length
    if ($text.Substring($pos,$raw.Length) -cne $raw) { throw 'Unexpected Scratchpad structure.' }
    $nl=if ($text.Contains([char]13)) { [Environment]::NewLine } else { [string][char]10 }
    $rendered=(ConvertTo-Json -InputObject $items.ToArray() -Depth 20) -replace '\r?\n',($nl+'  ')
    $text.Remove($pos,$raw.Length).Insert($pos,$rendered)
}

# An explicit root always wins. Local split-profile paths stay off Git.
$local = Join-Path $PSScriptRoot 'komodesk.local.json'
if ($Root) {
    $Root = [IO.Path]::GetFullPath($Root)
    $profiles = if (Test-Path -LiteralPath "$Root/profiles/komorebi") { "$Root/profiles" } else { "$Root/templates" }
    $komo="$profiles/komorebi"; $bar="$profiles/yasb"
} elseif (Test-Path -LiteralPath $local) {
    $dirs=Get-Content -LiteralPath $local -Raw | ConvertFrom-Json
    $komo=$dirs.komorebi; $bar=$dirs.yasb
} else {
    $profiles = if (Test-Path -LiteralPath "$PSScriptRoot/profiles/komorebi") { "$PSScriptRoot/profiles" }
        elseif (Test-Path -LiteralPath "$PSScriptRoot/templates/komorebi") { "$PSScriptRoot/templates" }
        else { "$env:LOCALAPPDATA/KomoDesk/profiles" }
    $komo="$profiles/komorebi"; $bar="$profiles/yasb"
}
if (!$komo -or !$bar) { throw 'Missing profile paths. Specify -Root.' }
$paths=@{
    keys="$komo/whkdrc"; pad="$komo/komorebi.json"; layout="$komo/komorebi.json"
    pill="$bar/widgets/CosmicWorkspaces/CosmicWorkspaces.qml"
    hover="$bar/shared/CosmicFeedback.qml"; press="$bar/shared/CosmicFeedback.qml"
}
if (!$Root -and $dirs.whkd) { $paths.keys=$dirs.whkd }
if ($Command -eq 'paths') { Show-Result $paths; return }
if ($Command -in 'switch','topmost') {
    $file=[IO.Path]::GetFullPath($paths.layout)
    $text=[IO.File]::ReadAllText($file)
    $setting=if ($Command -eq 'topmost') { 'float_always_on_top' } else { 'hide_floats_on_alt_tab' }
    $key=if ($Command -eq 'topmost') { 'FloatAlwaysOnTop' } else { 'HideFloatsOnAltTab' }
    $config=$text | ConvertFrom-Json -AsHashtable
    $current=if ($config.Contains($setting)) { $config[$setting] } else { $Command -eq 'switch' }
    if ($current -isnot [bool]) { throw "Expected boolean $setting." }
    if (!$Name) { Show-Result ([pscustomobject]@{$key=$current}); return }
    if ($Name -notin 'on','off' -or $Value) { throw "Use $Command on or $Command off." }
}
$groups=@{motion=@('pill','hover','press');layout=@('alpha','margin','gap')}
if ($Command -eq 'doctor') {
    $bindings=@(Get-Bindings ([IO.File]::ReadAllText($paths.keys)))
    $duplicates=@($bindings | Group-Object Key | Where-Object Count -gt 1)
    if (!$bindings.Count -or $duplicates.Count) { throw "Empty or conflicting whkd bindings: $($duplicates.Name)" }
    $settings=[IO.File]::ReadAllText($paths.pad)
    $rows=@(Get-PadRows ($settings|ConvertFrom-Json -AsHashtable).scratchpad_rules)
    foreach ($k in $groups.motion) { $null=Get-SettingMatch ([IO.File]::ReadAllText($paths[$k])) $k }
    foreach ($k in $groups.layout) { $null=Get-SettingMatch $settings $k }
    Show-Result ([pscustomobject]@{OK=$true; Offline=$true; Keys=$bindings.Count; PadRules=$rows.Count; Config=$paths.pad; Yasb=$bar})
    return
}
if ($Command -in 'motion','layout' -and !$Value) {
    if ($Name -and $Name -notin $groups[$Command]) { throw 'Unknown setting. See komodesk help.' }
    $rows=foreach ($key in $groups[$Command]) {
        if ($Name -and $Name -ne $key) { continue }
        $file=if ($Command -eq 'layout') { $paths.layout } else { $paths[$key] }
        $hit=Get-SettingMatch ([IO.File]::ReadAllText($file)) $key
        [pscustomobject]@{Setting=$key;Value=[int]$hit.Value}
    }
    Show-Result @($rows)
    return
}
$target = if ($Command -in 'switch','topmost') { 'layout' } elseif ($Command -eq 'undo') {
    if ($Value -or !$Name -or !$paths.ContainsKey($Name)) { throw 'Specify the file to undo. See komodesk help.' }
    $Name
} elseif ($Command -eq 'motion' -and $Name -in $groups.motion) { $Name }
elseif ($Command -in 'keys','pad','layout') { $Command }
else { throw 'Unknown command or setting. See komodesk help.' }
$file=[IO.Path]::GetFullPath($paths[$target])
$encoding=[Text.UTF8Encoding]::new($false,$true)
$original=[IO.File]::ReadAllBytes($file)
$text=$encoding.GetString($original)
$historyDir=Join-Path $env:LOCALAPPDATA 'KomoDesk-History'
$history=Join-Path $historyDir ((Get-Digest $encoding.GetBytes($file.ToUpperInvariant()))+'.json')
$summary="$Command $Name $Value"
switch ($Command) {
    { $_ -in 'switch','topmost' } {
        $hits=[regex]::Matches($text,('"'+$setting+'"\s*:\s*(?<value>true|false)'))
        $state=if ($Name -eq 'on') { 'true' } else { 'false' }
        if ($hits.Count -eq 1 -and $config.Contains($setting)) {
            $toggle=$hits[0].Groups['value']
            $next=$text.Remove($toggle.Index,$toggle.Length).Insert($toggle.Index,$state)
        } elseif (!$hits.Count -and !$config.Contains($setting) -and $config.Count) {
            $nl=if ($text.Contains([char]13)) { [Environment]::NewLine } else { [string][char]10 }
            $next=$text.Insert($text.IndexOf('{')+1,($nl+'  "'+$setting+'": '+$state+','))
        } else { throw "Expected a unique boolean $setting." }
        if (($next|ConvertFrom-Json -AsHashtable)[$setting] -ne ($Name -eq 'on')) { throw "Invalid edit for $setting." }
        $summary="$setting $current -> $state"
    }
    keys {
        $keys=@(Get-Bindings $text)
        if ($Name) {
            $old=Get-Chord $Name
            $matchesKey=@($keys | Where-Object Key -eq $old)
            if ($matchesKey.Count -ne 1) { throw "Expected one binding for $old." }
        } else { $matchesKey=$keys }
        if (!$Value) { Show-Result @($matchesKey|Select-Object Key,Action); return }
        $new=Get-Chord $Value
        if (!$Name -or $new -in $keys.Key -or $new -in 'alt + z','alt + shift + z','alt + tab','alt + f4','ctrl + shift + escape') {
            throw "Reserved or duplicate shortcut: $new"
        }
        $m=$matchesKey[0]
        $next=$text.Remove($m.Offset,$m.Length).Insert($m.Offset,$new)
        if (!$Root -and $dirs.generatedKeys) {
            $next=$next.TrimEnd([char]13,[char]10)+[Environment]::NewLine+"# komodesk key: $old -> $new"+[Environment]::NewLine
        }
        $summary="$old -> $new  $($m.Action)"
    }
    pad {
        if (!$Name) { Show-Result @(Get-PadRows ($text|ConvertFrom-Json -AsHashtable).scratchpad_rules); return }
        $next=Set-ApplicationRule $text $Name $Value
    }
    undo {
        $record=Get-Content -LiteralPath $history -Raw|ConvertFrom-Json
        if ($record.path -ne $file -or $record.after -ne (Get-Digest $original)) {
            throw 'File changed after the last edit. Refusing to overwrite it.'
        }
        $next=$encoding.GetString([Convert]::FromBase64String($record.before))
        $summary="Restore $target from backup"
    }
    default {
        $max=if ($Command -eq 'motion') { 1000 } elseif ($Name -eq 'alpha') { 255 } else { 100 }
        if ($Name -notin $groups[$Command] -or $Value -notmatch '^[0-9]{1,4}$' -or [int]$Value -gt $max) {
            throw "Expected a known setting and an integer from 0 to $max."
        }
        $hit=Get-SettingMatch $text $Name
        $next=$text.Remove($hit.Index,$hit.Length).Insert($hit.Index,[string][int]$Value)
        $summary="$Name $($hit.Value) -> $([int]$Value)"
    }
}
if ($target -in 'pad','layout') { $null=$next | ConvertFrom-Json -AsHashtable }
if (!$next -or $next -ceq $text) { throw 'No change.' }
if ($Apply) {
    $tmp="$file.$([guid]::NewGuid().ToString('N')).tmp"
    $bytes=$encoding.GetBytes($next)
    try {
        [IO.File]::WriteAllBytes($tmp,$bytes)
        $null=[IO.Directory]::CreateDirectory($historyDir)
        if ((Get-FileHash -LiteralPath $file).Hash -ne (Get-Digest $original)) { throw 'File changed during edit.' }
        $record=@{path=$file; before=[Convert]::ToBase64String($original); after=Get-Digest $bytes; change=$summary}
        [IO.File]::WriteAllText($history,($record | ConvertTo-Json -Compress),$encoding)
        [IO.File]::Replace($tmp,$file,[NullString]::Value)
    } finally {
        if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) }
    }
}
Show-Result ([pscustomobject]@{Applied=[bool]$Apply;Change=$summary;File=$file;Undo="komodesk undo $target -Apply"})
