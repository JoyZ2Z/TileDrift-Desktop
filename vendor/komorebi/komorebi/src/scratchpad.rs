//! Manual and rule-based membership. A shown member is one native float;
//! a parked member is hidden, detached and never routed to its former desk.
use crate::core::ScratchpadAction as Action;
use crate::core::config_generation::MatchingRule;
use crate::styles::{ExtendedWindowStyle as Ex, WindowStyle as Style};
use crate::window::{RuleDebug, Window, should_act};
use std::collections::BTreeSet;
use std::io::Read;
use std::path::Path;
use std::sync::LazyLock;

pub(crate) static RULES: parking_lot::Mutex<Vec<MatchingRule>> =
    parking_lot::Mutex::new(Vec::new());

#[derive(Debug, Eq, PartialEq, Ord, PartialOrd, serde::Serialize, serde::Deserialize)]
struct RememberedApp {
    exe: String,
    class: String,
}

impl RememberedApp {
    fn new(exe: &str, class: &str) -> Self {
        // WPF appends a per-window identifier to this otherwise stable class.
        let class = if class.starts_with("HwndWrapper[") {
            class.split_once(";;").map_or(class, |(prefix, _)| prefix)
        } else {
            class
        };
        Self {
            exe: exe.to_ascii_lowercase(),
            class: class.to_ascii_lowercase(),
        }
    }

    fn from_window(win: Window) -> Option<Self> {
        let class = win.class().ok()?;
        if class == "#32770"
            || WindowsApi::has_owner(win.hwnd)
            || win.style().ok()?.contains(Style::CHILD)
            || win
                .ex_style()
                .ok()?
                .intersects(Ex::TOOLWINDOW | Ex::NOACTIVATE | Ex::DLGMODALFRAME)
        {
            return None;
        }
        Some(Self::new(&win.exe().ok()?, &class))
    }
}

fn remembered_path() -> std::path::PathBuf {
    crate::DATA_DIR.join("scratchpad-apps.json")
}

const MAX_RULE_BYTES: usize = 1024 * 1024;

