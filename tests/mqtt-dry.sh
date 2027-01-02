#!/bin/sh
# Host test of tsx-mqtt in dry-run mode: discovery JSON (jq), state mapping,
# command handling. tsx-mqtt does not touch the hardware: every command goes to
# tsx-panelctl, which is a stub here that logs the calls.
set -eu
# The made-up board for the scripts that read a board file. Its buttons-board.conf
# has seven keys.
. "$(dirname "$0")/lib/board.sh"
HERE=$(cd "$(dirname "$0")" && pwd)
. "$(dirname "$0")/lib/paths.sh"
export TSX_DEFAULTS_DIR=$(defaults_dir)   # the defaults of the packages, as on the panel
export TSX_CONF_SH=$(P usr/local/lib/tsx/conf.sh)
T=${KEEPT:-$(mktemp -d)}; [ -n "${KEEPT:-}" ] || trap 'rm -rf "$T"' EXIT; mkdir -p "$T/bin" "$T/run" "$T/bl/x"
# the stub of tsx-panelctl: the LED bar and the key LEDs are there, `send` logs, `get volume` has no
# value, `get backlight-pct` gives 57 (the percent of the slider, not the level 17 of tsx-idled)
cat > "$T/bin/tsx-panelctl" <<'EOF'
#!/bin/sh
case "$1" in
has) case "$2" in ledbar|keyleds|dark-mode) exit 0;; *) exit 1;; esac;;
get) [ "$2" = backlight-pct ] && { echo 57; exit 0; }; [ "$2" = dark-mode ] && { echo off; exit 0; }; exit 1;;
send) echo "CALL tsx-panelctl $*" >&2;;
esac
EOF
chmod +x "$T/bin/tsx-panelctl"
printf 'want 0 0 40\nlast 0 0 40\nout 0 0 40\n' > "$T/run/ledbar.state"
# The key LEDs show LED_BLANK (24) on a blank screen. The light reports the awake level (128).
printf 'screen blank\nleds yes\nled 24 blank\nled_awake 128 day\nled_blank 24\nlast prog2 short 12:00:01\n' > "$T/run/buttons.state"
echo "on 17" > "$T/idled"; echo 0 > "$T/bl/x/brightness"
echo 120 > "$T/run/blank-timeout"; date +%s > "$T/run/last-input"
printf '%s' '{"installed_version":"abc123","latest_version":"abc123+2pending","title":"TSX test packages","release_summary":"musl (1.2.5-r0 -> 1.2.5-r1)","in_progress":false,"restart_required":true,"mode":"manual","auto_restart":false}' > "$T/run/update-ha-state.json"
printf 'NODE_ID=tsx-kiosk\nDEVICE_NAME=TSX test\n' > "$T/mqtt.conf"
printf '%s\n' 'tsx/tsx-kiosk/ledbar/rgb/set 255,0,0' 'tsx/tsx-kiosk/ledbar/brightness/set 128' \
	'tsx/tsx-kiosk/ledbar/set ON' 'tsx/tsx-kiosk/ledbar/set OFF' 'tsx/tsx-kiosk/key_leds/brightness/set 40' \
	'tsx/tsx-kiosk/key_leds/set OFF' 'tsx/tsx-kiosk/screen/set OFF' 'tsx/tsx-kiosk/backlight/set 30' 'tsx/tsx-kiosk/backlight/set 150' \
	'tsx/tsx-kiosk/backlight/set 0' 'tsx/tsx-kiosk/backlight/set 45.0' 'tsx/tsx-kiosk/bogus/set x' \
	'tsx/tsx-kiosk/update/set INSTALL' 'tsx/tsx-kiosk/blank_timeout/set 600.0' 'tsx/tsx-kiosk/blank_timeout/set 99999' \
	'tsx/tsx-kiosk/restart/set PRESS' 'tsx/tsx-kiosk/update_mode/set auto' 'tsx/tsx-kiosk/update_mode/set sometimes' \
	'tsx/tsx-kiosk/auto_restart/set ON' 'tsx/tsx-kiosk/auto_restart/set maybe' \
	'tsx/tsx-kiosk/dark_mode/set ON' 'tsx/tsx-kiosk/dark_mode/set maybe' 'tsx/tsx-kiosk/dark_mode/set OFF' 'tsx/tsx-kiosk/dark_mode/set on' |
PATH=$T/bin:$PATH TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T/run TSX_IDLED_STATE=$T/idled \
	TSX_BUTTONS_CONF=$T/none TSX_BUTTONS_BOARD_CONF=$TSX_BOARD_DIR/buttons-board.conf \
	TSX_KIOSK_CONF=$T/none TSX_PANEL_BOARD_CONF=$TSX_BOARD_DIR/panel-board.conf TSX_BACKLIGHT_DIR=$T/bl \
	TSX_MQTT_PREV_KEY="prog1 short 11:59:00" sh "$(P usr/local/sbin/tsx-mqtt)" > "$T/out" 2>&1
sleep 0.3   # let the backgrounded "tsx-autoupdate now &" (update/set) finish logging
fail=0
chk() { grep -qF -- "$1" "$T/out" || { echo "FAIL: missing: $1"; fail=1; }; }
n=0; grep '/config ' "$T/out" | while read -r _ _ t j; do echo "$j" | jq -e . >/dev/null || { echo "FAIL: bad JSON $t"; exit 1; }; done
n=$(grep -c '/config ' "$T/out"); [ "$n" = 34 ] || { echo "FAIL: $n discovery configs, want 34 (the 7 keys of the board layer give 21)"; fail=1; }
chk 'PUB (retained) tsx/tsx-kiosk/ledbar/state ON'
chk 'PUB (retained) tsx/tsx-kiosk/ledbar/brightness 102'
chk 'PUB (retained) tsx/tsx-kiosk/ledbar/rgb 0,0,255'
chk 'PUB (retained) tsx/tsx-kiosk/key_leds/brightness 128'
chk 'PUB (retained) tsx/tsx-kiosk/screen/state ON'
# the backlight is the percent of the slider (get backlight-pct), as the ESPHome entity
chk 'PUB (retained) tsx/tsx-kiosk/backlight/state 57'
grep -qF 'tsx/tsx-kiosk/backlight/state 17' "$T/out" && { echo "FAIL: the raw backlight level was published"; fail=1; }
[ "$(grep -F 'PUB (retained) homeassistant/number/tsx-kiosk/backlight/config ' "$T/out" | sed 's/^[^{]*//' | jq -r '[.min, .max, .step, .unit_of_meas] | join(" ")')" = "1 100 1 %" ] \
	|| { echo "FAIL: the Backlight number is not 1..100 %"; fail=1; }
