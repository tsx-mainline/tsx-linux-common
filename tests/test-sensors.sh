#!/bin/bash
# Host test of tsx-sensors (docs/sensors.md). It runs "cargo test", builds the
# daemon and runs it against a fake sysfs tree. The test skips itself on a host
# with no Rust toolchain. No hardware.
#   TSX_SENSORS_BIN=FILE  test this binary. No cargo is needed.
#   CARGO_TARGET_DIR=DIR  keep the build (the default is a temporary folder).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
. tests/lib/rust.sh
BIN=${TSX_SENSORS_BIN:-}
if [ -z "$BIN" ]; then
	why=$(rust_ok) || {
		[ "${TSX_TEST_REQUIRE_RUST:-0}" != 1 ] || { echo "FAIL test-sensors: $why"; exit 1; }
		echo "SKIPPED test-sensors: $why"; exit 0
	}
fi
T=$(mktemp -d)
PID=
trap '[ -n "$PID" ] && kill "$PID" 2>/dev/null; rm -rf "$T"' EXIT
N=0 F=0
ok() { echo "  ok: $*"; N=$((N+1)); }
bad() { echo "  FAIL: $*"; F=$((F+1)); }

if [ -z "$BIN" ]; then
	export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-$T/target}
	echo "== cargo test =="
	cargo test --quiet --locked --offline --manifest-path sensors/Cargo.toml && ok "cargo test" || bad "cargo test"
	cargo build --quiet --release --locked --offline --manifest-path sensors/Cargo.toml || { bad "cargo build"; exit 1; }
	BIN=$CARGO_TARGET_DIR/release/tsx-sensors
fi

# ---- a fake panel --------------------------------------------------------
IIO=$T/iio RUN=$T/run STATE=$T/state BL=$T/bl
DIST=$IIO/iio:device0 LIGHT=$IIO/iio:device1
mkdir -p "$DIST" "$LIGHT" "$RUN" "$STATE" "$BL/dev" "$T/bin" "$T/defaults"
echo fake-distance > "$DIST/name"
echo 0.001 > "$DIST/in_distance_scale"
# an empty value reads as an error of the sensor: no target
: > "$DIST/in_distance_raw"
echo fake-light > "$LIGHT/name"
echo 120.5 > "$LIGHT/in_illuminance_input"
echo 0.8 > "$LIGHT/in_illuminance_integration_time"
echo 1400 > "$BL/dev/brightness"; echo 4095 > "$BL/dev/max_brightness"
printf 'BACKLIGHT_MAX=100\nBRIGHTNESS_DAY=50\nBRIGHTNESS_NIGHT=10\n' > "$T/defaults/kiosk.conf"
: > "$T/kiosk.conf"
board() { printf 'BACKLIGHT_MAX=4095\nBRIGHTNESS_DAY=2400\nBRIGHTNESS_NIGHT=600\nALS_INTEGRATION_S=0.1\nALS_PERIOD_S=0.2\nPRESENCE_WINDOW_MM=100\n' > "$T/panel-board.conf"; }
board
printf '#!/bin/sh\necho "tsx-blank $*" >> "%s/cmds.log"\n' "$T" > "$T/bin/tsx-blank"; chmod +x "$T/bin/tsx-blank"
: > "$T/cmds.log"
printf 'PRESENCE_HOLD_S="1"\n' > "$RUN/sensors.conf"
export TSX_RUN_DIR=$RUN TSX_STATE_DIR=$STATE TSX_KIOSK_CONF=$T/kiosk.conf TSX_DEFAULTS_DIR=$T/defaults TSX_PANEL_BOARD_CONF=$T/panel-board.conf \
	TSX_ALS_CONF=$T/als.conf TSX_IIO_DIR=$IIO TSX_SYS_INPUT=$T/input TSX_DEV_INPUT=$T/dev TSX_BACKLIGHT_DIR=$BL \
	TSX_BLANK=$T/bin/tsx-blank TSX_LEARN_FILE=$T/learn.json TSX_IDLED_STATE=$T/idled.state \
	TSX_LEARN_HOLD_S=0.6 TSX_LEARN_GRACE_S=1.5 TSX_SENSORS_TICK=0.05 TSX_SENSORS_RESCAN_S=0.2
