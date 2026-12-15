function Get-VerifiedDownload {
    param([string] $Url, [string] $Destination, [string] $Sha256)
    $ProgressPreference = 'SilentlyContinue'
    if ($Sha256 -notmatch '\A[0-9a-f]{64}\z') { throw 'Expected a pinned SHA-256 digest.' }
    if ([IO.File]::Exists($Destination) -and (Get-FileHash -LiteralPath $Destination).Hash -eq $Sha256) { return }
    $temp = "$Destination.partial-$([guid]::NewGuid().ToString('N'))"
    try {
        Invoke-WebRequest -Uri $Url -OutFile $temp -TimeoutSec 300 -ErrorAction Stop
        if ((Get-FileHash -LiteralPath $temp).Hash -ne $Sha256) { throw "SHA-256 mismatch for $Url" }
        [IO.File]::Move($temp, $Destination, $true)
    } finally {
        [IO.File]::Delete($temp)
    }
}

function Export-DesktopArchiveFile([string] $Zip, [string] $Name, [string] $Destination) {
    if ([IO.Path]::GetFileName($Name) -cne $Name) { throw 'Expected a file name.' }
    $archive = [IO.Compression.ZipFile]::OpenRead($Zip)
    try {
        $entries = @($archive.Entries | Where-Object Name -eq $Name)
        if ($entries.Count -ne 1 -or !$entries[0].Length) { throw "Expected exactly one nonempty $Name in $Zip." }
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entries[0], (Join-Path $Destination $Name), $false)
    } finally { $archive.Dispose() }
}

function Install-WinGetPackage {
    param([string] $Id, [string[]] $Extra = @())
    $winget = Get-Command winget.exe -ErrorAction Stop
    $arguments = @('install','--exact','--id',$Id,'--accept-source-agreements','--accept-package-agreements') + $Extra
    $null = Invoke-HiddenProgram $winget.Source $arguments -TimeoutMs 3600000 -SuccessCodes @(0,-1978335189)
}

function Use-Msvc {
    $vswhere = Join-Path $env:ProgramFiles 'Microsoft Visual Studio/Installer/vswhere.exe'
    $program32 = [Environment]::GetFolderPath('ProgramFilesX86')
    if ($program32) { $vswhere = Join-Path $program32 'Microsoft Visual Studio/Installer/vswhere.exe' }
    $install = $null
    if (Test-Path -LiteralPath $vswhere) {
        $install = (Invoke-HiddenProgram $vswhere @('-latest','-products','*','-requires','Microsoft.VisualStudio.Component.VC.Tools.x86.x64','-property','installationPath') -TimeoutMs 30000).Trim()
    }
    if (!$install) {
        Write-Host 'Installing the MSVC C++ build tools and Windows SDK...'
        Install-WinGetPackage Microsoft.VisualStudio.2022.BuildTools @('--override','--wait --passive --norestart --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended')
        if (Test-Path -LiteralPath $vswhere) {
            $install = (Invoke-HiddenProgram $vswhere @('-latest','-products','*','-requires','Microsoft.VisualStudio.Component.VC.Tools.x86.x64','-property','installationPath') -TimeoutMs 30000).Trim()
        }
    }
    if (!$install) { throw 'MSVC x64 was not found after installer completion.' }
    $vc = Get-ChildItem -LiteralPath (Join-Path $install 'VC/Tools/MSVC') -Directory |
        Where-Object { $_.Name -match '^\d+(\.\d+){1,3}$' -and (Test-Path -LiteralPath "$($_.FullName)/bin/Hostx64/x64/link.exe") } |
        Sort-Object { [version]$_.Name } -Descending |
        Select-Object -First 1
    $sdk = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots').KitsRoot10
    $sdkLib = Get-ChildItem -LiteralPath "$sdk/Lib" -Directory |
        Where-Object { (Test-Path "$($_.FullName)/ucrt/x64/ucrt.lib") -and (Test-Path "$($_.FullName)/um/x64/kernel32.lib") } |
        Sort-Object { [version]$_.Name } -Descending |
        Select-Object -First 1
    if (!$vc -or !$sdkLib) { throw 'Add the MSVC x64 tools and a Windows SDK using Visual Studio Installer.' }
    $tool = $vc.FullName
    $sdkVersion = $sdkLib.Name
    $env:Path = "$tool/bin/Hostx64/x64;$sdk/bin/$sdkVersion/x64;$env:Path"
    $env:LIB = "$tool/lib/x64;$sdk/Lib/$sdkVersion/ucrt/x64;$sdk/Lib/$sdkVersion/um/x64"
    $env:INCLUDE = "$tool/include;$sdk/Include/$sdkVersion/ucrt;$sdk/Include/$sdkVersion/um;$sdk/Include/$sdkVersion/shared"
}