# The color (255,0,0) and the brightness (128) come one after the other: ONE command with the final
# color, never the color at full level first (the bar would flash)
chk 'CALL tsx-panelctl send ledbar set 50 0 0'
grep -qF 'CALL tsx-panelctl send ledbar set 40 0 0' "$T/out" && { echo "FAIL: the color was sent alone before the brightness (set 40 0 0)"; fail=1; }
chk 'CALL tsx-panelctl send ledbar off'
chk 'CALL tsx-panelctl send keypad led 40'
chk 'CALL tsx-panelctl send keypad led off'
chk 'CALL tsx-panelctl send blank on'
chk 'PUB tsx/tsx-kiosk/key/prog2 {"event_type":"short"}'
chk 'PUB tsx/tsx-kiosk/trigger/prog2/short short'
chk 'PUB (retained) tsx/tsx-kiosk/update/state {"installed_version":"abc123","latest_version":"abc123+2pending","title":"TSX test packages","release_summary":"musl (1.2.5-r0 -> 1.2.5-r1)","in_progress":false,"restart_required":true,"mode":"manual","auto_restart":false}'
chk 'CALL tsx-panelctl send update-install'
# the update settings: discovery, states from the update JSON, commands
chk 'PUB (retained) homeassistant/binary_sensor/tsx-kiosk/restart_required/config {'
chk 'PUB (retained) homeassistant/button/tsx-kiosk/restart/config {'
chk 'PUB (retained) homeassistant/select/tsx-kiosk/update_mode/config {'
chk 'PUB (retained) homeassistant/switch/tsx-kiosk/auto_restart/config {'
cfgu() { grep -F "PUB (retained) homeassistant/$1/config " "$T/out" | sed 's/^[^{]*//'; }
[ "$(cfgu button/tsx-kiosk/restart | jq -r '[.name, .cmd_t, .pl_prs, .icon] | join(" ")')" = "Restart tsx/tsx-kiosk/restart/set PRESS mdi:restart" ] || { echo "FAIL: the Restart button config"; fail=1; }
[ "$(cfgu binary_sensor/tsx-kiosk/restart_required | jq -r '[.name, .stat_t, .icon] | join(" ")')" = "Restart required tsx/tsx-kiosk/restart_required/state mdi:restart-alert" ] || { echo "FAIL: the Restart required config"; fail=1; }
[ "$(cfgu select/tsx-kiosk/update_mode | jq -r '[.name, .cmd_t, .stat_t, (.options | join(",")), .icon] | join(" ")')" = "Update mode tsx/tsx-kiosk/update_mode/set tsx/tsx-kiosk/update_mode/state auto,manual mdi:update" ] || { echo "FAIL: the Update mode config"; fail=1; }
[ "$(cfgu switch/tsx-kiosk/auto_restart | jq -r '[.name, .cmd_t, .stat_t, .icon] | join(" ")')" = "Automatic restart tsx/tsx-kiosk/auto_restart/set tsx/tsx-kiosk/auto_restart/state mdi:restart" ] || { echo "FAIL: the Automatic restart config"; fail=1; }
# the dark mode of the browser: a switch where the panel runs the kiosk browser
chk 'PUB (retained) homeassistant/switch/tsx-kiosk/dark_mode/config {'
[ "$(cfgu switch/tsx-kiosk/dark_mode | jq -r '[.name, .uniq_id, .cmd_t, .stat_t, .icon] | join(" ")')" = "Dark mode tsx-kiosk_dark_mode tsx/tsx-kiosk/dark_mode/set tsx/tsx-kiosk/dark_mode/state mdi:theme-light-dark" ] || { echo "FAIL: the Dark mode config"; fail=1; }
chk 'PUB (retained) tsx/tsx-kiosk/dark_mode/state OFF'
chk 'CALL tsx-panelctl send dark-mode on'
chk 'CALL tsx-panelctl send dark-mode off'
[ "$(grep -c 'CALL tsx-panelctl send dark-mode' "$T/out")" = 2 ] || { echo "FAIL: ON and OFF reach tsx-panelctl, maybe and on (lower case) do not"; fail=1; }
chk 'PUB (retained) tsx/tsx-kiosk/dark_mode/state ON'
grep -qE 'send dark-mode (maybe|ON|OFF)' "$T/out" && { echo "FAIL: a bad dark mode value reached tsx-panelctl"; fail=1; }
chk 'PUB (retained) tsx/tsx-kiosk/restart_required/state ON'
chk 'PUB (retained) tsx/tsx-kiosk/update_mode/state manual'
chk 'PUB (retained) tsx/tsx-kiosk/auto_restart/state OFF'
chk 'CALL tsx-panelctl send reboot'
chk 'CALL tsx-panelctl send update-mode auto'
chk 'CALL tsx-panelctl send auto-restart on'
# a set value shows at once (the held value)
chk 'PUB (retained) tsx/tsx-kiosk/update_mode/state auto'
chk 'PUB (retained) tsx/tsx-kiosk/auto_restart/state ON'
[ "$(grep -c 'CALL tsx-panelctl send reboot' "$T/out")" = 1 ] || { echo "FAIL: one Restart press, one reboot"; fail=1; }
grep -qE 'send (update-mode|auto-restart) (sometimes|maybe)' "$T/out" && { echo "FAIL: a bad update setting reached tsx-panelctl"; fail=1; }
chk 'PUB (retained) tsx/tsx-kiosk/blank_timeout/state 120'
chk 'PUB (retained) tsx/tsx-kiosk/touched_recently/state ON'
chk 'CALL tsx-panelctl send blank-timeout 600'
chk 'CALL tsx-panelctl send brightness-pct 30'
chk 'CALL tsx-panelctl send brightness-pct 100'
chk 'CALL tsx-panelctl send brightness-pct 1'
chk 'CALL tsx-panelctl send brightness-pct 45'
grep -qF 'CALL tsx-panelctl send backlight ' "$T/out" && { echo "FAIL: a raw backlight level was sent"; fail=1; }
grep -q 'blank-timeout 99999' "$T/out" && { echo "FAIL: blank timeout above 86400 accepted"; fail=1; }
[ "$(grep -c 'CALL tsx-panelctl send ledbar' "$T/out")" = 2 ] || { echo "FAIL: color and brightness are one command (set 50 0 0) and OFF, and ON after them sends nothing"; fail=1; }
# the base system sets the backlight (tsx-panelctl backlight), so tsx-mqtt writes no file and no device
[ ! -e "$T/run/brightness" ] || { echo "FAIL: tsx-mqtt wrote the brightness override itself"; fail=1; }
[ "$(cat "$T/bl/x/brightness")" = 0 ] || { echo "FAIL: tsx-mqtt wrote the backlight device itself"; fail=1; }
grep -qE 'CALL (tsx-ledbar|tsx-keypad|tsx-blank|tsx-als|tsx-config|amixer)' "$T/out" && { echo "FAIL: tsx-mqtt called a hardware tool directly"; fail=1; }
grep -nE '^[[:space:]]*(tsx-ledbar|tsx-keypad|tsx-blank|tsx-als|amixer)[[:space:]]|[;&|][[:space:]]*(tsx-ledbar|tsx-keypad|tsx-blank|tsx-als|amixer)[[:space:]]' "$(P usr/local/sbin/tsx-mqtt)" | grep -v '^[0-9]*:#' && { echo "FAIL: tsx-mqtt source runs a hardware tool"; fail=1; }
# the keys: the seven keys of the board layer, each once. A key of buttons.conf is added, and a
# key with a board name is the same key
nk=$(grep -c 'homeassistant/event/tsx-kiosk/key_.*/config {' "$T/out")
[ "$nk" = 7 ] || { echo "FAIL: $nk key events with the template, want the 7 keys of the board layer"; fail=1; }
printf 'button extra KEY_F21\nbutton prog1 KEY_F22\n' > "$T/buttons-more.conf"
PATH=$T/bin:$PATH TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T/run TSX_IDLED_STATE=$T/idled \
	TSX_BUTTONS_CONF=$T/buttons-more.conf TSX_BUTTONS_BOARD_CONF=$TSX_BOARD_DIR/buttons-board.conf \
	TSX_KIOSK_CONF=$T/none TSX_BACKLIGHT_DIR=$T/bl sh "$(P usr/local/sbin/tsx-mqtt)" < /dev/null > "$T/outkeys" 2>&1
