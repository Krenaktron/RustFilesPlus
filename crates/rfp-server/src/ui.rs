//! The installer's and manager's own window (Krenaktron fork, owner's design, 2026-12-18): native (egui, drawn by the
//! graphics card, no web view), in Windows' light or dark theme and its accent colour, Windows' own Segoe UI, Google's
//! Material Symbols for icons. A rail of steps at the left, the page in cards, the actions at the bottom; installed already,
//! the same window manages the server: its state, the disks (kept awake or not), update, disconnect every Mac, uninstall.
#![cfg(windows)]

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use eframe::egui::{self, Color32, CornerRadius, FontFamily, Margin, RichText, Stroke, Vec2};

use crate::setup;

mod icon {
    pub const BLOCK: &str = "\u{f08c}";
    pub const BOLT: &str = "\u{ea0b}";
    pub const CHECK: &str = "\u{e668}";
    pub const CHECK_CIRCLE: &str = "\u{f0be}";
    pub const CLOUD_OFF: &str = "\u{e2c1}";
    pub const COFFEE: &str = "\u{efef}";
    pub const CONTENT_COPY: &str = "\u{e14d}";
    pub const DELETE: &str = "\u{e92e}";
    pub const DESKTOP_WINDOWS: &str = "\u{e30c}";
    pub const DOWNLOAD: &str = "\u{f090}";
    pub const EDIT_OFF: &str = "\u{e950}";
    pub const ERROR: &str = "\u{f8b6}";
    pub const FOLDER_SHARED: &str = "\u{e2c9}";
    pub const HARD_DRIVE: &str = "\u{f80e}";
    pub const INFO: &str = "\u{e88e}";
    pub const LAN: &str = "\u{eb2f}";
    pub const LAPTOP_MAC: &str = "\u{e320}";
    pub const LINK_OFF: &str = "\u{e16f}";
    pub const LOCK: &str = "\u{e899}";
    pub const PROGRESS_ACTIVITY: &str = "\u{e9d0}";
    pub const RADIO_BUTTON_UNCHECKED: &str = "\u{e836}";
    pub const SEARCH: &str = "\u{ef7a}";
    pub const SHIELD: &str = "\u{e9e0}";
    pub const SYNC: &str = "\u{e627}";
    pub const WARNING: &str = "\u{f083}";
}

// ---- Windows' look: theme, accent, fonts ----

#[derive(Clone, Copy)]
struct Look {
    dark: bool,
    bg: Color32,
    rail: Color32,
    card: Color32,
    border: Color32,
    text: Color32,
    text2: Color32,
    text3: Color32,
    accent: Color32,
    on_accent: Color32,
    good: Color32,
    warn: Color32,
    danger: Color32,
}

fn reg_dword(key: &str, value: &str) -> Option<u32> {
    use std::os::windows::process::CommandExt;
    let out = std::process::Command::new("reg").args(["query", key, "/v", value]).creation_flags(0x0800_0000).output().ok()?;
    let text = String::from_utf8_lossy(&out.stdout);
    let hex = text.split_whitespace().find(|w| w.starts_with("0x"))?;
    u32::from_str_radix(hex.trim_start_matches("0x"), 16).ok()
}

impl Look {
    fn windows() -> Look {
        let dark = reg_dword(r"HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme") == Some(0);
        // the accent Windows shows (0xAABBGGRR); a calm grey-blue when there is none
        let accent = reg_dword(r"HKCU\Software\Microsoft\Windows\DWM", "AccentColor")
            .map(|v| Color32::from_rgb((v & 0xFF) as u8, ((v >> 8) & 0xFF) as u8, ((v >> 16) & 0xFF) as u8))
            .unwrap_or(Color32::from_rgb(0x4C, 0x6E, 0x8F));
        // text on the accent: dark on a light accent, white on a dark one
        let [r, g, b, _] = accent.to_array();
        let on_accent = if (r as u32 * 299 + g as u32 * 587 + b as u32 * 114) / 1000 > 150 { Color32::from_rgb(20, 20, 20) } else { Color32::WHITE };
        if dark {
            Look {
                dark,
                bg: Color32::from_rgb(32, 32, 32),
                rail: Color32::from_rgb(26, 26, 26),
                card: Color32::from_rgb(43, 43, 43),
                border: Color32::from_rgb(58, 58, 58),
                text: Color32::from_rgb(240, 240, 240),
                text2: Color32::from_rgb(178, 178, 178),
                text3: Color32::from_rgb(128, 128, 128),
                accent,
                on_accent,
                good: Color32::from_rgb(108, 203, 95),
                warn: Color32::from_rgb(252, 225, 0),
                danger: Color32::from_rgb(255, 153, 164),
            }
        } else {
            Look {
                dark,
                bg: Color32::from_rgb(243, 243, 243),
                rail: Color32::from_rgb(235, 235, 235),
                card: Color32::WHITE,
                border: Color32::from_rgb(222, 222, 222),
                text: Color32::from_rgb(26, 26, 26),
                text2: Color32::from_rgb(92, 92, 92),
                text3: Color32::from_rgb(138, 138, 138),
                accent,
                on_accent,
                good: Color32::from_rgb(15, 123, 15),
                warn: Color32::from_rgb(157, 93, 0),
                danger: Color32::from_rgb(196, 43, 28),
            }
        }
    }

    fn tint(&self, c: Color32, alpha: f32) -> Color32 {
        let [r, g, b, _] = c.to_array();
        Color32::from_rgba_unmultiplied(r, g, b, (alpha * 255.0) as u8)
    }
}

fn fonts(ctx: &egui::Context) {
    let mut f = egui::FontDefinitions::default();
    let windir = std::env::var("WINDIR").unwrap_or_else(|_| r"C:\Windows".into());
    let load = |name: &str| std::fs::read(Path::new(&windir).join("Fonts").join(name)).ok();
    if let Some(b) = load("segoeui.ttf") {
        f.font_data.insert("segoe".into(), Arc::new(egui::FontData::from_owned(b)));
        f.families.entry(FontFamily::Proportional).or_default().insert(0, "segoe".into());
    }
    let semibold = load("seguisb.ttf").or_else(|| load("segoeuib.ttf"));
    if let Some(b) = semibold {
        f.font_data.insert("segoe-semibold".into(), Arc::new(egui::FontData::from_owned(b)));
    }
    let mut strong = vec!["segoe-semibold".to_string(), "segoe".to_string()];
    strong.retain(|n| f.font_data.contains_key(n));
    strong.extend(f.families.get(&FontFamily::Proportional).cloned().unwrap_or_default());
    f.families.insert(FontFamily::Name("strong".into()), strong);
    f.font_data.insert(
        "icons".into(),
        Arc::new(egui::FontData::from_static(include_bytes!("../assets/MaterialSymbolsRounded-installer.ttf"))),
    );
    f.families.insert(FontFamily::Name("icons".into()), vec!["icons".into()]);
    ctx.set_fonts(f);
}

