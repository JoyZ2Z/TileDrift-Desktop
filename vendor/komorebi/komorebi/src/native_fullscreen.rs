//! Application-owned fullscreen. Never turn the display size into a tile,
//! maximize the client ourselves or use an application name as a fullscreen flag.
use crate::core::Rect;
use crate::window::Window;
use crate::windows_api::WindowsApi;
use crate::workspace::Workspace;
use std::cell::RefCell;
use std::collections::HashSet;
use windows::Win32::Foundation::{HWND, POINT, RECT};
use windows::Win32::Graphics::Gdi::{ClientToScreen, HMONITOR};
use windows::Win32::UI::WindowsAndMessaging::GetClientRect;

fn same_screen(client: Rect, screen: Rect) -> bool {
    const TOLERANCE: u32 = 2;
    screen.right > 0
        && screen.bottom > 0
        && client.left.abs_diff(screen.left) <= TOLERANCE
        && client.top.abs_diff(screen.top) <= TOLERANCE
        && (client.left + client.right).abs_diff(screen.left + screen.right) <= TOLERANCE
        && (client.top + client.bottom).abs_diff(screen.top + screen.bottom) <= TOLERANCE
}

// Only a surface known to cover the screen *before* a vertical gesture
// may change Y without exiting fullscreen. Own the exemption until the last
// frame and the workspace handoff, including cancellation and early returns.
static SLIDING: parking_lot::Mutex<Vec<isize>> = parking_lot::Mutex::new(Vec::new());

#[derive(Debug, Default)]
pub(crate) struct Preview(Vec<isize>);

impl Preview {
    pub(crate) fn begin(handles: Vec<isize>) -> Self {
        if !handles.is_empty() {
            SLIDING.lock().extend_from_slice(&handles);
        }
        Self(handles)
    }

    pub(crate) fn includes(&self, hwnd: isize) -> bool {
        self.0.contains(&hwnd)
    }
}

impl Drop for Preview {
    fn drop(&mut self) {
        if !self.0.is_empty() {
            SLIDING.lock().retain(|h| !self.includes(*h));
        }
    }
}

fn during_slide(hwnd: isize, client: Rect, screen: Rect) -> bool {
    client.top.abs_diff(screen.top) <= screen.bottom.unsigned_abs() + 2
        && same_screen(
            Rect {
                top: screen.top,
                ..client
            },
            screen,
        )
        && SLIDING.lock().contains(&hwnd)
}

// The client area, not the outer frame of a maximized overlapped window.
// GetClientRect also works when the surface is DWM-cloaked on another workspace.
pub(crate) fn covers(hwnd: isize, screen: Rect) -> bool {
    if hwnd == 0 || cfg!(test) || WindowsApi::is_iconic(hwnd) {
        return false;
    }
    let handle = HWND(hwnd as *mut _);
    let mut size = RECT::default();
    let mut origin = POINT::default();
    // SAFETY: Both out parameters are stack values. A stale handle fails closed.
    unsafe {
        if GetClientRect(handle, &mut size).is_err()
            || size.right.abs_diff(screen.right) > 4
            || size.bottom.abs_diff(screen.bottom) > 4
            || !ClientToScreen(handle, &mut origin).as_bool()
        {
            return false;
        }
    }
    let client = Rect {
        left: origin.x,
        top: origin.y,
        right: size.right,
        bottom: size.bottom,
    };
    same_screen(client, screen) || during_slide(hwnd, client, screen)
}

pub(crate) fn active(hwnd: isize) -> bool {
    if cfg!(test) || hwnd == 0 {
        return false;
    }
    let monitor = HMONITOR(WindowsApi::monitor_from_window(hwnd) as *mut _);
    WindowsApi::monitor_info_w(monitor)
        .is_ok_and(|info| covers(hwnd, Rect::from(info.monitorInfo.rcMonitor)))
}

// Keep workspace ownership in the existing containers. There is no second
// focus list to resynchronize after a move, unstack, minimize, or handle reuse.
impl Workspace {
    pub(crate) fn protected_surface(&self, screen: Rect) -> bool {
        self.maximized_window.is_some()
            || self
                .windows_on_show()
                .iter()
                .any(|window| covers(window.hwnd, screen))
    }
    pub(crate) fn foreground_fullscreen(&self) -> bool {
        !cfg!(test)
            && WindowsApi::foreground_window()
                .is_ok_and(|hwnd| self.contains_window(hwnd) && active(hwnd))
    }
}

