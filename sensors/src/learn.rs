// SPDX-License-Identifier: GPL-2.0-or-later
//! The learning brightness curve: a slider change that the user holds becomes
//! a point of the curve. The file format is the one of tsx_brightness.py.

use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use crate::light::{lux_to_x, x_to_lux, Curve, Steady, UserPoint};
use crate::sys;

pub const HOLD_S: f64 = 8.0;
pub const GRACE_S: f64 = 20.0;

/// The value after "key": in one flat JSON object.
fn number(object: &str, key: &str) -> Option<f64> {
    let after = &object[object.find(&format!("\"{key}\""))? + key.len() + 2..];
    let after = after.trim_start().strip_prefix(':')?.trim_start();
    let end = after
        .find(|c: char| !"+-.eE0123456789".contains(c))
        .unwrap_or(after.len());
    after[..end].parse().ok()
}

/// The points of a learn file, oldest first. It reads only the files of this
/// program and of tsx_brightness.py. A file that does not parse gives none.
/// `scale` is the lux scale of this daemon. When the "basis" of the file names
/// another one, the lux is converted and the flag is true.
pub fn load(text: &str, lmax: f64, scale: f64) -> (Vec<UserPoint>, bool) {
    let none = (Vec::new(), false);
    let text = text.trim();
    if !text.starts_with('{') || !text.ends_with('}') || number(text, "version") != Some(1.0) {
        return none;
    }
    let Some(list) = text
        .find("\"points\"")
        .map(|at| &text[at..])
        .and_then(|rest| Some(&rest[rest.find('[')? + 1..rest.find(']')?]))
    else {
        return none;
    };
    let factor = text
        .find("\"basis\"")
        .map(|at| &text[at..])
        .and_then(|rest| number(&rest[..rest.find('}')?], "scale"))
        .filter(|s| *s > 0.0 && (scale / s - 1.0).abs() > 1e-9)
        .map_or(1.0, |s| scale / s);
    let mut out = Vec::new();
    for object in list.split('}').filter(|o| o.contains('{')) {
        let (Some(lux), Some(frac)) = (number(object, "lux"), number(object, "frac")) else {
            return none;
        };
        if (0.0..=1e6).contains(&lux) && frac > 0.0 && frac <= 1.0 {
            out.push(UserPoint {
                x: lux_to_x((lux * factor).min(1e6)),
                level: frac * lmax,
                when: number(object, "t").unwrap_or(0.0),
            });
        }
    }
    out.sort_by(|a, b| a.when.total_cmp(&b.when));
    let converted = factor != 1.0 && !out.is_empty();
    (out, converted)
}

pub fn save(user: &[UserPoint], lmax: f64, scale: f64) -> String {
    let top = if lmax > 0.0 { lmax } else { 1.0 };
    let rows: Vec<String> = user
        .iter()
        .map(|u| {
            format!(
                "  {{\n   \"lux\": {:.3},\n   \"frac\": {:.5},\n   \"t\": {}\n  }}",
                x_to_lux(u.x),
                u.level / top,
                u.when as i64
            )
        })
        .collect();
    let list = if rows.is_empty() {
        "[]".to_string()
    } else {
        format!("[\n{}\n ]", rows.join(",\n"))
    };
    format!(
        "{{\n \"version\": 1,\n \"basis\": {{\n  \"top\": {top:.3},\n  \"scale\": {scale:.5}\n }},\n \"points\": {list}\n}}\n"
    )
}

/// "key N" lines of a state file.
pub fn fields(path: &Path, key: &str) -> Option<i64> {
    sys::read(path)?.lines().find_map(|line| {
        let (k, v) = line.split_once(' ')?;
        (k == key).then(|| v.trim().parse().ok())?
    })
}

fn first_int(path: &Path) -> Option<i64> {
    sys::read(path)?.split_whitespace().next()?.parse().ok()
}

/// Watches the files of tsx-idled in the run folder.
pub struct Learner {
    pub file: PathBuf,
    scale: f64,
    run: PathBuf,
    backlight: PathBuf,
    hold_s: f64,
    steady: Steady,
    grace_until: SystemTime,
    /// (offset, first seen, level)
    pending: Option<(i64, f64, i64)>,
    release: bool,
}

impl Learner {
    pub fn new(
        file: PathBuf,
        scale: f64,
        run: &Path,
        backlight: &Path,
        hold_s: f64,
        grace_s: f64,
    ) -> Self {
        Learner {
            file,
            scale,
            run: run.to_path_buf(),
            backlight: backlight.to_path_buf(),
            hold_s,
            steady: Steady::new(hold_s),
            grace_until: SystemTime::now() + Duration::from_secs_f64(grace_s.clamp(0.0, 3600.0)),
            pending: None,
            release: false,
        }
    }

    /// A reload of the settings is not a start: the grace time does not run again.
    pub fn keep_grace(&mut self, old: &Learner) {
        self.grace_until = old.grace_until;
    }

