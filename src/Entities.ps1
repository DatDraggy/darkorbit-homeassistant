# Home Assistant MQTT discovery: one retained message describes the device with all its entities.
$version = '0.1.0'
$projectUrl = 'https://github.com/DatDraggy/darkorbit-homeassistant'

function Get-Topics($Config) {
    @{
        Discovery = "$($Config.discoveryPrefix)/device/$($Config.deviceId)/config"
        State = "darkorbit/$($Config.deviceId)/state"
        Availability = "darkorbit/$($Config.deviceId)/availability"
    }
}

# $Ammo = id and name of the items in the hotbar, $Removed = ids of entities that are to disappear
function Get-Discovery($Config, $Ammo = @{}, [string[]]$Removed = @()) {
    $topics = Get-Topics $Config
    $count = @{ state_class = 'total' }          # may rise and fall; Home Assistant keeps long-term statistics
    $percent = @{ unit_of_measurement = '%'; state_class = 'measurement' }
    $list = [ordered]@{
        game_status = 'Game status', 'mdi:gamepad-variant', @{ device_class = 'enum'; options = @('closed', 'minimized', 'loading', 'playing', 'frozen', 'disconnected') }
        ship_status = 'Ship status', 'mdi:rocket-launch', @{ device_class = 'enum'; options = @('active', 'destroyed') }
        hp = 'HP', 'mdi:heart', $percent
        shield = 'Shield', 'mdi:shield', $percent
        nanohull = 'Nanohull', 'mdi:shield-plus', $percent
        cargo = 'Cargo', 'mdi:package-variant', $percent
        speed = 'Speed', 'mdi:speedometer', @{ state_class = 'measurement' }
        config = 'Configuration', 'mdi:cog', @{}
        map = 'Map', 'mdi:map', @{}
        position = 'Position', 'mdi:crosshairs-gps', @{ enabled_by_default = $false }       # changes all the time
        omega = 'Omega', 'mdi:robot', @{ device_class = 'enum'; options = @('active', 'inactive') }
        clan_station = 'Clan station', 'mdi:space-station', @{ device_class = 'enum'; options = @('none', 'free', 'enemy', 'friendly', 'other') }
        bot_check = 'Bot check', 'mdi:shield-alert', @{ device_class = 'enum'; options = @('none', 'active') }
        last_bot_check = 'Last bot check', 'mdi:clock-alert', @{ device_class = 'timestamp' }
        gate_status = 'Gate status', 'mdi:orbit', @{ device_class = 'enum'; options = @('none', 'active', 'cleared', 'completed') }
        gate = 'Gate', 'mdi:orbit-variant', @{}
        gate_wave = 'Gate wave', 'mdi:waves', @{}
        last_gate_completed = 'Last gate completed', 'mdi:flag-checkered', @{
            value_template = '{% set g = value_json.last_gate_completed %}{{ g.gate if g else none }}'
            json_attributes_topic = $topics.State; json_attributes_template = '{{ (value_json.last_gate_completed or {}) | tojson }}'
        }
        uridium = 'Uridium', 'mdi:diamond-stone', $count
        credits = 'Credits', 'mdi:cash', $count
        honor = 'Honor', 'mdi:medal', $count
        experience = 'Experience', 'mdi:star', $count
        level = 'Level', 'mdi:stairs-up', @{ state_class = 'measurement' }
        booty_keys = 'Booty keys', 'mdi:key', $count
        deaths = 'Deaths', 'mdi:skull', @{ state_class = 'total_increasing' }
        last_destroyed = 'Last destroyed', 'mdi:clock-alert', @{ device_class = 'timestamp' }
        last_destroyed_by = 'Last destroyed by', 'mdi:skull-crossbones', @{}
        last_station_destroyed = 'Last clan station destroyed', 'mdi:space-station', @{
            value_template = "{% set s = value_json.last_station_destroyed %}{{ s.station ~ ' (' ~ s.map ~ ')' if s else none }}"
            json_attributes_topic = $topics.State; json_attributes_template = '{{ (value_json.last_station_destroyed or {}) | tojson }}'
        }
    }
    $components = [ordered]@{}
    foreach ($key in @($list.Keys)) {
        $name, $icon, $extra = $list[$key]
        $components[$key] = [ordered]@{
            platform = 'sensor'; unique_id = "$($Config.deviceId)_$key"; name = $name; icon = $icon
            value_template = "{{ value_json.$key }}"
        }
        foreach ($option in $extra.Keys) { $components[$key][$option] = $extra[$option] }
    }
    foreach ($id in @($Ammo.Keys)) {
        $components["ammo_$id"] = [ordered]@{
            platform = 'sensor'; unique_id = "$($Config.deviceId)_ammo_$id"; name = $Ammo[$id]; icon = 'mdi:ammunition'
            value_template = "{{ value_json.ammo.$id }}"; state_class = 'total'
        }
    }
    # a component with nothing but its platform is removed by Home Assistant
    foreach ($id in $Removed) { if ($id -and -not $components.Contains("ammo_$id")) { $components["ammo_$id"] = @{ platform = 'sensor' } } }
    [ordered]@{
        device = [ordered]@{ identifiers = @($Config.deviceId); name = $Config.deviceName; manufacturer = 'Bigpoint'; model = 'DarkOrbit'; sw_version = $version }
        origin = [ordered]@{ name = 'darkorbit-homeassistant'; sw_version = $version; support_url = $projectUrl }
        state_topic = $topics.State
        availability_topic = $topics.Availability
        qos = 1
        components = $components
    } | ConvertTo-Json -Depth 6 -Compress
}
