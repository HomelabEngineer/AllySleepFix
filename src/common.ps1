# Ally Sleep Fix - shared definitions for apply.ps1 and restore.ps1
# Plain ASCII on purpose: Windows PowerShell 5.1 reads BOM-less scripts as ANSI.

$script:DataDir    = Join-Path $env:ProgramData 'AllySleepFix'
$script:BackupFile = Join-Path $script:DataDir 'backup.json'
$script:OptionsFile = Join-Path $script:DataDir 'options.json'
$script:ConfigFile = Join-Path $script:DataDir 'config.ini'
$script:LogFile    = Join-Path $script:DataDir 'install.log'
$script:TaskPath   = '\AllySleepFix\'

$SUB_SLEEP = '238c9fa8-0aad-41ed-83f4-97be242c8f20'
$SUB_NONE  = 'fea3413e-7e05-4911-9a71-700331f1c294'
$SUB_USB   = '2a737441-1930-4402-8d77-b2bebba308a3'

function Write-Log([string]$Message) {
    if (-not (Test-Path $script:DataDir)) { New-Item -ItemType Directory -Force -Path $script:DataDir | Out-Null }
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    try { Add-Content -Path $script:LogFile -Value $line -Encoding UTF8 } catch { }
    Write-Host $line
}

# Every power setting this tool may change. AC/DC = $null means "leave alone".
function Get-FixSettings($Options) {
    $hibSeconds = [int]$Options.HibernateAfterMinutes * 60
    $netAC = 0
    if ($Options.KeepNetworkOnAC) { $netAC = $null }
    $lock = 0
    if ($Options.KeepWakePassword) { $lock = $null }

    $list = @(
        @{ Name = 'Allow wake timers';                  Sub = $SUB_SLEEP; Setting = 'bd3b718a-0680-4d9d-8ab2-e1d2b4ac806d'; AC = 0;     DC = 0 },
        @{ Name = 'Networking connectivity in standby'; Sub = $SUB_NONE;  Setting = 'f15576e8-98b7-4186-b944-eafa664402d9'; AC = $netAC; DC = 0 },
        @{ Name = 'Require sign-in on wake';            Sub = $SUB_NONE;  Setting = '0e796bdb-100d-47d6-a2d5-f7d2daa51f51'; AC = $lock;  DC = $lock },
        @{ Name = 'Hibernate after (seconds)';          Sub = $SUB_SLEEP; Setting = '9d7815a6-7ee4-497e-8888-515a05f02364'; AC = 0;     DC = $hibSeconds },
        @{ Name = 'USB selective suspend';              Sub = $SUB_USB;   Setting = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'; AC = $null; DC = 1 }
    )
    return $list
}

# Registry values this tool may change.
function Get-FixRegistry {
    return @(
        # Stop Automatic Maintenance from waking the device at night.
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\Maintenance'; Name = 'WakeUp'; Value = 0 },
        # Stop Windows Update from waking the device to install updates.
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'; Name = 'AUPowerManagement'; Value = 0 }
    )
}

function Get-PowerSchemes {
    $out = & powercfg.exe /list 2>$null
    $guids = @()
    foreach ($m in [regex]::Matches(($out -join "`n"), '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')) {
        $g = $m.Value.ToLowerInvariant()
        if ($guids -notcontains $g) { $guids += $g }
    }
    return $guids
}

function Get-ActiveScheme {
    $out = & powercfg.exe /getactivescheme 2>$null
    $m = [regex]::Match(($out -join "`n"), '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')
    if ($m.Success) { return $m.Value.ToLowerInvariant() }
    return $null
}

# Reads the current AC/DC index of a setting. Language-neutral: powercfg always
# prints the current AC value and then the current DC value as the last two
# 0xNNNNNNNN numbers of the query output.
function Get-PowerValue([string]$Scheme, [string]$Sub, [string]$Setting) {
    $out = & powercfg.exe /qh $Scheme $Sub $Setting 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $out) { return $null }
    $vals = @()
    foreach ($m in [regex]::Matches(($out -join "`n"), '0x([0-9a-fA-F]{8})')) {
        $vals += [Convert]::ToUInt32($m.Groups[1].Value, 16)
    }
    if ($vals.Count -lt 2) { return $null }
    return @{ AC = [uint32]$vals[$vals.Count - 2]; DC = [uint32]$vals[$vals.Count - 1] }
}

function Set-PowerValue([string]$Scheme, [string]$Sub, [string]$Setting, $AC, $DC) {
    if ($null -ne $AC) { & powercfg.exe /setacvalueindex $Scheme $Sub $Setting ([uint32]$AC) 2>$null | Out-Null }
    if ($null -ne $DC) { & powercfg.exe /setdcvalueindex $Scheme $Sub $Setting ([uint32]$DC) 2>$null | Out-Null }
}

# Windows' own default for a setting in a scheme (used only if the backup is lost).
function Get-DefaultPowerValue([string]$Scheme, [string]$Sub, [string]$Setting) {
    $key = "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerSettings\$Sub\$Setting\DefaultPowerSchemeValues\$Scheme"
    if (-not (Test-Path $key)) { return $null }
    $p = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
    if (-not $p) { return $null }
    return @{ AC = $p.ACSettingIndex; DC = $p.DCSettingIndex }
}

function Get-WakeArmedNetworkDevices {
    $armed = @(& powercfg.exe /devicequery wake_armed 2>$null | ForEach-Object { "$_".Trim() } | Where-Object { $_ -and $_ -ne 'NONE' })
    $netNames = @()
    try { $netNames = @(Get-NetAdapter -IncludeHidden -ErrorAction Stop | ForEach-Object { $_.InterfaceDescription }) } catch { }
    $result = @()
    foreach ($d in $armed) {
        if ($d -match 'Bluetooth') { continue }   # keep Bluetooth (controllers) untouched
        if (($netNames -contains $d) -or ($d -match 'Wi-?Fi|Wireless|WLAN|Ethernet|Network|GbE|LAN')) { $result += $d }
    }
    return $result
}

function Read-Json([string]$Path) {
    if (-not (Test-Path $Path)) { return $null }
    try { return (Get-Content -Path $Path -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Write-Json($Object, [string]$Path) {
    $Object | ConvertTo-Json -Depth 6 | Set-Content -Path $Path -Encoding UTF8
}