unset TSX_SENSORS_CONF TSX_HW_CONF TSX_SENSOR_UNIT_CONF TSX_PRESENCE_FAKE

field() { sed -n "s/^$2 //p" "$1" 2>/dev/null | head -n 1; }
# wait_for SECONDS EXPRESSION: poll a shell expression
wait_for() { local i; for i in $(seq 1 $(($1 * 20))); do eval "$2" && return 0; sleep 0.05; done; return 1; }
p_present() { [ "$(field "$RUN/presence.state" present)" = "$1" ]; }
p_dist() { [ "$(field "$RUN/presence.state" distance)" = "$1" ]; }
woke() { grep -c '^tsx-blank off$' "$T/cmds.log" || true; }
level() { cat "$RUN/als-level" 2>/dev/null; }
lux() { field "$RUN/als.state" report; }
start() { "$BIN" 2>> "$T/log" & PID=$!; wait_for 5 'test -e "$RUN/sensors.ready"' || bad "no sensors.ready"; }
stop() { kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null; PID=; rm -f "$RUN/sensors.ready"; }
reload() { kill -HUP "$PID"; }

echo "== probe and parts =="
"$BIN" --probe && ok "probe: this panel has sensors" || bad "probe said no"
[ "$("$BIN" --parts | tr '\n' ' ')" = "PRESENCE=yes LIGHT=yes " ] && ok "parts: presence and light" || bad "parts: $("$BIN" --parts | tr '\n' ' ')"
"$BIN" --nonsense >/dev/null 2>&1; [ $? = 2 ] && ok "a wrong argument: exit 2" || bad "a wrong argument"

echo "== the learned curve against tsx_brightness.py =="
mkdir -p "$T/curve"
if out=$(python3 tests/sensors-curve-check.py "$BIN" "$T/curve" 2>&1); then ok "$out"; else bad "$out"; fi

echo "== crosstalk =="
echo 777 > "$DIST/in_distance_crosstalk"
out=$("$BIN" --calibrate-proximity 2>/dev/null)
[ "$out" = 777 ] && [ "$(cat "$STATE/fake-distance-crosstalk")" = 777 ] && [ "$(cat "$DIST/in_distance_crosstalk_calibrate")" = 0 ] &&
	ok "calibrate: prints and keeps the value" || bad "calibrate: '$out'"
echo 1234 > "$STATE/fake-distance-crosstalk"; echo 0 > "$DIST/in_distance_crosstalk"

start
[ "$(cat "$DIST/in_distance_crosstalk")" = 1234 ] && ok "start: the kept crosstalk goes to the sensor" || bad "crosstalk: $(cat "$DIST/in_distance_crosstalk")"
[ "$(cat "$LIGHT/in_illuminance_integration_time")" = 0.100000 ] && ok "start: the short integration time of the board" || bad "integration time: $(cat "$LIGHT/in_illuminance_integration_time")"