// Only observe edges on the existing WinEvent thread. This set never decides
// ownership or placement. Recheck real geometry on the manager thread.
thread_local! {
    static SEEN: RefCell<HashSet<isize>> = RefCell::new(HashSet::new());
}
pub(crate) fn forget(hwnd: isize) {
    SEEN.with_borrow_mut(|seen| {
        seen.remove(&hwnd);
    });
}

pub(crate) fn changed(window: Window) -> bool {
    let hwnd = window.hwnd;
    if hwnd == 0 {
        return false;
    }
    let previous = SEEN.with_borrow(|seen| seen.contains(&hwnd));
    if !previous && WindowsApi::foreground_window().ok() != Some(hwnd) {
        return false;
    }
    let now = active(hwnd);
    if now == previous {
        return false;
    }
    SEEN.with_borrow_mut(|seen| {
        if now {
            seen.insert(hwnd);
        } else {
            seen.remove(&hwnd);
        }
    });
    true
}

// Only relax the decoration requirement for *foreground* application
// surfaces. Never turn the desktop, dimmers or shell overlays into tiles.
pub(crate) fn app_surface(hwnd: isize, exe: &str, class: &str) -> bool {
    is_app_surface_candidate(exe, class)
        && WindowsApi::foreground_window().ok() == Some(hwnd)
        && active(hwnd)
}

pub(crate) fn is_app_surface_candidate(exe: &str, class: &str) -> bool {
    !matches!(
        class,
        "Progman"
            | "WorkerW"
            | "#32768"
            | "#32769"
            | "Shell_TrayWnd"
            | "Shell_SecondaryTrayWnd"
            | "XamlExplorerHostIslandWindow"
            | "ForegroundStaging"
            | "MultitaskingViewFrame"
            | "Windows.UI.Composition.DesktopWindowContentBridge"
    ) && ![
        "explorer.exe",
        "LockApp.exe",
        "LogonUI.exe",
        "ShellHost.exe",
        "StartMenuExperienceHost.exe",
        "ShellExperienceHost.exe",
        "SearchHost.exe",
        "TextInputHost.exe",
        "dwm.exe",
        "GameBar.exe",
        "SnippingTool.exe",
        "ScreenClippingHost.exe",
        "yasb.exe",
    ]
    .iter()
    .any(|entry| exe.eq_ignore_ascii_case(entry))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_borderless_surface_must_not_adopt_the_desktop_or_shell() {
        assert!(!is_app_surface_candidate(
            "EXPLORER.EXE",
            "SomeNewDesktopClass"
        ));
        assert!(!is_app_surface_candidate("custom.exe", "WorkerW"));
        assert!(!is_app_surface_candidate(
            "ScreenClippingHost.exe",
            "capture"
        ));
        assert!(is_app_surface_candidate("POWERPNT.EXE", "screenClass"));
        assert!(is_app_surface_candidate("player.exe", "video"));
    }

    #[test]
    fn a_vertical_translation_only_counts_for_the_lifetime_of_the_gesture() {
        let screen = Rect {
            left: 0,
            top: 0,
            right: 3120,
            bottom: 2080,
        };
        let moved = Rect {
            top: -1050,
            ..screen
        };
        let id = -61001;
        assert!(!during_slide(id, moved, screen));
        {
            let _preview = Preview::begin(vec![id]);
            assert!(during_slide(id, moved, screen));
            assert!(during_slide(
                id,
                Rect {
                    top: 2080,
                    ..screen
                },
                screen
            ));
            assert!(!during_slide(id + 1, moved, screen));
            assert!(!during_slide(id, Rect { left: 45, ..moved }, screen));
            assert!(!during_slide(
                id,
                Rect {
                    right: 1550,
                    ..moved
                },
                screen
            ));
        }
        assert!(!during_slide(id, moved, screen));
    }

    #[test]
    fn only_an_entire_monitor_counts() {
        let a = Rect {
            left: 0,
            top: 0,
            right: 3120,
            bottom: 2080,
        };
        assert!(same_screen(a, a));
        assert!(same_screen(
            Rect {
                left: 1,
                right: 3119,
                ..a
            },
            a
        ));
        for r in [
            Rect {
                top: 68,
                bottom: 2012,
                ..a
            },
            Rect { right: 1560, ..a },
            Rect {
                top: 32,
                bottom: 2048,
                ..a
            },
            Rect { left: 12, ..a },
            Rect { right: 6240, ..a },
        ] {
            assert!(!same_screen(r, a));
        }
        let b = Rect {
            left: -1920,
            top: -120,
            right: 1920,
            bottom: 1080,
        };
        assert!(same_screen(b, b));
        assert!(!same_screen(Rect { left: 0, ..b }, b));
        assert!(!same_screen(Rect::default(), Rect::default()));
    }
}
