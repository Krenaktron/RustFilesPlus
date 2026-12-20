//! The installer for people (Krenaktron fork): RustFilesPlus Server opened with a double click, without a terminal. It asks
//! Windows for administrator permission, then goes step by step in Windows' own message boxes (their buttons in Windows'
//! language; the texts in the language Windows is shown in, the 48 of the Mac app, English otherwise):
//! 1. what it does and what it never does, 2. installed (or updated) and running, the Firewall open to the local network
//! only, 3. the disks and how to share them, 4. what to do on the Mac. Run again when installed, it offers to update or to
//! uninstall. Every step is also a command (`install-all`, `uninstall-all`, `status`), the same code, for tests and help.
#![cfg(windows)]

use std::collections::HashMap;
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::Command;

use windows::Win32::UI::Shell::{IsUserAnAdmin, ShellExecuteW};
use windows::Win32::UI::WindowsAndMessaging::{
    IDNO, IDOK, IDYES, MB_ICONERROR, MB_ICONINFORMATION, MB_ICONWARNING, MB_OK, MB_OKCANCEL, MB_SETFOREGROUND,
    MB_YESNOCANCEL, MESSAGEBOX_RESULT, MESSAGEBOX_STYLE, MessageBoxW, SW_SHOWNORMAL,
};
use windows::core::{HSTRING, PCWSTR, w};

use crate::service;

/// The Firewall rule's name (one rule, for the installed program only).
const RULE: &str = "RustFilesPlus Server";
/// Rules an earlier, hand-made setup may have left (removed so only one stays).
const OLD_RULES: [&str; 2] = ["RustFilesPlus Server (rede local)", "RustFilesPlus-Server-In"];
const NO_WINDOW: u32 = 0x0800_0000;

/// The texts, by language: `setup-texts.json` (English and the Mac app's languages).
fn texts() -> HashMap<String, String> {
    let all: HashMap<String, HashMap<String, String>> = serde_json::from_str(include_str!("setup-texts.json")).unwrap_or_default();
    let mut t = all.get("en").cloned().unwrap_or_default();
    if let Some(mine) = language().and_then(|l| all.get(&l)) {
        t.extend(mine.clone());
    }
    t
}

/// The language Windows is shown in, as the Mac app names its languages ("pt-BR", "zh-Hans", "es-419"…).
pub(crate) fn language() -> Option<String> {
    use windows::Win32::Globalization::{GetUserPreferredUILanguages, MUI_LANGUAGE_NAME};
    let mut count = 0u32;
    let mut len = 0u32;
    unsafe { GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, &mut count, None, &mut len).ok()? };
    let mut buf = vec![0u16; len as usize];
    unsafe { GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, &mut count, Some(windows::core::PWSTR(buf.as_mut_ptr())), &mut len).ok()? };
    let first = String::from_utf16_lossy(&buf[..buf.iter().position(|&c| c == 0).unwrap_or(0)]);
    let all: HashMap<String, serde_json::Value> = serde_json::from_str(include_str!("setup-texts.json")).ok()?;
    let (lang, region) = first.split_once('-').map(|(a, b)| (a.to_string(), b.to_string())).unwrap_or((first.clone(), String::new()));
    let candidates = match lang.as_str() {
        "zh" if ["TW", "HK", "MO", "Hant"].iter().any(|r| region.contains(r)) => vec!["zh-Hant".to_string()],
        "zh" => vec!["zh-Hans".to_string()],
        "pt" if region == "PT" => vec!["pt-PT".to_string()],
        "pt" => vec!["pt-BR".to_string()],
        "es" if region == "ES" || region.is_empty() => vec!["es".to_string()],
        "es" => vec!["es-419".to_string(), "es".to_string()],
        "en" if region == "GB" => vec!["en-GB".to_string()],
        "nn" | "no" => vec!["nb".to_string()],
        "tl" => vec!["fil".to_string()],
        _ => vec![first.clone(), lang.clone()],
    };
    candidates.into_iter().find(|c| all.contains_key(c))
}

fn say(t: &HashMap<String, String>, key: &str, fill: &[(&str, &str)]) -> String {
    let mut s = t.get(key).cloned().unwrap_or_else(|| key.to_string());
    for (k, v) in fill {
        s = s.replace(&format!("{{{k}}}"), v);
    }
    s
}

