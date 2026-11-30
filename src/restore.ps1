# Ally Sleep Fix - undoes everything apply.ps1 did.
# Puts every changed setting back to the value saved before the first install.
# If the backup is missing, falls back to Windows' own defaults for those settings.

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')
$InstallDir = $PSScriptRoot
$helperExe = Join-Path $InstallDir 'AllySleepHelper.exe'

Write-Log 'Uninstall: restoring original settings.'

# ---------------------------------------------------------------- stop the helper (it unfreezes anything it froze)
if (Test-Path $helperExe) {
    Start-Process -FilePath $helperExe -ArgumentList '--exit' -Wait -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 10 -and (Get-Process -Name 'AllySleepHelper' -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
    Get-Process -Name 'AllySleepHelper' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Process -FilePath $helperExe -ArgumentList '--resume-orphans' -Wait -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------- scheduled tasks
foreach ($t in @('Helper', 'Reapply')) {
    Unregister-ScheduledTask -TaskPath $TaskPath -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue
}
try {
    $svc = New-Object -ComObject 'Schedule.Service'
    $svc.Connect()
    $svc.GetFolder('\').DeleteFolder('AllySleepFix', 0)
} catch { }

$b = Read-Json $BackupFile
if ($b) {
    # ------------------------------------------------------------ power plan values
    $n = 0
    $existing = Get-PowerSchemes
    foreach ($p in @($b.PowerValues)) {
        if (-not $p) { continue }
        if ($existing -notcontains $p.Scheme) { continue }
        Set-PowerValue $p.Scheme $p.Sub $p.Setting $p.AC $p.DC
        $n++
    }
    Write-Log "Restored $n power plan value(s)."

    # ------------------------------------------------------------ registry
    foreach ($r in @($b.Registry)) {
        if (-not $r) { continue }
        if ($r.Existed) {
            if (-not (Test-Path $r.Path)) { New-Item -Path $r.Path -Force | Out-Null }
            New-ItemProperty -Path $r.Path -Name $r.Name -Value ([int]$r.Value) -PropertyType DWord -Force | Out-Null
        } else {
            Remove-ItemProperty -Path $r.Path -Name $r.Name -ErrorAction SilentlyContinue
            # Remove keys this tool created, if they are now empty.
            if (-not $r.KeyExisted -and (Test-Path $r.Path)) {
                $k = Get-Item -Path $r.Path
                if ($k.ValueCount -eq 0 -and $k.SubKeyCount -eq 0) { Remove-Item -Path $r.Path -ErrorAction SilentlyContinue }
            }
        }
    }
    Write-Log 'Restored registry values.'

    # ------------------------------------------------------------ wake devices
    foreach ($d in @($b.WakeDevices)) {
        if (-not $d) { continue }
        & powercfg.exe /deviceenablewake "$d" 2>$null | Out-Null
        Write-Log "Allowed '$d' to wake the device again."
    }

    # ------------------------------------------------------------ hibernate
    if ($b.Hibernate) {
        if ($null -ne $b.Hibernate.Enabled -and [int]$b.Hibernate.Enabled -eq 0) {
            & powercfg.exe /hibernate off 2>$null | Out-Null
            Write-Log 'Hibernate turned back off.'
        } elseif ($null -ne $b.Hibernate.HiberFileType -and [int]$b.Hibernate.HiberFileType -eq 1) {
            & powercfg.exe /hibernate /type reduced 2>$null | Out-Null
            Write-Log 'Hibernate file type set back to reduced.'
        }
    }
} else {
    Write-Log 'No backup found: resetting the changed settings to Windows defaults.'
    $o = @{ HibernateAfterMinutes = 0; KeepNetworkOnAC = $false; KeepWakePassword = $false }
    foreach ($scheme in (Get-PowerSchemes)) {
        foreach ($s in (Get-FixSettings $o)) {
            $def = Get-DefaultPowerValue $scheme $s.Sub $s.Setting
            if ($def) { Set-PowerValue $scheme $s.Sub $s.Setting $def.AC $def.DC }
        }
    }
    foreach ($r in (Get-FixRegistry)) {
        Remove-ItemProperty -Path $r.Path -Name $r.Name -ErrorAction SilentlyContinue
    }
    foreach ($d in (& powercfg.exe /devicequery wake_programmable 2>$null)) {
        $d = "$d".Trim()
        if ($d -and $d -ne 'NONE' -and $d -notmatch 'Bluetooth' -and $d -match 'Wi-?Fi|Wireless|WLAN|Ethernet|Network|GbE|LAN') {
            & powercfg.exe /deviceenablewake "$d" 2>$null | Out-Null
        }
    }
}

$active = Get-ActiveScheme
if ($active) { & powercfg.exe /setactive $active 2>$null | Out-Null }

Write-Log 'Uninstall finished.'

# Remove our data folder (logs, backup, helper config).
Remove-Item -Path $DataDir -Recurse -Force -ErrorAction SilentlyContinue
exit 0
