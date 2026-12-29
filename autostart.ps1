# Runs the reader hidden in the background from every logon on, as a Windows task without administrator rights.
#   .\autostart.ps1           set up and start now (also restarts it after an update)
#   .\autostart.ps1 -Remove   stop it and remove the task
param([switch]$Remove)
$ErrorActionPreference = 'Stop'
$name = 'DarkOrbit Home Assistant'
$script = "$PSScriptRoot\darkorbit-ha.ps1"
if (-not $Remove -and -not (Test-Path "$PSScriptRoot\config.json")) { throw 'Run .\darkorbit-ha.ps1 -Setup first.' }

if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $name
    Unregister-ScheduledTask -TaskName $name -Confirm:$false
}
# only processes running exactly this script
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match ('-File\s+"?' + [regex]::Escape($script)) } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
if ($Remove) { Write-Host 'Autostart removed. To remove the entities too: .\darkorbit-ha.ps1 -RemoveEntities'; return }

$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -WorkingDirectory $PSScriptRoot `
    -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$script`""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
[void](Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
    -Description 'Sends DarkOrbit values to Home Assistant. Remove with autostart.ps1 -Remove')
Start-ScheduledTask -TaskName $name
Write-Host "Autostart set up: $name"
