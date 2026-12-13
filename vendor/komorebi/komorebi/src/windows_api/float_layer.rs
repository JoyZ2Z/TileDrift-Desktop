//! Own the topmost bit only for the visible lifetime of a managed float.
//! A normal HWND_TOP loses to an activated tile before EVENT_SYSTEM_FOREGROUND
//! reaches us. Never demote and promote again for an A -> B focus change.
use super::{Rect, SetWindowPosition, WindowsApi};
use crate::WindowManager;
use std::collections::HashSet;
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
    let flags = SetWindowPosition::NO_ACTIVATE
        | SetWindowPosition::NO_MOVE
        | SetWindowPosition::NO_SIZE
        | SetWindowPosition::NO_OWNER_Z_ORDER
        | SetWindowPosition::ASYNC_WINDOW_POS;
    WindowsApi::set_window_pos(
        HWND(h as *mut _),
        &Rect::default(),
        if pin { HWND_TOPMOST } else { HWND_NOTOPMOST },
        flags.bits(),
    )
    .is_ok()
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

#[derive(Default, Debug)]
pub(crate) struct FloatLayer {
    owned: HashSet<isize>,
}

impl FloatLayer {
    pub(crate) fn clear(&mut self) {
        self.owned.retain(|&h| !release(h));
    }
    fn sync(&mut self, wanted: &[isize]) {
        self.owned.retain(|&h| {
            if !wanted.contains(&h) {
                return change(false, marked(h), false) == Change::Release && !release(h);
            }
            marked(h)
        });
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
            if let Ok(fg) = WindowsApi::foreground_window()
                && !ws.floating_windows().iter().any(|w| w.hwnd == fg)
                && let Ok(r) = WindowsApi::window_rect(fg)
                && r.left <= monitor.size.left
                && r.top <= monitor.size.top
                && r.left + r.right >= monitor.size.left + monitor.size.right
                && r.top + r.bottom >= monitor.size.top + monitor.size.bottom
            {
                continue;
            }
            for w in ws.floating_windows() {
                if w.is_visible()
                    && !w.is_miminized()
                    && w.is_cloaked().is_ok_and(|v| !v)
                    && !WindowsApi::has_owner(w.hwnd)
                {
                    wanted.push(w.hwnd);
                }
            }
        }
        self.float_layer.sync(&wanted);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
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