echo "== presence =="
p_present off && p_dist none && [ "$(field "$RUN/presence.state" min_mm)" = 0 ] && ok "no target: away, distance none, no minimum with crosstalk" || bad "start: $(tr '\n' ' ' < "$RUN/presence.state")"
[ "$(cut -d' ' -f1 "$RUN/presence.state" | tr '\n' ' ')" = "present distance wake near_mm hold_s min_mm " ] && ok "the lines of presence.state" || bad "lines: $(tr '\n' ' ' < "$RUN/presence.state")"
echo 1800 > "$DIST/in_distance_raw"; sleep 0.5
p_present off && ok "a target at 1800 mm is not near" || bad "near at 1800 mm"
echo 600 > "$DIST/in_distance_raw"
wait_for 3 'p_present on' && wait_for 3 'p_dist 600' && ok "a target at 600 mm: near, distance 600" || bad "no near at 600 mm"
wait_for 2 'test "$(woke)" = 1' && ok "near woke the screen once" || bad "wake calls: $(woke)"
sleep 0.4; [ "$(woke)" = 1 ] && ok "no second wake while it stays near" || bad "wake repeated: $(woke)"
echo 610 > "$DIST/in_distance_raw"; sleep 1.3
p_dist 600 && ok "a 10 mm change is not reported" || bad "jitter reported"
echo 700 > "$DIST/in_distance_raw"
wait_for 4 'p_dist 700' && ok "a 100 mm change is reported" || bad "distance 700 missing"
: > "$DIST/in_distance_raw"
wait_for 4 'p_dist none' && ok "a read error: distance none" || bad "distance after the error"
wait_for 5 'p_present off' && ok "away after the hold time" || bad "never away"
printf 'PRESENCE_WAKE="off"\nPRESENCE_DISTANCE_MM="300"\nPRESENCE_HOLD_S="1"\n' > "$RUN/sensors.conf"; reload
wait_for 3 'test "$(field "$RUN/presence.state" near_mm)" = 300' && ok "HUP: the new distance applies" || bad "near_mm after HUP"
w0=$(woke)
echo 250 > "$DIST/in_distance_raw"
wait_for 3 'p_present on' && sleep 0.3 && [ "$(woke)" = "$w0" ] && ok "PRESENCE_WAKE=off: near, no wake" || bad "wake off: $(woke)"
: > "$DIST/in_distance_raw"
wait_for 5 'p_present off' || bad "never away after the reload"

echo "== ambient light =="
wait_for 3 'test "$(lux)" = 120.5' && ok "lux 120.5 reported" || bad "als.state: $(tr '\n' ' ' < "$RUN/als.state")"
[ "$(cut -d' ' -f1 "$RUN/als.state" | tr '\n' ' ')" = "raw report auto scale learned " ] && ok "the lines of als.state" || bad "lines: $(tr '\n' ' ' < "$RUN/als.state")"
[ "$(field "$RUN/als.state" auto)" = off ] && [ ! -e "$RUN/als-level" ] && ok "auto brightness off: no als-level" || bad "als-level without AUTO_BRIGHTNESS"
echo 123 > "$LIGHT/in_illuminance_input"; sleep 0.6
[ "$(lux)" = 120.5 ] && ok "a 2 percent change is not reported" || bad "lux jitter reported"
echo 300 > "$LIGHT/in_illuminance_input"
wait_for 3 'test "$(lux)" = 300.0' && ok "300 lux reported" || bad "lux 300: $(lux)"
panelctl() { TSX_BOARD_CONF=$PWD/tests/boards/fake/board.sh busybox sh base/usr/local/sbin/tsx-panelctl "$@" 2>/dev/null; }
if command -v busybox >/dev/null 2>&1; then
	[ "$(panelctl get lux)" = 300.0 ] && [ "$(panelctl get als-auto)" = off ] && [ "$(panelctl get presence)" = off ] &&
		ok "tsx-panelctl reads the state files" || bad "tsx-panelctl: lux '$(panelctl get lux)' presence '$(panelctl get presence)'"
fi

