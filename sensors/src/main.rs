// SPDX-License-Identifier: GPL-2.0-or-later
//! tsx-sensors: the light sensor to the backlight level, and presence.
//! See docs/sensors.md.

mod conf;
mod daemon;
mod learn;
mod light;
mod presence;
mod settings;
mod sys;

use std::env;
use std::process::ExitCode;

const USAGE: &str =
    "usage: tsx-sensors [--probe | --parts | --calibrate-proximity | --levels LUX...]";

fn main() -> ExitCode {
    let args: Vec<String> = env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let mut daemon = daemon::Daemon::new();
    ExitCode::from(match args.as_slice() {
        [] => daemon.run(),
        ["--probe"] => daemon.probe(),
        ["--parts"] => daemon.parts(),
        ["--calibrate-proximity"] => daemon.calibrate(),
        ["--levels", lux @ ..] if !lux.is_empty() => daemon.levels(lux),
        _ => {
            eprintln!("{USAGE}");
            2
        }
    })
}
