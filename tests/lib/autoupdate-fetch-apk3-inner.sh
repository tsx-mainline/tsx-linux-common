#!/bin/sh
# autoupdate-fetch-apk3-inner.sh OUT [BIN]: the part of
# tests/test-autoupdate-fetch-apk3.sh that runs in the Alpine container (root,
# busybox sh, the real apk-tools 3). It builds a small signed repository with a
# key made here (abuild-keygen; the key never leaves the container), runs
# tsx-autoupdate now with the fake board (both hooks, TSX_RESTART_BY_FILES=on)
# and the real tsx-restart-class, and writes OUT/result.txt (the lines, then
# PASS or FAIL) and OUT/autoupdate.log.
set -u
OUT=$1; BIN=${2:-/src/autoupdate/usr/local/sbin/tsx-autoupdate}
R=$OUT/result.txt; : > "$R"
fail=0
say() { echo "$*" >> "$R"; }
bad() { say "FAIL: $*"; fail=1; }
finish() { if [ $fail = 0 ]; then say PASS; else say FAIL; fi; exit $fail; }

# The tools for the test repository (abuild) and python3 for the classifier.
need=
command -v abuild-sign >/dev/null 2>&1 || need="$need abuild"
command -v python3 >/dev/null 2>&1 || need="$need python3"
if [ -n "$need" ]; then
	apk add --no-cache -q $need > "$OUT/apk-add.log" 2>&1 || { bad "apk add$need failed (the container needs network, or an image with them)"; finish; }
fi
say "apk: $(apk --version 2>&1 | head -n 1); $(uname -m)"
say "tsx-autoupdate: $(sha256sum "$BIN" | cut -c1-16)"
say "tsx-restart-class: $(sha256sum /src/autoupdate/usr/local/libexec/tsx/tsx-restart-class | cut -c1-16)"

