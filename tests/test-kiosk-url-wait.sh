#!/bin/bash
# Host test for url_wait and url_parts of kiosk-session: the bounded wait for
# the server of KIOSK_URL before the browser starts (the boot race where a
# Home Assistant page loads from its cache before the network is up and shows
# "Unable to connect"). The test cuts the two functions out of the script and
# runs them with a fake curl that gives a list of HTTP codes and a fake
# swaymsg, then with the real curl against a local server and a closed port.
# It also checks where kiosk-session calls url_wait and the default in
# kiosk.conf. Each run has a time limit, so a broken bound fails the test and
# does not hang it.
# Usage: tests/test-kiosk-url-wait.sh
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib/paths.sh"
SESSION=$(P usr/local/bin/kiosk-session)
DEFAULTS=$(P usr/local/share/tsx/defaults/kiosk.conf)
T=$(mktemp -d)
SRV=
trap '[ -n "$SRV" ] && kill $SRV 2>/dev/null; rm -rf "$T"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
ok() { echo "ok: $*"; }
LIMIT=30

sed -n '/^url_parts() {$/,/^}$/p; /^url_wait() {$/,/^}$/p' "$SESSION" > "$T/fn.sh"
grep -q '^url_parts() {$' "$T/fn.sh" && grep -q '^url_wait() {$' "$T/fn.sh" && [ "$(wc -l < "$T/fn.sh")" -gt 20 ] ||
	fail "cannot cut url_parts and url_wait out of kiosk-session"
sh -n "$T/fn.sh" || fail "url_wait: syntax error"

# The fake curl: it prints the first code of $T/codes and drops it. The last
# code stays. Each call adds one line to $T/calls. The fake swaymsg succeeds
# when $T/sway says alive.
mkdir -p "$T/bin"
cat > "$T/bin/curl" <<'EOF'
#!/bin/sh
echo "$*" >> "$FAKE/calls"
c=$(head -n 1 "$FAKE/codes")
[ "$(wc -l < "$FAKE/codes")" -gt 1 ] && sed -i 1d "$FAKE/codes"
printf '%s' "$c"
[ "$c" = 000 ] && exit 7
exit 0
EOF
cat > "$T/bin/swaymsg" <<'EOF'
#!/bin/sh
echo "$*" >> "$FAKE/swaycalls"
st=$(cat "$FAKE/sway" 2>/dev/null)
[ "$st" = alive-once ] && { echo gone > "$FAKE/sway"; exit 0; }
[ "$st" = alive ]
EOF
chmod +x "$T/bin/curl" "$T/bin/swaymsg"

# run URL WAIT CODES...: run url_wait with the fake curl, then echo STARTED (the
# browser start). WAIT "unset" leaves KIOSK_URL_WAIT out. RUN_SWAYSOCK set:
# passed on as SWAYSOCK. Sets CALLS, ERR, OUT and SECS.
run() {
	_url=$1 _wait=$2; shift 2
	printf '%s\n' "$@" > "$T/codes"; : > "$T/calls"; : > "$T/swaycalls"
	_env=(PATH="$T/bin:$PATH" FAKE="$T" KIOSK_URL="$_url")
	[ "$_wait" = unset ] || _env+=(KIOSK_URL_WAIT="$_wait")
	[ -n "${RUN_SWAYSOCK:-}" ] && _env+=(SWAYSOCK="$RUN_SWAYSOCK")
	_t0=$(date +%s)
	_rc=0
	timeout $LIMIT env -i "${_env[@]}" sh -euc ". $T/fn.sh; url_wait; echo STARTED" > "$T/out" 2> "$T/err" || _rc=$?
	[ $_rc != 124 ] || fail "url_wait '$_url' (wait $_wait) did not end in $LIMIT s"
	[ $_rc = 0 ] || fail "url_wait '$_url' (wait $_wait): exit $_rc, log '$(cat "$T/err")'"
	SECS=$(($(date +%s) - _t0))
	CALLS=$(wc -l < "$T/calls")
	ERR=$(cat "$T/err")
	OUT=$(cat "$T/out")
}
U=https://ha.example.org/dashboard-x

