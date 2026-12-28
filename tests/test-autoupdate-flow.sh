#!/bin/sh
# End-to-end host test of tsx-autoupdate. Two fakes drive the real check,
# install, status and healthcheck code against temp dirs:
#  - a fake apk with canned output for "update", "upgrade --simulate" and
#    "info -v". It logs every call.
#  - a fake date with a fixed "now" and real day-math (-d passthrough)
# A fake backlight class folder ($T/bl) and a fake panel app state file
# ($T/run/panel-app.state) stand in for the screen and the panel app.
# The test touches nothing on the host. rc-service, curl and reboot are all
# stubs under $T/bin. The made-up board of tests/boards/fake gives the family
# and the repository category.
set -u
# The made-up board for the scripts that read a board file.
. "$(dirname "$0")/lib/board.sh"
HERE=$(cd "$(dirname "$0")" && pwd); BIN=$HERE/../autoupdate/usr/local/sbin/tsx-autoupdate
. "$HERE/lib/paths.sh"
export TSX_DEFAULTS_DIR=$(defaults_dir)   # the defaults of the packages, as on the panel
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
fail=0
REALDATE=$(command -v date)

cat > "$T/bin/apk" <<EOF
#!/bin/sh
# The global options --no-network and --timeout N: logged in apk.opts, then
# dropped, so that apk.calls has the call as before ("APK update", "APK info -v").
nonet=0 to= a= skip=
for x in "\$@"; do
	if [ -n "\$skip" ]; then skip=; to=\$x; continue; fi
	case \$x in
	--no-network) nonet=1;;
	--no-logfile) echo "\$* nolog" >> "$T/apk.nolog";;
	--timeout) skip=1;;
	*) a="\$a \$x";;
	esac
done
set -- \$a
echo "APK \$*" >> "$T/apk.calls"
echo "\$* nonet=\$nonet timeout=\${to:-none}" >> "$T/apk.opts"
# APK_NET_WAIT=S: no way out to the network. As measured with apk-tools 3.0.8,
# apk update and apk info -v (it fetches the index of a repository with no
# cached index) wait S seconds (the tests scale apk's 60 s down), or the
# --timeout, if smaller. --no-network makes no network call. The simulation
# opens only the cache.
case "\$1 \${2:-} \${APK_NET_WAIT:+wait}" in
"update  wait"|"info -v wait")
	if [ \$nonet = 0 ]; then
		w=\$APK_NET_WAIT; [ -n "\$to" ] && [ "\$to" -lt "\$w" ] && w=\$to
		echo "\$* waited \$w" >> "$T/apk.waits"; sleep "\$w"
	fi;;
esac
case "\$1 \${2:-}" in
"update ")
	# no lock descriptor of tsx-autoupdate reaches apk update (the run lock, the apk lock)
	for fd in 8 9; do [ -e /proc/self/fd/\$fd ] && echo "APK-FD\$fd-UPDATE \$(readlink /proc/self/fd/\$fd)" >> "$T/fd8.log"; done
	cat "$T/update.txt" 2>/dev/null; exit "\${APK_UPDATE_RC:-0}";;
"upgrade --simulate") cat "$T/sim.txt" 2>/dev/null; exit 0;;
"fetch -o")
	# apk fetch -o DIR NAME...: as apk-tools 3.0.9, a version constraint is refused ("unable to select
	# package", rc 1); a name gives one empty file NAME-VERSION.apk (the stub classifier does not read it):
	# the version of the simulation, or of the line "NAME VERSION" of fetch.ver (a version that is not the
	# pending one); FETCH_EXTRA: one more file; FETCH_NONE=1: no file (rc 0)
	d=\$3; shift 3; frc=0
	for n in "\$@"; do
		case \$n in *[=~\<\>]*) echo "\${n%%[=~<>]*}: unable to select package (or its dependencies)"; frc=1; continue;; esac
		v=\$(awk -v n="\$n" '\$1 == n { print \$2; exit }' "$T/fetch.ver" 2>/dev/null)
		[ -n "\$v" ] || v=\$(sed -n "s/.* \$n (.* -> \\([^)]*\\)).*/\\1/p" "$T/sim.txt" | head -n 1)
		[ -n "\${FETCH_NONE:-}" ] || : > "\$d/\$n-\$v.apk"
	done
	[ -z "\${FETCH_EXTRA:-}" ] || : > "\$d/\$FETCH_EXTRA"
	ls -A "\$d" > "$T/fetch.seen"
	[ \$frc = 0 ] || exit \$frc
	exit "\${APK_FETCH_RC:-0}";;
"upgrade "|"upgrade --force-missing-repositories")
	# a descriptor of the lock of tsx-autoupdate must not reach apk
	[ -e /proc/self/fd/8 ] && echo "APK-FD8 \$(readlink /proc/self/fd/8)" >> "$T/fd8.log"
	[ -e /proc/self/fd/9 ] && echo "APK-FD9 \$(readlink /proc/self/fd/9)" >> "$T/fd8.log"
	# The state that Home Assistant sees while apk runs.
	cp "$T/run/update-ha-state.json" "$T/during.json" 2>/dev/null; cp "$T/run/update.state" "$T/during.state" 2>/dev/null
	# A good install makes the next board version the installed one.
	if [ "\${APK_UPGRADE_RC:-0}" = 0 ] && [ -f "$T/board.next" ]; then mv "$T/board.next" "$T/board.ver"; fi
	# what apk installs although the simulation did not list it (also after a failed upgrade)
	if [ -f "$T/musl.next" ]; then mv "$T/musl.next" "$T/musl.ver"; fi
	if [ -f "$T/info.empty.next" ]; then mv "$T/info.empty.next" "$T/info.empty"; fi
	if [ -f "$T/libfoo.next" ]; then mv "$T/libfoo.next" "$T/libfoo.ver"; fi
	if [ -f "$T/extra.next" ]; then mv "$T/extra.next" "$T/extra.txt"; fi
	exit "\${APK_UPGRADE_RC:-0}";;
"info -v") [ -f "$T/info.empty" ] && exit 0
	printf 'libfoo-%s-r0\nmusl-%s-r0\ntsx-base-%s-r0\n' "\$(cat "$T/libfoo.ver" 2>/dev/null || echo "\${LIBFOO_INSTALLED:-1.0.0}")" "\$(cat "$T/musl.ver" 2>/dev/null || echo 1.2.5)" "\$(cat "$T/base.ver")"
	# extra.txt: more installed lines (a test removes one by an empty extra.next)
	cat "$T/extra.txt" 2>/dev/null
	# the board package and one of its subpackages (a digit must follow the name)
	# BOARDPKG names the board package (a test of TSX_PKG_PREFIX sets it)
	[ -f "$T/board.ver" ] && printf '%s-%s-r2\n%s-ha-9.9.9-r0\n' "\${BOARDPKG:-tsx-fake-board}" "\$(cat "$T/board.ver")" "\${BOARDPKG:-tsx-fake-board}"
	exit 0;;
esac
exit 0
EOF
cat > "$T/bin/date" <<EOF
#!/bin/sh
if [ "\$1" = -d ]; then shift; exec "$REALDATE" -d "\$@"; fi
case "\$1" in
'+%s') if [ -n "\${NOWEPOCH:-}" ]; then echo "\$NOWEPOCH"; else exec "$REALDATE" +%s; fi;;
'+%F') echo "\${NOWDATE:-2026-01-01}";;
'+%H:%M') echo "\${NOWHHMM:-04:00}";;
'+%Y-%m-%dT%H:%M:%S') echo "\${NOWDATE:-2026-01-01}T\${NOWHHMM:-04:00}:00";;
*) exec "$REALDATE" "\$@";;
esac
EOF
for c in rc-service curl reboot hostname; do
	printf '#!/bin/sh\necho "CALL %s $*" >> "%s/calls"\nexit "${%s_RC:-0}"\n' "$c" "$T" "$(echo "$c" | tr 'a-z-' 'A-Z_')" > "$T/bin/$c"
