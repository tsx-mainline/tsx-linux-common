# Adaptive brightness

The automatic brightness maps the ambient light to a backlight level. The panel learns from manual changes. When the user holds a new level for a while, the panel keeps that level for that light.

The daemon reads `kiosk.conf` in layers: the defaults, `panel-board.conf`, then `/etc/kiosk.conf`. A later layer wins. See [Settings files](layout.md#settings-files).

The code is `base/usr/local/lib/tsx/tsx_brightness.py`.

## Tasks

### Make the panel forget the learned levels

Use one of these:

1. Run `tsx-panelctl send brightness-learn-reset`.
2. Or select "Forget the learned brightness" on the setup page.

Both remove `/data/tsx/brightness-learn.json` and set the flag `/run/tsx/brightness-learn.reset`. The daemon drops the points and goes back to the start curve.

### Turn the learning off

1. Add `BRIGHTNESS_LEARN=off` to `/etc/kiosk.conf`. This user file holds only your changes.
2. Restart the daemon.

The curve then stays fixed.

## How the curve works

x is `log10(1 + lux)`. The start curve is a list of points (lux, level). Between two points the level is a line in x, or the spline of Android 9 (see "The start curve of a board"). Before the first point and after the last point the level is flat.

1. The start curve comes from the board. A board can give it as `ALS_CURVE` (`lux:level` pairs): the xx60 in `als.conf`, the UC-P10 in `panel-board.conf`. Without `ALS_CURVE` the start curve has 5 points from `BRIGHTNESS_NIGHT` at 0 lux to `BRIGHTNESS_DAY` at `AUTO_BRIGHTNESS_LUX`, as a line in x.
2. A manual change is an offset from the slider (`brightness-offset`). The program makes a user point when all of these are true:
    - Automatic brightness is on and the screen is lit.
    - The offset stays the same for `HOLD_S` (8 seconds).
    - `tsx-idled` uses the same offset (`brightness.state`).
    - The light stays inside a range of 0.15 in x (`STEADY_BAND`) during the hold.
    - The daemon has run for at least 20 seconds.
3. A new offset during the hold restarts the hold. A fixed level from Home Assistant (`brightness`) never teaches the curve.
4. The user point is the level on the glass (`level` in `brightness.state`) at the held light.
5. The new point replaces the points within 12 percent of the x range (`MERGE_DIST`). It also removes every older point that disagrees with it: an older point where the start curve is lower but the user level is higher, where the start curve is higher but the user level is lower, or where the start curve has the same level, within 1 percent (`SAME_LEVEL`: a flat part of the start curve has one level).
6. The daemon takes the new level at once and removes the offset file. The slider shows the same level with an offset of 0.

A change of the light alone never makes a point and never removes one.

### How a user point moves the curve

A user point moves the curve up or down around it and keeps the shape of the start curve. It does not cut the curve flat.

1. Each user point has a ratio: r = ln(user level / start level), at its start level. The learned level is start level x e^r. This is the gamma idea of Android 9: the change is a factor, so the dim end stays dimmer than the bright end.
2. r is a function of the start level, not of the light. Between two user points r changes as a line in ln(start level). The start curve never goes down and the points never disagree (step 5 above), so the learned curve never goes down when the light goes up.
3. Beyond the outer points r fades to 0. The fade ends at three times the distance of step 5 (`SPREAD`), as in the light. A dark-room point does not change the bright end, and a bright-room point does not change a very dark room more than needed.
4. On the side where the fade flattens the curve (below a point that is darker than the start curve, above a point that is brighter), the fade is longer when it must be: the curve keeps at least half of the slope of the start curve, in log level (`MIN_SLOPE`). On the other side the fade is at least `MIN_FADE` (0.1 in ln level), so the level has no step.
5. The levels stay between `BACKLIGHT_MIN` and the top level.

The old rule (until 2026-11-21) moved only the start points near the new point and then pulled every point on the darker side down to its level. On unit 2 one bright-room point (758 lux, level 73 of 240) so made the curve flat from 0 to 758 lux: a room at 8 lux stayed at 73. With the new rule and the same start curve, 8 lux gives 50. With the stock curve of the UC-P10 it gives 34 (the stock level there is 48).

Android 9 keeps one user point only. It sets a gamma for the whole curve from that point (at most 3, a simpler rule near the ends), adds the point and cuts the neighbours to a lux ratio. With the unit-2 point on the stock curve, Android gives the floor 16 up to 8 lux and the level of the point from 37 lux up. This code keeps up to 12 points, and the change of each fades with the distance.

## A fixed level and the automatic brightness

A fixed level and the automatic brightness never apply together. The "auto" line of `/run/tsx/als.state` (the Home Assistant switch "Auto brightness" and the overlay toggle) always tells which one is in charge. The code is in `tsx-panelctl`, `tsx-config` and `tsx-buttons`, for every family.

1. A fixed level (`brightness N`, `brightness-pct P`: the Home Assistant number "Backlight", MQTT, the brightness slider on the setup page) writes `/run/tsx/brightness`. On a panel with a light sensor, while the automatic brightness is on, it also removes the offset and runs `tsx-als auto off`. So panel.conf has `AUTO_BRIGHTNESS=off`, as after the switch. The setup page waits for that change and keeps its form (the select then shows Off).
2. `als auto on` (the switch, the overlay toggle) runs `tsx-als auto on`, then removes `/run/tsx/brightness` and `/run/tsx/brightness-offset`. The level is the curve value again. An old offset was set against the other base level and is not kept. It would also become a learned point after `HOLD_S`.
3. The key actions of `tsx-buttons` do the same: `brightness N` is a fixed level (it runs `tsx-als auto off`), and `brightness auto` removes the fixed level and the offset and runs `tsx-als auto on`.
4. `tsx-config apply` removes the fixed level and the offset when `AUTO_BRIGHTNESS` goes from `off` to `on` or to the default (the setup page, `tsx-config set` by hand).
5. The offset (`brightness-offset`: the overlay slider, the key strip) is a step on top of the automatic level. It does not change the switch.
6. `tsx-als auto off` keeps the fixed level that is there. After a reboot `/run/tsx/brightness` is gone. With `AUTO_BRIGHTNESS=off` the level is then the day/night level.

The `tsx-als` of the xx60 already did 2 and 4 itself, and froze the level on the glass at `auto off`. The `tsx-als` of the UC-P10 and the xx70 only changes `AUTO_BRIGHTNESS`.

## The start curve of a board

`ALS_CURVE` holds `lux:level` pairs, separated by spaces, for example `ALS_CURVE="0:3 5:5 20:8 80:12"`. The lux is the lux of the daemon (after the scale of the board). The function `parse_curve` reads it. It skips a pair that does not parse.

`ALS_CURVE_SPLINE=on` (the UC-P10 sets it) makes the level between two points follow the interpolation of the Android 9 automatic brightness: `SimpleMappingStrategy` builds `android.util.Spline.createSpline` over the lux and the levels. For levels that never go down, that is a monotone cubic Hermite spline in lux (Fritsch-Carlson): the tangent at a point is the mean of the two secants (the secant at the ends), it is 0 at both ends of a flat part, and it is cut so that `hypot(a, b) <= 3`. For levels that go down it is linear in lux. The class `AndroidSpline` does this. It computes in 64-bit floats, and Android in 32-bit floats. The difference is far below one level. Android rounds the result to a whole level, and so does the daemon.

A UC-P10 with an older `tsx_brightness.py` (no `AndroidSpline`) uses a line in x between the same points, and its log says so. At the stock points the levels are the same.

The UC-P10 start curve is the factory calibration of its stock Android 9 (framework-res `config_autoBrightnessLevels` and `config_autoBrightnessLcdBacklightValues`, the same in all stock versions that were checked). Android puts the first backlight value at 0 lux:

| lux | 0 | 2 | 4 | 8 | 12 | 14 | 21 | 28 | 30 | 37 | 120 | 123 | 181 | 350 | 758 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| level | 16 (stock 10) | 34 | 48 | 48 | 48 | 77 | 106 | 133 | 141 | 164 | 193 | 194 | 225 | 255 | 255 |

The stock 10 at 0 lux is below `BACKLIGHT_MIN` (16), so the floor holds.

## Response to the light

The level follows the light with two hold times and two bands. The bands are in x.

1. The held light moves up when every reading of the last `AUTO_BRIGHTEN_S` seconds is more than `AUTO_BRIGHTEN_BAND` above it. It then takes the lowest of those readings.
2. The held light moves down when every reading of the last `AUTO_DARKEN_S` seconds is more than `AUTO_DARKEN_BAND` below it. It then takes the highest of those readings.
3. A flash or a shadow that is shorter than the time changes nothing. Noise inside the band changes nothing.
4. The level takes the curve value of the held light in one step. `tsx-idled` ramps the change.

The darken band is wider than the brighten band, so the level does not hunt around a step of the curve. A light service in shell reads the sensor at fixed intervals. For example, `tsx-als` of the xx60 reads the light every 0.8 seconds, the output period of its sensor.

## Settings

| Key | File | Default | Meaning |
|---|---|---|---|
| `BRIGHTNESS_LEARN` | `kiosk.conf` | `on` | `off` turns the learning off |
| `BRIGHTNESS_NIGHT` | board | board value | Level at 0 lux in the start curve |
| `BRIGHTNESS_DAY` | board | board value | Level at `AUTO_BRIGHTNESS_LUX` in the start curve |
| `BACKLIGHT_MIN` | board | 3 percent of `max_brightness`, at least 1 | Lowest lit level |
| `BACKLIGHT_MAX` | board | see "Numbers from the board" | Top level |
| `ALS_CURVE` | `als.conf` of the board (xx60), `panel-board.conf` (UC-P10) | see "Numbers from the board" | Start curve, as `lux:level` pairs |
| `ALS_CURVE_SPLINE` | `panel-board.conf` (UC-P10) | `off` | `on`: the Android 9 spline between the points of `ALS_CURVE` |
| `AUTO_BRIGHTNESS_LUX` | board | 500 | Light where the log curve reaches the top level, when the board gives no `ALS_CURVE` |
| `AUTO_BRIGHTEN_S` | `panel-board.conf` | 1.5 | Seconds that the light must stay brighter |
| `AUTO_BRIGHTEN_BAND` | `panel-board.conf` | 0.06 | Change in x that counts as brighter |
| `AUTO_DARKEN_S` | `panel-board.conf` | 5 | Seconds that the light must stay darker |
| `AUTO_DARKEN_BAND` | `panel-board.conf` | 0.10 | Change in x that counts as darker |
| `RAMP_SLIDER_MS` | `kiosk.conf` | 400 | Ramp time for a slider change. 0 is a jump |
| `RAMP_AUTO_MS` | `kiosk.conf` | 1000 | Ramp time for the ambient light, the schedule and a reload. 0 is a jump |
| `RAMP_AUTO_STEP_MS` | `kiosk.conf` | 0 | Above 0: the `RAMP_AUTO_MS` ramp moves one level each time this number of milliseconds passes. For a backlight with few levels |

| Constant | Value | Meaning |
|---|---|---|
| `HOLD_S` | 8 s | Time that an offset must stay the same |
| `MERGE_DIST` | 0.12 | A new point replaces the points within this share of the x range |
| `SPREAD` | 3 | The change of a point fades out within `SPREAD` times `MERGE_DIST` of the x range |
| `MIN_SLOPE` | 0.5 | Where the fade flattens the curve, it keeps this share of the slope of the start curve (log level) |
| `MIN_FADE` | 0.1 | The shortest fade, in ln level |
| `SAME_LEVEL` | 0.01 | Start levels closer than this in ln level (1 percent) count as one level |
| `MAX_POINTS` | 12 | User points kept. The oldest goes first |
| `STEADY_BAND` | 0.15 | Range of the light in x allowed during the hold |
| `GRACE_S` | 20 s | No learning in the first seconds after the daemon starts |

## Storage

The user points are in `/data/tsx/brightness-learn.json`: the lux, the level as a share of the top level, and the time. The file has at most 12 rows. It stays after a reboot and after a reinstall that keeps `/data`. The program rebuilds the curve from the start curve and the user points, in the order of their time, with the rules of a new point (an older point that a newer one disagrees with goes). The format (version 1) did not change in 2026-11: old files load.

The file also has a `basis`: `top`, the top level that `frac` is a share of, and `scale`, the lux scale of the daemon when it saved (`Curve.scale`; the UC-P10 sets its `ALS_SCALE`). Older readers ignore the key. When the scale of the file and the scale of the daemon differ (the user changed `ALS_SCALE`), the program converts the lux of each point, so the point stays at the same light, and saves the file again.

A daemon can give a `legacy` basis for files that have no scale in their basis (written before the basis existed). Then the level of each point is kept (`frac` x the top of that basis) and the lux is converted from the legacy scale. The program saves the file at once with the new basis, so the conversion runs once. The UC-P10 `uc-pxx-als` gives top = the top of its old log curve (`BRIGHTNESS_DAY`, 240) and scale = the `ALS_SCALE` of `panel.conf` when it is set, else 1 (the board value before 2026-11-21). So:

- unit 2 (`ALS_SCALE=4` set by hand before it learned): the points stay at their lux and keep their levels (73 and 16);
- a unit that learned at the old default scale 1: each point moves to 4 x its lux (the same light in the new "stock lux") and keeps its level.

## Where it runs

The table gives the xx60 as an example. Another board can run its own daemon with the classes of `tsx_brightness.py`.

| Family | Daemon | How the curve reaches the backlight |
|---|---|---|
| xx60 | `tsx-als` (shell) starts `tsx_brightness.py als-daemon` | The daemon writes the whole curve to `/run/tsx/als-curve`. `tsx-als` uses it in place of `ALS_CURVE` and takes the new level at once. The file has the start points, the user points and, where the user points change the curve, 4 more points between two of them |
| UC-P10 | `uc-pxx-als` (Python) | It uses the classes directly and writes `/run/tsx/als-level` |

The program rounds the curve value to a whole step. The hysteresis of `tsx-als` (a light change of 25 percent and a hold time) and the hysteresis band of the sensor daemon of a board stop the level from flipping between two steps.

## Numbers from the board

The code has no curve and no top level of its own. The daemon `als-daemon` takes them from the board:

1. The top level is `BACKLIGHT_MAX` of `panel-board.conf` (or `kiosk.conf`), but not above `max_brightness` of the backlight device. Without `BACKLIGHT_MAX`, it is the `max` line of `brightness.state`, then `max_brightness` of the device, then 31.
2. The lowest level is `BACKLIGHT_MIN`, else the `min` line of `brightness.state`, else 3 percent of the top level (at least 1).
3. The start curve is `ALS_CURVE` of `als.conf`. Without it, the daemon uses `log_ramp`: a line in x from the lowest level at 0 lux to the top level at `AUTO_BRIGHTNESS_LUX` (default 500 lux).

The daemon writes one line to its log when it uses the log ramp.

## Slider scale and ramp

- On a range of more than 64 levels, the slider position maps to the level with a square: level = min + (max - min) x position squared. The dark end has finer steps. On a range of 64 levels or less the scale is linear (for example the 24 steps of the xx60). The percent label under the slider is the level as a percent of the top level. The code is `kiosk/src/tsx-level.h`.
- `tsx-idled`, `tsx-overlay`, `tsx-panelctl` and `tsx-als` use `BACKLIGHT_MIN`. A blank screen has the backlight at 0, below `BACKLIGHT_MIN`. `tsx-idled` writes the value as `min` in `brightness.state`.
- `tsx-idled` ramps a change of the level. The ramp is even in the scale of the slider. The start and the wake from blank set the level at once. While the level is steady, `tsx-idled` has no ramp timer.