# The one-time key: the repository and the packages are signed, apk checks them.
abuild-keygen -n -a > "$OUT/keygen.log" 2>&1 || { bad "abuild-keygen"; finish; }
cp "$HOME"/.abuild/*.rsa.pub /etc/apk/keys/ || { bad "no public key"; finish; }

# mkpkg REPO NAME VERSION FILE...: build NAME-VERSION-r0 (noarch) with one
# small file at each FILE into /tmp/repo/REPO/$arch (abuild signs the index).
mkpkg() {
	_r=$1 _n=$2 _v=$3; shift 3
	_d=/tmp/aports/$_r/$_n; rm -rf "$_d"; mkdir -p "$_d"
	{
		printf 'pkgname="%s"\npkgver="%s"\npkgrel=0\npkgdesc="fetch test"\nurl="https://example.org"\n' "$_n" "$_v"
		printf 'arch="noarch"\nlicense="MIT"\noptions="!check"\nsource=""\npackage() {\n'
		for _f in "$@"; do printf '\tmkdir -p "$pkgdir%s"; echo "%s %s" > "$pkgdir%s"\n' "${_f%/*}" "$_n" "$_v" "$_f"; done
		printf '}\n'
	} > "$_d/APKBUILD"
	(cd "$_d" && abuild -F -d -P /tmp/repo) > "$OUT/build-$_n-$_v.log" 2>&1 || bad "abuild $_n $_v"
}
mkpkg v1 tsxt-plain 1 /usr/share/tsxt/plain.txt
mkpkg v2 tsxt-plain 2 /usr/share/tsxt/plain.txt
mkpkg v1 'tsxt-a.b+c' 1 /usr/share/tsxt/abc.txt
mkpkg v2 'tsxt-a.b+c' 2 /usr/share/tsxt/abc.txt
mkpkg v1 tsxt-boot 1 /usr/share/tsxt/boot.txt
mkpkg v2 tsxt-boot 2 /usr/share/tsxt/boot.txt /lib/firmware/tsxt-boot.bin
mkpkg v1 tsxt-pin 1 /usr/share/tsxt/pin.txt
mkpkg v2 tsxt-pin 2 /usr/share/tsxt/pin.txt
mkpkg v2 tsxt-pin 3 /usr/share/tsxt/pin.txt
mkpkg v1 tsxt-gone 1 /usr/share/tsxt/gone.txt
mkpkg v2 tsxt-gone 2 /usr/share/tsxt/gone.txt
mkpkg v1 tsxt-drift 1 /usr/share/tsxt/drift.txt
mkpkg v2 tsxt-drift 2 /usr/share/tsxt/drift.txt
mkpkg v3 tsxt-drift 3 /usr/share/tsxt/drift.txt /lib/firmware/tsxt-drift.bin
ARCH=$(apk --print-arch)
# tsxt-gone 2-r0 stays in the index of v2, but its file is gone: the fetch fails.
rm -f "/tmp/repo/v2/$ARCH/tsxt-gone-2-r0.apk"
[ $fail = 0 ] || finish

# apk-tools 3 itself (the reason of the fix): a version constraint is refused,
# the bare name gives NAME-VERSION.apk.
printf '/tmp/repo/v1\n/tmp/repo/v2\n' > /etc/apk/repositories
apk update -q >/dev/null 2>&1 || { bad "apk update of the test repository"; finish; }
mkdir -p /tmp/f1 /tmp/f2
apk fetch --no-logfile -o /tmp/f1 tsxt-plain=2-r0 > /tmp/f1.out 2>&1; c1=$?
apk fetch --no-logfile -o /tmp/f2 tsxt-plain > /tmp/f2.out 2>&1; c2=$?
say "apk fetch tsxt-plain=2-r0: rc=$c1 $(tr '\n' ' ' < /tmp/f1.out)files: $(ls -A /tmp/f1 | tr '\n' ' ')"
say "apk fetch tsxt-plain: rc=$c2 files: $(ls -A /tmp/f2 | tr '\n' ' ')"
[ $c2 = 0 ] && [ "$(ls -A /tmp/f2)" = tsxt-plain-2-r0.apk ] || bad "apk fetch NAME does not give NAME-VERSION.apk"

# The panel's tools: the real flock, sha256sum, sed, awk of busybox; stubs for
# the parts that would act on the host.
T=/tmp/t; mkdir -p "$T/bin" "$T/initd"
for c in reboot rc-service curl; do printf '#!/bin/sh\necho "CALL %s $*" >> %s/calls\nexit 0\n' "$c" "$T" > "$T/bin/$c"; chmod +x "$T/bin/$c"; done
printf 'MODE=manual\nWINDOW=00:00-23:59\nAUTO_RESTART=off\n' > "$T/autoupdate.conf"
echo blank > "$T/idled"
run() {
	PATH="$T/bin:$PATH" TSX_BOARD_CONF=/src/tests/boards/fake/board.sh TSX_CONF_SH=/src/base/usr/local/lib/tsx/conf.sh \
	TSX_DEFAULTS_DIR=/src/autoupdate/usr/local/share/tsx/defaults \
	TSX_AUTOUPDATE_CONF="$T/autoupdate.conf" TSX_RUN_DIR="$T/run" TSX_STATE_DIR="$T/state" \
	TSX_LOG="$T/log" TSX_IDLED_STATE="$T/idled" TSX_INITD="$T/initd" \
	TSX_BUILD_ID_FILE="$T/build-id" TSX_RUNLEVELS="$T/runlevels" \
	TSX_FAKE_PRE_UPDATE="$T/pre.out" TSX_FAKE_POST_UPDATE="$T/post.out" TSX_FAKE_POST_UPDATE_RC=0 \
	TSX_FAKE_POST_UPDATE_FIELDS="$T/state/fields" TSX_FAKE_RESTART_LOG="$T/rl" \
	TSX_RESTART_BY_FILES=on TSX_BOOT_PATH_SERVICES= \
	TSX_RESTART_CLASS=/src/autoupdate/usr/local/libexec/tsx/tsx-restart-class sh "$BIN" "$@"
}

# case_run NAME WANT WORLD...: a fresh state with version 1 of each WORLD
# entry installed from v1 alone, then both repositories (and EXTRA_REPO, when
# set); tsx-autoupdate now; the restart decision of the pre hook must be WANT,
# and the one of the post hook WANT_POST, when set.
case_run() {
	_c=$1 _w=$2; shift 2
	apk del -q $(apk info 2>/dev/null | grep '^tsxt-') > /dev/null 2>&1
	rm -rf "$T/state" "$T/run" "$T/rl" "$T/pre.out" "$T/post.out" "$T/log" /var/cache/apk/*
	echo /tmp/repo/v1 > /etc/apk/repositories
	apk update -q > /dev/null 2>&1 && apk add -q "$@" > "$OUT/add-$_c.log" 2>&1 || { bad "$_c: apk add $*"; return; }
	printf '/tmp/repo/v1\n/tmp/repo/v2\n%s' "${EXTRA_REPO:+$EXTRA_REPO
}" > /etc/apk/repositories
	run now > /dev/null 2>&1
	_pre=$(sed -n 's/^pre \([01]\) .*/\1/p' "$T/rl" 2>/dev/null | head -n 1)
	_post=$(sed -n 's/^post \([01]\) .*/\1/p' "$T/rl" 2>/dev/null | head -n 1)
	say "== $_c: pre hook decision ${_pre:-none} (want $_w), post hook ${_post:-none}${WANT_POST:+ (want $WANT_POST)}"
	grep -E 'restart class by files|apk fetch|unable to select|^Downloading|install:' "$T/log" | sed 's/^[0-9-]*T[0-9:]* tsx-autoupdate: //; s/^/   /' >> "$R"
	say "   installed after: $(apk info -v 2>/dev/null | grep '^tsxt-' | tr '\n' ' ')"
	{ echo "==== $_c"; cat "$T/log"; } >> "$OUT/autoupdate.log"
	[ "$_pre" = "$_w" ] || bad "$_c: the pre hook got ${_pre:-no decision}, want $_w"
	[ -z "${WANT_POST:-}" ] || [ "$_post" = "$WANT_POST" ] || bad "$_c: the post hook got ${_post:-no decision}, want $WANT_POST"
	[ -e "$T/state/fetch" ] && bad "$_c: the fetch folder stays"
}