done
chmod +x "$T/bin"/*

: > "$T/sim.txt"; : > "$T/calls"; : > "$T/apk.calls"
echo 0.3.5 > "$T/board.ver"; echo 0.3.5 > "$T/base.ver"
echo boot-1 > "$T/bootid"
conf() {  # conf MODE AUTO_RESTART: the settings file
	printf 'MODE=%s\nWINDOW=03:00-05:00\nAUTO_RESTART=%s\n' "$1" "$2" > "$T/autoupdate.conf"
}
conf auto on
echo blank > "$T/idled"
echo 'KIOSK_URL="https://ha.example.org"' > "$T/kiosk.conf"
mkdir -p "$T/initd"; : > "$T/initd/kiosk"   # the kiosk service exists (the kiosk and ha profiles)

run() {  # run SUBCOMMAND  (env NOWDATE/NOWHHMM/APK_UPGRADE_RC/etc already exported)
	PATH="$T/bin:$PATH" \
	TSX_AUTOUPDATE_CONF="$T/autoupdate.conf" TSX_BOOT_ID_FILE="$T/bootid" TSX_RUN_DIR="$T/run" TSX_STATE_DIR="${STATE_OVR:-$T/state}" \
	TSX_LOG="$T/tsx-autoupdate.log" TSX_IDLED_STATE="$T/idled" TSX_KIOSK_CONF="$T/kiosk.conf" \
	TSX_BUILD_ID_FILE="$T/buildid" TSX_INITD="$T/initd" TSX_BACKLIGHT_CLASS="$T/bl" TSX_HEALTH_POLL=1 \
	TSX_RUNLEVELS="$T/runlevels" sh "$BIN" "$@"
}
jf() { jq -r "$2" "$1"; }   # jf FILE .jqfilter
chk() { [ "$1" = "$2" ] || { echo "FAIL: $3: got '$1', want '$2'"; fail=1; }; }
reset_calls() { : > "$T/calls"; : > "$T/apk.calls"; }

# ---- 1: nothing pending: no-op ----------------------------------------------
NOWDATE=2026-01-01 NOWHHMM=04:00 run >/dev/null
chk "$(jf "$T/run/update.json" .pending_count)" 0 "1: nothing pending"
chk "$(jf "$T/run/update.json" .reboot_pending)" false "1: no reboot pending"
grep -q '^APK upgrade$' "$T/apk.calls" && { echo "FAIL: 1: installed with nothing pending"; fail=1; }
# The versions are release numbers (the board package), not the package hash.
chk "$(jf "$T/run/update-ha-state.json" .installed_version)/$(jf "$T/run/update-ha-state.json" .latest_version)" 0.3.5/0.3.5 "1: release numbers, nothing pending"
chk "$(jf "$T/run/update-ha-state.json" .release_summary)" "up to date" "1: summary"
chk "$(jf "$T/run/update-ha-state.json" '[.restart_required, .mode, .auto_restart] | join(" ")')" "false auto true" "1: restart_required, mode, auto_restart"
chk "$(cat "$T/run/update.state")" "installed 0.3.5
latest 0.3.5
title TSX tsx packages
summary up to date
in-progress no
restart-required no
mode auto
auto-restart on" "1: update.state"
# The Chromium patch logic is not part of this tool: no Chromium field in the status.
chk "$(jq -r '[keys[] | select(startswith("chromium"))] | length' "$T/run/update.json")" 0 "1: update.json has no chromium field"
chk "$(grep -c chromium "$T/state/fields")" 0 "1: the status file has no chromium field"

# ---- 2: a restart-needing package pending, in window + idle: installs and restarts
printf '(1/2) Upgrading musl (1.2.5-r0 -> 1.2.5-r1)\n(2/2) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"
reset_calls
conf manual on   # the full view (the mode auto hides an update that it installs by itself, see 22)
NOWDATE=2026-01-01 NOWHHMM=12:00 run check >/dev/null
chk "$(jf "$T/run/update.json" .pending_count)" 2 "2: two pending packages"
chk "$(jf "$T/run/update.json" .reboot_pending)" true "2: musl -> restart needed after the install"
# only other packages are pending: the latest version is the installed release plus a note
chk "$(jf "$T/run/update-ha-state.json" .installed_version)/$(jf "$T/run/update-ha-state.json" .latest_version)" "0.3.5/0.3.5 + 2 packages" "2: latest with only other packages pending"
chk "$(jf "$T/run/update-ha-state.json" .release_summary)" "Packages to install:

- musl (1.2.5-r0 -> 1.2.5-r1)
- libfoo (1.0-r0 -> 1.1-r0)

Restart needed after install." "2: the summary is a Markdown list, one package on each line, the restart note on its own line"
chk "$(sed -n 's/^summary //p' "$T/run/update.state")" 'Packages to install:\n\n- musl (1.2.5-r0 -> 1.2.5-r1)\n- libfoo (1.0-r0 -> 1.1-r0)\n\nRestart needed after install.' "2: update.state: the summary on one line, with \\n"
chk "$(wc -l < "$T/run/update.state")" 8 "2: update.state has 8 lines (no raw newline in the summary)"
grep -c 'Packages to install' "$T/run/update-ha-state.json" | grep -qx 1 && [ "$(wc -l < "$T/run/update-ha-state.json")" = 1 ] || { echo "FAIL: 2: update-ha-state.json is not one line"; fail=1; }
chk "$(jf "$T/run/update-ha-state.json" .title)" "TSX tsx packages" "2: title, nothing installed yet"
chk "$(jf "$T/run/update-ha-state.json" .restart_required)" false "2: nothing installed yet"
conf auto on
NOWDATE=2026-01-01 NOWHHMM=04:00 run >/dev/null
grep -q '^APK upgrade$' "$T/apk.calls" || { echo "FAIL: 2: apk upgrade not run"; fail=1; }
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 2: reboot not called inside the window"; fail=1; }
[ -e "$T/state/reboot-marker" ] || { echo "FAIL: 2: reboot-marker not written"; fail=1; }
chk "$(jf "$T/run/update.json" .last_result)" ok "2: last_result ok"
chk "$(jf "$T/run/update.json" .pending_count)/$(jf "$T/run/update.json" .restart_required)" 0/true "2: installed: nothing pending, restart required"

# ---- 2a: only a tsx-* package is pending (a new common release): the services keep the old code, so a restart
rm -f "$T/state/reboot-marker"
echo boot-2 > "$T/bootid"   # the panel restarted: a new boot
printf '(1/1) Upgrading tsx-ha (0.2.1-r0 -> 0.2.2-r0)\n' > "$T/sim.txt"
reset_calls
NOWDATE=2026-01-01 NOWHHMM=12:00 run check >/dev/null
chk "$(jf "$T/run/update.json" .restart_required)" false "2a: a new boot ended the state restart required"
chk "$(jf "$T/run/update.json" .reboot_pending)" true "2a: a tsx-ha upgrade needs a restart"
NOWDATE=2026-01-01 NOWHHMM=04:00 run >/dev/null
grep -q '^APK upgrade$' "$T/apk.calls" || { echo "FAIL: 2a: apk upgrade not run"; fail=1; }
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 2a: no reboot after a tsx-ha install inside the window"; fail=1; }
[ -e "$T/state/reboot-marker" ] || { echo "FAIL: 2a: reboot-marker not written (no health check after the reboot)"; fail=1; }
rm -f "$T/state/reboot-marker"
# the same upgrade with AUTO_RESTART=off: installed, no restart, "restart required" stays
echo boot-3 > "$T/bootid"
conf auto off
reset_calls
NOWDATE=2026-01-01 NOWHHMM=04:00 run >/dev/null
grep -q '^APK upgrade$' "$T/apk.calls" || { echo "FAIL: 2a: AUTO_RESTART=off: not installed"; fail=1; }
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 2a: restarted with AUTO_RESTART=off"; fail=1; }
chk "$(jf "$T/run/update.json" .restart_required)" true "2a: AUTO_RESTART=off: restart required stays"
conf auto on
# AUTO_RESTART comes on later: the next scheduled run restarts (in the window, screen idle)
reset_calls
NOWDATE=2026-01-01 NOWHHMM=04:15 run >/dev/null
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 2a: AUTO_RESTART on later: no restart"; fail=1; }
rm -f "$T/state/reboot-marker"; echo boot-4 > "$T/bootid"
# tsx-keys is a public key: no restart
printf '(1/1) Upgrading tsx-keys (1-r0 -> 1-r1)\n' > "$T/sim.txt"
reset_calls
NOWDATE=2026-01-01 NOWHHMM=04:00 run >/dev/null
chk "$(jf "$T/run/update.json" .restart_required)" false "2a: a tsx-keys upgrade needs no restart"
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 2a: restarted for tsx-keys"; fail=1; }
printf '(1/2) Upgrading musl (1.2.5-r0 -> 1.2.5-r1)\n(2/2) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"

# ---- 3: same pending list, outside the window: must not install -----------
rm -f "$T/state/reboot-marker"
reset_calls
NOWDATE=2026-01-01 NOWHHMM=12:00 run >/dev/null
grep -q '^APK upgrade$' "$T/apk.calls" && { echo "FAIL: 3: installed outside the window"; fail=1; }
grep -q '^APK update' "$T/apk.calls" && { echo "FAIL: 3: the mode auto checked outside the window"; fail=1; }

# ---- 4: in window but the screen is not idle: must not install ------------
echo "on 17" > "$T/idled"
reset_calls
NOWDATE=2026-01-01 NOWHHMM=04:00 run >/dev/null
grep -q '^APK upgrade$' "$T/apk.calls" && { echo "FAIL: 4: installed while not idle"; fail=1; }
grep -q 'not installing now' "$T/tsx-autoupdate.log" || { echo "FAIL: 4: no 'not installing' log line"; fail=1; }
echo blank > "$T/idled"

# ---- 8: status --------------------------------------------------------------
out=$(run status); rc=$?
chk "$rc" 0 "8: status exits 0"
echo "$out" | grep -q '^pending:' || { echo "FAIL: 8: status missing 'pending:'"; fail=1; }
echo "$out" | grep -q '^chromium' && { echo "FAIL: 8: status has a chromium line"; fail=1; }

# ---- 8a: status of a panel that never ran an install or a health check -------
# (the health field and the last install have no value: the lines must say so, not stay blank)
mkdir -p "$T/state-new"; printf 'installed_hash abc123\npending_count 0\n' > "$T/state-new/fields"
out=$(PATH="$T/bin:$PATH" TSX_AUTOUPDATE_CONF="$T/autoupdate.conf" TSX_RUN_DIR="$T/run-new" TSX_STATE_DIR="$T/state-new" \
	TSX_LOG="$T/tsx-autoupdate-new.log" TSX_IDLED_STATE="$T/idled" TSX_KIOSK_CONF="$T/kiosk.conf" TSX_BUILD_ID_FILE="$T/buildid" TSX_INITD="$T/initd" \
	sh "$BIN" status)
echo "$out" | grep -q '^health: *none yet' || { echo "FAIL: 8a: status health line is blank or wrong: $(echo "$out" | grep '^health')"; fail=1; }
echo "$out" | grep -q '^last install: *never$' || { echo "FAIL: 8a: status last install line: $(echo "$out" | grep '^last install')"; fail=1; }

# ---- 8b: status shows a newer LED bar image that waits for a person ---------
# (the package tsx-ledbar-fw writes the file after an upgrade and loads nothing)
out=$(TSX_LEDBAR_FW_PENDING="$T/no-pending" run status)
echo "$out" | grep -q '^LED bar image' && { echo "FAIL: 8b: status shows an LED bar line without a pending file"; fail=1; }
printf 'old=tsx-ledbar 0.1.7\nnew=tsx-ledbar 0.1.8\ndate=2026-10-13 10:00:00\n' > "$T/ledbar-pending"
out=$(TSX_LEDBAR_FW_PENDING="$T/ledbar-pending" run status)
echo "$out" | grep -q '^LED bar image: *newer image waiting (tsx-ledbar 0.1.7 -> tsx-ledbar 0.1.8). Run tsx-ledbar-fw-install to load it.$' || { echo "FAIL: 8b: status LED bar line: $(echo "$out" | grep '^LED bar')"; fail=1; }
grep -q 'ledbar-fw' "$T/calls" "$T/apk.calls" && { echo "FAIL: 8b: status called something for the LED bar"; fail=1; }

# ---- 9: post-reboot health check, OK then FAILED ---------------------------
: > "$T/state/reboot-marker"
cat > "$T/bin/curl" <<EOF
#!/bin/sh
echo "CALL curl \$*" >> "$T/calls"
echo "\${CURL_CODE:-200}"
EOF
chmod +x "$T/bin/curl"
NOWDATE=2026-01-09 NOWHHMM=04:00 CURL_CODE=200 run healthcheck >/dev/null
chk "$(jf "$T/run/update.json" .health)" OK "9: healthy after reboot"
run status | grep -q '^health: *OK$' || { echo "FAIL: 9: status does not show the health result: $(run status | grep '^health')"; fail=1; }
[ -e "$T/state/reboot-marker" ] && { echo "FAIL: 9: reboot-marker not cleared"; fail=1; }

: > "$T/state/reboot-marker"
NOWDATE=2026-01-09 NOWHHMM=04:00 CURL_CODE=000 RC_SERVICE_RC=1 run healthcheck >/dev/null
h=$(jf "$T/run/update.json" .health)
case $h in FAILED*) : ;; *) echo "FAIL: 9: expected a FAILED health after a bad reboot, got '$h'"; fail=1;; esac

# ---- 9a: the console profile has no kiosk service: no check of it, no page
rm -f "$T/initd/kiosk"; reset_calls
: > "$T/state/reboot-marker"
NOWDATE=2026-01-09 NOWHHMM=04:00 CURL_CODE=000 RC_SERVICE_RC=1 run healthcheck >/dev/null
chk "$(jf "$T/run/update.json" .health)" OK "9a: no kiosk service: healthy without it"
grep -q '^CALL rc-service kiosk status' "$T/calls" && { echo "FAIL: 9a: asked for a kiosk service that the profile lacks"; fail=1; }
grep -q '^CALL curl' "$T/calls" && { echo "FAIL: 9a: reached for a page without a kiosk"; fail=1; }
: > "$T/initd/kiosk"; reset_calls

# ---- 9b: panel.conf override (/run/tsx/kiosk.conf) wins over KIOSK_CONF for
# the health-check URL, same precedence as kiosk-session
: > "$T/state/reboot-marker"; : > "$T/calls"
echo 'KIOSK_URL="https://panel.example.net/lovelace/0"' > "$T/run/kiosk.conf"
NOWDATE=2026-01-09 NOWHHMM=04:00 CURL_CODE=200 run healthcheck >/dev/null
grep -q 'CALL curl.*https://panel.example.net/lovelace/0' "$T/calls" || { echo "FAIL: 9b: health check did not use /run/tsx/kiosk.conf's KIOSK_URL override"; fail=1; }
rm -f "$T/run/kiosk.conf"

# ---- 10: this project's repository unreachable: warning, Alpine still installs
rm -f "$T/state/reboot-marker"
cat > "$T/update.txt" <<'U'
WARNING: updating and opening https://tsx-aports.example.org/v3.24/common/armv7/APKINDEX.tar.gz: DNS: name does not exist
WARNING: updating and opening https://tsx-aports.example.org/v3.24/fake/armv7/APKINDEX.tar.gz: DNS: name does not exist
v3.24.2-50-g2d91fef52d8 [https://dl-cdn.alpinelinux.org/alpine/v3.24/main]
2 unavailable, 0 stale; 6093 distinct packages available
U
printf '(1/1) Upgrading libfoo (1.1-r0 -> 1.2-r0)\n' > "$T/sim.txt"
reset_calls
NOWDATE=2026-01-10 NOWHHMM=04:00 APK_UPDATE_RC=2 run >/dev/null
rw=$(jf "$T/run/update.json" .repo_warning)
case $rw in "tsx-aports repository unreachable (https://tsx-aports.example.org/v3.24/common, https://tsx-aports.example.org/v3.24/fake)"*) :;; *) echo "FAIL: 10: repo_warning '$rw'"; fail=1;; esac
grep -q '^APK upgrade --simulate --force-missing-repositories$' "$T/apk.calls" || { echo "FAIL: 10: check did not force past our missing repositories"; fail=1; }
grep -q '^APK upgrade --force-missing-repositories$' "$T/apk.calls" || { echo "FAIL: 10: Alpine updates not installed while our repository is unreachable"; fail=1; }
chk "$(jf "$T/run/update.json" .last_result)" ok "10: Alpine update installed"
jf "$T/run/update-ha-state.json" .release_summary | grep -q 'WARNING: tsx-aports repository unreachable' || { echo "FAIL: 10: HA summary lacks the repository warning"; fail=1; }
run status | grep -q '^repositories:   tsx-aports repository unreachable' || { echo "FAIL: 10: status lacks the repository warning"; fail=1; }

# ---- 11: an Alpine repository unreachable: check only, no install -------------
printf 'WARNING: updating and opening https://dl-cdn.alpinelinux.org/alpine/v3.24/main/armv7/APKINDEX.tar.gz: Connection refused\n' > "$T/update.txt"
reset_calls
NOWDATE=2026-01-10 NOWHHMM=04:00 APK_UPDATE_RC=1 run >/dev/null
grep -E '^APK upgrade( --force-missing-repositories)?$' "$T/apk.calls" && { echo "FAIL: 11: installed while an Alpine repository is unreachable"; fail=1; }
chk "$(jf "$T/run/update.json" .repo_warning | grep -c 'not installing until it is back')" 1 "11: Alpine repository warning"

# ---- 12: all repositories fine again: warning cleared ---------------------------
: > "$T/update.txt"; : > "$T/sim.txt"
NOWDATE=2026-01-10 NOWHHMM=12:00 run check >/dev/null
chk "$(jf "$T/run/update.json" .repo_warning)" "" "12: warning cleared once reachable"
run status | grep -q '^repositories:   ok$' || { echo "FAIL: 12: status does not say repositories ok"; fail=1; }

# ---- 13: a package of the kernel of the board needs a reboot --------------------
printf '(1/1) Upgrading tsx-fake-kernel-lts (6.18.54_git20260928-r1 -> 6.18.55_git20261005-r0)\n' > "$T/sim.txt"
reset_calls
NOWDATE=2026-01-11 NOWHHMM=12:00 run check >/dev/null
chk "$(jf "$T/run/update.json" .reboot_pending)" true "13: the kernel package of the board needs a reboot"
printf '(1/1) Upgrading tsx-other-kernel-lts (6.18.54_git20260928-r1 -> 6.18.55_git20261005-r0)\n' > "$T/sim.txt"
NOWDATE=2026-01-11 NOWHHMM=12:01 run check >/dev/null
chk "$(jf "$T/run/update.json" .reboot_pending)" false "13: the kernel package of another family does not"

# ---- 15: a new package (a new dependency) counts as pending; a new tsx-* package needs a reboot
printf '(1/2) Installing tsx-newsvc (0.3.2-r0)\n(2/2) Upgrading libfoo (1.1-r0 -> 1.2-r0)\n' > "$T/sim.txt"
reset_calls
NOWDATE=2026-01-12 NOWHHMM=12:00 run check >/dev/null
chk "$(jf "$T/run/update.json" .pending_count)" 2 "15: the new package is pending"
chk "$(jf "$T/run/update.json" '.pending[0]')" "tsx-newsvc (none -> 0.3.2-r0)" "15: the new package in the list"
chk "$(jf "$T/run/update.json" .reboot_pending)" true "15: a new tsx-* package needs a reboot"
printf '(1/1) Installing libbar (2.0-r0)\n' > "$T/sim.txt"
NOWDATE=2026-01-12 NOWHHMM=12:01 run check >/dev/null
chk "$(jf "$T/run/update.json" .pending_count)/$(jf "$T/run/update.json" .reboot_pending)" 1/false "15: a new library needs no reboot"
printf '(1/1) Installing tsx-fake-kernel-lts (6.18.55_git20261005-r0)\n' > "$T/sim.txt"
NOWDATE=2026-01-12 NOWHHMM=12:02 run check >/dev/null
chk "$(jf "$T/run/update.json" .reboot_pending)" true "15: a new kernel package of the board needs a reboot"
printf '(1/1) Downgrading tsx-base (0.3.1-r0 -> 0.3.0-r0)\n' > "$T/sim.txt"
NOWDATE=2026-01-12 NOWHHMM=12:03 run check >/dev/null
chk "$(jf "$T/run/update.json" .pending_count)/$(jf "$T/run/update.json" .reboot_pending)" 1/true "15: a downgrade of a tsx-* package counts and needs a reboot"

# ---- 16: no screen state file (an older panel app): the backlight decides ------
printf '(1/1) Upgrading libfoo (1.2-r0 -> 1.3-r0)\n' > "$T/sim.txt"
mv "$T/idled" "$T/idled.saved"
mkdir -p "$T/bl/lcd"; echo 40 > "$T/bl/lcd/brightness"
reset_calls
NOWDATE=2026-01-13 NOWHHMM=04:00 run >/dev/null
grep -q '^APK upgrade$' "$T/apk.calls" && { echo "FAIL: 16: installed with no state file and the backlight on"; fail=1; }
grep -q 'not installing now (in_window=1 idle=0)' "$T/tsx-autoupdate.log" || { echo "FAIL: 16: no idle=0 log line"; fail=1; }
echo 0 > "$T/bl/lcd/brightness"; reset_calls
NOWDATE=2026-01-13 NOWHHMM=04:15 run >/dev/null
grep -q '^APK upgrade$' "$T/apk.calls" || { echo "FAIL: 16: no install with no state file and the backlight at 0"; fail=1; }
mkdir -p "$T/bl/second"; echo 3 > "$T/bl/second/brightness"; reset_calls
NOWDATE=2026-01-13 NOWHHMM=04:30 run >/dev/null
grep -q '^APK upgrade$' "$T/apk.calls" && { echo "FAIL: 16: installed while a second backlight is on"; fail=1; }
rm -rf "$T/bl"; reset_calls
NOWDATE=2026-01-13 NOWHHMM=04:45 run >/dev/null
grep -q '^APK upgrade$' "$T/apk.calls" && { echo "FAIL: 16: installed with no state file and no backlight"; fail=1; }
# A state file wins over the backlight: "on" with a dark backlight is not idle.
mkdir -p "$T/bl/lcd"; echo 0 > "$T/bl/lcd/brightness"; echo "on 12" > "$T/idled"; reset_calls
NOWDATE=2026-01-13 NOWHHMM=04:50 run >/dev/null
grep -q '^APK upgrade$' "$T/apk.calls" && { echo "FAIL: 16: the backlight won over the state file"; fail=1; }
mv "$T/idled.saved" "$T/idled"; rm -rf "$T/bl"

# ---- 17: the reboot marker keeps the Home Assistant state of the panel app ------
mkdir -p "$T/run"
printf 'pid 1\nstarted 100\nfirst_frame 101\nha_connected 110\nha on\n' > "$T/run/panel-app.state"
printf '(1/1) Upgrading tsx-fake-board (0.3.1-r0 -> 0.3.2-r0)\n' > "$T/sim.txt"
rm -f "$T/state/reboot-marker"; reset_calls
NOWDATE=2026-01-14 NOWHHMM=04:00 run >/dev/null
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 17: no reboot for the board package"; fail=1; }
chk "$(cat "$T/state/reboot-marker" 2>/dev/null)" "panel_app_ha on" "17: marker with the Home Assistant state"
printf 'pid 1\nstarted 100\nfirst_frame 101\nha_connected 0\nha off\n' > "$T/run/panel-app.state"
rm -f "$T/state/reboot-marker"; reset_calls
NOWDATE=2026-01-14 NOWHHMM=04:15 run >/dev/null
chk "$(cat "$T/state/reboot-marker" 2>/dev/null)" "panel_app_ha off" "17: marker of a panel app with no Home Assistant"
rm -f "$T/state/reboot-marker" "$T/run/panel-app.state"
: > "$T/sim.txt"

# ---- 18: health check of a panel with the panel app and no kiosk ---------------
rm -f "$T/initd/kiosk"; : > "$T/initd/tsx-panel-app"
mkdir -p "$T/runlevels/default"; ln -sf "$T/initd/tsx-panel-app" "$T/runlevels/default/tsx-panel-app"
sleep 300 & APP=$!
DEAD=$(sh -c 'echo $$')
app_state() {  # app_state PID FIRST_FRAME HA_CONNECTED HA
	printf 'pid %s\nstarted 1000\nfirst_frame %s\nha_connected %s\nha %s\n' "$1" "$2" "$3" "$4" > "$T/run/panel-app.state"
}
hc() {  # hc MARKER-HA TIMEOUT [env...]: one health check after an update reboot
	printf 'panel_app_ha %s\n' "$1" > "$T/state/reboot-marker"
	printf 'ENABLED=1\nWINDOW=03:00-05:00\nREBOOT=auto\nHEALTH_TIMEOUT=%s\n' "$2" > "$T/autoupdate.conf"
	shift 2
	( for kv in "$@"; do export "$kv"; done
	  NOWDATE=2026-01-15 NOWHHMM=04:00 run healthcheck ) >/dev/null 2>&1
	jf "$T/run/update.json" .health
}
reset_calls
app_state "$APP" 1001 1012 on
chk "$(hc on 0)" OK "18: app runs, first frame, Home Assistant again: OK"
grep -q '^CALL rc-service tsx-panel-app status' "$T/calls" || { echo "FAIL: 18: the service of the panel app not checked"; fail=1; }
grep -q '^CALL curl' "$T/calls" && { echo "FAIL: 18: reached for a kiosk page with no kiosk"; fail=1; }
grep -q 'panel app: running, first frame drawn, Home Assistant connected' "$T/tsx-autoupdate.log" || { echo "FAIL: 18: no log line of the app check"; fail=1; }
app_state "$APP" 0 0 off
chk "$(hc on 0)" "FAILED: panel app drew no frame (after 0 s)" "18: no first frame"
app_state "$APP" 1001 0 off
chk "$(hc on 0)" "FAILED: panel app not connected to Home Assistant (after 0 s)" "18: Home Assistant before the update, none after"
chk "$(hc off 0)" OK "18: no Home Assistant before the update: not needed after"
app_state "$DEAD" 1001 1012 on
chk "$(hc on 0)" "FAILED: panel app process $DEAD not running (after 0 s)" "18: the process of the state file is gone"
rm -f "$T/run/panel-app.state"
chk "$(hc off 0)" "FAILED: panel app wrote no state (after 0 s)" "18: no state file"
app_state "$APP" 1001 1012 on
chk "$(hc on 0 RC_SERVICE_RC=1)" "FAILED: panel app service not running (after 0 s)" "18: the service is stopped"
[ -e "$T/state/reboot-marker" ] && { echo "FAIL: 18: reboot-marker not cleared"; fail=1; }
# The check waits for the app: the first frame comes 2 s after the start of the check.
app_state "$APP" 0 0 off
( sleep 2; app_state "$APP" 1003 1012 on ) &
t0=$(date +%s)
chk "$(hc on 20)" OK "18: the check waits for the first frame and Home Assistant"
t1=$(date +%s)
[ $((t1 - t0)) -lt 15 ] || { echo "FAIL: 18: the check did not end when the app was fine ($((t1 - t0)) s)"; fail=1; }
# An empty marker (an older tsx-autoupdate rebooted the panel): no Home Assistant needed.
app_state "$APP" 1001 0 off
: > "$T/state/reboot-marker"
printf 'ENABLED=1\nWINDOW=03:00-05:00\nREBOOT=auto\nHEALTH_TIMEOUT=0\n' > "$T/autoupdate.conf"
NOWDATE=2026-01-15 NOWHHMM=04:00 run healthcheck >/dev/null 2>&1
chk "$(jf "$T/run/update.json" .health)" OK "18: an empty marker needs no Home Assistant"
# A kiosk and the panel app: both are checked.
: > "$T/initd/kiosk"; app_state "$APP" 1001 1012 on
h=$(hc on 0 CURL_CODE=000)
case $h in "FAILED: page not reachable"*) :;; *) echo "FAIL: 18: kiosk page failure lost with the panel app: '$h'"; fail=1;; esac
app_state "$APP" 0 0 off
h=$(hc on 0 CURL_CODE=200)
chk "$h" "FAILED: panel app drew no frame (after 0 s)" "18: kiosk fine, app without a frame"
# ---- 19: the package is there, but the service is in no runlevel (a kiosk
# panel with tsx-panel-app installed): the app is not checked, no wait.
rm -f "$T/runlevels/default/tsx-panel-app"; reset_calls
app_state "$APP" 0 0 off
t0=$(date +%s)
h=$(hc on 20 CURL_CODE=200)
t1=$(date +%s)
chk "$h" OK "19: the panel app service is in no runlevel: not checked"
[ $((t1 - t0)) -lt 10 ] || { echo "FAIL: 19: the check waited for an app that the boot does not start ($((t1 - t0)) s)"; fail=1; }
grep -q '^CALL rc-service tsx-panel-app' "$T/calls" && { echo "FAIL: 19: the panel app service was checked"; fail=1; }
# In another runlevel (boot): checked again.
mkdir -p "$T/runlevels/boot"; ln -sf "$T/initd/tsx-panel-app" "$T/runlevels/boot/tsx-panel-app"
chk "$(hc on 0 CURL_CODE=200)" "FAILED: panel app drew no frame (after 0 s)" "19: the service in the boot runlevel is checked"
rm -f "$T/runlevels/boot/tsx-panel-app"
kill "$APP" 2>/dev/null; wait "$APP" 2>/dev/null
rm -f "$T/initd/tsx-panel-app" "$T/run/panel-app.state"
printf 'ENABLED=1\nWINDOW=03:00-05:00\nREBOOT=auto\n' > "$T/autoupdate.conf"

# ---- 20: modes, install now, versions and "restart required" across a boot ----
reset_state() {  # a panel that booted with the board 0.3.5, nothing pending
	rm -rf "$T/state" "$T/run" "$T/state/reboot-marker"; : > "$T/sim.txt"; : > "$T/update.txt"
	echo 0.3.5 > "$T/board.ver"; rm -f "$T/board.next"; echo 0.3.5 > "$T/base.ver"
	rm -f "$T/musl.ver" "$T/musl.next" "$T/info.empty" "$T/info.empty.next" "$T/libfoo.ver" "$T/libfoo.next" "$T/extra.txt" "$T/extra.next"
	echo "boot-$1" > "$T/bootid"; echo blank > "$T/idled"; reset_calls
}
SIM_BOARD='(1/2) Upgrading tsx-fake-board (0.3.5-r2 -> 0.3.6-r0)\n(2/2) Upgrading tsx-base (0.3.5-r0 -> 0.3.6-r0)\n'
ha() { jf "$T/run/update-ha-state.json" "$1"; }

# 20a: the release of the board package, the latest release, the summary
reset_state 20; conf manual on
printf "$SIM_BOARD" > "$T/sim.txt"
NOWDATE=2026-02-01 NOWHHMM=12:00 run check >/dev/null
chk "$(ha .installed_version)/$(ha .latest_version)" 0.3.5/0.3.6 "20a: board package: installed 0.3.5, latest 0.3.6 (a subpackage and tsx-base do not count)"
chk "$(ha .release_summary)" "Packages to install:

- tsx-fake-board (0.3.5-r2 -> 0.3.6-r0)
- tsx-base (0.3.5-r0 -> 0.3.6-r0)

Restart needed after install." "20a: summary: a Markdown list, one package on each line"
chk "$(sed -n 's/^summary //p' "$T/run/update.state" | sed 's/\\n/\
/g')" "$(ha .release_summary)" "20a: update.state has the same summary (\\n for a newline)"
# one pending package that is not the board package
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"
NOWDATE=2026-02-01 NOWHHMM=12:01 run check >/dev/null
chk "$(ha .latest_version)" "0.3.5 + 1 package" "20a: one other package pending"
# a panel with no board package: tsx-base carries the release
rm -f "$T/board.ver"; printf '(1/1) Upgrading tsx-base (0.3.5-r0 -> 0.3.6-r0)\n' > "$T/sim.txt"
NOWDATE=2026-02-01 NOWHHMM=12:02 run check >/dev/null
chk "$(ha .installed_version)/$(ha .latest_version)" 0.3.5/0.3.6 "20a: no board package: tsx-base gives the release"
echo 0.3.5 > "$T/board.ver"

# 20b: manual mode checks on the schedule and never installs by itself
reset_state 21
printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
conf manual on
NOWDATE=2026-02-02 NOWHHMM=04:00 run >/dev/null
chk "$(jf "$T/run/update.json" .pending_count)" 2 "20b: manual: the schedule checks"
chk "$(ha .latest_version)" 0.3.6 "20b: manual: Home Assistant sees the update"
grep -q '^APK upgrade$' "$T/apk.calls" && { echo "FAIL: 20b: manual mode installed by itself"; fail=1; }
grep -q 'manual mode: not installing' "$T/tsx-autoupdate.log" || { echo "FAIL: 20b: no log line of the manual mode"; fail=1; }
chk "$(ha '[.mode, .auto_restart] | join(" ")')" "manual true" "20b: mode in the status"

# 20c: install from Home Assistant in manual mode: at once, screen on, outside the window; AUTO_RESTART=off
echo "on 40" > "$T/idled"; conf manual off; reset_calls
NOWDATE=2026-02-02 NOWHHMM=12:00 run now >/dev/null
grep -q '^APK upgrade$' "$T/apk.calls" || { echo "FAIL: 20c: install now did not install"; fail=1; }
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20c: restarted with AUTO_RESTART=off"; fail=1; }
chk "$(ha .installed_version)/$(ha .latest_version)" "0.3.5/0.3.6 (restart required)" "20c: installed stays the running release, latest is the new one and says restart required"
chk "$(ha .release_summary)" "Installed. Restart the panel to finish the update.

Press Install, or the Restart button, to restart the panel now." "20c: summary: starts with the installed note"
chk "$(ha .title)" "Restart required to finish 0.3.6" "20c: the title says restart required"
chk "$(sed -n 's/^title //p' "$T/run/update.state")" "Restart required to finish 0.3.6" "20c: update.state: the title"
chk "$(sed -n 's/^summary //p' "$T/run/update.state")" 'Installed. Restart the panel to finish the update.\n\nPress Install, or the Restart button, to restart the panel now.' "20c: update.state: the summary"
# while apk ran, Home Assistant saw the install in progress (a spinner)
chk "$(jf "$T/during.json" '[.in_progress, .title, .latest_version] | join("|")')" "true|TSX tsx packages|0.3.6" "20c: during the install: in_progress, the old title"
grep -q '^in-progress yes$' "$T/during.state" || { echo "FAIL: 20c: update.state had no in-progress yes during the install"; fail=1; }
jf "$T/during.json" .release_summary | head -1 | grep -qx 'Installing the packages. Do not switch the panel off.' || { echo "FAIL: 20c: the summary does not say Installing while apk runs"; fail=1; }
chk "$(ha .in_progress)" false "20c: in_progress ends"
chk "$(ha .restart_required)" true "20c: restart required"
chk "$(grep -c '^restart-required yes$' "$T/run/update.state")" 1 "20c: update.state: restart required"
chk "$(jf "$T/run/update.json" .pending_count)" 0 "20c: nothing pending after the install"
# the next scheduled check keeps the state (the packages are installed, the board is 0.3.6 now)
: > "$T/sim.txt"; NOWDATE=2026-02-02 NOWHHMM=12:15 run check >/dev/null
chk "$(ha .installed_version)/$(ha .latest_version)/$(ha .restart_required)" "0.3.5/0.3.6 (restart required)/true" "20c: a later check keeps the state"
chk "$(ha .title)" "Restart required to finish 0.3.6" "20c: a later check keeps the title"
# auto mode with AUTO_RESTART=off: the schedule restarts nothing
conf auto off; echo blank > "$T/idled"; reset_calls
NOWDATE=2026-02-02 NOWHHMM=04:00 run >/dev/null
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20c: the schedule restarted with AUTO_RESTART=off"; fail=1; }
# Install on the entry "restart required": it restarts the panel (any mode, any time)
echo "on 40" > "$T/idled"; reset_calls
NOWDATE=2026-02-02 NOWHHMM=12:30 run now >/dev/null
grep -q '^APK upgrade$' "$T/apk.calls" && { echo "FAIL: 20c: install on a restart entry ran apk upgrade"; fail=1; }
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20c: install on the restart entry did not restart"; fail=1; }
[ -e "$T/state/reboot-marker" ] || { echo "FAIL: 20c: no reboot-marker for the health check"; fail=1; }

# 20d: the fake boot: the running release is the installed release, the state is gone
echo boot-22 > "$T/bootid"; rm -f "$T/state/reboot-marker"
NOWDATE=2026-02-02 NOWHHMM=12:40 run boot >/dev/null
chk "$(ha .installed_version)/$(ha .latest_version)/$(ha .restart_required)/$(ha .release_summary)/$(ha .title)" "0.3.6/0.3.6/false/up to date/TSX tsx packages" "20d: after the boot: the normal title and notes"
chk "$(grep -c '^restart-required no$' "$T/run/update.state")" 1 "20d: update.state after the boot"
# the same boot id again changes nothing
NOWDATE=2026-02-02 NOWHHMM=12:41 run boot >/dev/null
chk "$(ha .installed_version)" 0.3.6 "20d: the same boot: no new record"

# 20e: install from Home Assistant with AUTO_RESTART=on: restarts right after, outside the window, in manual mode
reset_state 23
printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
conf manual on; echo "on 40" > "$T/idled"
NOWDATE=2026-02-03 NOWHHMM=12:00 run now >/dev/null
grep -q '^APK upgrade$' "$T/apk.calls" || { echo "FAIL: 20e: install now did not install"; fail=1; }
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20e: no restart after install now with AUTO_RESTART=on"; fail=1; }
chk "$(cat "$T/state/reboot-marker" 2>/dev/null)" "panel_app_ha " "20e: marker for the health check"
# an automatic install outside the window does not happen, in auto mode
reset_state 24
printf "$SIM_BOARD" > "$T/sim.txt"; conf auto on
NOWDATE=2026-02-03 NOWHHMM=12:00 run >/dev/null
grep -q '^APK upgrade$' "$T/apk.calls" && { echo "FAIL: 20e: auto mode installed outside the window"; fail=1; }
# a failed apk upgrade: no restart, no restart required
reset_state 25
printf "$SIM_BOARD" > "$T/sim.txt"; conf auto on
NOWDATE=2026-02-03 NOWHHMM=04:00 APK_UPGRADE_RC=3 run >/dev/null
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20e: restarted after a failed install"; fail=1; }
chk "$(ha .restart_required)/$(jf "$T/run/update.json" .last_result)" "false/apk upgrade rc=3" "20e: failed install"
chk "$(ha .latest_version)" 0.3.5 "20e: in the window the panel tries again by itself: no update shown"
NOWDATE=2026-02-03 NOWHHMM=05:15 run >/dev/null
chk "$(ha .latest_version)" 0.3.6 "20e: after the window the failed update shows"

# 20f: the settings: new keys, old keys, the override of panel.conf, bad values
cfg() { printf '%s' "$1" > "$T/autoupdate.conf"; }
get() { PATH="$T/bin:$PATH" TSX_AUTOUPDATE_CONF="$T/autoupdate.conf" TSX_AUTOUPDATE_OVERRIDE="$T/override.conf" TSX_LOG="$T/get.log" sh "$BIN" get "$1"; }
rm -f "$T/override.conf"
cfg 'ENABLED=1
REBOOT=auto
'; chk "$(get mode)/$(get auto-restart)" auto/on "20f: old keys, defaults"
cfg 'ENABLED=0
REBOOT=never
'; chk "$(get mode)/$(get auto-restart)" manual/off "20f: old keys: ENABLED=0 is manual, REBOOT=never is off"
cfg 'ENABLED=0
'; chk "$(get mode)/$(get auto-restart)" manual/on "20f: old key ENABLED=0 alone, over the package defaults"
cfg 'REBOOT=never
'; chk "$(get mode)/$(get auto-restart)" auto/off "20f: old key REBOOT=never alone, over the package defaults"
cfg 'ENABLED=0
REBOOT=never
MODE=auto
AUTO_RESTART=on
'; chk "$(get mode)/$(get auto-restart)" auto/on "20f: the new keys win over the old keys"
cfg ''; chk "$(get mode)/$(get auto-restart)" auto/on "20f: an empty file: auto, on"
cfg 'MODE=auto
AUTO_RESTART=on
'; printf 'MODE="manual"\nAUTO_RESTART="off"\n' > "$T/override.conf"
chk "$(get mode)/$(get auto-restart)" manual/off "20f: the override of panel.conf wins"
cfg 'MODE=bogus
AUTO_RESTART=maybe
'; rm -f "$T/override.conf"
chk "$(get mode)/$(get auto-restart)" auto/on "20f: bad values: auto, on"
PATH="$T/bin:$PATH" TSX_AUTOUPDATE_CONF="$T/autoupdate.conf" sh "$BIN" get nothing >/dev/null 2>&1; chk $? 2 "20f: get of an unknown name"
conf auto on
# refresh writes the status again after a change of the settings, with no apk call
reset_state 26
NOWDATE=2026-02-04 NOWHHMM=12:00 run check >/dev/null
printf 'MODE="manual"\nAUTO_RESTART="off"\n' > "$T/run/autoupdate.conf"; reset_calls
NOWDATE=2026-02-04 NOWHHMM=12:01 TSX_AUTOUPDATE_OVERRIDE="$T/run/autoupdate.conf" run refresh >/dev/null
chk "$(grep -E '^(mode|auto-restart) ' "$T/run/update.state" | tr '\n' ' ')" "mode manual auto-restart off " "20f: refresh: update.state"
chk "$(ha '[.mode, .auto_restart] | join(" ")')" "manual false" "20f: refresh: JSON"
chk "$(wc -l < "$T/apk.calls")" 0 "20f: refresh calls no apk"
rm -f "$T/run/autoupdate.conf"
out=$(run status); echo "$out" | grep -q '^mode: *auto (automatic restart on)$' || { echo "FAIL: 20f: status mode line: $(echo "$out" | grep '^mode')"; fail=1; }
echo "$out" | grep -q '^installed: *0.3.5' || { echo "FAIL: 20f: status installed line"; fail=1; }
conf auto on

# 20g: an install that leaves the release number as it is (only tsx-base changes): the title and latest still say restart required
reset_state 27
printf '(1/1) Upgrading tsx-base (0.3.5-r0 -> 0.3.5-r1)\n' > "$T/sim.txt"
conf manual off; echo "on 40" > "$T/idled"
NOWDATE=2026-02-05 NOWHHMM=12:00 run now >/dev/null
chk "$(ha '[.installed_version, .latest_version, .title, .restart_required] | join("|")')" "0.3.5|0.3.5 (restart required)|Restart required to finish the update|true" "20g: same release: installed, latest and title"
chk "$(ha .release_summary | head -1)" "Installed. Restart the panel to finish the update." "20g: the notes start with the installed note"
# 20h: a restart is required and another package waits: both are in the notes
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"
NOWDATE=2026-02-05 NOWHHMM=12:10 run check >/dev/null
chk "$(ha .release_summary)" "Installed. Restart the panel to finish the update.

Also pending:

- libfoo (1.0-r0 -> 1.1-r0)" "20h: restart required and one package pending" 
chk "$(ha '[.latest_version, .title] | join("|")')" "0.3.5 + 1 package|Restart required to finish the update" "20h: latest and title"
# 20i: a repository warning is its own paragraph
printf 'WARNING: updating and opening https://x.example/tsx/common/x86/APKINDEX.tar.gz: temporary error\n' > "$T/update.txt"
: > "$T/sim.txt"
NOWDATE=2026-02-05 NOWHHMM=12:20 run check >/dev/null
ha .release_summary | tail -1 | grep -q '^WARNING: tsx-aports repository unreachable' || { echo "FAIL: 20i: the warning is not the last line of the notes"; fail=1; }
ha .release_summary | sed -n 4p | grep -q '^$' || { echo "FAIL: 20i: no blank line before the warning"; fail=1; }
: > "$T/update.txt"
conf auto on

# 20j: TSX_PKG_PREFIX names the packages of the board family
# Without the value, the prefix is tsx-$TSX_FAMILY. The made-up board does not set it.
reset_state 22; conf manual on
printf '(1/2) Upgrading cp-board (0.3.5-r2 -> 0.3.6-r0)\n(2/2) Upgrading tsx-base (0.3.5-r0 -> 0.3.6-r0)\n' > "$T/sim.txt"
NOWDATE=2026-02-06 NOWHHMM=12:00 run check >/dev/null
chk "$(ha .installed_version)/$(ha .latest_version)" "0.3.5/0.3.5 + 2 packages" "20j: default prefix: cp-board is not the board package"
TSX_PKG_PREFIX=cp BOARDPKG=cp-board NOWDATE=2026-02-06 NOWHHMM=12:01 run check >/dev/null
chk "$(ha .installed_version)/$(ha .latest_version)" 0.3.5/0.3.6 "20j: prefix cp: cp-board carries the release"
printf '(1/1) Upgrading cp-board (0.3.5-r2 -> 0.3.6-r0)\n' > "$T/sim.txt"
TSX_PKG_PREFIX=cp BOARDPKG=cp-board NOWDATE=2026-02-06 NOWHHMM=12:02 run check >/dev/null
chk "$(jf "$T/run/update.json" .reboot_pending)" true "20j: prefix cp: a package of the prefix needs a restart"
printf '(1/1) Upgrading cp-kernel-lts (6.18.54-r1 -> 6.18.55-r0)\n' > "$T/sim.txt"
TSX_PKG_PREFIX=cp NOWDATE=2026-02-06 NOWHHMM=12:03 run check >/dev/null
chk "$(jf "$T/run/update.json" .reboot_pending)" true "20j: prefix cp: the kernel package of the prefix needs a restart"
printf '(1/1) Upgrading tsx-fake-board (0.3.5-r2 -> 0.3.6-r0)\n' > "$T/sim.txt"
TSX_PKG_PREFIX=cp NOWDATE=2026-02-06 NOWHHMM=12:04 run check >/dev/null
chk "$(ha .latest_version)" "0.3.5 + 1 package" "20j: prefix cp: tsx-fake-board is not the board package"
reset_state 23; conf auto on

# 20k: tsx_board_pre_update runs before the first change and can stop the install
HOOK="$T/hook.out"
reset_state 24; rm -f "$HOOK"
printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
export TSX_FAKE_PRE_UPDATE=$HOOK TSX_FAKE_PRE_UPDATE_PEEK=$T/apk.calls
TSX_FAKE_PRE_UPDATE_RC=0 NOWDATE=2026-02-07 NOWHHMM=12:00 run check >/dev/null
chk "$(cat "$HOOK" 2>/dev/null | wc -l)" 0 "20k: a check does not call the hook"
TSX_FAKE_PRE_UPDATE_RC=0 NOWDATE=2026-02-07 NOWHHMM=12:01 run now >/dev/null
chk "$(cat "$HOOK" 2>/dev/null | tr '\n' ' ')" "0 " "20k: the hook ran once, before the first apk upgrade"
grep -q '^APK upgrade$' "$T/apk.calls" || { echo "FAIL: 20k: no apk upgrade after a good hook"; fail=1; }
# a hook that fails: no upgrade, a log line, the update stays pending
reset_state 25; rm -f "$HOOK"
printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
TSX_FAKE_PRE_UPDATE_RC=3 NOWDATE=2026-02-07 NOWHHMM=12:10 run check >/dev/null
TSX_FAKE_PRE_UPDATE_RC=3 NOWDATE=2026-02-07 NOWHHMM=12:11 run now >/dev/null
chk "$(wc -l < "$HOOK")" 1 "20k: the failing hook ran once"
grep -q '^APK upgrade *$' "$T/apk.calls" && { echo "FAIL: 20k: apk upgrade ran after a failed hook"; fail=1; }
grep -q 'ABORTED, tsx_board_pre_update failed rc=3' "$T/tsx-autoupdate.log" || { echo "FAIL: 20k: no log line for the failed hook"; fail=1; }
chk "$(sed -n 's/^last_result //p' "$T/state/fields")" "pre-update hook rc=3" "20k: last_result names the hook"
chk "$(jf "$T/run/update.json" .pending_count)" 2 "20k: the update stays pending"
chk "$(jf "$T/run/update.json" .in_progress)" false "20k: no install in progress"
# nothing pending: the hook does not run
reset_state 26; rm -f "$HOOK"
TSX_FAKE_PRE_UPDATE_RC=0 NOWDATE=2026-02-07 NOWHHMM=12:20 run check >/dev/null
TSX_FAKE_PRE_UPDATE_RC=0 NOWDATE=2026-02-07 NOWHHMM=12:21 run now >/dev/null
[ ! -s "$HOOK" ] || { echo "FAIL: 20k: the hook ran with nothing to install"; fail=1; }
unset TSX_FAKE_PRE_UPDATE TSX_FAKE_PRE_UPDATE_PEEK
reset_state 27

# 20l: tsx_board_post_update runs after apk upgrade and before the restart
# a board without the hook: no field value, no status line, no change of the JSON keys
# (each part starts with an empty log; the fake apk offers the same packages
# until sim.txt is emptied)
reset_state 30; rm -f "$HOOK"; : > "$T/tsx-autoupdate.log"
printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
conf manual on
NOWDATE=2026-02-08 NOWHHMM=12:00 run now >/dev/null
chk "$(sed -n 's/^post_update //p' "$T/state/fields")" "" "20l: no hook: the field post_update stays empty"
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l: no hook: no restart"; fail=1; }
run status | grep -q '^board step' && { echo "FAIL: 20l: no hook: status shows a board step line"; fail=1; }
chk "$(jq -r 'keys | join(",")' "$T/run/update.json")" "auto_restart,health,in_progress,installed_version,last_check,last_install,last_result,latest_version,mode,package_hash,pending,pending_count,reboot_pending,repo_warning,restart_required" "20l: no hook: the keys of update.json"
chk "$(jq -r 'keys | join(",")' "$T/run/update-ha-state.json")" "auto_restart,in_progress,installed_version,latest_version,mode,release_summary,restart_required,title" "20l: no hook: the keys of update-ha-state.json"
grep -q 'post_update\|post-update' "$T/tsx-autoupdate.log" && { echo "FAIL: 20l: no hook: a post-update log line"; fail=1; }
out=$(run post-update); rc=$?
chk "$rc" 0 "20l: no hook: post-update exits 0"
case $out in *"no step after an install"*) :;; *) echo "FAIL: 20l: no hook: post-update says '$out'"; fail=1;; esac

PU="$T/post.out"
export TSX_FAKE_PRE_UPDATE=$HOOK TSX_FAKE_PRE_UPDATE_PEEK=$T/apk.calls TSX_FAKE_POST_UPDATE=$PU TSX_FAKE_POST_UPDATE_FIELDS=$T/state/fields
pu_state() { sed -n 's/^post_update //p' "$T/state/fields"; }
# 20l-1: status 0: the hook runs once, after the apk upgrade, while the install is in progress, then the restart
reset_state 31; rm -f "$HOOK" "$PU"; : > "$T/tsx-autoupdate.log"
printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
conf manual on
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-08 NOWHHMM=12:10 run now >/dev/null
chk "$(cat "$HOOK" 2>/dev/null | tr '\n' ' ')" "0 " "20l-1: the pre hook ran before the apk upgrade"
chk "$(cat "$PU" 2>/dev/null | tr '\n' ' ')" "1 1 " "20l-1: the post hook ran once, after the apk upgrade, with in_progress 1"
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-1: no restart after a good post hook"; fail=1; }
chk "$(pu_state)/$(jf "$T/run/update.json" .last_result)" "/ok" "20l-1: post_update empty, last_result ok"
grep -q 'fake post-update hook rc=0' "$T/tsx-autoupdate.log" || { echo "FAIL: 20l-1: the output of the hook is not in the log"; fail=1; }
grep -q 'tsx_board_post_update done' "$T/tsx-autoupdate.log" || { echo "FAIL: 20l-1: no log line of the hook"; fail=1; }
# the order in the log: apk upgrade, the hook, the restart
o=$(grep -n -e 'installing (now' -e 'running tsx_board_post_update' -e '^.*restarting for' "$T/tsx-autoupdate.log" | cut -d: -f1 | tr '\n' ' ')
set -- $o; [ $# = 3 ] && [ "$1" -lt "$2" ] && [ "$2" -lt "$3" ] || { echo "FAIL: 20l-1: the log order is not install, hook, restart ($o)"; fail=1; }
# a check alone never calls the post hook
rm -f "$PU"; reset_calls
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-08 NOWHHMM=12:11 run check >/dev/null
[ ! -s "$PU" ] || { echo "FAIL: 20l-1: a check called the post hook"; fail=1; }

# 20l-2: status 0 with AUTO_RESTART=off: no restart, the state "restart required"
reset_state 32; rm -f "$PU"
printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
conf manual off
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-08 NOWHHMM=12:20 run now >/dev/null
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-2: restarted with AUTO_RESTART=off"; fail=1; }
chk "$(ha .restart_required)/$(ha .title)" "true/Restart required to finish 0.3.6" "20l-2: a good hook gives the normal restart required state"
# a package that needs no restart: the hook runs, no restart
reset_state 33; rm -f "$PU"
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"; conf manual on
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-08 NOWHHMM=12:25 run now >/dev/null
chk "$(cat "$PU" 2>/dev/null | wc -l)" 1 "20l-2: the hook runs also when no restart is needed"
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-2: restarted for libfoo"; fail=1; }

# 20l-3: status 1: no restart, retry state, Home Assistant asks for no restart; the next install runs the hook again
reset_state 34; rm -f "$PU" "$HOOK"
printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
conf manual on
TSX_FAKE_POST_UPDATE_RC=1 NOWDATE=2026-02-08 NOWHHMM=12:30 run now >/dev/null
: > "$T/sim.txt"
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-3: restarted after the post hook failed with 1"; fail=1; }
chk "$(pu_state)" "retry 1" "20l-3: post_update retry 1"
chk "$(jf "$T/run/update.json" .last_result)" "post-update hook rc=1" "20l-3: last_result names the post hook"
chk "$(jf "$T/run/update.json" .pending_count)/$(jf "$T/run/update.json" .in_progress)" "0/false" "20l-3: the packages are installed, no install in progress"
chk "$(ha '[.installed_version, .latest_version, .title, .restart_required] | join("|")')" "0.3.5|0.3.6 (not finished)|Update not finished|false" "20l-3: Home Assistant: not finished, no restart asked"
chk "$(ha .release_summary)" "The packages are installed, but the board step after the install failed (exit status 1: fake meaning 1). The panel did not restart.

Press Install to try the step again." "20l-3: the notes"
chk "$(grep -c '^restart-required no$' "$T/run/update.state")" 1 "20l-3: update.state: no restart required"
grep -q 'post-update: FAILED, tsx_board_post_update rc=1. No restart' "$T/tsx-autoupdate.log" || { echo "FAIL: 20l-3: no log line of the failed hook"; fail=1; }
run status | grep -q '^board step: *FAILED (exit status 1). Do not restart. The next install runs it again$' || { echo "FAIL: 20l-3: status: $(run status | grep '^board step')"; fail=1; }
# a check keeps the state; the schedule outside the window does nothing
conf auto on; reset_calls; rm -f "$PU"
NOWDATE=2026-02-08 NOWHHMM=12:40 run check >/dev/null
chk "$(pu_state)/$(ha .title)" "retry 1/Update not finished" "20l-3: a check keeps the retry state"
NOWDATE=2026-02-08 NOWHHMM=12:41 run >/dev/null
[ ! -s "$PU" ] || { echo "FAIL: 20l-3: the schedule outside the window ran the hook"; fail=1; }
# the schedule in the window with AUTO_RESTART on and restart required: the hook again, still 1: no restart
TSX_FAKE_POST_UPDATE_RC=1 NOWDATE=2026-02-09 NOWHHMM=04:00 run >/dev/null
chk "$(cat "$PU" 2>/dev/null | tr '\n' ' ')" "0 1 " "20l-3: the window ran the hook alone (no apk upgrade), in progress"
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-3: the window restarted while the post hook fails"; fail=1; }
grep -E -q '^APK upgrade( --force-missing-repositories)?$' "$T/apk.calls" && { echo "FAIL: 20l-3: apk upgrade with nothing pending"; fail=1; }
chk "$(cat "$HOOK" 2>/dev/null | tr "\n" " ")" "0 " "20l-3: the pre hook did not run for a new try of the post hook"
# Install from Home Assistant, status 0 now: the hook alone, then the restart (AUTO_RESTART on)
conf manual on; reset_calls; rm -f "$PU"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-09 NOWHHMM=12:00 run now >/dev/null
chk "$(cat "$PU" 2>/dev/null | tr '\n' ' ')" "0 1 " "20l-3: Install ran the hook again"
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-3: no restart after the hook succeeded on the new try"; fail=1; }
chk "$(pu_state)/$(jf "$T/run/update.json" .last_result)" "/ok" "20l-3: the new try cleared the state"
# the same with AUTO_RESTART=off: the state restart required, then Install restarts
reset_state 35; rm -f "$PU"
printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"; conf manual off
TSX_FAKE_POST_UPDATE_RC=1 NOWDATE=2026-02-09 NOWHHMM=12:10 run now >/dev/null
: > "$T/sim.txt"; reset_calls
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-09 NOWHHMM=12:11 run now >/dev/null
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-3: AUTO_RESTART=off: restarted after the new try"; fail=1; }
chk "$(ha .restart_required)/$(ha .title)" "true/Restart required to finish 0.3.6" "20l-3: AUTO_RESTART=off: restart required after the new try"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-09 NOWHHMM=12:12 run now >/dev/null
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-3: Install on restart required did not restart"; fail=1; }
# a retry with new pending packages: the full install, the hook once after the apk upgrade
reset_state 36; rm -f "$PU" "$HOOK"
printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"; conf manual on
TSX_FAKE_POST_UPDATE_RC=1 NOWDATE=2026-02-09 NOWHHMM=12:20 run now >/dev/null
printf '(1/1) Upgrading tsx-fake-board (0.3.6-r0 -> 0.3.7-r0)\n' > "$T/sim.txt"; echo 0.3.7 > "$T/board.next"; reset_calls; rm -f "$PU"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-09 NOWHHMM=12:21 run now >/dev/null
chk "$(cat "$PU" 2>/dev/null | tr '\n' ' ')" "1 1 " "20l-3: with new packages the hook runs once, after the apk upgrade"
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-3: no restart after the new install"; fail=1; }
chk "$(pu_state)" "" "20l-3: the new install cleared the state"

# 20l-4: another status (21, 30): held. No restart, no install, no new try, until tsx-autoupdate post-update
for prc in 21 30; do
	reset_state 37; rm -f "$PU" "$HOOK"; : > "$T/tsx-autoupdate.log"
	printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"; conf manual on
	TSX_FAKE_POST_UPDATE_RC=$prc NOWDATE=2026-02-10 NOWHHMM=12:00 run now >/dev/null
	: > "$T/sim.txt"
	grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-4: restarted after the post hook failed with $prc"; fail=1; }
	chk "$(pu_state)/$(jf "$T/run/update.json" .last_result)" "hold $prc/post-update hook rc=$prc (held)" "20l-4: rc $prc: held"
	chk "$(ha '[.latest_version, .title, .restart_required] | join("|")')" "0.3.6 (not finished)|Update stopped: check the panel|false" "20l-4: rc $prc: Home Assistant"
	ha .release_summary | head -1 | grep -qx "The packages are installed, but the board step after the install failed (exit status $prc: fake meaning $prc). Do not restart and do not switch off the panel." || { echo "FAIL: 20l-4: rc $prc: notes $(ha .release_summary | head -1)"; fail=1; }
	grep -q "HELD: no restart, no install and no new try" "$T/tsx-autoupdate.log" || { echo "FAIL: 20l-4: rc $prc: no HELD log line"; fail=1; }
	run status | grep -q "^board step: *FAILED (exit status $prc), held. Do not restart. Check the panel, then run tsx-autoupdate post-update$" || { echo "FAIL: 20l-4: rc $prc: status"; fail=1; }
	# Install, the window, and new pending packages: nothing runs
	reset_calls; rm -f "$PU" "$HOOK"
	TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-10 NOWHHMM=12:10 run now >/dev/null
	printf '(1/1) Upgrading tsx-fake-board (0.3.6-r0 -> 0.3.7-r0)\n' > "$T/sim.txt"; conf auto on
	TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-11 NOWHHMM=04:00 run >/dev/null
	conf manual on
	TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-11 NOWHHMM=12:00 run now >/dev/null
	[ ! -s "$PU" ] && [ ! -s "$HOOK" ] || { echo "FAIL: 20l-4: rc $prc: a hook ran while held"; fail=1; }
	grep -E -q '^APK upgrade( --force-missing-repositories)?$' "$T/apk.calls" && { echo "FAIL: 20l-4: rc $prc: apk upgrade while held"; fail=1; }
	grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-4: rc $prc: restarted while held"; fail=1; }
	chk "$(grep -c 'install: HELD' "$T/tsx-autoupdate.log")" 3 "20l-4: rc $prc: three HELD log lines"
	: > "$T/sim.txt"
	# a hold survives a new boot
	echo boot-38 > "$T/bootid"
	NOWDATE=2026-02-11 NOWHHMM=12:05 run boot >/dev/null
	chk "$(pu_state)" "hold $prc" "20l-4: rc $prc: the hold stays after a boot"
	# by hand, the step fails again: still held, exit 1, the output on the terminal
	out=$(TSX_FAKE_POST_UPDATE_RC=$prc NOWDATE=2026-02-11 NOWHHMM=12:06 run post-update); rc=$?
	chk "$rc/$(pu_state)" "1/hold $prc" "20l-4: rc $prc: post-update by hand fails again"
	case $out in *"fake post-update hook rc=$prc"*"Do not restart the panel"*) :;; *) echo "FAIL: 20l-4: rc $prc: post-update output '$out'"; fail=1;; esac
	# by hand, the step works: the hold ends, restart required, no restart
	reset_calls
	out=$(TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-11 NOWHHMM=12:07 run post-update); rc=$?
	chk "$rc/$(pu_state)/$(jf "$T/run/update.json" .last_result)" "0//ok" "20l-4: rc $prc: post-update by hand works"
	case $out in *"fake post-update hook rc=0"*"the board step is done"*) :;; *) echo "FAIL: 20l-4: rc $prc: post-update output '$out'"; fail=1;; esac
	grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-4: rc $prc: post-update restarted"; fail=1; }
	chk "$(ha .restart_required)/$(ha .title)" "true/Restart required to finish the update" "20l-4: rc $prc: restart required after the step"
	TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-11 NOWHHMM=12:08 run now >/dev/null
	grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-4: rc $prc: Install did not restart after the step"; fail=1; }
done

# 20l-5: a failed apk upgrade: the hook still runs, no restart
reset_state 39; rm -f "$PU"
printf "$SIM_BOARD" > "$T/sim.txt"; conf manual on
TSX_FAKE_POST_UPDATE_RC=0 APK_UPGRADE_RC=3 NOWDATE=2026-02-12 NOWHHMM=12:00 run now >/dev/null
chk "$(cat "$PU" 2>/dev/null | tr '\n' ' ')" "1 1 " "20l-5: the hook ran after the failed apk upgrade"
chk "$(pu_state)/$(jf "$T/run/update.json" .last_result)" "/apk upgrade rc=3" "20l-5: the apk failure is the result"
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-5: restarted after a failed install"; fail=1; }
reset_state 40; rm -f "$PU"
printf "$SIM_BOARD" > "$T/sim.txt"; conf manual on
TSX_FAKE_POST_UPDATE_RC=1 APK_UPGRADE_RC=3 NOWDATE=2026-02-12 NOWHHMM=12:10 run now >/dev/null
chk "$(pu_state)/$(jf "$T/run/update.json" .last_result)" "retry 1/apk upgrade rc=3; post-update hook rc=1" "20l-5: both failures in last_result"
chk "$(jf "$T/run/update.json" .pending_count)/$(ha .title)" "2/Update not finished" "20l-5: the packages stay pending, not finished"
ha .release_summary | grep -q '^Also pending:$' || { echo "FAIL: 20l-5: the notes do not list the pending packages"; fail=1; }

# 20l-6: a failed pre hook: the post hook does not run and nothing is owed
reset_state 41; rm -f "$PU" "$HOOK"
printf "$SIM_BOARD" > "$T/sim.txt"; conf manual on
TSX_FAKE_PRE_UPDATE_RC=1 TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-12 NOWHHMM=12:20 run now >/dev/null
[ ! -s "$PU" ] || { echo "FAIL: 20l-6: the post hook ran after a failed pre hook"; fail=1; }
chk "$(pu_state)/$(jf "$T/run/update.json" .last_result)" "/pre-update hook rc=1" "20l-6: nothing owed"

# 20l-7: a power loss during the install or the step: "owed" and in_progress stay. The boot ends
# in_progress, Home Assistant says not finished, and Install runs the step again
reset_state 42; rm -f "$PU"
NOWDATE=2026-02-12 NOWHHMM=12:30 run check >/dev/null
sed -i -e 's/^post_update.*/post_update owed/' -e 's/^in_progress.*/in_progress 1/' -e 's/^restart_required.*/restart_required 1/' "$T/state/fields"
echo boot-43 > "$T/bootid"
NOWDATE=2026-02-12 NOWHHMM=12:31 run boot >/dev/null
chk "$(sed -n 's/^in_progress //p' "$T/state/fields")/$(pu_state)" "0/owed" "20l-7: the boot ends in_progress, owed stays"
chk "$(ha '[.title, .restart_required, .in_progress] | join("|")')" "Update not finished|false|false" "20l-7: Home Assistant: not finished"
ha .release_summary | head -1 | grep -qx 'The board step after the last install did not end. The panel did not restart.' || { echo "FAIL: 20l-7: notes $(ha .release_summary | head -1)"; fail=1; }
grep -q 'boot: the board step after the last install is not done (owed)' "$T/tsx-autoupdate.log" || { echo "FAIL: 20l-7: no boot log line"; fail=1; }
reset_calls
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-12 NOWHHMM=12:32 run now >/dev/null
chk "$(cat "$PU" 2>/dev/null | tr '\n' ' ')" "0 1 " "20l-7: Install ran the step"
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-7: no restart after the step"; fail=1; }
# the hold blocks also the restart of the schedule that an earlier install left open
reset_state 44; rm -f "$PU"
NOWDATE=2026-02-12 NOWHHMM=12:40 run check >/dev/null
sed -i -e 's/^post_update.*/post_update hold 24/' -e 's/^restart_required.*/restart_required 1/' "$T/state/fields"
conf auto on; reset_calls
NOWDATE=2026-02-13 NOWHHMM=04:00 run >/dev/null
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-7: the schedule restarted while held"; fail=1; }
[ ! -s "$PU" ] || { echo "FAIL: 20l-7: the schedule ran the hook while held"; fail=1; }
conf manual on