fn read_remembered(path: &Path) -> color_eyre::Result<BTreeSet<RememberedApp>> {
    match std::fs::File::open(path) {
        Ok(file) => {
            let mut data = Vec::new();
            file.take(MAX_RULE_BYTES as u64 + 1)
                .read_to_end(&mut data)?;
            color_eyre::eyre::ensure!(
                data.len() <= MAX_RULE_BYTES,
                "Scratchpad rule file is too large"
            );
            Ok(serde_json::from_slice(
                data.strip_prefix(b"\xef\xbb\xbf").unwrap_or(&data),
            )?)
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(BTreeSet::new()),
        Err(e) => Err(e.into()),
    }
}

static REMEMBERED: LazyLock<parking_lot::Mutex<BTreeSet<RememberedApp>>> = LazyLock::new(|| {
    let apps = read_remembered(&remembered_path()).unwrap_or_else(|e| {
        tracing::warn!("could not read Scratchpad whitelist: {e}");
        BTreeSet::new()
    });
    parking_lot::Mutex::new(apps)
});

fn update_remembered(
    path: &Path,
    app: RememberedApp,
    add: bool,
) -> color_eyre::Result<BTreeSet<RememberedApp>> {
    // Keep the previous whitelist intact if reading or saving fails.
    let mut apps = read_remembered(path)?;
    let changed = if add {
        apps.insert(app)
    } else {
        apps.remove(&app)
    };
    if changed {
        let data = serde_json::to_vec_pretty(&apps)?;
        color_eyre::eyre::ensure!(
            data.len() <= MAX_RULE_BYTES,
            "Scratchpad rule file is too large"
        );
        crate::state::save_json(path, &data)?;
    }
    Ok(apps)
}

fn remember(app: Option<RememberedApp>, add: bool) -> color_eyre::Result<()> {
    let Some(app) = app else { return Ok(()) };
    let mut remembered = REMEMBERED.lock();
    *remembered = update_remembered(&remembered_path(), app, add)?;
    Ok(())
}

fn main_surface(info: &RuleDebug) -> bool {
    let (Some(style), Some(ex), Some(class)) =
        (info.window_style, info.extended_window_style, info.class.as_deref())
    else {
        return false;
    };
    info.should_manage
        && !info.secondary()
        && (info.main_window_hint() || info.matches_managed_override.is_some())
        && !style.contains(Style::CHILD)
        && !ex.intersects(Ex::TOOLWINDOW | Ex::NOACTIVATE | Ex::DLGMODALFRAME)
        && !crate::windows_api::float_layer::dialog_surface(style, ex, class)
}

// A saved member predates any newly configured exclusions. Only a positive
// rule match can drop it here: a parked or minimized HWND may fail unrelated
// visibility and size checks during startup.
fn excluded_on_resume(info: &RuleDebug) -> bool {
    info.matches_ignore_identifier.is_some() && info.matches_managed_override.is_none()
}

fn rule_matches(info: &RuleDebug) -> bool {
    if !main_surface(info) {
        return false;
    }
    let (Some(title), Some(exe), Some(class), Some(path)) =
        (&info.title, &info.exe_name, &info.class, &info.path)
    else {
        return false;
    };
    // Same lock order as config reload. Reuse admission metadata and compiled regexes.
    let regex = crate::REGEX_IDENTIFIERS.lock();
    let rules = RULES.lock();
    !rules.is_empty() && should_act(title, exe, class, path, &rules, &regex).is_some()
}

fn remembered_app(info: &RuleDebug) -> bool {
    main_surface(info)
        && info
            .exe_name
            .as_ref()
            .zip(info.class.as_ref())
            .is_some_and(|(exe, class)| REMEMBERED.lock().contains(&RememberedApp::new(exe, class)))
}
use crate::window_manager::WindowManager;
use crate::windows_api::WindowsApi;
use crate::windows_api::float_layer::{exclude_parked, reveal_parked};
use crate::workspace::{Workspace, WorkspaceLayer};

#[derive(Debug, Clone, Copy)]
struct Entry {
    hwnd: isize,
    pid: u32,
    tiled: bool,
    hidden: bool,
}

impl Entry {
    fn live(self) -> bool {
        self.pid != 0
            && WindowsApi::is_window(self.hwnd)
            && Window::from(self.hwnd).process_id() == self.pid
    }
}

// Only saved on an orderly, same-session restart. A bare HWND from a
// notification or an old dump is never authority to hide a window.
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[cfg_attr(feature = "schemars", derive(schemars::JsonSchema))]
pub(crate) struct RestartMember {
    hwnd: isize,
    pid: u32,
    exe: String,
    hidden: bool,
    tiled: bool,
    rank: usize,
}

#[derive(Debug)]
struct PadCycle {
    order: std::collections::VecDeque<isize>,
    preview: Option<isize>,
}

#[derive(Default, Debug)]
pub(crate) struct Scratchpad {
    // A manual removal wins over delayed Show events, until this HWND dies.
    opted_out: std::collections::HashMap<isize, u32>,
    entries: Vec<Entry>, // insertion order, never shuffled by focus
    recent: Vec<isize>,  // least to most recently used, bounded by membership
    cycle_serial: u64,
    cycle: Option<PadCycle>,
}

impl Scratchpad {
    pub(crate) fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }
    pub(crate) fn owns(&self, h: isize) -> bool {
        self.get(h).is_some_and(Entry::live)
    }
    pub(crate) fn handles(&self) -> Vec<isize> {
        self.entries.iter().map(|e| e.hwnd).collect()
    }
    fn get(&self, h: isize) -> Option<Entry> {
        self.entries.iter().copied().find(|e| e.hwnd == h)
    }
    pub(crate) fn contains(&self, h: isize) -> bool {
        self.get(h).is_some()
    }
    pub(crate) fn parked(&self, h: isize) -> bool {
        self.get(h).is_some_and(|e| e.hidden)
    }
    pub(crate) fn candidate(&self, win: Window, info: &RuleDebug) -> Option<u32> {
        if self.contains(win.hwnd)
            || !(rule_matches(info) || remembered_app(info))
            || WindowsApi::has_owner(win.hwnd)
            || win.is_maximized()
            || !win.is_visible()
            || win.is_miminized()
            || win.is_cloaked().unwrap_or(true)
            || crate::native_fullscreen::active(win.hwnd)
        {
            return None;
        }
        let pid = win.process_id();
        (pid != 0 && self.opted_out.get(&win.hwnd) != Some(&pid)).then_some(pid)
    }

    pub(crate) fn manual_remove(&mut self, h: isize) {
        if let Some(entry) = self.get(h) {
            self.opted_out.insert(h, entry.pid);
        }
        self.forget(h);
    }

    pub(crate) fn destroyed(&mut self, h: isize) {
        self.opted_out.remove(&h);
    }

    pub(crate) fn register(&mut self, h: isize, pid: u32, tiled: bool) {
        self.opted_out.remove(&h);
        if !self.contains(h) {
            self.entries.push(Entry {
                hwnd: h,
                pid,
                tiled,
                hidden: false,
            });
            self.recent.push(h);
        }
    }
    fn mark(&mut self, h: isize, hidden: bool) {
        if let Some(e) = self.entries.iter_mut().find(|e| e.hwnd == h) {
            e.hidden = hidden;
        }
    }
    pub(crate) fn focused(&mut self, h: isize) {
        // Both run_pad and the subsequent WinEvent report the preview as
        // focused. Only the final selection should change the next round.
        if self.cycle.as_ref().is_some_and(|c| c.preview == Some(h))
            || !self.get(h).is_some_and(|e| !e.hidden)
        {
            return;
        }
        self.cycle = None;
        if self.recent.last() != Some(&h) {
            self.recent.retain(|&other| other != h);
            self.recent.push(h);
        }
    }

    pub(crate) fn begin_cycle(&mut self, connection: u64) -> bool {
        if connection <= self.cycle_serial {
            return connection == self.cycle_serial && self.cycle.is_some();
        }
        // A fast second tap may reach this lock before the old EOF.
        self.finish_cycle(self.cycle_serial);
        self.cycle_serial = connection;
        let mut order: std::collections::VecDeque<_> = self.recent.iter().rev().copied().collect();
        if order.is_empty() {
            return false;
        }
        order.rotate_left(1);
        self.cycle = Some(PadCycle {
            order,
            preview: None,
        });
        true
    }

    fn advance_cycle(&mut self) -> Option<isize> {
        let cycle = self.cycle.as_mut()?;
        let next = cycle.order.pop_front()?;
        cycle.order.push_back(next);
        Some(next)
    }

    // A failed restore may advance the cursor, never the selection committed on Win-up.
    fn confirm_preview(&mut self, h: isize) {
        if let Some(cycle) = &mut self.cycle {
            cycle.preview = Some(h);
        }
    }

    pub(crate) fn finish_cycle(&mut self, connection: u64) {
        if self.cycle_serial == connection
            && let Some(h) = self.cycle.take().and_then(|c| c.preview)
        {
            self.focused(h);
        }
    }

    pub(crate) fn forget(&mut self, h: isize) {
        self.entries.retain(|e| e.hwnd != h);
        self.recent.retain(|&other| other != h);
        if let Some(cycle) = &mut self.cycle {
            cycle.order.retain(|&other| other != h);
            if cycle.preview == Some(h) {
                cycle.preview = None;
            }
        }
    }
    pub(crate) fn for_restart(&self) -> Vec<RestartMember> {
        self.entries
            .iter()
            .filter(|e| e.live())
            .filter_map(|e| {
                Some(RestartMember {
                    hwnd: e.hwnd,
                    pid: e.pid,
                    exe: Window::from(e.hwnd).exe().ok()?,
                    hidden: e.hidden,
                    tiled: e.tiled,
                    rank: self.recent.iter().position(|&h| h == e.hwnd)?,
                })
            })
            .collect()
    }

    pub(crate) fn restore_on_exit(&mut self) {
        for e in self.entries.drain(..) {
            if e.hidden && e.live() {
                reveal_member(e.hwnd);
            }
        }
        self.recent.clear();
        self.cycle = None;
    }

    // None = stale/unsupported command, empty list = hide. Visibility,
    // not foreground focus, controls both toggles.
    fn desired(&self, action: Action) -> Option<Vec<isize>> {
        let ids = self.handles();
        let n = ids.len();
        if n == 0 {
            return None;
        }
        let last = self
            .recent
            .last()
            .copied()
            .and_then(|h| ids.iter().position(|&i| i == h))
            .unwrap_or(n - 1);
        let open = self.entries.iter().filter(|e| !e.hidden).count();
        Some(match action {
            Action::Recent if open > 0 => vec![],
            Action::Recent => vec![ids[last]],
            Action::All if open == n => vec![],
            Action::All => ids,
            Action::Next => vec![ids[(last + 1) % n]],
            Action::Previous => vec![ids[(last + n - 1) % n]],
            Action::Pick(h) if self.parked(h) => vec![h],
            Action::Pick(h) if self.contains(h) => self
                .entries
                .iter()
                .filter(|e| !e.hidden && e.hwnd != h)
                .map(|e| e.hwnd)
                .collect(),
            Action::Activate(h) if self.contains(h) => vec![h],
            _ => return None,
        })
    }
}

