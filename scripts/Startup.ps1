function Get-PortableStartupActions([string] $Root) {
    $runtime = Join-Path $Root runtime
    [ordered]@{
        'Komorebi DWM' = New-ScheduledTaskAction -Execute (Join-Path $runtime 'bin/KomorebiStartup.exe') -WorkingDirectory $runtime
        'YASB Reborn' = New-ScheduledTaskAction -Execute (Join-Path $PSHOME pwsh.exe) `
            -Argument ('-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f (Join-Path $runtime 'Start-Yasb.ps1')) `
            -WorkingDirectory $runtime
    }
}

function Get-OwnedPortableTask([string] $Root, [string] $Name) {
    $task = Get-ScheduledTask -TaskPath '\' -TaskName $Name -ErrorAction SilentlyContinue
    if (!$task) { return }
    if ($task.Actions.Count -ne 1) { throw "Task '$Name' belongs to a different installation." }
    $runtime = Join-Path $Root runtime
    $action = $task.Actions[0]
    $script = if ($Name -eq 'Komorebi DWM') { 'WorkspacePanTrial.ps1' } else { 'Start-Yasb.ps1' }
    $launcherMatches = $Name -eq 'Komorebi DWM' -and $action.Execute -eq (Join-Path $runtime 'bin/KomorebiStartup.exe')
    $scriptMatches = $action.Execute -and (Split-Path $action.Execute -Leaf) -eq 'pwsh.exe' -and
        $action.Arguments -like "*$([WildcardPattern]::Escape('"' + (Join-Path $runtime $script) + '"'))*"
    if (!($launcherMatches -or $scriptMatches)) {
        throw "Task '$Name' belongs to a different installation."
    }
    $task
}

