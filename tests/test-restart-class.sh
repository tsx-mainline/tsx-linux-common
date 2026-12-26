#!/bin/sh
# Host test of tsx-restart-class (the restart class by files of tsx-autoupdate):
# runs tests/restart-class-check.py with python3.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
if ! command -v python3 >/dev/null 2>&1; then echo "SKIPPED: no python3"; exit 0; fi
python3 -I "$HERE/restart-class-check.py" || exit 1
echo "PASS tsx-restart-class (boot path, closure, overlap, removal, new library, scripts, marker, errors, 32-bit)"
