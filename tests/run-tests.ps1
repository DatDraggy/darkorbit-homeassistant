# .\tests\run-tests.ps1                  all tests
# .\tests\run-tests.ps1 -Only state      one part: state, reader, mqtt (needs Python for the test broker)
param([ValidateSet('state', 'reader', 'mqtt')][string[]]$Only = @('state', 'reader', 'mqtt'))
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$failed = 0; $passed = 0
function Assert-Equal([string]$What, $Expected, $Actual) {
    if ("$Expected" -ceq "$Actual") { $script:passed++ } else { $script:failed++; Write-Host "FAIL $What`: expected '$Expected', got '$Actual'" -ForegroundColor Red }
}

if ('state' -in $Only) {
    . "$root\src\State.ps1"
    . "$root\src\Entities.ps1"
    $script:print = 0
    function New-Picture([hashtable]$With) {
        $script:print++
        $p = @{ Hud = $true; Destroyed = $false; DestroyedBy = $null; Disconnected = $false; Map = '2-8'; X = 10; Y = 20; Hp = 100; Shield = 0; Nanohull = 13; Cargo = 0; Speed = 513; Config = 1
            Experience = $null; Level = $null; Honor = $null; Credits = $null; Uridium = $null; Booty_Keys = $null; Fingerprint = $print
            Station = 'none'; Omega = 'active'; Log = $true; StationMessages = $null; GateMessage = $null; Hotbar = $null; BotCheck = $null; BotCheckInLog = $false }
        foreach ($k in $With.Keys) { $p[$k] = $With[$k] }
        [pscustomobject]$p
    }
    $script:clock = [datetime]'2026-01-01 12:00:00'
    function Step([hashtable]$With = @{}, [int]$Times = 1, [int]$Seconds = 2) { for ($i = 0; $i -lt $Times; $i++) { $script:clock = $clock.AddSeconds($Seconds); Update-State $s (New-Picture $With) $clock } }
    $nothing = @{ Hud = $false; Map = $null; Hp = $null; Shield = $null; Nanohull = $null; Cargo = $null; Speed = $null; Config = $null }

    $s = New-State; $v = $s.Values
    Assert-Equal 'start' 'closed' $v.game_status
    Step $nothing
    Assert-Equal 'login' 'loading' $v.game_status
    Step
    Assert-Equal 'playing' 'playing active 100 0 13 513 1' "$($v.game_status) $($v.ship_status) $($v.hp) $($v.shield) $($v.nanohull) $($v.speed) $($v.config)"
    Assert-Equal 'map after one reading' '' $v.map
    Step
    Assert-Equal 'map after two readings' '2-8 10/20' "$($v.map) $($v.position)"
    Step @{ Map = 'z-U' }
    Assert-Equal 'single misreading of the map' '2-8' $v.map
    Step @{ Map = '2-7' } 2
    Assert-Equal 'map change' '2-7' $v.map

    Step @{ Uridium = 200000 }
    Assert-Equal 'uridium after one reading' '' $v.uridium
    Step @{ Uridium = 200000 }; Step @{ Uridium = 200032 }
    Assert-Equal 'small change counts at once' 200032 $v.uridium
    Step @{ Uridium = 900032 }; Step @{ Uridium = 200064 }
    Assert-Equal 'single misreading' 200064 $v.uridium
    Step @{ Uridium = 20000 } 2
    Assert-Equal 'large purchase' 20000 $v.uridium

    $dead = $nothing.Clone(); $dead.Destroyed = $true; $dead.DestroyedBy = 'Mine'
    Step $dead
    Assert-Equal 'one picture is not a death' 'active 0' "$($v.ship_status) $($v.deaths)"
    Step $dead 5
    Assert-Equal 'death' 'playing destroyed 0 1 Mine' "$($v.game_status) $($v.ship_status) $($v.hp) $($v.deaths) $($v.last_destroyed_by)"
    Step; Step $dead 2
    Assert-Equal 'dialog missed once is no second death' 1 $v.deaths
    Step @{} 3
    Assert-Equal 'repaired' 'active 100' "$($v.ship_status) $($v.hp)"

    Step $nothing 5
    Assert-Equal 'map change without windows' 'playing' $v.game_status
    Step $nothing 10
    Assert-Equal 'windows gone for long' 'loading' $v.game_status
    Step @{ Hp = 50 } 2
    Step @{ Hp = $null } 5
    Assert-Equal 'ship window covered briefly' 50 $v.hp
    Step @{ Hp = $null } 15
    Assert-Equal 'ship window covered for long' '' $v.hp
    Step @{ Fingerprint = 7 } 40
    Assert-Equal 'picture does not change' 'frozen' $v.game_status
    Step
    Assert-Equal 'moves again' 'playing' $v.game_status

    $lost = $nothing.Clone(); $lost.Disconnected = $true
    Step $lost 2
    Assert-Equal 'disconnected' 'disconnected  ' "$($v.game_status) $($v.ship_status) $($v.hp)"
    Step $nothing 3
    Assert-Equal 'still disconnected while reconnecting' 'disconnected' $v.game_status
    Step
    Assert-Equal 'connected again' 'playing' $v.game_status
    $s2 = $s; $s = New-State; Step $dead 3
    Assert-Equal 'already destroyed at the start' 'destroyed 0' "$($s.Values.ship_status) $($s.Values.deaths)"
    Step @{} 3; Step $dead 2
    Assert-Equal 'next death counts' 1 $s.Values.deaths
    $s = $s2
    Set-NoPicture $s 'closed'
    Assert-Equal 'closed keeps the account' 'closed 20000 1 ' "$($v.game_status) $($v.uridium) $($v.deaths) $($v.hp)"

    # clan station on the current map
    $s = New-State; $v = $s.Values
    Step @{ Station = 'enemy' } 3
    Assert-Equal 'enemy station' 'enemy' $v.clan_station
    Step @{} 4; Step @{ Station = 'enemy' }; Step @{ Station = 'free' }
    Assert-Equal 'station hidden briefly, one other reading' 'enemy' $v.clan_station
    Step @{ Station = 'free' }
    Assert-Equal 'station destroyed' 'free' $v.clan_station
    Step @{ Map = '2-1' } 2
    Assert-Equal 'map change' '2-1 ' "$($v.map) $($v.clan_station)"
    Step @{ Map = '2-1' } 6
    Assert-Equal 'map without a station' 'none' $v.clan_station
    Step @{ Map = '2-1'; Station = $null } 16
    Assert-Equal 'minimap covered for long' '' $v.clan_station

    Step @{ Omega = 'inactive' }
    Assert-Equal 'omega after one other reading' 'active' $v.omega
    Step @{ Omega = 'inactive' } 2
    Assert-Equal 'omega stopped' 'inactive' $v.omega

    # hotbar
    function New-Slot($Slot, $Item, $Count) { [pscustomobject]@{ Slot = $Slot; Item = $Item; Count = [long]$Count; Active = $false } }
    $s = New-State; $v = $s.Values
    Step @{ Hotbar = @((New-Slot '1-1' 'MCB-25' 5000), (New-Slot '1-2' $null 700)) }
    Assert-Equal 'items' 'mcb_25=5000 slot_1_2=700 / MCB-25 Hotbar 1-2' "$(@($v.ammo.Keys | ForEach-Object { "$_=$($v.ammo.$_)" }) -join ' ') / $(@($s.AmmoNames.Values) -join ' ')"
    Step @{ Hotbar = @((New-Slot '1-1' 'MCB-25' 4990), (New-Slot '1-2' $null 70)) }
    Assert-Equal 'shot counts at once, cut off number does not' '4990 700' "$($v.ammo.mcb_25) $($v.ammo.slot_1_2)"
    Step @{ Hotbar = @((New-Slot '1-1' 'MCB-25' 9000), (New-Slot '1-2' 'EMP-01' 699)) } 2
    Assert-Equal 'bought, named' 'mcb_25=9000 emp_01=699' (@($v.ammo.Keys | ForEach-Object { "$_=$($v.ammo.$_)" }) -join ' ')
    Step @{ Hotbar = @() } 400
    Assert-Equal 'faded hotbar keeps the counts' '9000' $v.ammo.mcb_25
    Step @{ Hotbar = @(, (New-Slot '2-1' $null 5)) }; Step @{ Hotbar = @(, (New-Slot '1-1' 'MCB-25' 9000)) } 310
    Assert-Equal 'place without an item disappears' 'mcb_25 emp_01' "$($v.ammo.Keys)"

    # messages about destroyed stations
    function New-Message($Station, $Map) { [pscustomobject]@{ Station = $Station; Map = $Map; Owner = 'Clan A'; Attacker = 'Clan B' } }
    $first = New-Message 'Detea Ay' '3-BL'; $again = New-Message 'DeteaAy' '3-BL'; $second = New-Message 'Indus' '2-6'
    $s = New-State; $v = $s.Values
    Step @{ StationMessages = @($first) } 3
    Assert-Equal 'already in the log at the start' '' $v.last_station_destroyed
    Step @{ StationMessages = @($again, $second) }
    Assert-Equal 'new message' 'Indus 2-6 Clan A Clan B' "$(@($v.last_station_destroyed.Values)[0..3])"
    $time = $v.last_station_destroyed.time
    Step @{ StationMessages = @($second) } 400
    Step @{ StationMessages = @() } 200
    Assert-Equal 'same message stays visible' $time $v.last_station_destroyed.time
    Step @{ StationMessages = @($again) }
    Assert-Equal 'same station later' 'DeteaAy' $v.last_station_destroyed.station
    Step @{ StationMessages = @() } 400; Step @{ Log = $false; StationMessages = @() } 40; Step @{ StationMessages = @($second) } 2
    Assert-Equal 'log opened again' 'DeteaAy' $v.last_station_destroyed.station
    Step @{ Log = $false; StationMessages = @() } 400; Step @{ Log = $false; StationMessages = @($second) }
    Assert-Equal 'message at the top without the log' 'Indus' $v.last_station_destroyed.station

    # bot check
    $s = New-State; $v = $s.Values
    function Gate($Name, $Wave, $After, [int]$Times = 1, $Map = 'GG a') { $m = if ($Name -or $After) { [pscustomobject]@{ Gate = $Name; Wave = $Wave; After = $After } }; Step @{ Map = $Map; GateMessage = $m } $Times }
    function Get-Gate { "$($v.gate_status) $($v.gate) $($v.gate_wave)".Trim() }
    Gate 'Alpha' 40 'completed' 3 '2-1'
    Assert-Equal 'old messages outside of a gate' 'none' (Get-Gate)
    Gate $null $null $null 2
    Assert-Equal 'in a gate, wave unknown' 'active' (Get-Gate)
    Gate 'Alpha' 1; Assert-Equal 'first wave' 'active Alpha 1' (Get-Gate)
    Gate 'Alpha' 2; Gate 'Alpha' 1 $null 3
    Assert-Equal 'older line does not turn back' 'active Alpha 2' (Get-Gate)
    Gate 'Alpha' 38; Assert-Equal 'single misread wave' 'active Alpha 2' (Get-Gate)
    Gate 'Alpha' 3 'cleared'; Assert-Equal 'stage cleared' 'cleared Alpha 3' (Get-Gate)
    Gate 'Alpha' 4; Gate $null $null 'cleared'
    Assert-Equal 'old cleared line without its wave' 'active Alpha 4' (Get-Gate)
    Gate 'Alpha' 8 $null 2; Gate 'Alpha' 5 $null 2
    Assert-Equal 'corrects a wrong wave' 'active Alpha 5' (Get-Gate)
    Gate 'Alpha' 5 $null 2 '2-1'; Assert-Equal 'left the gate' 'none' (Get-Gate)
    Gate $null $null $null 2; Assert-Equal 'back after a death' 'active Alpha 5' (Get-Gate)
    Gate 'Alpha' 4; Assert-Equal 'stage starts again after a death' 'active Alpha 4' (Get-Gate)
    Gate 'Alpha' 5; Gate $null $null $null 2 '2-1'
    Gate $null $null $null 2 'GG B'; Assert-Equal 'another gate' 'active' (Get-Gate)
    Gate 'Alpha' 6; Gate 'Alpha' 6 'completed' 2
    Assert-Equal 'completed' 'completed Alpha 6 Alpha 6' "$(Get-Gate) $($v.last_gate_completed.gate) $($v.last_gate_completed.waves)"
    $time = $v.last_gate_completed.time
    Gate 'Alpha' 6 'completed' 2 '2-1'; Gate 'Alpha' 6 'completed' 3
    Assert-Equal 'next run, old lines still in the log' "active $time" "$(Get-Gate) $($v.last_gate_completed.time)"
    Gate 'Alpha' 1 $null 2; Assert-Equal 'next run starts' 'active Alpha 1' (Get-Gate)
    Gate 'Alpha' 2; Gate 'Alpha' 2 $null 2 '2-1'; Gate 'Alpha' 2 'completed' 2
    Assert-Equal 'completed after a death in the last wave' 'completed Alpha 2 2' "$(Get-Gate) $($v.last_gate_completed.waves)"
    Step $nothing 15; Assert-Equal 'loading' '' (Get-Gate)
    $s = New-State; $v = $s.Values; Gate $null $null $null 2; Gate 'Alpha' 1; Gate 'Alpha' 1 'completed'; Gate $null $null $null 2 '2-1'
    Gate 'Alpha' $null 'completed' 2 'GG b'; Assert-Equal 'next gate, end of the last one still in the log' 'active Alpha' "$(Get-Gate) $($v.last_gate_completed.gate)"
    Gate 'Beta' $null 'completed' 2 'GG b'; Assert-Equal 'end of a gate without its waves' 'completed Beta Beta' "$(Get-Gate) $($v.last_gate_completed.gate)"
    $s = New-State; $v = $s.Values; Gate 'Beta' 3 $null 2 '2-1'; Gate $null $null $null 20 $null
    Assert-Equal 'map not readable, no messages' '' (Get-Gate)
    Gate 'Beta' 1 $null 2 $null; Gate 'Beta' 2 $null 20 $null
    Assert-Equal 'map not readable, waves from the messages' 'active Beta 2' (Get-Gate)
    Gate 'Beta' 2 'cleared' 1 'GG x'; Gate 'Beta' 2 'cleared' 3 'GG z'
    Assert-Equal 'name of the map unsteady' 'cleared Beta 2' (Get-Gate)
    Gate 'Beta' 2 $null 2 '2-1'; Assert-Equal 'left again' 'none' (Get-Gate)
    Step @{ Map = 'GG b'; X = $null; Y = $null } 2; Assert-Equal 'map without coordinates' 'GG b ' "$($v.map) $($v.position)"
    $s = New-State; $v = $s.Values; Gate $null $null $null 2; Gate 'Alpha' 40 'completed'
    Assert-Equal 'completed before the program started' 'completed Alpha 40 ' "$(Get-Gate) $($v.last_gate_completed.time)"

    $s = New-State; $v = $s.Values
    Step
    Assert-Equal 'bot check not looked for yet' '' $v.bot_check
    Step @{ BotCheck = $false }
    Assert-Equal 'no bot check' 'none ' "$($v.bot_check) $($v.last_bot_check)"
    Step @{ BotCheck = $true }
    $time = $v.last_bot_check
    Assert-Equal 'bot check' 'active True' "$($v.bot_check) $([bool]$time)"
    Step @{ BotCheck = $false } 10; Step @{ BotCheck = $true }
    Assert-Equal 'text not readable for a moment' "active $time" "$($v.bot_check) $($v.last_bot_check)"
    Step (@{ BotCheck = $true } + $nothing) 20
    Assert-Equal 'windows hidden by the bot check' 'playing active' "$($v.game_status) $($v.bot_check)"
    Step @{ BotCheck = $false } 25
    Assert-Equal 'bot check over' "none $time" "$($v.bot_check) $($v.last_bot_check)"
    Step @{ BotCheckInLog = $true; StationMessages = @(); BotCheck = $false } 40
    Assert-Equal 'only in the log' 'none True' "$($v.bot_check) $($v.last_bot_check -eq $time)"
    $s = New-State; $v = $s.Values
    Step @{ StationMessages = @(); BotCheck = $false }; Step @{ BotCheckInLog = $true; StationMessages = @(); BotCheck = $false }
    Assert-Equal 'new line in the log' 'active' $v.bot_check
    Step @{ BotCheckInLog = $true; StationMessages = @(); BotCheck = $false } 30
    Assert-Equal 'line stays in the log' 'none' $v.bot_check

    $config = @{ deviceId = 'x1'; deviceName = 'X'; discoveryPrefix = 'homeassistant' }
    $d = Get-Discovery $config | ConvertFrom-Json
    $names = @($d.components.PSObject.Properties.Name)
    Assert-Equal 'every value has an entity' (@($v.Keys | Where-Object { $_ -notin 'ammo', 'hotbar' } | Sort-Object) -join ' ') (@($names | Sort-Object) -join ' ')
    $c = (Get-Discovery $config ([ordered]@{ mcb_25 = 'MCB-25' }) @('slot_1_2', 'mcb_25') | ConvertFrom-Json).components
    Assert-Equal 'ammo entity, removed entity' 'x1_ammo_mcb_25 MCB-25 {"platform":"sensor"}' "$($c.ammo_mcb_25.unique_id) $($c.ammo_mcb_25.name) $($c.ammo_slot_1_2 | ConvertTo-Json -Compress)"
    foreach ($name in $names) {
        $c = $d.components.$name
        Assert-Equal "$name platform and id" "sensor x1_$name" "$($c.platform) $($c.unique_id)"
        if ($c.device_class -eq 'enum') { Assert-Equal "$name enum" 'True ' "$($c.options.Count -gt 0) $($c.state_class)$($c.unit_of_measurement)" }
    }
}