echo "== automatic backlight =="
printf 'PRESENCE_WAKE="off"\nAUTO_BRIGHTNESS="on"\n' > "$RUN/sensors.conf"; reload
wait_for 3 'test -s "$RUN/als-level"' && ok "AUTO_BRIGHTNESS on: als-level written" || bad "no als-level"
lv=$(level)
[ "$lv" -gt 600 ] && [ "$lv" -lt 2400 ] && ok "300 lux: level $lv, between night and day" || bad "level $lv"
printf 'AUTO_BRIGHTEN_S=0.6\nAUTO_DARKEN_S=1.5\n' >> "$T/panel-board.conf"; reload; sleep 0.8
now_ms() { local t=${EPOCHREALTIME/[.,]/}; echo $((t / 1000)); }
# change_ms OLD: milliseconds until als-level differs from OLD (5000 = never)
change_ms() { local t0 i; t0=$(now_ms); for i in $(seq 1 200); do [ "$(level)" != "$1" ] && { echo $(( $(now_ms) - t0 )); return; }; sleep 0.025; done; echo 5000; }
echo 20 > "$LIGHT/in_illuminance_input"; sleep 3.5
dim=$(level)
echo 100000 > "$LIGHT/in_illuminance_input"
up=$(change_ms "$dim"); sleep 0.3
[ "$(level)" = 2400 ] && [ "$up" -ge 400 ] && [ "$up" -le 1400 ] && ok "brighter: the day level in one jump after $up ms (0.6 s set)" || bad "brighter: $(level) after $up ms"
echo 0 > "$LIGHT/in_illuminance_input"
down=$(change_ms 2400); sleep 0.3
[ "$(level)" = 600 ] && [ "$down" -ge 1000 ] && [ "$down" -le 2600 ] && ok "darker: the night level in one jump after $down ms (1.5 s set)" || bad "darker: $(level) after $down ms"
echo 100000 > "$LIGHT/in_illuminance_input"; sleep 1.5
echo 0 > "$LIGHT/in_illuminance_input"; sleep 0.6
echo 100000 > "$LIGHT/in_illuminance_input"; sleep 2
[ "$(level)" = 2400 ] && ok "a shadow of 0.6 s does not move the level" || bad "level moved: $(level)"

printf 'BRIGHTNESS_DAY=2000\n' > "$T/kiosk.conf"; reload
wait_for 5 'test "$(level)" = 2000' && ok "kiosk.conf of the user wins over the board file" || bad "user layer: $(level)"
: > "$T/kiosk.conf"; reload

echo "== the learning curve =="
board; reload; sleep 0.3
stop
[ ! -e "$RUN/als-level" ] && ok "stop: als-level removed" || bad "als-level left after stop"
echo -594 > "$RUN/brightness-offset"; touch -d "@$(($(date +%s) - 3600))" "$RUN/brightness-offset"
echo "on 1196" > "$T/idled.state"
printf 'level 602\nbase 602\noffset -594\noverride 0\n' > "$RUN/brightness.state"; echo 602 > "$BL/dev/brightness"
start
sleep 3
[ "$(field "$RUN/als.state" learned)" = 0 ] && [ ! -e "$T/learn.json" ] && ok "an offset from before the start: no point" || bad "learned an old offset"
echo "on 2400" > "$T/idled.state"; echo 1400 > "$BL/dev/brightness"
printf 'level 1400\nbase 2400\noffset -1000\noverride 0\n' > "$RUN/brightness.state"
reload; sleep 0.3
echo -1000 > "$RUN/brightness-offset"
wait_for 6 'test "$(level)" = 1400' && ok "a held offset right after a reload: the curve gives 1400 at this light" || bad "learned level: $(level)"
wait_for 3 'test ! -e "$RUN/brightness-offset"' && ok "the offset goes back to 0" || bad "offset left"
wait_for 3 'test "$(field "$RUN/als.state" learned)" = 1' && grep -q '"version": 1' "$T/learn.json" && ok "one point, saved in the file" || bad "learned: $(field "$RUN/als.state" learned)"
stop; start
wait_for 3 'test "$(level)" = 1400' && ok "a restart loads the point" || bad "after a restart: $(level)"
touch "$RUN/brightness-learn.reset"
wait_for 4 'test "$(level)" = 2400' && [ ! -e "$T/learn.json" ] && [ ! -e "$RUN/brightness-learn.reset" ] && ok "the reset flag removes the points" || bad "reset: $(level)"
sleep 1.5
echo blank > "$T/idled.state"
echo -1000 > "$RUN/brightness-offset"; sleep 1.5
[ "$(field "$RUN/als.state" learned)" = 0 ] && ok "a blank screen does not learn" || bad "learned while blank"
rm -f "$RUN/brightness-offset"
echo "on 1400" > "$T/idled.state"
printf 'level 1400\nbase 2400\noffset -1000\noverride 0\n' > "$RUN/brightness.state"; echo -1000 > "$RUN/brightness-offset"
: > "$RUN/sensors.conf"; reload
wait_for 3 'test "$(cat "$RUN/brightness" 2>/dev/null)" = 1400' && [ ! -e "$RUN/brightness-offset" ] && ok "auto goes off: the level on the glass stays as a fixed level" || bad "fixed level: $(cat "$RUN/brightness" 2>&1)"
wait_for 3 'test ! -e "$RUN/als-level"' && [ "$(field "$RUN/als.state" auto)" = off ] && ok "no AUTO_BRIGHTNESS: als-level removed" || bad "als-level left"

