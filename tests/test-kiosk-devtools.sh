#!/bin/bash
# Host test for the DevTools flags of kiosk-session (DEVTOOLS-9222 fix).
# 1. With KIOSK_DEVTOOLS=1 the browser gets exactly
#    --remote-debugging-port=9222 --remote-debugging-address=127.0.0.1,
#    and no --remote-allow-origins. With KIOSK_DEVTOOLS=0 it gets no DevTools
#    flag. No shipped file sets --remote-allow-origins.
# 2. The fake DevTools servers of the tests refuse a WebSocket with an Origin
#    header (403), as Chromium does without --remote-allow-origins. So
#    test-kiosk-page, test-buttons (tsx-buttons), test-bench (tsx-bench) and
#    test-esphome (the voice shim) show that those clients send no Origin.
# 3. tsx-kiosk-reveal, end to end against such a server: the page is
#    revealed. A copy of the tool that sends an Origin is not.
# Usage: tests/test-kiosk-devtools.sh
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib/paths.sh"
SESSION=$(P usr/local/bin/kiosk-session)
DEFAULTS=$(P usr/local/share/tsx/defaults/kiosk.conf)
REVEAL=$(P usr/local/bin/tsx-kiosk-reveal)
T=$(mktemp -d); PIDS=
trap 'for p in $PIDS; do kill $p 2>/dev/null || true; done; rm -rf "$T"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
ok() { echo "ok: $*"; }

# ---- 1. the flags
grep -n 'KIOSK_DEVTOOLS" = 1 ] && set --' "$SESSION" > "$T/lines" || true
[ "$(wc -l < "$T/lines")" = 1 ] || fail "want one DevTools flag line in kiosk-session, got: $(cat "$T/lines")"
cut -d: -f2- "$T/lines" > "$T/flags.sh"
flags() { env -i PATH="$PATH" KIOSK_DEVTOOLS="$1" sh -c "set -- --first; . '$T/flags.sh' || true; printf '%s\n' \"\$@\""; }
want=$(printf '%s\n' --first --remote-debugging-port=9222 --remote-debugging-address=127.0.0.1)
[ "$(flags 1)" = "$want" ] || fail "KIOSK_DEVTOOLS=1: flags '$(flags 1 | tr '\n' ' ')'"
ok "KIOSK_DEVTOOLS=1: --remote-debugging-port=9222 --remote-debugging-address=127.0.0.1, nothing else"
for v in 0 "" yes; do
	[ "$(flags "$v")" = --first ] || fail "KIOSK_DEVTOOLS='$v': flags '$(flags "$v" | tr '\n' ' ')'"
done
ok "KIOSK_DEVTOOLS=0, empty or yes: no DevTools flag"
# Only comments of kiosk-session may name the flag. The same for the other
# files of the packages (docs and tests are not shipped).
n=$(grep -v '^[[:space:]]*#' "$SESSION" | grep -c -- 'remote-allow-origins' || true)
[ "$n" = 0 ] || fail "kiosk-session gives --remote-allow-origins ($n lines)"
bad=$(cd "$TSX_ROOT" && grep -rIn -- '--remote-allow-origins' $TSX_PKGS 2>/dev/null | grep -v ':[0-9]*:[[:space:]]*#' || true)
[ -z "$bad" ] || fail "a shipped file gives --remote-allow-origins: $bad"
ok "no shipped file gives --remote-allow-origins (only comments name it)"
n=$(grep -v '^[[:space:]]*#' "$SESSION" | grep -c -E 'remote-debugging-(address|port)' || true)
[ "$n" = 1 ] || fail "kiosk-session: want one line with the DevTools address and port, got $n"
grep -qx 'KIOSK_DEVTOOLS=1' "$DEFAULTS" || fail "kiosk.conf: KIOSK_DEVTOOLS=1 is not the default"
[ "$(grep -c '^KIOSK_EXTRA_FLAGS=' "$DEFAULTS")" = 1 ] && ! grep '^KIOSK_EXTRA_FLAGS=' "$DEFAULTS" | grep -q -- '--remote-' ||
	fail "kiosk.conf: the default KIOSK_EXTRA_FLAGS has a --remote- flag"