# 20l-8: the board names the step and the meaning of a status; the text after a failed apk upgrade
reset_state 46; rm -f "$PU"; conf manual on
printf "$SIM_BOARD" > "$T/sim.txt"
TSX_POST_UPDATE_STEP="writing the fake kernel" TSX_FAKE_POST_UPDATE_RC=21 NOWDATE=2026-02-13 NOWHHMM=12:00 run now >/dev/null
chk "$(TSX_POST_UPDATE_STEP="writing the fake kernel" NOWDATE=2026-02-13 NOWHHMM=12:01 run refresh >/dev/null; ha .release_summary | head -1)" "The packages are installed, but the board step after the install failed: writing the fake kernel (exit status 21: fake meaning 21). Do not restart and do not switch off the panel." "20l-8: the step and the meaning in the notes"
reset_state 47; rm -f "$PU"
printf "$SIM_BOARD" > "$T/sim.txt"
TSX_FAKE_POST_UPDATE_RC=1 APK_UPGRADE_RC=3 NOWDATE=2026-02-13 NOWHHMM=12:10 run now >/dev/null
ha .release_summary | head -1 | grep -q '^The install failed (apk upgrade rc=3), and the board step after it failed (exit status 1: fake meaning 1)' || { echo "FAIL: 20l-8: the notes after a failed apk upgrade: $(ha .release_summary | head -1)"; fail=1; }

