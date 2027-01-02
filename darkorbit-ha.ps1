# Reads the DarkOrbit window by text recognition and keeps Home Assistant entities up to date through MQTT.
# Read-only: no input to the game, no access to its memory, network traffic or files.
#
#   .\darkorbit-ha.ps1 -Setup            enter the MQTT broker, test the connection, save config.json
#   .\darkorbit-ha.ps1                   run (autostart.ps1 starts it at logon)
#   .\darkorbit-ha.ps1 -Once             read the game once and show the values, nothing is sent
#   .\darkorbit-ha.ps1 -Once -Image x.png   the same with a screenshot of the game window
#   .\darkorbit-ha.ps1 -Once -SaveCrops folder   also save pictures of the detected windows
#   .\darkorbit-ha.ps1 -NameAmmo         give names to the items in the hotbar that are not known yet
#   .\darkorbit-ha.ps1 -StatusFile x.json   also write the values to a file; works without a broker, too; several files separated by |
#   .\darkorbit-ha.ps1 -RemoveEntities   remove the device from Home Assistant
param(
    [switch]$Setup,
    [switch]$Once,
    [string]$Image,
    [string]$SaveCrops,
    [switch]$NameAmmo,
    [switch]$RemoveEntities,
    [string]$StatusFile,
    [string]$ConfigPath = "$PSScriptRoot\config.json",
    [string]$DataPath = "$PSScriptRoot\data",
    [int]$StopAfterSeconds = 0         # for tests
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\src\State.ps1"
. "$PSScriptRoot\src\Entities.ps1"

function Read-Config {
    $config = [ordered]@{
        host = ''; port = 1883; tls = $false; user = ''; password = ''
        language = 'de'; deviceId = 'darkorbit'; deviceName = 'DarkOrbit'; discoveryPrefix = 'homeassistant'; intervalSeconds = 2
    }
    if (Test-Path $ConfigPath) {
        foreach ($p in ([IO.File]::ReadAllText($ConfigPath) | ConvertFrom-Json).PSObject.Properties) { $config[$p.Name] = $p.Value }
    }
    if ($config.deviceId -notmatch '^[A-Za-z0-9_-]+$') { throw 'deviceId in config.json may only contain letters, digits, _ and -.' }
    $config
}

$config = Read-Config
$topics = Get-Topics $config

function Connect-Broker {
    if (-not ('DoMqtt' -as [type])) { Add-Type -ReferencedAssemblies System -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\src\Mqtt.cs")) }
    $plain = ''
    if ($config.password) {
        # encrypted by Windows for this user on this computer
        try { $secure = ConvertTo-SecureString $config.password }
        catch { throw [UnauthorizedAccessException]'The saved password cannot be decrypted here. Run -Setup again.' }
        $plain = (New-Object Net.NetworkCredential '', $secure).Password
    }
    $clientId = "darkorbit-$($config.deviceId)-$PID"
    try { [DoMqtt]::new($config.host, $config.port, $config.tls, $clientId, $config.user, $plain, $topics.Availability, 'offline', 30) }
    catch { throw $_.Exception.GetBaseException() }
}

if ($Setup) {
    function Read-Answer([string]$Question, $Default) { $answer = Read-Host "$Question [$Default]"; if ($answer) { $answer.Trim() } else { $Default } }
    $config.host = Read-Answer 'MQTT broker, usually the address of Home Assistant' $config.host
    $config.port = [int](Read-Answer 'Port' $config.port)
    $config.tls = (Read-Answer 'Encrypted connection (TLS), y/n' $(if ($config.tls) { 'y' } else { 'n' })) -match '^[yj]'
    $config.user = Read-Answer 'MQTT user' $config.user
    $secure = Read-Host 'MQTT password (empty = keep)' -AsSecureString
    if ($secure.Length) { $config.password = ConvertFrom-SecureString $secure }
    $client = Connect-Broker
    $client.Disconnect()
    [IO.File]::WriteAllText($ConfigPath, ($config | ConvertTo-Json))
    Write-Host 'Connection works, settings saved.' -ForegroundColor Green
    return
}

if ($RemoveEntities) {
    $client = Connect-Broker
    foreach ($topic in $topics.Discovery, $topics.State, $topics.Availability) { $client.Publish($topic, '', $true) }
    $client.Disconnect()
    Write-Host 'Device removed from Home Assistant.'
    return
}

. "$PSScriptRoot\src\Reader.ps1"
$ammoFile = Join-Path (Split-Path ([IO.Path]::GetFullPath($ConfigPath))) 'ammo.json'
Initialize-Reader $config.language $ammoFile

function Get-GameShot {
    # Several processes can exist while the game starts
    $game = Get-Process DarkOrbit -ErrorAction SilentlyContinue | Sort-Object { $_.MainWindowHandle -eq 0 } | Select-Object -First 1
    if (-not $game) { return 'closed' }
    if ($game.MainWindowHandle -eq 0) { return 'loading' }
    if ([DoScreen]::IsIconic($game.MainWindowHandle)) { return 'minimized' }
    $shot = [DoScreen]::Capture($game.MainWindowHandle)
    if ($shot) { $shot } else { 'loading' }
}

if ($Once) {
    $shot = if ($Image) { [Drawing.Bitmap]::FromFile((Resolve-Path $Image).Path) } else { Get-GameShot }
    if ($shot -is [string]) { "The game is $shot."; return }
    $folder = if ($SaveCrops) { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SaveCrops) }
    try { Read-Picture $shot -CropFolder $folder | Select-Object * -ExcludeProperty Fingerprint } finally { $shot.Dispose() }
    return
}

if ($NameAmmo) {
    $shot = if ($Image) { [Drawing.Bitmap]::FromFile((Resolve-Path $Image).Path) } else { Get-GameShot }
    if ($shot -is [string]) { "The game is $shot."; return }
    try { $slots = @(Read-Hotbar $shot) } finally { $shot.Dispose() }
    if (-not $slots) { 'No hotbar with counts found. If the game has faded it, try again in a moment.'; return }
    $names = [ordered]@{}
    foreach ($icon in Read-AmmoFile $ammoFile) { $names[$icon.Name] = $icon.Value }
    foreach ($slot in $slots) {
        if ($slot.Item) { "Slot $($slot.Slot): $($slot.Item)"; continue }
        $answer = "$(Read-Host "Slot $($slot.Slot) with count $($slot.Count) (bar - place), name (empty = skip)")".Trim()
        if ($answer) { $names[$answer] = $slot.Rows; [IO.File]::WriteAllText($ammoFile, ($names | ConvertTo-Json)) }
    }
    return
}

# --- Run -------------------------------------------------------------------
if (-not $config.host -and -not $StatusFile) { throw 'No MQTT broker configured. Run .\darkorbit-ha.ps1 -Setup first.' }
$statusFiles = @($StatusFile -split '\|' | Where-Object { $_ } | ForEach-Object { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($_) })
$mutex = New-Object Threading.Mutex $false, "DarkOrbitHomeAssistant_$($config.deviceId)"
$free = try { $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $true }
if (-not $free) { Write-Host 'Already running.'; return }

[void](New-Item -ItemType Directory -Force $DataPath)
$logPath = Join-Path $DataPath 'reader.log'; $savePath = Join-Path $DataPath 'last-values.json'
$lastNote = ''
function Write-Note([string]$Text) {
    if ($Text -eq $script:lastNote) { return }          # do not repeat the same problem endlessly
    $script:lastNote = $Text
    Write-Host $Text
    [void]$notes.Add("$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Text")
    Save-Notes
}
# The drive may be gone for a while (USB, network): nothing here may end the program, the lines are written later
$notes = New-Object Collections.Generic.List[string]
function Save-Notes {
    if (-not $notes.Count) { return }
    try { [IO.File]::AppendAllLines($logPath, $notes, (New-Object Text.UTF8Encoding $true)); $notes.Clear() } catch { if ($notes.Count -gt 300) { $notes.RemoveAt(0) } }
}
try {
    $lines = @(if (Test-Path $logPath) { [IO.File]::ReadAllLines($logPath) })
    if ($lines.Count -gt 600) { [IO.File]::WriteAllLines($logPath, [string[]]($lines | Select-Object -Last 300), (New-Object Text.UTF8Encoding $true)) }
} catch { }

# Account and death counter survive a restart
$state = New-State; $published = @()
$kept = 'experience', 'level', 'honor', 'credits', 'uridium', 'booty_keys', 'deaths', 'last_destroyed', 'last_destroyed_by', 'last_station_destroyed', 'last_gate_completed', 'last_bot_check'
if (Test-Path $savePath) {
    try {
        $saved = [IO.File]::ReadAllText($savePath) | ConvertFrom-Json
        foreach ($name in $kept) { if ($null -ne $saved.$name) { $state.Values[$name] = $saved.$name } }
        foreach ($item in $saved.ammo_names.PSObject.Properties) { $state.AmmoNames[$item.Name] = $item.Value; $state.Values.ammo[$item.Name] = $saved.ammo.($item.Name) }
        $published = @($saved.published)
        if ($saved.gate_run) { $state.Gate = @{ Name = $saved.gate_run.Name; Wave = $saved.gate_run.Wave; Status = $saved.gate_run.Status; Map = $saved.gate_run.Map; Left = $true; Past = @() } }
    } catch { Write-Note "last-values.json is not readable: $_" }
}
function Save-Values {
    $save = [ordered]@{}; foreach ($name in $kept) { $save[$name] = $state.Values[$name] }
    $save.ammo = $state.Values.ammo; $save.ammo_names = $state.AmmoNames; $save.published = $published
    if ($state.Gate) { $save.gate_run = [ordered]@{ Name = $state.Gate.Name; Wave = $state.Gate.Wave; Status = $state.Gate.Status; Map = $state.Gate.Map } }
    $json = $save | ConvertTo-Json -Depth 5
    if ($json -ne $script:savedJson) { try { [IO.File]::WriteAllText($savePath, $json); $script:savedJson = $json } catch { Write-Note "Saving failed: $_" } }
}

# Replaced in one step, so that readers never see half a file
function Write-StatusFile([datetime]$Now) {
    $status = [ordered]@{ updated = $Now.ToString('yyyy-MM-ddTHH:mm:sszzz') }
    foreach ($name in $state.Values.Keys) { $status[$name] = $state.Values[$name] }
    $json = $status | ConvertTo-Json -Depth 5
    foreach ($file in $statusFiles) { try {
        [IO.File]::WriteAllText("$file.tmp", $json)
        if (Test-Path $file) { [IO.File]::Replace("$file.tmp", $file, [NullString]::Value) } else { [IO.File]::Move("$file.tmp", $file) }
    } catch { if ($_.Exception.GetBaseException() -isnot [IO.IOException] -and $_.Exception.GetBaseException() -isnot [UnauthorizedAccessException]) { throw } } }     # being read right now or drive gone
}

$client = $null; $sent = ''; $announced = $null; $savedJson = ''; $nextTry = [datetime]::MinValue; $nextSave = (Get-Date).AddMinutes(1); $cycle = 0
$start = Get-Date
Write-Note 'Started'
try {
    while (-not $StopAfterSeconds -or ((Get-Date) - $start).TotalSeconds -lt $StopAfterSeconds) {
        $tick = [Diagnostics.Stopwatch]::StartNew()
        $now = Get-Date
        $shot = $null
        try {
            $shot = Get-GameShot
            if ($shot -is [string]) {
                if ($shot -eq 'closed' -and $state.Values.game_status -ne 'closed') { Save-Values }
                Set-NoPicture $state $shot
            } else {
                # Account, log and hotbar change less often, every third picture is enough. In a gate the log moves too fast for that
                $inGate = $state.Values.gate_status -in 'active', 'cleared', 'completed'
                Update-State $state (Read-Picture $shot $now ($cycle % 3 -eq 0) ($inGate -or $cycle % 3 -eq 1) ($cycle % 3 -eq 2) $(if ($cycle % 3 -eq 2) { 1 + [Math]::Floor($cycle / 3) % 2 } else { 0 })) $now
                $cycle++
            }
        } catch { Write-Note "Reading failed: $_" }
        finally { if ($shot -is [Drawing.Bitmap]) { $shot.Dispose() } }
        if ($now -ge $nextSave) { $nextSave = $now.AddMinutes(1); Save-Values; Save-Notes }

        if ($StatusFile) { try { Write-StatusFile $now } catch { Write-Note "Status file: $_" } }

        try {
            # -Setup may follow later
            if (-not $config.host -and (Test-Path $ConfigPath)) { $config = Read-Config; $topics = Get-Topics $config }
            if (-not $client -and $config.host -and $now -ge $nextTry) {
                $client = Connect-Broker
                $sent = ''; $announced = $null
                Write-Note "Connected to $($config.host)"
            }
            if ($client) {
                # again when items appear in the hotbar, get a name or disappear
                $items = @($state.AmmoNames.Keys)
                if ($null -eq $announced -or "$items" -ne $announced) {
                    $client.Publish($topics.Discovery, (Get-Discovery $config $state.AmmoNames @($published | Where-Object { $_ -notin $items })), $true)
                    $announced = "$items"; $published = $items; Save-Values
                }
                $json = $state.Values | ConvertTo-Json -Compress -Depth 5
                if ($json -ne $sent) {
                    $client.Publish($topics.State, $json, $true)
                    if (-not $sent) { $client.Publish($topics.Availability, 'online', $true) }
                    $sent = $json
                }
                $client.KeepAlive()
            }
        } catch {
            $problem = $_.Exception.GetBaseException()
            if ($client) { $client.Dispose(); $client = $null }
            # a wrong password does not get better by trying often
            $nextTry = (Get-Date).AddSeconds($(if ($problem -is [UnauthorizedAccessException]) { 300 } else { 15 }))
            Write-Note "MQTT: $($problem.Message)"
        }
        $pause = if ($state.Values.game_status -in 'closed', 'minimized') { 5000 } else { 1000 * $config.intervalSeconds }
        Start-Sleep -Milliseconds ([Math]::Max(100, $pause - $tick.ElapsedMilliseconds))
    }
} finally {
    Save-Values; Save-Notes
    if ($client) { try { $client.Publish($topics.Availability, 'offline', $true); $client.Disconnect() } catch { $client.Dispose() } }
    $mutex.ReleaseMutex()
}
