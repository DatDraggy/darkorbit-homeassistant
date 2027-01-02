# Turns a picture of the game window into values. Dot-sourced by darkorbit-ha.ps1 and the tests.
Add-Type -AssemblyName System.Drawing, System.Runtime.WindowsRuntime
foreach ($type in @('DoScreen', 'Screen.cs'), @('DoWindows', 'Windows.cs')) {
    if (-not ($type[0] -as [type])) { Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\$($type[1])")) }
}
[void][DoScreen]::SetProcessDPIAware()

[void][Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
[void][Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics, ContentType = WindowsRuntime]
[void][Windows.Graphics.Imaging.SoftwareBitmap, Windows.Graphics, ContentType = WindowsRuntime]
[void][Windows.Globalization.Language, Windows.Globalization, ContentType = WindowsRuntime]
$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
} | Select-Object -First 1
function Wait-WinRt($Operation, [type]$ResultType) {
    $task = $asTask.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
    $task.Wait()
    $task.Result
}

# Icons with names: the supplied ones and those named with -NameAmmo. Read again when the file changes.
function Read-AmmoFile([string]$Path) { if ($Path -and (Test-Path $Path)) { ([IO.File]::ReadAllText($Path) | ConvertFrom-Json).PSObject.Properties } }
function Import-Ammo {
    if ($ammoTime -and $ammoPath -and -not [IO.Directory]::Exists((Split-Path $ammoPath))) { return }     # drive gone: keep the names
    $time = if ($ammoPath) { [IO.File]::GetLastWriteTimeUtc($ammoPath) } else { [datetime]::MinValue }
    if ($time -eq $ammoTime) { return }
    $icons = @(Read-AmmoFile "$PSScriptRoot\ammo.json") + @(Read-AmmoFile $ammoPath)
    [DoWindows]::RemoveIcons('ammo')
    foreach ($icon in $icons) { [DoWindows]::AddIcon('ammo', $icon.Name, [string[]]$icon.Value) }
    $script:ammoTime = $time
}

function Initialize-Reader([string]$Language, [string]$AmmoPath) {
    $all = [IO.File]::ReadAllText("$PSScriptRoot\texts.json") | ConvertFrom-Json
    $script:texts = $all.$Language
    if (-not $texts) { throw "Unknown game language '$Language'. Available: $(@($all.PSObject.Properties.Name) -join ', '). See src\texts.json." }
    $script:ocr = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage([Windows.Globalization.Language]::new($texts.ocr))
    if (-not $ocr) { throw "Windows text recognition for $($texts.ocr) is not installed (Settings > Time & Language > Language)." }
    [DoWindows]::Clear()
    foreach ($group in ([IO.File]::ReadAllText("$PSScriptRoot\icons.json") | ConvertFrom-Json).PSObject.Properties) {
        foreach ($icon in $group.Value.PSObject.Properties) { [DoWindows]::AddIcon($group.Name, $icon.Name, [string[]]$icon.Value.rows) }
    }
    $script:iconPlaces = @{}; $script:sinceDialog = 99; $script:ammoTime = $null; $script:slotItems = @{}
    if ($AmmoPath) { $script:ammoPath = $AmmoPath }
    Import-Ammo
}

# Disposes the image
function Invoke-Ocr([Drawing.Bitmap]$Image) {
    if (-not $Image) { return }
    $ms = New-Object IO.MemoryStream; $software = $null
    try {
        $Image.Save($ms, [Drawing.Imaging.ImageFormat]::Bmp); $ms.Position = 0
        $decoder = Wait-WinRt ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync([IO.WindowsRuntimeStreamExtensions]::AsRandomAccessStream($ms))) ([Windows.Graphics.Imaging.BitmapDecoder])
        $software = Wait-WinRt ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        Wait-WinRt ($ocr.RecognizeAsync($software)) ([Windows.Media.Ocr.OcrResult])
    } finally { if ($software) { $software.Dispose() }; $ms.Dispose(); $Image.Dispose() }
}
function New-Area([int]$X, [int]$Y, [int]$Width, [int]$Height) { [Drawing.Rectangle]::new($X, $Y, $Width, $Height) }