# 20l-9: L1, a good step after an unfinished one in an install whose packages need no restart: restart required and the restart
reset_state 48; rm -f "$PU"; conf manual on
printf "$SIM_BOARD" > "$T/sim.txt"
TSX_FAKE_POST_UPDATE_RC=1 NOWDATE=2026-02-13 NOWHHMM=12:20 run now >/dev/null
echo boot-49 > "$T/bootid"; NOWDATE=2026-02-13 NOWHHMM=12:21 run boot >/dev/null
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"; reset_calls
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-13 NOWHHMM=12:22 run now >/dev/null
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-9: no restart after a good step that followed a retry"; fail=1; }
chk "$(sed -n 's/^restart_required //p' "$T/state/fields")/$(pu_state)" "1/" "20l-9: restart required, nothing open"
conf manual off
reset_state 50; rm -f "$PU"; printf "$SIM_BOARD" > "$T/sim.txt"
TSX_FAKE_POST_UPDATE_RC=1 NOWDATE=2026-02-13 NOWHHMM=12:30 run now >/dev/null
echo boot-51 > "$T/bootid"; NOWDATE=2026-02-13 NOWHHMM=12:31 run boot >/dev/null
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-13 NOWHHMM=12:32 run now >/dev/null
chk "$(ha .restart_required)" true "20l-9: AUTO_RESTART=off: Home Assistant shows restart required"
conf manual on

# 20l-10: L2, post-update by hand from an empty state: restart required, Install then restarts
reset_state 52; rm -f "$PU"; reset_calls
NOWDATE=2026-02-13 NOWHHMM=12:40 run check >/dev/null
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-13 NOWHHMM=12:41 run post-update >/dev/null
chk "$(ha .restart_required)" true "20l-10: post-update from an empty state: restart required"
NOWDATE=2026-02-13 NOWHHMM=12:42 run now >/dev/null
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-10: Install did not restart after post-update"; fail=1; }

# 20l-11: R1, the restart-block file for tsx-panelctl
reset_state 53; rm -f "$PU"; printf "$SIM_BOARD" > "$T/sim.txt"
TSX_FAKE_POST_UPDATE_RC=0 TSX_FAKE_POST_UPDATE_SLEEP=2 NOWDATE=2026-02-13 NOWHHMM=12:50 run now >/dev/null &
RP=$!; sleep 1
chk "$(cat "$T/run/restart-block" 2>/dev/null)" "hold owed" "20l-11: hold owed while the install runs (the field is owed)"
wait $RP
[ -e "$T/run/restart-block" ] && { echo "FAIL: 20l-11: the file stays after a good install"; fail=1; }
reset_state 54; rm -f "$PU"; printf "$SIM_BOARD" > "$T/sim.txt"
TSX_FAKE_POST_UPDATE_RC=23 NOWDATE=2026-02-13 NOWHHMM=12:55 run now >/dev/null
chk "$(cat "$T/run/restart-block" 2>/dev/null)" "hold 23" "20l-11: hold 23 in the file"
rm -f "$T/run/restart-block"; echo boot-55 > "$T/bootid"
NOWDATE=2026-02-13 NOWHHMM=12:56 run boot >/dev/null
chk "$(cat "$T/run/restart-block" 2>/dev/null)" "hold 23" "20l-11: the boot writes the file again (/run is new)"

# 20l-12: R4, the board line in the status
chk "$(TSX_FAKE_UPDATE_STATUS='fake boot line' run status | grep '^boot:')" "boot:           fake boot line" "20l-12: the board line in the status"