function Build-Komorebi {
    param([string] $Repo, [string] $Cache, [string] $Destination)
    Use-Msvc
    $rustup = (Get-Command rustup.exe -ErrorAction SilentlyContinue).Source
    if (!$rustup) {
        $rustup = Join-Path $env:USERPROFILE '.cargo/bin/rustup.exe'
        if (!(Test-Path -LiteralPath $rustup)) { Install-WinGetPackage Rustlang.Rustup }
    }
    if (!(Test-Path -LiteralPath $rustup)) { throw 'Rustup was not found. Open a new shell and rerun setup.' }
    $toolchain = '1.96.0-x86_64-pc-windows-msvc'
    $rust = Invoke-HiddenProgram $rustup @('run',$toolchain,'rustc','--version') -TimeoutMs 30000 -SuccessCodes @(0,1)
    if ($rust -notmatch '^rustc 1\.96\.0\b') {
        $null = Invoke-HiddenProgram $rustup @('toolchain','install',$toolchain,'--profile','minimal') -TimeoutMs 900000
    }
    $cargo = Join-Path (Split-Path $rustup) cargo.exe
    $target = if ($env:CARGO_TARGET_DIR) { [IO.Path]::GetFullPath($env:CARGO_TARGET_DIR) } else { Join-Path $Cache cargo }
    $null = Invoke-HiddenProgram $cargo @("+$toolchain",'build','--locked','--release','--manifest-path',"$Repo/vendor/komorebi/Cargo.toml",
        '--target-dir',$target,'-p','komorebi','-p','komorebic','-p','komorebic-no-console','-p','komorebi-shortcuts','--bins') -Directory "$Repo/vendor/komorebi" -TimeoutMs 3600000
    foreach ($name in @('komorebi','komorebic','komorebic-no-console','komorebi-empty-workspace','komorebi-remember-float','komorebi-window-action','komorebi-shortcuts')) {
        Copy-Item -LiteralPath "$target/release/$name.exe" -Destination $Destination
    }
}

function Install-Hotkeys {
    param([string] $Cache, [string] $Destination)
    $zip = Join-Path $Cache whkd.zip
    Get-VerifiedDownload 'https://github.com/LGUG2Z/whkd/releases/download/v0.2.10/whkd-0.2.10-x86_64-pc-windows-msvc.zip' $zip '1c57d2132a27e288955ed5101125cdb3c9ceb902d72b872ddbb2d7f8ad77a58d'
    Export-DesktopArchiveFile $zip 'whkd.exe' $Destination
}

function Get-YasbPython {
    param([string] $Cache, [string] $PythonExe, [string] $Work)
    if (!$PythonExe) {
        Get-VerifiedDownload 'https://api.nuget.org/v3-flatcontainer/python/3.15.0/python.3.15.0.nupkg' "$Cache/python.zip" '2F59399A704F1B7078606ECA622992021FA4521058E25FDD09E55F8533F2A12E'
        Expand-Archive -LiteralPath "$Cache/python.zip" -DestinationPath "$Work/python"
        $PythonExe = Join-Path $Work 'python/tools/python.exe'
    }
    $PythonExe = (Resolve-Path -LiteralPath $PythonExe).Path
    $null = Invoke-HiddenProgram $PythonExe @('-I','-B','-c','import struct, sys; assert sys.version_info[:2] == (3, 15) and struct.calcsize("P") == 8, "YASB needs Python 3.15 x64"') -TimeoutMs 30000
    (Resolve-Path -LiteralPath $PythonExe).Path
}