# url_parts: the probe and the logged host for each form of URL.
parts() {   # parts URL WANT_HOST WANT_PROBE
	got=$(env -i KIOSK_URL="$1" sh -euc ". $T/fn.sh; url_parts; printf '%s|%s' \"\$_host\" \"\$_probe\"")
	[ "$got" = "$2|$3" ] || fail "url_parts '$1': got '$got', want '$2|$3'"
}
parts https://ha.example.org ha.example.org https://ha.example.org/
parts https://ha.example.org/ ha.example.org https://ha.example.org/
parts https://ha.example.org:8123/lovelace/0 ha.example.org:8123 https://ha.example.org:8123/lovelace/0
parts 'https://user:pw@ha.example.org:8123/lovelace?token=ABC#frag' ha.example.org:8123 https://ha.example.org:8123/lovelace
parts 'https://h.example.org?auth=SECRET' h.example.org https://h.example.org/
parts 'http://h.example.org#frag' h.example.org http://h.example.org/
parts 'http://[::1]:8123/x?y=1' '[::1]:8123' 'http://[::1]:8123/x'
parts 'http://[fe80::1%25eth0]:8123/a/b' '[fe80::1%25eth0]:8123' 'http://[fe80::1%25eth0]:8123/a/b'
parts 'http://u@192.0.2.5/p@q' 192.0.2.5 'http://192.0.2.5/p@q'
ok "url_parts: 9 URL forms (port, user part, query, fragment, no path, IPv6, zone id, @ in the path)"

run "$U" 0 000
[ "$CALLS" = 0 ] && [ -z "$ERR" ] && [ "$OUT" = STARTED ] || fail "KIOSK_URL_WAIT=0: $CALLS probes, log '$ERR', out '$OUT'"
ok "KIOSK_URL_WAIT=0: no probe, no log, the browser starts"

for u in http://127.0.0.1:8080/setup file:///usr/share/x.html "" chrome://gpu; do
	run "$u" 5 000
	[ "$CALLS" = 0 ] && [ "$OUT" = STARTED ] || fail "URL '$u': $CALLS probes, out '$OUT'"
done
ok "the local setup page and URLs that are not http or https: no probe"

run "$U" unset 200
[ "$CALLS" = 1 ] && [ -z "$ERR" ] && [ "$OUT" = STARTED ] || fail "an answer at once: $CALLS probes, log '$ERR'"
[ "$(cat "$T/calls")" = "-q -g -k -s -o /dev/null -w %{http_code} --connect-timeout 2 -m 2 $U" ] ||
	fail "probe arguments: $(cat "$T/calls")"
ok "the server answers at once: one probe (-q first, -g, -k), no log, no wait"

run 'https://user:s3cret@ha.example.org:8123/lovelace?token=ABC#frag' 20 000 200
[ "$CALLS" = 2 ] || fail "URL with user part and query: $CALLS probes"
[ "$(sed -n 1p "$T/calls")" = "-q -g -k -s -o /dev/null -w %{http_code} --connect-timeout 2 -m 2 https://ha.example.org:8123/lovelace" ] ||
	fail "URL with user part and query: probe '$(sed -n 1p "$T/calls")'"
if grep -Eq 'user|s3cret|token|ABC|frag' "$T/calls" "$T/err"; then fail "user part or query in the probe or the log: $(cat "$T/calls" "$T/err")"; fi
echo "$ERR" | grep -q "for ha.example.org:8123 " || fail "host in the log: '$ERR'"
ok "a URL with user, password, query and fragment: the probe and the log hold only scheme, host:port and path"

run 'https://h.example.org?auth=SECRET' 20 000 200
if grep -q SECRET "$T/calls" "$T/err"; then fail "a query without a path reaches the probe or the log"; fi
ok "a query without a path: not in the probe, not in the log"

for c in 101 204 301 302 401 403 404 418 499; do
	run "$U" 5 "$c"
	[ "$CALLS" = 1 ] || fail "HTTP $c: $CALLS probes"
done
ok "any answer 1xx to 4xx ends the wait at once"

run "$U" 20 000 000 502 302
[ "$CALLS" = 4 ] && [ "$OUT" = STARTED ] || fail "no answer, no answer, 502, 302: $CALLS probes, want 4"
echo "$ERR" | grep -q "^kiosk-session: waiting up to 20 s for ha.example.org (answer: 000) (uptime " || fail "no waiting line: '$ERR'"
echo "$ERR" | grep -q "^kiosk-session: ha.example.org answered (HTTP 302) after [0-9]* s (uptime " || fail "no answered line: '$ERR'"
[ "$(echo "$ERR" | wc -l)" = 2 ] || fail "want 2 log lines: '$ERR'"
[ "$SECS" -le 6 ] || fail "4 probes took $SECS s"
ok "no answer and a 5xx answer: a probe each second until an answer below 500, two log lines"

