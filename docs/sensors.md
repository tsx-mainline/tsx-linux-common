# Sensor daemon

`tsx-sensors` maps the ambient light to the backlight level and reports presence. It is one program for the sensor kinds of all boards. It is a first version: no package holds it yet, and no board uses it.

The code is in `sensors/`. It is written in Rust and uses no external crate.

## Tasks

### Build it

1. Install Rust 1.96 or newer.
2. Run `cargo build --release --locked --manifest-path sensors/Cargo.toml`.
3. Copy `sensors/target/release/tsx-sensors` to `/usr/local/sbin`.
4. Copy `sensors/etc/init.d/tsx-sensors` to `/etc/init.d`.

For a static musl binary, set `RUSTFLAGS="-C target-feature=+crt-static"`.

### Use it on a board

1. Set the board values of [Settings](#settings) in `panel-board.conf`.
2. Add `tsx-sensors` to `TSX_CONFIG_RELOAD` in `board.sh`.
3. Stop the old light and presence services of the board.
4. Add `tsx-sensors` to the default runlevel.

### Calibrate a distance sensor

The front window can reflect the light of a time-of-flight sensor.

1. Remove all objects in front of the panel.
2. Run `tsx-sensors --calibrate-proximity`.

The command needs the attributes `in_distance_crosstalk` and `in_distance_crosstalk_calibrate` of the driver. It keeps the value in `/var/lib/tsx/NAME-crosstalk`, where `NAME` is the IIO name of the sensor. The daemon writes the value to the sensor at each start.

## Sensors

The daemon finds the sensors at run time.

| Part | Device |
|---|---|
| Light | The first IIO device with `in_illuminance_input` (lux), or with `in_illuminance_raw` (counts times `in_illuminance_scale`) |
| Distance | The first IIO device with `in_distance_raw` |
| Motion | The first input device with the switch `SW_FRONT_PROXIMITY` |

`/run/tsx/hw.conf` can turn a part off or select its kind:

| Key | Effect |
|---|---|
| `LIGHT=no` or `ALS=no` | No light sensor |
| `PRESENCE=no` | No presence sensor |
| `PRESENCE=tof` or `yes` | The distance sensor |
| `PRESENCE=pir` | The motion switch |
| No `PRESENCE` key | The distance sensor, else the motion switch |

A sensor that `hw.conf` names can show up after the start. The daemon then looks for it every 10 seconds.

`tsx-sensors --probe` exits 0 when the daemon has work to do. `tsx-sensors --parts` prints `PRESENCE=yes`, `pir` or `no` and `LIGHT=yes` or `no`. It does not read `hw.conf`, so the tool that writes `hw.conf` can use it.

`tsx-sensors --levels 0 20 300` prints the backlight level that the curve and the learned points give at each lux value.

## Files

| File | Contents |
|---|---|
| `/run/tsx/als.state` | `raw` (lux), `report` (lux with a dead band of 5 percent, at least 1 lux), `auto`, `scale`, `learned`, and `counts` for a raw sensor |
| `/run/tsx/als-level` | The backlight level for `tsx-idled`, only while automatic brightness is on |
| `/run/tsx/presence.state` | Distance sensor: `present`, `distance`, `wake`, `near_mm`, `hold_s`, `min_mm`. Motion switch: `present`, `wake`, `hold_s`, `motion` |
| `/run/tsx/sensors.ready` | Appears after the first pass |
| `/data/tsx/brightness-learn.json` | The learned points, see [Adaptive brightness](adaptive-brightness.md) |

When `AUTO_BRIGHTNESS` goes off while the screen is lit, the daemon writes the level on the glass to `/run/tsx/brightness` and removes `/run/tsx/brightness-offset`. So the brightness does not jump. A fixed level that is there already stays.

A presence event wakes the screen with `tsx-blank off` when `PRESENCE_WAKE` is on.

## Settings

The board layers are `/etc/tsx/als.conf`, the package defaults of `kiosk.conf`, `/etc/tsx/panel-board.conf` and `/etc/kiosk.conf`. A later file wins, so a value of the user wins over the board. The settings of `panel.conf` come in `/run/tsx/sensors.conf` and win over the board. `SIGHUP` reads all files again.

| Key | File | Default | Meaning |
|---|---|---|---|
| `AUTO_BRIGHTNESS` | `panel.conf` | `ALS_AUTO` | Automatic brightness on or off |
| `ALS_AUTO` | board | off | The value of a panel with no `AUTO_BRIGHTNESS` |
| `ALS_SCALE` | `panel.conf`, board | 1 | Lux = sensor lux times this |
| `ALS_CURVE` | board | none | Start curve as `lux:level` pairs, at least two |
| `BRIGHTNESS_NIGHT` | board | the lowest level | Level at 0 lux, without `ALS_CURVE` |
| `BRIGHTNESS_DAY` | board | the top level | Level at `AUTO_BRIGHTNESS_LUX`, without `ALS_CURVE` |
| `AUTO_BRIGHTNESS_LUX` | board | 500 | Without `ALS_CURVE` |
| `BACKLIGHT_MAX` | board | `max_brightness` of the device | Top level, never above `max_brightness` |
| `BACKLIGHT_MIN` | board | 3 percent of the top level | Lowest level |
| `AUTO_BRIGHTEN_S`, `AUTO_DARKEN_S` | board | 1.5, 5 | See [Adaptive brightness](adaptive-brightness.md) |
| `AUTO_BRIGHTEN_BAND`, `AUTO_DARKEN_BAND` | board | 0.06, 0.10 | The same |
| `BRIGHTNESS_LEARN` | board | on | `off` turns the learning off |
| `ALS_PERIOD_S` | board | 0.5 | Seconds between reads, never less than 1.1 times the integration time |
| `ALS_INTEGRATION_S` | board | 0 | Integration time to ask the sensor for. 0 leaves it as it is |
| `ALS_START_WAIT` | board | 0 | Number of 0 lux reads to ignore before the first value |
| `ALS_IIO_NAME`, `PRESENCE_IIO_NAME` | board | none | IIO name, when a board has more than one such device |
| `PRESENCE_INPUT_NAME` | board | none | Name of the input device of the motion switch |
| `PRESENCE_WINDOW_MM` | board | 0 | A distance below this is no target, for a sensor with no crosstalk value |
| `PRESENCE_WAKE` | `panel.conf` | on | Wake the screen |
| `PRESENCE_HOLD_S` | `panel.conf` | 30 | Seconds without a target or motion before "away" |
| `PRESENCE_DISTANCE_MM` | `panel.conf` | 1000 | Closer than this is near |
| `PRESENCE_MIN_MM` | `panel.conf` | `PRESENCE_WINDOW_MM`, or 0 with a crosstalk value | Closer than this is no target |

A board with a calibration for each unit can write `ALS_SCALE` and `PRESENCE_DISTANCE_MM` to `/run/tsx/sensor-unit.conf`. These values win over the defaults. The board files and `panel.conf` win over them.

The level moves only when the goal differs from it by more than 4 percent of the range between the lowest and the top level of the curve. On a range above 64 levels it must also differ by more than one level.

## Limits

The daemon does not do these jobs:

- It does not power USB ports, read the PoE class or report the health of the storage.
- It does not read the sensor calibration of a vendor. See `sensor-unit.conf` above.
- It has no spline curve. Between two points the level is a line in log lux.
- It does not ramp the backlight. `tsx-idled` ramps a change of the level. Set `ALS_WATCH=1` in `panel-board.conf`, so that `tsx-idled` applies it at once.
- It does not subtract the light of the own backlight and has no night limit. It logs a note when `ALS_BL_COMP` or `ALS_NIGHT_CAP` is set.

## Tests

`tests/sensors-curve-check.py` compares the learned curve with `tsx_brightness.py` on random curves and points. Change the rules of the curve in both files.

`tests/test-sensors.sh` runs `cargo test`, builds the daemon and runs it against a fake sysfs tree. `tests/run-all.sh --c` includes it. On a host with no Rust toolchain it prints `SKIPPED` and counts as passed. `TSX_SENSORS_BIN` selects a binary that is already built.
