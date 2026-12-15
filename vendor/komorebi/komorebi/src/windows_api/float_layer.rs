//! Keep managed floats and eligible popups in the native topmost band.
//! Windows can activate ordinary tiles without raising them over that band.
//! Windows also owns the order between windows within the band.
use super::{Rect, SetWindowPosition, WindowsApi};
use crate::WindowManager;
use crate::styles::{ExtendedWindowStyle as Ex, WindowStyle as Style};
use std::collections::{HashMap, HashSet};
use windows::Win32::Foundation::{HANDLE, HWND, LPARAM};
use windows::Win32::UI::WindowsAndMessaging::{
    GW_OWNER, GetPropW, GetWindow, HWND_NOTOPMOST, HWND_TOPMOST, RemovePropW, SetPropW,
    WS_EX_TOPMOST,
};
use windows_core::{BOOL, PCWSTR, w};

const MARK: PCWSTR = w!("KomoDesk.ManagedFloat.v1");

const PARK: PCWSTR = w!("KomoDesk.ParkedFloat.v1");

fn marked(h: isize) -> bool {
    tagged(h, MARK)
}

fn tagged(h: isize, key: PCWSTR) -> bool {
    let owner = unsafe { GetPropW(HWND(h as *mut _), key) }.0 as usize;
    owner != 0 && owner == WindowsApi::window_thread_process_id(h).0 as usize
}

fn position(h: isize, pin: bool) -> bool {
    place_after(h, if pin { HWND_TOPMOST } else { HWND_NOTOPMOST })
}

fn place_after(h: isize, after: HWND) -> bool {
    let flags = SetWindowPosition::NO_ACTIVATE
        | SetWindowPosition::NO_MOVE
        | SetWindowPosition::NO_SIZE
        | SetWindowPosition::NO_OWNER_Z_ORDER
        | SetWindowPosition::ASYNC_WINDOW_POS;
    WindowsApi::set_window_pos(HWND(h as *mut _), &Rect::default(), after, flags.bits()).is_ok()
}

fn release(h: isize) -> bool {
    // HWND properties die with their window. A recycled handle, even in the
    // same process, does not inherit permission to change its Z order.
    if !marked(h) {
        return true;
    }
    // A native topmost owner already puts its owned windows in this band.
    // Demoting an owned window here can also demote its owner.
    let owner_is_topmost = unsafe { GetWindow(HWND(h as *mut _), GW_OWNER) }
        .is_ok_and(|owner| WindowsApi::is_topmost(owner.0 as isize));
    if !owner_is_topmost && !position(h, false) {
        return false;
    }
    unsafe {
        let _ = RemovePropW(HWND(h as *mut _), MARK);
    }
    true
}

// Cloaking alone leaves a shell view eligible for Alt+Tab. Hide the real
// HWND only for parked members, without changing its styles, owner or Z order.
// Tag before hiding so a replacement daemon can undo an interrupted park.
pub(crate) fn parked_by_us(h: isize) -> bool {
    tagged(h, PARK)
}

fn set_visible(h: isize, visible: bool) -> bool {
    use windows::Win32::UI::WindowsAndMessaging::{
        IsHungAppWindow, SWP_HIDEWINDOW, SWP_SHOWWINDOW,
    };
    if WindowsApi::is_window_visible(h) == visible {
        return true;
    }
    let hwnd = HWND(h as *mut _);
    if unsafe { IsHungAppWindow(hwnd) }.as_bool() {
        return false;
    }
    let flags = SetWindowPosition::NO_ACTIVATE
        | SetWindowPosition::NO_MOVE
        | SetWindowPosition::NO_SIZE
        | SetWindowPosition::NO_Z_ORDER
        | SetWindowPosition::NO_OWNER_Z_ORDER
        | SetWindowPosition::NO_SEND_CHANGING;
    let op = if visible {
        SWP_SHOWWINDOW
    } else {
        SWP_HIDEWINDOW
    };
    // Use the same instant transition for both halves of a Scratchpad
    // switch. The guard is released on success and on rejected positions.
    let _pause = crate::window::DwmTransitionPause::for_scratchpad(h);
    WindowsApi::set_window_pos(hwnd, &Rect::default(), HWND::default(), flags.bits() | op.0).is_ok()
        && WindowsApi::is_window_visible(h) == visible
}

pub(crate) fn exclude_parked(h: isize) -> bool {
    let hwnd = HWND(h as *mut _);
    if !parked_by_us(h) {
        let pid = WindowsApi::window_thread_process_id(h).0;
        if pid == 0
            || !WindowsApi::is_window_visible(h)
            || unsafe { SetPropW(hwnd, PARK, Some(HANDLE(pid as usize as *mut _))) }.is_err()
        {
            return false;
        }
    }
    if set_visible(h, false) {
        return true;
    }
    if WindowsApi::is_window_visible(h) {
        unsafe {
            let _ = RemovePropW(hwnd, PARK);
        }
    }
    false
}

