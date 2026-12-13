//! Dismiss only the source desk's floating layer on a committed shell switch.
//! The ordinary window lifecycle owns minimized origins. A parked Scratchpad
//! member never enters that map or the native Alt+Tab list.
use crate::window::Window;
use crate::window_manager::WindowManager;
use crate::windows_api::WindowsApi;
use crate::workspace::{MinimizedOrigin, Workspace, WorkspaceLayer};
use windows::Win32::Foundation::HWND;
use windows::Win32::UI::WindowsAndMessaging::{IsHungAppWindow, SW_SHOWMINNOACTIVE};

fn source_float(ws: &Workspace, previous: Option<isize>) -> Option<isize> {
    let h = previous.or_else(|| {
        (ws.layer == WorkspaceLayer::Floating)
            .then(|| ws.focused_floating_window().map(|w| w.hwnd))
            .flatten()
    })?;
    ws.floating_windows()
        .iter()
        .any(|w| w.hwnd == h)
        .then_some(h)
}

fn tile(ws: &Workspace, h: isize) -> bool {
    ws.tile
        && (ws.container_idx_for_window(h).is_some()
            || ws
                .monocle_container
                .as_ref()
                .is_some_and(|c| c.idx_for_window(h).is_some())
            || matches!(
                ws.minimized_origins.get(&h),
                Some(MinimizedOrigin::Tiling(_))
            ))
}

impl WindowManager {
    pub(crate) fn returning_to_tile(
        &self,
        from: Option<isize>,
        target: isize,
        owner: Option<(usize, usize)>,
    ) -> bool {
        if !self.hide_floats_on_alt_tab || self.pan_active || self.workspace_pan.is_some() {
            return false;
        }
        let Some((m, w)) = owner else { return false };
        let Ok(src) = self.focused_workspace() else {
            return false;
        };
        let Some(origin) = source_float(src, from) else {
            return false;
        };
        origin != target
            && self
                .monitors()
                .get(m)
                .and_then(|mon| mon.workspaces().get(w))
                .is_some_and(|dst| tile(dst, target))
            && WindowsApi::foreground_window().ok() == Some(target)
            && !crate::native_fullscreen::active(origin)
    }

    pub(crate) fn dismiss_source_floats(&mut self, target: isize) -> color_eyre::Result<()> {
        let windows: Vec<Window> = self
            .focused_workspace()?
            .floating_windows()
            .iter()
            .copied()
            .collect();
        for win in windows {
            if WindowsApi::foreground_window().ok() != Some(target) {
                break;
            }
            let h = win.hwnd;
            if h == target
                || !win.is_window()
                || !win.is_visible()
                || win.is_cloaked().unwrap_or(true)
                || crate::native_fullscreen::active(h)
                || WindowsApi::has_owner(h)
                || unsafe { IsHungAppWindow(HWND(h as *mut _)) }.as_bool()
            {
                continue;
            }
            if self.scratchpad.contains(h) {
                self.hide_pad_member(h)?;
                continue;
            }
            // Do not let minimizing a background float activate a third window.
            WindowsApi::show_window(h, SW_SHOWMINNOACTIVE);
            if win.is_miminized() {
                let ws = self.focused_workspace_mut()?;
                ws.remember_minimized_window(h);
                ws.remove_window(h)?;
            }
        }
        let ws = self.focused_workspace_mut()?;
        if ws.floating_windows().is_empty() || tile(ws, target) {
            ws.layer = WorkspaceLayer::Tiling;
        }
        self.update_known_hwnds();
        self.sync_float_layer();
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::container::Container;
    #[test]
    fn origin_requires_a_float_on_the_departing_desk() {
        let mut ws = Workspace::default();
        ws.floating_windows_mut().push_back(Window::from(10));
        ws.floating_windows_mut().push_back(Window::from(11));
        assert_eq!(source_float(&ws, Some(11)), Some(11));
        ws.layer = WorkspaceLayer::Floating;
        assert_eq!(source_float(&ws, Some(21)), None);
        assert_eq!(source_float(&ws, Some(0)), None);
        ws.layer = WorkspaceLayer::Tiling;
        assert_eq!(source_float(&ws, None), None);
    }
    #[test]
    fn target_distinguishes_tiles_from_floats_and_unmanaged_popups() {
        let mut ws = Workspace::default();
        ws.tile = true;
        let mut c = Container::default();
        c.add_window(Window::from(1));
        ws.insert_container_at_idx(0, c);
        ws.floating_windows_mut().push_back(Window::from(2));
        ws.minimized_origins.insert(3, MinimizedOrigin::Floating);
        ws.minimized_origins.insert(4, MinimizedOrigin::Tiling(0));
        assert!(tile(&ws, 1) && tile(&ws, 4));
        assert!(!tile(&ws, 2) && !tile(&ws, 3) && !tile(&ws, 99));
        ws.tile = false;
        assert!(!tile(&ws, 1));
    }
}