if ('reader' -in $Only) {
    . "$root\src\Reader.ps1"
    Initialize-Reader 'de'
    # Pastes pictures into an empty game window: file, x, y
    function New-Shot($Parts) {
        $shot = New-Object Drawing.Bitmap 1920, 1057
        $g = [Drawing.Graphics]::FromImage($shot); $g.Clear([Drawing.Color]::FromArgb(8, 8, 20))
        foreach ($part in $Parts) { $p = [Drawing.Image]::FromFile("$PSScriptRoot\pictures\$($part[0])"); $g.DrawImage($p, [Drawing.Rectangle]::new($part[1], $part[2], $p.Width, $p.Height)); $p.Dispose() }
        $g.Dispose(); $shot
    }
    function Read-Shot($Parts) { $shot = New-Shot $Parts; $script:iconPlaces = @{}; try { Read-Picture $shot } finally { $shot.Dispose() } }

    foreach ($at in @(300, 100), @(1203, 611)) {
        $r = Read-Shot @(, @('ship-full.png', $at[0], $at[1]))
        Assert-Equal "ship at $at" '100 0 0 513 1' "$($r.Hp) $($r.Shield) $($r.Cargo) $($r.Speed) $($r.Config)"
    }
    $r = Read-Shot @(, @('ship-damaged.png', 300, 100))
    Assert-Equal 'damaged ship' '13 0 0 0' "$($r.Hp) $($r.Shield) $($r.Nanohull) $($r.Cargo)"
    foreach ($at in @(300, 100), @(1203, 611)) {
        $r = Read-Shot @(, @('ship-shield.png', $at[0], $at[1]))
        Assert-Equal "shield and nanohull at $at" '100 100 13 0 513 2' "$($r.Hp) $($r.Shield) $($r.Nanohull) $($r.Cargo) $($r.Speed) $($r.Config)"
    }
    # the rows are told apart by their icons: each one painted over in turn
    foreach ($row in @('shield', 147, '100 100 13'), @('nanohull', 166, '100 100 ')) {
        $shot = New-Shot @(, @('ship-shield.png', 300, 100)); $g = [Drawing.Graphics]::FromImage($shot)
        $brush = New-Object Drawing.SolidBrush ($shot.GetPixel(310, 190)); $g.FillRectangle($brush, 317, $row[1], 20, 19); $brush.Dispose(); $g.Dispose()
        $script:iconPlaces = @{}; $r = Read-Picture $shot; $shot.Dispose()
        Assert-Equal "$($row[0]) icon hidden" $row[2] "$($r.Hp) $($r.Shield) $($r.Nanohull)"
    }
    $r = Read-Shot @(, @('ship-cargo-full.png', 40, 700))
    Assert-Equal 'cargo full' '100 0 100' "$($r.Hp) $($r.Shield) $($r.Cargo)"
    $r = Read-Shot @(@('ship-full.png', 300, 100), @('minimap.png', 900, 300))
    Assert-Equal 'minimap' '2-8 172/48 100' "$($r.Map) $($r.X)/$($r.Y) $($r.Hp)"

    foreach ($kind in 'free', 'enemy', 'friendly') {
        $r = Read-Shot @(, @("minimap-station-$kind.png", 211, 407))
        Assert-Equal "$kind station" $kind $r.Station
    }
    $shot = New-Shot @(, @('minimap-station-free.png', 211, 407)); $g = [Drawing.Graphics]::FromImage($shot); $g.FillRectangle([Drawing.Brushes]::Black, 398, 570, 28, 28); $g.Dispose()
    $r = Read-Picture $shot; $shot.Dispose()
    Assert-Equal 'map without a station' 'none' $r.Station
    $shot = New-Shot @(, @('minimap-station-enemy.png', 211, 407)); $colours = [ordered]@{ White = 'friendly'; Lime = 'friendly'; DeepSkyBlue = 'friendly'; Gold = 'other'; DimGray = 'free' }
    foreach ($name in $colours.Keys) {
        # there are no pictures of these from the game, so the red symbol is repainted. A friendly one is white with light amber dots
        $c = [Drawing.Color]::FromName($name); $painted = New-Object Drawing.Bitmap $shot
        for ($y = 558; $y -lt 586; $y++) { for ($x = 432; $x -lt 460; $x++) { $p = $painted.GetPixel($x, $y); $painted.SetPixel($x, $y, [Drawing.Color]::FromArgb($c.R * $p.R / 255, $c.G * $p.R / 255, $c.B * $p.R / 255)) } }
        $r = Read-Picture $painted
        Assert-Equal "$name station" $colours[$name] $r.Station
        if ($name -eq 'White') {
            $n = 0
            for ($y = 558; $y -lt 586; $y++) { for ($x = 432; $x -lt 460; $x++) { if ($painted.GetPixel($x, $y).R -gt 200 -and $n++ % 4 -eq 0) { $painted.SetPixel($x, $y, [Drawing.Color]::FromArgb(255, 200, 90)) } } }
            $r = Read-Picture $painted
            Assert-Equal 'white station with amber dots' 'friendly' $r.Station
        }
        $painted.Dispose()
    }
    $shot.Dispose()

    $r = Read-Shot @(@('omega.png', 740, 680), @('ship-full.png', 300, 100))
    Assert-Equal 'omega active' 'active' $r.Omega
    $r = Read-Shot @(, @('ship-full.png', 300, 100))
    Assert-Equal 'omega inactive' 'inactive' $r.Omega
    $r = Read-Shot @(, @('minimap-station-free.png', 700, 500))
    Assert-Equal 'omega covered' '' $r.Omega

    # hotbar, in two places
    foreach ($at in @(500, 700), @(1003, 211)) {
        $r = Read-Shot @(@('hotbar.png', $at[0], $at[1]), @('ship-full.png', 300, 100))
        Assert-Equal "hotbar at $at" "1-1=999999LCB-10 1-2=102345MCB-25* 1-3=678901MCB-50 1-4=234567UCB-100 1-5=890123RSB-75 1-6=45678ACM-1 1-8=90HM7 2-1=1234SMB-01 2-2=1234ISH01-CPU 2-3=567EMP-1 2-4=8901WIZ-X 2-5=2345UBR-100 2-6=67890ECO-10* 2-7=123SL-M01 2-9=456Raketen-Pr$([char]0xE4)zision 2-10=78CLO4K-XL-CPU" (@($r.Hotbar | ForEach-Object { "$($_.Slot)=$($_.Count)$($_.Item)$(if ($_.Active) { '*' })" }) -join ' ')
    }
    $shot = New-Shot @(@('hotbar.png', 1003, 211), @('ship-full.png', 300, 100)); $g = [Drawing.Graphics]::FromImage($shot)
    $g.FillRectangle((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(150, 0, 0, 0))), 1003, 211, 43, 25); $g.Dispose()
    $r = Read-Picture $shot; $shot.Dispose()
    Assert-Equal 'recharging item is still recognised' '1-1=999999LCB-10' "$($r.Hotbar[0].Slot)=$($r.Hotbar[0].Count)$($r.Hotbar[0].Item)" 
    # the game fades the whole hotbar after a while: everything stays readable
    $shot = New-Shot @(@('hotbar.png', 1003, 211), @('ship-full.png', 300, 100)); $g = [Drawing.Graphics]::FromImage($shot)
    $veil = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(82, 20, 30, 40)); $g.FillRectangle($veil, 990, 200, 440, 110); $g.Dispose(); $veil.Dispose()
    $slotItems.Clear(); $faded = @(Read-Hotbar $shot); $shot.Dispose()
    Assert-Equal 'faded hotbar' '16 1-1=999999LCB-10 2-10=78CLO4K-XL-CPU' "$($faded.Count) $(@($faded[0], $faded[-1] | ForEach-Object { "$($_.Slot)=$($_.Count)$($_.Item)" }) -join ' ')"
    Assert-Equal 'no hotbar' '' "$((Read-Shot @(, @('ship-full.png', 300, 100))).Hotbar)"

    # messages in the log window and at the top of the picture, painted in a similar font
    $lost = "zerst$([char]0xF6)rt!"; $between = "Au$([char]0xDF)er Reichweite"
    function New-TextShot([string[]]$Lines, [bool]$InLog) {
        $shot = New-Object Drawing.Bitmap 1920, 1057; $g = [Drawing.Graphics]::FromImage($shot); $g.Clear([Drawing.Color]::FromArgb(8, 8, 20)); $g.TextRenderingHint = 'AntiAlias'
        $font = New-Object Drawing.Font 'Arial', $(if ($InLog) { 17 } else { 15 }), ([Drawing.FontStyle]$(if ($InLog) { 'Regular' } else { 'Bold' })), 'Pixel'
        if ($InLog) {
            $pen = New-Object Drawing.Pen ([Drawing.Color]::FromArgb(40, 116, 144))
            $g.DrawRectangle($pen, 700, 503, 417, 400); $g.DrawLine($pen, 700, 526, 1117, 526)
            $rows = ([IO.File]::ReadAllText("$root\src\icons.json") | ConvertFrom-Json).title.log.rows
            for ($y = 0; $y -lt $rows.Count; $y++) { for ($x = 0; $x -lt $rows[0].Length; $x++) { $q = 16 * [Convert]::ToInt32($rows[$y][$x].ToString(), 16); $shot.SetPixel(705 + $x, 506 + $y, [Drawing.Color]::FromArgb($q, $q, $q)) } }
        }
        for ($i = 0; $i -lt $Lines.Count; $i++) { $x = if ($InLog) { 705 } else { 960 - $g.MeasureString($Lines[$i], $font).Width / 2 }; $g.DrawString($Lines[$i], $font, [Drawing.Brushes]::White, $x, $(if ($InLog) { 535 + 24 * $i } else { 2 + 20 * $i })) }
        $g.Dispose(); $shot
    }
    function Get-Gate($Picture) { $m = $Picture.GateMessage; if ($m) { "$($m.Gate) $($m.Wave) $($m.After)".Trim() } }
    $r = Read-Shot @(, @('minimap-gate-beta.png', 900, 300))
    Assert-Equal 'map of a gate' "GG $([char]0x3B2)" $r.Map
    Assert-Equal 'names of gates' "GG $([char]0x3B1)|GG $([char]0x3B3)|GG $([char]0x3B2)|GG K|2-8" "$(Get-MapName 'GG a')|$(Get-MapName 'GG Y')|$(Get-MapName "GG $([char]0xDF)")|$(Get-MapName 'GG K')|$(Get-MapName '2-8')"
    $reward = 'Du hast 4 Uridium erhalten.'
    $shot = New-TextShot @("Map Alpha $([char]0x2014) Welle 8", $reward, "Map Alpha $([char]0x2014) Welle 9", $reward) $true; $r = Read-Picture $shot; $shot.Dispose()
    Assert-Equal 'gate wave in the log' 'Alpha 9' (Get-Gate $r)
    $shot = New-TextShot @("Map Beta $([char]0x2014) Welle 12", $reward, 'Karte neutralisiert. Es ist nicht sicher,') $true; $r = Read-Picture $shot; $shot.Dispose()
    Assert-Equal 'gate stage cleared' 'Beta 12 cleared' (Get-Gate $r)
    $shot = New-TextShot @("Map Alpha $([char]0x2014) Welle 40", $reward, 'Galaxy Gate Alpha geschafft.') $true; $r = Read-Picture $shot; $shot.Dispose()
    Assert-Equal 'gate completed' 'Alpha 40 completed' (Get-Gate $r)
    $shot = New-TextShot @("Map Alpha $([char]0x2014) Welle 9", $reward, "Map Alpha $([char]0x2014) Welle 8") $false
    $g = [Drawing.Graphics]::FromImage($shot); $p = [Drawing.Image]::FromFile("$PSScriptRoot\pictures\ship-full.png"); $g.DrawImage($p, [Drawing.Rectangle]::new(300, 300, $p.Width, $p.Height)); $p.Dispose(); $g.Dispose()
    $r = Read-Picture $shot; $shot.Dispose()
    Assert-Equal 'gate wave at the top, newest first' 'Alpha 9' (Get-Gate $r)
    Assert-Equal 'misread gate message' 'Beta 7 cleared' (Get-Gate @{ GateMessage = Get-GateMessage "Map Bcta Wcllc 7`nKartc ncutralisicrt. Es ist" $false })
    Assert-Equal 'no gate message' '' "$(Get-Gate @{ GateMessage = Get-GateMessage $reward $false })"
    function Get-Text($Picture) { @($Picture.StationMessages | ForEach-Object { "$($_.Station -replace ' ')|$($_.Map)|$($_.Owner)|$($_.Attacker)" }) -join ' + ' }
    $shot = New-TextShot @($between, 'Alpha Wolves hat die Kampfstation Gemini von', "Red Comets auf der Karte 2-4 EIC $lost", 'Du hast 128 Uridium erhalten.', "Alpha Wolves hat die Kampfstation Indus von", "Night Owls auf der Karte 3-BL $lost") $true
    $r = Read-Picture $shot; $shot.Dispose()
    Assert-Equal 'messages in the log' 'True Gemini|2-4|Red Comets|Alpha Wolves + Indus|3-BL|Night Owls|Alpha Wolves' "$($r.Log) $(Get-Text $r)"
    $shot = New-TextShot @('Du hast 128 Uridium erhalten.', "Alpha Wolves hat die Kampfstation Gemini von Red Comets auf der Karte 2-4 EIC $lost") $false
    $g = [Drawing.Graphics]::FromImage($shot); $p = [Drawing.Image]::FromFile("$PSScriptRoot\pictures\ship-full.png"); $g.DrawImage($p, [Drawing.Rectangle]::new(300, 300, $p.Width, $p.Height)); $p.Dispose(); $g.Dispose()
    $r = Read-Picture $shot; $shot.Dispose()
    Assert-Equal 'message at the top' 'False Gemini|2-4|Red Comets|Alpha Wolves' "$($r.Log) $(Get-Text $r)"

    # unusual clan names are recognised as separate lines
    $a = [char]0xC4
    foreach ($name in "1453*  n $a n. Nova.n${a}n  ***  1453", "1453   ~n~$a~n.~Nova.n${a}n~      ***      1453") {
        $shot = New-TextShot @('Du hast 32 Uridium erhalten.', "$name hat", 'die Kampfstation Draco von Red Comets auf', "der Karte 1-6 MMO $lost", 'Der Kampf geht weiter.') $true
        $r = Read-Picture $shot; $shot.Dispose()
        Assert-Equal "unusual clan name $name" '1 Draco 1-6 Red Comets True' "$(@($r.StationMessages).Count) $($r.StationMessages[0].Station) $($r.StationMessages[0].Map) $($r.StationMessages[0].Owner) $($r.StationMessages[0].Attacker -match '^1453.*1453$')"
    }
    $m = [regex]::Match("Du hast 32 Uridium erhalten.`nhat die Kampfstation Draco von Red Comets auf der Karte 1-6 MMO $lost", $texts.stationDestroyed)
    $shot = New-TextShot @("Alpha Wolves hat die Kampfstation Gemini von", "Red Comets auf der Karte 2- 4 EIC $lost") $true; $r = Read-Picture $shot; $shot.Dispose()
    Assert-Equal 'space in the map' 'Gemini|2-4|Red Comets|Alpha Wolves' (Get-Text $r)
    Assert-Equal 'attacker not readable' 'Draco False' "$($m.Groups['station'].Value) $($m.Groups['attacker'].Success)"

    # in the font of the messages at the top, "e" is often read as "c"
    $line = "Alpha Wolves hat die Kampfstation Gemini von Red Comets auf der Karte 2-4 EIC $lost"
    foreach ($text in $line, ($line -creplace 'e', 'c'), ($line -creplace 'Karte ', "Kartc`n")) {
        $m = [regex]::Match($text, $texts.stationDestroyed)
        Assert-Equal "station message '$text'" 'True 2-4' "$($m.Success) $($m.Groups['map'].Value)"
    }
    $a = [char]0xE4; $o = [char]0xF6
    foreach ($text in "Du verh${a}ltst Dich verd${a}chtig, Pilot! Beweise, dass Du nicht b${o}se bist, indem Du 3 rote Box(en) sammelst und 5 Sekunden wartest, bis wir Dir Freigabe erteilen.",
        "Du verh${a}ltst Dich verd${a}chtig, Pilot! Beweise, dass Du nicht b${o}se bist, indem Du alle schwarzen Boxen sammelst, damit wir Dich in Ruhe weitermachen lassen!") {
        foreach ($read in $text, ($text -creplace 'e', 'c')) { Assert-Equal "bot check '$read'" 6 ([Math]::Min(6, @($texts.botCheck | Where-Object { $read -match $_ }).Count)) }
    }
    foreach ($text in 'Du hast 128 Uridium erhalten.', $between, 'Der Kampf geht weiter.', 'Einsammeln abgebrochen. Laderaum voll!') { Assert-Equal "no bot check '$text'" $false (Test-BotCheck $text) }
    # every message at the top is visible for more than 3 seconds, so it has to be looked for in every picture while the log is closed
    $shot = New-TextShot @($line) $false; $g = [Drawing.Graphics]::FromImage($shot); $p = [Drawing.Image]::FromFile("$PSScriptRoot\pictures\ship-full.png"); $g.DrawImage($p, [Drawing.Rectangle]::new(300, 300, $p.Width, $p.Height)); $p.Dispose(); $g.Dispose()
    $r = Read-Picture $shot (Get-Date) $false $false $false 0; $shot.Dispose()
    Assert-Equal 'message at the top in every picture' 1 @($r.StationMessages).Count

    # the bot check, wherever it is and even if it hides all windows. Wording from the game, place and colour are not known
    $a = [char]0xE4; $o = [char]0xF6
    $check = "Du verh${a}ltst Dich verd${a}chtig, Pilot!", "Beweise, dass Du nicht b${o}se bist, indem Du 3 rote Box(en) sammelst", 'und 5 Sekunden wartest, bis wir Dir Freigabe erteilen.'
    $font = New-Object Drawing.Font 'Arial', 13, ([Drawing.FontStyle]::Regular), ([Drawing.GraphicsUnit]::Pixel)
    foreach ($case in @('White', 760, 90, 1), @('Red', 760, 420, 1), @('Yellow', 1300, 700, 2), @('White', 40, 900, 2)) {
        $shot = New-Shot @(, @('ship-full.png', 300, 100)); $g = [Drawing.Graphics]::FromImage($shot); $g.TextRenderingHint = 'AntiAlias'
        $brush = New-Object Drawing.SolidBrush ([Drawing.Color]::FromName($case[0]))
        for ($i = 0; $i -lt 3; $i++) { $g.DrawString($check[$i], $font, $brush, $case[1], $case[2] + 18 * $i) }
        $g.Dispose()
        Assert-Equal "bot check $case" 'True' (Read-BotCheck $shot $null $case[3]); $shot.Dispose()
    }
    $shot = New-TextShot $check $false; $r = Read-Picture $shot; $shot.Dispose()
    Assert-Equal 'bot check without any window' 'False True' "$($r.Hud) $($r.BotCheck)"
    $shot = New-TextShot (@('Du hast 128 Uridium erhalten.') + $check) $true; $r = Read-Picture $shot; $shot.Dispose()
    Assert-Equal 'bot check only in the log' 'True False True' "$($r.Log) $($r.BotCheck) $($r.BotCheckInLog)"
    $r = Read-Shot @(@('hotbar.png', 500, 700), @('minimap.png', 900, 300), @('ship-full.png', 300, 100))
    Assert-Equal 'no bot check' 'False False' "$($r.BotCheck) $($r.BotCheckInLog)"

    # the account is replaced by 513 everywhere
    $r = Read-Shot @(@('user.png', 1500, 640), @('ship-full.png', 300, 100))
    Assert-Equal 'account' '513 513 513 513 513 513 100' "$($r.Experience) $($r.Level) $($r.Honor) $($r.Credits) $($r.Uridium) $($r.Booty_Keys) $($r.Hp)"

    # windows change places between two pictures, one covers the right part of another
    $r = Read-Shot @(@('user.png', 700, 20), @('minimap.png', 20, 500), @('ship-full.png', 1600, 900))
    Assert-Equal 'windows moved' '513 2-8 100 513' "$($r.Uridium) $($r.Map) $($r.Hp) $($r.Speed)"
    $r = Read-Shot @(@('ship-full.png', 300, 100), @('user.png', 420, 90))
    Assert-Equal 'half covered window' '100 0   513' "$($r.Hp) $($r.Shield) $($r.Cargo) $($r.Speed) $($r.Uridium)"

    # interface at double size
    $shot = New-Shot @(@('ship-damaged.png', 100, 100), @('minimap.png', 400, 60), @('user.png', 60, 300)); $large = New-Object Drawing.Bitmap $shot, 3840, 2114
    $script:iconPlaces = @{}; [DoWindows]::Clear(); Initialize-Reader 'de'
    $r = Read-Picture $large; $large.Dispose(); $shot.Dispose()
    Assert-Equal 'scaled interface' 'True 2-8 513' "$($r.Hp -in 11..15) $($r.Map) $($r.Uridium)"
    Initialize-Reader 'de'

    $r = Read-Shot @(, @('dialog-destroyed.png', 690, 285))
    Assert-Equal 'destroyed' 'True Mine False' "$($r.Destroyed) $($r.DestroyedBy) $($r.Disconnected)"
    $r = Read-Shot @(, @('dialog-disconnected.png', 808, 432))
    Assert-Equal 'disconnected' 'False True' "$($r.Destroyed) $($r.Disconnected)"
    $r = Read-Shot @()
    Assert-Equal 'empty' 'False False False' "$($r.Hud) $($r.Destroyed) $($r.Disconnected)"
}