function Install-YasbRuntime {
    param([string] $Cache, [string] $Destination, [string] $Msi, [string] $PythonExe)
    # Executables and Python modules must never come from a previous extraction.
    $parent = (Get-Item -LiteralPath $Cache).FullName
    $workName = 'yb-' + [guid]::NewGuid().ToString('n').Substring(0,12)
    $work = (New-Item -ItemType Directory -Path (Join-Path $parent $workName) -ErrorAction Stop).FullName
    try {
        Build-YasbRuntime $Cache $Destination $Msi $PythonExe $work
    } finally {
        $item = Get-Item -LiteralPath $work -Force -ErrorAction SilentlyContinue
        if ($item -and !$item.LinkType -and $item.Parent.FullName -eq $parent -and $item.Name -ceq $workName) {
            try { Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop }
            catch { Write-Warning "Temporary build directory retained: $work" }
        }
    }
}

function Build-YasbRuntime {
    param([string] $Cache, [string] $Destination, [string] $Msi, [string] $PythonExe, [string] $Work)
    $patchDirectory = Join-Path $PSScriptRoot '../patches/yasb'
    $PythonExe = Get-YasbPython $Cache $PythonExe $Work
    $sourceArgs = @("$Cache/yasb-src.zip")
    # Both builds need the same verified appbar source for fullscreen transitions.
    $sha = '6c57d5f04035bdf2ca7da714ce5ff43fac276882'
    Get-VerifiedDownload "https://codeload.github.com/amnweb/yasb/zip/$sha" "$Cache/yasb-src.zip" 'BC8CDAEBFE00C8C8D66593124BF3E3B61BB21B7C6A7D1B78B8E367CD9CA6B8DF'
    if ($Msi) {
        $msiPath = (Resolve-Path -LiteralPath $Msi).Path
        if ((Get-FileHash -LiteralPath $msiPath).Hash -ne 'A867DBEA66508974F16EDC10636FEA8C2F7E6DD96C54BD2A87AD6341896B1119') {
            throw 'The MSI does not match the verified YASB 6c57d5f0 installer.'
        }
        $adminTarget = Join-Path $Work 'msi'
        $null = New-Item -ItemType Directory -Path $adminTarget
        $null = Invoke-HiddenProgram "$env:WINDIR/System32/msiexec.exe" @('/a',$msiPath,'/qn',"TARGETDIR=$adminTarget") -TimeoutMs 180000
        $yasb = Get-ChildItem -LiteralPath $adminTarget -Filter yasb.exe -Recurse -File | Select-Object -First 1
        if (!$yasb) { throw 'The MSI did not contain yasb.exe.' }
        Get-ChildItem -LiteralPath $yasb.DirectoryName -Force -Exclude '*.msi' | Copy-Item -Destination $Destination -Recurse
    } else {
        Expand-Archive -LiteralPath "$Cache/yasb-src.zip" -DestinationPath "$Work/src"
        $source = Join-Path $Work "src/yasb-$sha"
        $modules = @(
            @{ Source='event_listener.py'; Target='komorebi/event_listener.py'; Hash='236DC812D44DA1B9B6E48A630820AB23BAB1DD1038D4597486DE7F9A0D89ED24' },
            @{ Source='workspaces.py'; Target='komorebi/workspaces.py'; Hash='A2064C2E006B91B99A14DBF7285071E1B2C26251981090EEF8952D7948718A1D' },
            @{ Source='systray_model.py'; Target='systray/model.py'; Hash='3B8B78B9F1CC0D74B0638CF02372F6DF6F59254A8D664B0D88D66AE2E6E70780' }
        )
        foreach ($module in $modules) {
            $destinationModule = Join-Path $source "src/core/services/$($module.Target)"
            if ((Get-FileHash -LiteralPath $destinationModule).Hash -ne $module.Hash) {
                throw "Unexpected upstream YASB module $($module.Target)."
            }
            Copy-Item -LiteralPath "$patchDirectory/$($module.Source)" -Destination $destinationModule -Force
        }
        $null = Invoke-HiddenProgram $PythonExe @('-I','-m','venv',"$Work/venv") -Directory $Work -TimeoutMs 180000
        $venvPython = Join-Path $Work 'venv/Scripts/python.exe'
        $pipArgs = @('-I','-m','pip','install','--disable-pip-version-check','--progress-bar','off',
            '--constraint',"$PSScriptRoot/yasb-build-constraints.txt","$source[packaging]")
        $null = Invoke-HiddenProgram $venvPython $pipArgs -Directory $Work -TimeoutMs 1800000
        $settings = Join-Path $source 'src/settings.py'
        $settingsText = [IO.File]::ReadAllText($settings).Replace('RELEASE_CHANNEL = "stable"', 'RELEASE_CHANNEL = "dev-6c57d5f0"')
        [IO.File]::WriteAllText($settings, $settingsText)
        $outputDir = Join-Path $Work 'out'
        $null = Invoke-HiddenProgram $venvPython @('build.py','build_exe','--build-exe',$outputDir) -Directory "$source/src" -TimeoutMs 1800000
        Get-ChildItem -LiteralPath $outputDir -Force | Copy-Item -Destination $Destination -Recurse
    }
    if (!(Test-Path -LiteralPath "$Destination/yasb.exe")) { throw 'No YASB executable was staged.' }
    $null = Invoke-HiddenProgram $PythonExe (@('-I','-B',"$PSScriptRoot/update-yasb-library.py","$Destination/lib/library.zip",$patchDirectory) + $sourceArgs) -TimeoutMs 180000
}