nk=$(grep -c 'homeassistant/event/tsx-kiosk/key_.*/config {' "$T/outkeys")
[ "$nk" = 8 ] && grep -q 'homeassistant/event/tsx-kiosk/key_extra/config {' "$T/outkeys" \
	|| { echo "FAIL: $nk key events with an extra key in buttons.conf, want 8"; fail=1; }
# The update settings from tsx-panelctl (get update-mode, auto-restart, restart-required), with an
# update JSON of an older tsx-autoupdate that has no such keys. A value that was just set stays for
# 10 seconds while tsx-panelctl reports another one. A hold that is older than 10 seconds does not count.
T6=$T/upd; mkdir -p "$T6/bin" "$T6/run/mqtt"
cat > "$T6/bin/tsx-panelctl" <<'EOF'
#!/bin/sh
case "$1 $2" in
"has "*) exit 1;;
"get update-mode") echo auto;;
"get auto-restart") echo on;;
"get restart-required") echo yes;;
*) exit 1;;
esac
EOF
chmod +x "$T6/bin/tsx-panelctl"
printf '%s' '{"installed_version":"0.3.5","latest_version":"0.3.6","title":"TSX HOST packages","release_summary":"restart needed after install","in_progress":false}' > "$T6/run/update-ha-state.json"
upd_run() {  # upd_run OUTFILE
	PATH=$T6/bin:/usr/bin:/bin TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T6/run TSX_IDLED_STATE=$T/idled \
		TSX_BUTTONS_CONF=$T/none TSX_BUTTONS_BOARD_CONF=$T/none TSX_KIOSK_CONF=$T/none TSX_BACKLIGHT_DIR=$T/bl \
		sh "$(P usr/local/sbin/tsx-mqtt)" > "$1" 2>&1
}
upd_run "$T6/out1" < /dev/null
for l in 'restart_required/state ON' 'update_mode/state auto' 'auto_restart/state ON'; do
	grep -qxF "PUB (retained) tsx/tsx-kiosk/$l" "$T6/out1" || { echo "FAIL: update settings from tsx-panelctl: missing $l"; fail=1; }
done
echo "manual $(date +%s)" > "$T6/run/mqtt/hold.update_mode"; echo "OFF $(date +%s)" > "$T6/run/mqtt/hold.auto_restart"
upd_run "$T6/out2" < /dev/null
grep -qxF 'PUB (retained) tsx/tsx-kiosk/update_mode/state manual' "$T6/out2" && grep -qxF 'PUB (retained) tsx/tsx-kiosk/auto_restart/state OFF' "$T6/out2" \
	|| { echo "FAIL: a value just set is not held"; fail=1; }
echo "manual $(( $(date +%s) - 30 ))" > "$T6/run/mqtt/hold.update_mode"
upd_run "$T6/out3" < /dev/null
grep -qxF 'PUB (retained) tsx/tsx-kiosk/update_mode/state auto' "$T6/out3" && [ ! -e "$T6/run/mqtt/hold.update_mode" ] \
	|| { echo "FAIL: a hold older than 10 seconds is not dropped"; fail=1; }
# The notes are Markdown: the JSON of tsx-autoupdate holds \n for each newline. The state topic gets the
# JSON as it is, in one message, and the title and the latest version of a restart that is required.
printf '%s\n' '{"installed_version":"0.3.5","latest_version":"0.3.6 (restart required)","title":"Restart required to finish 0.3.6","release_summary":"Installed. Restart the panel to finish the update.\n\nPress Install, or the Restart button, to restart the panel now.","in_progress":false,"restart_required":true,"mode":"auto","auto_restart":false}' > "$T6/run/update-ha-state.json"
upd_run "$T6/out3b" < /dev/null
payload=$(sed -n 's#^PUB (retained) tsx/tsx-kiosk/update/state ##p' "$T6/out3b")
[ "$(printf '%s\n' "$payload" | wc -l)" = 1 ] && [ "$(printf '%s' "$payload" | jq -r .title)" = "Restart required to finish 0.3.6" ] \
	&& [ "$(printf '%s' "$payload" | jq -r .release_summary | sed -n 1p)" = "Installed. Restart the panel to finish the update." ] \
	&& [ "$(printf '%s' "$payload" | jq -r .release_summary | wc -l)" = 3 ] \
	&& [ "$(printf '%s' "$payload" | jq -r .latest_version)" = "0.3.6 (restart required)" ] \
	|| { echo "FAIL: the update state topic does not carry the title, the latest version and the notes with newlines: $payload"; fail=1; }
