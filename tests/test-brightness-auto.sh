#!/bin/bash
# A fixed level and the automatic brightness, end to end: the real tsx-idled
# (gcc) and the real tsx-panelctl daemon (busybox sh), with a light service
# that acts like a board daemon (for example the UC-P10, the xx70): "tsx-als auto on|off"
# saves AUTO_BRIGHTNESS (here a file), and the daemon then writes "auto
# on|off" to als.state and writes or removes als-level.
# The check of every step: the Home Assistant switch "Auto brightness" (get
# als-auto) shows what the glass shows. Auto on = no fixed level, and the
# backlight is the light level plus the offset. Auto off = no light level.
# TSX_TEST_PANELCTL=FILE runs another tsx-panelctl (the old one, to see the bug).
set -uo pipefail
. "$(dirname "$0")/lib/board.sh"
HERE=$(cd "$(dirname "$0")/.." && pwd)
PANELCTL=${TSX_TEST_PANELCTL:-$HERE/base/usr/local/sbin/tsx-panelctl}
command -v busybox >/dev/null 2>&1 || { echo "SKIPPED test-brightness-auto: no busybox on this host"; exit 0; }
T=$(mktemp -d); IPID= PPID2=
trap '[ -n "$IPID" ] && kill $IPID 2>/dev/null; [ -n "$PPID2" ] && kill $PPID2 2>/dev/null; [ -n "${KEEP:-}" ] && echo "kept $T" || rm -rf "$T"' EXIT
gcc -O2 -Wall -Werror -o "$T/tsx-idled" "$HERE/kiosk/src/tsx-idled.c" || { echo "FAIL: build tsx-idled"; exit 1; }
mkdir -p "$T/bl/fakebl" "$T/input" "$T/run" "$T/bin"
export TSX_AUTOUPDATE_STATE_DIR="$T/au"
echo 255 > "$T/bl/fakebl/max_brightness"; echo 200 > "$T/bl/fakebl/brightness"
printf 'RAMP_SLIDER_MS=0\nRAMP_AUTO_MS=0\nRAMP_WAKE_MS=0\nBLANK_TIMEOUT=0\nBRIGHTNESS_DAY=200\nBRIGHTNESS_NIGHT=200\nBACKLIGHT_MAX=255\nBACKLIGHT_MIN=8\nNIGHT_START=0\nNIGHT_END=0\nALS_WATCH=1\nDISPLAY_POWER_CMD=\n' > "$T/kiosk.conf"
LUX_LEVEL=120
cat > "$T/bin/tsx-als" <<EOF
#!/bin/sh
# the light service of the test (see the top)
[ "\$1" = auto ] || exit 2
echo "AUTO_BRIGHTNESS=\$2" > "$T/panel.conf"
if [ "\$2" = on ]; then echo $LUX_LEVEL > "$T/run/als-level"; else rm -f "$T/run/als-level"; fi
printf 'raw 900.00\nreport 900\nauto %s\n' "\$2" > "$T/run/als.state"
EOF
chmod +x "$T/bin/tsx-als"
# the start: auto on, the light service has its level
"$T/bin/tsx-als" auto on
TSX_INPUT_DIR="$T/input" TSX_BACKLIGHT_DIR="$T/bl" TSX_STATE_FILE="$T/idled.state" TSX_RUN_DIR="$T/run" \
	"$T/tsx-idled" -c "$T/kiosk.conf" -v > "$T/idled.log" 2>&1 &
IPID=$!
PATH="$T/bin:$PATH" TSX_RUN_DIR="$T/run" TSX_IDLED_STATE="$T/idled.state" TSX_ALS_BIN="$T/bin/tsx-als" \
	TSX_ALS_CONF="$T/als.conf" TSX_PANELCTL="$T/run/panelctl" busybox sh "$PANELCTL" > "$T/panelctl.log" 2>&1 &
PPID2=$!
for _ in $(seq 1 30); do grep -q "listening on" "$T/panelctl.log" 2>/dev/null && [ -s "$T/run/brightness.state" ] && break; sleep 0.1; done
grep -q "listening on" "$T/panelctl.log" || { echo "FAIL: tsx-panelctl did not start"; cat "$T/panelctl.log"; exit 1; }