printf 'AUTO_BRIGHTNESS="on"\n' > "$RUN/sensors.conf"; reload; wait_for 3 'test -s "$RUN/als-level"'
echo 900 > "$RUN/brightness"; : > "$RUN/sensors.conf"; reload
wait_for 3 'test ! -e "$RUN/als-level"' && [ "$(cat "$RUN/brightness")" = 900 ] && ok "a fixed level that is there already wins" || bad "fixed level: $(cat "$RUN/brightness")"
rm -f "$RUN/brightness"

echo "== board and unit values =="
printf 'ALS_AUTO=1\nALS_CURVE="0:3 300:17 3000:23"\nBACKLIGHT_MAX=23\n' > "$T/als.conf"
printf 'ALS_PERIOD_S=0.2\n' > "$T/panel-board.conf"; : > "$T/defaults/kiosk.conf"
printf 'ALS_SCALE="16"\nPRESENCE_DISTANCE_MM="914"\n' > "$RUN/sensor-unit.conf"
echo 0 > "$DIST/in_distance_crosstalk"; echo 18.75 > "$LIGHT/in_illuminance_input"
printf 'PRESENCE_WAKE="off"\n' > "$RUN/sensors.conf"; reload
wait_for 5 'test "$(lux)" = 300.0' && [ "$(field "$RUN/als.state" scale)" = 16.00 ] && ok "the light factor of the unit" || bad "unit scale: $(lux)"
[ "$(field "$RUN/presence.state" near_mm)" = 914 ] && ok "the distance of the unit: 914 mm" || bad "near_mm: $(field "$RUN/presence.state" near_mm)"
wait_for 5 'test "$(level)" = 17' && ok "ALS_AUTO and ALS_CURVE of als.conf: step 17 at 300 lux" || bad "curve level: $(level)"
printf 'PRESENCE_WINDOW_MM=100\n' >> "$T/panel-board.conf"; reload
wait_for 3 'test "$(field "$RUN/presence.state" min_mm)" = 100' && ok "no crosstalk value: PRESENCE_WINDOW_MM applies" || bad "window: $(field "$RUN/presence.state" min_mm)"
printf 'ALS_SCALE="2"\nPRESENCE_MIN_MM="50"\nPRESENCE_DISTANCE_MM="400"\n' > "$RUN/sensors.conf"; reload
wait_for 3 'test "$(lux)" = 37.5' && [ "$(field "$RUN/presence.state" near_mm)" = 400 ] && [ "$(field "$RUN/presence.state" min_mm)" = 50 ] &&
	ok "panel.conf wins over the board and the unit" || bad "overrides: $(lux) $(tr '\n' ' ' < "$RUN/presence.state")"
stop
grep -q panicked "$T/log" && bad "a panic in the log" || ok "no panic in the log"