grep -qxF 'PUB (retained) tsx/tsx-kiosk/restart_required/state ON' "$T6/out3b" || { echo "FAIL: restart_required with the new update JSON"; fail=1; }
# without any answer: the JSON, else the defaults
printf '#!/bin/sh\nexit 1\n' > "$T6/bin/tsx-panelctl"
rm -f "$T6/run/update-ha-state.json" "$T6/run/mqtt/hold."*
upd_run "$T6/out4" < /dev/null
for l in 'restart_required/state OFF' 'update_mode/state auto' 'auto_restart/state ON'; do
	grep -qxF "PUB (retained) tsx/tsx-kiosk/$l" "$T6/out4" || { echo "FAIL: update settings without data: missing $l"; fail=1; }
done
grep -q '"restart_required":false,"mode":"auto","auto_restart":true' "$T6/out4" || { echo "FAIL: the default update JSON lacks the new keys"; fail=1; }

# The dark mode follows tsx-panelctl: on while it says on. A panel without the kiosk browser
# (tsx-panelctl has no dark-mode) gets no switch, and an older discovery topic is cleared.
cat > "$T6/bin/tsx-panelctl" <<'EOF'
#!/bin/sh
case "$1 $2" in
"has dark-mode") exit 0;;
"get dark-mode") echo on;;
*) exit 1;;
esac
EOF
rm -f "$T6/run/update-ha-state.json" "$T6/run/mqtt/hold."*
upd_run "$T6/out5" < /dev/null
grep -qxF 'PUB (retained) tsx/tsx-kiosk/dark_mode/state ON' "$T6/out5" || { echo "FAIL: dark mode: tsx-panelctl says on, the state is not ON"; fail=1; }
echo "OFF $(date +%s)" > "$T6/run/mqtt/hold.dark_mode"
upd_run "$T6/out6" < /dev/null
grep -qxF 'PUB (retained) tsx/tsx-kiosk/dark_mode/state OFF' "$T6/out6" || { echo "FAIL: dark mode: a value just set is not held"; fail=1; }
echo "OFF $(( $(date +%s) - 30 ))" > "$T6/run/mqtt/hold.dark_mode"
upd_run "$T6/out7" < /dev/null
grep -qxF 'PUB (retained) tsx/tsx-kiosk/dark_mode/state ON' "$T6/out7" && [ ! -e "$T6/run/mqtt/hold.dark_mode" ] \
	|| { echo "FAIL: dark mode: a hold older than 10 seconds is not dropped"; fail=1; }
printf '#!/bin/sh\nexit 1\n' > "$T6/bin/tsx-panelctl"
upd_run "$T6/out8" < /dev/null
grep -qx 'PUB (retained) homeassistant/switch/tsx-kiosk/dark_mode/config ' "$T6/out8" || { echo "FAIL: dark mode: no kiosk browser, the switch is not cleared"; fail=1; }
grep -qF 'dark_mode/state' "$T6/out8" && { echo "FAIL: dark mode: a state is published without the kiosk browser"; fail=1; }

# a board with keys and no key LEDs: the keys stay, the Key LEDs light goes
printf '#!/bin/sh\ncase "$1" in has) exit 1;; esac\n' > "$T/bin-nokl-panelctl"; mkdir -p "$T/bin-nokl"
cp "$T/bin-nokl-panelctl" "$T/bin-nokl/tsx-panelctl"; chmod +x "$T/bin-nokl/tsx-panelctl"
PATH=$T/bin-nokl:/usr/bin:/bin TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T/run TSX_IDLED_STATE=$T/idled \
	TSX_BUTTONS_CONF=$T/none TSX_BUTTONS_BOARD_CONF=$TSX_BOARD_DIR/buttons-board.conf \
	TSX_KIOSK_CONF=$T/none TSX_BACKLIGHT_DIR=$T/bl sh "$(P usr/local/sbin/tsx-mqtt)" < /dev/null > "$T/outnokl" 2>&1
grep -qx 'PUB (retained) homeassistant/light/tsx-kiosk/key_leds/config ' "$T/outnokl" || { echo "FAIL: no key LEDs: the light is not cleared"; fail=1; }
[ "$(grep -c 'homeassistant/event/tsx-kiosk/key_.*/config {' "$T/outnokl")" = 7 ] || { echo "FAIL: no key LEDs: the key events must stay"; fail=1; }
# a panel without a LED bar tool, front keys and eMMC wear: those entities are
# not announced, and an older discovery topic of them is cleared
mkdir -p "$T/bin-bare"
PATH=$T/bin-bare:/usr/bin:/bin TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T/run TSX_IDLED_STATE=$T/idled \
	TSX_BUTTONS_CONF=$T/none TSX_BUTTONS_BOARD_CONF=$T/none TSX_KIOSK_CONF=$T/none TSX_BACKLIGHT_DIR=$T/bl \
	sh "$(P usr/local/sbin/tsx-mqtt)" < /dev/null > "$T/outbare" 2>&1