pub(crate) fn reveal_parked(h: isize) -> bool {
    if !parked_by_us(h) {
        return true;
    }
    if !set_visible(h, true) {
        return false;
    }
    unsafe {
        let _ = RemovePropW(HWND(h as *mut _), PARK);
    }
    true
}

pub(crate) fn recover() {
    extern "system" fn clean(hwnd: HWND, _: LPARAM) -> BOOL {
        release(hwnd.0 as isize);
        reveal_parked(hwnd.0 as isize);
        BOOL(1)
    }
    // One sweep on daemon startup only, including hidden windows after a crash.
    let _ = WindowsApi::enum_windows(Some(clean), 0);
}

#[derive(Debug, PartialEq, Eq)]
enum Change {
    Preserve,
    Claim,
    Reassert,
    Release,
}
fn change(wanted: bool, owned: bool, pinned: bool) -> Change {
    match (wanted, owned, pinned) {
        (false, true, _) => Change::Release,
        (true, true, false) => Change::Reassert,
        (true, false, false) => Change::Claim,
        _ => Change::Preserve,
    }
}

// Native dialogs and fixed-size wizard popups may have no GW_OWNER and
// may never receive foreground when Windows restricts focus stealing.
pub(crate) fn dialog_surface(style: Style, ex: Ex, class: &str) -> bool {
    !style.contains(Style::CHILD)
        && !ex.intersects(Ex::NOACTIVATE | Ex::TOOLWINDOW)
        && (class == "#32770"
            || ex.contains(Ex::DLGMODALFRAME)
            || (style.contains(Style::POPUP | Style::CAPTION)
                && !style.intersects(Style::THICKFRAME | Style::MAXIMIZEBOX | Style::MINIMIZEBOX)))
}

// Ditto uses an owned WS_POPUP with neither TOOLWINDOW nor TOPMOST.
// A native topmost window already belongs to the band, and non-activating
// tooltips should keep their application's own transient behavior.
fn popup_kind(owned: bool, style: Style, ex: Ex, dialog: bool) -> bool {
    !style.contains(Style::CHILD)
        && !ex.intersects(Ex::TOPMOST | Ex::NOACTIVATE)
        && (owned
            || dialog
            || ex.intersects(Ex::TOOLWINDOW | Ex::DLGMODALFRAME)
            || (style.contains(Style::POPUP) && !style.contains(Style::CAPTION)))
}

fn visible(h: isize) -> bool {
    WindowsApi::is_window_visible(h)
        && !WindowsApi::is_iconic(h)
        && WindowsApi::is_window_cloaked(h).is_ok_and(|cloaked| !cloaked)
}

fn owned_float_surface(style: Style, ex: Ex) -> bool {
    // Include windows we already promoted. Filtering TOPMOST here would
    // make every subsequent sync demote and then re-promote the same HWND.
    !style.contains(Style::CHILD) && !ex.contains(Ex::NOACTIVATE)
}

fn visible_popup(h: isize, foreground: Option<isize>) -> bool {
    if !visible(h) {
        return false;
    }
    let (Ok(style), Ok(ex)) = (WindowsApi::gwl_style(h), WindowsApi::gwl_ex_style(h)) else {
        return false;
    };
    let style = Style::from_bits_truncate(style as u32);
    let ex = Ex::from_bits_truncate(ex as u32);
    let owned = WindowsApi::has_owner(h);
    let class = crate::Window::from(h).class().unwrap_or_default();
    let dialog = dialog_surface(style, ex, &class);
    popup_kind(owned, style, ex, dialog)
        && (dialog
            || foreground == Some(h)
            || (owned && foreground.is_some_and(|fg| opens_above(h, fg))))
}

// Remember the desktop that admitted a popup. Changing focus within that
// desktop leaves it in the band's native order for its visible lifetime.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Popup {
    pid: u32,
    monitor: isize,
    workspace: usize,
}

// The active window leads its native Z-order band. An owned window further
// back in the ordinary band is a background show, not an exposed preview.
fn opens_above(popup: isize, foreground: isize) -> bool {
    if popup == foreground || WindowsApi::is_topmost(foreground) {
        return true;
    }
    let mut hwnd = popup;
    for _ in 0..64 {
        let Ok(next) = WindowsApi::next_window(hwnd) else {
            return false;
        };
        if next == foreground {
            return true;
        }
        hwnd = next;
    }
    false
}

