# ESPHome device

The panel is one ESPHome device in Home Assistant. The `VOICE` setting selects the service that serves the device:

| `VOICE` | Service | Code |
|---|---|---|
| `off` | `tsx-esphome` | `ha/voice/shim/tsx_panel/esphome_server.py` |
| `on` | `tsx-voice` | The voice satellite (linux-voice-assistant) with the shim `ha/voice/shim/tsx_lva`. It serves the panel entities and the satellite entities. |

## Network address and mDNS

Both services listen on all IPv4 addresses (`0.0.0.0`, port 6053) and announce the device over mDNS (`_esphomelib._tcp`). The record holds the current IPv4 addresses of the interface of the default route (`IFACE=` selects another interface). When the default route goes away, the interface of the last default route counts. A network without a default route needs `IFACE=`. A panel that starts before its DHCP lease announces nothing until it has an address. It never announces `0.0.0.0`. When the address changes or goes away, the service replaces or withdraws the record at its next check (every 5 seconds). `HOST=` makes the service listen on and announce that one address only. The code is `ha/voice/shim/tsx_panel/mdns.py`, and the test is `tests/esphome-mdns-check.py`.

## Device information

Both services send the same device information to Home Assistant. The device page does not change with `VOICE`. Only the voice feature flags differ (see "Voice features").

| Field | Value |
|---|---|
| `project_name` | `tsx-mainline.tsx-esphome`. Home Assistant shows the part before the dot as the manufacturer and the part after it as the model. |
| `manufacturer` | `Crestron (mainline Linux)` |
| `model` | The model of the panel. A board that gives only its family name gets the family name and `panel`, for example `xx60 panel`. A board that gives the model of the unit gets `Crestron` and the model. |
| `project_version`, `esphome_version` | The versions of linux-voice-assistant and of aioesphomeapi |

The code is `ha/voice/shim/tsx_panel/deviceinfo.py`. `tsx-esphome` and the shim `tsx_lva` both call it. The test is `tests/esphome-deviceinfo-check.py`. The device name (`naming.py`) and the Bluetooth proxy fields (`bluetooth.py`) also come from one module for both services.

## Voice features

A panel with a microphone announces the voice feature of the satellite in both modes. The device information has `voice_assistant_feature_flags` set to `VOICE_ASSISTANT`. A change of `VOICE` does not change this value. The announcement is needed because Home Assistant makes the voice selects only when it sets up the config entry. It makes them only if the device announces the voice feature at that time. A later connection does not add them. A change of `VOICE` therefore needs no reload of the config entry.

With `VOICE=off`, Home Assistant shows these entities:

- The assist satellite. It stays idle.
- The Assistant, Assistant 2 and Finished speaking detection selects.
- The Wake word and Wake word 2 selects. They are unavailable, because the device sends no wake word list.

With `VOICE=on`, the satellite sends the wake word list when Home Assistant connects. The wake word selects then show the list. The satellite also has its media player and its mute, sensitivity and thinking sound controls.

With `VOICE=off`, the device does not offer the features `ANNOUNCE`, `START_CONVERSATION` and `TIMERS`. If it did, Home Assistant would wait up to 5 minutes for the answer to an announcement, and the device would send no answer.

A panel without a microphone (`MIC=no` in `/run/tsx/hw.conf`) announces no voice feature and has no voice entities. The code is `voice_feature_flags` in `ha/voice/shim/tsx_panel/esphome_server.py`. The test is `tests/esphome-voiceflags-check.py`.

If Home Assistant set up the config entry while the panel announced no voice feature, the entry has no voice selects. Reload the ESPHome config entry once. Later changes of `VOICE` need no reload.

## Panel settings

The kiosk panels (this device) and the panel app ([panel-app.md](panel-app.md)) give Home Assistant the same settings, with the same names and units, where the panel has the part:

| Entity | Type | Kiosk panel | Panel app | Stored in |
|---|---|---|---|---|
| Screen | switch | yes | yes | Live state |
| Backlight | number, 1 to 100 % | yes | yes | Live state (the panel app keeps it in its preferences) |
| Auto brightness | switch | With a light sensor | No panel app board has a light sensor | `AUTO_BRIGHTNESS` |
| Volume | number, 0 to 100 % | With a sound card | yes (unknown with no sound card) | The player volume while the Sendspin player runs (see [Sendspin](sendspin.md) "Audio and volume"), else the sound card (the `Master` control) |
| Blank timeout | number, s | yes | yes | `BLANK_TIMEOUT` |
| Dim timeout, Dim level | number | No dim stage in `tsx-idled` | yes | `DIM_TIMEOUT`, `DIM_LEVEL` |
| Kiosk URL | text | yes | No | `KIOSK_URL` |
| Reload page | button | yes | No | |
| Dark mode | switch | yes | No (no browser) | `KIOSK_DARK` |
| Last boot | text sensor, timestamp | yes | yes | The clock and the uptime |
| CPU temperature, Illuminance, Distance | sensor | With the part | No | Live state, with the rate limit of "Sensor rate". Distance exists for `PRESENCE=tof` only (see below) |
| Presence | binary sensor, occupancy | With the part | No | `/run/tsx/presence.state`. For `PRESENCE=tof` and `pir` (see below) |
| Update | update | yes | yes | The state of `tsx-autoupdate` |
| Restart required | binary sensor | yes | yes | The state of `tsx-autoupdate` |
| Rescue system | binary sensor, problem (diagnostic) | With `/run/tsx/rescue.state` | No | On when the rescue system of the panel is damaged and the panel could not repair it. A tool of the board writes the line `problem 0` or `problem 1`. The MQTT topic is `rescue/problem` |
| Restart | button | yes | yes | |
| Update mode | select, `auto` or `manual` | yes | yes | `UPDATE_MODE` |
| Automatic restart | switch | yes | yes | `UPDATE_AUTO_RESTART` |
| Wake word, wake word sensitivity | select, number | The voice satellite, with `VOICE=on` | No voice service | The preferences of the satellite |
| LED bar, Key LEDs | light | With the part | | Live state |
| The lights of `panel_lights` (for example the light bars of a board) | light | | With `panel_lights` | Live state |
| `set_layout`, `get_layout`, Layout hash | actions, text sensor | | yes | `/var/lib/tsx/panel-layout.json` |

The Backlight number is the percent of the brightness slider on every family, with the scale of the overlay (`tsx-level.h`): a square for a backlight with more than 64 steps. `tsx-panelctl` maps it to the level of `tsx-idled` (`brightness-pct`, `get backlight-pct`). Before 0.3.4 the number of a kiosk panel had the raw backlight steps.