grep -qx 'PUB (retained) homeassistant/light/tsx-kiosk/ledbar/config ' "$T/outbare" || { echo "FAIL: bare: the LED bar entity is not cleared"; fail=1; }
grep -qx 'PUB (retained) homeassistant/light/tsx-kiosk/key_leds/config ' "$T/outbare" || { echo "FAIL: bare: the key LED entity is not cleared"; fail=1; }
grep -q 'homeassistant/event/' "$T/outbare" && { echo "FAIL: bare: key events announced without keys"; fail=1; }
grep -qE 'emmc|illuminance' "$T/outbare" && { echo "FAIL: bare: entities announced for parts this panel does not have"; fail=1; }
grep -qx 'PUB (retained) homeassistant/switch/tsx-kiosk/dark_mode/config ' "$T/outbare" || { echo "FAIL: bare: the dark mode switch is not cleared"; fail=1; }
grep '/config {' "$T/outbare" | while read -r _ _ t j; do echo "$j" | jq -e . >/dev/null || { echo "FAIL: bad JSON $t"; exit 1; }; done || fail=1
# The real tsx-panelctl decides on the LED bar: the tool is installed, tsx-ledbard says that a
# bar with its application is attached (the file ledbar.usb says "app"), and hw.conf does not say
# LEDBAR=no (the tsx-hw of the board writes it). The light is announced then. Otherwise its
# discovery topic is cleared, no LED bar state is published and no LED bar command runs.
mkdir -p "$T/bin-led" "$T/run-led"
printf '#!/bin/sh\nexit 0\n' > "$T/bin-led/tsx-ledbar"
printf '#!/bin/sh\nexec sh "%s" "$@"\n' "$(P usr/local/sbin/tsx-panelctl)" > "$T/bin-led/tsx-panelctl"
chmod +x "$T/bin-led/tsx-ledbar" "$T/bin-led/tsx-panelctl"
printf 'want 0 0 40\n' > "$T/run-led/ledbar.state"
ledbar_case() {  # ledbar_case "hw.conf text" "ledbar.usb text" announced|cleared NAME  (NOFILE: no file)
	rm -f "$T/run-led/hw.conf" "$T/run-led/ledbar.usb"
	[ "$1" = NOFILE ] || printf '%b' "$1" > "$T/run-led/hw.conf"
	[ "$2" = NOFILE ] || printf '%b' "$2" > "$T/run-led/ledbar.usb"
	printf '%s\n' 'tsx/tsx-kiosk/ledbar/set ON' 'tsx/tsx-kiosk/ledbar/rgb/set 255,0,0' 'tsx/tsx-kiosk/ledbar/brightness/set 128' 'tsx/tsx-kiosk/screen/set ON' |
	PATH=$T/bin-led:$PATH TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T/run-led TSX_IDLED_STATE=$T/idled \
		TSX_BUTTONS_CONF=$T/none TSX_BUTTONS_BOARD_CONF=$T/none TSX_KIOSK_CONF=$T/none TSX_BACKLIGHT_DIR=$T/bl \
		sh "$(P usr/local/sbin/tsx-mqtt)" > "$T/outled" 2>&1
	if [ "$3" = announced ]; then
		grep -qF 'PUB (retained) homeassistant/light/tsx-kiosk/ledbar/config {' "$T/outled" || { echo "FAIL: $4: the LED bar light is not announced"; fail=1; }
		grep -qF 'PUB (retained) tsx/tsx-kiosk/ledbar/state ON' "$T/outled" || { echo "FAIL: $4: the LED bar state is not published"; fail=1; }
		grep -qF 'ignored ledbar/' "$T/outled" && { echo "FAIL: $4: a LED bar command is ignored"; fail=1; }
	else
		grep -qx 'PUB (retained) homeassistant/light/tsx-kiosk/ledbar/config ' "$T/outled" || { echo "FAIL: $4: the LED bar light is not cleared"; fail=1; }
		grep -qF 'homeassistant/light/tsx-kiosk/ledbar/config {' "$T/outled" && { echo "FAIL: $4: the LED bar light is announced"; fail=1; }
		grep -qF 'tsx/tsx-kiosk/ledbar/' "$T/outled" && { echo "FAIL: $4: a LED bar topic is published"; fail=1; }
		[ "$(grep -c 'ignored ledbar/' "$T/outled")" = 3 ] || { echo "FAIL: $4: the three LED bar commands are not ignored"; fail=1; }
		grep -qE 'CALL|send ledbar' "$T/outled" && { echo "FAIL: $4: a LED bar command ran"; fail=1; }
	fi
	grep -qF 'PUB (retained) homeassistant/switch/tsx-kiosk/screen/config {' "$T/outled" || { echo "FAIL: $4: the other entities are gone"; fail=1; }
	return 0
}
ledbar_case NOFILE 'app\n' announced "LED bar tool, bar attached, no hw.conf"
ledbar_case 'MIC=yes\nPRESENCE=no\n' 'app\n' announced "LED bar tool, bar attached, hw.conf without LEDBAR"
ledbar_case 'LEDBAR=yes\n' 'app\n' announced "LED bar tool, bar attached, LEDBAR=yes"
ledbar_case 'LEDBAR=no\n' 'app\n' cleared "LED bar tool, bar attached, LEDBAR=no"
ledbar_case NOFILE NOFILE cleared "LED bar tool, no bar attached"
ledbar_case 'LEDBAR=yes\n' NOFILE cleared "LED bar tool, LEDBAR=yes, no bar attached"
ledbar_case NOFILE 'bootloader\n' cleared "LED bar tool, bar in the bootloader (no light)"
grep -qE 'emmc' "$T/out" && { echo "FAIL: eMMC entities announced without emmc.state"; fail=1; }
grep -qE 'rescue' "$T/out" && { echo "FAIL: rescue entity announced without rescue.state"; fail=1; }
grep -qE 'presence|distance|usb_power|poe_class|/tag/' "$T/out" && { echo "FAIL: entities announced for parts this panel does not have"; fail=1; }

# The bar is off and has a last color. HA sees that color (not brightness 0) while the bar is
# off, and ON without brightness or color asks tsx-panelctl for "ledbar on", which restores it.
# A brightness command, ON, then OFF, then ON again must not swallow the second ON.
T4=$T/restore; mkdir -p "$T4/run"
printf 'want 0 0 0\nlast 60 0 0\nout 0 0 0\n' > "$T4/run/ledbar.state"
printf '%s\n' 'tsx/tsx-kiosk/ledbar/set ON' 'tsx/tsx-kiosk/ledbar/brightness/set 128' 'tsx/tsx-kiosk/ledbar/set ON' \
	'tsx/tsx-kiosk/ledbar/set OFF' 'tsx/tsx-kiosk/ledbar/set ON' |
PATH=$T/bin:$PATH TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T4/run TSX_IDLED_STATE=$T/idled \
	TSX_BUTTONS_CONF=$T/none TSX_BUTTONS_BOARD_CONF=$TSX_BOARD_DIR/buttons-board.conf \
	TSX_KIOSK_CONF=$T/none TSX_PANEL_BOARD_CONF=$TSX_BOARD_DIR/panel-board.conf TSX_BACKLIGHT_DIR=$T/bl \
	sh "$(P usr/local/sbin/tsx-mqtt)" > "$T4/out" 2>&1
