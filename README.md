# AllySleepFix

Ally Sleep Fix
====================

Sleep/wake fixes for the ROG Xbox Ally X (and other Windows handhelds) without
installing a full overlay suite. Made for setups that boot into Playnite via
AnyFSE, but it works with any launcher. For people who don't want to install a full replacement like Winhanced. 

WHAT IT CHANGES
---------------
Power plan (applied to every power plan on the device):
  * Allow wake timers ............. Disabled (plugged in and on battery)
  * Network connectivity in standby  Disabled (the device disconnects Wi-Fi
                                     while asleep, so updates, downloads and
                                     notifications can't wake it or drain it)
  * Require sign-in on wake ........ Never (wake straight back into the game)
  * Hibernate after ................ 3 hours asleep on battery (default;
                                     never while plugged in)
  * USB selective suspend .......... Enabled on battery

Windows:
  * Hibernate turned on (needed for "hibernate after").
  * Automatic Maintenance no longer wakes the device.
  * Windows Update no longer wakes the device to install updates.
  * Wi-Fi / Ethernet adapters can no longer wake the device. Bluetooth is left
    alone, so your controller pairing is not affected.

Game suspend/resume helper (optional component):
  * A small background program (AllySleepHelper.exe, about 20 KB, no window)
    freezes the game you are playing the moment the screen turns off for sleep,
    and unfreezes it 1.5 seconds after wake. The game does not run, tick its
    timers or talk to the GPU while the device is asleep, which is what makes
    games crash, stutter or lose their audio/controller after resume.
  * Playnite, AnyFSE, the Xbox app, Armoury Crate, Steam and AntiMicroX are
    never frozen.
  * It also re-unfreezes anything it froze if it is ever closed or crashes.

The fixes are re-applied automatically at every boot, because Windows feature
updates and driver updates tend to reset them.

FILES
-----
  C:\Program Files\AllySleepFix\           program files
  C:\ProgramData\AllySleepFix\config.ini   helper settings (exclusions, delay)
  C:\ProgramData\AllySleepFix\helper.log   what the helper froze/resumed
  C:\ProgramData\AllySleepFix\install.log  what the installer changed
  C:\ProgramData\AllySleepFix\backup.json  your original settings

UNINSTALL
---------
Settings > Apps > Installed apps > Ally Sleep Fix > Uninstall.
Every setting listed above is put back exactly as it was before the first
install (from backup.json). Reinstalling never overwrites that backup.

NOTES
-----
  * Online games will usually disconnect while asleep no matter what, and some
    anti-cheat protected games refuse to be frozen; the helper logs this and
    leaves them alone.
  * To keep Wi-Fi connected while asleep on the dock (for downloads), run the
    installer again and tick "Stay connected to the network while plugged in".
  * Turning the RGB off during sleep is an Armoury Crate SE setting
    (Settings > lights off in sleep mode); it saves a little more battery.
  * Silent install: AllySleepFix-Setup.exe /S
    Silent uninstall: "C:\Program Files\AllySleepFix\Uninstall.exe" /S