/// Two equal columns, or one under the other when the page is narrow (a small screen or a big Windows scale).
fn pairs(ui: &mut egui::Ui, count: usize, gap: f32, mut each: impl FnMut(&mut egui::Ui, usize)) {
    if ui.available_width() < 400.0 {
        for i in 0..count {
            if i > 0 {
                ui.add_space(gap);
            }
            each(ui, i);
        }
        return;
    }
    for row in (0..count).step_by(2) {
        if row > 0 {
            ui.add_space(gap);
        }
        ui.columns(2, |c| {
            each(&mut c[0], row);
            if row + 1 < count {
                each(&mut c[1], row + 1);
            }
        });
    }
}

fn strong(text: &str, size: f32, color: Color32) -> RichText {
    RichText::new(text).family(FontFamily::Name("strong".into())).size(size).color(color)
}

fn glyph(name: &str, size: f32, color: Color32) -> RichText {
    RichText::new(name).family(FontFamily::Name("icons".into())).size(size).color(color)
}

// ---- texts ----

struct Texts(HashMap<String, String>);

impl Texts {
    fn load() -> Texts {
        let all: HashMap<String, HashMap<String, String>> = serde_json::from_str(include_str!("ui-texts.json")).unwrap_or_default();
        let mut t = all.get("en").cloned().unwrap_or_default();
        if let Some(mine) = setup::language().and_then(|l| all.get(&l)) {
            t.extend(mine.clone());
        }
        Texts(t)
    }

    fn get(&self, key: &str) -> String {
        self.0.get(key).cloned().unwrap_or_else(|| key.to_string())
    }

    fn fill(&self, key: &str, fill: &[(&str, &str)]) -> String {
        let mut s = self.get(key);
        for (k, v) in fill {
            s = s.replace(&format!("{{{k}}}"), v);
        }
        s
    }
}

// ---- what the window knows ----

#[derive(Clone)]
struct Disk {
    letter: String,
    label: String,
    shares: Vec<String>,
    items: Option<u64>,
    /// "ready", "reading"… as the running server says; None when it did not answer.
    state: Option<String>,
    awake: bool,
}

#[derive(Default)]
struct Shared {
    step: usize,
    result: Option<Result<(), String>>,
    disks: Vec<Disk>,
    public_net: bool,
    running: bool,
    loaded: bool,
    /// The running server answered the window's own question (its disks and their state).
    answered: bool,
    /// The Macs with access (macs.json), read with the disks.
    macs: crate::macs::Macs,
    busy: bool,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Page {
    Welcome,
    Installing,
    Disks,
    Mac,
    Overview,
    ConfirmUninstall,
    ConfirmDisconnect,
    Uninstalled,
}

struct Window {
    t: Texts,
    look: Look,
    data: PathBuf,
    pc: String,
    managing: bool,
    page: Page,
    shared: Arc<Mutex<Shared>>,
    copied: Option<Instant>,
    how_to_share: bool,
    started_install: bool,
    /// A confirmed uninstall (`true`) or disconnection (`false`) running: the page follows when it ends.
    after_confirm: Option<bool>,
    /// Every Mac was disconnected at this moment: the Mac page says so.
    disconnected: Option<Instant>,
    /// Uninstalling also erases the settings, pairings and indexes (off: they stay for a later install).
    erase_data: bool,
    /// The disks are asked again every few seconds while the window is open (a server still starting answers late).
    asked: Instant,
    asking: Arc<std::sync::atomic::AtomicBool>,
}

fn lock(s: &Arc<Mutex<Shared>>) -> std::sync::MutexGuard<'_, Shared> {
    s.lock().unwrap_or_else(|e| e.into_inner())
}

/// The disks, how they are shared, what the running server holds of each and which are kept awake (off the window's thread).
fn load_disks(data: &Path, shared: &Arc<Mutex<Shared>>) {
    let shares = crate::volumes::shares();
    let awake = crate::keepawake::load(data).letters;
    let running = setup::is_running();
    let mut counts: HashMap<String, (u64, String)> = HashMap::new();
    if running {
        if let Ok(id) = crate::net::Identity::load_or_make(data) {
            if let Ok(mut c) = crate::net::Client::connect(&format!("127.0.0.1:{}", crate::net::PORT), &id.pairing_code()) {
                if let Ok(l) = c.volumes() {
                    for v in l.volumes {
                        counts.insert(v.letter.to_ascii_uppercase(), (v.files + v.folders, v.state));
                    }
                }
            }
        }
    }
    let disks = crate::volumes::ntfs_volumes()
        .into_iter()
        .map(|v| Disk {
            shares: shares
                .iter()
                .filter(|s| s.place().is_some_and(|(l, _)| l.eq_ignore_ascii_case(&v.letter)))
                .map(|s| s.name.clone())
                .collect(),
            items: counts.get(&v.letter.to_ascii_uppercase()).map(|c| c.0),
            state: counts.get(&v.letter.to_ascii_uppercase()).map(|c| c.1.clone()),
            awake: awake.iter().any(|a| a.eq_ignore_ascii_case(&v.letter)),
            letter: v.letter,
            label: v.label,
        })
        .collect();
    let public = setup::network_is_public();
    let mut s = lock(shared);
    s.disks = disks;
    s.public_net = public;
    s.running = running;
    s.answered = !counts.is_empty();
    s.macs = crate::macs::load(data);
    s.loaded = true;
}

impl Window {
    fn refresh(&self, ctx: &egui::Context) {
        use std::sync::atomic::Ordering;
        if self.asking.swap(true, Ordering::SeqCst) {
            return;
        }
        let (data, shared, ctx, asking) = (self.data.clone(), self.shared.clone(), ctx.clone(), self.asking.clone());
        std::thread::spawn(move || {
            load_disks(&data, &shared);
            asking.store(false, Ordering::SeqCst);
            ctx.request_repaint();
        });
    }

    fn start_install(&mut self, ctx: &egui::Context) {
        self.started_install = true;
        {
            let mut s = lock(&self.shared);
            s.step = 0;
            s.result = None;
        }
        let (data, shared, ctx) = (self.data.clone(), self.shared.clone(), ctx.clone());
        std::thread::spawn(move || {
            let r = setup::install_steps(&|n| {
                lock(&shared).step = n;
                ctx.request_repaint();
            });
            let ok = r.is_ok();
            lock(&shared).result = Some(r);
            if ok {
                load_disks(&data, &shared);
            }
            ctx.request_repaint();
        });
    }

    // ---- pieces ----

    fn card<R>(&self, ui: &mut egui::Ui, add: impl FnOnce(&mut egui::Ui) -> R) -> R {
        egui::Frame::new()
            .fill(self.look.card)
            .stroke(Stroke::new(1.0, self.look.border))
            .corner_radius(CornerRadius::same(8))
            .inner_margin(Margin::same(16))
            .show(ui, |ui| {
                ui.set_width(ui.available_width());
                add(ui)
            })
            .inner
    }

