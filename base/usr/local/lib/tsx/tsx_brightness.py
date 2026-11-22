# SPDX-License-Identifier: GPL-2.0-or-later
"""tsx_brightness: the learning brightness curve of the panels.

The curve maps the ambient light to a backlight level. x is log10(1 + lux).
The start curve comes from the board: a list of (lux, level) points. Between
two points the level is linear in x, or, for a board that asks for it, it
follows the monotone cubic spline in lux of the Android 9 automatic
brightness (AndroidSpline). Before the first and after the last point the
level is flat. A manual change of the brightness that the user holds for a
while becomes a user point, so the panel remembers it.

The ideas follow the Android mapping strategy (frameworks/base,
BrightnessMappingStrategy: SimpleMappingStrategy, addUserDataPoint,
getAdjustedCurve with its gamma, android.util.Spline), which is Apache-2.0.
This file reimplements the ideas from their description and copies no code.
The rule that a new point replaces the old points near it follows wluma
(ISC). See docs/adaptive-brightness.md.

Rules of the learned curve:
- A user point says: at this light, the user wants this level. It has a
  ratio r = ln(user level / start level). The learned curve is
  start level x e^r, so the curve keeps the shape of the start curve and
  moves up or down around the point (in log level, as the gamma of Android).
- r is a function of the start level, not of the light. Between two user
  points r changes linearly in ln(start level). Beyond the outer points it
  fades to 0. So the curve never goes down when the light goes up: the start
  curve never goes down, and the user points never disagree (next rule).
- A new user point removes every older point within MERGE_DIST of it (a
  share of the x range of the start curve), and every older point that
  disagrees with it: an older point at a lower start level with a higher
  level, at a higher start level with a lower level, or at the same start
  level (within SAME_LEVEL, 1 percent: a flat part of the start curve has
  one level).
- The fade ends SPREAD * MERGE_DIST of the x range away from the point. On
  the side where the fade would make the curve flatter (below a point that
  is darker than the start curve, above a point that is brighter), the fade
  is longer when needed, so the curve keeps at least MIN_SLOPE of the slope
  of the start curve (in log level). A dark-room point therefore does not
  lift the bright end, and a bright-room point lowers the dark end by less
  than the bright end: the dim end stays dimmer than the bright end.
- The level stays between the level limits.
- At most MAX_POINTS user points stay. The oldest one goes first.
- The user points are in a file (a share of the maximum level and the lux),
  so they survive a reboot. The curve is rebuilt from the start curve and
  the points in their time order, with the rules above. The file also has
  its "basis" (the top level and the lux scale when it was saved), so a
  daemon can convert the points when the scale changes (Curve.load_json).

The Learner class watches the files of tsx-idled in /run/tsx. It turns a
slider offset that stays unchanged for HOLD_S seconds into a user point. Only
a real manual change counts. The offset file must be written after the daemon
started plus GRACE_S (so an offset that was there before a restart never
counts), the level in brightness.state and the backlight must stay the same
during the hold (so a ramp or a restart of tsx-idled never counts), and the
screen must be lit.
"""

import json
import math
import os
import sys
import time
from collections import deque

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import tsx_conf  # noqa: E402  (the layers of kiosk.conf: defaults, board, user)

MERGE_DIST = 0.12     # share of the x range: a new point replaces points this close
SPREAD = 3.0          # the change of a point fades out within SPREAD * MERGE_DIST of the x range
MIN_SLOPE = 0.5       # where the fade flattens the curve, it keeps this share of its slope (log level)
MIN_FADE = 0.1        # the shortest fade, in ln(level): no step in the level at the end of a flat part
SAME_LEVEL = 0.01     # start levels closer than this in ln(level) (1 percent) count as the same level
MAX_POINTS = 12       # user points kept
HOLD_S = 8.0          # seconds that a slider offset must stay unchanged
GRACE_S = 20.0        # no learning in the first seconds after the daemon starts
STEADY_BAND = 0.15    # the learner needs the light inside this x range during the hold
BRIGHTEN_S = 1.5      # the light must stay brighter this long before the level follows
DARKEN_S = 5.0        # the light must stay darker this long before the level follows
BRIGHTEN_BAND = 0.06  # x change (6 percent of a decade) that counts as brighter
DARKEN_BAND = 0.10    # x change that counts as darker. It is wider, so the level does not hunt
SAVE_VERSION = 1


