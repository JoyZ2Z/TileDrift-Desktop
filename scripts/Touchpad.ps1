$portableTouchpadKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\PrecisionTouchPad'

function Assert-PortableTouchpadValues($Values, [switch] $AllowMissing) {
    if ($Values -isnot [Collections.IDictionary] -or !$Values.Count) { throw 'Missing touchpad settings.' }
    foreach ($name in $Values.Keys) {
        if ($name -notmatch '\A(Three|Four)Finger(SlideEnabled|TapEnabled|(Up|Down|Left|Right)(KeyParams)?|TapKeyParams)\z') {
            throw "Unexpected touchpad setting $name."
        }
        $value = $Values[$name]
        if ($AllowMissing -and $null -eq $value) { continue }
        if (($value -isnot [int] -and $value -isnot [long]) -or $value -lt [int]::MinValue -or $value -gt [int]::MaxValue) {
            throw "Invalid touchpad value for $name."
        }
    }
}

function Assert-PortableTouchpadRecord($Record) {
    Assert-PortableTouchpadValues $Record.Applied
    Assert-PortableTouchpadValues $Record.Previous -AllowMissing
    if ($Record.Applied.Count -ne $Record.Previous.Count) { throw 'Incomplete touchpad record.' }
    foreach ($key in $Record.Applied.Keys) {
        if (!$Record.Previous.Contains($key)) { throw 'Missing previous touchpad setting.' }
    }
}

function Get-PortableTouchpadSettings {
    param([string[]] $Names)
    $settings = Get-ItemProperty -LiteralPath $portableTouchpadKey -ErrorAction SilentlyContinue
    $values = [ordered]@{}
    foreach ($name in $Names) {
        $values[$name] = if ($settings) { $settings.PSObject.Properties[$name]?.Value } else { $null }
    }
    $values
}

function Set-PortableTouchpadSettings {
    param([System.Collections.IDictionary] $Values)
    Assert-PortableTouchpadValues $Values -AllowMissing
    if (!(Test-Path -LiteralPath $portableTouchpadKey)) { $null = New-Item -Path $portableTouchpadKey }
    foreach ($name in ($Values.Keys | Sort-Object { [int]($_ -like '*SlideEnabled') })) {
        $value = $Values[$name]
        if ($null -eq $value) {
            Remove-ItemProperty -LiteralPath $portableTouchpadKey -Name $name -ErrorAction SilentlyContinue
        } else {
            $null = New-ItemProperty -LiteralPath $portableTouchpadKey -Name $name -Value ([int]$value) -PropertyType DWord -Force
        }
    }
    if (!('PortableDesktop.TouchpadNotification' -as [type])) {
        Add-Type -Namespace PortableDesktop -Name TouchpadNotification -MemberDefinition @'
        [System.Runtime.InteropServices.DllImport("user32.dll", CharSet=System.Runtime.InteropServices.CharSet.Unicode)]
        public static extern bool SendNotifyMessage(System.IntPtr handle, uint message, System.IntPtr wParam, string section);
'@
    }
    $null = [PortableDesktop.TouchpadNotification]::SendNotifyMessage([IntPtr]0xffff,0x001a,[IntPtr]::Zero,'PrecisionTouchPad')
}
