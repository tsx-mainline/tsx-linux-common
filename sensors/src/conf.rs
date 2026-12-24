// SPDX-License-Identifier: GPL-2.0-or-later
//! Shell-style KEY=value files and the settings that the daemon reads from them.

use std::collections::HashMap;

pub type Conf = HashMap<String, String>;

/// Parse KEY=value and KEY="value" lines. Other lines do not count.
pub fn parse(text: &str) -> Conf {
    let mut out = Conf::new();
    for line in text.lines() {
        let line = line.trim();
        if line.starts_with('#') {
            continue;
        }
        let Some((key, val)) = line.split_once('=') else {
            continue;
        };
        let mut val = val.trim();
        let quoted = val.starts_with('"') || val.starts_with('\'');
        if quoted {
            let quote = &val[..1];
            if let Some(end) = val[1..].find(quote) {
                val = &val[1..=end];
            }
        } else if let Some(at) = val.find(" #") {
            val = val[..at].trim_end();
        }
        out.insert(key.trim().to_string(), val.to_string());
    }
    out
}

pub fn text<'a>(conf: &'a Conf, key: &str) -> &'a str {
    conf.get(key).map_or("", String::as_str)
}

/// An integer in [lo, hi], or None when unset or out of range.
pub fn int(conf: &Conf, key: &str, lo: i64, hi: i64) -> Option<i64> {
    let val: i64 = text(conf, key).parse().ok()?;
    (lo..=hi).contains(&val).then_some(val)
}

/// A number in [lo, hi], or None when unset or out of range.
pub fn float(conf: &Conf, key: &str, lo: f64, hi: f64) -> Option<f64> {
    let val: f64 = text(conf, key).parse().ok()?;
    (val >= lo && val <= hi).then_some(val)
}

pub fn is_on(value: &str) -> bool {
    matches!(value, "1" | "on" | "ON" | "yes")
}

/// The "lux:level" pairs of ALS_CURVE, ascending in lux.
pub fn curve(text: &str) -> Vec<(f64, f64)> {
    let mut out: Vec<(f64, f64)> = text
        .split_whitespace()
        .filter_map(|pair| {
            let (lux, level) = pair.split_once(':')?;
            let (lux, level): (f64, f64) = (lux.parse().ok()?, level.parse().ok()?);
            (lux >= 0.0 && level >= 0.0 && lux.is_finite() && level.is_finite())
                .then_some((lux, level))
        })
        .collect();
    out.sort_by(|a, b| a.0.total_cmp(&b.0));
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_shell_style_lines() {
        let c = parse("# A=1\nA=2 # note\nB=\"x y\" # note\n C='z'\nbad line\nD=\n");
        assert_eq!(text(&c, "A"), "2");
        assert_eq!(text(&c, "B"), "x y");
        assert_eq!(text(&c, "C"), "z");
        assert_eq!(text(&c, "D"), "");
        assert_eq!(c.len(), 4);
    }

    #[test]
    fn numbers_out_of_range_do_not_count() {
        let c = parse("A=5\nB=x\nC=2.5\nD=nan\n");
        assert_eq!(int(&c, "A", 1, 10), Some(5));
        assert_eq!(int(&c, "A", 6, 10), None);
        assert_eq!(int(&c, "B", 1, 10), None);
        assert_eq!(float(&c, "C", 0.0, 3.0), Some(2.5));
        assert_eq!(float(&c, "D", 0.0, 3.0), None);
    }

    #[test]
    fn curve_pairs_are_sorted_and_bad_pairs_dropped() {
        assert_eq!(curve("20:8 0:3 x:1 5 -1:2"), vec![(0.0, 3.0), (20.0, 8.0)]);
    }
}