    fn chip(&self, ui: &mut egui::Ui, icon_name: &str, text: &str, color: Color32) {
        egui::Frame::new()
            .fill(self.look.tint(color, if self.look.dark { 0.18 } else { 0.12 }))
            .corner_radius(CornerRadius::same(12))
            .inner_margin(Margin::symmetric(8, 3))
            .show(ui, |ui| {
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 4.0;
                    ui.label(glyph(icon_name, 14.0, color));
                    ui.label(RichText::new(text).size(12.5).color(color));
                });
            });
    }

    /// A button that says what it does. `kind`: 0 the main one (accent), 1 a quiet one, 2 a dangerous one.
    fn button(&self, ui: &mut egui::Ui, icon_name: Option<&str>, text: &str, kind: u8, enabled: bool) -> bool {
        let l = &self.look;
        let (fill, color, stroke) = match kind {
            0 => (l.accent, l.on_accent, Stroke::NONE),
            2 => (Color32::TRANSPARENT, l.danger, Stroke::new(1.0, l.tint(l.danger, 0.6))),
            _ => (l.card, l.text, Stroke::new(1.0, l.border)),
        };
        let mut job = egui::text::LayoutJob::default();
        if let Some(i) = icon_name {
            job.append(i, 0.0, egui::TextFormat { font_id: egui::FontId::new(16.0, FontFamily::Name("icons".into())), color, valign: egui::Align::Center, ..Default::default() });
        }
        job.append(text, if icon_name.is_some() { 6.0 } else { 0.0 }, egui::TextFormat { font_id: egui::FontId::new(14.0, FontFamily::Name("strong".into())), color, valign: egui::Align::Center, ..Default::default() });
        let b = egui::Button::new(job).fill(fill).stroke(stroke).corner_radius(CornerRadius::same(6)).min_size(Vec2::new(112.0, 34.0));
        ui.add_enabled(enabled, b).on_hover_cursor(egui::CursorIcon::PointingHand).clicked()
    }

    fn line(&self, ui: &mut egui::Ui, icon_name: &str, color: Color32, text: &str) {
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 10.0;
            ui.label(glyph(icon_name, 20.0, color));
            ui.label(RichText::new(text).size(14.0).color(self.look.text));
        });
        ui.add_space(6.0);
    }

    fn title(&self, ui: &mut egui::Ui, title: &str, sub: &str) {
        ui.label(strong(title, 22.0, self.look.text));
        if !sub.is_empty() {
            ui.add_space(2.0);
            ui.label(RichText::new(sub).size(14.0).color(self.look.text2));
        }
        ui.add_space(18.0);
    }

    // ---- the rail ----

    fn rail(&mut self, ui: &mut egui::Ui) {
        let l = self.look;
        // a narrow window: the rail keeps only the icons, the names show on hover
        let compact = ui.available_width() < 100.0;
        ui.add_space(4.0);
        if compact {
            ui.vertical_centered(|ui| ui.label(glyph(icon::BOLT, 26.0, l.accent)));
        } else {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = 8.0;
                ui.label(glyph(icon::BOLT, 26.0, l.accent));
                ui.vertical(|ui| {
                    ui.spacing_mut().item_spacing.y = 0.0;
                    ui.label(strong("RustFilesPlus", 16.0, l.text));
                    ui.label(RichText::new("Server").size(13.0).color(l.text2));
                });
            });
        }
        ui.add_space(28.0);
        // installing: numbered steps that fill in; installed: tabs with their own icons
        let steps: Vec<(Page, String, &str)> = if self.managing {
            vec![
                (Page::Overview, self.t.get("nav_overview"), icon::DESKTOP_WINDOWS),
                (Page::Disks, self.t.get("nav_disks"), icon::HARD_DRIVE),
                (Page::Mac, self.t.get("nav_mac"), icon::LAPTOP_MAC),
            ]
        } else {
            vec![
                (Page::Welcome, self.t.get("nav_welcome"), icon::RADIO_BUTTON_UNCHECKED),
                (Page::Installing, self.t.get("nav_install"), icon::RADIO_BUTTON_UNCHECKED),
                (Page::Disks, self.t.get("nav_disks"), icon::RADIO_BUTTON_UNCHECKED),
                (Page::Mac, self.t.get("nav_mac"), icon::RADIO_BUTTON_UNCHECKED),
            ]
        };
        // a confirmation belongs to the tab it was asked from
        let shown = match self.page {
            Page::ConfirmUninstall => Page::Overview,
            Page::ConfirmDisconnect => Page::Mac,
            Page::Installing if self.managing => Page::Overview,
            p => p,
        };
        let here = steps.iter().position(|(p, _, _)| *p == shown);
        for (i, (page, name, own)) in steps.iter().enumerate() {
            let current = Some(i) == here;
            let done = !self.managing && here.is_some_and(|h| i < h);
            let (rect, response) = ui.allocate_exact_size(Vec2::new(ui.available_width(), 38.0), egui::Sense::click());
            let response = if compact { response.on_hover_text(name.as_str()) } else { response };
            let hovered = self.managing && response.hovered();
            let fill = if current {
                l.tint(l.accent, if l.dark { 0.22 } else { 0.14 })
            } else if hovered {
                l.tint(l.text, 0.06)
            } else {
                Color32::TRANSPARENT
            };
            ui.painter().rect_filled(rect, CornerRadius::same(6), fill);
            if current {
                // the bar Windows 11 puts at the left of the chosen item
                let bar = egui::Rect::from_center_size(egui::pos2(rect.left() + 3.0, rect.center().y), Vec2::new(3.0, 16.0));
                ui.painter().rect_filled(bar, CornerRadius::same(2), l.accent);
            }
            let (g, c) = if done {
                (icon::CHECK_CIRCLE, l.good)
            } else if current {
                (*own, l.accent)
            } else {
                (*own, l.text3)
            };
            let font = |size: f32, fam: &str| egui::FontId::new(size, FontFamily::Name(fam.into()));
            if compact {
                ui.painter().text(rect.center(), egui::Align2::CENTER_CENTER, g, font(20.0, "icons"), c);
            } else {
                ui.painter().text(egui::pos2(rect.left() + 14.0, rect.center().y), egui::Align2::LEFT_CENTER, g, font(20.0, "icons"), c);
                let name_font = if current { font(14.5, "strong") } else { egui::FontId::proportional(14.5) };
                ui.painter().text(egui::pos2(rect.left() + 44.0, rect.center().y), egui::Align2::LEFT_CENTER, name, name_font, if current { l.text } else { l.text2 });
            }
            // installed: every page is a tab
            if self.managing {
                let response = response.on_hover_cursor(egui::CursorIcon::PointingHand);
                if response.clicked() {
                    self.page = *page;
                }
            }
            ui.add_space(4.0);
        }
    }

    /// A small switch, Windows-style.
    fn toggle(&self, ui: &mut egui::Ui, on: &mut bool) -> egui::Response {
        let l = self.look;
        let size = Vec2::new(40.0, 20.0);
        let (rect, mut response) = ui.allocate_exact_size(size, egui::Sense::click());
        if response.clicked() {
            *on = !*on;
            response.mark_changed();
        }
        let t = ui.ctx().animate_bool_responsive(response.id, *on);
        let p = ui.painter();
        let (fill, stroke) = if *on { (l.accent, Stroke::NONE) } else { (Color32::TRANSPARENT, Stroke::new(1.0, l.text2)) };
        p.rect(rect, CornerRadius::same(10), fill, stroke, egui::StrokeKind::Inside);
        let x = egui::lerp((rect.left() + 10.0)..=(rect.right() - 10.0), t);
        let knob = if *on { l.on_accent } else { l.text2 };
        p.circle_filled(egui::pos2(x, rect.center().y), if response.hovered() { 6.0 } else { 5.0 }, knob);
        response.on_hover_cursor(egui::CursorIcon::PointingHand)
    }

    /// "agora", "há 5 min", "há 2 h", "há 3 dias".
    fn ago(&self, now: u64, then: u64) -> String {
        let s = now.saturating_sub(then);
        if s < 90 {
            self.t.get("just_now")
        } else if s < 3600 {
            self.t.fill("minutes_ago", &[("n", &(s / 60).to_string())])
        } else if s < 86400 {
            self.t.fill("hours_ago", &[("n", &(s / 3600).to_string())])
        } else {
            self.t.fill("days_ago", &[("n", &(s / 86400).to_string())])
        }
    }

    /// A section heading inside a page.
    fn section(&self, ui: &mut egui::Ui, text: &str) {
        ui.add_space(22.0);
        ui.label(strong(text, 15.0, self.look.text));
        ui.add_space(8.0);
    }

    /// A row of a settings-like card: icon, title and a line under it, then whatever goes at the right.
    fn row(&self, ui: &mut egui::Ui, icon_name: &str, color: Color32, title: &str, sub: &str, right: impl FnOnce(&mut egui::Ui)) {
        let l = self.look;
        self.row_with_room(ui, icon_name, color, title, sub, 150.0, right);
    }

    /// A row with no button at its right: the words use the whole width.
    fn info_row(&self, ui: &mut egui::Ui, icon_name: &str, color: Color32, title: &str, sub: &str) {
        self.row_with_room(ui, icon_name, color, title, sub, 0.0, |_| {});
    }

    /// The words get a fixed width (the row's width less the icon and `room` for the button), so they wrap before
    /// the button instead of running under it (owner, 2026-12-18). A plain horizontal row: its height is its content's.
    fn row_with_room(&self, ui: &mut egui::Ui, icon_name: &str, color: Color32, title: &str, sub: &str, room: f32, right: impl FnOnce(&mut egui::Ui)) {
        let l = self.look;
        self.card(ui, |ui| {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = 14.0;
                ui.label(glyph(icon_name, 24.0, color));
                let words = (ui.available_width() - room - if room > 0.0 { 14.0 } else { 0.0 }).max(120.0);
                ui.vertical(|ui| {
                    ui.set_width(words);
                    ui.spacing_mut().item_spacing.y = 2.0;
                    ui.add(egui::Label::new(strong(title, 14.5, l.text)).wrap());
                    if !sub.is_empty() {
                        ui.add(egui::Label::new(RichText::new(sub).size(13.0).color(l.text2)).wrap());
                    }
                });
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), right);
            });
        });
    }

    /// One number of the overview, with what it counts under it.
    /// One number of the overview, with what it counts under it. The whole card is a button to its section
    /// (owner, 2026-12-18): hover lights its border, the pointer is a hand, and a small arrow says it goes somewhere.
    fn stat(&self, ui: &mut egui::Ui, icon_name: &str, value: &str, what: &str) -> bool {
        let l = self.look;
        let inner = egui::Frame::new()
            .fill(l.card)
            .stroke(Stroke::new(1.0, l.border))
            .corner_radius(CornerRadius::same(8))
            .inner_margin(Margin::same(16))
            .show(ui, |ui| {
                // every card the same: same width (the grid's column), same height, icon / number and words / arrow
                ui.set_width(ui.available_width());
                ui.set_height(56.0);
                ui.horizontal_centered(|ui| {
                    ui.spacing_mut().item_spacing.x = 14.0;
                    ui.label(glyph(icon_name, 30.0, l.accent));
                    // the words stop before the arrow (the arrow is painted 22 px from the right edge)
                    let words = (ui.available_width() - 30.0).max(40.0);
                    ui.vertical(|ui| {
                        ui.set_max_width(words);
                        ui.spacing_mut().item_spacing.y = 0.0;
                        ui.label(strong(value, 22.0, l.text));
                        ui.add(egui::Label::new(RichText::new(what).size(13.0).color(l.text2)).truncate());
                    });
                });
            });
        let rect = inner.response.rect;
        let r = ui.interact(rect, ui.id().with(("stat", what)), egui::Sense::click()).on_hover_cursor(egui::CursorIcon::PointingHand);
        let p = ui.painter();
        if r.hovered() {
            p.rect_filled(rect, CornerRadius::same(8), l.tint(l.accent, if l.dark { 0.08 } else { 0.06 }));
            p.rect_stroke(rect, CornerRadius::same(8), Stroke::new(1.5, l.accent), egui::StrokeKind::Inside);
        }
        // the arrow at the right, centred: two short strokes, the colour of secondary text (the accent on hover)
        let c = egui::pos2(rect.right() - 22.0, rect.center().y);
        let color = if r.hovered() { l.accent } else { l.text3 };
        let s = Stroke::new(1.8, color);
        p.line_segment([c + Vec2::new(-3.0, -5.0), c + Vec2::new(2.0, 0.0)], s);
        p.line_segment([c + Vec2::new(2.0, 0.0), c + Vec2::new(-3.0, 5.0)], s);
        r.clicked()
    }

    fn state_chip(&self, ui: &mut egui::Ui, d: &Disk) {
        let l = self.look;
        match d.state.as_deref() {
            Some("ready") => self.chip(ui, icon::CHECK_CIRCLE, &self.t.get("state_ready"), l.good),
            Some(_) => self.chip(ui, icon::PROGRESS_ACTIVITY, &self.t.get("state_reading"), l.accent),
            None => self.chip(ui, icon::ERROR, &self.t.get("state_unknown"), l.text3),
        }
    }

    // ---- the pages ----

    fn page(&mut self, ui: &mut egui::Ui) {
        let l = self.look;
        match self.page {
            Page::Welcome => {
                self.title(ui, &self.t.get("welcome_title"), &self.t.get("welcome_sub"));
                pairs(ui, 2, 10.0, |ui, i| {
                    if i == 0 {
                    self.card(ui, |ui| {
                        ui.label(strong(&self.t.get("does_title"), 15.0, l.text));
                        ui.add_space(10.0);
                        self.line(ui, icon::SEARCH, l.accent, &self.t.get("does_1"));
                        self.line(ui, icon::LAN, l.accent, &self.t.get("does_2"));
                        self.line(ui, icon::BOLT, l.accent, &self.t.get("does_3"));
                    });
                    } else {
                    self.card(ui, |ui| {
                        ui.label(strong(&self.t.get("never_title"), 15.0, l.text));
                        ui.add_space(10.0);
                        self.line(ui, icon::EDIT_OFF, l.good, &self.t.get("never_1"));
                        self.line(ui, icon::LOCK, l.good, &self.t.get("never_2"));
                        self.line(ui, icon::CLOUD_OFF, l.good, &self.t.get("never_3"));
                    });
                    }
                });
                ui.add_space(14.0);
                ui.horizontal_wrapped(|ui| {
                    ui.label(glyph(icon::SHIELD, 16.0, l.text3));
                    ui.label(RichText::new(self.t.get("welcome_admin")).size(12.5).color(l.text3));
                });
            }
            Page::Installing => {
                let (step, result) = {
                    let s = lock(&self.shared);
                    (s.step, s.result.clone())
                };
                let failed = matches!(result, Some(Err(_)));
                let title = match &result {
                    Some(Ok(())) => self.t.get("install_done"),
                    Some(Err(_)) => self.t.get("install_failed_title"),
                    None => self.t.get("installing"),
                };
                self.title(ui, &title, &self.t.get("install_sub"));
                self.card(ui, |ui| {
                    for (i, key) in ["step_copy", "step_firewall", "step_service", "step_register"].iter().enumerate() {
                        let (g, c) = if step > i || matches!(result, Some(Ok(()))) {
                            (icon::CHECK_CIRCLE, l.good)
                        } else if step == i && failed {
                            (icon::ERROR, l.danger)
                        } else if step == i {
                            (icon::PROGRESS_ACTIVITY, l.accent)
                        } else {
                            (icon::RADIO_BUTTON_UNCHECKED, l.text3)
                        };
                        self.line(ui, g, c, &self.t.get(key));
                    }
                });
                if let Some(Err(e)) = result {
                    ui.add_space(12.0);
                    self.card(ui, |ui| {
                        ui.horizontal_wrapped(|ui| {
                            ui.label(glyph(icon::ERROR, 18.0, l.danger));
                            ui.label(RichText::new(e).size(13.0).color(l.text2));
                        });
                    });
                }
            }
            Page::Overview => {
                let (disks, public, running, loaded) = {
                    let s = lock(&self.shared);
                    (s.disks.clone(), s.public_net, s.running, s.loaded)
                };
                self.title(ui, &self.t.get("overview_title"), &self.t.get("overview_sub"));
                egui::ScrollArea::vertical().auto_shrink([false, false]).show(ui, |ui| {
                    self.card(ui, |ui| {
                        ui.horizontal(|ui| {
                            ui.spacing_mut().item_spacing.x = 14.0;
                            ui.label(glyph(icon::DESKTOP_WINDOWS, 36.0, l.accent));
                            // the words keep clear of the state at the right (about 120 points), wrapping on a narrow window
                            let words = (ui.available_width() - 134.0).max(120.0);
                            ui.vertical(|ui| {
                                ui.set_width(words);
                                ui.spacing_mut().item_spacing.y = 2.0;
                                ui.add(egui::Label::new(strong(&self.pc, 18.0, l.text)).truncate());
                                ui.add(egui::Label::new(RichText::new(format!("RustFilesPlus Server {} · {}", env!("CARGO_PKG_VERSION"), self.t.get("port_local"))).size(13.0).color(l.text2)).wrap());
                            });
                            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                if !loaded {
                                    self.chip(ui, icon::PROGRESS_ACTIVITY, &self.t.get("checking"), l.text2);
                                } else if running {
                                    self.chip(ui, icon::CHECK_CIRCLE, &self.t.get("running"), l.good);
                                } else {
                                    self.chip(ui, icon::ERROR, &self.t.get("stopped"), l.danger);
                                }
                            });
                        });
                    });
                    if loaded && public {
                        ui.add_space(10.0);
                        self.info_row(ui, icon::WARNING, l.warn, &self.t.get("public_title"), &self.t.get("public_net"));
                    }
                    ui.add_space(12.0);
                    let items: u64 = disks.iter().filter_map(|d| d.items).sum();
                    let ready = disks.iter().filter(|d| d.state.as_deref() == Some("ready")).count();
                    let awake = disks.iter().filter(|d| d.awake).count();
                    // each number is a button to the section it counts (owner, 2026-12-18)
                    let mut go: Option<Page> = None;
                    // a 2 x 2 grid: two equal columns, two rows of equal cards (owner: keep the boxes aligned)
                    pairs(ui, 4, 10.0, |ui, i| {
                        let (g, value, what, to) = match i {
                            0 => (icon::HARD_DRIVE, format!("{ready} / {}", disks.len()), self.t.get("stat_disks"), Page::Disks),
                            1 => (icon::SEARCH, if loaded { group(items) } else { "…".into() }, self.t.get("stat_items"), Page::Disks),
                            2 => (icon::COFFEE, awake.to_string(), self.t.get("stat_awake"), Page::Disks),
                            _ => (icon::LAPTOP_MAC, self.t.get("stat_mac_value"), self.t.get("stat_mac"), Page::Mac),
                        };
                        if self.stat(ui, g, &value, &what) {
                            go = Some(to);
                        }
                    });
                    if let Some(p) = go {
                        self.page = p;
                    }
                    self.section(ui, &self.t.get("maintenance"));
                    let mut update = false;
                    let mut uninstall = false;
                    self.row(ui, icon::SYNC, l.text2, &self.t.get("update_title"), &self.t.get("update_sub"), |ui| {
                        update = self.button(ui, None, &self.t.get("btn_update"), 1, true);
                    });
                    ui.add_space(8.0);
                    self.row(ui, icon::DELETE, l.danger, &self.t.get("uninstall_row"), &self.t.get("uninstall_sub"), |ui| {
                        uninstall = self.button(ui, None, &self.t.get("btn_uninstall"), 2, true);
                    });
                    if update {
                        self.page = Page::Installing;
                        self.start_install(ui.ctx());
                    }
                    if uninstall {
                        self.page = Page::ConfirmUninstall;
                    }
                });
            }
            Page::Disks => {
                let (disks, loaded) = {
                    let s = lock(&self.shared);
                    (s.disks.clone(), s.loaded)
                };
                self.title(ui, &self.t.get("disks_title"), &self.t.get("disks_sub"));
                if !loaded {
                    ui.label(RichText::new(self.t.get("checking")).color(l.text2));
                    return;
                }
                let mut toggles: Vec<(String, bool)> = Vec::new();
                egui::ScrollArea::vertical().auto_shrink([false, false]).show(ui, |ui| {
                    pairs(ui, disks.len(), 12.0, |ui, k| {
                        let d = &disks[k];
                            {
                                self.card(ui, |ui| {
                                    ui.horizontal(|ui| {
                                        ui.spacing_mut().item_spacing.x = 12.0;
                                        ui.label(glyph(icon::HARD_DRIVE, 30.0, l.accent));
                                        ui.vertical(|ui| {
                                            ui.spacing_mut().item_spacing.y = 1.0;
                                            ui.label(strong(&d.letter, 18.0, l.text));
                                            let label = if d.label.is_empty() { self.t.get("no_label") } else { d.label.clone() };
                                            ui.add(egui::Label::new(RichText::new(label).size(13.0).color(l.text2)).truncate());
                                        });
                                    });
                                    ui.add_space(10.0);
                                    ui.horizontal_wrapped(|ui| {
                                        ui.spacing_mut().item_spacing = Vec2::new(6.0, 6.0);
                                        self.state_chip(ui, d);
                                        if let Some(n) = d.items {
                                            ui.label(RichText::new(self.t.fill("items", &[("n", &group(n))])).size(13.0).color(l.text2));
                                        }
                                    });
                                    ui.add_space(6.0);
                                    if d.shares.is_empty() {
                                        self.chip(ui, icon::WARNING, &self.t.get("not_shared"), l.warn);
                                    } else {
                                        self.chip(ui, icon::FOLDER_SHARED, &self.t.fill("shared_as", &[("share", &d.shares.join(", "))]), l.good);
                                    }
                                    if self.managing {
                                        ui.add_space(12.0);
                                        ui.separator();
                                        ui.add_space(6.0);
                                        let mut on = d.awake;
                                        ui.horizontal(|ui| {
                                            ui.spacing_mut().item_spacing.x = 8.0;
                                            ui.label(glyph(icon::COFFEE, 18.0, l.text2));
                                            ui.label(RichText::new(self.t.get("keep_awake")).size(13.5).color(l.text));
                                            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                                if self.toggle(ui, &mut on).changed() {
                                                    toggles.push((d.letter.clone(), on));
                                                }
                                            });
                                        });
                                    }
                                });
                            }
                    });
                    ui.add_space(12.0);
                    if self.managing {
                        ui.label(RichText::new(self.t.get("keep_awake_sub")).size(12.5).color(l.text3));
                        ui.add_space(8.0);
                    }
                    if disks.iter().any(|d| d.shares.is_empty()) {
                        let r = ui.link(RichText::new(self.t.get("how_to_share")).size(13.0).color(l.accent)).on_hover_cursor(egui::CursorIcon::PointingHand);
                        if r.clicked() {
                            self.how_to_share = !self.how_to_share;
                        }
                        if self.how_to_share {
                            ui.add_space(6.0);
                            self.card(ui, |ui| {
                                ui.label(RichText::new(self.t.get("how_to_share_steps")).size(13.0).color(l.text2));
                            });
                        }
                    }
                });
                // a disk kept awake or let sleep: the running service reads the choice within seconds
                if !toggles.is_empty() {
                    let mut k = crate::keepawake::load(&self.data);
                    for (letter, on) in toggles {
                        k.letters.retain(|x| !x.eq_ignore_ascii_case(&letter));
                        if on {
                            k.letters.push(letter.clone());
                        }
                        if let Some(d) = lock(&self.shared).disks.iter_mut().find(|d| d.letter == letter) {
                            d.awake = on;
                        }
                    }
                    let _ = crate::keepawake::save(&self.data, &k);
                }
            }
            Page::Mac => {
                self.title(ui, &self.t.get("mac_title"), &self.t.get("mac_sub"));
                let address = format!("smb://{}", self.pc);
                let mut copy = false;
                egui::ScrollArea::vertical().auto_shrink([false, false]).show(ui, |ui| {
                    self.card(ui, |ui| {
                        ui.horizontal(|ui| {
                            ui.vertical(|ui| {
                                ui.spacing_mut().item_spacing.y = 4.0;
                                ui.label(RichText::new(self.t.get("mac_address")).size(12.5).color(l.text2));
                                ui.label(RichText::new(&address).monospace().size(20.0).color(l.text));
                            });
                            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                let copied = self.copied.is_some_and(|t| t.elapsed() < Duration::from_secs(2));
                                let label = if copied { self.t.get("copied") } else { self.t.get("copy") };
                                if self.button(ui, Some(if copied { icon::CHECK } else { icon::CONTENT_COPY }), &label, 1, true) {
                                    copy = true;
                                }
                            });
                        });
                    });
                    ui.add_space(12.0);
                    for (n, key, g) in [("1", "mac_step_1", icon::LAPTOP_MAC), ("2", "mac_step_2", icon::BOLT)] {
                        self.card(ui, |ui| {
                            ui.horizontal(|ui| {
                                ui.spacing_mut().item_spacing.x = 12.0;
                                ui.label(strong(n, 18.0, l.accent));
                                ui.label(glyph(g, 20.0, l.text2));
                                ui.add(egui::Label::new(RichText::new(self.t.get(key)).size(14.0).color(l.text)).wrap());
                            });
                        });
                        ui.add_space(8.0);
                    }
                    if self.managing {
                        self.section(ui, &self.t.get("macs_title"));
                        // one row per Mac, each with its own Disconnect (owner, 2026-12-18); then the earlier pairing
                        // (Macs that still use the shared key) and, last, Disconnect every Mac
                        let macs = lock(&self.shared).macs.clone();
                        let now = crate::macs::now();
                        let mut gone: Option<String> = None;
                        let mut shared_off = false;
                        if macs.macs.is_empty() && macs.shared_key_seen.is_none() {
                            ui.label(RichText::new(self.t.get("macs_none")).size(13.0).color(l.text3));
                            ui.add_space(8.0);
                        }
                        for m in &macs.macs {
                            let name = if m.name.is_empty() { m.address.clone() } else { m.name.clone() };
                            let sub = self.t.fill("mac_row_sub", &[("address", &m.address), ("seen", &self.ago(now, m.last_seen))]);
                            self.row(ui, icon::LAPTOP_MAC, l.accent, &name, &sub, |ui| {
                                if self.button(ui, None, &self.t.get("btn_disconnect"), 2, true) {
                                    gone = Some(m.id.clone());
                                }
                            });
                            ui.add_space(8.0);
                        }
                        if let Some((address, when)) = &macs.shared_key_seen {
                            let sub = self.t.fill("legacy_sub", &[("address", address), ("seen", &self.ago(now, *when))]);
                            self.row(ui, icon::LAPTOP_MAC, l.text2, &self.t.get("legacy_title"), &sub, |ui| {
                                shared_off = self.button(ui, None, &self.t.get("btn_disconnect"), 2, !lock(&self.shared).busy);
                            });
                            ui.add_space(8.0);
                        }
                        if let Some(id) = gone {
                            let _ = crate::macs::remove(&self.data, &id);
                            lock(&self.shared).macs.macs.retain(|x| x.id != id);
                        }
                        if shared_off {
                            // a new shared key: the earlier pairings stop, each Mac with its own key goes on
                            lock(&self.shared).busy = true;
                            let (data, shared, ctx) = (self.data.clone(), self.shared.clone(), ui.ctx().clone());
                            std::thread::spawn(move || {
                                let _ = setup::new_pairing(&data);
                                let _ = crate::macs::forget_shared(&data);
                                lock(&shared).macs.shared_key_seen = None;
                                lock(&shared).busy = false;
                                ctx.request_repaint();
                            });
                        }
                        ui.add_space(6.0);
                        let done = self.disconnected.is_some_and(|t| t.elapsed() < Duration::from_secs(120));
                        let mut ask = false;
                        if done {
                            self.info_row(ui, icon::CHECK_CIRCLE, l.good, &self.t.get("disconnect_done"), &self.t.get("disconnect_done_sub"));
                        } else {
                            self.row(ui, icon::LINK_OFF, l.text2, &self.t.get("disconnect_row"), &self.t.get("disconnect_sub"), |ui| {
                                ask = self.button(ui, None, &self.t.get("btn_disconnect"), 2, true);
                            });
                        }
                        if ask {
                            self.page = Page::ConfirmDisconnect;
                        }
                    }
                });
                if copy {
                    setup::copy_text(&address);
                    self.copied = Some(Instant::now());
                }
            }
            Page::ConfirmUninstall | Page::ConfirmDisconnect => {
                let (t, b) = if self.page == Page::ConfirmUninstall { ("uninstall_title", "uninstall_body") } else { ("disconnect_title", "disconnect_body") };
                self.title(ui, &self.t.get(t), "");
                self.card(ui, |ui| {
                    ui.horizontal(|ui| {
                        ui.spacing_mut().item_spacing.x = 12.0;
                        ui.label(glyph(icon::WARNING, 24.0, l.warn));
                        ui.add(egui::Label::new(RichText::new(self.t.get(b)).size(14.0).color(l.text)).wrap());
                    });
                });
                if self.page == Page::ConfirmUninstall {
                    // the settings stay unless the user asks: a switch, off by default
                    ui.add_space(10.0);
                    let mut erase = self.erase_data;
                    self.card(ui, |ui| {
                        ui.horizontal(|ui| {
                            ui.spacing_mut().item_spacing.x = 12.0;
                            ui.label(glyph(icon::DELETE, 22.0, if erase { l.danger } else { l.text3 }));
                            let words = (ui.available_width() - 70.0).max(120.0);
                            ui.vertical(|ui| {
                                ui.set_width(words);
                                ui.spacing_mut().item_spacing.y = 2.0;
                                ui.add(egui::Label::new(strong(&self.t.get("erase_title"), 14.5, l.text)).wrap());
                                ui.add(egui::Label::new(RichText::new(self.t.get("erase_sub")).size(13.0).color(l.text2)).wrap());
                            });
                            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                self.toggle(ui, &mut erase);
                            });
                        });
                    });
                    self.erase_data = erase;
                }
                if lock(&self.shared).busy {
                    ui.add_space(12.0);
                    ui.horizontal(|ui| {
                        ui.label(glyph(icon::PROGRESS_ACTIVITY, 18.0, l.accent));
                        ui.label(RichText::new(self.t.get("working")).color(l.text2));
                    });
                }
            }
            Page::Uninstalled => {
                self.title(ui, &self.t.get("uninstalled_title"), "");
                self.card(ui, |ui| {
                    self.line(ui, icon::CHECK_CIRCLE, l.good, &self.t.get("uninstalled_1"));
                    self.line(ui, icon::BLOCK, l.text2, &self.t.get("uninstalled_2"));
                    self.line(ui, icon::INFO, l.text2, &self.t.get("uninstalled_3"));
                });
            }
        }
    }

    /// The bar at the bottom: only where there is a step to take (installing, confirming). Installed, each action lives on
    /// the page it belongs to, and the window closes like any other.
    fn has_actions(&self) -> bool {
        !(self.managing && matches!(self.page, Page::Overview | Page::Disks | Page::Mac))
    }

    fn actions(&mut self, ui: &mut egui::Ui) {
        let close = |ui: &mut egui::Ui| ui.ctx().send_viewport_cmd(egui::ViewportCommand::Close);
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            ui.spacing_mut().item_spacing.x = 10.0;
            let (busy, result) = {
                let s = lock(&self.shared);
                (s.busy, s.result.clone())
            };
            match self.page {
                Page::Welcome => {
                    if self.button(ui, Some(icon::DOWNLOAD), &self.t.get("btn_install"), 0, true) {
                        self.page = Page::Installing;
                        self.start_install(ui.ctx());
                    }
                    if self.button(ui, None, &self.t.get("btn_cancel"), 1, true) {
                        close(ui);
                    }
                }
                Page::Installing => match result {
                    Some(Ok(())) => {
                        if self.button(ui, None, &self.t.get("btn_continue"), 0, true) {
                            self.page = if self.managing { Page::Overview } else { Page::Disks };
                            self.refresh(ui.ctx());
                        }
                    }
                    Some(Err(_)) => {
                        if self.button(ui, Some(icon::SYNC), &self.t.get("btn_retry"), 0, true) {
                            self.start_install(ui.ctx());
                        }
                        let back = if self.managing { "btn_back" } else { "btn_close" };
                        if self.button(ui, None, &self.t.get(back), 1, true) {
                            if self.managing {
                                self.page = Page::Overview;
                            } else {
                                close(ui);
                            }
                        }
                    }
                    None => {
                        self.button(ui, None, &self.t.get("btn_continue"), 0, false);
                    }
                },
                Page::Disks => {
                    if self.button(ui, None, &self.t.get("btn_continue"), 0, true) {
                        self.page = Page::Mac;
                    }
                }
                Page::Mac => {
                    if self.button(ui, Some(icon::CHECK), &self.t.get("btn_finish"), 0, true) {
                        close(ui);
                    }
                }
                Page::Overview => {}
                Page::ConfirmUninstall | Page::ConfirmDisconnect => {
                    let uninstall = self.page == Page::ConfirmUninstall;
                    let b = if uninstall { "btn_uninstall" } else { "btn_disconnect" };
                    if self.button(ui, Some(if uninstall { icon::DELETE } else { icon::LINK_OFF }), &self.t.get(b), 2, !busy) {
                        lock(&self.shared).busy = true;
                        let (data, shared, ctx, erase) = (self.data.clone(), self.shared.clone(), ui.ctx().clone(), self.erase_data);
                        std::thread::spawn(move || {
                            if uninstall {
                                setup::uninstall_all(&data, erase);
                            } else {
                                let _ = setup::new_pairing(&data);
                                let _ = crate::macs::clear(&data);
                            }
                            lock(&shared).busy = false;
                            ctx.request_repaint();
                        });
                        self.after_confirm = Some(uninstall);
                    }
                    if self.button(ui, None, &self.t.get("btn_back"), 1, !busy) {
                        self.page = if uninstall { Page::Overview } else { Page::Mac };
                    }
                }
                Page::Uninstalled => {
                    if self.button(ui, None, &self.t.get("btn_close"), 0, true) {
                        close(ui);
                    }
                }
            }
        });
    }
}

