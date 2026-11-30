# Ally Sleep Fix - backs up the current settings, then applies the sleep fixes.
# Safe to run again: the first backup of any setting is never overwritten, so an
# uninstall always goes back to how the device was before the first install.
#
#   apply.ps1 [-HibernateAfterMinutes 180] [-KeepNetworkOnAC] [-KeepWakePassword] [-NoHelper]
#   apply.ps1 -Reapply      (used at boot; re-applies with the saved options)

param(
    [int]$HibernateAfterMinutes = 180,
    [switch]$KeepNetworkOnAC,
    [switch]$KeepWakePassword,
    [switch]$NoHelper,
    [switch]$Reapply
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')
$InstallDir = $PSScriptRoot

New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
# Let the helper (which runs as the signed-in user) write its log, state and config.
& icacls.exe $DataDir /grant '*S-1-5-32-545:(OI)(CI)M' /T /C /Q 2>$null | Out-Null

# ---------------------------------------------------------------- options
if ($Reapply) {
    $o = Read-Json $OptionsFile
    if (-not $o) { Write-Log 'Reapply: no saved options, nothing to do.'; exit 0 }
    $Options = @{
        HibernateAfterMinutes = [int]$o.HibernateAfterMinutes
        KeepNetworkOnAC       = [bool]$o.KeepNetworkOnAC
        KeepWakePassword      = [bool]$o.KeepWakePassword
        NoHelper              = [bool]$o.NoHelper
    }
} else {
    if ($HibernateAfterMinutes -lt 0) { $HibernateAfterMinutes = 0 }
    $Options = @{
        HibernateAfterMinutes = $HibernateAfterMinutes
        KeepNetworkOnAC       = [bool]$KeepNetworkOnAC
        KeepWakePassword      = [bool]$KeepWakePassword
        NoHelper              = [bool]$NoHelper
    }
    Write-Json $Options $OptionsFile
}
$mode = 'Install'
if ($Reapply) { $mode = 'Reapply' }
Write-Log ("{0}: hibernate after {1} min on battery, network on AC kept: {2}, sign-in on wake kept: {3}, helper: {4}" -f `
    $mode, $Options.HibernateAfterMinutes, $Options.KeepNetworkOnAC, $Options.KeepWakePassword, (-not $Options.NoHelper))

# ---------------------------------------------------------------- load or start the backup
$powerBackup = New-Object System.Collections.ArrayList
$regBackup   = New-Object System.Collections.ArrayList
$wakeBackup  = New-Object System.Collections.ArrayList
$hibBackup   = $null
$created     = (Get-Date).ToString('s')
$origActive  = Get-ActiveScheme

$b = Read-Json $BackupFile
if ($b) {
    $created = $b.Created
    if ($b.ActiveScheme) { $origActive = $b.ActiveScheme }
    foreach ($p in @($b.PowerValues)) { if ($p) { [void]$powerBackup.Add(@{ Scheme = $p.Scheme; Sub = $p.Sub; Setting = $p.Setting; AC = $p.AC; DC = $p.DC }) } }
    foreach ($r in @($b.Registry))    { if ($r) { [void]$regBackup.Add(@{ Path = $r.Path; Name = $r.Name; Existed = [bool]$r.Existed; KeyExisted = [bool]$r.KeyExisted; Value = $r.Value }) } }
    foreach ($w in @($b.WakeDevices)) { if ($w) { [void]$wakeBackup.Add([string]$w) } }
    if ($b.Hibernate) { $hibBackup = @{ Enabled = $b.Hibernate.Enabled; HiberFileType = $b.Hibernate.HiberFileType } }
}

function Save-Backup {
    $obj = [ordered]@{
        Version      = 1
        Created      = $created
        ActiveScheme = $origActive
        PowerValues  = @($powerBackup)
        Registry     = @($regBackup)
        WakeDevices  = @($wakeBackup)
        Hibernate    = $hibBackup
    }
    Write-Json $obj $BackupFile
}

# ---------------------------------------------------------------- hibernate (needed for "hibernate after")
$powerKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Power'
if (-not $hibBackup) {
    $pk = Get-ItemProperty -Path $powerKey -ErrorAction SilentlyContinue
    $hibBackup = @{ Enabled = $pk.HibernateEnabled; HiberFileType = $pk.HiberFileType }
    Save-Backup
}
if ($Options.HibernateAfterMinutes -gt 0) {
    & powercfg.exe /hibernate on 2>$null | Out-Null
    & powercfg.exe /hibernate /type full 2>$null | Out-Null
    Write-Log 'Hibernate enabled (full).'
}

# ---------------------------------------------------------------- power plan settings, every plan
$schemes = Get-PowerSchemes
$settings = Get-FixSettings $Options
foreach ($scheme in $schemes) {
    foreach ($s in $settings) {
        $cur = Get-PowerValue $scheme $s.Sub $s.Setting
        if (-not $cur) { continue }   # setting not present on this device/plan
        $bk = $null
        foreach ($p in $powerBackup) {
            if ($p.Scheme -eq $scheme -and $p.Sub -eq $s.Sub -and $p.Setting -eq $s.Setting) { $bk = $p; break }
        }
        if (-not $bk) {
            $bk = @{ Scheme = $scheme; Sub = $s.Sub; Setting = $s.Setting; AC = $cur.AC; DC = $cur.DC }
            [void]$powerBackup.Add($bk)
        }
        # "Leave alone" means the original value, in case an earlier install with
        # different options changed it.
        $ac = $s.AC; if ($null -eq $ac) { $ac = $bk.AC }
        $dc = $s.DC; if ($null -eq $dc) { $dc = $bk.DC }
        Set-PowerValue $scheme $s.Sub $s.Setting $ac $dc
    }
}
Save-Backup
Write-Log ("Power settings applied to {0} power plan(s)." -f $schemes.Count)

# ---------------------------------------------------------------- registry
foreach ($r in (Get-FixRegistry)) {
    $already = $false
    foreach ($e in $regBackup) { if ($e.Path -eq $r.Path -and $e.Name -eq $r.Name) { $already = $true; break } }
    $keyExisted = Test-Path $r.Path
    if (-not $already) {
        $entry = @{ Path = $r.Path; Name = $r.Name; Existed = $false; KeyExisted = $keyExisted; Value = $null }
        if ($keyExisted) {
            $item = Get-ItemProperty -Path $r.Path -Name $r.Name -ErrorAction SilentlyContinue
            if ($null -ne $item) { $entry.Existed = $true; $entry.Value = $item.($r.Name) }
        }
        [void]$regBackup.Add($entry)
        Save-Backup
    }
    if (-not $keyExisted) { New-Item -Path $r.Path -Force | Out-Null }
    New-ItemProperty -Path $r.Path -Name $r.Name -Value $r.Value -PropertyType DWord -Force | Out-Null
}
Write-Log 'Disabled wake-ups for Automatic Maintenance and Windows Update.'

# ---------------------------------------------------------------- network adapters waking the device
foreach ($d in (Get-WakeArmedNetworkDevices)) {
    & powercfg.exe /devicedisablewake "$d" 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) {
        if ($wakeBackup -notcontains $d) { [void]$wakeBackup.Add($d) }
        Write-Log "Stopped '$d' from waking the device."
    }
}
Save-Backup

# ---------------------------------------------------------------- make the active plan pick up the changes
$active = Get-ActiveScheme
if ($active) { & powercfg.exe /setactive $active 2>$null | Out-Null }

if ($Reapply) { Write-Log 'Reapply finished.'; exit 0 }

# ---------------------------------------------------------------- helper config (kept across reinstalls)
if (-not (Test-Path $ConfigFile)) {
@'
; Ally Sleep Fix - game suspend/resume helper settings.
; Changes take effect the next time the device goes to sleep.

; Freeze the game you are playing when the device sleeps, unfreeze it on wake.
SuspendGames=true

; Wait this long after wake before unfreezing (lets the display, GPU and
; controllers come back first). Raise to 2500-3000 if a game still hiccups.
ResumeDelayMs=1500

; Only freeze apps that fill the whole screen (fullscreen or borderless).
RequireFullscreen=true

; Also freeze processes the game started (launcher helpers, crash handlers).
SuspendChildProcesses=true

; Treat the screen turning off as the start of sleep (Modern Standby).
SuspendOnDisplayOff=true

; If an overlay is in front when you press power, freeze the game you were
; playing up to this many seconds ago.
RecentGameSeconds=20

; Programs that are never frozen (comma separated, * wildcards allowed).
Exclude=explorer.exe,dwm.exe,ApplicationFrameHost.exe,ShellExperienceHost.exe,StartMenuExperienceHost.exe,SearchHost.exe,TextInputHost.exe,LockApp.exe,Playnite.FullscreenApp.exe,Playnite.DesktopApp.exe,AnyFSE*.exe,XboxPcApp*.exe,GameBar*.exe,ArmouryCrate*.exe,ArmourySocketServer.exe,steam.exe,steamwebhelper.exe,antimicrox.exe
'@ | Set-Content -Path $ConfigFile -Encoding ASCII
}

# ---------------------------------------------------------------- scheduled tasks
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$common = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -StartWhenAvailable

# Re-apply at every boot: Windows feature updates and driver updates like to reset these.
$reapplyAction = New-ScheduledTaskAction -Execute $psExe `
    -Argument ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Reapply' -f (Join-Path $InstallDir 'apply.ps1'))
$reapplyTrigger = New-ScheduledTaskTrigger -AtStartup
$reapplyPrincipal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskPath $TaskPath -TaskName 'Reapply' -Action $reapplyAction -Trigger $reapplyTrigger `
    -Principal $reapplyPrincipal -Settings $common -Description 'Ally Sleep Fix: re-applies sleep fixes at boot.' -Force | Out-Null

$helperExe = Join-Path $InstallDir 'AllySleepHelper.exe'
if (-not $Options.NoHelper -and (Test-Path $helperExe)) {
    $hAction = New-ScheduledTaskAction -Execute $helperExe
    $hTrigger = New-ScheduledTaskTrigger -AtLogOn
    # Runs as whoever signs in, elevated when they are an admin so it can also freeze elevated games.
    $hPrincipal = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Highest
    $hSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -StartWhenAvailable `
        -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskPath $TaskPath -TaskName 'Helper' -Action $hAction -Trigger $hTrigger `
        -Principal $hPrincipal -Settings $hSettings -Description 'Ally Sleep Fix: freezes the running game during sleep and resumes it on wake.' -Force | Out-Null
    Start-ScheduledTask -TaskPath $TaskPath -TaskName 'Helper' -ErrorAction SilentlyContinue
    Write-Log 'Game suspend/resume helper registered and started.'
} else {
    if (Get-ScheduledTask -TaskPath $TaskPath -TaskName 'Helper' -ErrorAction SilentlyContinue) {
        if (Test-Path $helperExe) { Start-Process -FilePath $helperExe -ArgumentList '--exit' -Wait -ErrorAction SilentlyContinue }
        Unregister-ScheduledTask -TaskPath $TaskPath -TaskName 'Helper' -Confirm:$false -ErrorAction SilentlyContinue
        Write-Log 'Game suspend/resume helper removed.'
    }
}

Write-Log 'Done.'
exit 0