function Get-DesktopFonts {
    param([string] $Cache, [string] $Destination)
    Get-VerifiedDownload 'https://github.com/ryanoasis/nerd-fonts/releases/download/v3.5.1/CascadiaCode.zip' "$Cache/CascadiaCode.zip" '1298BF92698AFA06185CF1D05E6AE05F2D8A1E8C3CB45DDF4C3035168AB342A1'
    foreach ($name in @('Regular','Bold')) {
        Export-DesktopArchiveFile "$Cache/CascadiaCode.zip" "CaskaydiaCoveNerdFontPropo-$name.ttf" $Destination
    }
}

function Install-DesktopFonts {
    param([string] $Source)
    $fonts = Join-Path $env:LOCALAPPDATA 'Microsoft/Windows/Fonts'
    $key = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Fonts'
    $null = New-Item -ItemType Directory -Path $fonts -Force
    if (!(Test-Path -LiteralPath $key)) { $null = New-Item -Path $key }
    Add-Type -Namespace PortableDesktop -Name FontResources -MemberDefinition @'
        [System.Runtime.InteropServices.DllImport("gdi32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
        public static extern int AddFontResource(string path);
        [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
        public static extern bool SendNotifyMessage(System.IntPtr handle, uint message, System.IntPtr wParam, System.IntPtr lParam);
'@
    $added = $false
    foreach ($name in @('Regular','Bold')) {
        $file = "CaskaydiaCoveNerdFontPropo-$name.ttf"
        $target = Join-Path $fonts $file
        $value = "CaskaydiaCove Nerd Font Propo $name (TrueType)"
        if (!(Test-Path -LiteralPath $target)) {
            Copy-Item -LiteralPath "$Source/$file" -Destination $target
            if ([PortableDesktop.FontResources]::AddFontResource($target) -gt 0) { $added = $true }
        }
        $null = New-ItemProperty -LiteralPath $key -Name $value -Value $target -PropertyType String -Force
    }
    if ($added) {
        $null = [PortableDesktop.FontResources]::SendNotifyMessage([IntPtr]0xffff, 0x001d, [IntPtr]::Zero, [IntPtr]::Zero)
    }
}