run "$U" 2 000
[ "$CALLS" -ge 2 ] && [ "$CALLS" -le 5 ] || fail "a server that never answers, bound 2 s: $CALLS probes"
[ "$SECS" -le 5 ] || fail "bound 2 s: the wait took $SECS s"
[ "$OUT" = STARTED ] || fail "bound 2 s: no browser start"
echo "$ERR" | grep -q "ha.example.org did not answer in 2 s (last: 000), loading the page anyway" || fail "no give-up line: '$ERR'"
ok "a server that never answers: the wait ends at the bound (2 s, took $SECS s, $CALLS probes), the browser starts"

run "$U" 2 503
echo "$ERR" | grep -q "did not answer in 2 s (last: 503)" || fail "5xx for good: '$ERR'"
ok "a 5xx answer for good: the wait ends at the bound too"

# The sway path: the browser role must end without a browser when its sway has gone.
echo gone > "$T/sway"
RUN_SWAYSOCK=$T/sway.sock run "$U" 20 000
[ "$CALLS" = 1 ] || fail "sway gone: $CALLS probes, want 1"
[ -z "$OUT" ] || fail "sway gone: the browser would start ('$OUT')"
echo "$ERR" | grep -q "the compositor has gone, no browser start" || fail "sway gone: log '$ERR'"
grep -qx -- '-t get_version' "$T/swaycalls" || fail "sway gone: swaymsg call '$(cat "$T/swaycalls")'"
[ "$SECS" -le 2 ] || fail "sway gone: took $SECS s"
ok "sway gone during the wait (SWAYSOCK set, swaymsg fails): no browser start, one log line"
echo alive > "$T/sway"
RUN_SWAYSOCK=$T/sway.sock run "$U" 20 000 000 200
[ "$CALLS" = 3 ] && [ "$OUT" = STARTED ] || fail "sway alive: $CALLS probes, out '$OUT'"
[ "$(wc -l < "$T/swaycalls")" = 4 ] || fail "sway alive: want a swaymsg check after each failed probe and after each later probe, got $(wc -l < "$T/swaycalls")"
ok "sway alive (swaymsg answers): the wait goes on, the browser starts after the answer"
echo alive-once > "$T/sway"
RUN_SWAYSOCK=$T/sway.sock run "$U" 20 000 200
[ "$CALLS" = 2 ] || fail "sway gone in the last sleep: $CALLS probes, want 2"
[ -z "$OUT" ] || fail "sway gone in the last sleep, the probe answers: the browser would start ('$OUT')"
echo "$ERR" | grep -q "the compositor has gone, no browser start" || fail "sway gone in the last sleep: log '$ERR'"
ok "sway gone during the last sleep, the next probe answers: no browser start"
echo alive > "$T/sway"
RUN_SWAYSOCK=$T/sway.sock run "$U" 20 200
[ "$CALLS" = 1 ] && [ "$OUT" = STARTED ] && [ ! -s "$T/swaycalls" ] || fail "an answer at once on sway: $CALLS probes, swaymsg '$(cat "$T/swaycalls")'"
ok "an answer at once on sway: no swaymsg check, the browser starts"
echo gone > "$T/sway"
run "$U" 20 000 000 200
[ "$CALLS" = 3 ] && [ "$OUT" = STARTED ] && [ ! -s "$T/swaycalls" ] || fail "no SWAYSOCK (cage): $CALLS probes, swaymsg '$(cat "$T/swaycalls")'"
ok "no SWAYSOCK (the cage path): no swaymsg check"

for w in abc -3 "1 2" 99999 99999999999999999999; do
	run "$U" "$w" 000 200
	[ "$CALLS" = 2 ] || fail "KIOSK_URL_WAIT='$w': $CALLS probes"
	echo "$ERR" | grep -q "waiting up to 30 s" || fail "KIOSK_URL_WAIT='$w' is not the default 30: '$ERR'"
done
run "$U" unset 000 200
echo "$ERR" | grep -q "waiting up to 30 s" || fail "unset KIOSK_URL_WAIT is not 30: '$ERR'"
run "$U" 9999 000 200
echo "$ERR" | grep -q "waiting up to 9999 s" || fail "KIOSK_URL_WAIT=9999 is not taken: '$ERR'"
ok "an unset or wrong KIOSK_URL_WAIT (also 5 digits and more) gives the default 30; 4 digits are taken"

# No curl: no wait (a board without curl still starts the browser).
mkdir -p "$T/nocurl"
# run-all.sh puts an sh first on PATH that runs "busybox sh", so busybox goes
# in too.
for b in sh busybox awk cut sleep cat; do
	p=$(command -v $b) && ln -s "$p" "$T/nocurl/$b" || :
