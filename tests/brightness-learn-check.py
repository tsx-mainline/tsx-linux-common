#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Checks of tsx_brightness.py: the curve, the user points, the monotone
correction, the file, the reset and the Learner (docs/adaptive-brightness.md).
Usage: brightness-learn-check.py PATH-TO-tsx_brightness.py"""
import importlib.util
import json
import math
import os
import sys
import tempfile
import time

spec = importlib.util.spec_from_file_location("tsx_brightness", sys.argv[1])
tb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tb)

fails = 0


def check(name, cond, extra=""):
    global fails
    print("  %s: %s %s" % ("ok" if cond else "FAIL", name, "" if cond else extra))
    if not cond:
        fails += 1


def monotone(curve, top=200000):
    prev = -1.0
    for i in range(0, 400):
        lux = (top + 1.0) ** (i / 399.0) - 1.0
        lvl = curve.level_for_lux(lux)
        if lvl < prev - 1e-9:
            return False
        prev = lvl
    return True


def wide():
    return tb.Curve(tb.log_ramp(600, 2400, 500), 123, 4095)


NARROW_BASE = [(0, 2), (5, 4), (20, 6), (80, 8), (300, 11), (1000, 13), (3000, 15)]

print("== the start curve")
c = wide()
check("0 lux is the night level", round(c.level_for_lux(0)) == 600)
check("500 lux and more is the day level", round(c.level_for_lux(500)) == 2400 and round(c.level_for_lux(50000)) == 2400)
check("the start curve is monotone", monotone(c))
x = tb.lux_to_x(40)
expect = 600 + (2400 - 600) * x / tb.lux_to_x(500)
check("the start curve is the log curve of log_ramp", abs(c.level_at(x) - expect) < 1.0, "%.1f vs %.1f" % (c.level_at(x), expect))

print("== user points")
c = wide()
c.add_user_point(tb.lux_to_x(50), 400, 1)
check("the curve passes the user point", round(c.level_for_lux(50)) == 400)
check("the curve stays monotone after a darker point", monotone(c))
check("a darker point pulls the points on its left down", c.level_for_lux(0) <= 400 + 1e-6, c.level_for_lux(0))
check("the bright end stays bright", c.level_for_lux(500) > 1500, c.level_for_lux(500))
c.add_user_point(tb.lux_to_x(300), 1200, 2)
check("two points: both hold", round(c.level_for_lux(50)) == 400 and round(c.level_for_lux(300)) == 1200)
check("two points: monotone", monotone(c))
c2 = wide()
c2.add_user_point(tb.lux_to_x(20), 2300, 1)
check("a brighter point lifts the points on its right", c2.level_for_lux(500) >= 2300 and c2.level_for_lux(100) >= 2300)
check("a brighter point: monotone", monotone(c2))
check("a brighter point: the level never exceeds the cap", max(c2.level_for_lux(l) for l in (0, 20, 500, 9999)) <= 4095)
c3 = wide()
c3.add_user_point(tb.lux_to_x(100), 1, 1)
check("a point below the floor is raised to the floor", round(c3.level_for_lux(100)) == 123)
c3.add_user_point(tb.lux_to_x(100), 99999, 2)
check("a point above the top is cut to the top", round(c3.level_for_lux(100)) == 4095)

print("== a new point replaces the points near it")
c = wide()
c.add_user_point(tb.lux_to_x(100), 1500, 1)
c.add_user_point(tb.lux_to_x(110), 1000, 2)
check("one point stays for two close points", len(c.user) == 1 and round(c.level_for_lux(110)) == 1000)
# 100 lux is just below the new point: the curve keeps the slope of the start curve there
check("the newest point wins", round(c.level_for_lux(100)) in range(985, 1010), c.level_for_lux(100))
c = wide()
for i in range(30):
    c.add_user_point(tb.lux_to_x(3.0 * (1.9 ** i)), 700 + 20 * i, i)
check("at most MAX_POINTS user points stay", len(c.user) <= tb.MAX_POINTS, len(c.user))
check("many points: monotone", monotone(c))
check("the oldest point goes first", min(u[2] for u in c.user) > 0)

print("== file")
c = wide()
c.add_user_point(tb.lux_to_x(50), 400, 10)
c.add_user_point(tb.lux_to_x(300), 1200, 20)
text = c.to_json()
data = json.loads(text)
check("the file has version 1 and 2 points", data["version"] == 1 and len(data["points"]) == 2)
check("the file is small", len(text) < 1024, len(text))
d = wide()
n = d.load_json(text)
check("load: 2 points", n == 2)
check("load: the same curve", all(abs(c.level_for_lux(l) - d.level_for_lux(l)) < 0.6 for l in (0, 10, 50, 100, 300, 500)))
e = tb.Curve(tb.log_ramp(300, 1200, 500), 61, 2047)
e.load_json(text)
check("load: the levels scale with the top level", abs(e.level_for_lux(50) - 400 * 2047 / 4095) < 1.0, e.level_for_lux(50))
f = wide()
check("a file that is not JSON is ignored", f.load_json("{nope") == 0 and not f.user)
check("an unknown version is ignored", f.load_json('{"version": 9, "points": []}') == 0)
check("a bad row is skipped", f.load_json('{"version": 1, "points": [{"lux": "x", "frac": 1}]}') == 0)
check("a point with a level of 0 is skipped", f.load_json('{"version": 1, "points": [{"lux": 5, "frac": 0, "t": 1}]}') == 0 and not f.user)

print("== the basis of the file (top level, lux scale) and the conversion of old files")
c = tb.Curve(tb.parse_curve("0:10 4:48 12:48 14:77 21:106 28:133 37:164 123:194 181:225 350:255"), 16, 255, spline=True)
c.scale = 4.0
c.add_user_point(tb.lux_to_x(42), 100, 5)
data = json.loads(c.to_json())
check("to_json writes the basis: top 255, scale 4", data.get("basis") == {"top": 255.0, "scale": 4.0}, data.get("basis"))
check("without a scale the basis has only the top", "scale" not in json.loads(wide().to_json())["basis"])
OLD_UC = '{"version": 1, "points": [{"lux": 10.5, "frac": %.5f, "t": 7}]}' % (100 / 240.0)
dl = tb.Curve([(tb.x_to_lux(x), v) for x, v in c.base], 16, 255, spline=True)
dl.scale = 4.0
check("an old file (no basis) with legacy top 240, scale 1: loads", dl.load_json(OLD_UC, {"top": 240, "scale": 1.0}) == 1)
check("... the level is kept (100 of 240 is 100, not 106)", abs(dl.user[0][1] - 100) < 1e-3, dl.user[0])
check("... the lux goes from scale 1 to 4 (10.5 -> 42)", abs(tb.x_to_lux(dl.user[0][0]) - 42) < 1e-6, tb.x_to_lux(dl.user[0][0]))
check("... it says converted", dl.converted)
e = tb.Curve([(tb.x_to_lux(x), v) for x, v in c.base], 16, 255, spline=True)
e.scale = 4.0
check("the converted file loads again with no change and no conversion",
      e.load_json(dl.to_json(), {"top": 240, "scale": 1.0}) == 1 and not e.converted
      and abs(e.user[0][1] - 100) < 1e-3 and abs(tb.x_to_lux(e.user[0][0]) - 42) < 1e-6)
f = tb.Curve([(tb.x_to_lux(x), v) for x, v in c.base], 16, 255, spline=True)
f.scale = 2.0
f.load_json(dl.to_json())
check("a file with scale 4 on a daemon with scale 2: the lux is halved (42 -> 21), the share stays",
      abs(tb.x_to_lux(f.user[0][0]) - 21) < 1e-6 and abs(f.user[0][1] - 100) < 1e-3 and f.converted)
g = tb.Curve([(tb.x_to_lux(x), v) for x, v in c.base], 16, 255, spline=True)
g.scale = 4.0
check("an old file with no legacy given: as before (a share of this top, no lux change)",
      g.load_json(OLD_UC) == 1 and abs(g.user[0][1] - 255 * 100 / 240.0) < 1e-3 and abs(tb.x_to_lux(g.user[0][0]) - 10.5) < 1e-6 and not g.converted)
h = tb.Curve([(tb.x_to_lux(x), v) for x, v in c.base], 16, 255, spline=True)
h.scale = 4.0
TOP_ONLY = '{"version": 1, "basis": {"top": 240}, "points": [{"lux": 10.5, "frac": %.5f, "t": 7}]}' % (100 / 240.0)
check("a file with a top but no scale and a legacy: the top of the file, the scale of the legacy",
      h.load_json(TOP_ONLY, {"top": 999, "scale": 1.0}) == 1 and abs(h.user[0][1] - 100) < 1e-3 and abs(tb.x_to_lux(h.user[0][0]) - 42) < 1e-6)
UNIT2 = ('{"version": 1, "points": [{"lux": 758.0, "frac": 0.30417, "t": 1795320896},'
         ' {"lux": 10.0, "frac": 0.06667, "t": 1795321494}]}')
u2 = tb.Curve([(tb.x_to_lux(x), v) for x, v in c.base], 16, 255, spline=True)
u2.scale = 4.0
check("unit 2's file (learned at scale 4, top 240): the levels 73 and 16 stay, the lux stays",
      u2.load_json(UNIT2, {"top": 240, "scale": 4.0}) == 2 and abs(u2.level_for_lux(758) - 73.0) < 0.01
      and abs(u2.level_for_lux(10) - 16.0) < 0.01 and u2.converted, [u2.level_for_lux(l) for l in (10, 758)])
check("a bad basis is ignored", tb.Curve(NARROW_BASE, 1, 15).load_json('{"version": 1, "basis": "x", "points": [{"lux": 5, "frac": 0.5}]}') == 1)
tmpb = tempfile.mkdtemp()
lp = os.path.join(tmpb, "learn.json")
open(lp, "w").write(OLD_UC)
k = tb.Curve([(tb.x_to_lux(x), v) for x, v in c.base], 16, 255, spline=True)
k.scale = 4.0
Lk = tb.Learner(k, lp, tmpb, grace_s=0)
check("Learner.load(legacy) converts and saves once", Lk.load({"top": 240, "scale": 1.0}) == 1 and json.loads(open(lp).read()).get("basis") == {"top": 255.0, "scale": 4.0})
before = open(lp).read()
k2 = tb.Curve([(tb.x_to_lux(x), v) for x, v in c.base], 16, 255, spline=True)
k2.scale = 4.0
tb.Learner(k2, lp, tmpb, grace_s=0).load({"top": 240, "scale": 1.0})
check("... the next load changes nothing", open(lp).read() == before and abs(tb.x_to_lux(k2.user[0][0]) - 42) < 1e-6)

print("== near-flat parts: one level (SAME_LEVEL)")
c = tb.Curve(tb.parse_curve("0:10 4:48 12:48 14:77 21:106 28:133 37:164 123:194 181:225 350:255"), 16, 255, spline=True)
c.add_user_point(tb.lux_to_x(3.9), 30, 1)
c.add_user_point(tb.lux_to_x(12.05), 60, 2)
check("two points whose start levels are within 1 percent (3.9 and 12.05 lux, both about 48): the newest only",
      len(c.user) == 1 and abs(c.level_for_lux(12.05) - 60) < 1e-6, [(tb.x_to_lux(u[0]), u[1]) for u in c.user])

print("== reset")
d.reset()
g = wide()
check("reset: the start curve again", all(abs(d.level_for_lux(l) - g.level_for_lux(l)) < 1e-9 for l in (0, 10, 100, 500)) and not d.user)

print("== 15 steps (a narrow backlight)")
c = tb.Curve(NARROW_BASE, 1, 15)
levels = [round(c.level_for_lux(l)) for l in (0, 5, 20, 80, 300, 1000, 3000)]
check("the start curve is ALS_CURVE", levels == [2, 4, 6, 8, 11, 13, 15], levels)
c.add_user_point(tb.lux_to_x(150), 7, 1)
check("the point holds in whole steps", round(c.level_for_lux(150)) == 7)
sweep = [round(c.level_for_lux((3001.0) ** (i / 199.0) - 1)) for i in range(200)]
check("levels are whole steps from 1 to 15", all(1 <= v <= 15 for v in sweep))
check("the sweep up never goes down", all(b >= a for a, b in zip(sweep, sweep[1:])))
down = [round(c.level_for_lux((3001.0) ** ((199 - i) / 199.0) - 1)) for i in range(200)]
check("the sweep down is the sweep up reversed (no hysteresis loop in the curve)", down == sweep[::-1])
text = tb.curve_text(c)
check("curve_text is whole numbers", all(p.split(":")[0].isdigit() and p.split(":")[1].isdigit() for p in text.split()), text)
check("curve_text is ascending in lux", [int(p.split(":")[0]) for p in text.split()] == sorted(int(p.split(":")[0]) for p in text.split()))


STOCK = "0:10 4:48 12:48 14:77 21:106 28:133 37:164 123:194 181:225 350:255"

print("== the start curve from ALS_CURVE text and the Android 9 spline")
check("parse_curve: pairs ascending, bad pairs skipped",
      tb.parse_curve("4:48 x:1 0:10 -1:5 12:48 7 8:nan") == [(0.0, 10.0), (4.0, 48.0), (12.0, 48.0)], tb.parse_curve("4:48 x:1 0:10 -1:5 12:48 7"))
check("parse_curve: nothing for an empty text", tb.parse_curve("") == [] and tb.parse_curve(None) == [])
sp = tb.AndroidSpline(*zip(*tb.parse_curve(STOCK)))
knots = tb.parse_curve(STOCK)
check("the spline goes through every stock point", all(abs(sp(l) - v) < 1e-9 for l, v in knots))
# By hand: on 0..4 lux the tangents are 9.5 (the secant) and 0 (the flat 4..12 that follows);
# at t = 0.5, h = 4: (10*2 + 4*9.5*0.5)/4 + (48*2)/4 = 33.75
check("the spline between 0 and 4 lux is the Hermite cubic of Android (2 lux = 33.75)", abs(sp(2) - 33.75) < 1e-9, sp(2))
check("the spline is flat on a flat part (4..12 lux = 48)", all(abs(sp(l) - 48) < 1e-9 for l in (4, 5, 8, 11.9, 12)))
check("the spline is flat after the last point", sp(350) == 255 and sp(5000) == 255)
vals = [sp(i * 0.05) for i in range(0, 8000)]
check("the stock spline never goes down", all(b >= a - 1e-9 for a, b in zip(vals, vals[1:])))
check("the stock spline stays inside its levels", min(vals) >= 10 - 1e-9 and max(vals) <= 255 + 1e-9)
lin = tb.AndroidSpline([0, 10, 20], [5, 9, 3])
check("levels that go down: linear in lux, as Android", abs(lin(5) - 7) < 1e-9 and abs(lin(15) - 6) < 1e-9)
c = tb.Curve(knots, 16, 255, spline=True)
check("Curve with spline: the stock points (above the floor)", all(abs(c.level_for_lux(l) - max(16, v)) < 1e-9 for l, v in knots))
check("Curve with spline: 0 lux is the floor 16 (the stock 10 is below it)", c.level_for_lux(0) == 16)
check("Curve with spline: monotone", monotone(c))
c2 = tb.Curve(knots, 16, 255)
check("Curve without spline: a line in x between the same points", abs(c2.level_for_lux(2) - (10 + 38 * tb.lux_to_x(2) / tb.lux_to_x(4))) < 1e-9)

print("== the unit-2 case: one bright-room point does not flatten the dim end")
UNIT2_ONE = '{"version": 1, "points": [{"lux": 758.0, "frac": 0.30417, "t": 1795320896}]}'
UNIT2_TWO = ('{"version": 1, "points": [{"lux": 758.0, "frac": 0.30417, "t": 1795320896},'
             ' {"lux": 10.0, "frac": 0.06667, "t": 1795321494}]}')
c = tb.Curve(knots, 16, 255, spline=True)
check("the version-1 file of unit 2 loads (1 point)", c.load_json(UNIT2_ONE) == 1)
at = {l: c.level_for_lux(l) for l in (0, 2, 8, 30, 120, 350, 758)}
print("    stock + the point:", " ".join("%g:%d" % (l, round(v)) for l, v in sorted(at.items())))
check("the point holds: 758 lux = 0.30417 x 255", abs(at[758] - 0.30417 * 255) < 1e-6)
check("8 lux stays well below the point (not flattened to ~30 percent)", at[8] < 0.6 * at[758], at[8])
check("8 lux is dimmer than the stock 48", at[8] < 48, at[8])
check("the shape stays: 2 < 8 < 30 < 120 < 350 lux", at[2] < at[8] < at[30] < at[120] < at[350], at)
check("monotone", monotone(c))
old = tb.Curve(tb.log_ramp(40, 240, 500), 16, 240)
old.load_json(UNIT2_ONE)
check("the old UC-P10 start curve with the point: 8 lux well below 758 lux", old.level_for_lux(8) < 0.75 * old.level_for_lux(758), old.level_for_lux(8))
c = tb.Curve(knots, 16, 255, spline=True)
check("unit 2 now (2 points): both load", c.load_json(UNIT2_TWO) == 2)
check("2 points: both hold", abs(c.level_for_lux(758) - 0.30417 * 255) < 1e-6 and abs(c.level_for_lux(10) - 0.06667 * 255) < 1e-6)
check("2 points: the room level is between them", 0.06667 * 255 < c.level_for_lux(120) < 0.30417 * 255)
check("2 points: monotone", monotone(c))

print("== learning on the stock curve: shift, not flatten")
def stock():
    return tb.Curve(knots, 16, 255, spline=True)
c = stock()
c.add_user_point(tb.lux_to_x(8), 24, 1)
check("a dark-room point (8 lux, 48 -> 24) holds", abs(c.level_for_lux(8) - 24) < 1e-9)
check("it does not change the bright end (120 lux and up within 3 percent)",
      all(abs(c.level_for_lux(l) - stock().level_for_lux(l)) <= 0.03 * stock().level_for_lux(l) for l in (120, 350, 2000)))
check("it does not lift the dark end above the point", c.level_for_lux(0) <= 24 and c.level_for_lux(2) <= 24)
c = stock()
c.add_user_point(tb.lux_to_x(2), 60, 1)
check("a brighter dark-room point (2 lux -> 60) does not lift the bright room (30 lux within 3 percent)",
      abs(c.level_for_lux(30) - stock().level_for_lux(30)) <= 0.03 * stock().level_for_lux(30), c.level_for_lux(30))
check("... and the curve is still monotone", monotone(c))
# The fade below a darker point keeps at least MIN_SLOPE of the slope of the start curve, in log level.
c = stock()
c.add_user_point(tb.lux_to_x(758), 0.30417 * 255, 1)
s0 = stock()
worst = 9.0
for i in range(40):
    la, lb = 4 + i * 8.0, 4 + (i + 1) * 8.0
    a, b = c.level_for_lux(la), c.level_for_lux(lb)
    ba, bb = s0.level_for_lux(la), s0.level_for_lux(lb)
    if bb > ba * 1.01 and a > 16 and b > 16:
        worst = min(worst, math.log(b / a) / math.log(bb / ba))
check("below a darker point the curve keeps at least MIN_SLOPE of the start slope (worst %.3f)" % worst,
      worst >= tb.MIN_SLOPE - 1e-6)
c = stock()
c.add_user_point(tb.lux_to_x(30), 90, 1)
c.add_user_point(tb.lux_to_x(1000), 160, 2)
c.add_user_point(tb.lux_to_x(3), 20, 3)
check("three points: all hold", all(abs(c.level_for_lux(l) - v) < 1e-6 for l, v in ((30, 90), (1000, 160), (3, 20))) and len(c.user) == 3)
check("three points: monotone", monotone(c))
c.add_user_point(tb.lux_to_x(150), 60, 4)
check("a new point removes the older points that disagree (30 lux at 90 above 150 lux at 60)",
      [round(tb.x_to_lux(u[0])) for u in c.user] == [1000, 3, 150] and abs(c.level_for_lux(150) - 60) < 1e-6, c.user)
check("... and keeps the others", abs(c.level_for_lux(1000) - 160) < 1e-6 and abs(c.level_for_lux(3) - 20) < 1e-6)
c = stock()
c.add_user_point(tb.lux_to_x(400), 120, 1)
c.add_user_point(tb.lux_to_x(3000), 200, 2)
check("two points on the flat top of the start curve: the newest wins", len(c.user) == 1 and abs(c.level_for_lux(400) - 200) < 1e-6)
import random
rnd = random.Random(7)
ok_all = True
for trial in range(200):
    c = stock() if trial % 2 else wide()
    for k in range(rnd.randint(1, 15)):
        c.add_user_point(tb.lux_to_x(10 ** rnd.uniform(-1, 4)), rnd.uniform(1, 4200), k)
    if not monotone(c) or len(c.user) > tb.MAX_POINTS:
        ok_all = False
        break
    newest = c.user[-1]
    if abs(c.level_at(newest[0]) - newest[1]) > 1e-6:
        ok_all = False
        break
check("200 random sets of points: always monotone, the newest point always holds", ok_all)
c = stock()
c.add_user_point(tb.lux_to_x(150), 120, 1)
pts = c.control_points()
check("control_points: ascending lux, the user point is one of them",
      all(b[0] > a[0] for a, b in zip(pts, pts[1:])) and any(abs(l - 150) < 1e-6 and abs(v - 120) < 1e-6 for l, v in pts))
check("control_points: linear interpolation in x is within 2 levels of the curve",
      all(abs(tb.Curve._eval([(tb.lux_to_x(l), v) for l, v in pts], tb.lux_to_x(q)) - c.level_for_lux(q)) <= 2.0
          for q in [0.3 * 1.1 ** i for i in range(120)]))


print("== light response (LightResponse)")
import random


def run_response(profile, period=0.5, seed=1, noise=0.0, **kw):
    """profile(t) gives lux. Returns (held x by time list, the object)."""
    rnd = random.Random(seed)
    r = tb.LightResponse(**kw)
    out = []
    t = 0.0
    while t <= 60.0:
        lux = profile(t) * (1.0 + noise * rnd.uniform(-1, 1))
        r.feed(t, tb.lux_to_x(lux))
        out.append((t, r.held))
        t += period
    return out, r


def react_time(out, t0, target, tol=0.05):
    """Seconds after t0 until the held x is within tol of the target x."""
    for t, h in out:
        if t >= t0 and abs(h - target) <= tol:
            return t - t0
    return None


for name, lo, hi, limit in (("brighter", 20, 400, 2.0), ("darker", 400, 20, 6.0), ("small brighter", 100, 200, 2.0), ("small darker", 200, 100, 6.0)):
    out, _r = run_response(lambda t, lo=lo, hi=hi: lo if t < 20 else hi)
    rt = react_time(out, 20.0, tb.lux_to_x(hi))
    check("a step %s: the held light follows in %s s (limit %.1f)" % (name, rt, limit), rt is not None and rt <= limit)
out_up, _r = run_response(lambda t: 20 if t < 20 else 400)
out_dn, _r = run_response(lambda t: 400 if t < 20 else 20)
check("brightening is faster than darkening", react_time(out_up, 20.0, tb.lux_to_x(400)) < react_time(out_dn, 20.0, tb.lux_to_x(20)))
out, _r = run_response(lambda t: 20 if t < 20 else 400)
early = [h for t, h in out if 20.0 <= t < 21.0]
check("no move before the first samples are in", all(abs(h - tb.lux_to_x(20)) < 1e-9 for h in early) or react_time(out, 20.0, tb.lux_to_x(400)) >= 1.0)
out, _r = run_response(lambda t: 400 if not 20 <= t < 22 else 20)
check("a 2 s shadow does not move the light", max(abs(h - tb.lux_to_x(400)) for _t, h in out) < 1e-9)
out, _r = run_response(lambda t: 20 if not 20 <= t < 21 else 3000)
check("a 1 s flash does not move the light", max(abs(h - tb.lux_to_x(20)) for _t, h in out) < 1e-9)
for lux in (0.5, 5, 50, 500, 5000):
    moves = 0
    prev = None
    for seed in (1, 2, 3):
        out, _r = run_response(lambda t, lux=lux: lux, seed=seed, noise=0.08)
        for _t, h in out:
            if prev is not None and h != prev:
                moves += 1
            prev = h
    check("8 percent noise at %s lux: the held light moves at most 4 times in 3 minutes (%d)" % (lux, moves), moves <= 4)
out, _r = run_response(lambda t: 100 if t < 20 else 100 * 2.0 ** ((t - 20) / 10.0), noise=0.03)
flips = sum(1 for (_a, h0), (_b, h1), (_c, h2) in zip(out, out[1:], out[2:]) if (h1 - h0) * (h2 - h1) < 0)
check("a slow rise with noise never turns back (%d reversals)" % flips, flips == 0)
r = tb.LightResponse(2.0, 5.0)
for i in range(10):
    r.feed(i * 0.5, tb.lux_to_x(100))
check("pending() is false at rest", not r.pending())
r.feed(5.0, tb.lux_to_x(400))
check("pending() is true while a change waits for the debounce", r.pending())
r2 = tb.LightResponse(0.0, 0.0)
r2.feed(0.0, 1.0)
r2.feed(0.5, 2.0)
check("a debounce of 0 follows at once", abs(r2.held - 2.0) < 1e-9)

print("== Learner")
tmp = tempfile.mkdtemp()
run = os.path.join(tmp, "run")
os.makedirs(run)
path = os.path.join(tmp, "data", "tsx", "brightness-learn.json")


def put(name, text):
    with open(os.path.join(run, name), "w") as fobj:
        fobj.write(text)


def state(level, base, offset, override=0):
    put("brightness.state", "level %d\nbase %d\noffset %d\noverride %d\nmax 4095\nmin 123\n" % (level, base, offset, override))


c = wide()
L = tb.Learner(c, path, run, hold_s=8.0, grace_s=0, backlight_dir=os.path.join(tmp, "no-backlight"))
time.sleep(0.05)
x = tb.lux_to_x(80)
put("brightness-offset", "-500\n")
state(1200, 1700, -500)
check("no change before the hold", not L.poll(100.0, x, True) and not L.poll(104.0, x, True))
check("no change just before the hold ends", not L.poll(107.9, x, True))
check("a held offset becomes a point", L.poll(108.1, x, True) and len(c.user) == 1)
check("the point has the level of the glass", round(c.level_for_lux(80)) == 1200)
check("the points are saved", os.path.exists(path) and json.loads(open(path).read())["points"][0]["frac"] > 0)
check("the offset stays until release", os.path.exists(os.path.join(run, "brightness-offset")))
L.release()
check("release removes the offset", not os.path.exists(os.path.join(run, "brightness-offset")))
check("no point without an offset", not L.poll(200.0, x, True) and not L.poll(300.0, x, True) and len(c.user) == 1)
put("brightness-offset", "-300\n")
check("a changed offset restarts the hold", not L.poll(400.0, x, True))
put("brightness-offset", "-250\n")
check("a changed offset restarts the hold again", not L.poll(405.0, x, True) and not L.poll(412.0, x, True))
check("a blank screen does not learn", not L.poll(500.0, x, False) and not L.poll(520.0, x, False) and len(c.user) == 1)
put("brightness-offset", "-250\n")
state(1500, 1700, 0)
L.pending = None
L.poll(600.0, tb.lux_to_x(300), True)
check("tsx-idled has not used the offset yet: no point", not L.poll(610.0, tb.lux_to_x(300), True) and len(c.user) == 1)
state(1450, 1700, -250)
check("the state agrees: the hold starts, then a point", not L.poll(611.0, tb.lux_to_x(300), True) and not L.poll(618.0, tb.lux_to_x(300), True) and L.poll(619.5, tb.lux_to_x(300), True) and len(c.user) == 2)
L.release()
put("brightness-offset", "-100\n")
put("brightness", "900\n")
state(900, 1700, -100, 900)
L.poll(700.0, x, True)
check("a fixed level (override) does not learn", not L.poll(720.0, x, True) and len(c.user) == 2)
os.unlink(os.path.join(run, "brightness"))
c_new = wide()
L2 = tb.Learner(c_new, path, run, grace_s=0)
check("a new Learner loads the points", L2.load() == 2 and round(c_new.level_for_lux(80)) == 1200)
put("brightness-learn.reset", "")
check("reset flag: the points go", L2.reset_requested() and not c_new.user and not os.path.exists(path)
      and not os.path.exists(os.path.join(run, "brightness-learn.reset")))
check("no flag: no reset", not L2.reset_requested())

print("== no learning without a real manual change")
bl = os.path.join(tmp, "bl", "dev"); os.makedirs(bl)


def glass(v):
    with open(os.path.join(bl, "brightness"), "w") as fobj:
        fobj.write("%d\n" % v)


def fresh(grace=20.0, hold=8.0):
    for n in ("brightness-offset", "brightness"):
        try:
            os.unlink(os.path.join(run, n))
        except OSError:
            pass
    return tb.Learner(wide(), path, run, hold_s=hold, grace_s=grace, backlight_dir=os.path.join(tmp, "bl"))


# the restart sequence: an offset file is already there (written before the
# daemon started, state and backlight in flux), the daemon starts, then the
# other services restart one after the other
put("brightness-offset", "-594\n")
old = time.time() - 3600
os.utime(os.path.join(run, "brightness-offset"), (old, old))
L = fresh()
x = tb.lux_to_x(15.8)
res = []
for t, lvl, g in ((0, 1196, 1196), (1, 1196, 1196), (3, 602, 1196), (5, 602, 700), (9, 602, 602), (20, 602, 602), (40, 602, 602), (80, 602, 602)):
    state(lvl, 1196, -594 if lvl == 602 else 0)
    glass(g)
    res.append(L.poll(1000.0 + t, x, True))
check("a stale offset (there before the start) never learns", not any(res) and not L.curve.user and not os.path.exists(path))
# the offset was written after the start, but within the grace time
L = fresh()
put("brightness-offset", "-594\n")
state(602, 1196, -594); glass(602)
check("an offset inside the grace time never learns", not L.poll(1000.0, x, True) and not L.poll(1010.0, x, True) and not L.poll(1030.0, x, True) and not L.curve.user)
# a ramp: the backlight is not yet at the level of the state
L = fresh(grace=0, hold=8.0)
time.sleep(0.05)
put("brightness-offset", "-594\n")
state(602, 1196, -594); glass(900)
check("a backlight that has not reached the level (a ramp) does not learn", not any(L.poll(2000.0 + t, x, True) for t in (0, 5, 9, 12, 20)) and not L.curve.user)
glass(602)
check("when the backlight is there, the hold starts and then it learns", not L.poll(2030.0, x, True) and not L.poll(2037.0, x, True) and L.poll(2038.5, x, True) and len(L.curve.user) == 1)
# a level that changes during the hold restarts the hold
L = fresh(grace=0, hold=8.0)
time.sleep(0.05)
put("brightness-offset", "-594\n")
glass(602); state(602, 1196, -594)
L.poll(3000.0, x, True)
state(650, 1196, -594); glass(650)
check("a level change during the hold restarts it", not L.poll(3009.0, x, True) and not L.poll(3016.0, x, True) and L.poll(3017.5, x, True))
# no offset file at all: base and level may differ (a restart of tsx-idled)
L = fresh(grace=0)
state(602, 1196, 0); glass(602)
check("level differs from base but there is no offset file: nothing", not any(L.poll(4000.0 + t, x, True) for t in range(0, 100, 5)))
# the state says offset 0 while the file says -594 (tsx-idled does not use it yet)
L = fresh(grace=0)
time.sleep(0.05)
put("brightness-offset", "-594\n")
state(1196, 1196, 0); glass(1196)
check("tsx-idled has not used the file: nothing", not any(L.poll(5000.0 + t, x, True) for t in range(0, 100, 5)))

print("== a change of the light never makes or removes a point")
L = fresh(grace=0, hold=8.0)
time.sleep(0.05)
put("brightness-offset", "-594\n")
state(602, 1196, -594); glass(602)
x0 = tb.lux_to_x(40)
L.poll(6000.0, x0, True)
before = len(L.curve.user)
res = [L.poll(6000.0 + t, x0 if t < 4 else tb.lux_to_x(400), True) for t in (1, 2, 3, 4, 5, 6, 7, 8, 8.5, 9)]
check("the light jumps 1 decade in the middle of the hold: no point", not any(res) and len(L.curve.user) == before)
check("the hold restarted at the change: not yet learned at 6 s, learned when the light stayed steady for the hold",
      not L.poll(6010.0, tb.lux_to_x(400), True) and L.poll(6013.0, tb.lux_to_x(400), True) and len(L.curve.user) == 1)
L = fresh(grace=0, hold=8.0)
time.sleep(0.05)
put("brightness-offset", "-594\n")
state(602, 1196, -594); glass(602)
res = []
for i in range(0, 20):
    t = 7000.0 + i
    live = tb.lux_to_x(3000) if i == 6 else tb.lux_to_x(40)
    res.append(L.poll(t, x0, True, live))
check("a flash in the live light inside the hold: no point", not any(res[:14]) and len(L.curve.user) <= 1 and not res[8])
L = fresh(grace=0, hold=8.0)
L.curve.add_user_point(tb.lux_to_x(40), 800, 1)
L.curve.add_user_point(tb.lux_to_x(300), 1500, 2)
pts = [list(u) for u in L.curve.user]
put("brightness-offset", "0\n")
for i in range(0, 40):
    L.poll(8000.0 + i, tb.lux_to_x(40 + 20 * (i % 7)), True)
check("light changes with no manual change never remove a point", [list(u) for u in L.curve.user] == pts)

print("== results: %d failure(s)" % fails)
sys.exit(1 if fails else 0)