echo "== a motion switch, and a raw light sensor =="
rm -rf "$IIO" "$RUN" "$T/als.conf" "$T/learn.json"; mkdir -p "$IIO/iio:device0" "$RUN"; : > "$T/cmds.log"
echo fake-raw > "$IIO/iio:device0/name"; echo 58 > "$IIO/iio:device0/in_illuminance_raw"; echo 0.5 > "$IIO/iio:device0/in_illuminance_scale"
mkdir -p "$T/input/input0/capabilities" "$T/input/input0/event3"
echo keys > "$T/input/input0/name"; echo 800 > "$T/input/input0/capabilities/sw"
printf 'ALS_SCALE=4\n' > "$T/panel-board.conf"
printf 'PRESENCE_HOLD_S="1"\n' > "$RUN/sensors.conf"
[ "$("$BIN" --parts | tr '\n' ' ')" = "PRESENCE=pir LIGHT=yes " ] && ok "parts: a motion switch is pir" || bad "parts: $("$BIN" --parts | tr '\n' ' ')"
echo 0 > "$T/pir"
TSX_PRESENCE_FAKE=$T/pir start
wait_for 3 'test "$(lux)" = 116.0' && [ "$(field "$RUN/als.state" counts)" = 58 ] && ok "raw counts x scale x ALS_SCALE" || bad "raw: $(tr '\n' ' ' < "$RUN/als.state")"
[ "$(tr '\n' ' ' < "$RUN/presence.state")" = "present off wake on hold_s 1 motion off " ] && ok "no motion: the lines of a motion sensor" || bad "pir: $(tr '\n' ' ' < "$RUN/presence.state")"
echo 1 > "$T/pir"
wait_for 3 'p_present on' && wait_for 2 'test "$(woke)" = 1' && ok "motion: present, one wake" || bad "motion: $(woke)"
echo 0 > "$T/pir"; sleep 0.4
p_present on && ok "present during the hold" || bad "no hold"
wait_for 3 'p_present off' && ok "away after the hold" || bad "never away"
stop

echo "== a panel with none of it =="
E=$T/empty; mkdir -p "$E/iio" "$E/run"
env TSX_RUN_DIR=$E/run TSX_IIO_DIR=$E/iio TSX_SYS_INPUT=$E/input "$BIN" --probe && bad "probe found something" || ok "probe: nothing here"
env TSX_RUN_DIR=$E/run TSX_IIO_DIR=$E/iio TSX_SYS_INPUT=$E/input timeout 5 "$BIN" 2>/dev/null && ok "no sensors: exit 0" || bad "no sensors: exit $?"
[ "$(ls "$E/run")" = sensors.ready ] && ok "no state file for a missing sensor" || bad "files: $(ls "$E/run")"
printf 'LIGHT=yes\n' > "$E/run/hw.conf"; rm -f "$E/run/sensors.ready"
env TSX_RUN_DIR=$E/run TSX_IIO_DIR=$E/iio TSX_SYS_INPUT=$E/input "$BIN" 2>> "$T/log" &
PID=$!
wait_for 3 'test -e "$E/run/sensors.ready"'; sleep 0.3
mkdir -p "$E/iio/iio:device0"; echo 7 > "$E/iio/iio:device0/in_illuminance_input"
wait_for 3 'test "$(field "$E/run/als.state" report)" = 28.0' && ok "a sensor that hw.conf names and that comes late" || bad "late sensor"
kill "$PID"; wait "$PID" 2>/dev/null; PID=
printf 'PRESENCE=no\nLIGHT=no\n' > "$E/run/hw.conf"
env TSX_RUN_DIR=$E/run TSX_IIO_DIR=$E/iio TSX_SYS_INPUT=$E/input "$BIN" --probe && bad "hw.conf no: probe said yes" || ok "hw.conf says no: the sensors stay off"

echo "== $N ok, $F failed =="
if [ $F = 0 ]; then echo "PASS test-sensors"; else echo "FAIL test-sensors"; fi
exit $F
