#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Compare the learned curve of tsx-sensors with tsx_brightness.py.

  sensors-curve-check.py BINARY FOLDER

Random board curves, light scales and learned points go to both programs.
The levels must agree within 0.01."""

import os
import random
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../base/usr/local/lib/tsx"))
import tsx_brightness as tb  # noqa: E402

CASES = 150
LUX = [0, 0.5, 1, 2, 3, 5, 9, 20, 47, 80, 130, 300, 700, 1000, 2500, 3000, 9000, 60000]


def main():
    binary, tmp = sys.argv[1:3]
    rng = random.Random(7)
    env = dict(os.environ, TSX_RUN_DIR=tmp, TSX_ALS_CONF=tmp + "/als.conf", TSX_LEARN_FILE=tmp + "/learn.json",
               TSX_DEFAULTS_DIR=tmp, TSX_KIOSK_CONF=tmp + "/none", TSX_PANEL_BOARD_CONF=tmp + "/none",
               TSX_BACKLIGHT_DIR=tmp + "/none")
    worst = learned = 0
    for case in range(CASES):
        top = rng.choice([23, 255, 4095])
        count = rng.randint(2, 8)
        lux = [0] + sorted(rng.sample(range(1, 5000), count - 1))
        levels = sorted(rng.randint(1, top) for _ in range(count - 1)) + [top]
        base = list(zip(lux, levels))
        lmin = max(1, round(0.03 * top))
        saver = tb.Curve(base, lmin, top)
        saver.scale = rng.choice([None, 1.0, 2.5])
        for i in range(rng.randint(0, 9)):
            saver.add_user_point(tb.lux_to_x(rng.choice([0, 3, 40, 300, 4000]) * rng.random()),
                                 rng.randint(1, top), when=i + 1)
        text = saver.to_json()
        want = tb.Curve(base, lmin, top)
        want.scale = rng.choice([1.0, 4.0])
        learned += want.load_json(text)
        with open(tmp + "/als.conf", "w", encoding="utf-8") as fobj:
            fobj.write('ALS_CURVE="%s"\nALS_SCALE=%s\nBACKLIGHT_MAX=%d\nBACKLIGHT_MIN=%d\n' % (
                " ".join("%d:%d" % p for p in base), want.scale, top, lmin))
        with open(tmp + "/learn.json", "w", encoding="utf-8") as fobj:
            fobj.write(text)
        out = subprocess.run([binary, "--levels"] + [str(v) for v in LUX], env=env, check=True,
                             capture_output=True, text=True).stdout
        got = [float(line.split()[1]) for line in out.splitlines()]
        if len(got) != len(LUX):
            sys.exit("case %d: %d lines" % (case, len(got)))
        for v, level in zip(LUX, got):
            diff = abs(level - want.level_for_lux(v))
            worst = max(worst, diff)
            if diff > 0.01:
                sys.exit("case %d, %s lux: %.3f, and tsx_brightness.py gives %.3f" % (
                    case, v, level, want.level_for_lux(v)))
    print("%d curves, %d learned points, largest difference %.4f" % (CASES, learned, worst))


main()
