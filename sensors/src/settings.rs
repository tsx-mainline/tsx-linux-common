// SPDX-License-Identifier: GPL-2.0-or-later
//! The settings. Every board fact comes from a file.
//!
//! The board layers, later wins: als.conf, then the layers of kiosk.conf as in
//! conf.sh (the package defaults, panel-board.conf, the user file).
//! sensors.conf holds the settings of panel.conf and wins over the board.
//! sensor-unit.conf is optional. A board writes it with the calibration of
//! the unit (ALS_SCALE, PRESENCE_DISTANCE_MM). It loses against the other two.

use crate::conf::{self, Conf};
use crate::light::{self, Times};

/// The top level when no file and no device gives one.
const LAST_RESORT_MAX: i64 = 255;

#[derive(Debug)]
pub struct Light {
    pub auto: bool,
    pub scale: f64,
    pub lo: i64,
    pub hi: i64,
    pub lmin: i64,
    pub full_lux: f64,
    /// The start curve of the board (ALS_CURVE), else empty.
    pub curve: Vec<(f64, f64)>,
    pub times: Times,
    pub period_s: f64,
    pub integration_s: f64,
    pub start_wait: i64,
    pub learn: bool,
}

#[derive(Debug)]
pub struct Presence {
    pub wake: bool,
    pub near_mm: i64,
    pub hold_s: i64,
    /// PRESENCE_MIN_MM of the panel, else None.
    pub min_mm: Option<i64>,
    /// The reflection of the front window, for a sensor with no crosstalk value.
    pub window_mm: i64,
}

pub fn light(panel: &Conf, board: &Conf, unit: &Conf, device_max: Option<i64>) -> Light {
    let scale_of = |c: &Conf| conf::float(c, "ALS_SCALE", 0.01, 1000.0);
    let cap = conf::int(board, "BACKLIGHT_MAX", 1, 1_000_000)
        .or(device_max)
        .unwrap_or(LAST_RESORT_MAX);
    let cap = device_max.map_or(cap, |max| cap.min(max));
    let level = |key: &str, default: i64| {
        conf::int(board, key, 1, 1_000_000)
            .unwrap_or(default)
            .min(cap)
    };
    let lmin = conf::int(board, "BACKLIGHT_MIN", 1, cap)
        .unwrap_or_else(|| ((0.03 * cap as f64).round() as i64).max(1));
    let curve = conf::curve(conf::text(board, "ALS_CURVE"));
    let (mut lo, mut hi, mut full_lux) = (
        level("BRIGHTNESS_NIGHT", 1),
        level("BRIGHTNESS_DAY", cap),
        conf::int(board, "AUTO_BRIGHTNESS_LUX", 10, 100_000).unwrap_or(500) as f64,
    );
    let curve = if curve.len() >= 2 {
        let levels = curve.iter().map(|p| p.1.round() as i64);
        lo = levels.clone().min().unwrap_or(1).min(cap);
        hi = levels.max().unwrap_or(cap).min(cap);
        full_lux = curve[curve.len() - 1].0;
        curve
    } else {
        Vec::new()
    };
    if lo > hi {
        std::mem::swap(&mut lo, &mut hi);
    }
    let time =
        |key: &str, max: f64, default: f64| conf::float(board, key, 0.0, max).unwrap_or(default);
    let auto = match conf::text(panel, "AUTO_BRIGHTNESS") {
        "" => conf::is_on(conf::text(board, "ALS_AUTO")),
        set => conf::is_on(set),
    };
    Light {
        auto,
        scale: scale_of(panel)
            .or_else(|| scale_of(board))
            .or_else(|| scale_of(unit))
            .unwrap_or(1.0),
        lo: lo.max(lmin),
        hi: hi.max(lmin),
        lmin,
        full_lux,
        curve,
        times: Times {
            brighten_s: time("AUTO_BRIGHTEN_S", 120.0, light::BRIGHTEN_S),
            darken_s: time("AUTO_DARKEN_S", 600.0, light::DARKEN_S),
            up_band: time("AUTO_BRIGHTEN_BAND", 1.0, light::BRIGHTEN_BAND),
            down_band: time("AUTO_DARKEN_BAND", 1.0, light::DARKEN_BAND),
        },
        period_s: conf::float(board, "ALS_PERIOD_S", 0.1, 60.0).unwrap_or(0.5),
        integration_s: time("ALS_INTEGRATION_S", 10.0, 0.0),
        start_wait: conf::int(board, "ALS_START_WAIT", 0, 1000).unwrap_or(0),
        learn: conf::text(board, "BRIGHTNESS_LEARN") != "off",
    }
}

pub fn presence(panel: &Conf, board: &Conf, unit: &Conf) -> Presence {
    let distance = |c: &Conf| conf::int(c, "PRESENCE_DISTANCE_MM", 100, 4000);
    Presence {
        wake: conf::text(panel, "PRESENCE_WAKE") != "off",
        near_mm: distance(panel).or_else(|| distance(unit)).unwrap_or(1000),
        hold_s: conf::int(panel, "PRESENCE_HOLD_S", 1, 3600).unwrap_or(30),
        min_mm: conf::int(panel, "PRESENCE_MIN_MM", 0, 1000),
        window_mm: conf::int(board, "PRESENCE_WINDOW_MM", 0, 1000).unwrap_or(0),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn c(text: &str) -> Conf {
        conf::parse(text)
    }

    #[test]
    fn a_board_with_no_values_gets_neutral_ones() {
        let l = light(&c(""), &c(""), &c(""), Some(31));
        assert!(!l.auto && l.learn && l.curve.is_empty());
        assert_eq!((l.lo, l.hi, l.lmin), (1, 31, 1));
        assert_eq!((l.scale, l.period_s, l.integration_s), (1.0, 0.5, 0.0));
        assert_eq!(light(&c(""), &c(""), &c(""), None).hi, 255);
    }

    #[test]
    fn the_device_limit_wins_over_the_board() {
        let board = c("BACKLIGHT_MAX=4095\nBRIGHTNESS_DAY=2400\nBRIGHTNESS_NIGHT=600\n");
        let l = light(&c(""), &board, &c(""), Some(2000));
        assert_eq!((l.lo, l.hi, l.lmin), (600, 2000, 60));
    }

    #[test]
    fn a_board_curve_gives_the_range() {
        let board = c("ALS_CURVE=\"0:3 300:17 3000:23\"\nBACKLIGHT_MAX=23\nALS_AUTO=1\n");
        let l = light(&c(""), &board, &c(""), Some(31));
        assert_eq!((l.lo, l.hi, l.full_lux), (3, 23, 3000.0));
        assert!(l.auto);
        assert!(!light(&c("AUTO_BRIGHTNESS=off\n"), &board, &c(""), Some(31)).auto);
    }

    #[test]
    fn the_order_of_scale_and_distance() {
        let (panel, board, unit) = (c("ALS_SCALE=2\n"), c("ALS_SCALE=3\n"), c("ALS_SCALE=16\n"));
        assert_eq!(light(&panel, &board, &unit, None).scale, 2.0);
        assert_eq!(light(&c(""), &board, &unit, None).scale, 3.0);
        assert_eq!(light(&c(""), &c(""), &unit, None).scale, 16.0);
        let unit = c("PRESENCE_DISTANCE_MM=914\n");
        assert_eq!(presence(&c(""), &c(""), &unit).near_mm, 914);
        assert_eq!(
            presence(&c("PRESENCE_DISTANCE_MM=400\n"), &c(""), &unit).near_mm,
            400
        );
    }
}