// The PARK property recovers a native hide even across a daemon crash.
// Only the fallback path also owns a shell hide. A freshly shown HWND may
// not yet have an ApplicationView, so don't ask Shell to uncloak it twice.
pub(crate) fn reveal_member(h: isize) -> bool {
    if !reveal_parked(h) {
        return false;
    }
    let shell_hidden = crate::HIDDEN_HWNDS.lock().contains(&h);
    if !shell_hidden {
        return true;
    }
    let _pause = crate::window::DwmTransitionPause::for_scratchpad(h);
    Window::from(h).restore_real(false)
}

// Remove only this member. Never change focus in a workspace where a
// different float is active and never move a tile or its container.
fn detach_float(ws: &mut Workspace, h: isize) {
    if !ws.floating_windows().iter().any(|w| w.hwnd == h) {
        return;
    }
    let keep = ws.focused_floating_window().map(|w| w.hwnd);
    ws.floating_windows_mut().retain(|w| w.hwnd != h);
    let idx = ws
        .floating_windows()
        .iter()
        .position(|w| Some(w.hwnd) == keep)
        .unwrap_or_else(|| ws.floating_windows().len().saturating_sub(1));
    ws.floating_windows.focus(idx);
    if ws.floating_windows().is_empty() {
        ws.layer = WorkspaceLayer::Tiling;
    }
}

// Membership changes never park, center or reactivate the foreground HWND.
// None means the window no longer belongs to this workspace. Only a change
// to the tiled set requires a layout pass.
fn attach_visible(ws: &mut Workspace, h: isize) -> color_eyre::Result<Option<bool>> {
    let tiled = ws.container_idx_for_window(h).is_some();
    if tiled {
        ws.focus_container_by_window(h)?;
        ws.remember_tile_position(h);
        ws.new_floating_window()?;
    }
    let Some(idx) = ws.floating_windows().iter().position(|w| w.hwnd == h) else {
        return Ok(None);
    };
    ws.floating_windows.focus(idx);
    ws.layer = WorkspaceLayer::Floating;
    Ok(Some(tiled))
}

fn release_visible(ws: &mut Workspace, h: isize, tiled: bool) -> color_eyre::Result<Option<bool>> {
    let Some(idx) = ws.floating_windows().iter().position(|w| w.hwnd == h) else {
        return Ok(None);
    };
    if !tiled || !ws.tile {
        ws.floating_windows.focus(idx);
        ws.layer = WorkspaceLayer::Floating;
        return Ok(Some(false));
    }
    let Some(w) = ws.floating_windows_mut().remove(idx) else {
        return Ok(None);
    };
    if !ws.restore_minimized_tile(w) {
        ws.new_container_for_window(w);
    }
    ws.layer = WorkspaceLayer::Tiling;
    ws.focus_container_by_window(h)?;
    Ok(Some(true))
}

impl WindowManager {
    // Startup enumeration precedes the first live Show. Reconcile only
    // visible, single-window slots after restoring the same-session dump.
    pub fn adopt_startup_scratchpad(&mut self) {
        if RULES.lock().is_empty() && REMEMBERED.lock().is_empty() {
            return;
        }
        let foreground = WindowsApi::foreground_window().ok();
        for mon in self.monitors.elements_mut() {
            let Some(ws) = mon.focused_workspace_mut() else {
                continue;
            };
            if ws.monocle_container.is_some() || ws.maximized_window.is_some() {
                continue;
            }
            for w in ws.windows_on_show() {
                if self.scratchpad.contains(w.hwnd) {
                    continue;
                }
                let mut info = RuleDebug::default();
                if !w.should_manage(None, &mut info).unwrap_or(false) {
                    continue;
                }
                let Some(pid) = self.scratchpad.candidate(w, &info) else {
                    continue;
                };
                let mut tiled = false;
                if let Some(idx) = ws.container_idx_for_window(w.hwnd) {
                    let c = &ws.containers()[idx];
                    if c.windows().len() != 1 || c.locked {
                        continue;
                    }
                    let focus = ws.focused_container_idx();
                    if ws.remove_container_by_idx(idx).is_none() {
                        continue;
                    }
                    if !ws.containers().is_empty() {
                        ws.focus_container(
                            (focus - usize::from(idx < focus)).min(ws.containers().len() - 1),
                        );
                    }
                    ws.floating_windows_mut().push_back(w);
                    tiled = info.matches_floating_applications.is_none();
                }
                let Some(pos) = ws.floating_windows().iter().position(|v| v.hwnd == w.hwnd) else {
                    continue;
                };
                self.scratchpad.register(w.hwnd, pid, tiled);
                if foreground == Some(w.hwnd) || ws.containers().is_empty() {
                    ws.floating_windows.focus(pos);
                    ws.layer = WorkspaceLayer::Floating;
                }
            }
        }
        if let Some(h) = foreground {
            self.scratchpad.focused(h);
        }
    }