chk4() { grep -qF -- "$1" "$T4/out" || { echo "FAIL: restore: missing: $1"; fail=1; }; }
chk4 'PUB (retained) tsx/tsx-kiosk/ledbar/state OFF'
chk4 'PUB (retained) tsx/tsx-kiosk/ledbar/brightness 153'
chk4 'PUB (retained) tsx/tsx-kiosk/ledbar/rgb 255,0,0'
chk4 'CALL tsx-panelctl send ledbar on'
chk4 'CALL tsx-panelctl send ledbar set 50 0 0'   # brightness 128 keeps the last color (red)
[ "$(grep -c 'CALL tsx-panelctl send ledbar on' "$T4/out")" = 2 ] || { echo "FAIL: restore: ON after OFF must send ledbar on (the first ON and the last ON, not the one after brightness)"; fail=1; }
for bad in 'ledbar/brightness 0' 'ledbar/rgb 0,0,0'; do
	grep -qF "PUB (retained) tsx/tsx-kiosk/$bad" "$T4/out" && { echo "FAIL: restore: the bar is off with a last color, but HA got $bad"; fail=1; }
done
# HA turns the light on with a color and a brightness (rgb/set, brightness/set, then ON): ONE
# command with the scaled color. The old code sent "set 100 24 0" (the color at full level)
# and then "set 78 18 0", and the bar flashed. The same from a lit bar. OFF right after the
# values cancels them.
ledcase() {  # ledcase NAME STATE-TEXT COMMANDS...  (the output is in $T4/NAME.out)
	lc=$1; printf "$2" > "$T4/run/ledbar.state"; shift 2
	rm -f "$T4/run/mqtt/pending" "$T4/run/mqtt/rgb" "$T4/run/mqtt/bri"
	printf '%s\n' "$@" |
	PATH=$T/bin:$PATH TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T4/run TSX_IDLED_STATE=$T/idled \
		TSX_BUTTONS_CONF=$T/none TSX_BUTTONS_BOARD_CONF=$TSX_BOARD_DIR/buttons-board.conf \
		TSX_KIOSK_CONF=$T/none TSX_PANEL_BOARD_CONF=$TSX_BOARD_DIR/panel-board.conf TSX_BACKLIGHT_DIR=$T/bl \
		sh "$(P usr/local/sbin/tsx-mqtt)" > "$T4/$lc.out" 2>&1
}
sends4() { grep 'CALL tsx-panelctl send ledbar' "$T4/$1.out" | sed 's/^CALL tsx-panelctl send //' | tr '\n' ';'; }
L=tsx/tsx-kiosk/ledbar
ledcase on-off 'want 0 0 0\nlast 0 0 40\nout 0 0 0\n' "$L/rgb/set 255,60,0" "$L/brightness/set 200" "$L/set ON"
eq4() { [ "$1" = "$2" ] || { echo "FAIL: turn on: $3 (got '$1', want '$2')"; fail=1; }; }
eq4 "$(sends4 on-off)" 'ledbar set 78 18 0;' "from off with a color and a brightness: one command with the scaled color"
ledcase on-lit 'want 40 10 0\nlast 40 10 0\nout 40 10 0\n' "$L/rgb/set 0,255,0" "$L/brightness/set 100" "$L/set ON"
eq4 "$(sends4 on-lit)" 'ledbar set 0 39 0;' "from a lit bar with a color and a brightness: one command"
ledcase bri-first 'want 0 0 0\nlast 0 0 40\nout 0 0 0\n' "$L/brightness/set 200" "$L/rgb/set 255,60,0" "$L/set ON"
eq4 "$(sends4 bri-first)" 'ledbar set 78 18 0;' "the brightness before the color: one command with the scaled color"
ledcase off-after 'want 0 0 0\nlast 0 0 40\nout 0 0 0\n' "$L/rgb/set 255,60,0" "$L/brightness/set 200" "$L/set OFF"
eq4 "$(sends4 off-after)" 'ledbar off;' "values and OFF at once: only off"
ledcase two-turns 'want 0 0 0\nlast 0 0 40\nout 0 0 0\n' "$L/rgb/set 255,60,0" "$L/brightness/set 200" "$L/set ON" "$L/set OFF" "$L/rgb/set 0,255,0" "$L/brightness/set 255" "$L/set ON"
eq4 "$(sends4 two-turns)" 'ledbar set 78 18 0;ledbar off;ledbar set 0 100 0;' "two turns on, an OFF between"

# no last color: HA gets brightness 0 as before
printf 'want 0 0 0\nlast -1 -1 -1\n' > "$T4/run/ledbar.state"
PATH=$T/bin:$PATH TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T4/run TSX_IDLED_STATE=$T/idled \
	TSX_BUTTONS_CONF=$T/none TSX_KIOSK_CONF=$T/none TSX_BACKLIGHT_DIR=$T/bl \
	sh "$(P usr/local/sbin/tsx-mqtt)" < /dev/null > "$T4/out2" 2>&1
grep -qF 'PUB (retained) tsx/tsx-kiosk/ledbar/brightness 0' "$T4/out2" && grep -qF 'PUB (retained) tsx/tsx-kiosk/ledbar/rgb 0,0,0' "$T4/out2" \
	|| { echo "FAIL: restore: no last color must give brightness 0 and rgb 0,0,0"; fail=1; }