grep -q '"${KIOSK_DEVTOOLS:=0}"' "$SESSION" || fail "kiosk-session: KIOSK_DEVTOOLS is not 0 when no file sets it"
ok "kiosk.conf: KIOSK_DEVTOOLS=1, no --remote- flag in KIOSK_EXTRA_FLAGS. kiosk-session: 0 when no file sets it"

# ---- 2. the fakes refuse an Origin
# handshake PORT PATH [ORIGIN]: print the status code of a WebSocket handshake
handshake() {
	python3 -I - "$@" <<'PY'
import socket, sys
port, path = int(sys.argv[1]), sys.argv[2]
extra = "Origin: %s\r\n" % sys.argv[3] if len(sys.argv) > 3 else ""
c = socket.create_connection(("127.0.0.1", port), 5)
c.sendall(("GET %s HTTP/1.1\r\nHost: 127.0.0.1:%d\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
           "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n%s\r\n" % (path, port, extra)).encode())
c.settimeout(5); out = b""
while b"\r\n" not in out:
    d = c.recv(4096)
    if not d: break
    out += d
print(out.split(b" ")[1].decode() if out else "none")
PY
}
wait_port() { for _ in $(seq 50); do python3 -I -c "import socket,sys; socket.create_connection(('127.0.0.1', $1), 1)" 2>/dev/null && return 0; sleep 0.1; done; fail "port $1 did not open"; }
P1=$((20000 + RANDOM % 10000)); P2=$((P1 + 1)); P3=$((P1 + 2))
mkdir -p "$T/log"
python3 -I "$HERE/fakesrv.py" $P1 $P2 "$T/log" 2>"$T/fakesrv.err" & PIDS="$PIDS $!"
python3 -I "$HERE/fake-devtools.py" $P3 "$T/dt.log" & PIDS="$PIDS $!"
wait_port $P2; wait_port $P3
for o in http://evil.example 'http://127.0.0.1:9222' null; do
	[ "$(handshake $P2 /devtools/page/P1 "$o")" = 403 ] || fail "fakesrv.py: Origin '$o' not refused"
	[ "$(handshake $P3 /devtools/page/A1 "$o")" = 403 ] || fail "fake-devtools.py: Origin '$o' not refused"
done
[ "$(handshake $P2 /devtools/page/P1)" = 101 ] || fail "fakesrv.py: no Origin, no 101"
[ "$(handshake $P3 /devtools/page/A1)" = 101 ] || fail "fake-devtools.py: no Origin, no 101"
[ "$(wc -l < "$T/log/cdp-refused.log")" = 3 ] || fail "fakesrv.py: want 3 refused lines"
[ "$(grep -c '^refused origin ' "$T/dt.log")" = 3 ] || fail "fake-devtools.py: want 3 refused lines"
ok "fakesrv.py and fake-devtools.py: 403 for a WebSocket with an Origin, 101 without"
grep -q 'websockets.serve(ws_handler, "127.0.0.1", ws_port, origins=\[None\])' "$HERE/esphome-fake-devtools.py" ||
	fail "esphome-fake-devtools.py does not refuse an Origin (origins=[None])"
ok "esphome-fake-devtools.py: origins=[None] (only a request with no Origin)"

# ---- 3. tsx-kiosk-reveal against a DevTools that refuses an Origin
cat > "$T/reveal-fake.py" <<'PY'
import base64, hashlib, json, socket, struct, sys, threading
port, logf = int(sys.argv[1]), sys.argv[2]
def log(s):
    with open(logf, "a") as f: f.write(s + "\n")