#[derive(Default, Debug)]
pub(crate) struct FloatLayer {
    owned: HashSet<isize>,
    popups: HashMap<isize, Popup>,
}

impl FloatLayer {
    pub(crate) fn clear(&mut self) {
        self.owned.retain(|&h| !release(h));
        self.popups.clear();
    }

    pub(crate) fn forget_popup(&mut self, hwnd: isize) -> bool {
        self.popups.remove(&hwnd).is_some()
    }

    fn sync(&mut self, wanted: &[isize]) {
        self.owned.retain(|&h| {
            if !wanted.contains(&h) {
                return !release(h);
            }
            marked(h)
        });
        // Apply new floats first so a new popup enters above the floats.
        // Subsequent syncs observe existing topmost windows without reordering.
        for &h in wanted {
            let Ok(style) = WindowsApi::gwl_ex_style(h) else {
                continue;
            };
            let pinned = style as u32 & WS_EX_TOPMOST.0 != 0;
            match change(true, self.owned.contains(&h), pinned) {
                Change::Claim => {
                    let pid = WindowsApi::window_thread_process_id(h).0;
                    if pid == 0
                        || unsafe {
                            SetPropW(
                                HWND(h as *mut _),
                                MARK,
                                Some(HANDLE(pid as usize as *mut _)),
                            )
                        }
                        .is_err()
                    {
                        continue;
                    }
                    if position(h, true) {
                        self.owned.insert(h);
                    } else {
                        unsafe {
                            let _ = RemovePropW(HWND(h as *mut _), MARK);
                        }
                    }
                }
                Change::Reassert => {
                    position(h, true);
                }
                _ => {}
            }
        }
    }
}

impl WindowManager {
    fn active_owner(&self, owner: isize) -> bool {
        !self.scratchpad.parked(owner) && self.inactive_home(owner).is_none()
    }

    fn visible_float(&self, h: isize) -> bool {
        if !visible(h) {
            return false;
        }
        let Ok(owner) = (unsafe { GetWindow(HWND(h as *mut _), GW_OWNER) }) else {
            return true;
        };
        // A broad floating rule can admit an owned wizard as a managed
        // float. It will never reach the unmanaged popup handler.
        let window = crate::Window::from(h);
        self.active_owner(owner.0 as isize)
            && matches!((window.style(), window.ex_style()), (Ok(s), Ok(ex)) if owned_float_surface(s, ex))
    }

    pub(crate) fn sync_float_layer(&mut self) {
        self.sync_float_layer_with_popup(None);
    }

