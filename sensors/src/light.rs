// SPDX-License-Identifier: GPL-2.0-or-later
//! The pure light logic: the response to a change of the light, the curve
//! from light to backlight level, and the hysteresis of the level. It follows
//! tsx_brightness.py of tsx-base. See docs/adaptive-brightness.md.

use std::collections::VecDeque;

pub const MERGE_DIST: f64 = 0.12;
pub const SPREAD: f64 = 3.0;
/// Where the fade makes the curve flatter, this share of its slope stays.
pub const MIN_SLOPE: f64 = 0.5;
/// The shortest fade, in ln(level).
pub const MIN_FADE: f64 = 0.1;
/// Start levels closer than this in ln(level) count as the same level.
pub const SAME_LEVEL: f64 = 0.01;
pub const MAX_POINTS: usize = 12;
pub const STEADY_BAND: f64 = 0.15;
pub const BRIGHTEN_S: f64 = 1.5;
pub const DARKEN_S: f64 = 5.0;
pub const BRIGHTEN_BAND: f64 = 0.06;
pub const DARKEN_BAND: f64 = 0.10;
/// Share of the level range that must differ before the level moves.
pub const HYSTERESIS: f64 = 0.04;
/// Up to this range a scale is coarse, and one step is enough to move.
pub const COARSE_RANGE: i64 = 64;

pub fn lux_to_x(lux: f64) -> f64 {
    (1.0 + lux.max(0.0)).log10()
}

pub fn x_to_lux(x: f64) -> f64 {
    10f64.powf(x) - 1.0
}

/// The start curve of a board with no ALS_CURVE: `lo` at 0 lux, `hi` at
/// `full_lux`, linear in x.
pub fn log_ramp(lo: f64, hi: f64, full_lux: f64) -> Vec<(f64, f64)> {
    let top = lux_to_x(full_lux);
    (0..=4)
        .map(|i| {
            let share = f64::from(i) / 4.0;
            (x_to_lux(top * share), lo + (hi - lo) * share)
        })
        .collect()
}

#[derive(Clone, Copy, Debug)]
pub struct Times {
    pub brighten_s: f64,
    pub darken_s: f64,
    pub up_band: f64,
    pub down_band: f64,
}

impl Default for Times {
    fn default() -> Self {
        Times {
            brighten_s: BRIGHTEN_S,
            darken_s: DARKEN_S,
            up_band: BRIGHTEN_BAND,
            down_band: DARKEN_BAND,
        }
    }
}

/// The held light. It moves up only when every sample of the last
/// `brighten_s` seconds is above the band, and then takes the lowest of them.
/// It moves down in the same way with `darken_s` and takes the highest.
pub struct LightResponse {
    pub times: Times,
    pub held: Option<f64>,
    pub live: Option<f64>,
    samples: VecDeque<(f64, f64)>,
}

impl LightResponse {
    pub fn new(times: Times) -> Self {
        LightResponse {
            times,
            held: None,
            live: None,
            samples: VecDeque::new(),
        }
    }

    pub fn feed(&mut self, now: f64, x: f64) {
        self.live = Some(x);
        self.samples.push_back((now, x));
        let keep = self.times.brighten_s.max(self.times.darken_s) + 1e-6;
        while self.samples.len() > 1 && self.samples[0].0 <= now - keep {
            self.samples.pop_front();
        }
        let Some(held) = self.held else {
            self.held = Some(x);
            return;
        };
        let since = |span: f64| {
            self.samples
                .iter()
                .filter(move |(t, _)| *t > now - span - 1e-6)
                .map(|(_, v)| *v)
        };
        let low = since(self.times.brighten_s).reduce(f64::min).unwrap_or(x);
        let high = since(self.times.darken_s).reduce(f64::max).unwrap_or(x);
        if low > held + self.times.up_band {
            self.held = Some(low);
        } else if high < held - self.times.down_band {
            self.held = Some(high);
        }
    }

    /// Keep a held value over a change of the settings.
    pub fn reset(&mut self, held: Option<f64>) {
        self.held = held;
        self.live = None;
        self.samples.clear();
    }
}

/// True while the samples of the last `window_s` seconds stay inside `band`.
pub struct Steady {
    window_s: f64,
    pub samples: VecDeque<(f64, f64)>,
}

impl Steady {
    pub fn new(window_s: f64) -> Self {
        Steady {
            window_s,
            samples: VecDeque::new(),
        }
    }

    pub fn feed(&mut self, now: f64, x: f64) {
        self.samples.push_back((now, x));
        while self.samples.len() > 1 && self.samples[0].0 < now - self.window_s {
            self.samples.pop_front();
        }
    }

