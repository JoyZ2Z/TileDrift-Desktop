#Requires -Version 7.2
# Run in a fresh PowerShell process. No network, desktop input, logon tasks or registry writes.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../scripts/Native.ps1"
. "$PSScriptRoot/../scripts/Dependencies.ps1"
. "$PSScriptRoot/../scripts/Touchpad.ps1"
. "$PSScriptRoot/../scripts/Startup.ps1"

function Assert-Check($Condition, [string] $Reason) {
    if (!$Condition) { throw "Failed: $Reason" }
}
function Assert-Rejected([scriptblock] $Operation, [string] $Message) {
    try { & $Operation } catch {
        if ($_.Exception.Message.Contains($Message)) { return }
        throw
    }
    throw "Expected failure containing $Message"
}

$root = Join-Path ([IO.Path]::GetTempPath()) ('lifecycle-' + [guid]::NewGuid().ToString('N'))
$record = @{ Applied=@{FourFingerUp=2}; Previous=@{FourFingerUp=$null} }
$tasks = @{}
$events = [Collections.Generic.List[string]]::new()
function New-ScheduledTaskAction($Execute,$WorkingDirectory) {
    [pscustomobject]@{Execute=$Execute; WorkingDirectory=$WorkingDirectory; Arguments=$null}
}
function New-TestTask($Name,$Action) {
    [pscustomobject]@{
        TaskName=$Name; Actions=@($Action); State='Ready'
        Principal=@{UserId=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value; RunLevel='Limited'; LogonType='Interactive'}
        Settings=@{Priority=4; Enabled=$true}
    }
}
function Get-ScheduledTask($TaskName,$TaskPath) { $tasks[$TaskName] }
function Get-DesktopProcess($Name,$ExpectedPath) { if ($Name -eq $active) { return $true } }
function Get-PortableTouchpadSettings { @{FourFingerUp=7} }
function Set-PortableTouchpadSettings($Values) { $events.Add("set $($Values.FourFingerUp)") }
function Register-PortableStartupTask($Name,$Action) {
    $tasks[$Name] = New-TestTask $Name $Action
    $events.Add("create $Name")
}
function Export-ScheduledTask($TaskName) { "old-$TaskName" }
function Set-ScheduledTask($TaskName) { $events.Add("update $TaskName") }
function Start-ScheduledTask($InputObject) { $events.Add("start $($InputObject.TaskName)") }
function Disable-ScheduledTask($InputObject) { $events.Add("disable $($InputObject.TaskName)") }
function Enable-ScheduledTask($InputObject,$TaskName) { $events.Add('enable') }
function Stop-PortableStartedTask($Root,$Task) {
    $events.Add("stop $($Task.TaskName)")
    if ($failCleanup) { throw 'mock stop failure' }
}
function Unregister-ScheduledTask($InputObject,$Confirm) {
    $events.Add("remove $($InputObject.TaskName)")
    $tasks.Remove($InputObject.TaskName)
}
function Register-ScheduledTask($TaskName,$Xml,[switch]$Force) { $events.Add("restore $Xml") }
function Wait-DesktopReady { throw 'mock health failure' }
function Invoke-WebRequest($Uri,$OutFile) { [IO.File]::WriteAllText($OutFile, 'bad') }

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
try {
    Assert-Check (Test-PortableTaskPrincipal $identity.Name) 'qualified account'
    $short = $identity.Name.Split('\')[-1]
    $matchesSid = try {
        [Security.Principal.NTAccount]::new($short).Translate([Security.Principal.SecurityIdentifier]).Equals($identity.User)
    } catch [Security.Principal.IdentityNotMappedException] { $false }
    Assert-Check ((Test-PortableTaskPrincipal $short) -eq $matchesSid) 'account normalized by scheduler'
} finally { $identity.Dispose() }
$actions = Get-PortableStartupActions $root
$wm = 'Komorebi DWM'
$bar = 'YASB Reborn'
Assert-Check ($actions[$bar].Execute.EndsWith('\bin\YasbStartup.exe')) 'bar launcher'
foreach ($case in 'arguments','foreign','elevated','user','logon','extra') {
    $task = New-TestTask $bar (Get-PortableStartupActions $root)[$bar]
    $tasks[$bar] = $task
    switch ($case) {
        arguments { $task.Actions[0].Arguments='--unexpected' }
        foreign { $task.Actions[0].Execute=Join-Path $root 'other/YasbStartup.exe' }
        elevated { $task.Principal.RunLevel='Highest' }
        user { $task.Principal.UserId='unrelated' }
        logon { $task.Principal.LogonType='ServiceAccount' }
        extra { $task.Actions+=$actions[$wm] }
    }
    Assert-Rejected { Set-PortableStartup $root $record } 'expected limited'
}
$tasks.Clear()
$active = 'whkd'
Assert-Rejected { Set-PortableStartup $root $record } 'standalone'
$active = ''
Assert-Rejected { Set-PortableStartup $root @{Applied=@{FourFingerUp=2};Previous=@{FourFingerDown=1}} } 'Missing previous'
foreach ($bad in '2',@(),$true,2.5,4294967295L,$null) {
    Assert-Rejected { Assert-PortableTouchpadValues @{FourFingerUp=$bad} } 'Invalid touchpad'
}
Assert-Rejected { Assert-PortableTouchpadValues @{ThreeFingerUp=1;Other=2} } 'Unexpected touchpad'
Assert-Check (!$events.Count) 'preflight must precede all changes'

$tasks[$wm] = New-TestTask $wm $actions[$wm]
$tasks[$wm].State = 'Running'
Assert-Rejected { Set-PortableStartup $root $record } 'mock health failure'
Assert-Check (($events -join ',') -eq 'create YASB Reborn,set 2,start YASB Reborn,disable YASB Reborn,stop YASB Reborn,set 7,remove YASB Reborn') 'preserve pre-existing running manager'
$events.Clear()
$tasks.Clear()
$tasks[$wm] = New-TestTask $wm $actions[$wm]
$tasks[$wm].Settings.Enabled = $false
$failCleanup = $true
Assert-Rejected { Set-PortableStartup $root $record 3>$null } 'mock health failure'
Assert-Check ($events.Contains("restore old-$wm") -and $events.Contains('set 7') -and $events.Contains("remove $bar")) 'rollback after secondary error'
$events.Clear()
$tasks.Clear()
Set-PortableStartup $root $record -NewInstall -NoStart
Assert-Check (($events -join ',') -eq 'create Komorebi DWM,create YASB Reborn,set 2') 'deferred start'

$null = New-Item -ItemType Directory -Path $root
$zip = Join-Path $root 'sample.zip'
$file = Join-Path $root 'sample.txt'
try {
    $process = @{ Id=12; StartTime=[datetime]::new(2026,1,2,3,4,5) }
    $line = 'Workspace snapshot accepted for YASB pid=12 monitors=1'
    [IO.File]::WriteAllText($file,"2026-01-02 03:04:01,000 [INFO] $line")
    Assert-Check (!(Test-DesktopBarSnapshot $file $process)) 'stale YASB PID'
    [IO.File]::WriteAllText($file,"2026-01-02 03:04:06,000 [INFO] $line")
    Assert-Check (Test-DesktopBarSnapshot $file $process) 'fresh YASB snapshot'
    $process.Id=1
    Assert-Check (!(Test-DesktopBarSnapshot $file $process)) 'unrelated YASB PID'
    [IO.File]::WriteAllText($file,'original')
    Assert-Rejected { Get-VerifiedDownload 'local-test' $file '' } 'pinned'
    Assert-Rejected { Get-VerifiedDownload 'local-test' $file ('0'*64) } 'mismatch'
    Assert-Check ([IO.File]::ReadAllText($file) -eq 'original' -and @(Get-ChildItem -LiteralPath $root).Count -eq 1) 'cache preserved and partial removed'
    Assert-Check ('--clean-state' -notin @(Get-PortableDaemonArguments 'config' $file)) 'same boot'
    [IO.File]::SetLastWriteTimeUtc($file,[datetime]::UtcNow.AddMilliseconds(-[Environment]::TickCount64).AddDays(-1))
    Assert-Check ('--clean-state' -in @(Get-PortableDaemonArguments 'config' $file)) 'previous boot'
    foreach ($entry in 'one/sample.txt','two/sample.txt') {
        $archive = [IO.Compression.ZipFile]::Open($zip,[IO.Compression.ZipArchiveMode]::Update)
        try { $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,$file,$entry) }
        finally { $archive.Dispose() }
        [IO.File]::Delete($file)
        if ($entry.StartsWith('one')) {
            Export-DesktopArchiveFile $zip 'sample.txt' $root
            Assert-Check ([IO.File]::ReadAllText($file) -eq 'original') 'extract exact entry'
        } else {
            Assert-Rejected { Export-DesktopArchiveFile $zip 'sample.txt' $root } 'exactly one'
        }
    }
} finally {
    [IO.File]::Delete($file)
    [IO.File]::Delete($zip)
    [IO.Directory]::Delete($root)
}
Write-Host 'PASS task ownership, start/rollback, touchpad validation, boot, download and archive checks.'
