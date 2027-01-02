# DarkOrbit for Home Assistant

Reads the DarkOrbit game window by text recognition and keeps Home Assistant entities up to date through MQTT: game and ship status, HP, shield, nanohull, uridium, credits, ammo, clan stations and more.

It only looks at the picture of the window. It sends no input to the game and does not touch its memory, network traffic or files.

> Unofficial project, not affiliated with or endorsed by Bigpoint. Whether you may use it alongside the game is governed by the game's terms; use it at your own risk.

## Requirements

- Windows 10 or 11 (uses the built-in Windows PowerShell 5.1 and Windows text recognition, nothing to install)
- The DarkOrbit **Unity** client. Only this one has been tested; whether it works with the Flash client is unknown.
- The game in **German**, with the German language pack in Windows. For other languages see [below](#other-game-languages).
- The windows *User*, *Schiff* (ship) and *Minimap* open in the game, see [Window detection](#window-detection)
- Optional: the *Log* window, for destroyed clan stations and bot checks. Without it, the program reads the messages at the top of the screen instead. It checks them every 2 seconds, so each one is normally seen, but text over the moving map is easier to misread than text in the log. For the best results, keep the log open.
- Optional: the hotbar, for ammo counts. Any arrangement works, see [Ammo in the hotbar](#ammo-in-the-hotbar)
- Home Assistant 2024.11 or newer with the [MQTT integration](https://www.home-assistant.io/integrations/mqtt/) and a broker such as the Mosquitto app

![The game windows the program reads: User, Schiff and Minimap are needed, Log and the hotbar are optional](docs/windows.png)

The small icons are the buttons at the top left of the game that open each window. The windows can be anywhere on the screen. The values in the picture are examples.

Developed with a game window of 1920x1057 pixels. Other sizes and a scaled interface were only tested with composed pictures.

## Installation

You do this once. Afterwards the program starts by itself whenever you log on to Windows, waits for the game and reports to Home Assistant. No administrator rights are needed.

1. Download or clone this repository to a permanent folder. The program runs from there, so do not delete the folder afterwards.
2. Create a user for the program in Home Assistant (Settings > People > Users). The Mosquitto app accepts Home Assistant users.
3. Open PowerShell in the folder and connect the program to your broker:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\darkorbit-ha.ps1 -Setup
   ```

   It asks for the address and port of the broker, whether to use TLS, and the user and password from step 2. Then it tests the connection and saves your answers in `config.json`, with the password encrypted. If the connection fails, nothing is saved.

4. Optional: start the game and check what the program can read:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\darkorbit-ha.ps1 -Once
   ```

   It takes one picture of the game window, shows the recognised values in PowerShell and ends. Nothing is sent to Home Assistant.

5. Optional: give names to the ammo in your hotbar. Common items are recognised by their icon, wherever they are. For each other item with a count, this command asks you for a name:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\darkorbit-ha.ps1 -NameAmmo
   ```

   The game must be running with the hotbar visible. Items without a name still work, but are called "Hotbar 1-5" (bar and place). You can do this at any time, also when you get new ammo.

6. Turn on the automatic start:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\autostart.ps1
   ```

   It creates a Windows task named "DarkOrbit Home Assistant" that runs the program hidden in the background at every logon, and starts it right away. You can close PowerShell now.

The device then appears in Home Assistant under Settings > Devices & services > MQTT.

You only need these commands again in a few cases: `-Setup` if your broker or its password changes, and `autostart.ps1` after that, after an update or after moving the folder. To undo everything, see [Uninstall](#uninstall).

`-ExecutionPolicy Bypass` lets Windows run the downloaded script. It applies only to that one command and does not change any setting on your PC.

## Entities

All entities belong to one device, "DarkOrbit".

| Entity | Values |
|---|---|
| Game status | `closed`, `minimized`, `loading`, `playing`, `frozen` (picture unchanged for a minute), `disconnected` |
| Ship status | `active`, `destroyed` |
| HP, Shield, Nanohull, Cargo | percent; the shield is 0 if the ship has none |
| Speed, Configuration, Map | as shown in the game |
| Position | map coordinates; disabled by default because it changes constantly |
| Omega | `active` while the game shows "Auto-Operating", otherwise `inactive` |
| Bot check | `active` while the game asks you to prove that you are not a bot, otherwise `none`, see [below](#bot-check) |
| Last bot check | time |
| Clan station | station on the current map: `none`, `free`, `enemy`, `friendly`, `other`, see [below](#clan-stations) |
| Gate status | `none` outside of a Galaxy Gate, `active`, `cleared` (stage cleared, waiting for the jump), `completed`, see [below](#galaxy-gates) |
| Gate, Gate wave | name and current wave, e.g. `Alpha` and `8` |
| Last gate completed | name; attributes `gate`, `waves`, `time` |
| Last clan station destroyed | name and map; attributes `station`, `map`, `owner`, `attacker`, `time` |
| Uridium, Credits, Honor, Experience, Level, Booty keys | as shown in the user window |
| One entity per item in the hotbar, e.g. `LCB-10` | count, see [below](#ammo-in-the-hotbar) |
| Deaths, Last destroyed, Last destroyed by | counted by this program |

The game shows HP, shield, nanohull and cargo as bars, not numbers, so these are percentages, accurate to about 2 points.

If the PC is off or the program is not running, the entities are `unavailable`. While the game is closed, the account values keep their last reading.

### Bot check

Sometimes the game asks the pilot to collect certain red or black boxes ("Du verhältst Dich verdächtig, Pilot!"). The program looks for this text in the whole picture and in the log window about every 6 seconds, so an automation can call you to the PC. It only reports the check and does not react to it in any way. `active` ends about 45 seconds after the text has disappeared.

The detection has recognised a real check through the log window. The text elsewhere in the picture has so far only been tested with recreated pictures, so keep the log window open.

### Ammo in the hotbar

Every slot of the hotbar that shows a count becomes an entity. Items are recognised by their icon, so you can rearrange the hotbar and move it. The common laser ammo and some rockets, mines and CPUs are known (`src/ammo.json`); everything else appears as "Hotbar 1-5" (bar and place) until you give it a name:

```powershell
powershell -ExecutionPolicy Bypass -File .\darkorbit-ha.ps1 -NameAmmo
```

It asks for each unknown slot and saves the names in `ammo.json`. The running program notices the change by itself and replaces the entity. Icons with names for `src/ammo.json` are welcome as a pull request.

- The game shows at most 999999, so that value means "999999 or more".
- The bars must not overlap, otherwise the counts of the upper one are hidden.
- While the hotbar is closed or covered, the counts keep their last reading.
- This part needs the hotbar at its normal size.

### Clan stations

The status comes from the colour of the station's symbol on the minimap: dark grey is `free`, red is `enemy`, white with light amber dots is `friendly` (as are green and blue, which have not been seen in the game so far), anything else `other`. The symbol has to be in the visible part of the minimap, so zooming in can hide it.

Destroyed stations are taken from the game's messages, on any map. They are read from the *Log* window if it is open, otherwise from the messages at the top of the picture. Those are visible for a little more than 3 seconds and checked in every picture, every 2 seconds, while the log is closed. Messages that were already in the log when the program started are ignored, because their time is unknown. The names are recognised text and can contain errors, especially clan names with special characters. If the attacker cannot be read at all, it is empty.

### Galaxy Gates

The gate and its wave come from the game's messages ("Map Alpha — Welle 8", "Karte neutralisiert", "Galaxy Gate Alpha geschafft"). In a gate they are read in every picture, every 2 seconds, from the *Log* window or, if it is closed, from the top of the picture. Keep the log window open in gates: with many kills the messages at the top can be gone too quickly.

- After a death the last wave is shown again once you are back in the same gate, until the game announces the one it continues with. It starts the stage again, e.g. at wave 21 after a death in wave 22.
- If the program starts in the middle of a wave whose message is no longer visible, the status is `active` and the wave unknown until the next one.
- Alpha has been followed through to its end in the game, Gamma for several waves. For Beta, only the map name has been tested there. Other gates should work if their messages have the same form.
- The map is shown as in the game, e.g. `GG α`. Letters of gates not seen so far may appear as a similar Latin letter.

## Window detection

There is nothing to mark or calibrate. In every picture the program looks for the frames of the game's windows, recognises *User*, *Schiff*, *Minimap* and *Log* by the icon in their title bar, crops them and finds each value by the icon next to it. You can move windows at any time.

Values that are covered by another window for more than 30 seconds, or whose window is closed, become unknown. Account values keep their last reading.

To see what is detected:

```powershell
powershell -ExecutionPolicy Bypass -File .\darkorbit-ha.ps1 -Once -SaveCrops .\data\crops
```

This saves each cropped window and `overview.png` with all detected frames. They show your player ID and account, so look at them before sharing. `-Image` reads a saved screenshot instead of the running game; use PNG, because JPEG destroys the thin coloured frames.

## Settings

`-Setup` creates `config.json`. The password in it is encrypted by Windows and only works for your user on this PC. You can add or change these settings by hand; run `autostart.ps1` again afterwards:

| Setting | Default | Meaning |
|---|---|---|
| `intervalSeconds` | `2` | time between two pictures |
| `deviceId` | `darkorbit` | change it if several PCs report to the same Home Assistant |
| `deviceName` | `DarkOrbit` | name of the device |
| `language` | `de` | game language, see `src/texts.json` |
| `discoveryPrefix` | `homeassistant` | MQTT discovery prefix of Home Assistant |

## Status file

`-StatusFile` also writes all values to a JSON file after every picture, for other programs on the PC. It works without a broker:

```powershell
powershell -ExecutionPolicy Bypass -File .\darkorbit-ha.ps1 -StatusFile .\data\status.json
```

`updated` is the time of the last picture; if it is old, the program is not running or the drive was not available. Several files can be given, separated by `|`, for example a second one on another drive.

## Example: notification when the ship is destroyed

```yaml
alias: DarkOrbit ship destroyed
triggers:
  - trigger: state
    entity_id: sensor.darkorbit_ship_status
    from: active
    to: destroyed
actions:
  - action: notify.mobile_app_your_phone
    data:
      title: Ship destroyed
      message: "By {{ states('sensor.darkorbit_last_destroyed_by') }} on {{ states('sensor.darkorbit_map') }}"
```

## Good to know

- The game may be covered by other windows, but not minimized: Windows provides no picture then, and the status is `minimized`.
- A drop to `destroyed` or `disconnected` needs two pictures in a row, so it takes 2 to 4 seconds.
- Everything the program notices is logged in `data\reader.log`.

## Other game languages

Windows, numbers, bars and ammo are recognised without any text, so they do not depend on the language. Only the dialogs "ship destroyed" and "connection lost", the bot check and the message about destroyed clan stations do. Copy the `de` block in `src/texts.json`, enter parts of the texts exactly as the game writes them (they are regular expressions), and set `language` in `config.json`. Pull requests are welcome.

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File .\autostart.ps1 -Remove
powershell -ExecutionPolicy Bypass -File .\darkorbit-ha.ps1 -RemoveEntities
```

## Tests

```powershell
powershell -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

The MQTT part starts a small local broker and needs Python 3.8 or newer; it is skipped without it.

## License

MIT, see [LICENSE](LICENSE). The pictures in `docs` and `tests/pictures` are small excerpts of the game's interface and belong to Bigpoint.
