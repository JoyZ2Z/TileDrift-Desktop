#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateSet('Start','Stop','Health','ReloadHotkeys')][string] $Mode = 'Start',
    [switch] $ManagedStartup,
    [switch] $ManagedCleanup,
    [string] $ManagedResult
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
. "$root/scripts/Native.ps1"

$bin = Join-Path $PSScriptRoot bin
$profile = Join-Path $root 'profiles/komorebi'
$daemonPath = Join-Path $bin komorebi.exe
$bridgePath = Join-Path $bin KomorebiTouchpadPan.exe
$hotkeyPath = Join-Path $bin whkd.exe
$cli = Join-Path $bin komorebic.exe
$taskHostPath = Join-Path $bin KomorebiStartup.exe

if ($Mode -eq 'Start' -and !$ManagedStartup) {
    . "$root/scripts/Startup.ps1"
    $task = Get-OwnedPortableTask $root 'Komorebi DWM'
    if ($task) {
        if ($task.State -ne 'Running') { Start-ScheduledTask -InputObject $task }
    } else {
        Start-HiddenProgram $taskHostPath | Out-Null
    }
    return
}

if ($Mode -eq 'Stop' -and !$ManagedCleanup) {
    $taskHost = Get-DesktopProcess KomorebiStartup $taskHostPath
    $stop = $null
    if ($taskHost -and [Threading.EventWaitHandle]::TryOpenExisting('Local\PortableKomorebiDesktopHalt', [ref]$stop)) {
        $null = $taskHost.Handle
        try { $null = $stop.Set() } finally { $stop.Dispose() }
        if (!$taskHost.WaitForExit(65000) -or $taskHost.ExitCode -ne 0) {
            throw 'The Komorebi startup host did not stop cleanly.'
        }
        $deadline = [DateTime]::UtcNow.AddSeconds(3)
        do {
            $task = Get-ScheduledTask -TaskPath '\' -TaskName 'Komorebi DWM' -ErrorAction SilentlyContinue
            if (!$task -or $task.Actions[0].Execute -ne $taskHostPath -or $task.State -ne 'Running') { return }
            Start-Sleep -Milliseconds 100
        } while ([DateTime]::UtcNow -lt $deadline)
        throw 'The Komorebi DWM task is still running.'
    }
}

$environment = @{
    KOMOREBI_CONFIG_HOME = $profile
    WHKD_CONFIG_HOME = $profile
    Path = "$bin;$PSHOME;$env:Path"
    RUST_LOG = 'warn'
    KOMOREBI_TRIAL_LOG_DIR = Join-Path $root logs
}
$original = @{}