# 20l-13: F1, one run at a time: now, the tick and post-update skip while another run holds the lock
reset_state 56; rm -f "$PU" "$HOOK"; printf "$SIM_BOARD" > "$T/sim.txt"; : > "$T/tsx-autoupdate.log"
mkdir -p "$T/run"
( flock -x 9; sleep 3 ) 9>"$T/run/autoupdate.lock" & LP=$!; sleep 0.5
NOWDATE=2026-02-14 NOWHHMM=12:00 run now >/dev/null 2>&1; r1=$?
conf auto on; NOWDATE=2026-02-14 NOWHHMM=04:00 run >/dev/null 2>&1; r2=$?; conf manual on
NOWDATE=2026-02-14 NOWHHMM=12:01 run post-update >/dev/null 2>&1; r3=$?
chk "$r1/$r2/$r3" "0/0/1" "20l-13: the status of a skipped now, tick and post-update"
grep -qE '^APK (update|upgrade)' "$T/apk.calls" && { echo "FAIL: 20l-13: apk ran while another run held the lock"; fail=1; }
[ ! -s "$PU" ] && [ ! -s "$HOOK" ] || { echo "FAIL: 20l-13: a hook ran while another run held the lock"; fail=1; }
chk "$(grep -c 'another tsx-autoupdate run is active' "$T/tsx-autoupdate.log")" 3 "20l-13: three skip lines"
wait $LP
# two installs at once: the second one skips, the first one installs and restarts once
reset_calls; rm -f "$PU"
TSX_FAKE_POST_UPDATE_RC=0 TSX_FAKE_POST_UPDATE_SLEEP=2 NOWDATE=2026-02-14 NOWHHMM=12:10 run now >/dev/null 2>&1 &
RP=$!; sleep 1
NOWDATE=2026-02-14 NOWHHMM=12:10 run now >/dev/null 2>&1
wait $RP
chk "$(grep -cE '^APK upgrade( --force-missing-repositories)?$' "$T/apk.calls")/$(grep -c '^CALL reboot' "$T/calls")" "1/1" "20l-13: two Install presses: one apk upgrade, one restart"

# 20l-14: C14b of the review: a run by hand that ends with 1 after a hold keeps the hold (and the restart block)
reset_state 57; rm -f "$PU"; printf "$SIM_BOARD" > "$T/sim.txt"; conf manual on
TSX_FAKE_POST_UPDATE_RC=13 NOWDATE=2026-02-15 NOWHHMM=12:00 run now >/dev/null
: > "$T/sim.txt"
chk "$(pu_state)/$(cat "$T/run/restart-block" 2>/dev/null)" "hold 13/hold 13" "20l-14: hold 13 and its restart block"
out=$(TSX_FAKE_POST_UPDATE_RC=1 NOWDATE=2026-02-15 NOWHHMM=12:01 run post-update 2>&1); rc=$?
chk "$rc/$(pu_state)/$(cat "$T/run/restart-block" 2>/dev/null)" "1/hold 13/hold 13" "20l-14: post-update ends with 1: the hold and the block stay"
case $out in *"The hold 13 stays"*) :;; *) echo "FAIL: 20l-14: post-update text '$out'"; fail=1;; esac
chk "$(jf "$T/run/update.json" .last_result)/$(ha .title)" "post-update hook rc=1 (the hold 13 stays)/Update stopped: check the panel" "20l-14: last_result and title"
reset_calls
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-15 NOWHHMM=12:02 run now >/dev/null
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-14: Install restarted while the hold stays"; fail=1; }
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-15 NOWHHMM=12:03 run post-update >/dev/null 2>&1
chk "$(pu_state)/$(ha .restart_required)" "/true" "20l-14: only status 0 ends the hold"
[ -e "$T/run/restart-block" ] && { echo "FAIL: 20l-14: the block stays after the hold ended"; fail=1; }

# 20l-15: E2, a new boot ends a stale in_progress on a board with the hook, also with an empty post_update
reset_state 58; rm -f "$PU"
NOWDATE=2026-02-15 NOWHHMM=12:10 run check >/dev/null
sed -i -e 's/^in_progress.*/in_progress 1/' "$T/state/fields"
echo boot-59 > "$T/bootid"; NOWDATE=2026-02-15 NOWHHMM=12:11 run boot >/dev/null
chk "$(sed -n 's/^in_progress //p' "$T/state/fields")/$(ha .in_progress)" "0/false" "20l-15: the boot ends in_progress (post_update empty)"
[ -e "$T/run/restart-block" ] && { echo "FAIL: 20l-15: a restart block after the boot"; fail=1; }
# 20l-17: the restart decision for the hooks (TSX_UPDATE_RESTART, "Board hooks"): a shell variable, never
# exported, set before each hook call; the post hook also gets 1 when apk changed a package that needs a
# restart although the check did not list it (the safety net), and the restart follows then
RL="$T/restart.log"; export TSX_FAKE_RESTART_LOG=$RL
rl() { [ -f "$RL" ] && tr '\n' ',' < "$RL" | sed 's/,$//'; }
conf manual on
# a package that needs no restart: 0 for both hooks, no restart
reset_state 62; rm -f "$PU" "$HOOK" "$RL"
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-16 NOWHHMM=12:00 run now >/dev/null
chk "$(rl)" "pre 0 shell,post 0 shell" "20l-17: libfoo: the decision 0 for both hooks, a shell variable"
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-17: restarted for libfoo"; fail=1; }
chk "$(pu_state)/$(sed -n 's/^restart_required //p' "$T/state/fields")" "/0" "20l-17: libfoo: nothing open, no restart required"
# libfoo listed and installed (its line of apk info -v changes): still 0, no restart
reset_state 62; rm -f "$RL"
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"; echo 1.1 > "$T/libfoo.next"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-16 NOWHHMM=12:05 run now >/dev/null
chk "$(rl)/$(grep -c '^CALL reboot' "$T/calls")" "pre 0 shell,post 0 shell/0" "20l-17: libfoo changes as listed: 0 for both hooks, no restart"
# apk removes a package that needs a restart (an unlisted linux-firmware subpackage): the post hook gets 1
reset_state 62; rm -f "$RL"; printf 'linux-firmware-brcm-20261101-r0\n' > "$T/extra.txt"
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"; : > "$T/extra.next"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-16 NOWHHMM=12:06 run now >/dev/null
chk "$(rl)" "pre 0 shell,post 1 shell" "20l-17: a removed linux-firmware package: the post hook gets 1"
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-17: no restart after the removal of a restart-class package"; fail=1; }
# apk adds an unlisted new package that needs a restart (tsx-foo): the post hook gets 1
reset_state 62; rm -f "$RL"
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"; printf 'tsx-foo-0.1.0-r0\n' > "$T/extra.next"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-16 NOWHHMM=12:07 run now >/dev/null
chk "$(rl)" "pre 0 shell,post 1 shell" "20l-17: an unlisted new tsx-foo: the post hook gets 1"
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-17: no restart after an unlisted new tsx-foo"; fail=1; }
# a package that needs a restart: 1 for both hooks, the restart
reset_state 63; rm -f "$RL"
printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-16 NOWHHMM=12:10 run now >/dev/null
chk "$(rl)" "pre 1 shell,post 1 shell" "20l-17: the board package: the decision 1 for both hooks"
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-17: no restart for the board package"; fail=1; }
# a value from the environment is never used (and the hooks never see it exported)
reset_state 64; rm -f "$RL"
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"
TSX_UPDATE_RESTART=1 TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-16 NOWHHMM=12:20 run now >/dev/null
chk "$(rl)" "pre 0 shell,post 0 shell" "20l-17: TSX_UPDATE_RESTART=1 in the environment: not used"
reset_state 65; rm -f "$RL"
printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
TSX_UPDATE_RESTART=0 TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-16 NOWHHMM=12:21 run now >/dev/null
chk "$(rl)" "pre 1 shell,post 1 shell" "20l-17: TSX_UPDATE_RESTART=0 in the environment: not used"
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-17: no restart with TSX_UPDATE_RESTART=0 in the environment"; fail=1; }
# the safety net: only libfoo is listed, but apk upgrades musl too: the post hook gets 1, then the restart
reset_state 66; rm -f "$RL"; : > "$T/tsx-autoupdate.log"
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"; echo 1.2.6 > "$T/musl.next"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-16 NOWHHMM=12:30 run now >/dev/null
chk "$(rl)" "pre 0 shell,post 1 shell" "20l-17: the safety net: the post hook gets 1"
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-17: the safety net: no restart"; fail=1; }
grep -q 'apk changed a package that needs a restart, although the check listed none: restart decision 1 (musl' "$T/tsx-autoupdate.log" || { echo "FAIL: 20l-17: the safety net: no log line"; fail=1; }
chk "$(pu_state)/$(sed -n 's/^restart_required //p' "$T/state/fields")" "/1" "20l-17: the safety net: restart required"
# the safety net with AUTO_RESTART=off: the step with 1, restart required, no restart
reset_state 67; rm -f "$RL"; conf manual off
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"; echo 1.2.6 > "$T/musl.next"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-16 NOWHHMM=12:40 run now >/dev/null
chk "$(rl)/$(ha .restart_required)" "pre 0 shell,post 1 shell/true" "20l-17: the safety net, AUTO_RESTART=off: restart required"
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-17: the safety net restarted with AUTO_RESTART=off"; fail=1; }
conf manual on
# the safety net, the step fails (1, then 21): no restart, retry / hold as before
for prc in 1 21; do
	reset_state 68; rm -f "$RL"
	printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"; echo 1.2.6 > "$T/musl.next"
	TSX_FAKE_POST_UPDATE_RC=$prc NOWDATE=2026-02-16 NOWHHMM=12:50 run now >/dev/null
	want="retry 1"; [ $prc = 1 ] || want="hold $prc"
	chk "$(rl)/$(pu_state)" "pre 0 shell,post 1 shell/$want" "20l-17: the safety net, the step fails with $prc"
	grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-17: the safety net restarted after the step failed with $prc"; fail=1; }
done
# the safety net after a failed apk upgrade: the step gets 1, no restart (as every failed upgrade)
reset_state 69; rm -f "$RL"
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"; echo 1.2.6 > "$T/musl.next"
TSX_FAKE_POST_UPDATE_RC=0 APK_UPGRADE_RC=3 NOWDATE=2026-02-16 NOWHHMM=13:00 run now >/dev/null
chk "$(rl)/$(jf "$T/run/update.json" .last_result)" "pre 0 shell,post 1 shell/apk upgrade rc=3" "20l-17: a failed upgrade that changed musl: the step gets 1"
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-17: restarted after a failed upgrade"; fail=1; }
# a failed upgrade that changed nothing that needs a restart: 0
reset_state 70; rm -f "$RL"
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"
TSX_FAKE_POST_UPDATE_RC=0 APK_UPGRADE_RC=3 NOWDATE=2026-02-16 NOWHHMM=13:05 run now >/dev/null
chk "$(rl)" "pre 0 shell,post 0 shell" "20l-17: a failed plain upgrade: 0 for both hooks"
# an empty apk info -v after the upgrade counts as a change that needs a restart
reset_state 71; rm -f "$RL"
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"; : > "$T/info.empty.next"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-16 NOWHHMM=13:10 run now >/dev/null
chk "$(rl)" "pre 0 shell,post 1 shell" "20l-17: an empty apk info -v: the post hook gets 1"
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-17: no restart after an empty apk info -v"; fail=1; }
rm -f "$T/info.empty"
# retry 1 open and a package that needs no restart pending: 1 for both hooks (the full step), the restart
reset_state 72; rm -f "$RL"
printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
TSX_FAKE_POST_UPDATE_RC=1 NOWDATE=2026-02-16 NOWHHMM=13:20 run now >/dev/null
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"; reset_calls; rm -f "$RL"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-16 NOWHHMM=13:21 run now >/dev/null
chk "$(rl)/$(pu_state)" "pre 1 shell,post 1 shell/" "20l-17: retry 1 with libfoo pending: 1 for both hooks"
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20l-17: retry 1 with libfoo: no restart"; fail=1; }
# a new try with nothing pending, and post-update by hand: 1, also with 0 in the environment
reset_state 73; rm -f "$RL"
printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
TSX_FAKE_POST_UPDATE_RC=1 NOWDATE=2026-02-16 NOWHHMM=13:30 run now >/dev/null
: > "$T/sim.txt"; rm -f "$RL"
TSX_UPDATE_RESTART=0 TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-16 NOWHHMM=13:31 run now >/dev/null
chk "$(rl)" "post 1 shell" "20l-17: the new try with nothing pending: 1"
rm -f "$RL"
TSX_UPDATE_RESTART=0 TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-16 NOWHHMM=13:32 run post-update >/dev/null 2>&1
chk "$(rl)" "post 1 shell" "20l-17: post-update by hand: 1 (0 in the environment is not used)"