/// "1868346" → "1,868,346" (the thousands marked as the language does is not worth a library here: a thin space).
fn group(n: u64) -> String {
    let s = n.to_string();
    let mut out = String::new();
    for (i, c) in s.chars().enumerate() {
        if i > 0 && (s.len() - i) % 3 == 0 {
            out.push('\u{202F}');
        }
        out.push(c);
    }
    out
}

impl eframe::App for Window {
    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        let l = self.look;
        // a confirmed action ended: uninstalled, or every Mac disconnected (back to the overview)
        if let Some(uninstall) = self.after_confirm {
            let finished = !lock(&self.shared).busy;
            if finished {
                self.after_confirm = None;
                if uninstall {
                    self.page = Page::Uninstalled;
                } else {
                    self.page = Page::Mac;
                    self.disconnected = Some(Instant::now());
                    self.refresh(ui.ctx());
                }
            }
        }
        if lock(&self.shared).busy || (self.page == Page::Installing && lock(&self.shared).result.is_none()) {
            ui.ctx().request_repaint_after(Duration::from_millis(120));
        }
        // installed: what the server holds, asked again every 3 s (and the window wakes for it)
        if self.managing && self.page != Page::Uninstalled {
            if self.asked.elapsed() >= Duration::from_secs(3) {
                self.asked = Instant::now();
                self.refresh(ui.ctx());
            }
            ui.ctx().request_repaint_after(Duration::from_secs(3));
        }
        // small screens and big scales: under 800 points the rail shrinks to its icons and the margins get smaller
        let compact = ui.ctx().content_rect().width() < 800.0;
        egui::Panel::left("rail")
            .exact_size(if compact { 64.0 } else { 220.0 })
            .resizable(false)
            .frame(egui::Frame::new().fill(l.rail).inner_margin(Margin::same(if compact { 10 } else { 18 })))
            .show(ui, |ui| self.rail(ui));
        if self.has_actions() {
            egui::Panel::bottom("actions")
                .exact_size(64.0)
                .resizable(false)
                .frame(egui::Frame::new().fill(l.bg).stroke(Stroke::new(1.0, l.border)).inner_margin(Margin::symmetric(if compact { 16 } else { 24 }, 14)))
                .show(ui, |ui| self.actions(ui));
        }
        egui::CentralPanel::default()
            .frame(egui::Frame::new().fill(l.bg).inner_margin(if compact { Margin::symmetric(18, 18) } else { Margin::symmetric(32, 28) }))
            .show(ui, |ui| self.page(ui));
    }
}