def lux_to_x(lux):
    return math.log10(1.0 + max(0.0, lux))


def x_to_lux(x):
    return 10.0 ** x - 1.0


def log_ramp(lo, hi, full_lux, steps=4):
    """The base curve of a sensor daemon: lo at 0 lux, hi at full_lux, linear in
    x. Returns (lux, level) pairs with `steps` + 1 points."""
    top = lux_to_x(full_lux)
    return [(x_to_lux(top * i / steps), lo + (hi - lo) * i / steps) for i in range(steps + 1)]


class LightResponse:
    """The reaction of the panel to a change of the light, in x (log lux).

    It follows the idea of the Android automatic brightness controller:
    separate times and bands for brighter and darker light (the config values
    config_autoBrightnessBrighteningLightDebounce and
    ...DarkeningLightDebounce, and the ambient light horizon, in
    frameworks/base, Apache-2.0). This file reimplements the idea and copies
    no code.

    The held value `held` is what the rest of the daemon uses as the light.
    It moves up only when every sample of the last `brighten_s` seconds is
    more than `up_band` above it. It then takes the lowest of those samples.
    It moves down only when every sample of the last `darken_s` seconds is
    more than `down_band` below it. It then takes the highest of those
    samples. A short flash or a short shadow never gets through, and noise
    smaller than the band never moves the value."""

    def __init__(self, brighten_s=BRIGHTEN_S, darken_s=DARKEN_S,
                 up_band=BRIGHTEN_BAND, down_band=DARKEN_BAND):
        self.brighten_s, self.darken_s = max(0.0, brighten_s), max(0.0, darken_s)
        self.up_band, self.down_band = up_band, down_band
        self.held = None
        self.live = None              # the newest sample
        self.samples = deque()        # (time, x), oldest first

    def feed(self, now, x):
        """Add one sample. Returns the held value."""
        self.live = x
        self.samples.append((now, x))
        keep = max(self.brighten_s, self.darken_s) + 1e-6
        while len(self.samples) > 1 and self.samples[0][0] <= now - keep:
            self.samples.popleft()
        if self.held is None:
            self.held = x
            return self.held
        up = [v for t, v in self.samples if t > now - self.brighten_s - 1e-6] or [x]
        down = [v for t, v in self.samples if t > now - self.darken_s - 1e-6] or [x]
        if min(up) > self.held + self.up_band:
            self.held = min(up)
        elif max(down) < self.held - self.down_band:
            self.held = max(down)
        return self.held

    def pending(self):
        """True while the newest sample is outside the band of the held value:
        a change is under way and has not passed the debounce time yet."""
        if self.held is None or self.live is None:
            return False
        return self.live > self.held + self.up_band or self.live < self.held - self.down_band

    def reset(self, held=None):
        self.held = held
        self.live = None
        self.samples.clear()


class Steady:
    """True while the samples of the last `window_s` seconds stay inside a
    range of `band` in x."""

    def __init__(self, window_s, band=STEADY_BAND):
        self.window_s, self.band = window_s, band
        self.samples = deque()

    def feed(self, now, x):
        self.samples.append((now, x))
        while len(self.samples) > 1 and self.samples[0][0] < now - self.window_s:
            self.samples.popleft()

    def ok(self):
        if not self.samples:
            return True
        vals = [v for _t, v in self.samples]
        return max(vals) - min(vals) <= self.band

    def clear(self):
        self.samples.clear()