    pub fn load_into(&self, curve: &mut Curve) {
        let Some(text) = sys::read(&self.file) else {
            return;
        };
        let (points, converted) = load(&text, curve.lmax, self.scale);
        curve.set_user_points(points);
        if converted {
            self.save(curve);
            sys::log(&format!(
                "learned points converted to the light scale {}",
                self.scale
            ));
        }
        if !curve.user.is_empty() {
            sys::log(&format!(
                "{} learned point(s) from {}",
                curve.user.len(),
                self.file.display()
            ));
        }
    }

    fn save(&self, curve: &Curve) {
        if let Some(dir) = self.file.parent() {
            let _ = fs::create_dir_all(dir);
        }
        sys::write_atomic(&self.file, &save(&curve.user, curve.lmax, self.scale));
    }

    /// The flag of "tsx-panelctl send brightness-learn-reset".
    pub fn reset_requested(&mut self, curve: &mut Curve) -> bool {
        let flag = self.run.join("brightness-learn.reset");
        if !flag.exists() {
            return false;
        }
        curve.reset();
        let _ = fs::remove_file(&self.file);
        let _ = fs::remove_file(flag);
        self.pending = None;
        sys::log("learned points removed");
        true
    }

    /// The level on the first backlight device.
    fn on_glass(&self) -> Option<i64> {
        sys::entries(&self.backlight, "")
            .iter()
            .find_map(|dev| first_int(&dev.join("brightness")))
    }

    /// `now` is a monotonic time, `x` the held light and `live` the newest.
    /// Returns true when the curve changed.
    pub fn poll(
        &mut self,
        curve: &mut Curve,
        now: f64,
        x: f64,
        learning: bool,
        live: Option<f64>,
    ) -> bool {
        self.steady.feed(now, x);
        if let Some(live) = live {
            self.steady.feed(now, live);
        }
        let offset_path = self.run.join("brightness-offset");
        let offset = first_int(&offset_path).unwrap_or(0);
        // An offset from before the start never counts.
        let fresh = fs::metadata(&offset_path)
            .and_then(|m| m.modified())
            .is_ok_and(|t| t >= self.grace_until);
        if !learning || offset == 0 || !fresh || self.run.join("brightness").exists() {
            self.pending = None;
            return false;
        }
        let state = self.run.join("brightness.state");
        let level = fields(&state, "level").unwrap_or(0);
        // A ramp, a restart of tsx-idled, or an offset that tsx-idled did not
        // use yet: the hold starts when all agree.
        if self.on_glass().is_some_and(|g| g != level) || fields(&state, "offset") != Some(offset) {
            self.pending = None;
            return false;
        }
        let since = match self.pending {
            Some((o, since, l)) if o == offset && l == level => since,
            _ => {
                self.pending = Some((offset, now, level));
                return false;
            }
        };
        if !self.steady.ok() {
            self.pending = Some((offset, now, level));
            self.steady.samples.clear();
            return false;
        }
        if now - since < self.hold_s || fields(&state, "override").unwrap_or(0) != 0 || level <= 0 {
            return false;
        }
        let when = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0.0, |d| d.as_secs_f64());
        curve.add_user_point(x, level as f64, when);
        self.save(curve);
        self.pending = None;
        self.release = true;
        true
    }

    /// Remove the offset after the new base level is in place.
    pub fn release(&mut self) {
        if std::mem::take(&mut self.release) {
            let _ = fs::remove_file(self.run.join("brightness-offset"));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_saved_file_loads_again() {
        let user = [
            UserPoint {
                x: lux_to_x(12.0),
                level: 50.0,
                when: 7.0,
            },
            UserPoint {
                x: lux_to_x(300.0),
                level: 80.0,
                when: 9.0,
            },
        ];
        let (back, converted) = load(&save(&user, 100.0, 2.0), 200.0, 2.0);
        assert!(!converted);
        assert_eq!(back.len(), 2);
        assert!((x_to_lux(back[0].x) - 12.0).abs() < 1e-2);
        assert!(
            (back[0].level - 100.0).abs() < 1e-9,
            "a share of the top level"
        );
        assert!(load(&save(&[], 100.0, 1.0), 100.0, 1.0).0.is_empty());
        let (moved, converted) = load(&save(&user, 100.0, 2.0), 100.0, 1.0);
        assert!(converted);
        assert!((x_to_lux(moved[0].x) - 6.0).abs() < 1e-2);
    }

    #[test]
    fn reads_the_file_of_the_python_daemon() {
        let text = "{\n \"version\": 1,\n \"points\": [\n  {\n   \"lux\": 40.5,\n   \"frac\": 0.25,\n   \"t\": 1700000000\n  }\n ]\n}\n";
        let (points, _) = load(text, 400.0, 3.0);
        assert_eq!(points.len(), 1);
        assert_eq!(points[0].level, 100.0);
    }

    #[test]
    fn a_broken_file_gives_no_point() {
        for text in [
            "",
            "broken",
            "{\"version\": 2, \"points\": [{\"lux\": 1, \"frac\": 0.5}]}",
            "{\"version\": 1, \"points\": [{\"lux\": \"a\", \"frac\": 0.5}]}",
            "{\"version\": 1, \"points\": [{\"lux\": 1, \"frac\": 0.5}",
        ] {
            assert!(load(text, 100.0, 1.0).0.is_empty(), "{text}");
        }
    }
}