# 20l-18: the restart class by files (TSX_RESTART_BY_FILES=on, docs/autoupdate.md "The restart class by
# files"): apk fetch of the pending packages, then the classifier (a stub here: tests/test-restart-class.sh
# tests the real one); its decision goes to both hooks and the restart. Fail-safe: 1.
cat > "$T/bin/rclass" <<EOF2
#!/bin/sh
# the exit status is the decision: 10 = 0 (plain), anything else = 1
echo "\$*" >> "$T/rclass.calls"
case "\$*" in
*" owned "*) o=\$(cat "$T/rclass.owned" 2>/dev/null); [ "\${o:-0}" = 1 ] && { echo "decision 1"; exit 1; }; echo "decision unknown"; exit 10;;
esac
d=\$(cat "$T/rclass.out" 2>/dev/null)
case \$d in
none) exit 0;;
lie) echo "decision 0"; exit 1;;
1) echo "decision 1"; exit 1;;
*) echo "decision 0"; exit 10;;
esac
EOF2
chmod +x "$T/bin/rclass"
export TSX_RESTART_BY_FILES=on TSX_BOOT_PATH_SERVICES="boot-ok mark" TSX_RESTART_CLASS="$T/bin/rclass"
rcl() { [ -f "$T/rclass.calls" ] && tr '\n' ',' < "$T/rclass.calls" | sed 's/,$//'; }
rbf() {  # rbf N: a fresh state with libfoo pending (needs no restart by name)
	reset_state "$1"; rm -f "$RL" "$T/rclass.calls" "$T/rclass.out" "$T/rclass.owned" "$T/fetch.seen" "$T/fetch.ver"
	printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"
}
rbf 74
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:00 run now >/dev/null
chk "$(rl)/$(grep -c '^CALL reboot' "$T/calls")" "pre 0 shell,post 0 shell/0" "20l-18: the classifier says 0: no arm decision, no restart"
chk "$(cat "$T/fetch.seen" 2>/dev/null)" "libfoo-1.1-r0.apk" "20l-18: apk fetch of the pending package into the fetch folder (NAME-VERSION.apk)"
grep -qx "APK fetch -o $T/state/fetch libfoo" "$T/apk.calls" || { echo "FAIL: 20l-18: apk fetch not by the bare name (apk-tools 3 refuses NAME=VERSION): $(grep '^APK fetch' "$T/apk.calls")"; fail=1; }
chk "$(rcl)" "--service boot-ok mark owned libfoo,--service boot-ok mark decide $T/state/fetch libfoo=1.1-r0" "20l-18: the classifier: owned first, then decide with the board's services, the folder and NAME=VERSION"
grep -q '^fetch -o .* nonet=0 timeout=20$' "$T/apk.opts" || { echo "FAIL: 20l-18: apk fetch without --timeout 20: $(grep '^fetch' "$T/apk.opts")"; fail=1; }
[ -e "$T/state/fetch" ] && { echo "FAIL: 20l-18: the fetch folder stays"; fail=1; }
grep -q '^APK fetch -o' "$T/apk.calls" || { echo "FAIL: 20l-18: no apk fetch call"; fail=1; }
grep -q 'restart class by files: decision 0' "$T/tsx-autoupdate.log" || { echo "FAIL: 20l-18: no log line of the decision"; fail=1; }
rbf 75; echo 1 > "$T/rclass.out"; : > "$T/tsx-autoupdate.log"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:05 run now >/dev/null
chk "$(rl)/$(grep -c '^CALL reboot' "$T/calls")/$(sed -n 's/^restart_required //p' "$T/state/fields")" "pre 1 shell,post 1 shell/1/1" "20l-18: the classifier says 1: both hooks 1, the restart"
grep -q 'restart class by files: decision 1' "$T/tsx-autoupdate.log" || { echo "FAIL: 20l-18: no log line of the decision 1"; fail=1; }
rbf 76; echo none > "$T/rclass.out"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:10 run now >/dev/null
chk "$(rl)/$(grep -c '^CALL reboot' "$T/calls")" "pre 1 shell,post 1 shell/1" "20l-18: no decision line from the classifier: 1"
rbf 77
TSX_FAKE_POST_UPDATE_RC=0 APK_FETCH_RC=1 NOWDATE=2026-02-17 NOWHHMM=12:15 run now >/dev/null
chk "$(rl)/$(rcl)" "pre 1 shell,post 1 shell/--service boot-ok mark owned libfoo" "20l-18: a failed apk fetch: 1, decide does not run"
# the fetched file is not the pending version (apk fetch takes the best version of the repositories; the
# install takes the pending one): 1, decide does not run; the same for a missing file and for one more file
rbf 91; echo 'libfoo 1.2-r0' > "$T/fetch.ver"; : > "$T/tsx-autoupdate.log"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:15 run now >/dev/null
chk "$(rl)/$(rcl)/$(cat "$T/fetch.seen")" "pre 1 shell,post 1 shell/--service boot-ok mark owned libfoo/libfoo-1.2-r0.apk" "20l-18: another version fetched: 1, decide does not run"
grep -q 'the fetched files are not the pending versions (no libfoo-1.1-r0.apk): decision 1' "$T/tsx-autoupdate.log" || { echo "FAIL: 20l-18: no log line of the other version"; fail=1; }
rbf 92
FETCH_NONE=1 TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:15 run now >/dev/null
chk "$(rl)/$(rcl)" "pre 1 shell,post 1 shell/--service boot-ok mark owned libfoo" "20l-18: apk fetch rc 0 but no file: 1, decide does not run"
rbf 93; : > "$T/tsx-autoupdate.log"
FETCH_EXTRA=libbar-1-r0.apk TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:15 run now >/dev/null
chk "$(rl)/$(rcl)" "pre 1 shell,post 1 shell/--service boot-ok mark owned libfoo" "20l-18: one more file in the fetch folder: 1, decide does not run"
grep -q 'the fetched files are not the pending versions (also libbar-1-r0.apk): decision 1' "$T/tsx-autoupdate.log" || { echo "FAIL: 20l-18: no log line of the other file"; fail=1; }
rbf 94
FETCH_EXTRA=.libfoo-1.1-r0.apk.part TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:15 run now >/dev/null
chk "$(rl)" "pre 1 shell,post 1 shell" "20l-18: a hidden file in the fetch folder: 1"
# two pending packages, one name with a dot and a plus: both fetched by name, 0
rbf 95; printf '(1/2) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n(2/2) Upgrading gtk+2.0.x (2.24-r0 -> 2.25_p1-r3)\n' > "$T/sim.txt"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:15 run now >/dev/null
chk "$(rl)/$(grep '^APK fetch' "$T/apk.calls")/$(tr '\n' ' ' < "$T/fetch.seen")" "pre 0 shell,post 0 shell/APK fetch -o $T/state/fetch libfoo gtk+2.0.x/gtk+2.0.x-2.25_p1-r3.apk libfoo-1.1-r0.apk " "20l-18: two packages, a name with a dot and a plus: by name, 0"
chk "$(rcl)" "--service boot-ok mark owned libfoo gtk+2.0.x,--service boot-ok mark decide $T/state/fetch libfoo=1.1-r0 gtk+2.0.x=2.25_p1-r3" "20l-18: two packages: decide gets NAME=VERSION of both"
# the safety net by files (review MINOR-1): an inspected package that apk upgrade installs in the inspected
# version: 0; in another version (an index that changed after the fetch): the post hook gets 1, the restart
rbf 96; echo 1.1 > "$T/libfoo.next"; : > "$T/tsx-autoupdate.log"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:15 run now >/dev/null
chk "$(rl)/$(grep -c '^CALL reboot' "$T/calls")" "pre 0 shell,post 0 shell/0" "20l-18: the inspected libfoo-1.1-r0 installed as inspected: 0, no restart"
rbf 97; echo 1.2 > "$T/libfoo.next"; : > "$T/tsx-autoupdate.log"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:15 run now >/dev/null
chk "$(rl)/$(grep -c '^CALL reboot' "$T/calls")" "pre 0 shell,post 1 shell/1" "20l-18: libfoo-1.2-r0 installed although 1.1-r0 was inspected: the post hook gets 1, the restart"
grep -q 'apk installed libfoo in another version than the restart class by files inspected (libfoo-1.1-r0): restart decision 1' "$T/tsx-autoupdate.log" || { echo "FAIL: 20l-18: no log line of the other installed version"; fail=1; }
# a pending package that a version constraint names would be refused by apk-tools 3 (the old form): the stub refuses it too
out=$(PATH="$T/bin:$PATH" apk fetch -o "$T" 'libfoo=1.1-r0'); rc=$?
chk "$rc/$out" "1/libfoo: unable to select package (or its dependencies)" "20l-18: the apk stub refuses NAME=VERSION as apk-tools 3.0.9 does"
# the installed files decide (owned exit 1): 1 with no fetch
rbf 86; echo 1 > "$T/rclass.owned"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:16 run now >/dev/null
chk "$(rl)/$(grep -c '^APK fetch' "$T/apk.calls")/$(grep -c '^CALL reboot' "$T/calls")" "pre 1 shell,post 1 shell/0/1" "20l-18: owned says 1: no fetch, both hooks 1, the restart"
# a line "decision 0" with another exit status (review MINOR-1): 1
rbf 87; echo lie > "$T/rclass.out"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:17 run now >/dev/null
chk "$(rl)" "pre 1 shell,post 1 shell" "20l-18: the output says decision 0 but the exit status is not 10: 1"
# a classifier path that does not exist: 1 (no checkout fallback when TSX_RESTART_CLASS is set)
rbf 88
TSX_RESTART_CLASS=$T/no-such-classifier TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:18 run now >/dev/null
chk "$(rl)/$(grep -c '^APK fetch' "$T/apk.calls")" "pre 1 shell,post 1 shell/0" "20l-18: no classifier: 1, no fetch"
# the name rule already says 1 (musl): no fetch, no classifier
rbf 78; printf '(1/1) Upgrading musl (1.2.5-r0 -> 1.2.5-r1)\n' > "$T/sim.txt"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:20 run now >/dev/null
chk "$(rl)/$(rcl)/$(grep -c '^APK fetch' "$T/apk.calls")" "pre 1 shell,post 1 shell//0" "20l-18: the name rule says 1: no fetch, no classifier"
# the board step of an earlier install is open (retry 1): the full step, no fetch
rbf 79; printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
TSX_FAKE_POST_UPDATE_RC=1 NOWDATE=2026-02-17 NOWHHMM=12:25 run now >/dev/null
chk "$(pu_state)/$(cat "$T/run/restart-block" 2>/dev/null)" "retry 1/hold retry 1" "20l-18: retry 1 blocks the Restart button (hold retry 1)"
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"; reset_calls; rm -f "$RL" "$T/rclass.calls"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:26 run now >/dev/null
chk "$(rl)/$(rcl)/$(pu_state)" "pre 1 shell,post 1 shell//" "20l-18: retry 1 open: no fetch, both hooks 1"
[ -e "$T/run/restart-block" ] && { echo "FAIL: 20l-18: the block stays after the good step"; fail=1; }
# the safety net by files: apk also adds libbar, which was not pending (not inspected): 1, the restart
rbf 80; printf 'libbar-1-r0\n' > "$T/extra.next"; : > "$T/tsx-autoupdate.log"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:30 run now >/dev/null
chk "$(rl)/$(grep -c '^CALL reboot' "$T/calls")" "pre 0 shell,post 1 shell/1" "20l-18: an unlisted, uninspected package: the post hook gets 1, the restart"
grep -q 'apk changed libbar, which the restart class by files did not inspect: restart decision 1' "$T/tsx-autoupdate.log" || { echo "FAIL: 20l-18: no log line of the safety net by files"; fail=1; }
# a board that does not opt in: no fetch, no classifier (the decision of the check)
rbf 81
TSX_RESTART_BY_FILES=off TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:35 run now >/dev/null
chk "$(rl)/$(rcl)/$(grep -c '^APK fetch' "$T/apk.calls")" "pre 0 shell,post 0 shell//0" "20l-18: TSX_RESTART_BY_FILES off: no fetch, no classifier"
# "owed" after a power loss blocks the Restart button too (hold owed)
rbf 82
NOWDATE=2026-02-17 NOWHHMM=12:40 run check >/dev/null
sed -i -e 's/^post_update.*/post_update owed/' -e 's/^in_progress.*/in_progress 1/' "$T/state/fields"
echo boot-83 > "$T/bootid"; NOWDATE=2026-02-17 NOWHHMM=12:41 run boot >/dev/null
chk "$(cat "$T/run/restart-block" 2>/dev/null)" "hold owed" "20l-18: owed after a boot: the block hold owed"
# a run that died with no boot left in_progress 1 and owed (review MINOR-3): a check writes hold owed, not busy
rbf 89
NOWDATE=2026-02-17 NOWHHMM=12:42 run check >/dev/null
sed -i -e 's/^post_update.*/post_update owed/' -e 's/^in_progress.*/in_progress 1/' "$T/state/fields"
NOWDATE=2026-02-17 NOWHHMM=12:43 run check >/dev/null
chk "$(cat "$T/run/restart-block" 2>/dev/null)" "hold owed" "20l-18: a stale in_progress with owed: hold owed (not busy)"
# a stale fetch folder of a run that a boot cut short is removed at the boot
mkdir -p "$T/state/fetch"; : > "$T/state/fetch/x.apk"; echo boot-90 > "$T/bootid"
NOWDATE=2026-02-17 NOWHHMM=12:44 run boot >/dev/null
[ -e "$T/state/fetch" ] && { echo "FAIL: 20l-18: the stale fetch folder stays after a boot"; fail=1; }
# the read-only install check of the board refuses: nothing is fetched, no hook runs
rbf 84
TSX_FAKE_INSTALL_CHECK=1 TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:45 run now >/dev/null
chk "$(rl)/$(rcl)/$(grep -c '^APK fetch' "$T/apk.calls")/$(grep -cx 'APK upgrade' "$T/apk.calls")" "//0/0" "20l-18: the install check refuses: no fetch, no classifier, no hook, no apk upgrade"
chk "$(sed -n 's/^last_result //p' "$T/state/fields")/$(jf "$T/run/update.json" .pending_count)" "install check rc=1/1" "20l-18: last_result names the check, the package stays pending"
rbf 85
TSX_FAKE_INSTALL_CHECK=0 TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-02-17 NOWHHMM=12:46 run now >/dev/null
chk "$(rl)" "pre 0 shell,post 0 shell" "20l-18: the install check passes: the install as before"
unset TSX_RESTART_BY_FILES TSX_BOOT_PATH_SERVICES TSX_RESTART_CLASS
unset TSX_FAKE_RESTART_LOG
unset TSX_FAKE_PRE_UPDATE TSX_FAKE_PRE_UPDATE_PEEK TSX_FAKE_POST_UPDATE TSX_FAKE_POST_UPDATE_FIELDS
reset_state 45
# 20l-16: a board without the hook: the boot ends a stale in_progress too
NOWDATE=2026-02-15 NOWHHMM=12:20 run check >/dev/null
sed -i -e 's/^in_progress.*/in_progress 1/' "$T/state/fields"
echo boot-60 > "$T/bootid"; NOWDATE=2026-02-15 NOWHHMM=12:21 run boot >/dev/null
chk "$(sed -n 's/^in_progress //p' "$T/state/fields")" "0" "20l-16: no hook: the boot ends in_progress"
[ -e "$T/run/restart-block" ] && { echo "FAIL: 20l-16: no hook: a restart-block file"; fail=1; }
reset_state 61
# 20l-16b: a board without hooks: no compare of the installed packages (one apk info -v after the upgrade,
# as before), and a package that apk changed but the check did not list gives no restart (as before)
conf manual on
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"; echo 1.2.6 > "$T/musl.next"
NOWDATE=2026-02-16 NOWHHMM=14:00 run check >/dev/null; reset_calls; : > "$T/tsx-autoupdate.log"
NOWDATE=2026-02-16 NOWHHMM=14:01 run now >/dev/null
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20l-16b: no hook: restarted for an unlisted musl"; fail=1; }
chk "$(sed -n '/^APK upgrade$/,$p' "$T/apk.calls" | grep -c '^APK info -v$')/$(sed -n '1,/^APK upgrade$/p' "$T/apk.calls" | grep -c '^APK info -v$')" "1/1" "20l-16b: no hook: apk info -v once before (the check) and once after the upgrade"
grep -q 'restart decision' "$T/tsx-autoupdate.log" && { echo "FAIL: 20l-16b: no hook: a restart decision log line"; fail=1; }
reset_state 61

# 20m: STOP holds of an owner outside tsx-autoupdate (stop-hold set/clear/list). The hold stops every install and
# restart, stays across status writes and boots, blocks the Restart button with its own text, and only
# "stop-hold clear OWNER" ends it. The board-step hold (20l) is unchanged.
export TSX_FAKE_PRE_UPDATE=$HOOK TSX_FAKE_PRE_UPDATE_PEEK=$T/apk.calls TSX_FAKE_POST_UPDATE=$PU TSX_FAKE_POST_UPDATE_FIELDS=$T/state/fields
PCTL=$HERE/../base/usr/local/sbin/tsx-panelctl
# pctl_reboot: the console command "tsx-panelctl reboot" against this test's run and state folders. Prints rc/reboots/text.
pctl_reboot() {
	: > "$T/calls"
	_po=$(env PATH="$T/bin:$PATH" TSX_RUN_DIR="$T/run" TSX_AUTOUPDATE_STATE_DIR="$T/state" TSX_REBOOT_BIN="$T/bin/reboot" busybox sh "$PCTL" reboot 2>&1); _pr=$?
	printf '%s/%s/%s' "$_pr" "$(grep -c '^CALL reboot' "$T/calls")" "$_po"
}
REASON='the check after step 2 found a change (boot_b sha 1234 != 5678)'
blk() { tr '\n' '|' < "$T/run/restart-block" 2>/dev/null; }
# 20m-1: set: exit 0, the file, the restart block, Home Assistant, update.state, the status
reset_state 70; rm -f "$PU" "$HOOK"; conf manual on; : > "$T/tsx-autoupdate.log"
NOWDATE=2026-03-01 NOWHHMM=12:00 run check >/dev/null
out=$(NOWDATE=2026-03-01 NOWHHMM=12:01 run stop-hold set step2 "$REASON" 2>&1); rc=$?
chk "$rc" 0 "20m-1: stop-hold set exits 0 ($out)"
chk "$(cat "$T/state/holds/step2" 2>/dev/null | tr '\n' '|')" "owner step2|set 2026-03-01T12:01:00|reason $REASON|" "20m-1: the hold file"
chk "$(blk)" "hold stop step2|reason $REASON|" "20m-1: the restart block"
chk "$(ha '[.title, .restart_required, .latest_version] | join("|")')" "STOP: check the panel|false|0.3.5 (stopped)" "20m-1: Home Assistant title, no restart, latest"
ha .release_summary | head -1 | grep -qxF "STOP (step2): $REASON" || { echo "FAIL: 20m-1: notes $(ha .release_summary | head -1)"; fail=1; }
ha .release_summary | grep -qF 'Only a person ends the STOP: tsx-autoupdate stop-hold clear step2.' || { echo "FAIL: 20m-1: the notes do not say how it ends"; fail=1; }
chk "$(sed -n 's/^title //p' "$T/run/update.state")/$(sed -n 's/^restart-required //p' "$T/run/update.state")" "STOP: check the panel/no" "20m-1: update.state"
chk "$(run status | head -1)" "STOP hold:      step2, set 2026-03-01T12:01:00: $REASON" "20m-1: the first line of the status"
chk "$(run stop-hold list)" "stop-hold step2 set 2026-03-01T12:01:00 reason $REASON" "20m-1: list"
grep -qF "stop-hold: set by step2: $REASON" "$T/tsx-autoupdate.log" || { echo "FAIL: 20m-1: no log line of the set"; fail=1; }
case $(pctl_reboot) in "1/0/"*"a STOP holds the panel (step2: the check after step 2 found a change"*"Keep the panel powered"*) :;;
	*) echo "FAIL: 20m-1: tsx-panelctl reboot: $(pctl_reboot)"; fail=1;; esac
pctl_reboot | grep -q 'board step' && { echo "FAIL: 20m-1: tsx-panelctl names the board step"; fail=1; }

# 20m-2: check, refresh, boot, healthcheck and the tick never remove the hold or the block
for c in check refresh boot healthcheck; do
	NOWDATE=2026-03-01 NOWHHMM=12:02 run $c >/dev/null 2>&1
	chk "$([ -e "$T/state/holds/step2" ] && echo held)/$(blk)" "held/hold stop step2|reason $REASON|" "20m-2: after $c"
done
conf auto on; NOWDATE=2026-03-02 NOWHHMM=04:00 run >/dev/null 2>&1; conf manual on
chk "$([ -e "$T/state/holds/step2" ] && echo held)/$(blk)" "held/hold stop step2|reason $REASON|" "20m-2: after the tick"
# a block that a status write of an older run removed comes back with the next status write
rm -f "$T/run/restart-block"; NOWDATE=2026-03-01 NOWHHMM=12:03 run refresh >/dev/null
chk "$(blk)" "hold stop step2|reason $REASON|" "20m-2: refresh writes the block again"
# the Restart button also without the block (the holds folder alone; a boot before tsx-autoupdate boot ran)
rm -f "$T/run/restart-block"
case $(pctl_reboot) in "1/0/"*"a STOP holds the panel (step2:"*) :;; *) echo "FAIL: 20m-2: no block file: $(pctl_reboot)"; fail=1;; esac
# the FIFO (the Restart button of Home Assistant and of the panel) refuses with the STOP text
: > "$T/calls"
env PATH="$T/bin:$PATH" TSX_RUN_DIR="$T/run" TSX_AUTOUPDATE_STATE_DIR="$T/state" TSX_REBOOT_BIN="$T/bin/reboot" TSX_PANELCTL_ONESHOT=1 \
	busybox sh "$PCTL" > "$T/oneshot-m.log" 2>&1 & OP=$!
for _ in $(seq 1 20); do grep -q "listening on" "$T/oneshot-m.log" 2>/dev/null && break; sleep 0.1; done
echo reboot > "$T/run/panelctl"; wait $OP 2>/dev/null
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20m-2: the FIFO reboot ran during the STOP"; fail=1; }
grep -q 'reboot refused: a STOP holds the panel (step2: ' "$T/oneshot-m.log" || { echo "FAIL: 20m-2: FIFO log: $(cat "$T/oneshot-m.log")"; fail=1; }

# 20m-3: the hold survives a boot (a new boot id and an empty /run)
rm -rf "$T/run"; echo boot-71 > "$T/bootid"
NOWDATE=2026-03-01 NOWHHMM=12:10 run boot >/dev/null
chk "$([ -e "$T/state/holds/step2" ] && echo held)/$(blk)/$(ha .title)" "held/hold stop step2|reason $REASON|/STOP: check the panel" "20m-3: after a boot"

# 20m-4: no install, no board step, no restart: Install, the tick in the window, "restart required" with Install and with the tick
printf "$SIM_BOARD" > "$T/sim.txt"; reset_calls; rm -f "$PU" "$HOOK"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-03-01 NOWHHMM=12:20 run now >/dev/null 2>&1
conf auto on; TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-03-02 NOWHHMM=04:00 run >/dev/null 2>&1
grep -qE '^APK upgrade( --force-missing-repositories)?$' "$T/apk.calls" && { echo "FAIL: 20m-4: apk upgrade during the STOP"; fail=1; }
[ ! -s "$PU" ] && [ ! -s "$HOOK" ] || { echo "FAIL: 20m-4: a board hook ran during the STOP"; fail=1; }
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20m-4: a restart during the STOP"; fail=1; }
grep -q 'install: STOPPED, STOP hold of step2' "$T/tsx-autoupdate.log" || { echo "FAIL: 20m-4: no log line of the stopped install"; fail=1; }
grep -q 'STOP hold of step2 (.*): not installing, not restarting' "$T/tsx-autoupdate.log" || { echo "FAIL: 20m-4: no log line of the tick"; fail=1; }
chk "$(jf "$T/run/update.json" .pending_count)/$(ha .title)" "2/STOP: check the panel" "20m-4: pending stays, STOP title"
ha .release_summary | grep -q '^Pending, not installed while the STOP holds:$' || { echo "FAIL: 20m-4: the notes do not list the pending packages"; fail=1; }
: > "$T/sim.txt"; NOWDATE=2026-03-01 NOWHHMM=12:21 run check >/dev/null
sed -i -e 's/^restart_required.*/restart_required 1/' "$T/state/fields"; reset_calls
NOWDATE=2026-03-01 NOWHHMM=12:22 run now >/dev/null 2>&1
NOWDATE=2026-03-02 NOWHHMM=04:15 run >/dev/null 2>&1
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20m-4: restart required: a restart during the STOP"; fail=1; }
chk "$(ha .restart_required)" false "20m-4: Home Assistant asks for no restart"
conf manual on

# 20m-5: post-update by hand is refused (exit 1, the step does not run), and does not end the STOP
rm -f "$PU"
out=$(TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-03-01 NOWHHMM=12:30 run post-update 2>&1); rc=$?
chk "$rc/$([ -s "$PU" ] && echo ran)/$([ -e "$T/state/holds/step2" ] && echo held)" "1//held" "20m-5: post-update refused, no step, the STOP stays"
case $out in *"a STOP hold of step2 is set"*"stop-hold clear step2"*) :;; *) echo "FAIL: 20m-5: post-update text '$out'"; fail=1;; esac

# 20m-6: usage errors set nothing; a clear of another owner keeps the hold
for a in "set" "set step2" "set Step2 x" "set -x x" "set a/b x" "set aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa x" "clear" "frob"; do
	run stop-hold $a >/dev/null 2>&1; rc=$?
	chk "$rc" 2 "20m-6: stop-hold $a: usage"
done
NOWDATE=2026-03-01 NOWHHMM=12:31 run stop-hold set other "  " >/dev/null 2>&1; rc=$?
chk "$rc/$(ls "$T/state/holds" | tr '\n' ' ')" "2/step2 " "20m-6: an empty reason: usage, nothing set"
# the reason becomes one line (a control character is a space), at most 200 characters
STATE_OVR="$T/st-cc" NOWDATE=2026-03-01 NOWHHMM=12:31 run stop-hold set cc "$(printf 'one\ntwo\tthree')" >/dev/null 2>&1
chk "$(sed -n 's/^reason //p' "$T/st-cc/holds/cc")" "one two three" "20m-6: control characters in the reason"
STATE_OVR="$T/st-cc" NOWDATE=2026-03-01 NOWHHMM=12:31 run stop-hold set cc "$(printf '%0300d' 0)" >/dev/null 2>&1
chk "$(sed -n 's/^reason //p' "$T/st-cc/holds/cc" | wc -c)" 201 "20m-6: the reason is cut to 200 characters"
STATE_OVR="$T/st-cc" NOWDATE=2026-03-01 NOWHHMM=12:31 run stop-hold set cc "$(printf 'caf\303\251 ok')" >/dev/null 2>&1
chk "$(sed -n 's/^reason //p' "$T/st-cc/holds/cc")" "caf?? ok" "20m-6: a byte outside printable ASCII becomes ?"
rm -rf "$T/st-cc"; NOWDATE=2026-03-01 NOWHHMM=12:31 run refresh >/dev/null
# a folder that cannot be written: exit 1, nothing set (as root the write would work: not tested then)
if [ "$(id -u)" != 0 ]; then
	mkdir -p "$T/ro"; chmod 555 "$T/ro"
	out=$(STATE_OVR="$T/ro/st" NOWDATE=2026-03-01 NOWHHMM=12:31 run stop-hold set x "a reason" 2>&1); rc=$?
	chk "$rc/$([ -e "$T/ro/st/holds/x" ] && echo set)" "1/" "20m-6: a folder that cannot be made: exit 1"
	case $out in *"the STOP hold is NOT set"*) :;; *) echo "FAIL: 20m-6: text '$out'"; fail=1;; esac
	mkdir -p "$T/ro2/holds"; chmod 555 "$T/ro2/holds"
	out=$(STATE_OVR="$T/ro2" NOWDATE=2026-03-01 NOWHHMM=12:31 run stop-hold set x "a reason" 2>&1); rc=$?
	chk "$rc/$(ls -A "$T/ro2/holds" | tr '\n' ' ')" "1/" "20m-6: a hold folder that cannot be written: exit 1, no file left"
	case $out in *"cannot write"*"the STOP hold is NOT set"*) :;; *) echo "FAIL: 20m-6: text '$out'"; fail=1;; esac
	chmod 755 "$T/ro" "$T/ro2/holds"