# The effects of the LED bar firmware TSX-LEDBAR. The light announces the effects that the firmware
# has (tsx-panelctl has ledbar-fx, ledbar-leds), shows the running effect and the color of
# the effect, and an effect command runs "tsx-panelctl send ledbar fx ...". The stub of
# tsx-panelctl answers "has ledbar-fx" with the file fx and "has ledbar-leds" with the file leds.
T5=$T/fx; mkdir -p "$T5/bin" "$T5/run/mqtt"
cat > "$T5/bin/tsx-panelctl" <<'EOF'
#!/bin/sh
case "$1" in
has) case "$2" in ledbar|keyleds) exit 0;; ledbar-fx) [ -e "$FXDIR/fx" ];; ledbar-leds) [ -e "$FXDIR/leds" ];; *) exit 1;; esac; exit $?;;
get) exit 1;;
send) echo "CALL tsx-panelctl $*" >&2;;
esac
EOF
chmod +x "$T5/bin/tsx-panelctl"
fxrun() {  # fxrun OUT  (the state file $T5/run/ledbar.state, the stdin commands)
	rm -f "$T5/run/mqtt/pending"   # the service removes it at its start
	PATH=$T5/bin:$PATH FXDIR=$T5 TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T5/run TSX_IDLED_STATE=$T/idled \
		TSX_BUTTONS_CONF=$T/none TSX_BUTTONS_BOARD_CONF=$T/none TSX_KIOSK_CONF=$T/none TSX_BACKLIGHT_DIR=$T/bl \
		sh "$(P usr/local/sbin/tsx-mqtt)" > "$1" 2>&1
}
chk5() { grep -qF -- "$2" "$1" || { echo "FAIL: effects: missing: $2"; fail=1; }; }
no5() { grep -qF -- "$2" "$1" && { echo "FAIL: effects: found: $2"; fail=1; }; return 0; }
eq5() { [ "$1" = "$2" ] || { echo "FAIL: effects: $3 (got '$1', want '$2')"; fail=1; }; }
cfg5() { grep -F 'PUB (retained) homeassistant/light/tsx-kiosk/ledbar/config ' "$1" | sed 's/^[^{]*//'; }
B5=tsx/tsx-kiosk/ledbar
# a bar with effects but no zone effects (TSX-LEDBAR 0.1.2)
: > "$T5/fx"; rm -f "$T5/leds"
printf 'want 0 0 100\nlast 0 0 100\nfx none\n' > "$T5/run/ledbar.state"; rm -f "$T5/run/mqtt/rgb"
printf '%s\n' "$B5/rgb/set 255,0,0" "$B5/brightness/set 128" "$B5/effect/set Breathe" "$B5/set ON" \
	"$B5/effect/set Blink" "$B5/effect/set Rainbow" "$B5/effect/set Chase" "$B5/effect/set Bogus" "$B5/effect/set None" | fxrun "$T5/out1"
cfg5 "$T5/out1" | jq -e . >/dev/null || { echo "FAIL: effects: the light config is not JSON"; fail=1; }
eq5 "$(cfg5 "$T5/out1" | jq -c '.fx_list')" '["None","Breathe","Blink","Rainbow"]' "effect list without zone effects"
eq5 "$(cfg5 "$T5/out1" | jq -r '.fx_cmd_t, .fx_stat_t' | tr '\n' ' ')" "$B5/effect/set $B5/effect " "effect topics"
chk5 "$T5/out1" "PUB (retained) $B5/effect None"
chk5 "$T5/out1" 'CALL tsx-panelctl send ledbar fx breathe 50 0 0 4000'
chk5 "$T5/out1" 'CALL tsx-panelctl send ledbar fx blink 100 0 0 500 500'   # no brightness command before it: the brightness of the bar (255)
chk5 "$T5/out1" 'CALL tsx-panelctl send ledbar fx rainbow 10000 50'
no5 "$T5/out1" 'fx chase'
chk5 "$T5/out1" 'ignored effect Chase: the LED bar firmware has no zone effects'
no5 "$T5/out1" 'fx bogus'
no5 "$T5/out1" 'fx off'   # no effect runs: None changes nothing
# the ON after an effect is the last command of the same turn on of Home Assistant: no second send
no5 "$T5/out1" 'ledbar set'   # an effect has the color: no plain color command before it
eq5 "$(grep -c 'CALL tsx-panelctl send ledbar' "$T5/out1")" 3 "calls: three effects, the ON after an effect sends nothing"

# a bar with the zone effects too (0.1.3 and later): all six effects, an effect alone takes the color and brightness of the bar
: > "$T5/leds"
printf 'want 0 0 100\nlast 0 0 100\nfx none\n' > "$T5/run/ledbar.state"; rm -f "$T5/run/mqtt/rgb"
printf '%s\n' "$B5/effect/set Chase" "$B5/set ON" "$B5/effect/set Fill" "$B5/set ON" "$B5/effect/set Spectrum" "$B5/set ON" | fxrun "$T5/out2"
eq5 "$(cfg5 "$T5/out2" | jq -c '.fx_list')" '["None","Breathe","Blink","Rainbow","Chase","Fill","Spectrum"]' "effect list with zone effects"
chk5 "$T5/out2" 'CALL tsx-panelctl send ledbar fx chase 0 0 100 1500'
chk5 "$T5/out2" 'CALL tsx-panelctl send ledbar fx fill 0 0 100 100'
chk5 "$T5/out2" 'CALL tsx-panelctl send ledbar fx spectrum 10000 100'
eq5 "$(grep -c 'CALL tsx-panelctl send ledbar' "$T5/out2")" 3 "calls: three effects, no extra ON"

# the state while an effect runs: the color of the effect, and the name
printf 'want 0 0 100\nlast 0 0 100\nfx breathe 0 50 0 4000\n' > "$T5/run/ledbar.state"
fxrun "$T5/out3" < /dev/null
chk5 "$T5/out3" "PUB (retained) $B5/state ON"
chk5 "$T5/out3" "PUB (retained) $B5/brightness 128"
chk5 "$T5/out3" "PUB (retained) $B5/rgb 0,255,0"
chk5 "$T5/out3" "PUB (retained) $B5/effect Breathe"
# rainbow and spectrum keep the color of Home Assistant, the brightness is the level of the effect
printf 'want 0 0 100\nlast 0 0 100\nfx rainbow 10000 60\n' > "$T5/run/ledbar.state"; echo 10,200,30 > "$T5/run/mqtt/rgb"
fxrun "$T5/out4" < /dev/null
chk5 "$T5/out4" "PUB (retained) $B5/brightness 153"
chk5 "$T5/out4" "PUB (retained) $B5/rgb 10,200,30"
chk5 "$T5/out4" "PUB (retained) $B5/effect Rainbow"
# a running effect that Home Assistant does not list (fade) shows its color and the effect None
printf 'want 0 0 100\nlast 0 0 100\nfx fade 100 0 0 500\n' > "$T5/run/ledbar.state"; rm -f "$T5/run/mqtt/rgb"
fxrun "$T5/out5" < /dev/null
chk5 "$T5/out5" "PUB (retained) $B5/rgb 255,0,0"
chk5 "$T5/out5" "PUB (retained) $B5/effect None"
# effect None ends a running effect: fx off
printf 'want 0 0 100\nlast 0 0 100\nfx chase 100 0 0 1500\n' > "$T5/run/ledbar.state"
printf '%s\n' "$B5/effect/set None" | fxrun "$T5/out6"
chk5 "$T5/out6" 'CALL tsx-panelctl send ledbar fx off'
# the firmware has no effects: no effect in the config, no effect topic, an effect command is refused
rm -f "$T5/fx" "$T5/leds"
printf 'want 0 0 100\nlast 0 0 100\nfx none\n' > "$T5/run/ledbar.state"
printf '%s\n' "$B5/effect/set Breathe" | fxrun "$T5/out7"
cfg5 "$T5/out7" | jq -e 'has("fx_list") or has("fx_cmd_t") or has("fx_stat_t")' >/dev/null && { echo "FAIL: effects: the config has effect keys for a firmware without effects"; fail=1; }
no5 "$T5/out7" "$B5/effect"
no5 "$T5/out7" 'CALL tsx-panelctl send ledbar fx'
chk5 "$T5/out7" 'ignored effect Breathe: the LED bar firmware has no effects'
eq5 "$(grep -c '/config ' "$T5/out2")" "$(grep -c '/config ' "$T5/out7")" "the effects add no discovery topic"

