# Turns single readings into a stable state. Pure logic without screen or network, so the tests can play sequences.
$accountNames = 'Experience', 'Level', 'Honor', 'Credits', 'Uridium', 'Booty_Keys'
$shipNames = 'Hp', 'Shield', 'Cargo', 'Speed', 'Config'

function New-State {
    @{
        Values = [ordered]@{
            game_status = 'closed'; ship_status = $null; map = $null; position = $null; clan_station = $null; omega = $null
            hp = $null; shield = $null; cargo = $null; speed = $null; config = $null
            experience = $null; level = $null; honor = $null; credits = $null; uridium = $null; booty_keys = $null
            deaths = 0; last_destroyed = $null; last_destroyed_by = $null
            last_station_destroyed = $null
            bot_check = $null; last_bot_check = $null
            ammo = [ordered]@{}; hotbar = $null
        }
        AmmoNames = [ordered]@{}; AmmoSeen = @{}
        Seen = @{}; Candidate = @{}; Known = $false; DeadCount = 0; AliveCount = 0; LostCount = 0; HudAt = $null; Fingerprint = 0; MovedAt = $null
        NoStation = 0; StationSeen = @{}; LogAt = $null; BotCheckAt = $null; BotCheckLogAt = $null
    }
}

function Clear-Ship($State) { foreach ($name in 'ship_status', 'map', 'position', 'clan_station', 'omega', 'bot_check', 'hp', 'shield', 'cargo', 'speed', 'config') { $State.Values[$name] = $null }; $State.Candidate.Remove('map'); $State.Candidate.Remove('clan_station') }

# closed, minimized or loading: nothing to read. The account keeps its last values.
function Set-NoPicture($State, [string]$Status) {
    $State.Values.game_status = $Status
    $State.Known = $true
    Clear-Ship $State
    $State.DeadCount = $State.AliveCount = $State.LostCount = 0
    $State.HudAt = $State.MovedAt = $null
    $State.Values.hotbar = $null
}

# A new value counts at once if it is close to the old one, otherwise after two equal readings
function Set-Checked($State, [string]$Name, $New, [bool]$Close, $Values = $State.Values, [string]$Key = $Name) {
    if ($Close -or $State.Candidate[$Name] -eq $New) { $Values[$Key] = $New; $State.Candidate.Remove($Name) }
    else { $State.Candidate[$Name] = $New }
}

# Active while its text is visible. A new line in the log counts as well, in case the text on the screen was not readable.
function Update-BotCheck($State, $Picture, [datetime]$Now) {
    $new = $false
    if ($Picture.BotCheckInLog) {
        $new = $State.LogAt -and ($Now - $State.LogAt).TotalSeconds -lt 60 -and (-not $State.BotCheckLogAt -or ($Now - $State.BotCheckLogAt).TotalMinutes -ge 10)
        $State.BotCheckLogAt = $Now
    }
    if ($Picture.BotCheck -or $new) {
        if ($State.Values.bot_check -ne 'active') {
            # hidden for a moment, for example by a map change, is still the same one
            if (-not $State.BotCheckAt -or ($Now - $State.BotCheckAt).TotalSeconds -ge 45) { $State.Values.last_bot_check = $Now.ToString('yyyy-MM-ddTHH:mm:sszzz') }
            $State.Values.bot_check = 'active'
        }
        $State.BotCheckAt = $Now
    } elseif ($Picture.BotCheck -eq $false -and (-not $State.BotCheckAt -or ($Now - $State.BotCheckAt).TotalSeconds -ge 45)) { $State.Values.bot_check = 'none' }
}

# Messages stay visible for a while and are read many times, but count once
function Update-StationMessages($State, $Picture, [datetime]$Now) {
    if ($null -eq $Picture.StationMessages) { return }
    # The log was just opened or uncovered: what it already contains happened at an unknown time
    $old = $Picture.Log -and (-not $State.LogAt -or ($Now - $State.LogAt).TotalSeconds -ge 60)
    if ($Picture.Log) { $State.LogAt = $Now }
    foreach ($m in $Picture.StationMessages) {
        $key = "$($m.Station)$($m.Map)" -replace '\W'        # spaces are not reliable
        $seen = $State.StationSeen[$key]
        $State.StationSeen[$key] = $Now
        if ($old -or ($seen -and ($Now - $seen).TotalMinutes -lt 10)) { continue }
        $State.Values.last_station_destroyed = [ordered]@{
            station = $m.Station; map = $m.Map; owner = $m.Owner; attacker = $m.Attacker; time = $Now.ToString('yyyy-MM-ddTHH:mm:sszzz')
        }
    }
}

