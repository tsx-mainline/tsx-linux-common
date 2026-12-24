// SPDX-License-Identifier: GPL-2.0-or-later
//! The loop: find the sensors, read them, write the state files of
//! /run/tsx that tsx-idled, tsx-panelctl, tsx-mqtt and tsx_panel read.

use std::collections::HashMap;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::Ordering;
use std::thread;
use std::time::{Duration, Instant};

use crate::conf::{self, Conf};
use crate::learn::{self, Learner};
use crate::light::{self, lux_to_x, Curve, LightResponse, Range};
use crate::presence::{Distance, Event, Motion};
use crate::settings::{self, Light};
use crate::sys::{self, log, Switch};

const HEARTBEAT_S: f64 = 10.0; // tsx-idled uses als-level for 30 s
const DEAD_S: f64 = 20.0; // no level after this long without a light value
const LIGHT_ATTRS: [&str; 2] = ["in_illuminance_input", "in_illuminance_raw"];
const DISTANCE_ATTR: &str = "in_distance_raw";

struct Paths {
    run: PathBuf,
    state: PathBuf,
    sensors_conf: PathBuf,
    hw_conf: PathBuf,
    unit_conf: PathBuf,
    board: Vec<PathBuf>,
    iio: PathBuf,
    sys_input: PathBuf,
    dev_input: PathBuf,
    backlight: PathBuf,
    idled: PathBuf,
    learn: PathBuf,
}

fn var(name: &str, default: &str) -> PathBuf {
    env::var_os(name).map_or_else(|| PathBuf::from(default), PathBuf::from)
}

fn var_number(name: &str, default: f64) -> f64 {
    env::var(name)
        .ok()
        .and_then(|v| v.parse().ok())
        .filter(|v: &f64| v.is_finite() && *v >= 0.0)
        .unwrap_or(default)
}

impl Paths {
    fn from_env() -> Self {
        let run = var("TSX_RUN_DIR", "/run/tsx");
        let or_run = |name: &str, file: &str| {
            env::var_os(name).map_or_else(|| run.join(file), PathBuf::from)
        };
        Paths {
            sensors_conf: or_run("TSX_SENSORS_CONF", "sensors.conf"),
            hw_conf: or_run("TSX_HW_CONF", "hw.conf"),
            unit_conf: or_run("TSX_SENSOR_UNIT_CONF", "sensor-unit.conf"),
            state: var("TSX_STATE_DIR", "/var/lib/tsx"),
            board: vec![
                var("TSX_ALS_CONF", "/etc/tsx/als.conf"),
                var("TSX_DEFAULTS_DIR", "/usr/local/share/tsx/defaults").join("kiosk.conf"),
                var("TSX_PANEL_BOARD_CONF", "/etc/tsx/panel-board.conf"),
                var("TSX_KIOSK_CONF", "/etc/kiosk.conf"),
            ],
            iio: var("TSX_IIO_DIR", "/sys/bus/iio/devices"),
            sys_input: var("TSX_SYS_INPUT", "/sys/class/input"),
            dev_input: var("TSX_DEV_INPUT", "/dev/input"),
            backlight: var("TSX_BACKLIGHT_DIR", "/sys/class/backlight"),
            idled: var("TSX_IDLED_STATE", "/run/tsx-idled.state"),
            learn: var("TSX_LEARN_FILE", "/data/tsx/brightness-learn.json"),
            run,
        }
    }

    fn read_conf(path: &Path) -> Conf {
        sys::read(path).map_or_else(Conf::new, |t| conf::parse(&t))
    }

    fn board_conf(&self) -> Conf {
        let mut out = Conf::new();
        for path in &self.board {
            out.extend(Self::read_conf(path));
        }
        out
    }
}

enum PresenceDev {
    Distance(PathBuf),
    Switch(PathBuf),
}

struct Auto {
    cfg: Light,
    curve: Curve,
    range: Range,
    response: LightResponse,
    level: Option<i64>,
}