case_run plain 0 tsxt-plain
grep -q 'restart class by files: tsxt-plain plain' "$OUT/autoupdate.log" || [ "$BIN" != /src/autoupdate/usr/local/sbin/tsx-autoupdate ] || bad "plain: no line 'tsxt-plain plain' of the classifier"
case_run two-dot-plus 0 tsxt-plain 'tsxt-a.b+c'
# A repository of this project is missing (the board category "fake"): the
# fetch runs with --force-missing-repositories (APK_FORCE), still by name.
EXTRA_REPO=/tmp/repo/fake case_run plain-ours-missing 0 tsxt-plain
grep -q 'tsx-aports repository unreachable (/tmp/repo/fake)' "$T/log" || bad "plain-ours-missing: no warning of the missing repository of this project"
case_run boot-path 1 tsxt-boot
grep -q 'tsxt-boot restart its file /lib/firmware/tsxt-boot.bin is on the boot path' "$T/log" || [ "$BIN" != /src/autoupdate/usr/local/sbin/tsx-autoupdate ] || bad "boot-path: the classifier did not name the boot-path file"
# The world holds tsxt-pin<3: apk upgrade installs 2-r0 (the pending version),
# apk fetch tsxt-pin takes 3-r0 (the best of the repositories).
case_run other-version 1 tsxt-pin 'tsxt-pin<3'
grep -q 'the fetched files are not the pending versions (no tsxt-pin-2-r0.apk)' "$T/log" || [ "$BIN" != /src/autoupdate/usr/local/sbin/tsx-autoupdate ] || bad "other-version: no log line of the other version"
apk info -v 2>/dev/null | grep -qx 'tsxt-pin-2-r0' || bad "other-version: apk upgrade did not install the pending 2-r0"
# An index that changes between the fetch and the upgrade (review MINOR-1: a
# repository that failed at the check comes back): a wrapper of the real apk
# adds v3 (tsxt-drift 3-r0, a file under /lib/firmware) just before the real
# apk upgrade. The fetch and the classifier see 2-r0 (plain: pre 0), apk
# upgrade installs 3-r0: the safety net must give the post hook 1.
printf '#!/bin/sh\ncase " $* " in *" upgrade "*) case " $* " in *" --simulate "*) ;; *) echo /tmp/repo/v3 >> /etc/apk/repositories;; esac;; esac\nexec /sbin/apk "$@"\n' > "$T/bin/apk"
chmod +x "$T/bin/apk"
WANT_POST=1 case_run index-drift 0 tsxt-drift
rm -f "$T/bin/apk"
grep -q 'apk installed tsxt-drift in another version than the restart class by files inspected (tsxt-drift-2-r0): restart decision 1' "$T/log" || [ "$BIN" != /src/autoupdate/usr/local/sbin/tsx-autoupdate ] || bad "index-drift: no log line of the safety net"
apk info -v 2>/dev/null | grep -qx 'tsxt-drift-3-r0' || bad "index-drift: the drift did not happen (tsxt-drift-3-r0 not installed)"
case_run fetch-fails 1 tsxt-gone
grep -q 'apk fetch FAILED rc=' "$T/log" || bad "fetch-fails: no line of the failed fetch"
finish