$mutex = [Threading.Mutex]::new($false, 'Local\PortableKomorebiDesktopLifecycle')
$locked = $false
$newDaemon = $null
$newKeys = $null
$newBridge = $null
try {
    try { $locked = $mutex.WaitOne(15000) } catch [Threading.AbandonedMutexException] { $locked = $true }
    if (!$locked) { throw 'Another desktop startup operation is still running.' }

    # Install/restore may invoke Health repeatedly in the same PowerShell process.
    foreach ($key in $environment.Keys) {
        $original[$key] = [Environment]::GetEnvironmentVariable($key)
        [Environment]::SetEnvironmentVariable($key, $environment[$key])
    }
    try { $null = New-Item -ItemType Directory -Path $env:KOMOREBI_TRIAL_LOG_DIR -Force }
    catch { Write-Warning $_ }

    $daemon = Get-DesktopProcess komorebi $daemonPath
    $hotkeys = Get-DesktopProcess whkd $hotkeyPath
    $bridge = Get-DesktopProcess KomorebiTouchpadPan $bridgePath
    if ($Mode -eq 'Health') {
        if (!$daemon -or !$hotkeys -or !$bridge) { throw 'Komorebi, whkd or the gesture bridge is missing.' }
        $state = Invoke-HiddenProgram $cli @('state') | ConvertFrom-Json
        $null = Invoke-HiddenProgram $bridgePath @('--self-test-link')
        [pscustomobject]@{
            Komorebi = $daemon.Id
            whkd = $hotkeys.Id
            Touchpad = $bridge.Id
            Workspaces = @($state.monitors.elements[0].workspaces.elements).Count
        }
        return
    }
    if ($Mode -eq 'Stop') {
        $failures = [Collections.Generic.List[string]]::new()
        if ($bridge) {
            try {
                $null = Invoke-HiddenProgram $bridgePath @('--stop')
                if (!$bridge.WaitForExit(5000)) { throw 'The gesture bridge did not stop.' }
            } catch { $failures.Add($_.Exception.Message) }
        }
        if ($hotkeys) {
            try {
                Stop-Process -InputObject $hotkeys
                if (!$hotkeys.WaitForExit(3000)) { throw 'whkd did not stop.' }
            } catch { $failures.Add($_.Exception.Message) }
        }
        if ($daemon) {
            try {
                $null = Invoke-HiddenProgram $cli @('stop')
                if (!$daemon.WaitForExit(10000)) { throw 'Komorebi did not stop.' }
            } catch { $failures.Add($_.Exception.Message) }
        }
        if ($failures.Count) { throw ($failures -join ' ') }
        return
    }

    if ($Mode -eq 'ReloadHotkeys') {
        if (!$ManagedStartup -or !$daemon -or !$bridge) { throw 'Use Alt+O to reload the running hotkeys.' }
        if ($hotkeys) {
            Stop-Process -InputObject $hotkeys
            if (!$hotkeys.WaitForExit(3000)) { throw 'whkd did not stop for reload.' }
        }
        $newKeys = Start-HiddenProgram $hotkeyPath @("--config=$profile/whkdrc")
        [IO.File]::WriteAllText($ManagedResult, [string]$newKeys.Id)
        return
    }

    if (!$daemon) {
        $stateFile = Join-Path ([IO.Path]::GetTempPath()) 'komorebi.state.json'
        $newDaemon = Start-HiddenProgram $daemonPath @(Get-PortableDaemonArguments "$profile/komorebi.json" $stateFile)
        $daemon = $newDaemon
    }
    $ready = $false
    $deadline = [DateTime]::UtcNow.AddSeconds(18)
    do {
        if ($daemon.HasExited) { throw "Komorebi exited with code $($daemon.ExitCode)." }
        try {
            $state = Invoke-HiddenProgram $cli @('state') -TimeoutMs 1000 | ConvertFrom-Json
            $ready = $state.monitors.elements.Count -gt 0
        } catch {
            $ready = $false
        }
        if (!$ready) { Start-Sleep -Milliseconds 150 }
    } until ($ready -or [DateTime]::UtcNow -ge $deadline)
    if (!$ready) { throw 'Komorebi did not respond on its control socket.' }

    if ($newDaemon) {
        $null = Invoke-HiddenProgram $cli @('animation-duration','175')
        $null = Invoke-HiddenProgram $cli @('animation-duration','140','--animation-type','movement')
        $null = Invoke-HiddenProgram $cli @('animation-duration','140','--animation-type','transparency')
    }
    if (!$hotkeys) { $newKeys = Start-HiddenProgram $hotkeyPath @("--config=$profile/whkdrc") }
    if (!$bridge) {
        $newBridge = Start-HiddenProgram $bridgePath
        if ($newBridge.WaitForExit(300)) { throw 'The gesture bridge exited during startup.' }
    }
    if ($newKeys -and $newKeys.HasExited) { throw 'whkd exited during startup.' }
    $null = Invoke-HiddenProgram $bridgePath @('--self-test-link')
    if ($newKeys) { $hotkeys = $newKeys }
    if ($newBridge) { $bridge = $newBridge }
    [IO.File]::WriteAllText($ManagedResult, "$($daemon.Id),$($hotkeys.Id),$($bridge.Id)")
} catch {
    $failure = $_
    try {
        "[{0:o}] {1}" -f [DateTime]::Now, $failure.Exception.Message |
            Add-Content -LiteralPath "$root/logs/komorebi-startup-errors.txt"
    } catch { Write-Warning $_ }
    try {
        if ($newBridge -and !$newBridge.HasExited) { $null = Invoke-HiddenProgram $bridgePath @('--stop') }
    } catch { Write-Warning $_ }
    try {
        if ($newKeys -and !$newKeys.HasExited) { Stop-Process -InputObject $newKeys }
    } catch { Write-Warning $_ }
    try {
        if ($newDaemon -and !$newDaemon.HasExited) { $null = Invoke-HiddenProgram $cli @('stop') }
    } catch { Write-Warning $_ }
    throw $failure
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
    foreach ($key in $original.Keys) {
        [Environment]::SetEnvironmentVariable($key, $original[$key])
    }
}