    pub(crate) fn resume_pad(&mut self, state: &mut crate::state::State) {
        if !self.scratchpad.is_empty() || state.restart_pad.is_empty() {
            return;
        }
        for e in &state.restart_pad {
            let h = e.hwnd;
            let win = Window::from(h);
            if !state.scratchpad.contains(&h)
                || self.scratchpad.contains(h)
                || e.pid == 0
                || e.exe.is_empty()
                || !win.is_window()
                || win.process_id() != e.pid
                || win.exe().as_ref().ok() != Some(&e.exe)
                || WindowsApi::has_owner(h)
            {
                continue;
            }
            let mut info = RuleDebug::default();
            let _ = win.should_manage(None, &mut info);
            if excluded_on_resume(&info) {
                for ws in state.monitors.elements_mut().iter_mut().flat_map(|m| m.workspaces_mut()) {
                    detach_float(ws, h);
                }
                continue;
            }
            let mut desks = state
                .monitors
                .elements()
                .iter()
                .flat_map(|m| m.workspaces());
            if e.hidden {
                if desks.any(|ws| ws.contains_window(h)) {
                    continue;
                }
            } else if !desks.any(|ws| ws.floating_windows().iter().any(|w| w.hwnd == h)) {
                continue;
            }
            self.scratchpad.register(h, e.pid, e.tiled);
            // A native minimize can survive restart even when the parked
            // cloak has been removed. Keep membership without activating it.
            if e.hidden || win.is_miminized() {
                if self.hide_pad_member(h).is_err() || !self.scratchpad.parked(h) {
                    self.scratchpad.forget(h);
                    continue;
                }
                // The window may have minimized after the snapshot was saved.
                // Don't let apply_state put that parked HWND back on its desk.
                if !e.hidden {
                    for desk in state
                        .monitors
                        .elements_mut()
                        .iter_mut()
                        .flat_map(|m| m.workspaces_mut())
                    {
                        detach_float(desk, h);
                    }
                }
            }
        }
        self.scratchpad.recent.sort_by_key(|h| {
            state
                .restart_pad
                .iter()
                .find(|e| e.hwnd == *h)
                .map(|e| e.rank)
        });
    }

    fn detach_pad_float(&mut self, h: isize) {
        for monitor in self.monitors_mut() {
            for ws in monitor.workspaces_mut() {
                detach_float(ws, h);
            }
        }
    }

    // Transfer shown members before loading the target. The outgoing hide
    // never sees them, and the target tile retains the keyboard focus.
    pub(crate) fn carry_pad_to(&mut self, m: usize, desk: usize) {
        let shown: Vec<_> = self
            .scratchpad
            .entries
            .iter()
            .filter(|e| !e.hidden && (cfg!(test) || e.live()))
            .map(|e| e.hwnd)
            .collect();
        for h in shown {
            self.detach_pad_float(h);
            self.monitors_mut()[m].workspaces_mut()[desk]
                .floating_windows_mut()
                .push_back(Window::from(h));
        }
    }

    pub(crate) fn close_pad_to_tray(&mut self, h: isize) {
        // A tray close can reuse this HWND on the next launch. A stale float
        // would prevent a fresh admission, even with a matching saved rule.
        self.detach_pad_float(h);
        self.retire_pad(h);
        self.update_known_hwnds();
    }

    pub(crate) fn retire_pad(&mut self, h: isize) {
        if self.scratchpad.parked(h) {
            let mut hidden = crate::HIDDEN_HWNDS.lock();
            let n = hidden.len();
            hidden.retain(|&item| item != h);
            if hidden.len() != n {
                crate::cloaked::record(&hidden);
            }
        }
        self.scratchpad.forget(h);
        self.forget_minimized_window(h);
    }

    pub(crate) fn hide_pad_member(&mut self, h: isize) -> color_eyre::Result<()> {
        let Some(e) = self.scratchpad.get(h) else {
            return Ok(());
        };
        if !e.live() {
            return Ok(());
        }
        if e.hidden {
            // Repair a native re-show which raced the parked flag.
            if WindowsApi::is_window_visible(h) {
                exclude_parked(h);
            }
            return Ok(());
        }
        // The shell may have activated a member between workspaces. Its
        // membership, not the current workspace's float list, owns the hide.
        let win = Window::from(h);
        if crate::animation::transition::is_exiting(h) {
            return Ok(());
        }
        let cloak = matches!(
            *crate::HIDING_BEHAVIOUR.lock(),
            crate::core::HidingBehaviour::Cloak
        );
        if cloak && win.is_cloaked().is_ok_and(|v| !v) && exclude_parked(h) {
            crate::windows_api::chromium::forget(h);
            crate::border_manager::hide_border(h);
        } else {
            let hidden = {
                let _pause = crate::window::DwmTransitionPause::for_scratchpad(h);
                win.try_hide(true)
            };
            if !hidden {
                return Ok(());
            }
            if !exclude_parked(h) && win.is_visible() {
                tracing::warn!(
                    h,
                    "could not hide parked HWND from switcher; keeping shell hide"
                );
            }
        }
        self.detach_pad_float(h);
        self.forget_minimized_window(h);
        self.scratchpad.mark(h, true);
        Ok(())
    }

    pub(crate) fn park_scratchpad(&mut self, refocus: bool) -> color_eyre::Result<()> {
        if self.scratchpad.entries.is_empty() {
            return Ok(());
        }
        let had_focus = WindowsApi::foreground_window().is_ok_and(|h| self.scratchpad.contains(h));
        for h in self.scratchpad.handles() {
            self.hide_pad_member(h)?;
        }
        if refocus && had_focus {
            self.focus_below_pad()?;
        }
        Ok(())
    }

    fn focus_below_pad(&mut self) -> color_eyre::Result<()> {
        let ws = self.focused_workspace_mut()?;
        let tile = ws.maximized_window.or_else(|| {
            ws.monocle_container
                .as_ref()
                .or_else(|| ws.focused_container())
                .and_then(|c| c.focused_window().copied())
        });
        let next = ws
            .focused_floating_window()
            .copied()
            .into_iter()
            .chain(tile)
            .find(|w| !w.is_miminized() && !w.is_cloaked().unwrap_or(true));
        if let Some(w) = next {
            let _ = w.focus(false);
        } else if WindowsApi::foreground_window().is_ok_and(|h| self.scratchpad.parked(h))
            && let Ok(desktop) = WindowsApi::desktop_window()
        {
            // No managed successor. Never leave keyboard focus on a cloaked member.
            let _ = WindowsApi::raise_and_focus_window(desktop);
        }
        Ok(())
    }