def parse_curve(text):
    """The "lux:level lux:level ..." pairs of ALS_CURVE as (lux, level)
    floats, ascending in lux. A pair that does not parse, or a negative
    value, is skipped."""
    out = []
    for pair in (text or "").split():
        try:
            lux, lvl = pair.split(":")
            lux, lvl = float(lux), float(lvl)
        except ValueError:
            continue
        if lux >= 0 and lvl >= 0 and math.isfinite(lux) and math.isfinite(lvl):
            out.append((lux, lvl))
    return sorted(out)


class AndroidSpline:
    """The interpolation of the Android 9 automatic brightness between the
    points of config_autoBrightnessLevels and ...LcdBacklightValues
    (SimpleMappingStrategy builds android.util.Spline.createSpline over the
    lux and the levels). With levels that never go down, that is a monotone
    cubic Hermite spline in lux: the tangents are the mean of the two
    secants (the secant at the ends), 0 at both ends of a flat part, and cut
    so that hypot(a, b) <= 3 (Fritsch-Carlson). Otherwise it is linear in
    lux. Before the first and after the last point the level is flat. This
    reimplements the method and copies no code. Android computes in 32-bit
    floats and rounds the result; the difference is far below one level."""

    def __init__(self, lux, levels):
        if len(lux) != len(levels) or len(lux) < 2:
            raise ValueError("at least two points")
        if any(b <= a for a, b in zip(lux, lux[1:])):
            raise ValueError("the lux values must go up")
        self.lux, self.lvl = [float(v) for v in lux], [float(v) for v in levels]
        n = len(self.lux)
        self.linear = any(b < a for a, b in zip(self.lvl, self.lvl[1:]))
        d = [(self.lvl[i + 1] - self.lvl[i]) / (self.lux[i + 1] - self.lux[i]) for i in range(n - 1)]
        m = [0.0] * n
        m[0], m[-1] = d[0], d[-1]
        for i in range(1, n - 1):
            m[i] = (d[i - 1] + d[i]) * 0.5
        for i in range(n - 1):
            if d[i] == 0.0:
                m[i] = m[i + 1] = 0.0
            else:
                a, b = m[i] / d[i], m[i + 1] / d[i]
                h = math.hypot(a, b)
                if h > 3.0:
                    m[i] *= 3.0 / h
                    m[i + 1] *= 3.0 / h
        self.m = m

    def __call__(self, lux):
        xs, ys = self.lux, self.lvl
        if lux <= xs[0]:
            return ys[0]
        if lux >= xs[-1]:
            return ys[-1]
        i = 0
        while lux >= xs[i + 1]:
            i += 1
        if lux == xs[i]:
            return ys[i]
        h = xs[i + 1] - xs[i]
        t = (lux - xs[i]) / h
        if self.linear:
            return ys[i] + (ys[i + 1] - ys[i]) * t
        return ((ys[i] * (1 + 2 * t) + h * self.m[i] * t) * (1 - t) * (1 - t)
                + (ys[i + 1] * (3 - 2 * t) + h * self.m[i + 1] * (t - 1)) * t * t)