# ammo = last known count of every item, hotbar = what is visible now, in the order of the slots
function Update-Ammo($State, $Picture, [datetime]$Now) {
    if (-not $Picture.Hotbar) { return }
    $ammo = $State.Values.ammo
    $State.Values.hotbar = @(foreach ($slot in $Picture.Hotbar) {
        $place = "slot_$($slot.Slot -replace '-', '_')"
        if ($slot.Item) {
            $id = ($slot.Item.ToLowerInvariant().Normalize('FormD') -replace '\p{M}' -replace '[^a-z0-9]+', '_').Trim('_'); $name = $slot.Item
            if ($State.AmmoNames.Contains($place)) { $State.AmmoNames.Remove($place); $ammo.Remove($place) }        # has a name now
        } else { $id = $place; $name = "Hotbar $($slot.Slot)" }
        $State.AmmoNames[$id] = $name; $State.AmmoSeen[$id] = $Now
        # exact pixels, but a tooltip can hide the last digits
        $old = $ammo[$id]
        if ($null -eq $old) { $ammo[$id] = $slot.Count } else { Set-Checked $State "ammo $id" $slot.Count ([Math]::Abs($slot.Count - $old) -le [Math]::Max(5, 0.05 * $old)) $ammo $id }
        [ordered]@{ slot = $slot.Slot; item = $slot.Item; count = $ammo[$id]; active = $slot.Active }
    })
    # items without a name only exist by their place, those disappear with it
    foreach ($id in @($State.AmmoNames.Keys -like 'slot_*')) {
        if (-not $State.AmmoSeen[$id]) { $State.AmmoSeen[$id] = $Now }
        if (($Now - $State.AmmoSeen[$id]).TotalMinutes -ge 10) { $State.AmmoNames.Remove($id); $ammo.Remove($id) }
    }
}

function Update-State($State, $Picture, [datetime]$Now) {
    $v = $State.Values
    if ($Picture.Fingerprint -ne $State.Fingerprint -or -not $State.MovedAt) { $State.Fingerprint = $Picture.Fingerprint; $State.MovedAt = $Now }

    $State.LostCount = if ($Picture.Disconnected) { $State.LostCount + 1 } else { 0 }
    if ($State.LostCount -ge 2) {
        if ($v.game_status -ne 'disconnected') { Clear-Ship $State; $v.game_status = 'disconnected' }
        $State.HudAt = $null
        return
    }

    if ($Picture.Destroyed) {
        $State.DeadCount++; $State.AliveCount = 0; $State.HudAt = $Now
        if ($State.DeadCount -ge 2 -and $v.ship_status -ne 'destroyed') {
            $v.game_status = 'playing'; $v.ship_status = 'destroyed'; $v.hp = 0; $v.shield = 0; $v.omega = $null
            # already destroyed when the program started: probably counted before a restart
            if ($State.Known) {
                $v.deaths++
                $v.last_destroyed = $Now.ToString('yyyy-MM-ddTHH:mm:sszzz')
                $v.last_destroyed_by = $Picture.DestroyedBy
            }
        }
        return
    }
    $State.DeadCount = 0; $State.Known = $true
    Update-BotCheck $State $Picture $Now
    if ($Picture.BotCheck) { $State.HudAt = $Now }           # in case it hides the windows
    if (-not $Picture.Hud) {
        # no window visible: login, map change or something in front. Wait a little before saying so
        if (-not $State.HudAt -or ($Now - $State.HudAt).TotalSeconds -ge 20) {
            if ($v.game_status -ne 'disconnected') { $v.game_status = 'loading'; Clear-Ship $State }
        }
        return
    }
    $State.HudAt = $Now
    $v.game_status = if (($Now - $State.MovedAt).TotalSeconds -ge 60) { 'frozen' } else { 'playing' }
    Update-StationMessages $State $Picture $Now
    Update-Ammo $State $Picture $Now
    # the dialog can be missed in a single picture
    if ($v.ship_status -eq 'destroyed' -and ++$State.AliveCount -lt 3) { return }
    $State.AliveCount = 0
    $v.ship_status = 'active'

    if ($Picture.Map) {
        $State.Seen.map = $Now
        $before = $v.map
        Set-Checked $State 'map' $Picture.Map ($v.map -eq $Picture.Map)
        if ($v.map -ne $before) { $v.clan_station = $null; $State.NoStation = 0; $State.Candidate.Remove('clan_station') }
        if ($v.map -eq $Picture.Map) { $v.position = "$($Picture.X)/$($Picture.Y)" }
    }
    if ($Picture.Station) {
        $State.Seen.station = $Now
        # a ship or a line on the minimap can hide the symbol for a moment
        $State.NoStation = if ($Picture.Station -eq 'none') { $State.NoStation + 1 } else { 0 }
        if ($State.NoStation -eq 0 -or $State.NoStation -ge 5) { Set-Checked $State 'clan_station' $Picture.Station ($v.clan_station -eq $Picture.Station) }
    } elseif ($State.Seen.station -and ($Now - $State.Seen.station).TotalSeconds -ge 30) { $v.clan_station = $null }
    if ($Picture.Omega) { $State.Seen.omega = $Now; Set-Checked $State 'omega' $Picture.Omega ($v.omega -eq $Picture.Omega) }
    elseif ($State.Seen.omega -and ($Now - $State.Seen.omega).TotalSeconds -ge 30) { $v.omega = $null }
    foreach ($name in $shipNames) {
        if ($null -ne $Picture.$name) { $v[$name.ToLowerInvariant()] = $Picture.$name; $State.Seen[$name] = $Now }
        # window closed or covered for longer: better unknown than outdated
        elseif ($State.Seen[$name] -and ($Now - $State.Seen[$name]).TotalSeconds -ge 30) { $v[$name.ToLowerInvariant()] = $null }
    }
    if (-not $Picture.Map -and $State.Seen.map -and ($Now - $State.Seen.map).TotalSeconds -ge 30) { $v.map = $v.position = $null }
    foreach ($name in $accountNames) {
        $new = $Picture.$name; $key = $name.ToLowerInvariant(); $old = $v[$key]
        if ($null -eq $new) { continue }
        Set-Checked $State $key $new ($null -ne $old -and [Math]::Abs($new - $old) -le 0.05 * $old)
    }
}