On a panel with a light sensor, the Backlight number and the Auto brightness switch show one state. A Backlight value is a manual level: it also turns Auto brightness off (`AUTO_BRIGHTNESS=off` in panel.conf, the same as the switch). Auto brightness on removes the manual level, and the backlight follows the light again. The slider of the overlay is a step on top of the automatic level and leaves the switch on. See [adaptive-brightness.md](adaptive-brightness.md#a-fixed-level-and-the-automatic-brightness).

A setting that Home Assistant changes goes through `tsx-config set` and `tsx-config apply`, so it stays after a reboot. The live states act at once, as the overlay does. The secrets and the settings of the system (the SSH key, the root password, the update source, the reinstall) are not entities. They stay on the setup page, behind its login ([setup.md](setup.md)).

## Sensor rate

Home Assistant stores each state that a panel sends. A sensor that the panel reads every second would add about 3000 states each hour for one sensor. So the sensors that change often send a state only under these rules. The numbers are in one place, `ha/voice/shim/tsx_panel/throttle.py`. `tsx-mqtt` has the same numbers in the variables `THR_*` at its top.

| Rule | Value |
|---|---|
| Interval | At most one state in 60 s for one sensor (`MIN_INTERVAL`) |
| Heartbeat | The last state again after 15 min with no change (`HEARTBEAT`), so Home Assistant sees that the panel is alive |
| CPU temperature | A new state only when it differs from the last state that went out by more than 1 °C (`CPU_TEMP_DEADBAND`). Home Assistant with imperial units shows 1 °C as 1.8 °F. |
| Illuminance | More than 5 lux and more than 10 % of the last state that went out (`ILLUMINANCE_DEADBAND`, `ILLUMINANCE_RELATIVE`) |
| Distance | More than 50 mm (`DISTANCE_DEADBAND`). A change between a distance and "no target" counts as a change. |

The comparison is with the last state that went out, not with the last reading, so a slow drift also goes out. A change that is held by the interval goes out when the interval ends, if the value is still beyond the deadband. A subscriber that asks for the states (Home Assistant after a connect) gets the readings at once.

These entities have no rate limit and stay fast: Presence (the binary sensor), Touched recently, the keys and the key events, Screen, Backlight, Volume (also after a change by a user), Update, Restart required, the switches, selects and numbers of the settings. The panel app sends only changes, with no timer, so its entities need no rate limit.

### Presence and distance

The `tsx-hw` of the board writes the kind of the presence sensor to `PRESENCE` in `hw.conf` (see [Presence sensor kind](layout.md#presence-sensor-kind)). The shim lists the entities like this:

| `PRESENCE` | Presence | Distance |
|---|---|---|
| `no`, missing key | no | no |
| `tof`, `yes` | yes | yes |
| `pir` | yes | no |

An entity needs `/run/tsx/presence.state` too. The object ids `presence` and `distance` and their keys do not change with the kind. `tsx-mqtt` follows the same rule, and clears the Distance discovery topic with `pir`.

`tests/test-shim-rate.sh` checks the rules and the numbers of the shim. `tests/mqtt-sensor-rate.sh` checks `tsx-mqtt`.

## Last boot

The sensor "Last boot" (object id `last_boot`, MQTT topic `last_boot/state`, device class `timestamp`, diagnostic) shows the time of the last boot in UTC, for example `2026-10-13T03:01:13+00:00`. It replaces the sensor "Uptime" (object id `uptime`), which changed every second. The entity id changes from `sensor.<device>_uptime` to `sensor.<device>_last_boot`. Home Assistant keeps the old entity as unavailable until you remove it from the entity list of the device. Use a template such as `now() - states('sensor.<device>_last_boot') | as_datetime` for the uptime.

The value is the wall clock minus `/proc/uptime`. The sensor keeps its value while a new value differs by less than 30 s (`BOOT_JITTER`), so the text does not change by a second between two reports. It changes at a reboot. It also changes once when the clock steps, because the panel has no RTC and NTP sets the clock after the boot. The panel app (`lastboot.h`) and `tsx-mqtt` follow the same rule. The tests are `tests/test-shim-rate.sh`, `tests/mqtt-sensor-rate.sh` and `tests/test-panel-app-lastboot.sh`.

## Dark mode

The switch "Dark mode" (object id `dark_mode`, icon `mdi:theme-light-dark`, MQTT topics `dark_mode/state` and `dark_mode/set`) is on a panel that runs the kiosk browser. A panel with the panel app has no browser and no switch. In MQTT, the payload is `ON` or `OFF`.

- A change sends `dark-mode on` or `dark-mode off` to `tsx-panelctl`. It saves `KIOSK_DARK` in `panel.conf` with `tsx-config set` and `tsx-config apply`.
- The browser reads the flags at its start. So `tsx-panelctl` restarts the kiosk service when the value changes. The page loads again, dark or light.
- `tsx-panelctl get dark-mode` reads the value from `/run/tsx/kiosk.conf`, else from `/etc/kiosk.conf`, else from the defaults file of `kiosk.conf`. The shim asks again only when one of the two files in `/run/tsx` and `/etc` changed.
- A value that Home Assistant sets shows at once. The shim and `tsx-mqtt` hold it for 10 seconds, as for the update settings.
- `tsx-mqtt` announces the switch only where `tsx-panelctl has dark-mode` is true. It clears an older discovery topic on other panels.

What the setting does in the browser is in [setup.md](setup.md) "Dark mode of the browser".

## Update entities

Five entities show and control the updates of the panel. They are the same on the kiosk panels (`tsx-esphome`, `tsx-voice` and `tsx-mqtt`) and on the panel app. [autoupdate.md](autoupdate.md) describes the modes and the update window.

| Entity | ESPHome object id | MQTT topic (below the base topic) | Icon |
|---|---|---|---|
| Update | `update` | `update/state`, `update/set` | `mdi:package-up` |
| Restart required | `restart_required` | `restart_required/state` | `mdi:restart-alert` |
| Restart | `reboot` on the kiosk panels, `restart` on the panel app | `restart/set` | `mdi:restart` |
| Update mode | `update_mode` | `update_mode/state`, `update_mode/set` | `mdi:update` |
| Automatic restart | `auto_restart` | `auto_restart/state`, `auto_restart/set` | `mdi:restart` |

- The Update entity shows the installed release, the latest release, the title and the release notes (a Markdown list of the packages). After an install that needs a restart, the title and the latest version say "restart required". See [autoupdate.md](autoupdate.md). Install runs `tsx-autoupdate now` through the command `update-install` of `tsx-panelctl`. It installs at once, in both modes.
- Restart required is on while installed packages wait for a restart. It reads the key `restart_required` of `/run/tsx/update-ha-state.json`. In MQTT, the payload is `ON` or `OFF`. Without that key, `tsx-mqtt` asks `tsx-panelctl get restart-required`.
- The Restart button sends the command `reboot` to `tsx-panelctl`. Its name is Restart. On a kiosk panel its object id stays `reboot`, because an object id must not change (see "Add an entity"). In MQTT, the button payload is `PRESS`.
- Update mode has the options `auto` and `manual`, in lower case. A selection sends `update-mode auto` or `update-mode manual`. `tsx-panelctl get update-mode` reads the value.
- Automatic restart sends `auto-restart on` or `auto-restart off`. `tsx-panelctl get auto-restart` reads the value. In MQTT, the payload is `ON` or `OFF`.
- The shim asks `tsx-panelctl` for these two values again only when `/etc/tsx/autoupdate.conf` or `/run/tsx/autoupdate.conf` changed (the inode, the size or the time). A poll with no change starts no process.
- The Volume value comes from the volume file of the Sendspin player (`/run/sendspin-cli/volume`) while it exists. The shim reads the file itself. Without the file, it asks `tsx-panelctl get volume` at each poll.

`tsx-panelctl` saves `UPDATE_MODE` and `UPDATE_AUTO_RESTART` with `tsx-config set` and `tsx-config apply`, so both settings stay after a restart. The setup page shows the same two settings. A value that Home Assistant sets shows at once. The shim and `tsx-mqtt` hold it for 10 seconds, until the state of `tsx-autoupdate` has the value. Without this hold, the next poll would show the old value for a moment.

The code is in `ha/voice/shim/tsx_panel/backend.py` (`get_update_mode`, `get_auto_restart`, `get_restart_required`) and `device.py`, and in `ha/usr/local/sbin/tsx-mqtt`. The tests are `tests/test-shim-update.sh`, `tests/test-shim-dark.sh`, `tests/test-esphome.sh` and `tests/mqtt-dry.sh`.

## Entity keys

Each entity has a fixed key. The key is the 32-bit FNV-1a hash of a fixed text:

| Entities | Text |
|---|---|
| The panel entities | `tsx:<object id>` |
| The LED bar actions | `tsx:action:<name>` |
| The satellite entities | `lva:<object id>` |

An entity has the same key with `VOICE` on or off. The order of the entities does not change a key. The optional entities (LED bar, sensors, the entities of plugins) do not change the keys of other entities. No key is below `0x10000`. When two texts give the same hash, the second entity gets the hash of `<text>#1`, and the log shows a warning. The code is `ha/voice/shim/tsx_panel/keys.py`.

### Add an entity

- To add an entity, give it a new object id.
- Do not change the object id of an existing entity. Its key then changes, and Home Assistant sees a new entity. The entity loses its settings in Home Assistant, for example its name and its area.
- Run `tests/test-shim-keys.sh`. The test fails when two known entities have the same key.

## LED bar entities

The device lists the LED bar light, its effects and its LED bar actions only while a USB LED bar with its application is attached. `tsx-panelctl has ledbar` gives the answer (see [LED bar](ledbar.md) "When Home Assistant shows the LED bar"). A bar in the bootloader has no light, so the device lists no LED bar entity then. `LEDBAR=no` in `hw.conf` keeps the entities away, also with a bar attached.

Home Assistant reads the entity list only when it connects. The API has no message for a changed list. So the device uses the same method as a device that restarts after a firmware change:

1. Each poll (once a second), the device reads `/run/tsx/ledbar.usb` and `/run/tsx/ledbar.fw`. It does the work of the next steps only when one of them changed and the entities would differ.
2. The device makes the light and the actions, or removes them. The keys do not change (see "Entity keys"), so a bar that comes back gets the same entities.
3. The device sends a `DisconnectRequest` to each client. The client library (aioesphomeapi) treats this as an expected disconnect. Home Assistant logs no error. The device closes the connection after 2 seconds if the client does not answer.
4. Home Assistant connects again after about 5 seconds. It reads the new list, adds the new entities and removes the entities that are gone from the entity registry.

The device information stays the same, so Home Assistant keeps the device. The other entities, the voice satellite and its media player come back with the new connection. A command in the 5 seconds between the two connections gets no answer.

A removed LED bar light loses the name, the area and the settings that you gave it in Home Assistant. A bar that comes back gets a light with the same unique id and the same key. A change of the bar firmware (for example from TSX-LEDBAR 0.1.2 to 0.1.3) changes the effects and the actions. It gives one reconnect too. A bar that goes to the bootloader and the removal of a bar in the bootloader give no reconnect, because the list stays without LED bar entities.

The light follows the rule of a Home Assistant light: a turn on without a value brings back the brightness and the color from before the turn off. `tsx-ledbar` keeps the last color that was not black (the `last` line of `/run/tsx/ledbar.state`). While the bar is off, the light reports this color and its brightness. A turn on with only the state then sets the bar to this color. A turn on with only a brightness keeps the color. A turn on with only a color keeps the brightness.

The state file stays when `tsx-esphome` or `tsx-voice` restarts, so the light also restores the color after a restart. After a reboot, or when the bar never had a color, the light keeps its own default color and brightness. The code is `ledbar_shown` in `device.py`.

The code is `sync_ledbar` in `ha/voice/shim/tsx_panel/device.py` and `ha/voice/shim/tsx_panel/reconnect.py`. Both services use it. `tsx-esphome` replaces `device.entities`. The voice satellite also changes `state.entities`, in the thread of the connections. The tests are `tests/test-shim-ledbar.sh` and `tests/test-esphome-ledbar.sh`.

## Plugins

A board can add entities and API messages to the device. The board package ships one Python file in `/usr/local/share/tsx/esphome.d`. A board with a part that has no shared code, for example a camera, ships the code for it there. Both services load the same files, so the device is the same with `VOICE` on or off. The code is `ha/voice/shim/tsx_panel/plugins.py`.

Each service loads each file once, when it starts. It loads the files in name order. A file with a name that starts with `_` or `.` is not a plugin.

### What a plugin file defines

Every name is optional. A missing name means "nothing to do".

| Name | Meaning |
|---|---|
| `entities(server, key_for)` | Returns a list of entities. Use the classes of `tsx_panel.entities`, or an `ESPHomeEntity` of your own. `key_for(object_id)` gives the fixed key of an entity. `key_for.action(name)` gives the key of a user-defined action. |
| `handle_message(conn, msg)` | Called for each API message of a client, after the Bluetooth proxy. Return `True` when the plugin took the message. Take only a message that no other code handles, for example the request for an entity type that only the plugin knows. To answer, call `conn.send_messages(msgs)`. |
| `connection_lost(conn)` | Called when a client connection closes. |

The service adds the entities to the entity list, after its own entities. Then it handles them like its own entities: the entity list, the state subscription and the commands. In each poll, it calls `poll()` of each plugin entity that has this method. An entity sends its state when its `_state` attribute changed. The classes `SensorEntity`, `TextSensorEntity` and `SwitchEntity` of `tsx_panel.entities` work this way.

A plugin can use `tsx_panel.entities`, `tsx_panel.hw` (the hardware facts of `hw.conf`) and `tsx_panel.keys`.

### Rules for a plugin

- Give each entity a new object id. An object id of the device, or of another plugin, gives the same key twice.
- Do not change the object id of an entity later. Its key changes, and Home Assistant sees a new entity (see "Entity keys").
- Import `tsx_panel` with absolute names, for example `from tsx_panel import hw`. The loader runs the file under the module name `tsx_esphome_plugin_<file name>`, so a relative import fails. The test `if __name__ == "__main__"` is false under the loader. A command line in the plugin file needs `PYTHONPATH` with the folder of `tsx_panel`.
- Keep `handle_message` short. It runs in the event loop of the service. Start a thread for slow work.
- Do not read `panel.conf`. The voice satellite runs as user `kiosk` and cannot read it. Use a file in `/run/tsx`, which `tsx-config apply` writes (see [Plugin folders](layout.md#plugin-folders)).

### Trust and errors

Root must own the folder and each file. The group and others must not be able to write them. The service does not load a file that fails this check, and it does not load a link. The voice satellite runs as user `kiosk`. A file that this user could write would run in every start of the satellite and, as root, in every start of `tsx-esphome`.

A file that does not load gives one log line, and the device starts without it. An error in a function of a plugin gives one log line with the details. The next errors of this function give one line each, without the details. The device keeps running, and the next plugin runs.

### Tests

The fake plugin of the made-up board is `tests/boards/fake/esphome.d/fakeent.py`. It has an entity for the entity list, a button and a text sensor with a state getter. It also handles an API message that no other code handles. `tests/test-shim-plugins.sh` loads it into both services with small stand-ins for the libraries. `tests/test-esphome.sh` loads it into both real services and connects with the client library of Home Assistant.

| Test hook | Meaning |
|---|---|
| `TSX_ESPHOME_PLUGIN_DIR` | The folder of the plugins. The default is `/usr/local/share/tsx/esphome.d`. |
| `TSX_PLUGIN_OWNER_UID` | The user id that must own the folder and the files. The default is 0. A test sets the id of its own user. |