    fn add_pad(&mut self, h: isize) -> color_eyre::Result<()> {
        if WindowsApi::foreground_window().ok() != Some(h) {
            return Ok(());
        }
        let win = Window::from(h);
        if self.scratchpad.owns(h) {
            return remember(RememberedApp::from_window(win), true);
        }
        let pid = win.process_id();
        if pid == 0
            || !win.is_visible()
            || win.is_miminized()
            || win.is_maximized()
            || win.is_cloaked().unwrap_or(true)
            || WindowsApi::has_owner(h)
        {
            return Ok(());
        }
        let identity = RememberedApp::from_window(win);
        let Some(tiled) = attach_visible(self.focused_workspace_mut()?, h)? else {
            return Ok(());
        };
        self.scratchpad.register(h, pid, tiled);
        // A later layout error must not discard a successful membership change.
        let persisted = remember(identity, true);
        if tiled {
            self.update_focused_workspace(false, false)?;
        }
        self.sync_float_layer();
        persisted
    }

    fn release_pad(&mut self, h: isize) -> color_eyre::Result<()> {
        let Some(e) = self.scratchpad.get(h) else {
            return Ok(());
        };
        if e.hidden || !e.live() || WindowsApi::foreground_window().ok() != Some(h) {
            return Ok(());
        }
        let identity = RememberedApp::from_window(Window::from(h));
        let Some(retiled) = release_visible(self.focused_workspace_mut()?, h, e.tiled)? else {
            return Ok(());
        };
        self.scratchpad.manual_remove(h);
        let persisted = remember(identity, false);
        self.forget_minimized_window(h);
        if retiled {
            self.update_focused_workspace(false, false)?;
        }
        self.sync_float_layer();
        persisted
    }

    fn show_pad_member(&mut self, h: isize) -> color_eyre::Result<bool> {
        let w = Window::from(h);
        if !self.scratchpad.parked(h) {
            return Ok(w.is_visible() && !w.is_miminized() && w.is_cloaked().is_ok_and(|v| !v));
        }
        self.detach_pad_float(h);
        if self
            .monitors()
            .iter()
            .any(|m| m.workspaces().iter().any(|ws| ws.contains_window(h)))
        {
            return Ok(false);
        }
        let restored = reveal_member(h);
        if restored && w.is_miminized() {
            let _pause = crate::window::DwmTransitionPause::for_scratchpad(h);
            WindowsApi::restore_window(h);
        }
        if !self.scratchpad.owns(h) {
            self.retire_pad(h);
            return Ok(false);
        }
        if !restored || !w.is_visible() || w.is_miminized() || w.is_cloaked().unwrap_or(true) {
            exclude_parked(h);
            tracing::warn!(
                h,
                "scratchpad restore incomplete; preserving previous window"
            );
            return Ok(false);
        }
        self.focused_workspace_mut()?
            .floating_windows_mut()
            .push_back(w);
        self.scratchpad.mark(h, false);
        crate::windows_api::chromium::observe(h);
        Ok(true)
    }

    // Bound work to one pass over this round. The previous preview stays
    // selected until a replacement is actually visible.
    fn try_preview(
        &mut self,
        mut reveal: impl FnMut(&mut Self, isize) -> color_eyre::Result<bool>,
    ) -> color_eyre::Result<Option<isize>> {
        let count = self.scratchpad.cycle.as_ref().map_or(0, |c| c.order.len());
        for _ in 0..count {
            let Some(h) = self.scratchpad.advance_cycle() else {
                break;
            };
            if reveal(self, h)? {
                self.scratchpad.confirm_preview(h);
                return Ok(Some(h));
            }
        }
        Ok(None)
    }