    pub fn ok(&self) -> bool {
        let values = || self.samples.iter().map(|(_, v)| *v);
        match (values().reduce(f64::max), values().reduce(f64::min)) {
            (Some(high), Some(low)) => high - low <= STEADY_BAND,
            _ => true,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct UserPoint {
    pub x: f64,
    pub level: f64,
    pub when: f64,
}

/// Linear in x between (x, value) points, flat outside.
fn eval(points: &[(f64, f64)], x: f64) -> f64 {
    let (first, last) = (points[0], points[points.len() - 1]);
    if x <= first.0 {
        return first.1;
    }
    if x >= last.0 {
        return last.1;
    }
    for pair in points.windows(2) {
        let (a, b) = (pair[0], pair[1]);
        if x <= b.0 {
            if b.0 <= a.0 {
                return a.1;
            }
            return a.1 + (b.1 - a.1) * (x - a.0) / (b.0 - a.0);
        }
    }
    last.1
}

fn ln_level(level: f64) -> f64 {
    level.max(1e-9).ln()
}

/// The start curve of the board plus the points that the user taught. The
/// rules are the ones of Curve in tsx_brightness.py: a user point has the
/// ratio ln(user level / start level). The ratio is linear in ln(start level)
/// between two points, and it fades to 0 beyond the outer points.
pub struct Curve {
    pub lmin: f64,
    pub lmax: f64,
    base: Vec<(f64, f64)>,
    span: f64,
    /// Oldest first.
    pub user: Vec<UserPoint>,
    /// (ln(start level), ratio), ascending.
    ratios: Vec<(f64, f64)>,
    fade: (f64, f64),
}

impl Curve {
    /// `base` holds (lux, level) pairs. It must not be empty.
    pub fn new(base: &[(f64, f64)], lmin: f64, lmax: f64) -> Self {
        let mut base: Vec<(f64, f64)> = base
            .iter()
            .map(|(lux, level)| (lux_to_x(*lux), *level))
            .collect();
        base.sort_by(|a, b| a.0.total_cmp(&b.0));
        let span = (base[base.len() - 1].0 - base[0].0).max(0.5);
        Curve {
            lmin,
            lmax: lmax.max(lmin),
            base,
            span,
            user: Vec::new(),
            ratios: Vec::new(),
            fade: (1.0, 1.0),
        }
    }

    fn clamp(&self, level: f64) -> f64 {
        level.max(self.lmin).min(self.lmax)
    }

    fn base_at(&self, x: f64) -> f64 {
        self.clamp(eval(&self.base, x))
    }

    fn ln_base(&self, x: f64) -> f64 {
        ln_level(self.base_at(x))
    }

    /// The ratio at the start level e^u.
    fn ratio_at(&self, u: f64) -> f64 {
        let (Some(first), Some(last)) = (self.ratios.first(), self.ratios.last()) else {
            return 0.0;
        };
        if u <= first.0 {
            first.1 * (1.0 - (first.0 - u) / self.fade.0).max(0.0)
        } else if u >= last.0 {
            last.1 * (1.0 - (u - last.0) / self.fade.1).max(0.0)
        } else {
            eval(&self.ratios, u)
        }
    }

    pub fn level_at(&self, x: f64) -> f64 {
        let level = self.base_at(x);
        if self.ratios.is_empty() {
            return level;
        }
        let u = ln_level(level);
        self.clamp((u + self.ratio_at(u)).exp())
    }

    /// Add a point. The older points near it, and the older points that
    /// disagree with it, go away.
    fn accept(&mut self, x: f64, level: f64, when: f64) {
        let level = self.clamp(level);
        let dist = MERGE_DIST * self.span;
        let (u, v) = (self.ln_base(x), ln_level(level));
        let mut user = std::mem::take(&mut self.user);
        user.retain(|old| {
            let (uo, vo) = (self.ln_base(old.x), ln_level(old.level));
            !((old.x - x).abs() < dist
                || (uo - u).abs() < SAME_LEVEL
                || (uo < u && vo > v)
                || (uo > u && vo < v))
        });
        user.push(UserPoint { x, level, when });
        let extra = user.len().saturating_sub(MAX_POINTS);
        user.drain(..extra);
        self.user = user;
    }

    /// The ratios and the fades from the user points.
    fn rebuild(&mut self) {
        let mut rows: Vec<(f64, f64, f64)> = self
            .user
            .iter()
            .map(|p| (self.ln_base(p.x), ln_level(p.level), p.x))
            .collect();
        rows.sort_by(|a, b| a.0.total_cmp(&b.0));
        self.ratios = rows.iter().map(|(u, v, _)| (*u, v - u)).collect();
        let (Some(low), Some(high)) = (rows.first(), rows.last()) else {
            return;
        };
        let reach = SPREAD * MERGE_DIST * self.span;
        let (r0, r1) = (low.1 - low.0, high.1 - high.0);
        let mut below = (low.0 - self.ln_base(low.2 - reach)).max(MIN_FADE);
        if r0 < 0.0 {
            // Darker: below the point the fade makes the curve flatter.
            below = below.max(-r0 / (1.0 - MIN_SLOPE));
        }
        let mut above = (self.ln_base(high.2 + reach) - high.0).max(MIN_FADE);
        if r1 > 0.0 {
            // Brighter: above the point the fade makes the curve flatter.
            above = above.max(r1 / (1.0 - MIN_SLOPE));
        }
        self.fade = (below, above);
    }

    pub fn add_user_point(&mut self, x: f64, level: f64, when: f64) {
        self.accept(x, level, when);
        self.rebuild();
    }

    /// Replace the points. `points` are in time order.
    pub fn set_user_points(&mut self, points: Vec<UserPoint>) {
        self.user.clear();
        for p in points {
            self.accept(p.x, p.level, p.when);
        }
        self.rebuild();
    }

    pub fn reset(&mut self) {
        self.user.clear();
        self.rebuild();
    }
}

/// How the curve becomes a whole level.
#[derive(Clone, Copy, Debug)]
pub struct Range {
    pub lo: i64,
    pub hi: i64,
    pub lmin: i64,
    /// Some(x of the top lux) for the log start curve. The ends then snap, so
    /// they are reachable. None for a board curve.
    pub full_x: Option<f64>,
}

impl Range {
    pub fn target(&self, curve: &Curve, held: f64) -> i64 {
        let x = match self.full_x {
            Some(full) => {
                let mut share = (held / full).clamp(0.0, 1.0);
                if !(0.02..=0.98).contains(&share) {
                    share = share.round();
                }
                share * full
            }
            None => held,
        };
        let level = curve.level_at(x).round() as i64;
        level.min(self.hi).max(self.lmin)
    }

    /// The next level. It stays at `now` while the goal is inside the band.
    pub fn step(&self, now: Option<i64>, goal: i64) -> i64 {
        let Some(now) = now else { return goal };
        let span = self.hi - self.lo;
        let mut band = HYSTERESIS * span as f64;
        if span > COARSE_RANGE {
            band = band.max(1.0);
        }
        let end = goal == self.lo || goal == self.hi;
        if (goal - now).abs() as f64 > band || (end && goal != now) {
            goal
        } else {
            now
        }
    }
}

/// The lux value for Home Assistant moves only after a change of 5 percent,
/// and at least 1 lux.
pub fn report(old: Option<f64>, lux: f64) -> f64 {
    match old {
        Some(old) if (lux - old).abs() < (0.05 * old).max(1.0) => old,
        _ => lux,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn times() -> Times {
        Times {
            brighten_s: 1.0,
            darken_s: 3.0,
            up_band: 0.06,
            down_band: 0.10,
        }
    }

    fn run(r: &mut LightResponse, from: f64, to: f64, x: f64) {
        let mut t = from;
        while t < to - 1e-9 {
            r.feed(t, x);
            t += 0.25;
        }
    }

    #[test]
    fn held_light_waits_for_the_brighten_and_darken_times() {
        let mut r = LightResponse::new(times());
        run(&mut r, 0.0, 4.0, 1.0);
        assert_eq!(r.held, Some(1.0));
        run(&mut r, 4.0, 4.75, 2.0);
        assert_eq!(r.held, Some(1.0), "brighter for too short a time");
        run(&mut r, 4.75, 6.0, 2.0);
        assert_eq!(r.held, Some(2.0));
        run(&mut r, 6.0, 8.0, 1.0);
        assert_eq!(r.held, Some(2.0), "darker for less than 3 s");
        run(&mut r, 8.0, 10.0, 1.0);
        assert_eq!(r.held, Some(1.0));
    }

    #[test]
    fn a_short_shadow_and_small_noise_change_nothing() {
        let mut r = LightResponse::new(times());
        run(&mut r, 0.0, 4.0, 2.0);
        run(&mut r, 4.0, 5.0, 0.0);
        run(&mut r, 5.0, 10.0, 2.0);
        assert_eq!(r.held, Some(2.0));
        run(&mut r, 10.0, 15.0, 2.05);
        run(&mut r, 15.0, 20.0, 1.95);
        assert_eq!(r.held, Some(2.0));
    }

    #[test]
    fn a_change_of_settings_keeps_the_held_light() {
        let mut r = LightResponse::new(times());
        r.reset(Some(1.5));
        r.feed(100.0, 1.52);
        assert_eq!(r.held, Some(1.5));
    }

    #[test]
    fn steady_sees_a_move_of_the_light() {
        let mut s = Steady::new(2.0);
        s.feed(0.0, 1.0);
        s.feed(1.0, 1.1);
        assert!(s.ok());
        s.feed(1.5, 1.3);
        assert!(!s.ok());
        s.feed(10.0, 1.3);
        assert!(s.ok());
    }

    #[test]
    fn curve_is_linear_in_x_and_flat_outside() {
        let c = Curve::new(&[(0.0, 10.0), (99.0, 30.0)], 1.0, 100.0);
        assert_eq!(c.level_at(-1.0), 10.0);
        assert!((c.level_at(1.0) - 20.0).abs() < 1e-9);
        assert_eq!(c.level_at(5.0), 30.0);
    }

    #[test]
    fn a_user_point_bends_the_curve_and_keeps_it_monotone() {
        let base = log_ramp(100.0, 1000.0, 500.0);
        let mut c = Curve::new(&base, 50.0, 1000.0);
        let x = lux_to_x(50.0);
        c.add_user_point(x, 900.0, 1.0);
        assert!((c.level_at(x) - 900.0).abs() < 1e-9);
        let mut last = 0.0;
        for i in 0..300 {
            let level = c.level_at(f64::from(i) / 100.0);
            assert!(level + 1e-9 >= last);
            last = level;
        }
        c.reset();
        assert!(c.level_at(x) < 900.0);
    }

    #[test]
    fn a_near_point_replaces_an_old_one_and_the_count_is_limited() {
        let mut c = Curve::new(&[(0.0, 1.0), (100_000.0, 100.0)], 1.0, 100.0);
        c.add_user_point(1.0, 20.0, 1.0);
        c.add_user_point(1.05, 30.0, 2.0);
        assert_eq!(c.user.len(), 1);
        c.set_user_points(Vec::new());
        // Points that agree, on a curve wide enough to hold more than the limit.
        let mut c = Curve::new(&[(0.0, 1.0), (1e9, 100.0)], 1.0, 100.0);
        c.span = 0.5;
        for i in 0..20 {
            let x = 0.4 * f64::from(i);
            c.add_user_point(x, c.base_at(x), 3.0);
        }
        assert_eq!(c.user.len(), MAX_POINTS);
    }

    #[test]
    fn a_point_that_disagrees_with_a_new_one_goes_away() {
        let mut c = Curve::new(&[(0.0, 10.0), (99_999.0, 100.0)], 1.0, 100.0);
        c.add_user_point(1.0, 80.0, 1.0);
        c.add_user_point(3.0, 40.0, 2.0);
        assert_eq!(c.user.len(), 1);
        assert!((c.level_at(3.0) - 40.0).abs() < 1e-9);
    }

    #[test]
    fn the_level_has_hysteresis_on_a_fine_scale() {
        let r = Range {
            lo: 600,
            hi: 2400,
            lmin: 100,
            full_x: None,
        };
        assert_eq!(r.step(None, 1000), 1000);
        assert_eq!(r.step(Some(1000), 1072), 1000);
        assert_eq!(r.step(Some(1000), 1073), 1073);
        assert_eq!(r.step(Some(650), 600), 600, "an end is always reachable");
    }

    #[test]
    fn a_coarse_scale_moves_by_one_step() {
        let r = Range {
            lo: 3,
            hi: 23,
            lmin: 1,
            full_x: None,
        };
        assert_eq!(r.step(Some(10), 11), 11);
        assert_eq!(r.step(Some(10), 10), 10);
    }

    #[test]
    fn the_log_curve_reaches_both_ends() {
        let c = Curve::new(&log_ramp(600.0, 2400.0, 500.0), 100.0, 2400.0);
        let r = Range {
            lo: 600,
            hi: 2400,
            lmin: 100,
            full_x: Some(lux_to_x(500.0)),
        };
        assert_eq!(r.target(&c, 0.0), 600);
        assert_eq!(r.target(&c, lux_to_x(495.0)), 2400);
        assert_eq!(r.target(&c, lux_to_x(100_000.0)), 2400);
    }

    #[test]
    fn the_report_has_a_deadband() {
        assert_eq!(report(None, 3.0), 3.0);
        assert_eq!(report(Some(120.0), 123.0), 120.0);
        assert_eq!(report(Some(120.0), 127.0), 127.0);
        assert_eq!(report(Some(2.0), 2.9), 2.0);
        assert_eq!(report(Some(2.0), 3.0), 3.0);
    }
}