impl Auto {
    fn new(cfg: Light, held: Option<f64>) -> Self {
        let base = if cfg.curve.is_empty() {
            light::log_ramp(cfg.lo as f64, cfg.hi as f64, cfg.full_lux)
        } else {
            cfg.curve.clone()
        };
        let curve = Curve::new(&base, cfg.lmin as f64, cfg.hi as f64);
        let range = Range {
            lo: cfg.lo,
            hi: cfg.hi,
            lmin: cfg.lmin,
            full_x: cfg.curve.is_empty().then(|| lux_to_x(cfg.full_lux)),
        };
        let mut response = LightResponse::new(cfg.times);
        response.reset(held);
        Auto {
            cfg,
            curve,
            range,
            response,
            level: None,
        }
    }

    /// Move to the goal at once: the curve changed.
    fn snap(&mut self) {
        if let Some(held) = self.response.held {
            self.level = Some(self.range.target(&self.curve, held));
        }
    }

    fn tick(&mut self) -> Option<i64> {
        let goal = self.range.target(&self.curve, self.response.held?);
        self.level = Some(self.range.step(self.level, goal));
        self.level
    }
}

pub struct Daemon {
    paths: Paths,
    start: Instant,
    written: HashMap<&'static str, String>,
    // presence
    presence_dev: Option<PresenceDev>,
    switch: Option<Switch>,
    switch_warned: bool,
    distance: Distance,
    motion: Motion,
    wake: bool,
    // light
    light_dev: Option<PathBuf>,
    auto: Option<Auto>,
    learner: Option<Learner>,
    integration_s: f64,
    start_wait: i64,
    lux: Option<f64>,
    counts: Option<f64>,
    report: Option<f64>,
    read_at: f64,
    lux_at: f64,
    level_out: Option<i64>,
    level_at: f64,
    // devices that hw.conf names and that did not show up yet
    rescan_at: f64,
}

/// What hw.conf says about a part: no, or what to look for.
#[derive(PartialEq)]
enum Want {
    No,
    Auto,
    Yes,
    Motion,
}

impl Daemon {
    pub fn new() -> Self {
        Daemon {
            paths: Paths::from_env(),
            start: Instant::now(),
            written: HashMap::new(),
            presence_dev: None,
            switch: None,
            switch_warned: false,
            distance: Distance::new(),
            motion: Motion::new(),
            wake: true,
            light_dev: None,
            auto: None,
            learner: None,
            integration_s: 0.0,
            start_wait: 0,
            lux: None,
            counts: None,
            report: None,
            read_at: f64::NEG_INFINITY,
            lux_at: f64::NEG_INFINITY,
            level_out: None,
            level_at: f64::NEG_INFINITY,
            rescan_at: 0.0,
        }
    }

    fn wants(&self) -> (Want, Want) {
        let hw = Paths::read_conf(&self.paths.hw_conf);
        let presence = match conf::text(&hw, "PRESENCE") {
            "" => Want::Auto,
            "tof" | "yes" => Want::Yes,
            "pir" => Want::Motion,
            _ => Want::No,
        };
        let light = match (conf::text(&hw, "LIGHT"), conf::text(&hw, "ALS")) {
            ("no", _) | (_, "no") => Want::No,
            ("yes", _) | (_, "yes") => Want::Yes,
            _ => Want::Auto,
        };
        (presence, light)
    }

    fn find_distance(&self, board: &Conf) -> Option<PresenceDev> {
        let name = conf::text(board, "PRESENCE_IIO_NAME");
        sys::find_iio(&self.paths.iio, name, &[DISTANCE_ATTR]).map(PresenceDev::Distance)
    }