fn ask(t: &HashMap<String, String>, text: &str, style: MESSAGEBOX_STYLE) -> MESSAGEBOX_RESULT {
    let title = HSTRING::from(say(t, "title", &[]));
    unsafe { MessageBoxW(None, &HSTRING::from(text), &title, style | MB_SETFOREGROUND) }
}

/// A command run without a window; its output, and whether it ended well.
fn quiet(program: &str, args: &[&str]) -> (bool, String) {
    match Command::new(program).args(args).creation_flags(NO_WINDOW).output() {
        Ok(o) => (o.status.success(), String::from_utf8_lossy(&o.stdout).to_string()),
        Err(e) => (false, e.to_string()),
    }
}

/// Where the installed program lives: `C:\Program Files\RustFilesPlus Server\rfp-server.exe`.
pub fn installed_exe() -> PathBuf {
    let base = std::env::var_os("ProgramFiles").map(PathBuf::from).unwrap_or_else(|| PathBuf::from(r"C:\Program Files"));
    base.join("RustFilesPlus Server").join("rfp-server.exe")
}

pub fn is_installed() -> bool {
    quiet("sc.exe", &["query", service::NAME]).0
}

/// The service is running now.
pub fn is_running() -> bool {
    let (ok, out) = quiet("sc.exe", &["query", service::NAME]);
    ok && out.contains("RUNNING")
}

/// Every paired Mac loses access: a new pairing token, and the service restarted with it. A Mac pairs again by itself with
/// a right click on one of this PC's shares.
pub fn new_pairing(data: &Path) -> Result<(), String> {
    let mut t = [0u8; 32];
    ring::rand::SecureRandom::fill(&ring::rand::SystemRandom::new(), &mut t).map_err(|_| "no random numbers".to_string())?;
    let token: String = t.iter().map(|b| format!("{b:02x}")).collect();
    crate::kept::write(&data.join("pairing.token"), token.as_bytes()).map_err(|e| e.to_string())?;
    quiet("sc.exe", &["stop", service::NAME]);
    for _ in 0..20 {
        if !is_running() {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(250));
    }
    quiet("sc.exe", &["start", service::NAME]);
    Ok(())
}

/// Installs or updates: the program copied to Program Files, the service (starts with Windows, restarted after a failure),
/// the Firewall rule for that program, TCP 47800, private networks and the local subnet only. The data folder (pairing,
/// kept indexes) stays, so an update keeps the Macs paired.
pub fn install_all() -> Result<(), String> {
    install_steps(&|_| {})
}

/// The same, saying which step it is at (0 the program, 1 the Firewall, 2 the service, 3 Installed apps and the Start menu,
/// 4 done): the installer's window marks them as they end.
pub fn install_steps(step: &dyn Fn(usize)) -> Result<(), String> {
    step(0);
    let me = std::env::current_exe().map_err(|e| e.to_string())?;
    let target = installed_exe();
    if is_installed() {
        service::remove_service();
    }
    if let Some(dir) = target.parent() {
        std::fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    }
    if !same_file(&me, &target) {
        // the old program may still be letting go of its file for a moment after the service stopped
        let mut copied = Err(String::new());
        for _ in 0..10 {
            copied = std::fs::copy(&me, &target).map(|_| ()).map_err(|e| format!("{}: {e}", target.display()));
            if copied.is_ok() {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(500));
        }
        copied?;
    }
    step(1);
    for name in std::iter::once(RULE).chain(OLD_RULES) {
        quiet("netsh", &["advfirewall", "firewall", "delete", "rule", &format!("name={name}")]);
    }
    let program = format!("program={}", target.display());
    let (ok, out) = quiet(
        "netsh",
        &["advfirewall", "firewall", "add", "rule", &format!("name={RULE}"), "dir=in", "action=allow", &program, "protocol=TCP",
          "localport=47800", "profile=private", "remoteip=localsubnet", "enable=yes"],
    );
    if !ok {
        return Err(format!("Windows Firewall: {}", out.trim()));
    }
    step(2);
    if !service::install_at(&target) {
        return Err("the Windows service could not be created or started".into());
    }
    step(3);
    register_app(&target);
    start_menu(&target, true);
    step(4);
    Ok(())
}

