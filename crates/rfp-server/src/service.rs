//! Running as a Windows service (Krenaktron fork, step 5 of the network search): it starts with Windows, before anyone
//! signs in, and Windows starts it again if it stops. `install` and `uninstall` go through `sc.exe`, the tool Windows
//! itself has for that; the service is the same program started with `service`.
#![cfg(windows)]

use std::ffi::c_void;
use std::process::Command;
use std::sync::OnceLock;

use windows::Win32::Foundation::{ERROR_CALL_NOT_IMPLEMENTED, HANDLE, NO_ERROR};
use windows::Win32::System::Console::{STD_ERROR_HANDLE, STD_OUTPUT_HANDLE, SetStdHandle};
use windows::Win32::System::Services::{
    RegisterServiceCtrlHandlerExW, SERVICE_ACCEPT_SHUTDOWN, SERVICE_ACCEPT_STOP, SERVICE_CONTROL_INTERROGATE,
    SERVICE_CONTROL_SHUTDOWN, SERVICE_CONTROL_STOP, SERVICE_RUNNING, SERVICE_STATUS, SERVICE_STATUS_CURRENT_STATE,
    SERVICE_STATUS_HANDLE, SERVICE_STOPPED, SERVICE_TABLE_ENTRYW, SERVICE_WIN32_OWN_PROCESS, SetServiceStatus,
    StartServiceCtrlDispatcherW,
};
use windows::core::{PWSTR, w};

pub const NAME: &str = "RustFilesPlusServer";
const LOG_LIMIT: u64 = 1 << 20;

// The handle is a pointer, which a static cannot hold: kept as its number.
static STATUS: OnceLock<usize> = OnceLock::new();
static RUN: OnceLock<fn()> = OnceLock::new();

fn sc(args: &[&str]) -> bool {
    // no window: the installer runs without a terminal
    use std::os::windows::process::CommandExt;
    match Command::new("sc.exe").args(args).creation_flags(0x0800_0000).output() {
        Ok(s) => s.status.success(),
        Err(e) => {
            eprintln!("sc.exe: {e}");
            false
        }
    }
}

/// Installs the service for this program where it is now (start with Windows, as Local System, restarted after a failure)
/// and starts it. Run as administrator.
pub fn install() -> bool {
    match std::env::current_exe() {
        Ok(exe) => install_at(&exe),
        Err(e) => {
            eprintln!("{e}");
            false
        }
    }
}

/// The same for the program at `exe` (the installer's copy in Program Files).
pub fn install_at(exe: &std::path::Path) -> bool {
    let bin = format!("\"{}\" service", exe.display());
    if !sc(&["create", NAME, "binPath=", &bin, "start=", "auto", "DisplayName=", "RustFilesPlus Server"]) {
        return false;
    }
    sc(&["description", NAME, "RustFilesPlus: instant search of the NTFS disks for the Macs of this network. Only reads the disks."]);
    sc(&["failure", NAME, "reset=", "86400", "actions=", "restart/10000/restart/30000/restart/60000"]);
    sc(&["start", NAME])
}

/// Stops and removes the service, and deletes its data folder (certificate, pairing token, keep-awake choice, log): every
/// Mac paired with it can no longer ask anything, and nothing of the server is left on this computer. Installed again, it
/// makes a new token, and a Mac pairs again by itself through a share.
/// Stops and removes the service only, its data kept (an update: the Macs stay paired).
pub fn remove_service() -> bool {
    sc(&["stop", NAME]);
    let removed = sc(&["delete", NAME]);
    // Windows lets go of a deleted service once it stopped: a moment, so the new one can take its name
    for _ in 0..20 {
        if !sc(&["query", NAME]) {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(250));
    }
    removed
}