/// Where and how big the window opens: never bigger than the screen it opens on (owner, 2026-12-18: an 800 x 600 screen too).
/// Sizes are Windows points (pixels at 100 %, more at 125 % and up).
struct Fit {
    size: Vec2,
    min: Vec2,
    pos: egui::Pos2,
    /// 1 normally; only a simulated screen (RFP_SIMULATE_SCREEN, for tests) draws bigger
    zoom: f32,
}

impl Fit {
    /// The usable part of the monitor under the mouse (without the taskbar), from Windows.
    /// When Windows does not say, a small screen is assumed (800 x 600 at 100 %): small, never giant.
    fn measure() -> Fit {
        use windows::Win32::Foundation::POINT;
        use windows::Win32::Graphics::Gdi::{GetMonitorInfoW, MonitorFromPoint, MONITORINFO, MONITOR_DEFAULTTONEAREST};
        use windows::Win32::UI::HiDpi::{GetDpiForMonitor, SetProcessDpiAwarenessContext, DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2, MDT_EFFECTIVE_DPI};
        use windows::Win32::UI::WindowsAndMessaging::GetCursorPos;
        // (left, top, width, height) in pixels, and the scale (1.0 = 100 %)
        let (mut area, mut scale) = ((0.0f32, 0.0f32, 800.0f32, 552.0f32), 1.0f32);
        unsafe {
            // pixels, not the 96-dpi guess Windows gives a program that has not said it knows the scale
            // (the window library says the same a moment later; saying it first is harmless)
            let _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
            let mut p = POINT::default();
            let _ = GetCursorPos(&mut p);
            let m = MonitorFromPoint(p, MONITOR_DEFAULTTONEAREST);
            let mut info = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
            if GetMonitorInfoW(m, &mut info).as_bool() {
                let r = info.rcWork;
                if r.right > r.left && r.bottom > r.top {
                    area = (r.left as f32, r.top as f32, (r.right - r.left) as f32, (r.bottom - r.top) as f32);
                }
                let (mut dx, mut dy) = (96u32, 96u32);
                if GetDpiForMonitor(m, MDT_EFFECTIVE_DPI, &mut dx, &mut dy).is_ok() && dx >= 48 {
                    scale = dx as f32 / 96.0;
                }
            }
        }
        // a test: "800x600@125" = that screen at that scale, drawn in the top-left corner of the real one
        let mut zoom = 1.0;
        let (left, top) = (area.0 / scale, area.1 / scale);
        let (mut w, mut h) = (area.2 / scale, area.3 / scale);
        if let Some((sw, sh, sp)) = std::env::var("RFP_SIMULATE_SCREEN").ok().and_then(|v| {
            let (dims, pct) = v.split_once('@').unwrap_or((v.as_str(), "100"));
            let (a, b) = dims.split_once('x')?;
            Some((a.parse::<f32>().ok()?, b.parse::<f32>().ok()?, pct.parse::<f32>().ok()?))
        }) {
            let s = (sp / 100.0).max(0.5);
            zoom = s / scale;
            (w, h) = (sw / s, (sh - 48.0 * s) / s);
        }
        Fit::within(left, top, w, h, zoom)
    }

