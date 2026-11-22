#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The unit-2 case of 2026-11-21 (docs/adaptive-brightness.md): the old UC-P10
start curve (a log line, 40 at 0 lux to 240 at 500 lux, floor 16, top 240)
and one learned point, 758 lux at a share 0.30417 of the top (the file of the
unit). The owner saw the room at 8 lux stay at level 73: the curve was flat.
Prints the levels at 0 2 8 30 120 350 758 lux. Exit 0 when 8 lux stays well
below the point (less than 0.75 x the level at 758 lux), 1 when the curve is
flat there. It runs with any tsx_brightness.py, old or new.
Usage: brightness-unit2-case.py PATH-TO-tsx_brightness.py"""
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("tsx_brightness", sys.argv[1])
tb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tb)
c = tb.Curve(tb.log_ramp(40, 240, 500), 16, 240)
c.load_json('{"version": 1, "points": [{"lux": 758.0, "frac": 0.30417, "t": 1795320896}]}')
lv = {lux: int(round(c.level_for_lux(lux))) for lux in (0, 2, 8, 30, 120, 350, 758)}
print(" ".join("%d:%d" % kv for kv in sorted(lv.items())))
sys.exit(0 if lv[8] < 0.75 * lv[758] else 1)