if ('mqtt' -in $Only) {
    $python = Get-Command python -ErrorAction SilentlyContinue
    if (-not $python) { Write-Host 'mqtt tests skipped, Python not found' -ForegroundColor Yellow }
    else {
        $temp = Join-Path ([IO.Path]::GetTempPath()) "darkorbit-ha-test-$PID"; [void](New-Item -ItemType Directory $temp)
        # Runs the real program against the test broker and returns what the broker saw
        function Invoke-Run([string]$Name, [string]$Password, [int]$Seconds, [string[]]$BrokerOptions = @(), [string[]]$Options = @()) {
            $listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0; $listener.Start(); $port = $listener.LocalEndpoint.Port; $listener.Stop()
            $config = @{ host = '127.0.0.1'; port = $port; user = 'tester'; deviceId = "test_$Name"
                password = ConvertFrom-SecureString (ConvertTo-SecureString $Password -AsPlainText -Force) }
            [IO.File]::WriteAllText("$temp\$Name.json", ($config | ConvertTo-Json))
            $broker = Start-Process $python.Source -ArgumentList (@("`"$PSScriptRoot\broker.py`"", $port, "`"$temp\$Name.log`"", ($Seconds + 6)) + $BrokerOptions) -PassThru -WindowStyle Hidden
            Start-Sleep -Milliseconds 700
            $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\darkorbit-ha.ps1" -ConfigPath "$temp\$Name.json" -DataPath "$temp\$Name" @Options
            $broker.WaitForExit()
            [pscustomobject]@{ Output = $output -join "`n"; Seen = @(Get-Content "$temp\$Name.log" -Encoding UTF8 | ForEach-Object { $_ | ConvertFrom-Json }) }
        }
        $password = "gehe$([char]0xEF)m"
        try {
            $run = Invoke-Run 'normal' $password 8 @() @('-StopAfterSeconds', '8')
            $seen = $run.Seen
            Assert-Equal 'no protocol errors' 0 @($seen | Where-Object event -eq 'protocol-error').Count
            Assert-Equal 'order' 'connect:True config state availability' "connect:$($seen[0].ok) $(@($seen[1..3] | ForEach-Object { ($_.topic -split '/')[-1] }) -join ' ')"
            Assert-Equal 'last will' 'darkorbit/test_normal/availability offline True' "$($seen[0].will.topic) $($seen[0].will.payload) $($seen[0].will.retain)"
            Assert-Equal 'all retained' 0 @($seen | Where-Object { $_.event -eq 'publish' -and -not $_.retain }).Count
            Assert-Equal 'discovery topic' 'homeassistant/device/test_normal/config' $seen[1].topic
            Assert-Equal 'state is JSON' $true ([bool]($seen[2].payload | ConvertFrom-Json).game_status)
            Assert-Equal 'goodbye' 'offline disconnect' "$($seen[-2].payload) $($seen[-1].event)"

            $run = Invoke-Run 'drop' $password 32 @('--drop-after', '3') @('-StopAfterSeconds', '32')
            # With the game running, new items in the hotbar can add another discovery message at any time: what counts is the one right after connecting again
            $events = @($run.Seen | ForEach-Object { if ($_.event -eq 'connect') { 'connect' } elseif ($_.topic) { ($_.topic -split '/')[-1] } })
            $again = if ($events.Count) { [array]::IndexOf($events, 'connect', 1) } else { -1 }
            Assert-Equal 'connects again after a lost connection' $true ($again -gt 0)
            Assert-Equal 'discovery sent again' 'config' $(if ($again -gt 0) { $events[$again + 1] })

            # status file without a broker, which is configured while the program runs
            [IO.File]::WriteAllText("$temp\later.json", '{ "deviceId": "test_later" }')
            $job = Start-Job { param($root, $temp) & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\darkorbit-ha.ps1" -ConfigPath "$temp\later.json" -DataPath "$temp\later" -StatusFile "$temp\status.json" -StopAfterSeconds 25 } -ArgumentList $root, $temp
            for ($i = 0; $i -lt 40 -and -not (Test-Path "$temp\status.json"); $i++) { Start-Sleep -Milliseconds 500 }
            $status = [IO.File]::ReadAllText("$temp\status.json") | ConvertFrom-Json
            Assert-Equal 'status file without a broker' 'True True' "$([bool]$status.game_status) $(([datetimeoffset]::Now - [datetimeoffset]$status.updated).TotalSeconds -lt 10)"
            $broker = Start-Process $python.Source -ArgumentList @("`"$PSScriptRoot\broker.py`"", 18893, "`"$temp\later.log`"", 30) -PassThru -WindowStyle Hidden
            Start-Sleep -Milliseconds 700
            [IO.File]::WriteAllText("$temp\later.json", (@{ host = '127.0.0.1'; port = 18893; user = 'tester'; deviceId = 'test_later'; password = ConvertFrom-SecureString (ConvertTo-SecureString $password -AsPlainText -Force) } | ConvertTo-Json))
            [void](Wait-Job $job -Timeout 40); Remove-Job $job -Force
            $seen = @(Get-Content "$temp\later.log" -Encoding UTF8 | ForEach-Object { $_ | ConvertFrom-Json })
            Assert-Equal 'connects after a later setup' 'True homeassistant/device/test_later/config' "$($seen[0].ok) $($seen[1].topic)"
            if (-not $broker.HasExited) { $broker.Kill(); $broker.WaitForExit() }

            $run = Invoke-Run 'wrong' 'wrong' 6 @() @('-StopAfterSeconds', '6')
            Assert-Equal 'wrong password: one attempt, nothing sent' '1 0' "$(@($run.Seen | Where-Object event -eq 'connect').Count) $(@($run.Seen | Where-Object event -eq 'publish').Count)"
            Assert-Equal 'wrong password is reported' $true ($run.Output -match 'password is wrong')

            $run = Invoke-Run 'remove' $password 3 @() @('-RemoveEntities')
            Assert-Equal 'remove empties the topics' '3 0' "$(@($run.Seen | Where-Object event -eq 'publish').Count) $(@($run.Seen | Where-Object payload).Count)"
        } finally { Remove-Item $temp -Recurse -Force }
    }
}
Write-Host "$passed passed, $failed failed" -ForegroundColor $(if ($failed) { 'Red' } else { 'Green' })
exit [int]($failed -gt 0)