# --- Read the values -------------------------------------------------------
function Read-Number([Drawing.Bitmap]$Shot, [int]$X, [int]$Y, [int]$Width) {
    foreach ($scale in 2, 3, 4) {
        $digits = 0; $cell = 0
        $result = Invoke-Ocr ([DoScreen]::NumberRow($Shot, (New-Area $X ($Y - 8) $Width 16), $scale, [ref]$digits, [ref]$cell))
        if (-not $result) { continue }
        # Spaces are not reliable, so the words are assigned to the three copies by their position
        $copies = '', '', ''
        foreach ($word in $result.Lines.Words) {
            if ($digits -eq 1) { if ($word.Text -match '^(\d)\1\1$') { return [long]$Matches[1] } else { continue } }
            $k = [int][Math]::Floor(($word.BoundingRect.X + $word.BoundingRect.Width / 2 - 24) / $cell)
            if ($k -ge 0 -and $k -le 2) { $copies[$k] += $word.Text }
        }
        # Sometimes a group of digits gets lost in all three copies, hence the comparison with the number of digits seen
        if ($copies[0] -match '^\d+$' -and $copies[0].Length -eq $digits -and $copies[1] -eq $copies[0] -and $copies[2] -eq $copies[0]) { return [long]$copies[0] }
    }
}

# Galaxy Gates have a Greek letter as their name, which is read as a similar Latin one
function Get-MapName([string]$Text) {
    if ($Text -cnotmatch '^GG\s+(\S{1,3})$') { return $Text }
    $letter = $Matches[1]
    $code = switch ([int]$letter[0]) { 0x61 { 0x3B1 } 0xDF { 0x3B2 } 0x42 { 0x3B2 } 0x79 { 0x3B3 } 0x59 { 0x3B3 } }       # a, sharp s, B, y, Y
    if ($letter.Length -eq 1 -and $code) { $letter = [string][char]$code }
    "GG $letter"
}

function Read-Minimap([Drawing.Bitmap]$Shot, $Window, $Values) {
    # from the original picture, small text suffers when the crop is resized
    $s = $Window.Scale
    $area = New-Area ($Window.Bounds.X + 16 * $s) ($Window.Bounds.Y + 28 * $s) ([Math]::Min(300 * $s, $Window.Bounds.Width - 20 * $s)) (22 * $s)
    # at the larger size the slash is easily read as 1, at the smaller one the map name goes wrong more often
    foreach ($scale in @(3, 2, 4 | ForEach-Object { [Math]::Max(1, [int][Math]::Round($_ / $s)) } | Select-Object -Unique)) {
        $text = (Invoke-Ocr ([DoScreen]::Cut($Shot, $area, $scale))).Text
        if ($text -match '^\W*(?<map>GG \S{1,3}|[A-Z0-9][A-Za-z0-9 -]{1,18}?) (?<x>\d{1,3})/(?<y>\d{1,3})\b') { $Values.Map = Get-MapName $Matches.map; $Values.X = [int]$Matches.x; $Values.Y = [int]$Matches.y; return }
        if ($text -match '^\W*(?<map>GG \S{1,3}) \d') { $Values.Map = Get-MapName $Matches.map }         # the name counts even without coordinates
    }
}

# Clan station on the current map, by the colour of its symbol on the minimap
function Read-Station($Window) {
    $rgb = [DoWindows]::FindStation($Window)
    if ($rgb -lt 0) { return 'none' }
    $r = $rgb -shr 16; $g = $rgb -shr 8 -band 255; $b = $rgb -band 255
    $max = [Math]::Max($r, [Math]::Max($g, $b))
    $min = [Math]::Min($r, [Math]::Min($g, $b))
    # white with light amber dots, which tint the average a little. The grey of a free station is much darker (103 of 255)
    if ($max -ge 170 -and $min -ge 0.55 * $max) { 'friendly' }
    elseif ($max - $min -lt 0.25 * $max) { 'free' }                                      # grey
    elseif ($r -eq $max) { if ($g -lt 0.5 * $r) { 'enemy' } else { 'other' } }            # red, otherwise orange or yellow
    else { 'friendly' }                                                                  # green or blue, not seen in the game so far
}

# Omega, the autopilot, writes "Auto-Operating" below the ship in one exact colour. Nothing else that big has it.
function Read-Omega([Drawing.Bitmap]$Shot, $Windows) {
    $area = New-Area ($Shot.Width / 2 - 260) ($Shot.Height * 0.61) 520 ($Shot.Height * 0.12)
    if ([DoScreen]::CountColour($Shot, $area, 233, 226, 192) -ge 1500) { return 'active' }
    foreach ($window in $Windows) { if ($window.Bounds.IntersectsWith($area)) { return } }        # may be covered
    'inactive'
}