N=0 F=0
ok() { echo "  ok: $*"; N=$((N + 1)); }
bad() { echo "  FAIL: $*"; F=$((F + 1)); }
send() { echo "$1" > "$T/run/panelctl"; sleep 0.4; }
glass() { cat "$T/bl/fakebl/brightness"; }
switch() { TSX_RUN_DIR="$T/run" busybox sh "$PANELCTL" get als-auto; }
bfield() { sed -n "s/^$1 //p" "$T/run/brightness.state"; }
# consistent WHAT: the switch matches the glass
consistent() {
	local s g o off
	s=$(switch); g=$(glass); o=$(bfield override); off=$(bfield offset)
	if [ "$s" = on ]; then
		if [ "$o" = 0 ] && [ "$g" = $((LUX_LEVEL + off)) ]; then ok "$1: switch on, the glass follows the light ($g = $LUX_LEVEL + offset $off)"
		else bad "$1: the switch shows on, but the glass is $g (fixed level $o, offset $off, light level $LUX_LEVEL)"; fi
	else
		if [ ! -e "$T/run/als-level" ]; then ok "$1: switch off, no light level (glass $g, fixed level $o)"
		else bad "$1: the switch shows off, but the light level is in use"; fi
	fi
}

echo "== the start: automatic brightness =="
sleep 0.5; consistent "start"

echo "== the Home Assistant number Backlight (brightness-pct 10) =="
send "brightness-pct 10"
want=$(cat "$T/run/brightness" 2>/dev/null)
[ -n "$want" ] && [ "$(glass)" = "$want" ] && ok "the glass shows the fixed level $want" || bad "glass $(glass), fixed level '$want'"
[ "$(switch)" = off ] && ok "the switch shows off" || bad "the switch shows $(switch) after a fixed level"
grep -qx 'AUTO_BRIGHTNESS=off' "$T/panel.conf" && ok "AUTO_BRIGHTNESS=off is saved (the path of the switch)" || bad "panel.conf: $(cat "$T/panel.conf")"
consistent "after the Backlight number"
send "brightness-pct 40"
[ "$(glass)" = "$(cat "$T/run/brightness")" ] && ok "a second Backlight value: the glass follows it" || bad "second value: glass $(glass)"
consistent "after a second Backlight value"

echo "== the Home Assistant switch on (als auto on) =="
send "als auto on"
[ "$(glass)" = $LUX_LEVEL ] && ok "the glass is the light level again ($LUX_LEVEL)" || bad "glass $(glass) after auto on, want $LUX_LEVEL"
[ "$(bfield override)" = 0 ] && ok "brightness.state: override 0" || bad "override $(bfield override) after auto on"
consistent "after the switch on"

echo "== the slider of the overlay with auto on (brightness-offset +30) =="
send "brightness-offset 30"
[ "$(glass)" = $((LUX_LEVEL + 30)) ] && [ "$(switch)" = on ] && ok "offset on top of the light level ($(glass)), the switch stays on" || bad "offset: glass $(glass), switch $(switch)"
consistent "after the slider"
send "als auto on"
[ "$(bfield offset)" = 0 ] && [ "$(glass)" = $LUX_LEVEL ] && ok "the switch on again: back to the light level, offset 0" || bad "auto on again: offset $(bfield offset), glass $(glass)"

echo "== the state of unit 2 on 2026-11-21: auto on, and a fixed level from before =="
echo 16 > "$T/run/brightness"; sleep 0.4
[ "$(glass)" = 16 ] && ok "(setup: the old fixed level 16 is on the glass)" || bad "setup of the old state: glass $(glass)"
send "als auto on"
[ "$(glass)" = $LUX_LEVEL ] && ok "the switch on clears it: the glass is the light level" || bad "glass $(glass)"
consistent "after the switch on from the old state"

echo "== the switch off, then on (als auto off, als auto on) =="
send "als auto off"
consistent "after the switch off"
send "als auto on"
consistent "after the switch on"

kill -0 $IPID 2>/dev/null && kill -0 $PPID2 2>/dev/null && ok "tsx-idled and tsx-panelctl still run" || bad "a daemon died"
echo "== $N ok, $F failed =="
[ $F = 0 ] && echo "PASS test-brightness-auto" || { [ -n "${VERBOSE:-}" ] && { cat "$T/panelctl.log"; tail -n 30 "$T/idled.log"; }; echo "FAIL test-brightness-auto"; exit 1; }
