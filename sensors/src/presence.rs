// SPDX-License-Identifier: GPL-2.0-or-later
//! The pure presence logic, for a distance sensor and for a motion switch.

/// Samples below the distance before "near".
pub const CONFIRM: u32 = 3;
/// Report a new distance after this change, at most once a second.
pub const DISTANCE_STEP_MM: i64 = 25;

#[derive(Debug, PartialEq, Eq)]
pub enum Event {
    Near,
    Away,
}

/// Near after a few samples closer than `near_mm`. Away after `hold_s`
/// seconds without such a sample. A distance below `min_mm` is no target.
pub struct Distance {
    pub near_mm: i64,
    pub min_mm: i64,
    pub hold_s: f64,
    pub present: bool,
    streak: u32,
    last_near: f64,
    reported: Option<i64>,
    reported_at: f64,
}

impl Distance {
    pub fn new() -> Self {
        Distance {
            near_mm: 1000,
            min_mm: 0,
            hold_s: 30.0,
            present: false,
            streak: 0,
            last_near: 0.0,
            reported: None,
            reported_at: f64::NEG_INFINITY,
        }
    }

    /// The distance that counts: None for no target.
    pub fn target(&self, mm: Option<i64>) -> Option<i64> {
        mm.filter(|mm| *mm >= self.min_mm)
    }

    pub fn update(&mut self, now: f64, mm: Option<i64>) -> Option<Event> {
        let mm = self.target(mm);
        let near = mm.is_some_and(|mm| mm < self.near_mm);
        if near {
            self.streak = self.streak.saturating_add(1);
            self.last_near = now;
        } else {
            self.streak = 0;
        }
        self.report(now, mm);
        if !self.present && self.streak >= CONFIRM {
            self.present = true;
            return Some(Event::Near);
        }
        if self.present && !near && now - self.last_near >= self.hold_s {
            self.present = false;
            return Some(Event::Away);
        }
        None
    }

    fn report(&mut self, now: f64, mm: Option<i64>) {
        let late = now - self.reported_at >= 1.0;
        let changed = match (self.reported, mm) {
            (Some(_), None) => late,
            (None, Some(_)) => true,
            (Some(old), Some(new)) => late && (new - old).abs() >= DISTANCE_STEP_MM,
            (None, None) => false,
        };
        if changed {
            self.reported = mm;
            self.reported_at = now;
        }
    }

    pub fn reported(&self) -> Option<i64> {
        self.reported
    }
}

/// A motion switch. "on" at once, "off" after `hold_s` seconds without
/// motion. The first sample never wakes the screen.
pub struct Motion {
    pub hold_s: f64,
    pub present: Option<bool>,
    last_motion: f64,
}

impl Motion {
    pub fn new() -> Self {
        Motion {
            hold_s: 30.0,
            present: None,
            last_motion: 0.0,
        }
    }

    pub fn update(&mut self, now: f64, motion: bool) -> Option<Event> {
        if motion {
            self.last_motion = now;
            let was = self.present.replace(true);
            return (was == Some(false)).then_some(Event::Near);
        }
        match self.present {
            None => self.present = Some(false),
            Some(true) if now - self.last_motion >= self.hold_s => {
                self.present = Some(false);
                return Some(Event::Away);
            }
            _ => {}
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn distance() -> Distance {
        let mut d = Distance::new();
        d.hold_s = 2.0;
        d
    }

    #[test]
    fn near_needs_three_samples() {
        let mut d = distance();
        assert_eq!(d.update(0.0, Some(600)), None);
        assert_eq!(d.update(0.2, Some(600)), None);
        assert_eq!(d.update(0.4, None), None);
        assert_eq!(d.update(0.6, Some(600)), None);
        assert_eq!(d.update(0.8, Some(600)), None);
        assert_eq!(d.update(1.0, Some(600)), Some(Event::Near));
        assert_eq!(d.update(1.2, Some(600)), None);
    }

    #[test]
    fn away_after_the_hold_time() {
        let mut d = distance();
        for i in 0..3 {
            d.update(f64::from(i) * 0.2, Some(600));
        }
        assert_eq!(d.update(2.0, Some(1800)), None);
        assert_eq!(d.update(2.4, Some(1800)), Some(Event::Away));
    }

    #[test]
    fn a_distance_under_the_minimum_is_no_target() {
        let mut d = distance();
        d.min_mm = 100;
        for i in 0..5 {
            assert_eq!(d.update(f64::from(i), Some(65)), None);
        }
        assert_eq!(d.reported(), None);
    }

    #[test]
    fn the_reported_distance_has_a_step_and_a_rate() {
        let mut d = distance();
        d.update(0.0, Some(600));
        assert_eq!(d.reported(), Some(600));
        d.update(1.5, Some(610));
        assert_eq!(d.reported(), Some(600));
        d.update(1.6, Some(700));
        assert_eq!(d.reported(), Some(700));
        d.update(1.8, Some(900));
        assert_eq!(d.reported(), Some(700), "at most once a second");
        d.update(2.0, None);
        assert_eq!(d.reported(), Some(700));
        d.update(2.7, None);
        assert_eq!(d.reported(), None);
    }

    #[test]
    fn motion_holds_and_the_first_sample_does_not_wake() {
        let mut m = Motion::new();
        m.hold_s = 5.0;
        assert_eq!(m.update(0.0, true), None);
        assert_eq!(m.present, Some(true));
        assert_eq!(m.update(4.0, false), None);
        assert_eq!(m.update(5.0, false), Some(Event::Away));
        assert_eq!(m.update(6.0, true), Some(Event::Near));
        let mut m = Motion::new();
        assert_eq!(m.update(0.0, false), None);
        assert_eq!(m.present, Some(false));
    }
}
