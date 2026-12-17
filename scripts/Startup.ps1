function Get-PortableStartupActions([string] $Root) {
    $runtime = Join-Path $Root runtime
    [ordered]@{
        'Komorebi DWM' = New-ScheduledTaskAction -Execute (Join-Path $runtime 'bin/KomorebiStartup.exe') -WorkingDirectory $runtime
        'YASB Reborn' = New-ScheduledTaskAction -Execute (Join-Path $runtime 'bin/YasbStartup.exe') -WorkingDirectory $runtime
    }
}

function Test-PortableTaskPrincipal([string] $UserId) {
    $user = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        if ($UserId -in @($user.Name,$user.User.Value)) { return $true }
        # Task Scheduler can return a short name even when given DOMAIN\user.
        # Accept it only when Windows resolves it back to this exact SID.
        if ($UserId -ne $user.Name.Split('\')[-1]) { return $false }
        $account = [Security.Principal.NTAccount]::new($UserId)
        return $account.Translate([Security.Principal.SecurityIdentifier]).Equals($user.User)
    } catch [Security.Principal.IdentityNotMappedException] {
        return $false
    } finally { $user.Dispose() }
}

function Get-OwnedPortableTask([string] $Root, [string] $Name) {
    $launcher = switch ($Name) {
        'Komorebi DWM' { 'KomorebiStartup.exe' }
        'YASB Reborn' { 'YasbStartup.exe' }
        default { throw "Unexpected task '$Name'." }
    }
    $task = Get-ScheduledTask -TaskPath '\' -TaskName $Name -ErrorAction SilentlyContinue
    if (!$task) { return }
    if ($task.Actions.Count -ne 1 -or
        $task.Actions[0].Execute -ne (Join-Path $Root "runtime/bin/$launcher") -or
        ![string]::IsNullOrWhiteSpace($task.Actions[0].Arguments) -or
        $task.Principal.RunLevel -ne 'Limited' -or $task.Principal.LogonType -ne 'Interactive' -or
        !(Test-PortableTaskPrincipal $task.Principal.UserId)) {
        throw "Task '$Name' is not the expected limited, interactive task for this installation."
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

function Stop-PortableStartedTask([string] $Root, $Task) {
    if ($Task.TaskName -eq 'Komorebi DWM') {
        & "$Root/runtime/WorkspacePanTrial.ps1" -Mode Stop
    } else {
        Stop-ScheduledTask -InputObject $Task
        $bar = Get-DesktopProcess yasb "$Root\yasb\app\yasb.exe"
        if ($bar) { Stop-Process -InputObject $bar }
    }
}

function Set-PortableStartup {
    param([string] $Root, $Record, [switch] $NewInstall, [switch] $NoStart)
    Assert-PortableTouchpadRecord $Record
    $actions = Get-PortableStartupActions $Root
    $owned = @{}
    $paths = @{
        'Komorebi DWM' = @('runtime/bin/KomorebiStartup.exe','runtime/bin/komorebi.exe',
            'runtime/bin/whkd.exe','runtime/bin/KomorebiTouchpadPan.exe')
        'YASB Reborn' = @('runtime/bin/YasbStartup.exe','yasb/app/yasb.exe')
    }
    foreach ($name in $actions.Keys) {
        $task = Get-OwnedPortableTask $Root $name
        if ($NewInstall -and $task) { throw "Task already registered: $name" }
        $owned[$name] = $task
        if (!$NoStart -and $task.State -ne 'Running') {
            # Do not adopt a running standalone stack that rollback could stop.
            foreach ($item in $paths[$name]) {
                if (Get-DesktopProcess ([IO.Path]::GetFileNameWithoutExtension($item)) (Join-Path $Root $item)) {
                    throw "Close the standalone $item first or configure startup with -NoStart."
                }
            }
        }
    }

    $before = Get-PortableTouchpadSettings $Record.Applied.Keys
    Assert-PortableTouchpadValues $before -AllowMissing
    $rollback = [ordered]@{}
    $started = [Collections.Generic.List[string]]::new()
    $applyingTouchpad = $false
    try {
        foreach ($name in $actions.Keys) {
            $task = $owned[$name]
            $action = $actions[$name]
            if (!$task) {
                $null = Register-PortableStartupTask $name $action
                $rollback[$name] = $null
                continue
            }
            $update = $task.Actions[0].WorkingDirectory -ne $action.WorkingDirectory -or $task.Settings.Priority -ne 4
            $enable = !$task.Settings.Enabled
            if (!$update -and !$enable) { continue }
            $xml = Export-ScheduledTask -TaskPath '\' -TaskName $name
            if (!$xml) { throw "Cannot back up $name." }
            $rollback[$name] = $xml
            if ($update) {
                $settings = $task.Settings
                $settings.Priority = 4
                $null = Set-ScheduledTask -TaskPath '\' -TaskName $name -Action $action -Settings $settings
            }
            if ($enable) { $null = Enable-ScheduledTask -TaskPath '\' -TaskName $name }
        }
        $applyingTouchpad = $true
        Set-PortableTouchpadSettings $Record.Applied
        if ($NoStart) { return }
        foreach ($name in $actions.Keys) {
            $task = Get-OwnedPortableTask $Root $name
            if (!$task) { throw "Missing startup task: $name" }
            if ($task.State -eq 'Running') { continue }
            if ($owned[$name].State -eq 'Running') { throw "Previously active task exited: $name" }
            Start-ScheduledTask -InputObject $task
            $started.Add($name)
        }
        Wait-DesktopReady $Root
    } catch {
        $failure = $_
        foreach ($name in $started) {
            try {
                $task = Get-OwnedPortableTask $Root $name
                if (!$task) { continue }
                $null = Disable-ScheduledTask -InputObject $task
                try { Stop-PortableStartedTask $Root $task }
                finally {
                    if (!$rollback.Contains($name)) { $null = Enable-ScheduledTask -InputObject $task }
                }
            } catch { Write-Warning "Could not unwind $name. $_" }
        }
        if ($applyingTouchpad) {
            try { Set-PortableTouchpadSettings $before } catch { Write-Warning "Could not restore touchpad settings. $_" }
        }
        foreach ($name in $rollback.Keys) {
            try {
                $task = Get-OwnedPortableTask $Root $name
                if (!$task) { continue }
                if ($rollback[$name]) {
                    $null = Register-ScheduledTask -TaskPath '\' -TaskName $name -Xml $rollback[$name] -Force
                } else {
                    Unregister-ScheduledTask -InputObject $task -Confirm:$false
                }
            } catch { Write-Warning "Could not restore $name. $_" }
        }
        throw $failure
    }
}

function Get-DesktopCoreIdentity([string] $Root) {
    [ordered]@{
        # The Win chord and the daemon share a connection until key-up.
        Contract = 'desktop-core-v5'
        Hotkeys = (Get-FileHash -LiteralPath "$Root/runtime/AltResize.ahk" -Algorithm SHA256).Hash
        BarLauncher = (Get-FileHash -LiteralPath "$Root/runtime/bin/YasbStartup.exe" -Algorithm SHA256).Hash
        BarHost = (Get-FileHash -LiteralPath "$Root/yasb/app/yasb.exe" -Algorithm SHA256).Hash
        Whkd = (Get-FileHash -LiteralPath "$Root/runtime/bin/whkd.exe" -Algorithm SHA256).Hash
        EmptyWorkspace = (Get-FileHash -LiteralPath "$Root/runtime/bin/komorebi-empty-workspace.exe" -Algorithm SHA256).Hash
        RememberFloat = (Get-FileHash -LiteralPath "$Root/runtime/bin/komorebi-remember-float.exe" -Algorithm SHA256).Hash
        Runtime = (Get-FileHash -LiteralPath "$Root/runtime/WorkspacePanTrial.ps1" -Algorithm SHA256).Hash
        Column = (Get-FileHash -LiteralPath "$Root/runtime/FocusScrollingColumn.ps1" -Algorithm SHA256).Hash
        WindowModes = (Get-FileHash -LiteralPath "$Root/profiles/komorebi/save-komorebi-window-modes.ps1" -Algorithm SHA256).Hash
        StartupScript = (Get-FileHash -LiteralPath "$Root/scripts/Startup.ps1" -Algorithm SHA256).Hash
        NativeScript = (Get-FileHash -LiteralPath "$Root/scripts/Native.ps1" -Algorithm SHA256).Hash
        TouchpadScript = (Get-FileHash -LiteralPath "$Root/scripts/Touchpad.ps1" -Algorithm SHA256).Hash
        Restore = (Get-FileHash -LiteralPath "$Root/Restore-Startup.ps1" -Algorithm SHA256).Hash
        Remove = (Get-FileHash -LiteralPath "$Root/Remove-Startup.ps1" -Algorithm SHA256).Hash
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
        'komodesk.ps1','runtime/AltResize.ahk','runtime/WorkspacePanTrial.ps1','runtime/YasbStartup.cs','runtime/FocusScrollingColumn.ps1',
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
        foreach ($name in 'KomorebiStartup','YasbStartup','komorebi','komorebic','komorebic-no-console','whkd','KomorebiTouchpadPan',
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
    if ($config.Contains('float_always_on_top') -and $config.float_always_on_top -isnot [bool]) {
        throw 'float_always_on_top must be true or false'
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
        if ($expected -isnot [Collections.IDictionary] -or $expected.Contract -cne $actual.Contract) {
            throw 'Incompatible desktop build. Use its bundled Restore-Startup.ps1 or install the matching Scratchpad daemon and hotkeys together in a new directory.'
        }
        foreach ($key in $actual.Keys) {
            if ($expected[$key] -isnot [string] -or $expected[$key] -cne $actual[$key]) { throw "Desktop build mismatch ($key). Restore matching files or reinstall to a new directory." }
        }
        $motion = Get-DesktopMotionIdentity $Root
        if ($expected.Motion -isnot [Collections.IDictionary]) { throw 'Missing motion record in desktop-core.json.' }
        foreach ($key in $motion.Keys) {
            if ($expected.Motion[$key] -isnot [string] -or $expected.Motion[$key] -notmatch '^[a-f0-9]{64}$') { throw "Invalid motion record ($key) in desktop-core.json." }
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

function Test-DesktopBarSnapshot([string] $Log, $Bar) {
    # Windows reuses process IDs. An older run in the same log must not pass startup.
    if (!$Bar -or ![IO.File]::Exists($Log)) { return $false }
    $start = $Bar.StartTime
    if (!$start) { return $false }
    $stamp = [datetime]::MinValue
    foreach ($line in Get-Content -LiteralPath $Log -Tail 400 -ErrorAction SilentlyContinue) {
        if ($line.Length -ge 23 -and $line.Contains("Workspace snapshot accepted for YASB pid=$($Bar.Id) ") -and
            [datetime]::TryParseExact($line.Substring(0,23),'yyyy-MM-dd HH:mm:ss,fff',
                [cultureinfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$stamp) -and
            $stamp -ge $start.AddMilliseconds(-1)) { return $true }
    }
    return $false
}

function Wait-DesktopReady([string] $Root) {
    # Only used after install/restore. The running desktop has no health-check timer.
    . "$Root/scripts/Native.ps1"
    $log = "$Root/profiles/yasb/yasb.log"
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $reason = 'waiting for supervised processes'
    while ($clock.Elapsed.TotalSeconds -lt 65) {
        $bar = Get-DesktopProcess yasb "$Root\yasb\app\yasb.exe"
        if (Test-DesktopBarSnapshot $log $bar) {
            try {
                if (!(Get-DesktopProcess YasbStartup "$Root\runtime\bin\YasbStartup.exe")) { throw 'Missing bar supervisor' }
                if (!(Get-DesktopProcess KomorebiStartup "$Root\runtime\bin\KomorebiStartup.exe")) { throw 'Missing supervisor' }
                $health = & "$Root/runtime/WorkspacePanTrial.ps1" -Mode Health
                if ($bar.HasExited) { throw 'Bar exited during startup' }
                if ($health.Workspaces -lt 1) { throw 'No active workspaces' }
                Write-Host "Ready. Komorebi, whkd, touchpad and YASB verified ($($health.Workspaces) workspaces)."
                return
            } catch { $reason = $_.Exception.Message }
        }
        Start-Sleep -Milliseconds 700
    }
    throw "Startup did not pass verification. $reason. Inspect $Root/logs and $log."
}