    /// The window inside a usable area of w x h points: 960 x 660 when there is room, at most 92 % of it otherwise,
    /// centred; the smallest size never bigger than that. Points of the page (`zoom` turns them into Windows points).
    fn within(left: f32, top: f32, w: f32, h: f32, zoom: f32) -> Fit {
        const TITLE_BAR: f32 = 32.0;
        let width = 960.0f32.min(w * 0.92).floor();
        let height = 660.0f32.min(h * 0.92 - TITLE_BAR).max(200.0).floor();
        Fit {
            size: Vec2::new(width, height) * zoom,
            min: Vec2::new(480.0f32.min(width), 360.0f32.min(height)) * zoom,
            pos: egui::pos2(left + (w - width) * zoom / 2.0, top + ((h - height - TITLE_BAR) * zoom / 2.0).max(0.0)),
            zoom,
        }
    }
}

/// Opens the window. `false` when it could not (no graphics): the caller falls back to Windows' own dialogs.
pub fn run(data: &Path, uninstall: bool) -> bool {
    let installed = setup::is_installed();
    let title = "RustFilesPlus Server";
    let fit = Fit::measure();
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_title(title)
            // the RustFilesPlus icon in the title bar and the taskbar (128 px, straight RGBA from macos/rustfilesplus-logo.svg)
            .with_icon(egui::IconData { rgba: include_bytes!("../assets/icon-128.rgba").to_vec(), width: 128, height: 128 })
            .with_inner_size(fit.size)
            .with_min_inner_size(fit.min)
            .with_position(fit.pos),
        ..Default::default()
    };
    let data = data.to_path_buf();
    eframe::run_native(
        title,
        options,
        Box::new(move |cc| {
            fonts(&cc.egui_ctx);
            if fit.zoom != 1.0 {
                cc.egui_ctx.set_zoom_factor(fit.zoom);
            }
            let look = Look::windows();
            let mut v = if look.dark { egui::Visuals::dark() } else { egui::Visuals::light() };
            v.panel_fill = look.bg;
            v.selection.bg_fill = look.accent;
            v.hyperlink_color = look.accent;
            cc.egui_ctx.set_visuals(v);
            // text is read, not selected: no text cursor over labels (owner, 2026-12-18)
            cc.egui_ctx.global_style_mut(|s| s.interaction.selectable_labels = false);
            // a page taller than the window gets a scroll bar of its own, beside the cards, not over their edge
            cc.egui_ctx.global_style_mut(|s| {
                s.spacing.scroll = egui::style::ScrollStyle::solid();
                s.spacing.scroll.bar_inner_margin = 8.0;
            });
            let w = Window {
                t: Texts::load(),
                look,
                data: data.clone(),
                pc: std::env::var("COMPUTERNAME").unwrap_or_else(|_| "this-pc".into()),
                managing: installed,
                page: match (installed, uninstall) {
                    (true, true) => Page::ConfirmUninstall,
                    (true, false) => Page::Overview,
                    (false, _) => Page::Welcome,
                },
                shared: Default::default(),
                copied: None,
                how_to_share: false,
                started_install: false,
                after_confirm: None,
                disconnected: None,
                erase_data: false,
                asked: Instant::now(),
                asking: Default::default(),
            };
            if installed {
                w.refresh(&cc.egui_ctx);
            }
            Ok(Box::new(w))
        }),
    )
    .is_ok()
}