    fn find_motion(&self, board: &Conf) -> Option<PresenceDev> {
        if let Some(fake) = env::var_os("TSX_PRESENCE_FAKE") {
            return Some(PresenceDev::Switch(PathBuf::from(fake)));
        }
        let name = conf::text(board, "PRESENCE_INPUT_NAME");
        sys::find_switch(&self.paths.sys_input, &self.paths.dev_input, name)
            .map(PresenceDev::Switch)
    }

    /// Look for the devices that are still missing. Returns false while a
    /// device that hw.conf names is missing.
    fn detect(&mut self) -> bool {
        let (presence, light) = self.wants();
        let board = self.paths.board_conf();
        if self.presence_dev.is_none() {
            self.presence_dev = match presence {
                Want::No => None,
                Want::Yes => self.find_distance(&board),
                Want::Motion => self.find_motion(&board),
                Want::Auto => self
                    .find_distance(&board)
                    .or_else(|| self.find_motion(&board)),
            };
            if let Some(PresenceDev::Distance(dev)) = &self.presence_dev {
                self.apply_crosstalk(dev);
            }
        }
        if self.light_dev.is_none() && light != Want::No {
            let name = conf::text(&board, "ALS_IIO_NAME");
            self.light_dev = sys::find_iio(&self.paths.iio, name, &LIGHT_ATTRS);
        }
        let presence_ok = self.presence_dev.is_some() || matches!(presence, Want::No | Want::Auto);
        presence_ok && (self.light_dev.is_some() || light != Want::Yes)
    }

    fn found(&self) -> bool {
        self.presence_dev.is_some() || self.light_dev.is_some()
    }

    fn describe(&self) {
        let presence = match &self.presence_dev {
            Some(PresenceDev::Distance(p)) => format!("distance sensor {}", p.display()),
            Some(PresenceDev::Switch(p)) => format!("motion switch {}", p.display()),
            None => "no".to_string(),
        };
        let light = self
            .light_dev
            .as_ref()
            .map_or_else(|| "no".to_string(), |p| p.display().to_string());
        log(&format!("presence: {presence}, light sensor: {light}"));
    }

    // ---- files

    /// Write a file of the run folder when its content changed.
    fn out(&mut self, name: &'static str, text: String) {
        if self.written.get(name) != Some(&text)
            && sys::write_atomic(&self.paths.run.join(name), &text)
        {
            self.written.insert(name, text);
        }
    }

    // ---- settings

    fn load_settings(&mut self) {
        let panel = Paths::read_conf(&self.paths.sensors_conf);
        let board = self.paths.board_conf();
        let unit = Paths::read_conf(&self.paths.unit_conf);

        let p = settings::presence(&panel, &board, &unit);
        self.wake = p.wake;
        self.distance.near_mm = p.near_mm;
        self.distance.hold_s = p.hold_s as f64;
        self.motion.hold_s = p.hold_s as f64;
        let crosstalk = match &self.presence_dev {
            Some(PresenceDev::Distance(dev)) => {
                sys::read_number(&dev.join("in_distance_crosstalk")).is_some_and(|v| v > 0.0)
            }
            _ => false,
        };
        self.distance.min_mm = p.min_mm.unwrap_or(if crosstalk { 0 } else { p.window_mm });
        if self.presence_dev.is_some() {
            log(&format!(
                "presence wake {}, near {}-{} mm, hold {} s",
                on_off(p.wake),
                self.distance.min_mm,
                p.near_mm,
                p.hold_s
            ));
        }

        let cfg = settings::light(&panel, &board, &unit, self.device_max());
        self.start_wait = cfg.start_wait;
        self.integration_s = self.set_integration(cfg.integration_s);
        for key in ["ALS_NIGHT_CAP", "ALS_BL_COMP"] {
            if !matches!(conf::text(&board, key), "" | "0") {
                log(&format!("{key} is set, and this daemon does not use it"));
            }
        }
        let was_auto = self.auto.as_ref().is_some_and(|a| a.cfg.auto);
        if was_auto && !cfg.auto {
            self.keep_level();
        }
        let held = self.auto.as_ref().and_then(|a| a.response.held);
        let mut auto = Auto::new(cfg, held);
        let old_learner = self.learner.take();
        if self.light_dev.is_some() {
            let mut learner = Learner::new(
                self.paths.learn.clone(),
                auto.cfg.scale,
                &self.paths.run,
                &self.paths.backlight,
                var_number("TSX_LEARN_HOLD_S", learn::HOLD_S),
                var_number("TSX_LEARN_GRACE_S", learn::GRACE_S),
            );
            if let Some(old) = old_learner {
                learner.keep_grace(&old);
            }
            if auto.cfg.learn {
                learner.load_into(&mut auto.curve);
            }
            self.learner = Some(learner);
            log(&format!(
                "light scale {:.2}, auto brightness {} ({}..{}), read every {:.1} s",
                auto.cfg.scale,
                on_off(auto.cfg.auto),
                auto.cfg.lo,
                auto.cfg.hi,
                self.period(&auto.cfg)
            ));
        }
        if !auto.cfg.auto {
            let _ = fs::remove_file(self.paths.run.join("als-level"));
        }
        self.level_out = None;
        self.auto = Some(auto);
    }

