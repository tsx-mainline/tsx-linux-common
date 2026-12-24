// SPDX-License-Identifier: GPL-2.0-or-later
//! Files, sysfs devices and the two calls of the C library that the standard
//! library does not have.

use std::fs;
use std::io::{self, Read, Write};
use std::os::fd::AsRawFd;
use std::os::raw::{c_int, c_void};
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};

pub fn log(msg: &str) {
    let _ = writeln!(io::stderr(), "tsx-sensors: {msg}");
}

/// The content of a file without the white space at the ends.
pub fn read(path: &Path) -> Option<String> {
    let bytes = fs::read(path).ok()?;
    Some(String::from_utf8_lossy(&bytes).trim().to_string())
}

/// The first number of a file.
pub fn read_number(path: &Path) -> Option<f64> {
    let val: f64 = read(path)?.split_whitespace().next()?.parse().ok()?;
    val.is_finite().then_some(val)
}

/// Write a small file in one step, so a reader never sees half of it.
pub fn write_atomic(path: &Path, text: &str) -> bool {
    let mut tmp = path.as_os_str().to_owned();
    tmp.push(format!(".tmp.{}", std::process::id()));
    let tmp = PathBuf::from(tmp);
    let done = fs::write(&tmp, text)
        .and_then(|()| fs::set_permissions(&tmp, fs::Permissions::from_mode(0o644)))
        .and_then(|()| fs::rename(&tmp, path));
    if let Err(err) = &done {
        log(&format!("cannot write {}: {err}", path.display()));
        let _ = fs::remove_file(&tmp);
    }
    done.is_ok()
}

/// Write to a sysfs attribute (no temporary file).
pub fn write_attr(path: &Path, text: &str) -> bool {
    let done = fs::write(path, text);
    if let Err(err) = &done {
        log(&format!("cannot write {}: {err}", path.display()));
    }
    done.is_ok()
}

/// The entries of a folder whose names start with `prefix`, sorted.
pub fn entries(dir: &Path, prefix: &str) -> Vec<PathBuf> {
    let mut out: Vec<PathBuf> = fs::read_dir(dir)
        .into_iter()
        .flatten()
        .filter_map(|e| e.ok())
        .filter(|e| e.file_name().to_string_lossy().starts_with(prefix))
        .map(|e| e.path())
        .collect();
    out.sort();
    out
}

/// The first IIO device with one of the attributes. A `name` that is not
/// empty selects the device with that name.
pub fn find_iio(dir: &Path, name: &str, attrs: &[&str]) -> Option<PathBuf> {
    entries(dir, "iio:device").into_iter().find(|dev| {
        (name.is_empty() || read(&dev.join("name")).as_deref() == Some(name))
            && attrs.iter().any(|a| dev.join(a).exists())
    })
}

/// The switch code of a front proximity sensor (linux/input-event-codes.h).
pub const SW_FRONT_PROXIMITY: u32 = 11;

/// The event node of the first input device with the switch
/// SW_FRONT_PROXIMITY. A `name` that is not empty selects the device.
pub fn find_switch(sys_input: &Path, dev_input: &Path, name: &str) -> Option<PathBuf> {
    entries(sys_input, "input").into_iter().find_map(|path| {
        if !name.is_empty() && read(&path.join("name")).as_deref() != Some(name) {
            return None;
        }
        // A list of hex words. The last word holds the bits from 0.
        let caps = read(&path.join("capabilities/sw"))?;
        let low = u64::from_str_radix(caps.split_whitespace().last()?, 16).ok()?;
        if low & (1 << SW_FRONT_PROXIMITY) == 0 {
            return None;
        }
        let event = entries(&path, "event").into_iter().next()?;
        Some(dev_input.join(event.file_name()?))
    })
}

#[cfg(target_env = "musl")]
type IoctlRequest = c_int;
#[cfg(not(target_env = "musl"))]
type IoctlRequest = std::os::raw::c_ulong;

extern "C" {
    fn ioctl(fd: c_int, request: IoctlRequest, ...) -> c_int;
    fn signal(signum: c_int, handler: usize) -> usize;
}

/// An open event node. The daemon asks for the state of the switch and does
/// not wait for events, because another program can grab the device.
pub struct Switch {
    file: fs::File,
}

impl Switch {
    pub fn open(node: &Path) -> io::Result<Self> {
        const O_NONBLOCK: i32 = 0o4000;
        let file = fs::OpenOptions::new()
            .read(true)
            .custom_flags(O_NONBLOCK)
            .open(node)?;
        Ok(Switch { file })
    }

    pub fn get(&mut self, code: u32) -> io::Result<bool> {
        let mut queued = [0u8; 4096];
        while matches!(self.file.read(&mut queued), Ok(n) if n > 0) {}
        let mut bits = [0u8; 8];
        // EVIOCGSW(len) is _IOR('E', 0x1b, len).
        let request: u32 = (2 << 30) | ((bits.len() as u32) << 16) | (0x45 << 8) | 0x1b;
        // SAFETY: the request says that the kernel writes at most bits.len()
        // bytes, and bits lives until the call returns.
        let rc = unsafe {
            ioctl(
                self.file.as_raw_fd(),
                request as IoctlRequest,
                bits.as_mut_ptr().cast::<c_void>(),
            )
        };
        if rc < 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(bits[(code / 8) as usize] & (1 << (code % 8)) != 0)
    }
}

pub static RELOAD: AtomicBool = AtomicBool::new(false);
pub static STOP: AtomicBool = AtomicBool::new(false);

extern "C" fn on_signal(signum: c_int) {
    // Only an atomic store: it is safe in a signal handler.
    if signum == 1 {
        RELOAD.store(true, Ordering::SeqCst);
    } else {
        STOP.store(true, Ordering::SeqCst);
    }
}

/// SIGHUP sets RELOAD. SIGINT and SIGTERM set STOP.
pub fn catch_signals() {
    let handler = on_signal as extern "C" fn(c_int) as usize;
    for signum in [1, 2, 15] {
        // SAFETY: the handler does only atomic stores.
        unsafe { signal(signum, handler) };
    }
}