# Text recognition splits rows with unusual clan names into several lines, so the words are put together again by their position
function Get-Rows($Result) {
    $rows = New-Object Collections.ArrayList
    # not line by line: Windows PowerShell does not always unpack $line.Words
    $words = @(foreach ($word in $Result.Lines.Words) { $r = $word.BoundingRect; if ($r) { [pscustomobject]@{ Text = $word.Text; X = $r.X; Middle = $r.Y + $r.Height / 2 } } })
    if (-not $words) { return $Result.Lines | ForEach-Object Text }
    foreach ($word in $words | Sort-Object Middle) {
        if (-not $rows.Count -or $word.Middle - $rows[$rows.Count - 1][0].Middle -ge 16) { [void]$rows.Add((New-Object Collections.ArrayList)) }
        [void]$rows[$rows.Count - 1].Add($word)
    }
    foreach ($row in $rows) { ($row | Sort-Object X | ForEach-Object Text) -join ' ' }
}

# Destroyed clan stations announced in the log window, or at the top of the picture if the log is not open. Oldest first.
function Read-StationMessages([Drawing.Bitmap]$Shot, $Log) {
    if ($Log) {
        $s = $Log.Scale; $b = $Log.Bounds
        $image = [DoScreen]::Cut($Shot, (New-Area ($b.X + 3 * $s) ($b.Y + 27 * $s) ($b.Width - 28 * $s) ($b.Height - 33 * $s)), [Math]::Max(1, [int][Math]::Round(2 / $s)))
    } else { $image = [DoScreen]::WhiteText($Shot, (New-Area ([int]($Shot.Width / 2) - 330) 0 660 160), 2) }
    $result = Invoke-Ocr $image
    $script:messageText = $text = @(if ($Log) { Get-Rows $result } else { $result.Lines | ForEach-Object Text }) -join "`n"
    $found = @(foreach ($m in [regex]::Matches($text, $texts.stationDestroyed)) {
        [pscustomobject]@{ Station = $m.Groups['station'].Value; Map = $m.Groups['map'].Value -replace '\s'; Owner = $m.Groups['owner'].Value -replace '\s+', ' '; Attacker = $(if ($m.Groups['attacker'].Success) { $m.Groups['attacker'].Value }) }
    })
    if (-not $Log) { [array]::Reverse($found) }
    $found
}

# Galaxy Gates announce every wave, a cleared stage and the end. Result: the latest wave in the text and what came after it.
$gateNames = 'Alpha', 'Beta', 'Gamma', 'Delta', 'Epsilon', 'Zeta', 'Kappa', 'Lambda', 'Kronos', 'Hades', 'Kuiper'
function Get-GateName([string]$Text) {
    foreach ($name in $gateNames) { if (($Text -replace 'c', 'e' -replace '\s') -eq $name) { return $name } }       # e is easily read as c
    $Text
}
function Get-GateMessage([string]$Text, [bool]$NewestFirst) {
    $lines = @($Text -split '\n'); if ($NewestFirst) { [array]::Reverse($lines) }
    $found = $null
    foreach ($line in $lines) {
        if ($line -match $texts.gateWave) { $found = [pscustomobject]@{ Gate = Get-GateName $Matches.gate; Wave = [int]$Matches.wave; After = $null } }
        elseif ($line -match $texts.gateCompleted) { $name = Get-GateName $Matches.gate; if (-not $found) { $found = [pscustomobject]@{ Gate = $name; Wave = $null; After = $null } }; $found.After = 'completed' }
        elseif ($line -match $texts.gateCleared) { if (-not $found) { $found = [pscustomobject]@{ Gate = $null; Wave = $null; After = $null } }; $found.After = 'cleared' }
    }
    $found
}