    pub(crate) fn sync_float_layer_with_popup(&mut self, observed: Option<isize>) {
        if cfg!(test) {
            return;
        }
        if self.is_paused {
            self.float_layer.clear();
            return;
        }
        if self.workspace_pan.is_some() || self.pan_active {
            return;
        }

        let foreground = WindowsApi::foreground_window().ok();
        let candidate = observed.filter(|&h| {
            !self.float_layer.popups.contains_key(&h)
                && !self.known_hwnds.contains_key(&h)
                && visible_popup(h, foreground)
                && unsafe { GetWindow(HWND(h as *mut _), GW_OWNER) }
                    .map_or(true, |owner| self.active_owner(owner.0 as isize))
        });
        let mut admitted = None;
        let mut wanted = Vec::new();
        let mut desktops = Vec::new();

        for monitor in self.monitors() {
            let Some(ws) = monitor.focused_workspace() else {
                continue;
            };
            let desktop = (monitor.id, monitor.focused_workspace_idx());
            let fullscreen = foreground.is_some_and(|fg| {
                let covering = !ws.floating_windows().iter().any(|w| w.hwnd == fg)
                    && WindowsApi::window_rect(fg).is_ok_and(|r| {
                        r.left <= monitor.size.left
                            && r.top <= monitor.size.top
                            && r.left + r.right >= monitor.size.left + monitor.size.right
                            && r.top + r.bottom >= monitor.size.top + monitor.size.bottom
                    });
                covering || crate::native_fullscreen::covers(fg, monitor.size)
            });
            let show_layer =
                !fullscreen && ws.maximized_window.is_none() && ws.monocle_container.is_none();
            desktops.push((desktop, show_layer));
            if !show_layer {
                continue;
            }
            for w in ws.floating_windows() {
                if self.visible_float(w.hwnd) {
                    wanted.push(w.hwnd);
                }
            }
            if let Some(h) = candidate.filter(|&h| WindowsApi::monitor_from_window(h) == monitor.id)
                && !ws.contains_window(h)
            {
                let pid = WindowsApi::window_thread_process_id(h).0;
                if pid != 0 {
                    admitted = Some((
                        h,
                        Popup {
                            pid,
                            monitor: desktop.0,
                            workspace: desktop.1,
                        },
                    ));
                }
            }
        }

        if WindowsApi::foreground_window().ok() != foreground {
            return;
        }
        self.float_layer.popups.retain(|&h, popup| {
            desktops
                .iter()
                .any(|&(desktop, _)| desktop == (popup.monitor, popup.workspace))
                && WindowsApi::is_window(h)
                && WindowsApi::window_thread_process_id(h).0 == popup.pid
                && WindowsApi::monitor_from_window(h) == popup.monitor
                && visible(h)
        });
        if let Some((h, popup)) = admitted {
            self.float_layer.popups.insert(h, popup);
        }
        // Fullscreen temporarily suppresses the band. Keep popup membership
        // so a still-open window can return when fullscreen ends.
        wanted.extend(self.float_layer.popups.iter().filter_map(|(&h, popup)| {
            desktops
                .contains(&((popup.monitor, popup.workspace), true))
                .then_some(h)
        }));
        self.float_layer.sync(&wanted);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn owned_wizard_keeps_its_layer_after_promotion() {
        let wizard = Style::POPUP | Style::CAPTION;
        assert!(owned_float_surface(wizard, Ex::WINDOWEDGE));
        assert!(owned_float_surface(wizard, Ex::TOPMOST | Ex::WINDOWEDGE));
        assert!(!owned_float_surface(wizard, Ex::NOACTIVATE));
        assert!(!owned_float_surface(Style::CHILD, Ex::empty()));
    }

    #[test]
    fn installer_dialogs_can_join_the_popup_layer_before_foreground() {
        let wizard = Style::POPUP | Style::CAPTION;
        let ex = Ex::WINDOWEDGE;
        assert!(dialog_surface(wizard, ex, "Wizard"));
        assert!(dialog_surface(Style::CAPTION, ex, "#32770"));
        assert!(dialog_surface(Style::CAPTION, Ex::DLGMODALFRAME, "Setup"));
        assert!(!dialog_surface(wizard | Style::THICKFRAME, ex, "Editor"));
        assert!(!dialog_surface(wizard | Style::CHILD, ex, "#32770"));
        assert!(!dialog_surface(wizard, Ex::NOACTIVATE, "#32770"));
        assert!(!dialog_surface(wizard, Ex::TOOLWINDOW, "Tool"));
        assert!(!dialog_surface(Style::CAPTION, ex, "Editor"));
        assert!(popup_kind(false, wizard, ex, true));
    }
    #[test]
    fn temporary_popups_are_distinct_from_tiles_and_native_pins() {
        let ditto = Style::from_bits_truncate(0x94000000);
        let empty = Ex::empty();
        assert!(popup_kind(true, ditto, empty, false));
        assert!(popup_kind(false, Style::CAPTION, empty, true));
        assert!(popup_kind(false, Style::POPUP, empty, false));
        assert!(!popup_kind(false, Style::CAPTION, empty, false));
        assert!(!popup_kind(true, ditto, Ex::TOPMOST, false));
        assert!(!popup_kind(true, ditto, Ex::NOACTIVATE, false));
        assert!(!popup_kind(true, Style::CHILD, empty, true));
    }
    #[test]
    fn focus_changes_keep_all_admitted_popups_until_their_own_lifecycle_ends() {
        let mut layer = FloatLayer::default();
        layer.popups.insert(
            10,
            Popup {
                pid: 3,
                monitor: 5,
                workspace: 0,
            },
        );
        layer.popups.insert(
            11,
            Popup {
                pid: 4,
                monitor: 5,
                workspace: 0,
            },
        );
        assert_eq!(change(true, true, true), Change::Preserve);
        assert!(layer.forget_popup(10));
        assert!(!layer.forget_popup(10));
        assert!(layer.popups.contains_key(&11));
        layer.clear();
        assert!(layer.popups.is_empty());
    }

    #[test]
    fn focus_changes_never_cycle_the_pin() {
        assert_eq!(change(true, false, false), Change::Claim);
        for _ in 0..100 {
            assert_eq!(change(true, true, true), Change::Preserve);
        }
        assert_eq!(change(true, true, false), Change::Reassert);
        assert_eq!(change(false, true, true), Change::Release);
        assert_eq!(change(false, true, false), Change::Release);
    }
    #[test]
    fn application_topmost_and_recycled_windows_are_not_demoted() {
        assert_eq!(change(true, false, true), Change::Preserve);
        assert_eq!(change(false, false, true), Change::Preserve);
        assert_eq!(change(false, false, false), Change::Preserve);
    }
}