fi
run stop-hold clear nobody >/dev/null 2>&1; rc=$?
chk "$rc/$([ -e "$T/state/holds/step2" ] && echo held)" "1/held" "20m-6: clear of an owner with no hold: exit 1, the STOP stays"

# 20m-7: two owners: a clear of one keeps the other
NOWDATE=2026-03-01 NOWHHMM=12:32 run stop-hold set aaa "first by name" >/dev/null; rc=$?
chk "$rc/$(head -n 1 "$T/run/restart-block")" "0/hold stop aaa" "20m-7: the first hold by name in the block"
run status | grep -q '^                STOP holds: aaa step2' || { echo "FAIL: 20m-7: the status does not list both"; fail=1; }
NOWDATE=2026-03-01 NOWHHMM=12:33 run stop-hold clear aaa >/dev/null; rc=$?
chk "$rc/$(blk)" "0/hold stop step2|reason $REASON|" "20m-7: clear aaa: the step2 STOP stays"

# 20m-8: a STOP set while an install runs: the install ends, the restart does not run
NOWDATE=2026-03-01 NOWHHMM=12:34 run stop-hold clear step2 >/dev/null
reset_calls; rm -f "$PU"; printf "$SIM_BOARD" > "$T/sim.txt"
TSX_FAKE_POST_UPDATE_RC=0 TSX_FAKE_POST_UPDATE_SLEEP=2 NOWDATE=2026-03-01 NOWHHMM=12:40 run now >/dev/null 2>&1 & RP=$!
sleep 1
NOWDATE=2026-03-01 NOWHHMM=12:40 run stop-hold set step2 "$REASON" >/dev/null 2>&1; rc=$?
wait $RP
chk "$rc/$(cat "$PU" 2>/dev/null | tr '\n' ' ')/$(grep -c '^CALL reboot' "$T/calls")" "0/1 1 /0" "20m-8: the install ran its step, no restart after the STOP"
grep -q 'restart refused: STOP hold of step2' "$T/tsx-autoupdate.log" || { echo "FAIL: 20m-8: no log line of the refused restart"; fail=1; }
chk "$(blk)" "hold stop step2|reason $REASON|" "20m-8: the block after the install"

# 20m-9: only the clear ends it; after it the normal paths come back (Install restarts the open restart)
out=$(NOWDATE=2026-03-01 NOWHHMM=12:50 run stop-hold clear step2 2>&1); rc=$?
chk "$rc/$([ -e "$T/state/holds/step2" ] && echo held)/$([ -e "$T/run/restart-block" ] && echo block)" "0//" "20m-9: clear: no hold, no block"
case $out in *"the STOP hold of step2 is cleared (it was: $REASON)."*) :;; *) echo "FAIL: 20m-9: clear text '$out'"; fail=1;; esac
grep -qF "stop-hold: the STOP hold of step2 cleared by hand (it was: $REASON)" "$T/tsx-autoupdate.log" || { echo "FAIL: 20m-9: no log line of the clear"; fail=1; }
chk "$(ha .title)/$(ha .restart_required)" "Restart required to finish the update/true" "20m-9: Home Assistant after the clear"
run stop-hold list >/dev/null 2>&1; chk "$?" 1 "20m-9: list: none"
reset_calls; NOWDATE=2026-03-01 NOWHHMM=12:51 run now >/dev/null 2>&1
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 20m-9: Install did not restart after the clear"; fail=1; }
chk "$(pctl_reboot | cut -d/ -f1-2)" "0/1" "20m-9: tsx-panelctl reboot works again"

# 20m-10: a board-step hold and a STOP: the STOP wins in the block; its clear gives the board-step hold back,
# unchanged; post-update 0 then ends that hold as before
reset_state 72; rm -f "$PU"; printf "$SIM_BOARD" > "$T/sim.txt"; conf manual on
TSX_FAKE_POST_UPDATE_RC=23 NOWDATE=2026-03-03 NOWHHMM=12:00 run now >/dev/null
: > "$T/sim.txt"
NOWDATE=2026-03-03 NOWHHMM=12:01 run stop-hold set step2 "$REASON" >/dev/null
chk "$(pu_state)/$(head -n 1 "$T/run/restart-block")" "hold 23/hold stop step2" "20m-10: both: the STOP in the block, post_update unchanged"
ha .release_summary | grep -qF 'The board step after an install is not done either (hold 23).' || { echo "FAIL: 20m-10: the notes do not name the board-step hold"; fail=1; }
NOWDATE=2026-03-03 NOWHHMM=12:02 run stop-hold clear step2 >/dev/null
chk "$(pu_state)/$(blk)/$(ha .title)" "hold 23/hold 23|/Update stopped: check the panel" "20m-10: after the clear: the board-step hold as before"
TSX_FAKE_POST_UPDATE_RC=0 NOWDATE=2026-03-03 NOWHHMM=12:03 run post-update >/dev/null 2>&1
chk "$(pu_state)/$([ -e "$T/run/restart-block" ] && echo block)" "/" "20m-10: post-update 0 ends the board-step hold"

# 20m-11: a damaged hold (no reason, a bad name) still stops
reset_state 73; conf manual on; mkdir -p "$T/state/holds"; : > "$T/state/holds/BAD_NAME"
NOWDATE=2026-03-03 NOWHHMM=12:10 run refresh >/dev/null
chk "$(head -n 1 "$T/run/restart-block")" "hold stop unknown" "20m-11: a bad name: owner unknown"
printf "$SIM_BOARD" > "$T/sim.txt"; reset_calls
NOWDATE=2026-03-03 NOWHHMM=12:11 run now >/dev/null 2>&1
grep -qE '^APK upgrade( --force-missing-repositories)?$' "$T/apk.calls" && { echo "FAIL: 20m-11: a damaged hold did not stop the install"; fail=1; }
case $(pctl_reboot) in "1/0/"*"a STOP holds the panel (BAD_NAME: no reason in the file)"*) :;; *) echo "FAIL: 20m-11: tsx-panelctl: $(pctl_reboot)"; fail=1;; esac
run status | grep -qF 'Only a person ends it: tsx-autoupdate stop-hold clear NAME (NAME as tsx-autoupdate stop-hold list shows it)' || { echo "FAIL: 20m-11: the status names clear unknown"; fail=1; }
ha .release_summary | grep -q 'stop-hold clear unknown' && { echo "FAIL: 20m-11: the notes name clear unknown"; fail=1; }
run stop-hold clear BAD_NAME >/dev/null; chk "$?/$(ls "$T/state/holds")" "0/" "20m-11: clear by the file name"
# a FIFO in the folder: it holds, and no status write and no tsx-panelctl reboot waits on it
mkfifo "$T/state/holds/fifo"
# waitfor PID: at most 10 s, then FAIL and kill
waitfor() {
	for _ in $(seq 1 100); do kill -0 "$1" 2>/dev/null || break; sleep 0.1; done
	if kill -0 "$1" 2>/dev/null; then echo "FAIL: 20m-11: $2 waits on a FIFO hold"; fail=1; kill "$1"; fi
	wait "$1" 2>/dev/null
}
( NOWDATE=2026-03-03 NOWHHMM=12:12 run refresh >/dev/null 2>&1 ) & waitfor $! "the status write"
chk "$(head -n 1 "$T/run/restart-block")" "hold stop fifo" "20m-11: a FIFO entry holds"
( pctl_reboot > "$T/pctl-fifo.out" ) & waitfor $! "tsx-panelctl reboot"
case $(cat "$T/pctl-fifo.out") in "1/0/"*"a STOP holds the panel (fifo: no reason in the file)"*) :;;
	*) echo "FAIL: 20m-11: tsx-panelctl with a FIFO hold: $(cat "$T/pctl-fifo.out")"; fail=1;; esac
( run stop-hold list > "$T/list-fifo.out" 2>&1 ) & waitfor $! "stop-hold list"
grep -qx 'stop-hold fifo set - reason (none)' "$T/list-fifo.out" || { echo "FAIL: 20m-11: list with a FIFO: $(cat "$T/list-fifo.out")"; fail=1; }
( run stop-hold clear fifo >/dev/null 2>&1 ) & waitfor $! "stop-hold clear"
chk "$(ls "$T/state/holds")" "" "20m-11: clear of the FIFO entry"

# 20m-12: a status write that runs at the same time as the set never leaves the panel without the block
reset_state 74; conf manual on; NOWDATE=2026-03-03 NOWHHMM=12:20 run check >/dev/null
( for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do NOWDATE=2026-03-03 NOWHHMM=12:21 run refresh >/dev/null 2>&1; done ) & RP=$!
NOWDATE=2026-03-03 NOWHHMM=12:21 run stop-hold set step2 "$REASON" >/dev/null 2>&1; rc=$?
chk "$rc/$(head -n 1 "$T/run/restart-block")" "0/hold stop step2" "20m-12: set during refresh runs: exit 0 and the block"
wait $RP
chk "$(head -n 1 "$T/run/restart-block")" "hold stop step2" "20m-12: the block after the refresh runs"
unset TSX_FAKE_PRE_UPDATE TSX_FAKE_PRE_UPDATE_PEEK TSX_FAKE_POST_UPDATE TSX_FAKE_POST_UPDATE_FIELDS

# 20m-13: a board without the board step: a STOP writes the block and stops everything; the clear removes the block
NOWDATE=2026-03-03 NOWHHMM=12:22 run refresh >/dev/null
chk "$(head -n 1 "$T/run/restart-block")" "hold stop step2" "20m-13: no hook: the STOP block"
printf "$SIM_BOARD" > "$T/sim.txt"; reset_calls
NOWDATE=2026-03-03 NOWHHMM=12:23 run now >/dev/null 2>&1
grep -qE '^APK upgrade( --force-missing-repositories)?$' "$T/apk.calls" && { echo "FAIL: 20m-13: no hook: installed during the STOP"; fail=1; }
NOWDATE=2026-03-03 NOWHHMM=12:24 run stop-hold clear step2 >/dev/null
[ -e "$T/run/restart-block" ] && { echo "FAIL: 20m-13: no hook: the block stays after the clear"; fail=1; }
reset_calls; NOWDATE=2026-03-03 NOWHHMM=12:25 run now >/dev/null 2>&1
grep -qE '^APK upgrade( --force-missing-repositories)?$' "$T/apk.calls" || { echo "FAIL: 20m-13: no hook: no install after the clear"; fail=1; }
reset_state 75