def conn(c):
    try:
        req = b""
        while b"\r\n\r\n" not in req:
            d = c.recv(4096)
            if not d: return
            req += d
        head = req.split(b"\r\n\r\n")[0].decode().split("\r\n")
        if head[0].startswith("GET /json/list"):
            body = json.dumps([{"id": "P1", "type": "page", "url": "https://ha.example.org/",
                                "webSocketDebuggerUrl": "ws://127.0.0.1:%d/devtools/page/P1" % port}]).encode()
            c.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n" % len(body) + body)
            return
        if any(l.lower().startswith("origin:") for l in head[1:]):
            log("refused"); c.sendall(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n"); return
        key = [l.split(":", 1)[1].strip() for l in head if l.lower().startswith("sec-websocket-key")][0]
        acc = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        c.sendall(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                   "Sec-WebSocket-Accept: %s\r\n\r\n" % acc).encode())
        buf = b""
        def need(n):
            nonlocal buf
            while len(buf) < n:
                d = c.recv(65536)
                if not d: raise EOFError
                buf += d
            r, buf = buf[:n], buf[n:]; return r
        while True:
            b0, b1 = need(2); ln = b1 & 127
            if ln == 126: ln = struct.unpack(">H", need(2))[0]
            elif ln == 127: ln = struct.unpack(">Q", need(8))[0]
            mask = need(4); m = json.loads(bytes(x ^ mask[i % 4] for i, x in enumerate(need(ln))))
            ex = m.get("params", {}).get("expression", "")
            val = "painted" if "first-contentful-paint" in ex else "#123456"
            log("%s %s" % (m["method"], val))
            o = json.dumps({"id": m["id"], "result": {"result": {"type": "string", "value": val}}}).encode()
            c.sendall(bytes([0x81, len(o)]) + o if len(o) < 126 else bytes([0x81, 126]) + struct.pack(">H", len(o)) + o)
    except (EOFError, OSError, ValueError):
        pass
    finally:
        c.close()
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port)); s.listen(8)
while True:
    a, _ = s.accept(); threading.Thread(target=conn, args=(a,), daemon=True).start()
PY
P4=$((P1 + 3))
python3 -I "$T/reveal-fake.py" $P4 "$T/rv.log" & PIDS="$PIDS $!"
wait_port $P4
mkdir -p "$T/bin" "$T/run"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/swaymsg"; chmod +x "$T/bin/swaymsg"
reveal() {   # reveal TOOL TIMEOUT: run it, print its log
	PATH="$T/bin:$PATH" TSX_KIOSK_READY="$T/run/kiosk.ready" TSX_REVEAL_DEVTOOLS=127.0.0.1:$P4 \
		timeout 30 python3 -I "$1" https://ha.example.org/ --devtools 1 --timeout "$2" 2>&1 || true
}
out=$(reveal "$REVEAL" 10)
echo "$out" | grep -q 'revealed: page painted (background #123456)' || fail "tsx-kiosk-reveal: not revealed by the page: $out"
grep -q '^revealed page painted ' "$T/run/kiosk.ready" || fail "tsx-kiosk-reveal: kiosk.ready '$(cat "$T/run/kiosk.ready")'"
! grep -q refused "$T/rv.log" || fail "tsx-kiosk-reveal sent an Origin"
ok "tsx-kiosk-reveal: sends no Origin, the page is revealed when painted"
# The check has teeth: a copy that sends an Origin never gets the page.
sed 's#Sec-WebSocket-Version: 13\\r\\n\\r\\n#Sec-WebSocket-Version: 13\\r\\nOrigin: http://evil.example\\r\\n\\r\\n#' "$REVEAL" > "$T/reveal-origin"
cmp -s "$REVEAL" "$T/reveal-origin" && fail "cannot make the copy of tsx-kiosk-reveal that sends an Origin"
: > "$T/rv.log"; rm -f "$T/run/kiosk.ready"
out=$(reveal "$T/reveal-origin" 2)
echo "$out" | grep -q 'revealed: timeout' || fail "the copy with an Origin: '$out'"
grep -q refused "$T/rv.log" || fail "the copy with an Origin: no refused handshake"
ok "a copy of tsx-kiosk-reveal that sends an Origin is refused and reveals only at the timeout"
echo "PASS test-kiosk-devtools"