    /// Automatic brightness went off: the level on the glass stays as a fixed
    /// level, and the offset ends. A fixed level that is there already wins.
    fn keep_level(&self) {
        let run = &self.paths.run;
        let fixed = run.join("brightness");
        let lit =
            sys::read(&self.paths.idled).is_some_and(|s| s.split_whitespace().next() == Some("on"));
        let level = learn::fields(&run.join("brightness.state"), "level").unwrap_or(0);
        if lit && level > 0 && !fixed.exists() {
            sys::write_atomic(&fixed, &format!("{level}\n"));
        }
        let _ = fs::remove_file(run.join("brightness-offset"));
    }

    /// Ask the sensor for a short integration time when the board wants one.
    /// Returns the time that the sensor uses, or 0 when it does not tell.
    fn set_integration(&self, want: f64) -> f64 {
        let Some(dev) = &self.light_dev else {
            return 0.0;
        };
        let path = dev.join("in_illuminance_integration_time");
        let Some(before) = sys::read_number(&path) else {
            return 0.0;
        };
        if want > 0.0 && before > want + 1e-6 {
            sys::write_attr(&path, &format!("{want:.6}"));
        }
        sys::read_number(&path).unwrap_or(before)
    }

    /// Seconds between reads: never faster than the sensor makes a value.
    fn period(&self, cfg: &Light) -> f64 {
        cfg.period_s.max(self.integration_s * 1.1)
    }

    // ---- presence

    fn step_presence(&mut self, now: f64) {
        let event = match &self.presence_dev {
            None => return,
            Some(PresenceDev::Distance(dev)) => {
                let mm = read_distance_mm(dev);
                let event = self.distance.update(now, mm);
                if event == Some(Event::Near) {
                    log(&format!("near ({} mm)", mm.unwrap_or(0)));
                }
                let d = &self.distance;
                let text = format!(
                    "present {}\ndistance {}\nwake {}\nnear_mm {}\nhold_s {}\nmin_mm {}\n",
                    on_off(d.present),
                    d.reported()
                        .map_or_else(|| "none".to_string(), |v| v.to_string()),
                    on_off(self.wake),
                    d.near_mm,
                    d.hold_s as i64,
                    d.min_mm
                );
                self.out("presence.state", text);
                event
            }
            Some(PresenceDev::Switch(node)) => {
                let node = node.clone();
                // Keep the old state while the switch cannot be read.
                let Some(motion) = self.sample(&node) else {
                    return;
                };
                let event = self.motion.update(now, motion);
                if event == Some(Event::Near) {
                    log("motion");
                }
                let text = format!(
                    "present {}\nwake {}\nhold_s {}\nmotion {}\n",
                    on_off(self.motion.present == Some(true)),
                    on_off(self.wake),
                    self.motion.hold_s as i64,
                    on_off(motion)
                );
                self.out("presence.state", text);
                event
            }
        };
        match event {
            Some(Event::Near) if self.wake => wake_screen(),
            Some(Event::Away) => log("away"),
            _ => {}
        }
    }