function Register-PortableStartupTask([string] $Name, $Action) {
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
    $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) `
        -RestartCount 3 -RestartInterval ([TimeSpan]::FromMinutes(1))
    $settings.Priority = 4
    Register-ScheduledTask -TaskPath '\' -TaskName $Name -Action $Action -Trigger $trigger -Principal $principal -Settings $settings
}

function Get-DesktopCoreIdentity([string] $Root) {
    [ordered]@{
        # The Win chord and the daemon share a connection until key-up.
        Contract = 'desktop-scratchpad-v4'
        Hotkeys = (Get-FileHash -LiteralPath "$Root/runtime/AltResize.ahk" -Algorithm SHA256).Hash
        BarLauncher = (Get-FileHash -LiteralPath "$Root/runtime/Start-Yasb.ps1" -Algorithm SHA256).Hash
        Client = (Get-FileHash -LiteralPath "$Root/runtime/bin/komorebic.exe" -Algorithm SHA256).Hash
        HiddenClient = (Get-FileHash -LiteralPath "$Root/runtime/bin/komorebic-no-console.exe" -Algorithm SHA256).Hash
        Launcher = (Get-FileHash -LiteralPath "$Root/runtime/bin/KomorebiStartup.exe" -Algorithm SHA256).Hash
        Shortcuts = (Get-FileHash -LiteralPath "$Root/runtime/bin/komorebi-shortcuts.exe" -Algorithm SHA256).Hash
        WindowAction = (Get-FileHash -LiteralPath "$Root/runtime/bin/komorebi-window-action.exe" -Algorithm SHA256).Hash
        Touchpad = (Get-FileHash -LiteralPath "$Root/runtime/bin/KomorebiTouchpadPan.exe" -Algorithm SHA256).Hash
        WidgetSlot = (Get-FileHash -LiteralPath "$Root/yasb/app/core/qml/Yasb/Bar/WidgetSlot.qml" -Algorithm SHA256).Hash
        Komorebi = (Get-FileHash -LiteralPath "$Root/runtime/bin/komorebi.exe" -Algorithm SHA256).Hash
        Yasb = (Get-FileHash -LiteralPath "$Root/yasb/app/lib/library.zip" -Algorithm SHA256).Hash
    }
}

function Get-DesktopMotionIdentity([string] $Root) {
    # Hash the rendered profile. Users may edit it, so drift is advisory.
    [ordered]@{
        Taskbar = (Get-FileHash -LiteralPath "$Root/profiles/yasb/widgets/Taskbar/Taskbar.qml" -Algorithm SHA256).Hash
        IconMotion = (Get-FileHash -LiteralPath "$Root/profiles/yasb/shared/CosmicIconMotion.qml" -Algorithm SHA256).Hash
    }
}

function Write-DesktopManifest([string] $Root) {
    $manifest = Get-DesktopCoreIdentity $Root
    $manifest['Motion'] = Get-DesktopMotionIdentity $Root
    $manifest | ConvertTo-Json | Set-Content -LiteralPath "$Root/runtime/desktop-core.json" -Encoding utf8
}

function Assert-DesktopPayload {
    param([string] $Root, [switch] $ProfilesOnly, [switch] $Restoring)
    $required = @(
        'Restore-Startup.ps1','Remove-Startup.ps1','scripts/Startup.ps1','scripts/Touchpad.ps1',
        'komodesk.ps1','runtime/AltResize.ahk','runtime/WorkspacePanTrial.ps1','runtime/Start-Yasb.ps1','runtime/FocusScrollingColumn.ps1',
        'scripts/Native.ps1','profiles/komorebi/komorebi.json','profiles/komorebi/whkdrc','profiles/komorebi/schema.json',
        'profiles/komorebi/save-komorebi-window-modes.ps1','profiles/komorebi/applications.json',
        'profiles/windows-touchpad.json','profiles/yasb/config.yaml','profiles/yasb/themes/cosmic.qml',
        'profiles/yasb/layouts/cosmic-top.qml','profiles/yasb/shared/CosmicButton.qml','profiles/yasb/shared/CosmicIconMotion.qml',
        'profiles/yasb/shared/CosmicFeedback.qml','profiles/yasb/shared/monitors/CosmicMonitor.qml',
        'profiles/yasb/shared/CosmicMenu.qml','profiles/yasb/actions/Open-QuickSettings.ps1',
        'profiles/yasb/widgets/Taskbar/Taskbar.qml','profiles/yasb/widgets/Taskbar/TaskbarPreview.qml'
    )
    if (!$ProfilesOnly) {
        $required += @('yasb/app/yasb.exe','yasb/app/lib/library.zip','runtime/desktop-core.json',
            'yasb/app/core/qml/Yasb/Bar/WidgetSlot.qml')
        foreach ($name in 'KomorebiStartup','komorebi','komorebic','komorebic-no-console','whkd','KomorebiTouchpadPan',
            'komorebi-empty-workspace','komorebi-remember-float','komorebi-window-action','komorebi-shortcuts') {
            $required += "runtime/bin/$name.exe"
        }
    }
    if ($Restoring) { $required += 'previous-touchpad.json' }
    $config = Join-Path $Root 'profiles/yasb/config.yaml'
    if (Test-Path -LiteralPath $config) {
        foreach ($line in Get-Content -LiteralPath $config) {
            if ($line -match '^\s*-\s*([a-zA-Z0-9_]+)\s*$') {
                $required += "profiles/yasb/widgets/$($Matches[1])/$($Matches[1]).qml"
            }
        }
    }
    $missing = @($required | Sort-Object -Unique | Where-Object {
        $file = Get-Item -LiteralPath (Join-Path $Root $_) -ErrorAction SilentlyContinue
        !$file -or $file.PSIsContainer -or !$file.Length
    })
    if ($missing.Count) { throw "Incomplete desktop payload. Missing or empty files: $($missing -join ', ')" }
    $config = Get-Content -LiteralPath "$Root/profiles/komorebi/komorebi.json" -Raw | ConvertFrom-Json -AsHashtable
    $schema = Get-Content -LiteralPath "$Root/profiles/komorebi/schema.json" -Raw | ConvertFrom-Json -AsHashtable
    if (!$schema.properties.scratchpad_rules -or $config.scratchpad_rules -isnot [array]) {
        throw 'Expected the desktop schema and a scratchpad_rules array. Use [] for no configured rules. Win+1 rules are stored separately.'
    }
    if ($config.Contains('hide_floats_on_alt_tab') -and $config.hide_floats_on_alt_tab -isnot [bool]) {
        throw 'hide_floats_on_alt_tab must be true or false'
    }
    foreach ($rule in $config.scratchpad_rules) {
        if ($null -eq $rule -or $rule.Count -eq 0) { throw 'Empty Scratchpad rule' }
        foreach ($item in $rule) {
            if ($item -isnot [Collections.IDictionary] -or !$item.kind -or !$item.id) { throw 'Invalid Scratchpad rule' }
        }
    }
    if (!$ProfilesOnly) {
        $expected = Get-Content -LiteralPath "$Root/runtime/desktop-core.json" -Raw | ConvertFrom-Json -AsHashtable
        $actual = Get-DesktopCoreIdentity $Root
        if ($expected.Contract -cne $actual.Contract) {
            throw 'Incompatible desktop build. Use its bundled Restore-Startup.ps1 or install the matching Scratchpad daemon and hotkeys together in a new directory.'
        }
        foreach ($key in $actual.Keys) {
            if ($expected[$key] -ne $actual[$key]) { throw "Desktop build mismatch ($key). Restore matching files or reinstall to a new directory." }
        }
        $motion = Get-DesktopMotionIdentity $Root
        if ($expected.Motion -isnot [Collections.IDictionary]) { throw 'Missing motion record in desktop-core.json.' }
        foreach ($key in $motion.Keys) {
            if ($expected.Motion[$key] -notmatch '^[a-f0-9]{64}$') { throw "Invalid motion record ($key) in desktop-core.json." }
            if ($expected.Motion[$key] -ne $motion[$key]) {
                Write-Warning "The $key profile has changed since installation. Scratchpad feedback may differ. Keeping your edits."
            }
        }
        $zip = [IO.Compression.ZipFile]::OpenRead("$Root/yasb/app/lib/library.zip")
        try {
            foreach ($module in 'app/application','app/watcher','bar/appbar','bar/window','bar/manager',
                'services/komorebi/client','services/komorebi/event_listener','services/komorebi/workspaces',
                'services/systray/model','services/systray/systray','services/taskbar/window_manager') {
                if (!$zip.GetEntry("core/$module.pyc")) { throw "Missing YASB module $module" }
            }
        } finally { $zip.Dispose() }
    }
}

function Wait-DesktopReady([string] $Root) {
    # Only used after install/restore. The running desktop has no health-check timer.
    . "$Root/scripts/Native.ps1"
    $log = "$Root/profiles/yasb/yasb.log"
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $reason = 'waiting for supervised processes'
    while ($clock.Elapsed.TotalSeconds -lt 65) {
        $bar = Get-DesktopProcess yasb "$Root\yasb\app\yasb.exe"
        if ($bar -and (Test-Path -LiteralPath $log) -and
            (Get-Content -LiteralPath $log -Tail 400 -ErrorAction SilentlyContinue |
                Select-String -SimpleMatch "Workspace snapshot accepted for YASB pid=$($bar.Id) ")) {
            try {
                if (!(Get-DesktopProcess KomorebiStartup "$Root\runtime\bin\KomorebiStartup.exe")) { throw 'Missing supervisor' }
                $health = & "$Root/runtime/WorkspacePanTrial.ps1" -Mode Health
                if ($health.Workspaces -lt 1) { throw 'No active workspaces' }
                Write-Host "Ready. Komorebi, whkd, touchpad and YASB verified ($($health.Workspaces) workspaces)."
                return
            } catch { $reason = $_.Exception.Message }
        }
        Start-Sleep -Milliseconds 700
    }
    throw "Startup did not pass verification. $reason. Inspect $Root/logs and $log."
}