/// Where Windows lists installed programs (Settings › Apps › Installed apps, and Control Panel's Programs).
const UNINSTALL_KEY: &str = r"HKLM\Software\Microsoft\Windows\CurrentVersion\Uninstall\RustFilesPlusServer";

/// Listed in Settings › Apps › Installed apps, with Windows' own Uninstall (which opens this program's uninstall page).
fn register_app(exe: &Path) {
    let e = exe.display().to_string();
    let size = std::fs::metadata(exe).map(|m| (m.len() / 1024).to_string()).unwrap_or_default();
    let dir = exe.parent().map(|p| p.display().to_string()).unwrap_or_default();
    let values: [(&str, &str, String); 10] = [
        ("DisplayName", "REG_SZ", "RustFilesPlus Server".into()),
        ("DisplayVersion", "REG_SZ", env!("CARGO_PKG_VERSION").into()),
        ("Publisher", "REG_SZ", "Krenaktron".into()),
        ("DisplayIcon", "REG_SZ", format!("{e},0")),
        ("InstallLocation", "REG_SZ", dir),
        ("UninstallString", "REG_SZ", format!("\"{e}\" uninstall-ui")),
        ("URLInfoAbout", "REG_SZ", "https://github.com/Krenaktron/RustFilesPlus".into()),
        ("EstimatedSize", "REG_DWORD", size),
        ("NoModify", "REG_DWORD", "1".into()),
        ("NoRepair", "REG_DWORD", "1".into()),
    ];
    for (name, kind, data) in values {
        quiet("reg", &["add", UNINSTALL_KEY, "/v", name, "/t", kind, "/d", &data, "/f"]);
    }
}

/// The Start menu's entry (for every account): it opens this installer, which offers to update or to uninstall.
fn start_menu(exe: &Path, add: bool) {
    let base = std::env::var_os("ProgramData").map(PathBuf::from).unwrap_or_else(|| PathBuf::from(r"C:\ProgramData"));
    let link = base.join(r"Microsoft\Windows\Start Menu\Programs\RustFilesPlus Server.lnk");
    // made anew every time: the Start menu notices a shortcut that went and came back, and takes its icon again (an icon
    // only changed inside the program stays the old one in its cache)
    let _ = std::fs::remove_file(&link);
    if !add {
        return;
    }
    // Windows' own shortcut maker, through PowerShell (single quotes doubled inside the paths)
    let q = |p: &Path| p.display().to_string().replace('\'', "''");
    let script = format!(
        "$s=(New-Object -ComObject WScript.Shell).CreateShortcut('{}');$s.TargetPath='{}';$s.IconLocation='{},0';$s.Description='RustFilesPlus Server';$s.Save()",
        q(&link),
        q(exe),
        q(exe)
    );
    quiet("powershell", &["-NoProfile", "-NonInteractive", "-Command", &script]);
}

fn same_file(a: &Path, b: &Path) -> bool {
    match (a.canonicalize(), b.canonicalize()) {
        (Ok(x), Ok(y)) => x == y,
        _ => false,
    }
}

/// Uninstalls: the service, the Firewall rule and the data folder (every paired Mac loses access). The program's folder
/// stays (a running program cannot delete itself); it can be deleted by hand.
/// Uninstalls: the service, the Firewall rule, the Installed apps entry, the Start menu shortcut and (when this program
/// closes) its folder. The data folder stays unless `erase_data`: a later install finds the disks kept awake, the Macs
/// paired and the indexes as they were.
pub fn uninstall_all(data: &Path, erase_data: bool) {
    service::uninstall(data, erase_data);
    for name in std::iter::once(RULE).chain(OLD_RULES) {
        quiet("netsh", &["advfirewall", "firewall", "delete", "rule", &format!("name={name}")]);
    }
    quiet("reg", &["delete", UNINSTALL_KEY, "/f"]);
    let exe = installed_exe();
    start_menu(&exe, false);
    // the program's own folder goes when this program has closed (see `finish`)
    REMOVE_FOLDER.store(true, std::sync::atomic::Ordering::Relaxed);
}