    fn sample(&mut self, node: &Path) -> Option<bool> {
        if env::var_os("TSX_PRESENCE_FAKE").is_some() {
            return match sys::read(node)?.as_str() {
                "1" => Some(true),
                "0" => Some(false),
                _ => None,
            };
        }
        let result = match &mut self.switch {
            Some(switch) => switch.get(sys::SW_FRONT_PROXIMITY),
            None => Switch::open(node).and_then(|mut s| {
                let value = s.get(sys::SW_FRONT_PROXIMITY);
                self.switch = Some(s);
                value
            }),
        };
        match result {
            Ok(value) => {
                self.switch_warned = false;
                Some(value)
            }
            Err(err) => {
                self.switch = None;
                if !std::mem::replace(&mut self.switch_warned, true) {
                    log(&format!("cannot read {}: {err}", node.display()));
                }
                None
            }
        }
    }

    // ---- light

    fn read_lux(&mut self, scale: f64) -> Option<f64> {
        let dev = self.light_dev.as_ref()?;
        let value = if dev.join(LIGHT_ATTRS[0]).exists() {
            sys::read_number(&dev.join(LIGHT_ATTRS[0]))?
        } else {
            let counts = sys::read_number(&dev.join(LIGHT_ATTRS[1])).filter(|c| *c >= 0.0)?;
            self.counts = Some(counts);
            let per_count = sys::read_number(&dev.join("in_illuminance_scale"))
                .filter(|s| *s > 0.0)
                .unwrap_or(1.0);
            counts * per_count
        };
        Some(value * scale).filter(|lux| *lux >= 0.0)
    }

    fn step_light(&mut self, now: f64) {
        if self.light_dev.is_none() {
            return;
        }
        // Out of self, so the other fields stay free to use.
        let Some(mut auto) = self.auto.take() else {
            return;
        };
        self.light_pass(&mut auto, now);
        self.auto = Some(auto);
    }

    fn light_pass(&mut self, auto: &mut Auto, now: f64) {
        if now - self.read_at >= self.period(&auto.cfg) {
            self.read_at = now;
            if let Some(lux) = self.read_lux(auto.cfg.scale) {
                // Some sensors read 0 until their first conversion.
                if lux == 0.0 && self.lux.is_none() && self.start_wait > 0 {
                    self.start_wait -= 1;
                } else {
                    self.lux = Some(lux);
                    self.lux_at = now;
                    self.report = Some(light::report(self.report, lux));
                    auto.response.feed(now, lux_to_x(lux));
                }
            }
        }
        let mut text = format!(
            "raw {:.2}\nreport {}\nauto {}\nscale {:.2}\nlearned {}\n",
            self.lux.unwrap_or(0.0),
            self.report
                .map_or_else(|| "0".to_string(), |v| format!("{v:.1}")),
            on_off(auto.cfg.auto),
            auto.cfg.scale,
            auto.curve.user.len()
        );
        if let Some(counts) = self.counts {
            text.push_str(&format!("counts {}\n", counts as i64));
        }
        self.out("als.state", text);
        if let Some(learner) = &mut self.learner {
            if learner.reset_requested(&mut auto.curve) {
                auto.snap();
                self.level_out = None;
            }
        }
        // No level without a fresh value: tsx-idled then uses the schedule.
        if !auto.cfg.auto || now - self.lux_at > DEAD_S {
            return;
        }
        let mut learned = false;
        if let (Some(learner), Some(held), true) =
            (&mut self.learner, auto.response.held, auto.cfg.learn)
        {
            let lit = sys::read(&self.paths.idled)
                .is_some_and(|s| s.split_whitespace().next() == Some("on"));
            if learner.poll(&mut auto.curve, now, held, lit, auto.response.live) {
                learned = true;
                auto.snap();
                self.level_out = None;
                log(&format!(
                    "learned a point: {} at {:.1} lux",
                    auto.level.unwrap_or(0),
                    light::x_to_lux(held)
                ));
            }
        }
        let Some(level) = auto.tick() else {
            return;
        };
        if (self.level_out != Some(level) || now - self.level_at >= HEARTBEAT_S)
            && sys::write_atomic(&self.paths.run.join("als-level"), &format!("{level}\n"))
        {
            self.level_out = Some(level);
            self.level_at = now;
        }
        if learned {
            if let Some(learner) = &mut self.learner {
                learner.release();
            }
        }
    }