# The bot check asks for red boxes to be collected. Its text can be over any background, so two parts of it are enough.
function Test-BotCheck([string]$Text) { @($texts.botCheck | Where-Object { $Text -match $_ }).Count -ge 2 }
# $Ways: 1 = middle of the picture, enlarged and only bright text, 2 = everything as it is. Each finds some the other misses.
# The log keeps the message after the check is over, so it is left out here.
function Read-BotCheck([Drawing.Bitmap]$Shot, $Log, [int]$Ways) {
    foreach ($way in 1, 2) {
        if (-not ($Ways -band $way)) { continue }
        $area = if ($way -eq 1) { New-Area ($Shot.Width / 2 - 350) 0 700 ($Shot.Height * 0.8) } else { New-Area 0 0 $Shot.Width $Shot.Height }
        $area.Intersect((New-Area 0 0 $Shot.Width $Shot.Height)); $scale = 3 - $way
        $image = [DoScreen]::Cut($Shot, $area, $scale)
        if (-not $image) { continue }
        if ($Log) {
            $b = $Log.Bounds; $g = [Drawing.Graphics]::FromImage($image)
            $g.FillRectangle([Drawing.Brushes]::Black, ($b.X - $area.X) * $scale, ($b.Y - $area.Y) * $scale, $b.Width * $scale, $b.Height * $scale); $g.Dispose()
        }
        if ($way -eq 1) { $cut = $image; $image = [DoScreen]::BrightText($cut); $cut.Dispose() }
        if (Test-BotCheck (Invoke-Ocr $image).Text) { return $true }
    }
    $false
}

# Counts in the hotbar
function Read-Hotbar([Drawing.Bitmap]$Shot) {
    Import-Ammo
    foreach ($slot in [DoWindows]::FindHotbar($Shot)) {
        $key = "$($slot.Bar)-$($slot.Number)"; $before = $slotItems[$key]
        # while an item recharges, its icon is partly dimmed: the same place with nearly the same count is still the same item
        $item = if ($slot.Item) { $slot.Item } elseif ($before -and [Math]::Abs($before.Count - $slot.Count) -le [Math]::Max(5, 0.02 * $before.Count)) { $before.Item }
        if (-not $item -and $slot.Dimmed) { continue }         # may well be a known item
        if ($item) { $slotItems[$key] = @{ Item = $item; Count = $slot.Count } } else { $slotItems.Remove($key) }
        [pscustomobject]@{ Slot = $key; Item = $item; Count = $slot.Count; Active = $slot.Active; Rows = $slot.Rows }
    }
}

function Read-Dialogs([Drawing.Bitmap]$Shot, $Values) {
    $area = New-Area ([int]($Shot.Width / 2) - 270) ([int]($Shot.Height / 2) - 240) 540 480
    $lines = @((Invoke-Ocr ([DoScreen]::Cut($Shot, $area, 2))).Lines | ForEach-Object Text)
    $middle = $lines -join ' '
    if ($middle -match $texts.destroyed -and $middle -match $texts.destroyedAlso) {
        $Values.Destroyed = $true
        for ($i = 0; $i -lt $lines.Count - 1; $i++) { if ($lines[$i] -match $texts.destroyedByLabel) { $Values.DestroyedBy = $lines[$i + 1] } }
    } elseif ($middle -match $texts.disconnected) { $Values.Disconnected = $true }
}

# Shows what was detected: every window as its own picture and an overview with frames
function Save-Crops([Drawing.Bitmap]$Shot, $Windows, [string]$Folder) {
    [void](New-Item -ItemType Directory -Force $Folder)
    $overview = New-Object Drawing.Bitmap $Shot
    $g = [Drawing.Graphics]::FromImage($overview)
    $font = New-Object Drawing.Font 'Segoe UI', 11, ([Drawing.FontStyle]::Bold)
    $unknown = 0
    foreach ($window in $Windows) {
        $name = if ($window.Name) { $window.Name } else { "other-$((++$unknown))" }
        $label = if ($window.Complete) { $name } else { "$name (partly covered)" }
        $pen = New-Object Drawing.Pen $(if ($window.Name) { [Drawing.Color]::Lime } else { [Drawing.Color]::Gray }), 2
        $g.DrawRectangle($pen, $window.Bounds); $g.DrawString($label, $font, $pen.Brush, $window.Bounds.X, ($window.Bounds.Bottom + 2)); $pen.Dispose()
        if ($window.Name) { $window.Crop.Save("$Folder\$name.png") }
    }
    $overview.Save("$Folder\overview.png")
    $font.Dispose(); $g.Dispose(); $overview.Dispose()
}

