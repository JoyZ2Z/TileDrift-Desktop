function Get-PortableDaemonArguments([string] $Config, [string] $StatePath) {
    "--config=$Config"
    '--workspace-animation'
    if ([IO.File]::Exists($StatePath) -and
        [IO.File]::GetLastWriteTimeUtc($StatePath) -lt [DateTime]::UtcNow.AddMilliseconds(-[Environment]::TickCount64)) {
        '--clean-state'
    }
}

function Start-HiddenProgram {
    param(
        [Parameter(Mandatory)][string] $File,
        [string[]] $Arguments = @(),
        [string] $Directory = (Split-Path $File),
        [switch] $Capture,
        [switch] $PipeInput
    )
    $info = [Diagnostics.ProcessStartInfo]::new($File)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.WorkingDirectory = $Directory
    $info.RedirectStandardOutput = $Capture
    $info.RedirectStandardError = $Capture
    $info.RedirectStandardInput = $PipeInput
    foreach ($argument in $Arguments) { $info.ArgumentList.Add($argument) }
    [Diagnostics.Process]::Start($info)
}

function Invoke-HiddenProgram {
    param(
        [Parameter(Mandatory)][string] $File,
        [string[]] $Arguments = @(),
        [int] $TimeoutMs = 5000,
        [int[]] $SuccessCodes = @(0),
        [string] $InputText,
        [string] $Directory = (Split-Path $File)
    )
    $pipe = $PSBoundParameters.ContainsKey('InputText')
    $process = Start-HiddenProgram $File $Arguments -Directory $Directory -Capture -PipeInput:$pipe
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if ($pipe) {
            try { $process.StandardInput.Write($InputText) }
            finally { $process.StandardInput.Close() }
        }
        if (!$process.WaitForExit($TimeoutMs)) {
            $process.Kill($true)
            throw "$(Split-Path $File -Leaf) timed out."
        }
        # A detached descendant can inherit a pipe past the parent's exit.
        if (![Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($stdout,$stderr), 2000)) {
            throw "$(Split-Path $File -Leaf) did not close its output streams."
        }
        if ($process.ExitCode -notin $SuccessCodes) {
            throw "$(Split-Path $File -Leaf) exited with $($process.ExitCode). $($stderr.Result.Trim()) $($stdout.Result.Trim())"
        }
        $stdout.Result
    } finally {
        $process.Dispose()
    }
}

function Get-DesktopProcess {
    param([Parameter(Mandatory)][string] $Name, [Parameter(Mandatory)][string] $ExpectedPath)
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $running = @(Get-Process -Name $Name -ErrorAction SilentlyContinue | Where-Object SessionId -eq $session)
    if ($running.Count -gt 1 -or ($running.Count -eq 1 -and $running[0].Path -ne $ExpectedPath)) {
        throw "Another $Name instance is active in this desktop session. Close it before starting this installation."
    }
    if ($running.Count -eq 1) { $running[0] }
}