class Curve:
    """The start curve plus user points. All levels are floats. level_at()
    gives the level for an x. The caller rounds it."""

    SAMPLES = 4           # extra points of control_points() in a part that the user points change
    scale = None          # the lux scale of the daemon (ALS_SCALE), for the "basis" of the file; None: unknown

    def __init__(self, base, lmin, lmax, max_points=MAX_POINTS, spline=False):
        """base: (lux, level) pairs. lmin, lmax: level limits. spline: the
        start curve follows AndroidSpline in lux, else it is linear in x."""
        if not base:
            raise ValueError("no base points")
        self.lmin, self.lmax = float(lmin), float(max(lmax, lmin))
        self.base = sorted((lux_to_x(lux), float(lvl)) for lux, lvl in base)
        self.span = max(self.base[-1][0] - self.base[0][0], 0.5)
        self.spline = None
        if spline and len(self.base) >= 2:
            self.spline = AndroidSpline([x_to_lux(x) for x, _l in self.base], [lvl for _x, lvl in self.base])
        self.max_points = max_points
        self.user = []        # [x, level, time], oldest first; they never disagree
        self.ratios = []      # (u, r): u = ln(start level), r = ln(level / start level), ascending u
        self.fade = (1.0, 1.0)
        self.pts = []
        self.rebuild()

    # -- evaluate
    def _clamp(self, lvl):
        return min(self.lmax, max(self.lmin, lvl))

    def base_at(self, x):
        """The start curve at x, inside the level limits."""
        if self.spline:
            return self._clamp(self.spline(x_to_lux(x)))
        return self._clamp(self._eval(self.base, x))

    def ratio_at(self, u):
        """r for the start level e^u."""
        rs = self.ratios
        if not rs:
            return 0.0
        if u <= rs[0][0]:
            return rs[0][1] * max(0.0, 1.0 - (rs[0][0] - u) / self.fade[0])
        if u >= rs[-1][0]:
            return rs[-1][1] * max(0.0, 1.0 - (u - rs[-1][0]) / self.fade[1])
        for i in range(1, len(rs)):
            if u <= rs[i][0]:
                (u0, r0), (u1, r1) = rs[i - 1], rs[i]
                return r0 + (r1 - r0) * (u - u0) / (u1 - u0)
        return rs[-1][1]

    def level_at(self, x):
        b = self.base_at(x)
        if not self.ratios:
            return b
        u = math.log(max(b, 1e-9))
        return self._clamp(math.exp(u + self.ratio_at(u)))

    def level_for_lux(self, lux):
        return self.level_at(lux_to_x(lux))

    def control_points(self):
        """The curve as (lux, level) pairs: the points of the start curve and
        the user points, and more points where the curve is not linear in x
        between them (a part that the user points change, a spline)."""
        return [(x_to_lux(x), lvl) for x, lvl in self.pts]

    @staticmethod
    def _eval(pts, x):
        if x <= pts[0][0]:
            return pts[0][1]
        if x >= pts[-1][0]:
            return pts[-1][1]
        for i in range(1, len(pts)):
            if x <= pts[i][0]:
                x0, y0 = pts[i - 1][0], pts[i - 1][1]
                x1, y1 = pts[i][0], pts[i][1]
                return y0 if x1 <= x0 else y0 + (y1 - y0) * (x - x0) / (x1 - x0)
        return pts[-1][1]

    # -- change
    def _log_base(self, x):
        return math.log(max(self.base_at(x), 1e-9))

    def _accept(self, user, x, level, when):
        """user plus the new point, with the rules of the module header."""
        dist = MERGE_DIST * self.span
        u, v = self._log_base(x), math.log(max(level, 1e-9))
        kept = []
        for row in user:
            uo, vo = self._log_base(row[0]), math.log(max(row[1], 1e-9))
            if abs(row[0] - x) < dist or abs(uo - u) < SAME_LEVEL or (uo < u and vo > v) or (uo > u and vo < v):
                continue
            kept.append(row)
        kept.append([x, level, when])
        return kept[-self.max_points:]

    def rebuild(self):
        """The ratios and the fades from the user points."""
        pts = sorted((self._log_base(x), math.log(max(lvl, 1e-9)), x) for x, lvl, _t in self.user)
        self.ratios = [(u, v - u) for u, v, _x in pts]
        if pts:
            reach = SPREAD * MERGE_DIST * self.span
            u0, v0, x0 = pts[0]
            u1, v1, x1 = pts[-1]
            r0, r1 = v0 - u0, v1 - u1
            d0 = max(u0 - self._log_base(x0 - reach), MIN_FADE)
            if r0 < 0:     # darker: below it the fade flattens the curve
                d0 = max(d0, -r0 / (1.0 - MIN_SLOPE))
            d1 = max(self._log_base(x1 + reach) - u1, MIN_FADE)
            if r1 > 0:     # brighter: above it the fade flattens the curve
                d1 = max(d1, r1 / (1.0 - MIN_SLOPE))
            self.fade = (d0, d1)
        self.pts = self._sample()

    def _sample(self):
        xs = sorted(set([x for x, _l in self.base] + [u[0] for u in self.user]))
        out = [(xs[0], self.level_at(xs[0]))]
        for a, b in zip(xs, xs[1:]):
            ends = (self.level_at(a), self.level_at((a + b) / 2), self.level_at(b))
            linear = abs(ends[1] - (ends[0] + ends[2]) / 2) < 1e-6
            if self.spline or not linear or any(
                    abs(lvl - self.base_at(xx)) > 1e-9 for lvl, xx in zip(ends, (a, (a + b) / 2, b))):
                for k in range(1, self.SAMPLES + 1):
                    xx = a + (b - a) * k / (self.SAMPLES + 1)
                    out.append((xx, self.level_at(xx)))
            out.append((b, self.level_at(b)))
        return out

    def add_user_point(self, x, level, when=None):
        """Learn: at x the user wants `level`."""
        self.user = self._accept(self.user, x, self._clamp(float(level)), time.time() if when is None else when)
        self.rebuild()

    def reset(self):
        self.user = []
        self.rebuild()

    # -- save and load
    def to_json(self):
        span = self.lmax if self.lmax > 0 else 1.0
        basis = {"top": round(span, 3)}
        if self.scale:
            basis["scale"] = round(float(self.scale), 5)
        return json.dumps({"version": SAVE_VERSION, "basis": basis, "points": [
            {"lux": round(x_to_lux(x), 3), "frac": round(lvl / span, 5), "t": int(t)}
            for x, lvl, t in self.user]}, indent=1) + "\n"

    @staticmethod
    def _positive(val):
        try:
            val = float(val)
        except (TypeError, ValueError):
            return None
        return val if 0 < val <= 1e6 and math.isfinite(val) else None

    def load_json(self, text, legacy=None):
        """Read the points of to_json(). A file that does not parse, or an
        unknown version, leaves the curve as it is. The points are added in
        their time order with the rules of add_user_point. Returns the count
        that stays.

        "basis" of the file (optional; readers before it ignore it): "top",
        the top level that "frac" is a share of, and "scale", the lux scale
        of the daemon when it saved. "frac" stays a share of the top level of
        this curve. When the file and this curve (Curve.scale) both name a
        scale and they differ, the lux of each point is converted, so a
        point stays at the same light.

        legacy: {"top": T, "scale": S} of a daemon whose files have no scale
        in their basis (written before the basis existed). Then "frac" is a
        share of T (the top of the file, when it names one), so the level is
        kept, and the lux is converted from S to Curve.scale. Sets
        self.converted when a point changed, so the caller saves the file
        once with the new basis."""
        self.converted = False
        try:
            data = json.loads(text)
            if data.get("version") != SAVE_VERSION:
                return 0
            basis = data.get("basis") if isinstance(data.get("basis"), dict) else {}
            ftop, fscale = self._positive(basis.get("top")), self._positive(basis.get("scale"))
            absolute = legacy is not None and fscale is None
            if absolute:
                ftop = ftop or self._positive(legacy.get("top"))
                fscale = self._positive(legacy.get("scale"))
            factor = 1.0
            cur = self._positive(self.scale)
            if cur and fscale and abs(cur / fscale - 1.0) > 1e-9:
                factor = cur / fscale
            rows = []
            for row in data["points"]:
                lux, frac, when = float(row["lux"]), float(row["frac"]), float(row.get("t", 0))
                if not (0 <= lux <= 1e6 and 0 < frac <= 1.0):
                    continue
                level = frac * (ftop if absolute and ftop else self.lmax)
                rows.append([lux_to_x(min(1e6, lux * factor)), self._clamp(level), when])
            if rows and (factor != 1.0 or (absolute and ftop and abs(ftop - self.lmax) > 1e-9)):
                self.converted = True
        except (ValueError, KeyError, TypeError, AttributeError):
            return 0
        rows.sort(key=lambda r: r[2])
        user = []
        for x, lvl, when in rows:
            user = self._accept(user, x, lvl, when)
        self.user = user
        self.rebuild()
        return len(self.user)