static REMOVE_FOLDER: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Called as the program ends: after an uninstall, its folder in Program Files is deleted a moment later (a running
/// program cannot delete itself; only the installer's own folder, recognised by its program inside).
pub fn finish() {
    if !REMOVE_FOLDER.load(std::sync::atomic::Ordering::Relaxed) {
        return;
    }
    if let Some(dir) = installed_exe().parent().filter(|d| d.join("rfp-server.exe").exists()) {
        let cmd = format!("ping -n 3 127.0.0.1 >nul & rmdir /s /q \"{}\"", dir.display());
        let _ = Command::new("cmd").args(["/c", &cmd]).creation_flags(NO_WINDOW | 0x0000_0008).spawn();
    }
}

/// Whether the network this PC is on is set as Public (Windows then keeps the Macs out, whatever the rule).
pub fn network_is_public() -> bool {
    let (_, out) = quiet("powershell", &["-NoProfile", "-Command", "(Get-NetConnectionProfile).NetworkCategory -join ','"]);
    out.split(',').any(|c| c.trim().eq_ignore_ascii_case("Public"))
}

/// The NTFS disks and how each is shared, one line each.
fn disk_lines(t: &HashMap<String, String>) -> String {
    let shares = crate::volumes::shares();
    let mut lines = Vec::new();
    for v in crate::volumes::ntfs_volumes() {
        let disk = if v.label.is_empty() { v.letter.clone() } else { format!("{} {}", v.letter, v.label) };
        let names: Vec<String> =
            shares.iter().filter(|s| s.place().is_some_and(|(l, _)| l.eq_ignore_ascii_case(&v.letter))).map(|s| s.name.clone()).collect();
        lines.push(if names.is_empty() {
            format!("•  {}", say(t, "disk_not_shared", &[("disk", &disk)]))
        } else {
            format!("•  {}", say(t, "disk_shared", &[("disk", &disk), ("share", &names.join(", "))]))
        });
    }
    if lines.is_empty() { say(t, "no_disks", &[]) } else { lines.join("\n") }
}

/// `status`: what the installer would say about this PC, in the terminal.
pub fn status() {
    let t = texts();
    println!("installed: {} ({})", is_installed(), installed_exe().display());
    println!("network public: {}", network_is_public());
    println!("language: {}", language().unwrap_or_else(|| "en".into()));
    println!("{}", disk_lines(&t));
}

/// The steps in plain message boxes: used only when Windows' modern dialogs cannot be loaded.
fn run_basic(data: &Path) {
    // a double click gives the program a terminal window of its own: closed at once (a program started from a terminal
    // shares that terminal and keeps it)
    {
        use windows::Win32::System::Console::{FreeConsole, GetConsoleProcessList};
        let mut ids = [0u32; 2];
        if unsafe { GetConsoleProcessList(&mut ids) } == 1 {
            let _ = unsafe { FreeConsole() };
        }
    }
    let t = texts();
    if !unsafe { IsUserAnAdmin() }.as_bool() {
        let me = std::env::current_exe().map(|p| p.display().to_string()).unwrap_or_default();
        let done = unsafe { ShellExecuteW(None, w!("runas"), &HSTRING::from(me), w!("setup"), PCWSTR::null(), SW_SHOWNORMAL) };
        // 32 or less: Windows did not start it (the permission was refused)
        if done.0 as usize <= 32 {
            ask(&t, &say(&t, "need_admin", &[]), MB_OK | MB_ICONWARNING);
        }
        return;
    }
    if is_installed() {
        match ask(&t, &say(&t, "installed_choice", &[]), MB_YESNOCANCEL | MB_ICONINFORMATION) {
            r if r == IDYES => {}
            r if r == IDNO => {
                uninstall_all(data, false);
                let folder = installed_exe().parent().map(|p| p.display().to_string()).unwrap_or_default();
                ask(&t, &say(&t, "uninstalled", &[("folder", &folder)]), MB_OK | MB_ICONINFORMATION);
                return;
            }
            _ => return,
        }
    } else if ask(&t, &say(&t, "welcome", &[]), MB_OKCANCEL | MB_ICONINFORMATION) != IDOK {
        return;
    }
    if let Err(e) = install_all() {
        ask(&t, &say(&t, "install_failed", &[("error", &e)]), MB_OK | MB_ICONERROR);
        return;
    }
    ask(&t, &say(&t, "installed_ok", &[]), MB_OK | MB_ICONINFORMATION);
    if network_is_public() {
        ask(&t, &say(&t, "network_public", &[]), MB_OK | MB_ICONWARNING);
    }
    ask(&t, &say(&t, "disks", &[("list", &disk_lines(&t))]), MB_OK | MB_ICONINFORMATION);
    let pc = std::env::var("COMPUTERNAME").unwrap_or_else(|_| "this-pc".into());
    let _ = ask(&t, &say(&t, "done", &[("pc", &pc)]), MB_OK | MB_ICONINFORMATION);
}


// ---- the installer in Windows' modern dialogs (TaskDialog): one window, a page per step, buttons that say what they do ----

const B_INSTALL: i32 = 100;
const B_UPDATE: i32 = 101;
const B_UNINSTALL: i32 = 102;
const B_CONTINUE: i32 = 103;
const B_COPY: i32 = 104;
const B_RETRY: i32 = 105;
const B_CONFIRM_UNINSTALL: i32 = 106;
const B_BACK: i32 = 107;
const B_FINISH: i32 = 108;
const B_CLOSE: i32 = 2; // IDCANCEL: the window's own close does the same

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Page {
    Welcome,
    Installed,
    Installing,
    Done1,
    Disks,
    Done,
    Failed,
    ConfirmUninstall,
    Uninstalled,
}

type TaskDialogIndirectFn = unsafe extern "system" fn(
    *const windows::Win32::UI::Controls::TASKDIALOGCONFIG,
    *mut i32,
    *mut i32,
    *mut windows::core::BOOL,
) -> windows::core::HRESULT;

struct Wizard {
    t: HashMap<String, String>,
    data: PathBuf,
    pc: String,
    page: Page,
    // every text, button list and page given to Windows lives as long as the wizard
    keep: Vec<HSTRING>,
    buttons: Vec<Vec<windows::Win32::UI::Controls::TASKDIALOG_BUTTON>>,
    pages: Vec<Box<windows::Win32::UI::Controls::TASKDIALOGCONFIG>>,
    started: bool,
    outcome: std::sync::Arc<std::sync::Mutex<Option<Result<(), String>>>>,
}

/// A text's first paragraph as the page's title, the rest as its body ("Step 1 of 3 — Installed.\n\nIt is running…").
fn split(text: &str) -> (String, String) {
    match text.split_once("\n\n") {
        Some((a, b)) => (a.trim_end_matches(['.', '。', ':', '：']).to_string(), b.to_string()),
        None => (text.to_string(), String::new()),
    }
}

/// "Yes: update or repair it (paired Macs keep working)." → "Update or repair it\nPaired Macs keep working": a command
/// link's text and the note under it, from the installed page's lines.
fn command_link(line: &str) -> String {
    let after = line.split_once([':', '：']).map(|(_, b)| b.trim()).unwrap_or(line).trim_end_matches(['.', '。']);
    let (label, note) = match after.find(['(', '（']) {
        Some(i) => (after[..i].trim(), after[i..].trim_matches(['(', ')', '（', '）', ' '])),
        None => (after, ""),
    };
    let cap = |s: &str| {
        let mut c = s.chars();
        c.next().map(|f| f.to_uppercase().collect::<String>() + c.as_str()).unwrap_or_default()
    };
    if note.is_empty() { cap(label) } else { format!("{}\n{}", cap(label), cap(note)) }
}

impl Wizard {
    fn s(&mut self, text: &str) -> PCWSTR {
        let h = HSTRING::from(text);
        let p = PCWSTR(h.as_ptr());
        self.keep.push(h);
        p
    }

    fn page_config(&mut self, page: Page) -> *const windows::Win32::UI::Controls::TASKDIALOGCONFIG {
        use windows::Win32::UI::Controls::*;
        let t = self.t.clone();
        let tx = |k: &str, fill: &[(&str, &str)]| say(&t, k, fill);
        let mut flags = TDF_ALLOW_DIALOG_CANCELLATION | TDF_POSITION_RELATIVE_TO_WINDOW;
        let mut icon = TD_INFORMATION_ICON;
        let mut footer = String::new();
        let buttons: Vec<(i32, String)>;
        let mut default = 0;
        let (title, body) = match page {
            Page::Welcome => {
                icon = TD_SHIELD_ICON;
                buttons = vec![(B_INSTALL, tx("btn_install", &[])), (B_CLOSE, tx("btn_cancel", &[]))];
                default = B_INSTALL;
                split(&tx("welcome", &[]))
            }
            Page::Installed => {
                flags |= TDF_USE_COMMAND_LINKS;
                let text = tx("installed_choice", &[]);
                let (title, rest) = split(&text);
                let lines: Vec<&str> = rest.lines().collect();
                buttons = vec![
                    (B_UPDATE, command_link(lines.first().copied().unwrap_or_default())),
                    (B_UNINSTALL, command_link(lines.get(1).copied().unwrap_or_default())),
                    (B_CLOSE, tx("btn_close", &[])),
                ];
                default = B_UPDATE;
                (title, String::new())
            }
            Page::Installing => {
                flags = TDF_SHOW_MARQUEE_PROGRESS_BAR | TDF_CALLBACK_TIMER | TDF_POSITION_RELATIVE_TO_WINDOW;
                buttons = vec![(B_CONTINUE, tx("btn_continue", &[]))];
                (tx("installing", &[]), String::new())
            }
            Page::Done1 => {
                buttons = vec![(B_CONTINUE, tx("btn_continue", &[]))];
                default = B_CONTINUE;
                split(&tx("installed_ok", &[]))
            }
            Page::Disks => {
                buttons = vec![(B_CONTINUE, tx("btn_continue", &[]))];
                default = B_CONTINUE;
                if network_is_public() {
                    footer = tx("network_public", &[]);
                }
                split(&tx("disks", &[("list", &disk_lines(&t))]))
            }
            Page::Done => {
                buttons = vec![(B_COPY, tx("btn_copy", &[])), (B_FINISH, tx("btn_finish", &[]))];
                default = B_FINISH;
                split(&tx("done", &[("pc", &self.pc.clone())]))
            }
            Page::Failed => {
                icon = TD_ERROR_ICON;
                let e = self.outcome.lock().ok().and_then(|o| o.clone()).and_then(|r| r.err()).unwrap_or_default();
                buttons = vec![(B_RETRY, tx("btn_retry", &[])), (B_CLOSE, tx("btn_close", &[]))];
                default = B_RETRY;
                split(&tx("install_failed", &[("error", &e)]))
            }
            Page::ConfirmUninstall => {
                icon = TD_WARNING_ICON;
                buttons = vec![(B_CONFIRM_UNINSTALL, tx("btn_uninstall", &[])), (B_BACK, tx("btn_back", &[]))];
                default = B_BACK;
                split(&tx("uninstall_confirm", &[]))
            }
            Page::Uninstalled => {
                let folder = installed_exe().parent().map(|p| p.display().to_string()).unwrap_or_default();
                buttons = vec![(B_CLOSE, tx("btn_close", &[]))];
                split(&tx("uninstalled", &[("folder", &folder)]))
            }
        };
        let mut list = Vec::new();
        for (id, text) in &buttons {
            let p = self.s(text);
            list.push(TASKDIALOG_BUTTON { nButtonID: *id, pszButtonText: p });
        }
        let window_title = self.s(&say(&t, "title", &[]));
        let main = self.s(&title);
        let content = if body.is_empty() { PCWSTR::null() } else { self.s(&body) };
        let foot = if footer.is_empty() { PCWSTR::null() } else { self.s(&footer) };
        self.buttons.push(list);
        let b = self.buttons.last().map(|l| (l.as_ptr(), l.len() as u32)).unwrap_or((std::ptr::null(), 0));
        let mut cfg = Box::new(TASKDIALOGCONFIG {
            cbSize: std::mem::size_of::<TASKDIALOGCONFIG>() as u32,
            dwFlags: flags,
            pszWindowTitle: window_title,
            pszMainInstruction: main,
            pszContent: content,
            cButtons: b.1,
            pButtons: b.0,
            nDefaultButton: default,
            pszFooter: foot,
            pfCallback: Some(callback),
            lpCallbackData: self as *mut Wizard as isize,
            ..Default::default()
        });
        cfg.Anonymous1.pszMainIcon = icon;
        if !footer.is_empty() {
            cfg.Anonymous2.pszFooterIcon = TD_WARNING_ICON;
        }
        self.pages.push(cfg);
        self.pages.last().map(|c| c.as_ref() as *const _).unwrap_or(std::ptr::null())
    }

    fn go(&mut self, hwnd: windows::Win32::Foundation::HWND, page: Page) {
        use windows::Win32::Foundation::{LPARAM, WPARAM};
        use windows::Win32::UI::Controls::TDM_NAVIGATE_PAGE;
        use windows::Win32::UI::WindowsAndMessaging::SendMessageW;
        self.page = page;
        let cfg = self.page_config(page);
        unsafe { SendMessageW(hwnd, TDM_NAVIGATE_PAGE.0 as u32, Some(WPARAM(0)), Some(LPARAM(cfg as isize))) };
    }

    /// What a button does; `true` keeps the window open (a new page, the address copied).
    fn clicked(&mut self, hwnd: windows::Win32::Foundation::HWND, id: i32) -> bool {
        match id {
            B_INSTALL | B_UPDATE | B_RETRY => {
                self.started = false;
                self.go(hwnd, Page::Installing);
                true
            }
            B_UNINSTALL => {
                self.go(hwnd, Page::ConfirmUninstall);
                true
            }
            B_BACK => {
                self.go(hwnd, Page::Installed);
                true
            }
            B_CONFIRM_UNINSTALL => {
                uninstall_all(&self.data, false);
                self.go(hwnd, Page::Uninstalled);
                true
            }
            B_CONTINUE => {
                match self.page {
                    Page::Done1 => self.go(hwnd, Page::Disks),
                    Page::Disks => self.go(hwnd, Page::Done),
                    _ => {}
                }
                true
            }
            B_COPY => {
                copy_text(&format!("smb://{}", self.pc));
                true
            }
            _ => false,
        }
    }
}

unsafe extern "system" fn callback(
    hwnd: windows::Win32::Foundation::HWND, msg: windows::Win32::UI::Controls::TASKDIALOG_NOTIFICATIONS,
    wparam: windows::Win32::Foundation::WPARAM, _lparam: windows::Win32::Foundation::LPARAM, data: isize,
) -> windows::core::HRESULT {
    use windows::Win32::Foundation::{LPARAM, S_FALSE, S_OK, WPARAM};
    use windows::Win32::UI::Controls::*;
    use windows::Win32::UI::WindowsAndMessaging::SendMessageW;
    let w = unsafe { &mut *(data as *mut Wizard) };
    if msg == TDN_BUTTON_CLICKED {
        return if w.clicked(hwnd, wparam.0 as i32) { S_FALSE } else { S_OK };
    }
    if (msg == TDN_CREATED || msg == TDN_NAVIGATED) && w.page == Page::Installing && !w.started {
        w.started = true;
        unsafe {
            SendMessageW(hwnd, TDM_SET_PROGRESS_BAR_MARQUEE.0 as u32, Some(WPARAM(1)), Some(LPARAM(0)));
            SendMessageW(hwnd, TDM_ENABLE_BUTTON.0 as u32, Some(WPARAM(B_CONTINUE as usize)), Some(LPARAM(0)));
        }
        if let Ok(mut o) = w.outcome.lock() {
            *o = None;
        }
        let outcome = w.outcome.clone();
        std::thread::spawn(move || {
            let r = install_all();
            if let Ok(mut o) = outcome.lock() {
                *o = Some(r);
            }
        });
    }
    if msg == TDN_TIMER && w.page == Page::Installing {
        let done = w.outcome.lock().ok().and_then(|o| o.clone());
        match done {
            Some(Ok(())) => w.go(hwnd, Page::Done1),
            Some(Err(_)) => w.go(hwnd, Page::Failed),
            None => {}
        }
    }
    S_OK
}

/// Puts `text` on the clipboard (the address for the Mac).
pub(crate) fn copy_text(text: &str) {
    use std::io::Write;
    if let Ok(mut c) = Command::new("clip").stdin(std::process::Stdio::piped()).creation_flags(NO_WINDOW).spawn() {
        if let Some(mut i) = c.stdin.take() {
            // clip takes UTF-16 with its mark: any computer name copies right
            let mut b = vec![0xFF, 0xFE];
            for u in text.encode_utf16() {
                b.extend_from_slice(&u.to_le_bytes());
            }
            let _ = i.write_all(&b);
        }
        let _ = c.wait();
    }
}

/// Windows' modern dialogs live in Common Controls 6, which a program gets only with a manifest saying so: one is given at
/// run time (written next to the temporary files), then the dialog function is found by name.
fn task_dialog() -> Option<TaskDialogIndirectFn> {
    use windows::Win32::System::ApplicationInstallationAndServicing::{ACTCTXW, ActivateActCtx, CreateActCtxW};
    use windows::Win32::System::LibraryLoader::{GetProcAddress, LoadLibraryW};
    let manifest = std::env::temp_dir().join("rfp-server-setup.manifest");
    std::fs::write(
        &manifest,
        r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <dependency><dependentAssembly>
    <assemblyIdentity type="win32" name="Microsoft.Windows.Common-Controls" version="6.0.0.0" processorArchitecture="*" publicKeyToken="6595b64144ccf1df" language="*"/>
  </dependentAssembly></dependency>
</assembly>"#,
    )
    .ok()?;
    let path = HSTRING::from(manifest.as_os_str());
    let ctx = ACTCTXW { cbSize: std::mem::size_of::<ACTCTXW>() as u32, lpSource: PCWSTR(path.as_ptr()), ..Default::default() };
    let handle = unsafe { CreateActCtxW(&ctx) }.ok()?;
    let mut cookie = 0usize;
    unsafe { ActivateActCtx(Some(handle), &mut cookie) }.ok()?;
    let lib = unsafe { LoadLibraryW(w!("comctl32.dll")) }.ok()?;
    let f = unsafe { GetProcAddress(lib, windows::core::s!("TaskDialogIndirect")) }?;
    Some(unsafe { std::mem::transmute::<unsafe extern "system" fn() -> isize, TaskDialogIndirectFn>(f) })
}

/// The double click: administrator permission first (Windows asks), then the steps.
pub fn run(data: &Path, uninstall: bool) {
    // a double click gives the program a terminal window of its own: closed at once (a program started from a terminal
    // shares that terminal and keeps it)
    {
        use windows::Win32::System::Console::{FreeConsole, GetConsoleProcessList};
        let mut ids = [0u32; 2];
        if unsafe { GetConsoleProcessList(&mut ids) } == 1 {
            let _ = unsafe { FreeConsole() };
        }
    }
    let t = texts();
    if !unsafe { IsUserAnAdmin() }.as_bool() {
        let me = std::env::current_exe().map(|p| p.display().to_string()).unwrap_or_default();
        let arg = if uninstall { w!("uninstall-ui") } else { w!("setup") };
        let done = unsafe { ShellExecuteW(None, w!("runas"), &HSTRING::from(me), arg, PCWSTR::null(), SW_SHOWNORMAL) };
        // 32 or less: Windows did not start it (the permission was refused)
        if done.0 as usize <= 32 {
            ask(&t, &say(&t, "need_admin", &[]), MB_OK | MB_ICONWARNING);
        }
        return;
    }
    // sharp text on any display
    unsafe {
        let _ = windows::Win32::UI::HiDpi::SetProcessDpiAwarenessContext(windows::Win32::UI::HiDpi::DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    }
    if crate::ui::run(data, uninstall) {
        return;
    }
    let Some(dialog) = task_dialog() else { return run_basic(data) };
    let mut wizard = Box::new(Wizard {
        t,
        data: data.to_path_buf(),
        pc: std::env::var("COMPUTERNAME").unwrap_or_else(|_| "this-pc".into()),
        page: match (is_installed(), uninstall) {
            (true, true) => Page::ConfirmUninstall,
            (true, false) => Page::Installed,
            (false, _) => Page::Welcome,
        },
        keep: Vec::new(),
        buttons: Vec::new(),
        pages: Vec::new(),
        started: false,
        outcome: Default::default(),
    });
    let first = wizard.page;
    let cfg = wizard.page_config(first);
    let mut pressed = 0i32;
    unsafe {
        let _ = dialog(cfg, &mut pressed, std::ptr::null_mut(), std::ptr::null_mut());
    }
}