done
: > "$T/calls"
_rc=0
timeout $LIMIT env -i PATH="$T/nocurl" KIOSK_URL="$U" KIOSK_URL_WAIT=5 "$T/nocurl/sh" -euc ". $T/fn.sh; url_wait" 2> "$T/err" || _rc=$?
[ $_rc = 0 ] || fail "no curl: exit $_rc"
[ ! -s "$T/err" ] || fail "no curl: log '$(cat "$T/err")'"
ok "no curl on the board: no wait"

# The real curl (only if the host has it): a local server answers, a closed
# port does not.
real() {   # real URL WAIT: run url_wait with the real curl
	_rc=0
	timeout $LIMIT env -i PATH="$PATH" KIOSK_URL="$1" KIOSK_URL_WAIT="$2" sh -euc ". $T/fn.sh; url_wait" 2> "$T/err" || _rc=$?
	[ $_rc = 0 ] || fail "real curl '$1': exit $_rc (124 = did not end in $LIMIT s)"
}
if command -v curl >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
	mkdir -p "$T/www"; echo hi > "$T/www/index.html"
	port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
	python3 -m http.server -b 127.0.0.1 -d "$T/www" "$port" >/dev/null 2>&1 & SRV=$!
	for _ in $(seq 50); do curl -s -o /dev/null "http://127.0.0.1:$port/" && break; sleep 0.1; done
	real "http://127.0.0.1:$port/index.html" 5
	[ ! -s "$T/err" ] || fail "real curl, a server that answers: log '$(cat "$T/err")'"
	real "http://127.0.0.1:$port/missing" 5
	[ ! -s "$T/err" ] || fail "real curl, 404: log '$(cat "$T/err")'"
	# {} and [ in the path: one request (-g), so one code. Without -g, curl
	# makes two requests ("404404") or fails on [ (exit 3).
	real "http://127.0.0.1:$port/x{1,2}" 2
	[ ! -s "$T/err" ] || fail "real curl, {} in the path: log '$(cat "$T/err")'"
	real "http://127.0.0.1:$port/f[x" 2
	[ ! -s "$T/err" ] || fail "real curl, [ in the path: log '$(cat "$T/err")'"
	kill $SRV; wait $SRV 2>/dev/null || true; SRV=
	_t0=$(date +%s)
	real "http://127.0.0.1:$port/" 2
	s=$(($(date +%s) - _t0))
	grep -q "did not answer in 2 s (last: 000)" "$T/err" || fail "real curl, closed port: '$(cat "$T/err")'"
	[ "$s" -le 5 ] || fail "real curl, closed port: took $s s"
	ok "the real curl: 200, 404 and paths with {} or [ end the wait at once, a closed port gives 000 and the bound ($s s)"
else
	echo "SKIP: the real-curl part (no curl or python3 on this host)"
fi

# The call site: once, in the browser section, after the sway session has
# started sway, before the cage-only block, cage and Chromium.
[ "$(grep -c '^url_wait$' "$SESSION")" = 1 ] || fail "want one call of url_wait in kiosk-session"
call=$(grep -n '^url_wait$' "$SESSION" | cut -d: -f1)
sway=$(grep -n 'exec sway -c' "$SESSION" | cut -d: -f1)
browser=$(grep -n '^# --- browser ---' "$SESSION" | cut -d: -f1)
cageif=$(awk -v b="$browser" 'NR > b && /^if \[ \$sway = 0 \]; then$/ { print NR; exit }' "$SESSION")
cage=$(grep -n 'exec cage -d' "$SESSION" | cut -d: -f1)
chrom=$(grep -n '^chromium-browser "\$@" --app=' "$SESSION" | cut -d: -f1)
[ -n "$cageif" ] || fail "no cage-only block after the browser marker"
[ "$sway" -lt "$call" ] && [ "$browser" -lt "$call" ] && [ "$call" -lt "$cageif" ] && [ "$call" -lt "$cage" ] && [ "$call" -lt "$chrom" ] ||
	fail "url_wait call at line $call: want after 'exec sway' ($sway) and the browser marker ($browser), before the cage-only block ($cageif), cage ($cage) and chromium ($chrom)"
ok "kiosk-session calls url_wait once, just before the browser starts, outside the cage-only block"
grep -q '^		url_parts; host=$_host$' "$SESSION" || fail "the splash host does not come from url_parts (a query or user part would show)"
[ "$(grep -c 'host=${KIOSK_URL#' "$SESSION")" = 0 ] || fail "an old host parse of KIOSK_URL is left in kiosk-session"
ok "the splash text takes its host from url_parts"
grep -q '^KIOSK_URL_WAIT=30$' "$DEFAULTS" || fail "kiosk.conf defaults: no KIOSK_URL_WAIT=30"
ok "kiosk.conf defaults: KIOSK_URL_WAIT=30"
echo "PASS test-kiosk-url-wait"