    pub(crate) fn run_pad(&mut self, action: Action) -> color_eyre::Result<()> {
        if self.pan_active || self.workspace_pan.is_some() || self.is_paused {
            return Ok(());
        }
        for e in self.scratchpad.entries.clone() {
            if !e.live() {
                self.retire_pad(e.hwnd);
            } else if matches!(action, Action::Recent)
                && e.hidden
                && WindowsApi::is_window_visible(e.hwnd)
                && WindowsApi::is_window_cloaked(e.hwnd).is_ok_and(|v| !v)
                && !WindowsApi::is_iconic(e.hwnd)
            {
                // Win must retract a member that was externally unhidden even
                // if no foreground event made it through the shell switcher.
                self.scratchpad.mark(e.hwnd, false);
            }
        }
        // The global hide command must still work over a maximized tile.
        if matches!(action, Action::Recent) && self.scratchpad.entries.iter().any(|e| !e.hidden) {
            return self.park_scratchpad(true);
        }
        let ws = self.focused_workspace()?;
        if ws.monocle_container.is_some() || ws.maximized_window.is_some() {
            return Ok(());
        }
        match action {
            Action::Add(h) => return self.add_pad(h),
            Action::Remove(h) => return self.release_pad(h),
            _ => {}
        }
        // Reveal before parking anything, including on direct icon selections.
        let wanted = if matches!(action, Action::Cycle) {
            let Some(h) = self.try_preview(Self::show_pad_member)? else {
                return Ok(());
            };
            vec![h]
        } else {
            let Some(wanted) = self.scratchpad.desired(action) else {
                return Ok(());
            };
            if wanted.is_empty() {
                return self.park_scratchpad(true);
            }
            let mut ready = Vec::with_capacity(wanted.len());
            for h in wanted {
                if self.show_pad_member(h)? {
                    ready.push(h);
                }
            }
            if ready.is_empty() {
                return Ok(());
            }
            ready
        };
        let focus = self
            .scratchpad
            .recent
            .iter()
            .rev()
            .copied()
            .find(|h| wanted.contains(h))
            .unwrap_or(wanted[0]);
        for h in self.scratchpad.handles() {
            if !wanted.contains(&h) {
                self.hide_pad_member(h)?;
                if !self.scratchpad.parked(h) {
                    return Ok(());
                }
            }
        }
        let ws = self.focused_workspace_mut()?;
        if let Some(idx) = ws.floating_windows().iter().position(|w| w.hwnd == focus) {
            ws.floating_windows.focus(idx);
            ws.layer = WorkspaceLayer::Floating;
            self.scratchpad.focused(focus);
            self.sync_float_layer();
            let _ = Window::from(focus).focus(false);
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn preview(pad: &mut Scratchpad, owner: u64) -> isize {
        assert!(pad.begin_cycle(owner));
        let h = pad.advance_cycle().unwrap();
        pad.confirm_preview(h);
        for other in pad.handles() {
            pad.mark(other, other != h);
        }
        pad.focused(h);
        pad.focused(h); // native focus notification after the command
        h
    }

    #[test]
    fn cycle_taps_alternate_recent_windows_without_moving_icons() {
        let mut pad = Scratchpad::default();
        for h in 1..=10 {
            pad.register(h, 1, false);
        }
        pad.focused(8);
        pad.focused(3);
        let order = pad.handles();
        for id in 1..=20 {
            let expected = if id % 2 == 1 { 8 } else { 3 };
            assert_eq!(preview(&mut pad, id), expected);
            pad.finish_cycle(id);
            assert_eq!(pad.recent.last(), Some(&expected));
            assert_eq!(pad.handles(), order);
        }
    }

    #[test]
    fn cycle_hold_visits_all_and_only_commits_the_release() {
        let mut pad = Scratchpad::default();
        for h in [1, 2, 3] {
            pad.register(h, 1, false);
        }
        pad.focused(1);
        let before = pad.recent.clone();
        for h in [3, 2, 1, 3, 2] {
            assert_eq!(preview(&mut pad, 5), h);
            assert_eq!(pad.recent, before);
        }
        pad.finish_cycle(5);
        assert_eq!(pad.recent, vec![3, 1, 2]);
        assert_eq!(pad.desired(Action::Recent), Some(vec![]));
        pad.mark(2, true);
        assert_eq!(pad.desired(Action::Recent), Some(vec![2]));
        assert_eq!(preview(&mut pad, 6), 1);
    }

    #[test]
    fn cycle_failed_restore_never_replaces_the_last_visible_preview() {
        let socket = std::path::PathBuf::from(format!("pad-{}.sock", uuid::Uuid::new_v4()));
        let (_, rx) = crossbeam_channel::bounded(1);
        let mut wm = WindowManager::new(rx, Some(socket.clone())).unwrap();
        for h in 1..=3 {
            wm.scratchpad.register(h, 1, false);
            wm.scratchpad.mark(h, h != 3);
        }
        assert!(wm.scratchpad.begin_cycle(1));
        let mut attempts = vec![];
        let ready = wm
            .try_preview(|wm, h| {
                assert!(!wm.scratchpad.parked(3));
                attempts.push(h);
                if h == 2 {
                    return Ok(false);
                }
                wm.scratchpad.mark(h, false);
                Ok(true)
            })
            .unwrap();
        assert_eq!(attempts, vec![2, 1]);
        assert_eq!(ready, Some(1));
        wm.scratchpad.mark(3, true);
        wm.scratchpad.focused(1);
        attempts.clear();
        let failed = wm
            .try_preview(|wm, h| {
                attempts.push(h);
                if h == 3 {
                    wm.scratchpad.forget(h);
                }
                Ok(false)
            })
            .unwrap();
        assert_eq!(failed, None);
        assert_eq!(attempts, vec![3, 2, 1]);
        wm.scratchpad.finish_cycle(1);
        assert!(!wm.scratchpad.parked(1));
        assert_eq!(wm.scratchpad.recent, vec![2, 1]);
        drop(wm);
        let _ = std::fs::remove_file(socket);
    }

    #[test]
    fn cycle_disconnect_and_late_eof_cannot_reorder_a_newer_round() {
        let mut pad = Scratchpad::default();
        for h in 1..=3 {
            pad.register(h, 1, false);
        }
        assert_eq!(preview(&mut pad, 7), 2);
        assert_eq!(preview(&mut pad, 8), 3);
        pad.finish_cycle(7);
        assert!(!pad.begin_cycle(7));
        assert_eq!(preview(&mut pad, 8), 1);
        pad.finish_cycle(8);
        assert_eq!(pad.recent, vec![3, 2, 1]);
        assert!(!pad.begin_cycle(8));
        assert!(pad.cycle.is_none());
    }

    #[test]
    fn cycle_skips_closed_and_reused_handles_and_respects_external_focus() {
        let mut pad = Scratchpad::default();
        assert!(!pad.begin_cycle(1));
        pad.register(1, 1, false);
        pad.mark(1, true);
        assert_eq!(preview(&mut pad, 2), 1);
        pad.finish_cycle(2);
        for h in 2..=4 {
            pad.register(h, 1, false);
        }
        assert_eq!(preview(&mut pad, 3), 3);
        pad.forget(2);
        pad.register(2, 9, false);
        assert_eq!(preview(&mut pad, 3), 1);
        pad.forget(1);
        assert_eq!(preview(&mut pad, 3), 4);
        pad.mark(3, false);
        pad.focused(3);
        pad.finish_cycle(3);
        assert_eq!(pad.recent.last(), Some(&3));
        assert_eq!(pad.handles(), vec![3, 4, 2]);
    }

    #[test]
    fn staging_preserves_existing_files_and_rejects_oversized_rules() {
        let dir = std::env::temp_dir().join(format!("pad-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir(&dir).unwrap();
        let path = dir.join("apps.json");
        let stale = dir.join("apps.json.tmp");
        std::fs::write(&stale, b"untouched").unwrap();
        update_remembered(&path, RememberedApp::new("demo.exe", "Main"), true).unwrap();
        assert_eq!(std::fs::read(&stale).unwrap(), b"untouched");
        std::fs::write(&path, vec![b' '; MAX_RULE_BYTES + 1]).unwrap();
        assert!(read_remembered(&path).is_err());
        std::fs::remove_file(path).unwrap();
        std::fs::remove_file(stale).unwrap();
        std::fs::remove_dir(dir).unwrap();
    }

    #[test]
    fn remembered_main_window_survives_relaunch_but_not_explicit_removal() {
        let path = std::env::temp_dir().join(format!("pad-{}.json", uuid::Uuid::new_v4()));
        let first = || RememberedApp::new("Example.exe", "HwndWrapper[Example;;first]");
        let second = || RememberedApp::new("EXAMPLE.exe", "HwndWrapper[Example;;second]");
        let preview = RememberedApp::new("Example.exe", "HwndWrapper[Example;Preview;first]");
        let unrelated = || RememberedApp::new("Other.exe", "Chrome_WidgetWin_1");
        assert_eq!(first(), second());
        assert_ne!(first(), preview);
        assert_eq!(update_remembered(&path, first(), true).unwrap().len(), 1);
        assert_eq!(update_remembered(&path, second(), true).unwrap().len(), 1);
        assert!(read_remembered(&path).unwrap().contains(&second()));
        update_remembered(&path, unrelated(), true).unwrap();
        update_remembered(&path, second(), false).unwrap();
        assert_eq!(
            read_remembered(&path).unwrap(),
            BTreeSet::from([unrelated()])
        );
        std::fs::write(&path, b"broken").unwrap();
        assert!(update_remembered(&path, first(), true).is_err());
        assert_eq!(std::fs::read(&path).unwrap(), b"broken");
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn visible_float_keeps_its_slot_and_focus_on_membership_changes() {
        let mut ws = Workspace::default();
        let mut pad = Scratchpad::default();
        for h in [-1, -2] {
            ws.floating_windows_mut().push_back(Window::from(h));
        }
        assert_eq!(attach_visible(&mut ws, -2).unwrap(), Some(false));
        pad.register(-2, 1, false);
        assert!(!pad.parked(-2));
        assert_eq!(pad.desired(Action::Recent), Some(vec![]));
        assert_eq!(ws.focused_floating_window().unwrap().hwnd, -2);
        assert_eq!(release_visible(&mut ws, -2, false).unwrap(), Some(false));
        pad.manual_remove(-2);
        assert_eq!(ws.layer, WorkspaceLayer::Floating);
        assert_eq!(ws.focused_floating_window().unwrap().hwnd, -2);
        assert_eq!(ws.floating_windows()[0].hwnd, -1);
        assert_eq!(ws.floating_windows().len(), 2);
        assert_eq!(attach_visible(&mut ws, -3).unwrap(), None);
        assert_eq!(release_visible(&mut ws, -3, true).unwrap(), None);
    }

    #[test]
    fn visible_tile_roundtrip_preserves_order_and_focus() {
        let mut ws = Workspace::default();
        ws.tile = true;
        for h in [-1, -2, -3] {
            ws.new_container_for_window(Window::from(h));
        }
        let before = ws.container_idx_for_window(-2);
        assert_eq!(attach_visible(&mut ws, -2).unwrap(), Some(true));
        assert_eq!(ws.focused_floating_window().unwrap().hwnd, -2);
        assert_eq!(ws.containers().len(), 2);
        assert_eq!(release_visible(&mut ws, -2, true).unwrap(), Some(true));
        assert_eq!(ws.container_idx_for_window(-2), before);
        assert_eq!(
            ws.focused_container()
                .unwrap()
                .focused_window()
                .unwrap()
                .hwnd,
            -2
        );
        assert_eq!(ws.layer, WorkspaceLayer::Tiling);
        assert!(ws.floating_windows().is_empty());
    }

    #[test]
    fn auto_members_open_visible_and_explicit_removal_wins() {
        let mut pad = Scratchpad::default();
        pad.register(40, 20, false);
        assert_eq!(pad.handles(), vec![40]);
        assert!(!pad.parked(40));
        assert_eq!(pad.desired(Action::Recent), Some(vec![]));
        pad.manual_remove(40);
        assert_eq!(pad.opted_out.get(&40), Some(&20));
        assert!(pad.is_empty());
        pad.register(40, 20, false);
        assert!(pad.opted_out.is_empty());
        pad.manual_remove(40);
        pad.destroyed(40);
        assert!(pad.opted_out.is_empty());
    }

    #[test]
    fn main_surface_rejects_tool_windows_and_dialogs() {
        let mut info = RuleDebug {
            should_manage: true,
            window_style: Some(Style::from_bits_truncate(0x96C70000)),
            extended_window_style: Some(Ex::from_bits_truncate(0x108)),
            class: Some("Qt51514QWindowIcon".into()),
            ..Default::default()
        };
        assert!(main_surface(&info));
        info.extended_window_style = Some(Ex::TOOLWINDOW);
        assert!(!main_surface(&info));
        info.extended_window_style = Some(Ex::empty());
        info.class = Some("#32770".into());
        assert!(!main_surface(&info));
        info.class = Some("Wizard".into());
        info.window_style = Some(Style::POPUP | Style::CAPTION);
        assert!(!main_surface(&info));
    }

    #[test]
    fn taskmaster_is_excluded_without_losing_the_remembered_file_manager() {
        let config = crate::static_config::StaticConfig::read_raw(include_str!(
            "../../../../templates/komorebi/komorebi.json"
        )).unwrap();
        let rules = config.ignore_rules.unwrap();
        let regex = std::collections::HashMap::new();
        let class = "HwndWrapper[OneCommander;;panel]";
        let exe = "OneCommander.exe";
        assert_eq!(
            RememberedApp::new(exe, class),
            RememberedApp::new(exe, "HwndWrapper[OneCommander;;main]")
        );
        let hit = |title: &str, exe: &str, class: &str| {
            should_act(title, exe, class, "", &rules, &regex)
        };
        let mut info = RuleDebug::default();
        assert!(!excluded_on_resume(&info));
        info.matches_ignore_identifier = hit("Taskmaster", exe, class);
        assert!(excluded_on_resume(&info));
        info.matches_managed_override = info.matches_ignore_identifier.clone();
        assert!(!excluded_on_resume(&info));
        assert!(hit("Downloads", exe, class).is_none());
        assert!(hit("Taskmaster", "Other.exe", class).is_none());
        assert!(hit("Taskmaster", exe, "OtherClass").is_none());
    }

    #[test]
    fn allowlist_parser_and_matching_are_separate_from_float_rules() {
        let source=std::env::var_os("KOMODESK_TEST_PAD_CONFIG")
            .map(|path|std::fs::read_to_string(path).unwrap())
            .unwrap_or_else(||r#"{"scratchpad_rules":[[{"kind":"Exe","id":"Weixin.exe","matching_strategy":"Equals"},{"kind":"Class","id":"Qt51514QWindowIcon","matching_strategy":"Equals"},{"kind":"Title","id":"微信","matching_strategy":"Equals"}],[{"kind":"Exe","id":"lx-music-desktop.exe","matching_strategy":"Equals"},{"kind":"Class","id":"Chrome_WidgetWin_1","matching_strategy":"Equals"},{"kind":"Title","id":"User api","matching_strategy":"DoesNotEqual"}]]}"#.to_string());
        let config = crate::static_config::StaticConfig::read_raw(&source).unwrap();
        let rules = config.scratchpad_rules.unwrap();
        let regex = std::collections::HashMap::new();
        let hit = |title: &str, exe: &str, class: &str| {
            should_act(title, exe, class, "", &rules, &regex).is_some()
        };
        assert!(hit("微信", "Weixin.exe", "Qt51514QWindowIcon"));
        assert!(!hit("设置", "Weixin.exe", "Qt51514QWindowIcon"));
        assert!(hit(
            "LX Music",
            "lx-music-desktop.exe",
            "Chrome_WidgetWin_1"
        ));
        assert!(!hit(
            "User api",
            "lx-music-desktop.exe",
            "Chrome_WidgetWin_1"
        ));
        assert!(!hit("LX Music", "msedge.exe", "Chrome_WidgetWin_1"));
        assert!(!hit("Ditto", "Ditto.exe", "QPasteClass"));
    }

    #[test]
    fn forgetting_the_last_member_falls_back_to_actual_usage() {
        let mut pad = Scratchpad::default();
        for h in 1..=4 {
            pad.register(h, 1, false);
        }
        for h in [2, 3, 2, 2, 1] {
            pad.focused(h);
        }
        assert_eq!(pad.handles(), vec![1, 2, 3, 4]);
        assert_eq!(pad.recent, vec![4, 3, 2, 1]);
        for h in 1..=4 {
            pad.mark(h, true);
        }
        pad.forget(1);
        pad.focused(4);
        assert_eq!(pad.desired(Action::Recent), Some(vec![2]));
        pad.forget(2);
        assert_eq!(pad.desired(Action::Recent), Some(vec![3]));
    }
    #[test]
    fn carry_and_retract_are_idempotent_with_a_stale_owner() {
        let socket = std::path::PathBuf::from(format!("pad-{}.sock", uuid::Uuid::new_v4()));
        let (_, rx) = crossbeam_channel::bounded(1);
        let mut wm = WindowManager::new(rx, Some(socket.clone())).unwrap();
        let mut monitor = crate::monitor::new(
            0,
            Default::default(),
            Default::default(),
            "x".into(),
            "y".into(),
            "z".into(),
            None,
        );
        monitor.focus_workspace(1).unwrap();
        for (i, w) in monitor.workspaces_mut().iter_mut().enumerate() {
            w.floating_windows_mut().push_back(Window::from(-11));
            w.floating_windows_mut()
                .push_back(Window::from(-20 - i as isize));
            w.floating_windows.focus(1);
            w.layer = WorkspaceLayer::Tiling;
        }
        wm.monitors_mut().push_back(monitor);
        wm.scratchpad.register(-11, 1, false);
        wm.scratchpad.register(-12, 1, false);
        wm.scratchpad.register(-13, 1, true);
        wm.scratchpad.mark(-12, true);
        for i in (0..128).map(|v| (v / 2) % 2) {
            wm.carry_pad_to(0, i);
            for (idx, ws) in wm.monitors()[0].workspaces().iter().enumerate() {
                let ids = ws
                    .floating_windows()
                    .iter()
                    .map(|w| w.hwnd)
                    .collect::<Vec<_>>();
                let normal = -20 - idx as isize;
                assert_eq!(
                    ids,
                    if idx == i {
                        vec![normal, -11, -13]
                    } else {
                        vec![normal]
                    }
                );
                assert_eq!(ws.focused_floating_window().unwrap().hwnd, normal);
                assert_eq!(ws.layer, WorkspaceLayer::Tiling);
            }
            assert_eq!(wm.scratchpad.desired(Action::Recent), Some(vec![]));
        }
        for h in [-11, -13] {
            wm.detach_pad_float(h);
            wm.scratchpad.mark(h, true);
        }
        assert_eq!(wm.scratchpad.desired(Action::Recent), Some(vec![-13]));
        assert!(
            wm.monitors()[0]
                .workspaces()
                .iter()
                .all(|w| w.floating_windows().len() == 1)
        );
        drop(wm);
        std::fs::remove_file(socket).unwrap();
    }

    #[test]
    fn detach_last_float_returns_to_tiling_and_preserves_unrelated_desks() {
        let mut ws = Workspace::default();
        ws.floating_windows_mut().push_back(Window::from(-1));
        ws.layer = WorkspaceLayer::Floating;
        detach_float(&mut ws, -2);
        assert_eq!(ws.layer, WorkspaceLayer::Floating);
        detach_float(&mut ws, -1);
        assert_eq!(ws.layer, WorkspaceLayer::Tiling);
        assert!(ws.floating_windows().is_empty());
    }
    #[test]
    fn explicit_membership_only() {
        let mut pad = Scratchpad::default();
        assert_eq!(pad.desired(Action::Recent), None);
        pad.register(10, 1, true);
        pad.register(10, 1, false);
        pad.mark(20, true);
        pad.focused(20);
        assert_eq!(pad.handles(), vec![10]);
        assert!(pad.get(10).unwrap().tiled);
        assert_eq!(pad.desired(Action::Pick(20)), None);
    }
    #[test]
    fn cycles_use_stable_slots_and_focus_is_independent() {
        let mut pad = Scratchpad::default();
        for i in 1..=3 {
            pad.register(i, 1, false);
            pad.mark(i, true);
        }
        assert_eq!(pad.desired(Action::Recent), Some(vec![3]));
        assert_eq!(pad.desired(Action::Next), Some(vec![1]));
        pad.mark(1, false);
        pad.focused(1);
        pad.focused(90);
        assert_eq!(pad.desired(Action::Recent), Some(vec![]));
        assert_eq!(pad.desired(Action::Previous), Some(vec![3]));
        assert_eq!(pad.desired(Action::Pick(2)), Some(vec![2]));
        assert_eq!(pad.desired(Action::All), Some(vec![1, 2, 3]));
        pad.mark(2, false);
        pad.mark(3, false);
        assert_eq!(pad.desired(Action::All), Some(vec![]));
        assert_eq!(pad.desired(Action::Pick(2)), Some(vec![1, 3]));
        pad.forget(1);
        assert_eq!(pad.handles(), vec![2, 3]);
        assert_eq!(pad.desired(Action::Recent), Some(vec![]));
        assert_eq!(pad.desired(Action::Pick(1)), None);
    }
}