    // ---- crosstalk of a time-of-flight sensor

    /// The kept value of --calibrate-proximity, one file per sensor name.
    fn crosstalk_file(&self, dev: &Path) -> PathBuf {
        let name = sys::read(&dev.join("name")).unwrap_or_default();
        let name: String = name
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_')
            .collect();
        self.paths.state.join(format!("{name}-crosstalk"))
    }

    /// The sensor loses the value at each boot.
    fn apply_crosstalk(&self, dev: &Path) {
        let attr = dev.join("in_distance_crosstalk");
        let Some(kept) = sys::read(&self.crosstalk_file(dev)).filter(|v| !v.is_empty()) else {
            return;
        };
        if !attr.exists() {
            return;
        }
        if kept.parse::<u64>().is_err() {
            log("ignoring the kept crosstalk value: not a number");
        } else if sys::write_attr(&attr, &format!("{kept}\n")) {
            log(&format!("proximity crosstalk {kept}"));
        }
    }

    /// Measure the crosstalk with no target in front, keep and apply it.
    pub fn calibrate(&mut self) -> u8 {
        self.detect();
        let Some(PresenceDev::Distance(dev)) = &self.presence_dev else {
            log("no distance sensor with crosstalk support");
            return 1;
        };
        let attr = dev.join("in_distance_crosstalk");
        if !attr.exists() || !sys::write_attr(&dev.join("in_distance_crosstalk_calibrate"), "0\n") {
            log("no distance sensor with crosstalk support");
            return 1;
        }
        let Some(value) = sys::read(&attr).filter(|v| v.parse::<u64>().is_ok()) else {
            log("no crosstalk value after the calibration");
            return 1;
        };
        let _ = fs::create_dir_all(&self.paths.state);
        if !sys::write_atomic(&self.crosstalk_file(dev), &format!("{value}\n")) {
            return 1;
        }
        println!("{value}");
        0
    }

    // ---- entry points

    pub fn probe(&mut self) -> u8 {
        let complete = self.detect();
        // A named device that is not there yet counts: the daemon waits.
        u8::from(!self.found() && complete)
    }

    /// The parts in the hardware, for the tool that writes hw.conf. It does
    /// not read hw.conf.
    pub fn parts(&mut self) -> u8 {
        let board = self.paths.board_conf();
        let presence = if self.find_distance(&board).is_some() {
            "yes"
        } else if self.find_motion(&board).is_some() {
            "pir"
        } else {
            "no"
        };
        let name = conf::text(&board, "ALS_IIO_NAME");
        let light = sys::find_iio(&self.paths.iio, name, &LIGHT_ATTRS).is_some();
        println!(
            "PRESENCE={presence}\nLIGHT={}",
            if light { "yes" } else { "no" }
        );
        0
    }

