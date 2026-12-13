//! Own the topmost bit only for the visible lifetime of a managed float.
//! A normal HWND_TOP loses to an activated tile before EVENT_SYSTEM_FOREGROUND
//! reaches us. Never demote and promote again for an A -> B focus change.
use super::{Rect, SetWindowPosition, WindowsApi};
use crate::WindowManager;
use crate::styles::{ExtendedWindowStyle as Ex, WindowStyle as Style};
use std::collections::{HashMap, HashSet};
use windows::Win32::Foundation::{HANDLE, HWND, LPARAM};
use windows::Win32::UI::WindowsAndMessaging::{
    GetPropW, HWND_NOTOPMOST, HWND_TOPMOST, RemovePropW, SetPropW, WS_EX_TOPMOST,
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
    if !position(h, false) {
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

// Ditto uses an owned, active WS_POPUP with neither TOOLWINDOW nor TOPMOST.
// Never take ownership of the popup. Only place our own floats immediately
// behind it, retaining their marks so they can be repinned on focus return.
fn popup_kind(owned: bool, style: Style, ex: Ex, dialog: bool) -> bool {
    !style.contains(Style::CHILD)
        && !ex.intersects(Ex::TOPMOST | Ex::NOACTIVATE)
        && (owned
            || dialog
            || ex.intersects(Ex::TOOLWINDOW | Ex::DLGMODALFRAME)
            || (style.contains(Style::POPUP) && !style.contains(Style::CAPTION)))
}

fn foreground_popup(h: isize, managed: bool) -> bool {
    if !WindowsApi::is_window_visible(h) || WindowsApi::is_iconic(h) {
        return false;
    }
    let owner = WindowsApi::has_owner(h);
    if managed && !owner {
        return false;
    }
    let (Ok(style), Ok(ex)) = (WindowsApi::gwl_style(h), WindowsApi::gwl_ex_style(h)) else {
        return false;
    };
    popup_kind(
        owner,
        Style::from_bits_truncate(style as u32),
        Ex::from_bits_truncate(ex as u32),
        !owner
            && crate::Window::from(h)
                .class()
                .is_ok_and(|class| class == "#32770"),
    ) && WindowsApi::is_window_cloaked(h).is_ok_and(|v| !v)
}

#[derive(Default, Debug)]
pub(crate) struct FloatLayer {
    owned: HashSet<isize>,
    yielded: HashMap<isize, isize>, // managed HWND -> foreground popup
}

impl FloatLayer {
    pub(crate) fn clear(&mut self) {
        self.owned.retain(|&h| !release(h));
        self.yielded.clear();
    }
    pub(crate) fn yielded_to(&self, h: isize) -> bool {
        self.yielded.values().any(|&popup| popup == h)
    }

    fn sync(&mut self, wanted: &[isize], below: &[(isize, isize)]) {
        self.owned.retain(|&h| {
            if !wanted.contains(&h) {
                return change(false, marked(h), false) == Change::Release && !release(h);
            }
            marked(h)
        });
        self.yielded.retain(|h, _| self.owned.contains(h));
        for &h in wanted {
            if let Some(&(_, popup)) = below.iter().find(|(id, _)| *id == h) {
                if self.owned.contains(&h)
                    && self.yielded.get(&h) != Some(&popup)
                    && WindowsApi::foreground_window().ok() == Some(popup)
                    && place_after(h, HWND(popup as *mut _))
                {
                    self.yielded.insert(h, popup);
                }
                continue;
            }
            let Ok(style) = WindowsApi::gwl_ex_style(h) else {
                continue;
            };
            // A short-lived popup can close before its asynchronous reorder
            // has landed. Always queue the matching restore on that same HWND.
            let pinned = self.yielded.remove(&h).is_none() && style as u32 & WS_EX_TOPMOST.0 != 0;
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
    pub(crate) fn sync_float_layer(&mut self) {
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
        let mut wanted = Vec::new();
        let mut below = Vec::new();
        for monitor in self.monitors() {
            let Some(ws) = monitor.focused_workspace() else {
                continue;
            };
            if ws.floating_windows().is_empty()
                || ws.maximized_window.is_some()
                || ws.monocle_container.is_some()
            {
                continue;
            }
            let mut popup = None;
            if let Ok(fg) = WindowsApi::foreground_window() {
                let covering = !ws.floating_windows().iter().any(|w| w.hwnd == fg)
                    && WindowsApi::window_rect(fg).is_ok_and(|r| {
                        r.left <= monitor.size.left
                            && r.top <= monitor.size.top
                            && r.left + r.right >= monitor.size.left + monitor.size.right
                            && r.top + r.bottom >= monitor.size.top + monitor.size.bottom
                    });
                if covering || crate::native_fullscreen::covers(fg, monitor.size) {
                    continue;
                }
                if WindowsApi::monitor_from_window(fg) == monitor.id
                    && foreground_popup(fg, ws.contains_window(fg))
                {
                    popup = Some(fg);
                }
            }
            for w in ws.floating_windows() {
                if w.is_visible()
                    && !w.is_miminized()
                    && w.is_cloaked().is_ok_and(|v| !v)
                    && !WindowsApi::has_owner(w.hwnd)
                {
                    wanted.push(w.hwnd);
                    if let Some(popup) = popup.filter(|&fg| fg != w.hwnd) {
                        below.push((w.hwnd, popup));
                    }
                }
            }
        }
        self.float_layer.sync(&wanted, &below);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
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