def read_text(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fobj:
            return fobj.read()
    except OSError:
        return None


def read_int(path):
    raw = read_text(path)
    try:
        return int(raw.split()[0]) if raw else None
    except (ValueError, IndexError):
        return None


def state_fields(path):
    out = {}
    for line in (read_text(path) or "").splitlines():
        key, _, val = line.partition(" ")
        try:
            out[key] = int(val.strip())
        except ValueError:
            pass
    return out


def write_atomic(path, text):
    tmp = "%s.tmp.%d" % (path, os.getpid())
    try:
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        with open(tmp, "w", encoding="utf-8") as fobj:
            fobj.write(text)
        os.replace(tmp, path)
        return True
    except OSError as err:
        print("tsx-brightness: cannot write %s: %s" % (path, err), file=sys.stderr, flush=True)
        try:
            os.unlink(tmp)
        except OSError:
            pass
        return False


class Learner:
    """Turns held slider changes into user points of a Curve and keeps them
    in a file. poll() runs from the loop of a daemon that owns the curve."""

    def __init__(self, curve, path, run_dir, hold_s=HOLD_S, grace_s=None, backlight_dir=None,
                 steady_band=STEADY_BAND):
        self.curve, self.path, self.run, self.hold_s = curve, path, run_dir, hold_s
        self.steady = Steady(hold_s, steady_band)
        if grace_s is None:
            grace_s = float(os.environ.get("TSX_LEARN_GRACE_S", GRACE_S))
        self.grace_until = time.time() + grace_s    # wall clock, as the file times are
        self.bl_dir = backlight_dir or os.environ.get("TSX_BACKLIGHT_DIR", "/sys/class/backlight")
        self.pending = None          # (offset, first seen, level)
        self.release_offset = False
        self.info = ""

    def backlight_level(self):
        """The level now on the backlight device, or None when unknown."""
        try:
            names = sorted(os.listdir(self.bl_dir))
        except OSError:
            return None
        for name in names:
            val = read_int(os.path.join(self.bl_dir, name, "brightness"))
            if val is not None:
                return val
        return None

    def load(self, legacy=None):
        """Load the points. legacy: see Curve.load_json. A file that was
        converted is saved again at once, with the basis of this curve, so
        the conversion runs only once."""
        text = read_text(self.path)
        n = self.curve.load_json(text, legacy) if text else 0
        if n:
            print("tsx-brightness: %d learned point(s) from %s" % (n, self.path), file=sys.stderr, flush=True)
        if n and getattr(self.curve, "converted", False):
            self.save()
            print("tsx-brightness: the points are converted to the top level %g and the lux scale %s, saved" % (
                self.curve.lmax, self.curve.scale), file=sys.stderr, flush=True)
        return n

    def save(self):
        return write_atomic(self.path, self.curve.to_json())

    def reset_requested(self):
        flag = os.path.join(self.run, "brightness-learn.reset")
        if not os.path.exists(flag):
            return False
        self.curve.reset()
        try:
            os.unlink(self.path)
        except OSError:
            pass
        try:
            os.unlink(flag)
        except OSError:
            pass
        self.pending = None
        print("tsx-brightness: learned points removed", file=sys.stderr, flush=True)
        return True

    def poll(self, now, x, learning, x_live=None):
        """now: a monotonic time in seconds. x: the held x of the light.
        x_live: the newest x of the light, before the debounce (default: x).
        learning: false while auto brightness is off or the screen is blank.
        The light must stay inside STEADY_BAND during the hold, so a change
        of the light never makes a point. Returns True when the curve
        changed."""
        self.steady.feed(now, x)
        if x_live is not None:
            self.steady.feed(now, x_live)
        offset_path = os.path.join(self.run, "brightness-offset")
        off = read_int(offset_path)
        if not learning or not off or os.path.exists(os.path.join(self.run, "brightness")):
            self.pending = None
            return False
        try:
            written = os.stat(offset_path).st_mtime
        except OSError:
            self.pending = None
            return False
        if written < self.grace_until:
            self.pending = None      # there before the daemon started, or too early
            return False
        st = state_fields(os.path.join(self.run, "brightness.state"))
        level = st.get("level", 0)
        on_glass = self.backlight_level()
        steady = on_glass is None or on_glass == level
        if not steady or st.get("offset") != off:
            # a ramp, a restart of tsx-idled, or tsx-idled has not used the
            # offset yet: the hold starts when all agree
            self.pending = None
            return False
        if self.pending is None or self.pending[0] != off or self.pending[2] != level:
            self.pending = (off, now, level)
            return False
        if not self.steady.ok():
            self.pending = (off, now, level)     # the light moved: the hold starts again
            self.steady.samples.clear()
            return False
        if now - self.pending[1] < self.hold_s:
            return False
        if st.get("override", 0) != 0 or level <= 0:
            return False
        self.info = "offset %d, level %d, base %d" % (off, level, st.get("base", 0))
        self.curve.add_user_point(x, st["level"])
        self.save()
        self.pending = None
        self.release_offset = True
        return True

    def release(self):
        """Remove the offset after the new base level is in place."""
        if not self.release_offset:
            return
        self.release_offset = False
        try:
            os.unlink(os.path.join(self.run, "brightness-offset"))
        except OSError:
            pass


# ---- the daemon for a board with a shell light service --------------------------
# A board can run its own light service in shell (for example a tsx-als of the
# board package). This part learns for it:
#   python3 tsx_brightness.py als-daemon
# It reads the curve ALS_CURVE of als.conf, learns user points, and writes the
# whole curve to /run/tsx/als-curve ("lux:level" pairs, whole numbers). The
# light service uses that file in place of ALS_CURVE while it exists. It
# applies the response model of LightResponse in shell: "lux" of als.state is
# the held value and "raw" is the newest reading. The learner uses "raw" to see
# that the light moved during the hold.
# The board gives the numbers. The top level is BACKLIGHT_MAX of
# panel-board.conf (or kiosk.conf), else "max" of brightness.state, else
# max_brightness of the backlight device. The start curve is ALS_CURVE of
# als.conf. A board with no ALS_CURVE gets the log curve of log_ramp, from
# BACKLIGHT_MIN to the top level at AUTO_BRIGHTNESS_LUX (default 500 lux).

LAST_RESORT_MAX = 31      # the top level when no file and no device gives one
DEFAULT_FULL_LUX = 500    # AUTO_BRIGHTNESS_LUX when no file sets it


def shell_value(path, key):
    """The value of KEY="value" in a shell-style file, or None."""
    for line in (read_text(path) or "").splitlines():
        line = line.strip()
        if line.startswith(key + "="):
            val = line.split("=", 1)[1].split(" #", 1)[0].strip()
            if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
                val = val[1:-1]
            return val
    return None


def curve_text(curve):
    """The curve as the whole-number pairs that the light service reads."""
    out = {}
    for lux, lvl in curve.control_points():
        key = int(round(lux))
        out[key] = max(out.get(key, 0), int(round(lvl)))
    return " ".join("%d:%d" % (k, out[k]) for k in sorted(out))


def device_max(bl_dir):
    """max_brightness of the first backlight device under bl_dir, or None."""
    try:
        names = sorted(os.listdir(bl_dir))
    except OSError:
        return None
    for name in names:
        val = read_int(os.path.join(bl_dir, name, "max_brightness"))
        if val is not None and val > 0:
            return val
    return None


def als_daemon():
    env = os.environ.get
    run = env("TSX_RUN_DIR", "/run/tsx")
    als_conf = env("TSX_ALS_CONF", "/etc/tsx/als.conf")
    kiosk_conf = env("TSX_KIOSK_CONF", "/etc/kiosk.conf")
    board_conf = env("TSX_PANEL_BOARD_CONF", "/etc/tsx/panel-board.conf")
    bl_dir = env("TSX_BACKLIGHT_DIR", "/sys/class/backlight")
    idled = env("TSX_IDLED_STATE", "/run/tsx-idled.state")
    tick = float(env("TSX_LEARN_TICK", "0.5"))
    release_s = float(env("TSX_LEARN_RELEASE_S", "3.0"))

    def kiosk(key):
        """A number from the layers of kiosk.conf (the defaults, the board file,
        the user file: a later one wins), else None."""
        val = tsx_conf.get("kiosk.conf", key, kiosk_conf, board_conf)
        return int(val) if val.isdigit() else None

    state = state_fields(os.path.join(run, "brightness.state"))
    dev = device_max(bl_dir)
    lmax = kiosk("BACKLIGHT_MAX")
    if lmax is not None and dev is not None:
        lmax = min(lmax, dev)           # the device limit wins over the board value
    if not lmax:
        lmax = state.get("max") or dev or LAST_RESORT_MAX
    lmin = kiosk("BACKLIGHT_MIN") or state.get("min")
    if not lmin:
        lmin = max(1, int((lmax * 3 + 50) // 100))     # 3 percent of the top level, as tsx-idled
    lmin = min(lmin, lmax)
    base = parse_curve(shell_value(als_conf, "ALS_CURVE"))
    if not base:
        full = kiosk("AUTO_BRIGHTNESS_LUX") or DEFAULT_FULL_LUX
        base = log_ramp(lmin, lmax, min(max(full, 10), 100000))
        print("tsx-brightness: no ALS_CURVE in %s. Start curve: log ramp %d..%d at %d lux" % (als_conf, lmin, lmax, full),
              file=sys.stderr, flush=True)
    curve = Curve(base, lmin, lmax)
    learner = Learner(curve, env("TSX_LEARN_FILE", "/data/tsx/brightness-learn.json"), run,
                      float(env("TSX_LEARN_HOLD_S", str(HOLD_S))))
    out = os.path.join(run, "als-curve")
    learn_on = tsx_conf.get("kiosk.conf", "BRIGHTNESS_LEARN", kiosk_conf, board_conf) != "off"
    if learn_on:
        learner.load()

    def publish():
        if curve.user:
            write_atomic(out, curve_text(curve) + "\n")
        else:
            try:
                os.unlink(out)
            except OSError:
                pass
    publish()
    release_at = None
    stop = []
    import signal
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: stop.append(1))
    loops = int(env("TSX_LEARN_LOOPS", "0"))
    n = 0
    while not stop and (loops == 0 or n < loops):
        n += 1
        now = time.monotonic()
        st = state_fields(os.path.join(run, "als.state"))
        auto = (read_text(os.path.join(run, "als.state")) or "").find("auto on") >= 0
        if learner.reset_requested():
            publish()
        if learn_on and auto and "lux" in st:
            screen_on = (read_text(idled) or "").split()[:1] == ["on"]
            live = lux_to_x(st["raw"]) if "raw" in st else None
            if learner.poll(now, lux_to_x(st["lux"]), screen_on, live):
                publish()
                release_at = now + release_s
        if release_at is not None and now >= release_at:
            learner.release()
            release_at = None
        time.sleep(tick)
    return 0


if __name__ == "__main__":
    if sys.argv[1:] == ["als-daemon"]:
        sys.exit(als_daemon())
    print("usage: tsx_brightness.py als-daemon", file=sys.stderr)
    sys.exit(2)
