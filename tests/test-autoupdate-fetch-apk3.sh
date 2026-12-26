#!/bin/bash
# The restart class by files of tsx-autoupdate with the real apk-tools 3 of
# Alpine: apk fetch of the pending packages and the real tsx-restart-class
# against a small local repository that the test builds and signs with a
# one-time key in the container. It needs docker, an Alpine 3.24 image and
# network in the container (apk add abuild python3), so it runs on a build host:
#   tests/run-all.sh --docker      or      bash tests/test-autoupdate-fetch-apk3.sh
# Settings (environment):
#   TSX_FETCH_IMAGE   the image (default alpine:3.24; arm64v8/alpine:3.24
#                     runs the apk of the panels under qemu)
#   TSX_FETCH_BIN     another tsx-autoupdate to run in place of the one of
#                     this repo (a comparison with an older one)
#   TSX_FETCH_KEEP    a folder: the result and the logs are copied there
# The cases (the decision that the pre hook gets):
#   plain           a package with no file on the boot path: 0
#   two-dot-plus    two packages, one name with a dot and a plus: 0
#   plain-ours-missing  plain, with a repository of this project missing
#                   (apk fetch --force-missing-repositories): 0
#   boot-path       the new version has a file under /lib/firmware: 1
#   other-version   the world holds NAME<3: apk upgrade installs 2-r0, apk
#                   fetch takes 3-r0 (not the pending version): 1
#   index-drift     the index changes between the fetch and the upgrade (a
#                   wrapper of apk adds a repository with 3-r0, a file under
#                   /lib/firmware): pre hook 0 (2-r0 plain), post hook 1
#                   (the safety net: another version than the inspected one)
#   fetch-fails     the index names the package, its file is gone: 1
# The inner part is tests/lib/autoupdate-fetch-apk3-inner.sh (busybox sh).
set -u
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/.." && pwd)
IMG=${TSX_FETCH_IMAGE:-alpine:3.24}
command -v docker >/dev/null 2>&1 || { echo "SKIP: no docker"; exit 0; }
docker image inspect "$IMG" >/dev/null 2>&1 || { echo "FAIL: no image $IMG (docker pull $IMG on a host with network)"; exit 1; }
O=$(mktemp -d); trap 'rm -rf "$O"' EXIT
binarg=
if [ -n "${TSX_FETCH_BIN:-}" ]; then cp "$TSX_FETCH_BIN" "$O/tsx-autoupdate"; binarg=/out/tsx-autoupdate; fi
docker run --rm -v "$ROOT:/src:ro" -v "$O:/out" "$IMG" sh /src/tests/lib/autoupdate-fetch-apk3-inner.sh /out $binarg
rc=$?
cat "$O/result.txt" 2>/dev/null
if [ -n "${TSX_FETCH_KEEP:-}" ]; then mkdir -p "$TSX_FETCH_KEEP" && cp -r "$O"/. "$TSX_FETCH_KEEP"/; fi
[ $rc = 0 ] && grep -qx 'PASS' "$O/result.txt" 2>/dev/null