    /// The level of the curve, with the learned points, at each lux value.
    pub fn levels(&mut self, lux: &[&str]) -> u8 {
        let Ok(lux) = lux
            .iter()
            .map(|v| v.parse::<f64>())
            .collect::<Result<Vec<_>, _>>()
        else {
            log("--levels needs lux values");
            return 2;
        };
        let board = self.paths.board_conf();
        let panel = Paths::read_conf(&self.paths.sensors_conf);
        let unit = Paths::read_conf(&self.paths.unit_conf);
        let cfg = settings::light(&panel, &board, &unit, self.device_max());
        let mut auto = Auto::new(cfg, None);
        if let Some(text) = sys::read(&self.paths.learn).filter(|_| auto.cfg.learn) {
            let (points, _) = learn::load(&text, auto.curve.lmax, auto.cfg.scale);
            auto.curve.set_user_points(points);
        }
        for v in lux {
            println!("{v} {:.3}", auto.curve.level_at(lux_to_x(v)));
        }
        0
    }

    fn device_max(&self) -> Option<i64> {
        sys::entries(&self.paths.backlight, "")
            .iter()
            .find_map(|d| sys::read_number(&d.join("max_brightness")))
            .map(|v| v as i64)
            .filter(|v| *v > 0)
    }

    fn now(&self) -> f64 {
        self.start.elapsed().as_secs_f64()
    }

    pub fn run(&mut self) -> u8 {
        let tick = Duration::from_secs_f64(var_number("TSX_SENSORS_TICK", 0.2).clamp(0.01, 5.0));
        let rescan_s = var_number("TSX_SENSORS_RESCAN_S", 10.0);
        let _ = fs::create_dir_all(&self.paths.run);
        sys::catch_signals();
        let mut complete = self.detect();
        self.describe();
        let ready = self.paths.run.join("sensors.ready");
        if !self.found() && complete {
            log("no sensor here, nothing to do");
            sys::write_atomic(&ready, "\n");
            return 0;
        }
        self.load_settings();
        let mut first = true;
        while !sys::STOP.load(Ordering::SeqCst) {
            let begin = Instant::now();
            let now = self.now();
            let mut reload = sys::RELOAD.swap(false, Ordering::SeqCst);
            if !complete && now - self.rescan_at >= rescan_s {
                self.rescan_at = now;
                let before = (self.presence_dev.is_some(), self.light_dev.is_some());
                complete = self.detect();
                if before != (self.presence_dev.is_some(), self.light_dev.is_some()) {
                    self.describe();
                    reload = true;
                }
            }
            if reload {
                self.load_settings();
            }
            self.step_presence(now);
            self.step_light(now);
            if std::mem::take(&mut first) {
                sys::write_atomic(&ready, "\n");
            }
            thread::sleep(tick.saturating_sub(begin.elapsed()));
        }
        // tsx-idled then uses the schedule at once.
        let _ = fs::remove_file(self.paths.run.join("als-level"));
        0
    }
}

fn on_off(value: bool) -> &'static str {
    if value {
        "on"
    } else {
        "off"
    }
}

/// The distance in mm, or None for no valid target. A read error means that.
fn read_distance_mm(dev: &Path) -> Option<i64> {
    let raw = sys::read_number(&dev.join(DISTANCE_ATTR))?;
    let mm = match sys::read_number(&dev.join("in_distance_scale")) {
        Some(scale) if scale != 0.0 => raw * scale * 1000.0,
        _ => raw,
    };
    (mm > 0.0).then(|| mm.round() as i64)
}

/// The path that a touch uses in tsx-idled.
fn wake_screen() {
    let bin = var("TSX_BLANK", "tsx-blank");
    let child = Command::new(bin)
        .arg("off")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn();
    match child {
        Ok(mut child) => {
            for _ in 0..300 {
                if !matches!(child.try_wait(), Ok(None)) {
                    return;
                }
                thread::sleep(Duration::from_millis(10));
            }
            let _ = child.kill();
            let _ = child.wait();
            log("cannot wake the screen: tsx-blank does not end");
        }
        Err(err) => log(&format!("cannot wake the screen: {err}")),
    }
}