# eMMC health from /run/tsx/emmc.state (tsx-emmc-state)
T3=$T/hw; mkdir -p "$T3/run"
printf 'life_a 0x01\nlife_b 0x0b\neol 0x02\n' > "$T3/run/emmc.state"
printf 'problem 0\nstatus good\n' > "$T3/run/rescue.state"
printf 'raw 12.50\nreport 12.5\nauto on\n' > "$T3/run/als.state"
PATH=$T/bin:$PATH TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T3/run TSX_IDLED_STATE=$T/idled \
	TSX_BUTTONS_CONF=$T/none TSX_KIOSK_CONF=$T/none TSX_BACKLIGHT_DIR=$T/bl \
	sh "$(P usr/local/sbin/tsx-mqtt)" < /dev/null > "$T3/out" 2>&1
chk3() { grep -qF -- "$1" "$T3/out" || { echo "FAIL: emmc: missing: $1"; fail=1; }; }
grep '/config {' "$T3/out" | while read -r _ _ t j; do echo "$j" | jq -e . >/dev/null || { echo "FAIL: bad JSON $t"; exit 1; }; done || fail=1
for t in sensor/tsx-kiosk/emmc_life_a sensor/tsx-kiosk/emmc_life_b sensor/tsx-kiosk/emmc_eol sensor/tsx-kiosk/illuminance switch/tsx-kiosk/als_auto binary_sensor/tsx-kiosk/rescue_problem; do
	chk3 "PUB (retained) homeassistant/$t/config {"
done
chk3 'PUB (retained) tsx/tsx-kiosk/emmc/life_a 10'
chk3 'PUB (retained) tsx/tsx-kiosk/emmc/life_b 110'
chk3 'PUB (retained) tsx/tsx-kiosk/emmc/eol warning'
chk3 'PUB (retained) tsx/tsx-kiosk/als/lux 12.5'
chk3 'PUB (retained) tsx/tsx-kiosk/rescue/problem OFF'
printf 'life_a 0x00\nlife_b 0x03\neol 0x03\n' > "$T3/run/emmc.state"
printf 'problem 1\nstatus repair-failed\n' > "$T3/run/rescue.state"
PATH=$T/bin:$PATH TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T/mqtt.conf TSX_RUN_DIR=$T3/run TSX_IDLED_STATE=$T/idled \
	TSX_BUTTONS_CONF=$T/none TSX_KIOSK_CONF=$T/none TSX_BACKLIGHT_DIR=$T/bl \
	sh "$(P usr/local/sbin/tsx-mqtt)" < /dev/null > "$T3/out2" 2>&1
grep -qF 'PUB (retained) tsx/tsx-kiosk/emmc/life_a none' "$T3/out2" && grep -qF 'PUB (retained) tsx/tsx-kiosk/emmc/life_b 30' "$T3/out2" \
	&& grep -qF 'PUB (retained) tsx/tsx-kiosk/emmc/eol urgent' "$T3/out2" || { echo "FAIL: emmc: unreported life must be none, 0x03 must be 30 and urgent"; fail=1; }
grep -qF 'PUB (retained) tsx/tsx-kiosk/rescue/problem ON' "$T3/out2" || { echo "FAIL: rescue: problem 1 must be ON"; fail=1; }

# unconfigured: exits 0 quietly
out=$(TSX_MQTT_CONF=/nonexistent sh "$(P usr/local/sbin/tsx-mqtt)"); rc=$?
[ $rc = 0 ] && echo "$out" | grep -q 'BROKER not set' || { echo "FAIL: unconfigured run rc=$rc '$out'"; fail=1; }

# panel.conf override: /run/tsx/mqtt.conf (written by `tsx-config apply` from
# MQTT_HOST/MQTT_PORT/panel.conf) must win over the static /etc/tsx/mqtt.conf,
# same precedence as kiosk-session's /etc/kiosk.conf + /run/tsx/kiosk.conf
T2=$(mktemp -d); mkdir -p "$T2/run"
printf 'BROKER=base.example\nPORT=1883\n' > "$T2/mqtt.conf"
printf 'BROKER=override.example\nPORT=8883\n' > "$T2/run/mqtt.conf"
PATH=$T/bin:$PATH TSX_MQTT_DRY=1 TSX_MQTT_CONF=$T2/mqtt.conf TSX_RUN_DIR=$T2/run TSX_IDLED_STATE=$T/idled \
	TSX_BUTTONS_CONF=$T/none TSX_KIOSK_CONF=$T/none TSX_BACKLIGHT_DIR=$T/bl \
	sh "$(P usr/local/sbin/tsx-mqtt)" < /dev/null > "$T2/out" 2>&1
grep -q '^-h override.example$' "$T2/run/mqtt/mosquitto_pub" || { echo "FAIL: panel.conf override: BROKER not read from /run/tsx/mqtt.conf ($(cat "$T2/run/mqtt/mosquitto_pub" 2>/dev/null))"; fail=1; }
grep -q '^-p 8883$' "$T2/run/mqtt/mosquitto_pub" || { echo "FAIL: panel.conf override: PORT not read from /run/tsx/mqtt.conf"; fail=1; }
rm -rf "$T2"

[ $fail = 0 ] && echo "PASS tsx-mqtt dry run ($n discovery configs, JSON valid)"
exit $fail