/// Removes the service. `erase_data`: the data folder goes too (settings, pairings, kept indexes); otherwise it stays,
/// so installing again finds everything as it was (owner, 2026-12-18: the user's settings are not ephemeral).
pub fn uninstall(data: &std::path::Path, erase_data: bool) -> bool {
    sc(&["stop", NAME]);
    let removed = sc(&["delete", NAME]);
    // the service is gone or going: a moment for it to let go of its log
    std::thread::sleep(std::time::Duration::from_secs(2));
    if !erase_data {
        eprintln!("{} kept (settings, pairings, indexes)", data.display());
        return removed;
    }
    match std::fs::remove_dir_all(data) {
        Ok(()) => eprintln!("{} deleted", data.display()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => eprintln!("{}: {e}", data.display()),
    }
    removed
}

fn report(state: SERVICE_STATUS_CURRENT_STATE, exit: u32) {
    let Some(h) = STATUS.get() else { return };
    let status = SERVICE_STATUS {
        dwServiceType: SERVICE_WIN32_OWN_PROCESS,
        dwCurrentState: state,
        dwControlsAccepted: if state == SERVICE_RUNNING { SERVICE_ACCEPT_STOP | SERVICE_ACCEPT_SHUTDOWN } else { 0 },
        dwWin32ExitCode: exit,
        ..Default::default()
    };
    unsafe {
        let _ = SetServiceStatus(SERVICE_STATUS_HANDLE(*h as *mut c_void), &status);
    }
}

unsafe extern "system" fn handler(control: u32, _kind: u32, _data: *mut c_void, _context: *mut c_void) -> u32 {
    match control {
        // Nothing to save: the server only reads. Reporting "stopped" and leaving is all a stop needs.
        SERVICE_CONTROL_STOP | SERVICE_CONTROL_SHUTDOWN => {
            eprintln!("rfp-server: stopped by Windows");
            report(SERVICE_STOPPED, 0);
            std::process::exit(0)
        }
        SERVICE_CONTROL_INTERROGATE => NO_ERROR.0,
        _ => ERROR_CALL_NOT_IMPLEMENTED.0,
    }
}

unsafe extern "system" fn service_main(_argc: u32, _argv: *mut PWSTR) {
    let h = match unsafe { RegisterServiceCtrlHandlerExW(w!("RustFilesPlusServer"), Some(handler), None) } {
        Ok(h) => h,
        Err(e) => {
            eprintln!("rfp-server: {e}");
            return;
        }
    };
    let _ = STATUS.set(h.0 as usize);
    report(SERVICE_RUNNING, 0);
    if let Some(run) = RUN.get() {
        run(); // serves until Windows stops the service
    }
    report(SERVICE_STOPPED, 1);
}

/// Sends what the server prints to `server.log` in the data folder: a service has no window. The log starts over when it
/// passes 1 MB.
fn log_to(dir: &std::path::Path) {
    use std::os::windows::io::AsRawHandle;
    let _ = std::fs::create_dir_all(dir);
    let path = dir.join("server.log");
    let big = std::fs::metadata(&path).map(|m| m.len() > LOG_LIMIT).unwrap_or(false);
    let file = std::fs::OpenOptions::new().create(true).append(!big).write(true).truncate(big).open(&path);
    if let Ok(file) = file {
        let handle = HANDLE(file.as_raw_handle());
        unsafe {
            let _ = SetStdHandle(STD_ERROR_HANDLE, handle);
            let _ = SetStdHandle(STD_OUTPUT_HANDLE, handle);
        }
        std::mem::forget(file); // stays open for the life of the service
    }
}

/// Started by Windows as the service: hands the thread to the service manager, which calls `run`.
pub fn run_as_service(data: &std::path::Path, run: fn()) {
    log_to(data);
    eprintln!("rfp-server {}: service starting", env!("CARGO_PKG_VERSION"));
    let _ = RUN.set(run);
    let mut name: Vec<u16> = NAME.encode_utf16().chain([0]).collect();
    let table = [
        SERVICE_TABLE_ENTRYW { lpServiceName: PWSTR(name.as_mut_ptr()), lpServiceProc: Some(service_main) },
        SERVICE_TABLE_ENTRYW::default(),
    ];
    if let Err(e) = unsafe { StartServiceCtrlDispatcherW(table.as_ptr()) } {
        eprintln!("rfp-server: not started by the service manager ({e}); use `rfp-server serve` in a window");
        std::process::exit(1)
    }
}