# 20n: no way out to the network (the panel's WAN drops every packet: unit 2 in U2-5). apk-tools 3.0.8 then
# waits 60 s for each address in apk update, and also in apk info -v for a repository with no cached index
# (measured: AUTOUPDATE-OFFLINE). The fake apk waits NETW seconds for such a call, or the --timeout if it is
# smaller (TSX_APK_NET_TIMEOUT=TO stands for the 20 s of the panel). The boot makes no network call, apk update
# is bounded by the timeout, and the run lock is free while apk update waits.
ms() { "$REALDATE" +%s%3N; }
NETW=6 TO=2
OFFLINE_UPD='WARNING: updating and opening https://tsx-aports.example.org/v3.24/common/aarch64/APKINDEX.tar.gz: Operation timed out
WARNING: updating and opening https://tsx-aports.example.org/v3.24/fake/aarch64/APKINDEX.tar.gz: Operation timed out
WARNING: updating https://dl-cdn.alpinelinux.org/alpine/v3.24/main/aarch64/APKINDEX.tar.gz: Operation timed out
WARNING: updating https://dl-cdn.alpinelinux.org/alpine/v3.24/community/aarch64/APKINDEX.tar.gz: Operation timed out
v3.24.4-84-ge15f85eaef7 [https://dl-cdn.alpinelinux.org/alpine/v3.24/main]
v3.24.4-83-g2ae38f2a3d1 [https://dl-cdn.alpinelinux.org/alpine/v3.24/community]
2 unavailable, 2 stale; 28581 distinct packages available'
offrun() { APK_NET_WAIT=$NETW TSX_APK_NET_TIMEOUT=$TO APK_UPDATE_RC=4 run "$@"; }
lockfree() { ( flock -n 9 ) 9>>"$1"; }   # lockfree FILE: 0 = nobody holds FILE now
reset_opts() { : > "$T/apk.opts"; : > "$T/apk.waits"; : > "$T/apk.nolog"; }

# 20n-0: with the network (no wait), a check runs apk update with --timeout 20 (the panel's value) and apk
# info -v with --no-network; the simulation as before (no option)
reset_state 80; conf manual on; reset_opts
NOWDATE=2026-03-04 NOWHHMM=11:00 run check >/dev/null
chk "$(sort -u "$T/apk.opts" | tr '\n' ';')" "info -v nonet=1 timeout=none;update nonet=0 timeout=20;upgrade --simulate nonet=0 timeout=none;" "20n-0: the options of a check"
chk "$(cat "$T/apk.waits")" "" "20n-0: no wait with the network"

# 20n-1: the boot (the init script runs it before the default runlevel goes on) makes no network call
echo boot-81 > "$T/bootid"; rm -rf "$T/state" "$T/run"; reset_calls; reset_opts
t0=$(ms); NOWDATE=2026-03-04 NOWHHMM=11:01 offrun boot >/dev/null 2>&1; t1=$(ms)
chk "$(cat "$T/apk.waits")/$(cat "$T/apk.opts")" "/info -v nonet=1 timeout=none" "20n-1: the boot: apk info -v with --no-network, no wait"
[ $((t1 - t0)) -lt 1500 ] || { echo "FAIL: 20n-1: the boot took $((t1 - t0)) ms with no network"; fail=1; }
chk "$(sed -n 's/^running_version //p' "$T/state/fields")" 0.3.5 "20n-1: the boot recorded the running release"
reset_opts; NOWDATE=2026-03-04 NOWHHMM=11:02 offrun refresh >/dev/null 2>&1
chk "$(cat "$T/apk.waits")" "" "20n-1: refresh: no wait"

# 20n-2: the tick in the window (auto, idle, packages pending from the old index): apk update waits only the
# timeout; while it waits, the run lock is free and the apk lock is held; the check says the repositories are
# unreachable, so nothing installs and nothing restarts
conf auto on; printf "$SIM_BOARD" > "$T/sim.txt"; printf '%s\n' "$OFFLINE_UPD" > "$T/update.txt"
reset_calls; reset_opts; : > "$T/tsx-autoupdate.log"
t0=$(ms); NOWDATE=2026-03-04 NOWHHMM=04:00 offrun >/dev/null 2>&1 & TP=$!
sleep 1
lockfree "$T/run/autoupdate.lock" && rl=free || rl=held
lockfree "$T/run/autoupdate-apk.lock" && al=free || al=held
wait $TP; t1=$(ms)
chk "$rl/$al" "free/held" "20n-2: while apk update waits: the run lock is free, the apk lock is held"
chk "$(cat "$T/apk.waits")" "update waited $TO" "20n-2: apk update waits the timeout, not apk's own"
d=$((t1 - t0)); [ $d -ge $((TO * 1000)) ] && [ $d -lt $((TO * 1000 + 2500)) ] || { echo "FAIL: 20n-2: the tick took $d ms (timeout $TO s, apk's own wait $NETW s)"; fail=1; }
chk "$(sed -n 's/^repo_blocked //p' "$T/state/fields")/$(jf "$T/run/update.json" .pending_count)" "1/2" "20n-2: unreachable (blocked), two pending from the old index"
jf "$T/run/update.json" .repo_warning | grep -q 'repository unreachable (https://dl-cdn.alpinelinux.org/alpine/v3.24/community, https://dl-cdn.alpinelinux.org/alpine/v3.24/main); not installing' || { echo "FAIL: 20n-2: repo_warning '$(jf "$T/run/update.json" .repo_warning)'"; fail=1; }
grep -qE '^APK upgrade( --force-missing-repositories)?$' "$T/apk.calls" && { echo "FAIL: 20n-2: installed with no network"; fail=1; }
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20n-2: restarted with no network"; fail=1; }
grep -q 'install: not installing: .*repository unreachable' "$T/tsx-autoupdate.log" || { echo "FAIL: 20n-2: no 'not installing' line"; fail=1; }
chk "$(grep -c 'APKINDEX.tar.gz: Operation timed out$' "$T/tsx-autoupdate.log")" 4 "20n-2: the output of apk update is in the log (written under the run lock)"
grep -q 'update ' "$T/apk.nolog" 2>/dev/null || { echo "FAIL: 20n-2: apk update without --no-logfile (apk would write /var/log/apk.log outside the run lock)"; fail=1; }
lockfree "$T/run/autoupdate.lock" && lockfree "$T/run/autoupdate-apk.lock" || { echo "FAIL: 20n-2: a lock is still held after the tick"; fail=1; }

# 20n-3: a program that needs the run lock (step 2 of uc-pxx) takes it at once while the tick's apk update
# waits; the tick then skips its locked part (no simulation, no status write, no install) and writes nothing to
# the log while that program holds the lock (step 2's data migrate copies /var/log): the skip goes to stderr
reset_calls; reset_opts; : > "$T/tsx-autoupdate.log"; rm -f "$T/holder"
lc0=$(sed -n 's/^last_check //p' "$T/state/fields")
NOWDATE=2026-03-04 NOWHHMM=04:15 offrun >/dev/null 2>"$T/tick.err" & TP=$!
sleep 1
( flock -n 9 && { echo "got $(cksum < "$T/tsx-autoupdate.log")" > "$T/holder"; sleep 3; echo "end $(cksum < "$T/tsx-autoupdate.log")" >> "$T/holder"; } ) 9>>"$T/run/autoupdate.lock" & HP=$!
wait $TP
chk "$(sed -n 's/^got .*/got/p' "$T/holder" 2>/dev/null)" got "20n-3: the run lock was taken at once while apk update waited"
grep -q 'another run is active (.*/autoupdate.lock)' "$T/tick.err" || { echo "FAIL: 20n-3: no skip line on stderr: $(cat "$T/tick.err")"; fail=1; }
wait $HP
chk "$(sed -n 's/^end //p' "$T/holder")" "$(sed -n 's/^got //p' "$T/holder")" "20n-3: no log write while the program held the run lock"
chk "$(grep -c 'tick skipped' "$T/tsx-autoupdate.log")" 0 "20n-3: no skip line in the log after the apk update"
grep -q '^APK upgrade' "$T/apk.calls" && { echo "FAIL: 20n-3: the tick ran its locked part while the run lock was held"; fail=1; }
chk "$(sed -n 's/^last_check //p' "$T/state/fields")" "$lc0" "20n-3: no status write by the skipped tick"

# 20n-4: Install (now) and the check of the init script while a tick's apk update waits: both skip at once
# (one apk update at a time), status 0; post-update by hand still runs (it takes only the run lock)
reset_calls; reset_opts; : > "$T/tsx-autoupdate.log"
NOWDATE=2026-03-04 NOWHHMM=04:30 offrun >/dev/null 2>&1 & TP=$!
sleep 1
t0=$(ms); NOWDATE=2026-03-04 NOWHHMM=04:30 offrun now >/dev/null 2>&1; r1=$?
NOWDATE=2026-03-04 NOWHHMM=04:30 offrun check >/dev/null 2>&1; r2=$?; t1=$(ms)
NOWDATE=2026-03-04 NOWHHMM=04:30 offrun post-update >/dev/null 2>&1; r3=$?
wait $TP
chk "$r1/$r2/$r3" "0/0/0" "20n-4: now and check skip with status 0; post-update runs"
[ $((t1 - t0)) -lt 1500 ] || { echo "FAIL: 20n-4: the skips took $((t1 - t0)) ms"; fail=1; }
chk "$(grep -c 'another tsx-autoupdate run is active (.*/autoupdate-apk.lock): \(now\|check\) skipped' "$T/tsx-autoupdate.log")" 2 "20n-4: two skip lines (the apk lock)"
chk "$(grep -c '^update' "$T/apk.opts")" 1 "20n-4: one apk update"

# 20n-5: a tick while another run holds the run lock (an install, a board step, step 2): no apk update at all
reset_calls; reset_opts; : > "$T/tsx-autoupdate.log"
( flock -x 9; sleep 3 ) 9>>"$T/run/autoupdate.lock" & HP=$!; sleep 0.5
NOWDATE=2026-03-04 NOWHHMM=04:45 offrun >/dev/null 2>&1; r1=$?
chk "$r1/$(wc -l < "$T/apk.calls")" "0/0" "20n-5: the tick skips before apk update"
chk "$(grep -c 'another tsx-autoupdate run is active (.*/autoupdate.lock): tick skipped' "$T/tsx-autoupdate.log")" 1 "20n-5: the skip line"
wait $HP

# 20n-5b: check takes the run lock for its state part: it skips (no apk update, no status write) while another
# run holds it, and a check after the probe skips without a log write
reset_calls; reset_opts; : > "$T/tsx-autoupdate.log"; lc0=$(sed -n 's/^last_check //p' "$T/state/fields")
( flock -x 9; sleep 2 ) 9>>"$T/run/autoupdate.lock" & HP=$!; sleep 0.5
NOWDATE=2026-03-04 NOWHHMM=04:46 offrun check >/dev/null 2>&1; r1=$?
chk "$r1/$(wc -l < "$T/apk.calls")/$(sed -n 's/^last_check //p' "$T/state/fields")" "0/0/$lc0" "20n-5b: check skips while the run lock is held"
wait $HP
reset_calls; : > "$T/tsx-autoupdate.log"
NOWDATE=2026-03-04 NOWHHMM=04:47 offrun check >/dev/null 2>"$T/check.err" & TP=$!; sleep 1
( flock -n 9 && sleep 3 ) 9>>"$T/run/autoupdate.lock" & HP=$!
wait $TP
chk "$(wc -c < "$T/tsx-autoupdate.log")/$(grep -c 'another run is active' "$T/check.err")" "0/1" "20n-5b: a check after its apk update skips on stderr, no log write"
wait $HP

# 20n-7: run_locked takes the run lock before it lets the apk lock go (a window with neither lock would let a
# second apk update start while this run installs)
fn=$(sed -n '/^run_locked() {/,/^}/p' "$BIN")
fl=$(printf '%s\n' "$fn" | grep -n 'flock -n 8' | head -n 1 | cut -d: -f1)
el=$(printf '%s\n' "$fn" | grep -n 'exec 9>&-' | head -n 1 | cut -d: -f1)
[ -n "$fl" ] && [ -n "$el" ] && [ "$fl" -lt "$el" ] || { echo "FAIL: 20n-7: run_locked lets fd 9 go before the run lock (flock line $fl, exec line $el)"; fail=1; }

# 20n-6: a STOP hold set while the tick's apk update waits: it is set at once (no lock), and the tick then
# installs nothing and restarts nothing; with the network back, still nothing until the clear
reset_calls; reset_opts; : > "$T/update.txt"
NOWDATE=2026-03-04 NOWHHMM=04:50 offrun >/dev/null 2>&1 & TP=$!
sleep 1
NOWDATE=2026-03-04 NOWHHMM=04:50 run stop-hold set step2 "offline test" >/dev/null 2>&1; r1=$?
wait $TP
chk "$r1/$(head -n 1 "$T/run/restart-block")" "0/hold stop step2" "20n-6: the STOP is set during the apk update"
NOWDATE=2026-03-04 NOWHHMM=04:51 run >/dev/null 2>&1
grep -qE '^APK upgrade( --force-missing-repositories)?$' "$T/apk.calls" && { echo "FAIL: 20n-6: installed during the STOP"; fail=1; }
grep -q '^CALL reboot' "$T/calls" && { echo "FAIL: 20n-6: restarted during the STOP"; fail=1; }
chk "$(head -n 1 "$T/run/restart-block")" "hold stop step2" "20n-6: the block stays"
NOWDATE=2026-03-04 NOWHHMM=04:52 run stop-hold clear step2 >/dev/null
reset_state 82; conf auto on

# ---- 14: no Chromium call at all ------------------------------------------------
grep -qi chromium "$T/apk.calls" "$T/calls" "$T/tsx-autoupdate.log" && { echo "FAIL: 14: a Chromium call or log line"; fail=1; }
grep -q '^APK-FD8 .*autoupdate.lock' "$T/fd8.log" 2>/dev/null && { echo "FAIL: 14: apk upgrade got the descriptor of the lock"; fail=1; }
grep -qE '^APK-FD[89].*autoupdate(-apk)?\.lock' "$T/fd8.log" 2>/dev/null && { echo "FAIL: 14: apk update or upgrade got a lock descriptor: $(grep -E 'autoupdate(-apk)?\.lock' "$T/fd8.log" | sort -u)"; fail=1; }

# ---- 22: the quiet view: the mode auto shows an update only when a person must act ----
view() { ha '[.installed_version, .latest_version, .restart_required] | map(tostring) | join("|")'; }
QUIET="0.3.5|0.3.5|false"
D=1767240000   # an epoch time for wait_since
# 22a: pending, the screen is on in the window: nothing shows, the real state is in update.json
reset_state 220; conf auto on; echo "on 40" > "$T/idled"; printf "$SIM_BOARD" > "$T/sim.txt"
NOWDATE=2026-03-01 NOWHHMM=04:00 NOWEPOCH=$D run >/dev/null
chk "$(view)" "$QUIET" "22a: pending in the mode auto: no update shown"
chk "$(ha .release_summary)" "Automatic update is on. The panel installs updates by itself in the window 03:00-05:00, while the screen is off." "22a: the notes"
chk "$(sed -n 's/^latest //p' "$T/run/update.state")" 0.3.5 "22a: update.state (panel app): no update shown"
chk "$(jf "$T/run/update.json" '[.latest_version, .pending_count] | join("|")')" "0.3.6|2" "22a: update.json has the real state"
NOWEPOCH=$D NOWHHMM=12:00 run status | grep -q '^latest: *0.3.6$' || { echo "FAIL: 22a: status does not show the pending release"; fail=1; }
NOWEPOCH=$D NOWHHMM=12:00 run status | grep -q '^Home Assistant: no update shown' || { echo "FAIL: 22a: status does not say that Home Assistant shows no update"; fail=1; }
# 22b: still open one day later: quiet. Two days later: shown, with the reason. No check outside the window.
reset_calls
NOWDATE=2026-03-02 NOWHHMM=05:59 NOWEPOCH=$((D + 93599)) run >/dev/null
grep -q '^APK update' "$T/apk.calls" && { echo "FAIL: 22b: a check outside the window"; fail=1; }
sed -i "s/^checked_at .*/checked_at $((D + 100000))/" "$T/state/fields"   # the check of the next night
NOWDATE=2026-03-02 NOWHHMM=12:00 NOWEPOCH=$((D + 172799)) run >/dev/null
chk "$(view)" "$QUIET" "22b: open for less than two days: quiet"
NOWDATE=2026-03-03 NOWHHMM=12:00 NOWEPOCH=$((D + 172800)) run >/dev/null
chk "$(view)" "0.3.5|0.3.6|false" "22b: open for two days: shown"
ha .release_summary | head -n 1 | grep -q 'could not finish the update by itself for two days' || { echo "FAIL: 22b: no reason"; fail=1; }
grep -q '^APK update' "$T/apk.calls" && { echo "FAIL: 22b: a check outside the window"; fail=1; }
# 22c: the panel does it at last: quiet again, also while the restart is on its way
echo 0.3.6 > "$T/board.next"; echo blank > "$T/idled"
NOWDATE=2026-03-04 NOWHHMM=04:00 NOWEPOCH=$((D + 259200)) run >/dev/null
grep -q '^CALL reboot' "$T/calls" || { echo "FAIL: 22c: no restart"; fail=1; }
echo boot-221 > "$T/bootid"; : > "$T/sim.txt"
NOWDATE=2026-03-04 NOWHHMM=04:15 NOWEPOCH=$((D + 260100)) run >/dev/null
chk "$(view)|$(ha .release_summary)" "0.3.6|0.3.6|false|up to date" "22c: after the restart"
chk "$(sed -n 's/^wait_since //p' "$T/state/fields")" "" "22c: nothing is open"
# 22d: AUTO_RESTART=off: the install is automatic, the restart is not: shown
rm -f "$T/state/reboot-marker"; reset_state 222; conf auto off; printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
NOWDATE=2026-03-05 NOWHHMM=04:00 NOWEPOCH=$D run >/dev/null
chk "$(view)" "0.3.5|0.3.6 (restart required)|true" "22d: a restart that only a person starts shows"
# the setting changes to on: the panel restarts by itself in the next window, so it is quiet
conf auto on; NOWHHMM=12:00 NOWEPOCH=$D run refresh >/dev/null
chk "$(view)" "$QUIET" "22d: AUTO_RESTART on again: quiet"
# 22e: manual shows the update, a change to auto hides it and starts the two days now
reset_state 223; conf manual on; printf "$SIM_BOARD" > "$T/sim.txt"
NOWDATE=2026-03-06 NOWHHMM=12:00 NOWEPOCH=$D run >/dev/null
chk "$(view)" "0.3.5|0.3.6|false" "22e: manual: shown"
conf auto on; NOWHHMM=12:00 NOWEPOCH=$((D + 900000)) run refresh >/dev/null
chk "$(view)" "$QUIET" "22e: auto: quiet"
# 22f: a clock that was wrong does not count as two days
sed -i 's/^wait_since .*/wait_since 300/' "$T/state/fields"
NOWHHMM=12:00 NOWEPOCH=$D run >/dev/null
chk "$(view)|$(sed -n 's/^wait_since //p' "$T/state/fields")" "$QUIET|$D" "22f: a time before 2024 starts again"
# 22g: a repository that stays away, with nothing pending
reset_state 224; conf auto on
echo 'WARNING: updating and opening https://dl-cdn.alpinelinux.org/alpine/v3.24/main/armv7/APKINDEX.tar.gz: DNS: name does not exist' > "$T/update.txt"
NOWDATE=2026-03-07 NOWHHMM=04:00 NOWEPOCH=$D run >/dev/null
chk "$(view)" "$QUIET" "22g: a repository away for one night: quiet"
NOWDATE=2026-03-09 NOWHHMM=04:00 NOWEPOCH=$((D + 172800)) run >/dev/null
chk "$(view)" "0.3.5|0.3.5 (check the panel)|false" "22g: away for two days: shown"
: > "$T/update.txt"
NOWDATE=2026-03-09 NOWHHMM=04:15 NOWEPOCH=$((D + 173700)) run >/dev/null
chk "$(view)" "$QUIET" "22g: back again: quiet"
# 22h: the health check after the update fails: shown. A later tick checks again.
reset_state 225; conf auto on; rm -rf "$T/state"; mkdir -p "$T/state"; : > "$T/state/reboot-marker"
NOWHHMM=04:00 RC_SERVICE_RC=1 run healthcheck >/dev/null
chk "$(ha .latest_version | sed 's/^[^ ]* //')" "(check the panel)" "22h: a failed health check shows"
ha .release_summary | grep -q 'kiosk service not running' || { echo "FAIL: 22h: no reason: $(ha .release_summary)"; fail=1; }
NOWHHMM=12:00 RC_SERVICE_RC=1 run >/dev/null
chk "$(ha .latest_version | sed 's/^[^ ]* //')" "(check the panel)" "22h: it stays while the check fails"
printf '#!/bin/sh\necho 200\n' > "$T/bin/curl"
NOWHHMM=12:15 run >/dev/null
chk "$(view)" "$QUIET" "22h: the panel is fine again: quiet"
# 22i: a person installs in the mode auto: the full view while it runs
reset_state 226; conf auto on; printf "$SIM_BOARD" > "$T/sim.txt"; echo 0.3.6 > "$T/board.next"
NOWHHMM=12:00 run now >/dev/null
chk "$(jf "$T/during.json" '[.in_progress, .latest_version] | map(tostring) | join("|")')" "true|0.3.6" "22i: install now in the mode auto: the progress shows"

fld() { sed -n "s/^$1 //p" "$T/state/fields"; }
setf() { sed -i "s/^$1 .*/$1 $2/" "$T/state/fields"; }
# 22j: no tick in the window (no power at night, or a window with no quarter hour): a check by day,
# one in 26 hours, no install, and the update shows after two days
reset_state 227; conf auto on; printf "$SIM_BOARD" > "$T/sim.txt"
for h in 0 1 25 26 47; do NOWHHMM=12:00 NOWEPOCH=$((D + h * 3600)) run >/dev/null; done
chk "$(grep -c '^APK update' "$T/apk.calls")/$(grep -c '^APK upgrade$' "$T/apk.calls")" 2/0 "22j: checks at 0 and 26 hours, no install"
chk "$(view)" "$QUIET" "22j: quiet for two days"
NOWHHMM=12:00 NOWEPOCH=$((D + 172800)) run >/dev/null
chk "$(view)" "0.3.5|0.3.6|false" "22j: shown after two days"
reset_state 228; printf 'MODE=auto\nWINDOW=03:05-03:10\nAUTO_RESTART=on\n' > "$T/autoupdate.conf"; printf "$SIM_BOARD" > "$T/sim.txt"
for h in 0 48; do NOWHHMM=03:15 NOWEPOCH=$((D + h * 3600)) run >/dev/null; done
chk "$(view)" "0.3.5|0.3.6|false" "22j: a window with no tick: shown after two days"
# 22k: a failed install does not mark a later update as failed
reset_state 229; conf auto on; printf "$SIM_BOARD" > "$T/sim.txt"
NOWHHMM=04:00 NOWEPOCH=$D APK_UPGRADE_RC=1 run >/dev/null
NOWHHMM=05:15 NOWEPOCH=$((D + 4500)) run >/dev/null
ha .release_summary | grep -q 'automatic install failed (apk upgrade rc=1)' || { echo "FAIL: 22k: the failure does not show: $(ha .release_summary)"; fail=1; }
: > "$T/sim.txt"; NOWHHMM=04:00 NOWEPOCH=$((D + 86400)) run >/dev/null
printf '(1/1) Upgrading libfoo (1.0-r0 -> 1.1-r0)\n' > "$T/sim.txt"; echo "on 40" > "$T/idled"
NOWHHMM=04:00 NOWEPOCH=$((D + 864000)) run >/dev/null; NOWHHMM=05:15 NOWEPOCH=$((D + 868500)) run >/dev/null
chk "$(view)" "$QUIET" "22k: another update later, not tried yet: quiet"
echo blank > "$T/idled"; NOWHHMM=04:00 NOWEPOCH=$((D + 950400)) APK_UPGRADE_RC=1 run >/dev/null; NOWHHMM=05:15 NOWEPOCH=$((D + 954900)) run >/dev/null
chk "$(view)" "0.3.5|0.3.5 + 1 package|false" "22k: it fails too: shown"
# 22l: a damaged wait_since: the boot writes the status. refresh keeps a time in the future (the clock is behind)
for v in 17x 08; do
	setf wait_since $v; rm -f "$T/run/update.state"
	NOWHHMM=12:00 NOWEPOCH=$((D + 954900)) run boot >/dev/null 2>&1; chk "$?/$([ -s "$T/run/update.state" ] && echo written)" 0/written "22l: boot with wait_since $v"
done
setf wait_since $((D + 954900)); NOWHHMM=12:00 NOWEPOCH=$D run refresh >/dev/null
chk "$(fld wait_since)" $((D + 954900)) "22l: refresh keeps wait_since"
setf wait_since ""
( flock 8; NOWHHMM=12:00 NOWEPOCH=$D run refresh >/dev/null 8>&-; fld wait_since ) 8>>"$T/run/autoupdate.lock" | grep -q . && { echo "FAIL: 22l: refresh wrote the state while another run holds the lock"; fail=1; }
# 22m: health: a page that wants a login answers, so it is reachable. An error of the server is a failure
for c in 200/OK 401/OK 404/OK 502/FAILED 000/FAILED; do
	: > "$T/state/reboot-marker"; printf '#!/bin/sh\necho %s\n' "${c%/*}" > "$T/bin/curl"
	NOWHHMM=12:00 NOWEPOCH=$D run healthcheck >/dev/null; h=$(fld health); chk "${h%%:*}" "${c#*/}" "22m: http ${c%/*}"
done
# a failure from a version without health_ha: the Home Assistant connection still counts
setf health "FAILED: panel app not connected to Home Assistant (after 180 s)"; setf health_ha ""
printf '#!/bin/sh\necho 200\n' > "$T/bin/curl"; mkdir -p "$T/runlevels/default"; : > "$T/runlevels/default/tsx-panel-app"; : > "$T/initd/tsx-panel-app"
printf 'pid %s\nfirst_frame 1\nha_connected 0\n' "$$" > "$T/run/panel-app.state"
NOWHHMM=12:00 NOWEPOCH=$D run >/dev/null; h=$(fld health); chk "${h%%:*}" FAILED "22m: not connected: still failed"
sed -i 's/^ha_connected.*/ha_connected 1/' "$T/run/panel-app.state"
NOWHHMM=12:00 NOWEPOCH=$D run >/dev/null; chk "$(fld health)" OK "22m: connected: OK"
# 22n: the check again: one call in a tick, no lock descriptor in it, and none after the result OK
printf '#!/bin/sh\nreadlink /proc/self/fd/8 | grep autoupdate.lock >> "%s/curl.fd8"\necho call >> "%s/curl.n"\necho 502\n' "$T" "$T" > "$T/bin/curl"
setf health "FAILED: page not reachable (http 502)"; NOWHHMM=12:00 NOWEPOCH=$D run >/dev/null
chk "$(grep -c call "$T/curl.n")/$([ -s "$T/curl.fd8" ] && echo lock)" 1/ "22n: one check without the lock descriptor"
setf health OK; NOWHHMM=12:15 NOWEPOCH=$D run >/dev/null; chk "$(grep -c call "$T/curl.n")" 1 "22n: no check after OK"
# 22o: a board step that did not end shows at once and asks for the power, also after a killed run
for s in owed "retry 1"; do
	reset_state 230; conf auto on; NOWHHMM=12:00 NOWEPOCH=$D run >/dev/null
	setf post_update "$s"; NOWHHMM=12:15 NOWEPOCH=$((D + 900)) run >/dev/null
	chk "$(view)" "0.3.5|0.3.5 (not finished)|false" "22o: $s: shown at once"
	ha .release_summary | head -n 1 | grep -q 'did not finish. Keep the power on' || { echo "FAIL: 22o: $s: no reason"; fail=1; }
	setf in_progress 1; NOWHHMM=12:30 NOWEPOCH=$((D + 1800)) run >/dev/null
	chk "$(ha .in_progress)|$(view)|$(fld post_update)" "false|0.3.5|0.3.5 (not finished)|false|$s" "22o: $s after a killed run"
done
# 22p: a killed run: a board step by hand (post_update empty) can still write, so "busy" stays. No hook: it ends
reset_state 231; NOWHHMM=12:00 NOWEPOCH=$D run >/dev/null
setf in_progress 1; NOWHHMM=12:15 NOWEPOCH=$((D + 900)) run >/dev/null; chk "$(fld in_progress)" 0 "22p: no hook: a killed run ends"
printf 'tsx_board_post_update() { return 0; }\n' > "$T/hookboard.sh"; cat "$TSX_BOARD_CONF" >> "$T/hookboard.sh"
setf in_progress 1; TSX_BOARD_CONF="$T/hookboard.sh" NOWHHMM=12:30 NOWEPOCH=$((D + 1800)) run >/dev/null
chk "$(fld in_progress)/$(cat "$T/run/restart-block" 2>/dev/null)" 1/busy "22p: a hook and nothing owed: busy stays"
setf post_update owed; TSX_BOARD_CONF="$T/hookboard.sh" NOWHHMM=12:45 NOWEPOCH=$((D + 2700)) run >/dev/null
chk "$(fld in_progress)/$(cat "$T/run/restart-block" 2>/dev/null)" "0/hold owed" "22p: a hook and owed: hold owed"

[ $fail = 0 ] && echo "PASS tsx-autoupdate flow (check/install/window/idle/status/healthcheck/repositories/kernel/new packages/panel app/board hooks/STOP holds)"
exit $fail