# Everything visible in one picture. $null = not readable right now.
function Read-Picture([Drawing.Bitmap]$Shot, [datetime]$Now = (Get-Date), [bool]$Account = $true, [bool]$Messages = $true, [bool]$Hotbar = $true, [int]$BotCheck = 3, [string]$CropFolder) {
    $v = [ordered]@{
        Hud = $false; Destroyed = $false; DestroyedBy = $null; Disconnected = $false; Map = $null; X = $null; Y = $null
        Hp = $null; Shield = $null; Nanohull = $null; Cargo = $null; Speed = $null; Config = $null
        Experience = $null; Level = $null; Honor = $null; Credits = $null; Uridium = $null; Booty_Keys = $null
        Station = $null; Omega = $null; Log = $false; StationMessages = $null; GateMessage = $null; Hotbar = $null       # $null = not looked for
        BotCheck = $null; BotCheckInLog = $false
        Fingerprint = [DoScreen]::Fingerprint($Shot)
    }
    # Windows and icons are found again in every picture, so they can be moved at any time
    $windows = [DoWindows]::Find($Shot)
    # Both dialogs dim the whole interface, then no window is found. Looked for now and then anyway, in case one does not
    $hud = @($windows | Where-Object Name).Count -gt 0
    $script:sinceDialog++
    if (-not $hud -or $sinceDialog -ge 5) {
        $script:sinceDialog = 0
        Read-Dialogs $Shot $v
        if ($v.Destroyed -or $v.Disconnected) {
            $script:sinceDialog = 99      # look again in the next picture
            foreach ($window in $windows) { $window.Dispose() }
            return [pscustomobject]$v
        }
    }
    try {
        $log = $windows | Where-Object Name -eq 'log' | Select-Object -First 1
        $v.Log = [bool]$log
        if ($hud) { $v.Omega = Read-Omega $Shot $windows }
        # the log keeps messages for a while, those at the top disappear after a few seconds
        if ($hud -and ($Messages -or -not $log)) {
            $v.StationMessages = @(Read-StationMessages $Shot $log)
            $v.GateMessage = Get-GateMessage $messageText (-not $log)
            if (Test-BotCheck $messageText) { if ($log) { $v.BotCheckInLog = $true } else { $v.BotCheck = $true } }
        }
        if ($BotCheck -and -not $v.BotCheck) { $v.BotCheck = Read-BotCheck $Shot $log $BotCheck }
        if ($hud -and $Hotbar) { $v.Hotbar = @(Read-Hotbar $Shot) }
        foreach ($window in $windows) {
            if (-not $window.Name) { continue }
            $v.Hud = $true
            $crop = $window.Crop
            if ($window.Name -eq 'minimap') { Read-Minimap $Shot $window $v; $v.Station = Read-Station $window; if ($v.Station -eq 'none' -and -not $window.Complete) { $v.Station = $null }; continue }
            if ($window.Name -eq 'log') { continue }
            if ($window.Name -eq 'user' -and -not $Account) { continue }
            $icons = $iconPlaces[$window.Name] = [DoWindows]::FindIcons($window, $iconPlaces[$window.Name])
            foreach ($name in $icons.Keys) {
                $at = $icons[$name]
                if ($name -in 'hp', 'shield', 'nanohull', 'cargo') {
                    $percent = [DoScreen]::BarPercent($crop, (New-Area ($at.X + 10) ($at.Y - 7) 69 14))
                    if ($percent -ge 0) { $v[$name] = $percent }
                } else {
                    # up to the next icon in the same row or the edge of the window
                    $end = [Math]::Min($crop.Width - 3, $at.X + 9 + $(switch ($name) { 'config' { 34 } 'speed' { 60 } default { 130 } }))
                    foreach ($other in $icons.Values) { if ($other.X -gt $at.X -and $other.X - 9 -lt $end -and [Math]::Abs($other.Y - $at.Y) -lt 10) { $end = $other.X - 9 } }
                    $v[$name] = Read-Number $crop ($at.X + 9) $at.Y ($end - $at.X - 9)
                }
            }
            # the shield is between these two; the game leaves its row out if the ship has none
            if ($window.Name -eq 'ship' -and -not $icons.ContainsKey('shield') -and $null -ne $v.Hp -and $null -ne $v.Nanohull) {
                $v.Shield = [Math]::Max(0, [DoScreen]::BarPercent($crop, (New-Area ($icons.hp.X + 10) ([int](($icons.hp.Y + $icons.nanohull.Y) / 2) - 7) 69 14)))
            }
        }
    } finally {
        if ($CropFolder) { Save-Crops $Shot $windows $CropFolder }
        foreach ($window in $windows) { $window.Dispose() }
    }
    [pscustomobject]$v
}
