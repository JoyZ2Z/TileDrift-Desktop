//! On focus loss dismiss only the previous float. The optional pinned mode
//! retains the original whole-layer action on an explicit switch to a tile.
//! The ordinary window lifecycle owns minimized origins. A parked Scratchpad
//! member never enters that map or the native Alt+Tab list.
use crate::window::Window;
use crate::window_manager::WindowManager;
use crate::windows_api::WindowsApi;
use crate::workspace::{MinimizedOrigin, Workspace, WorkspaceLayer};
use windows::Win32::Foundation::HWND;
use windows::Win32::UI::Input::KeyboardAndMouse::IsWindowEnabled;
use windows::Win32::UI::WindowsAndMessaging::{
    GA_ROOTOWNER, GetAncestor, IsHungAppWindow, SW_SHOWMINNOACTIVE,
};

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

fn lost_float(
    ws: &Workspace,
    previous: Option<isize>,
    target: isize,
    root: isize,
) -> Option<isize> {
    let source = source_float(ws, previous)?;
    (source != target && source != root).then_some(source)
}

impl WindowManager {
    // Only committed foreground events reach here. A dialog, menu or chooser
    // inside the source's owner chain must not minimize its own parent.
    pub(crate) fn float_losing_focus(&mut self, target: isize) -> Option<isize> {
        let previous = self.last_app_foreground;
        if self.float_layer.enabled() {
            self.last_app_foreground = Some(target);
            return None;
        }
        if self.pan_active
            || self.workspace_pan.is_some()
            || self.switcher_active
            || previous == Some(target)
            || !WindowsApi::is_window_visible(target)
            || WindowsApi::is_iconic(target)
            || crate::animation::transition::is_exiting(target)
            || crate::animation::transition::is_passive_departure(target)
        {
            return None;
        }
        let ws = self.focused_workspace().ok()?;
        if ws.floating_windows().is_empty() {
            self.last_app_foreground = Some(target);
            return None;
        }
        let target_win = Window::from(target);
        if !self.known_hwnds.contains_key(&target) {
            if target_win
                .ex_style()
                .is_ok_and(|ex| ex.contains(crate::styles::ExtendedWindowStyle::NOACTIVATE))
                || target_win.class().is_ok_and(|c| {
                    matches!(
                        c.as_str(),
                        "#32768"
                            | "ForegroundStaging"
                            | "XamlExplorerHostIslandWindow"
                            | "MultitaskingViewFrame"
                            | "Shell_TrayWnd"
                            | "Shell_SecondaryTrayWnd"
                            | "tooltips_class32"
                    )
                })
                || target_win
                    .exe()
                    .is_ok_and(|exe| exe.eq_ignore_ascii_case("yasb.exe"))
            {
                return None;
            }
        }
        let root = unsafe { GetAncestor(HWND(target as *mut _), GA_ROOTOWNER) }.0 as isize;
        let source = lost_float(ws, previous, target, root);
        let family = source_float(ws, Some(root)).unwrap_or(target);
        self.last_app_foreground = Some(family);
        source
    }

    pub(crate) fn returning_to_tile(
        &self,
        from: Option<isize>,
        target: isize,
        owner: Option<(usize, usize)>,
    ) -> bool {
        if !self.float_layer.enabled()
            || !self.hide_floats_on_alt_tab
            || self.pan_active
            || self.workspace_pan.is_some()
        {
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

    // A workspace commit can cloak the source before its foreground event.
    // Run once after the slide returns windows to their original coordinates,
    // while the departing workspace still owns them. Never run on cancel.
    // Scratchpad is handled by park_scratchpad in the workspace handoff.
    pub(crate) fn dismiss_departing_float(&mut self) -> color_eyre::Result<()> {
        if self.float_layer.enabled() || self.is_paused {
            return Ok(());
        }
        if let Some(previous) = self.last_app_foreground.take()
            && let Some(h) = source_float(self.focused_workspace()?, Some(previous))
            && !self.scratchpad.contains(h)
        {
            self.dismiss_source_floats(None, Some(h))?;
        }
        Ok(())
    }

    pub(crate) fn dismiss_source_floats(
        &mut self,
        target: Option<isize>,
        only: Option<isize>,
    ) -> color_eyre::Result<()> {
        debug_assert!(target.is_some() || only.is_some());
        let windows: Vec<Window> = self
            .focused_workspace()?
            .floating_windows()
            .iter()
            .filter(|w| only.is_none_or(|h| h == w.hwnd))
            .copied()
            .collect();
        for win in windows {
            if target.is_some() && WindowsApi::foreground_window().ok() != target {
                break;
            }
            let h = win.hwnd;
            // A slide cloaks outgoing windows before the handoff. Only release
            // our own cloak, and only once the shell confirms minimization.
            let departing_cloak = target.is_none()
                && crate::HIDDEN_HWNDS.lock().contains(&h)
                && matches!(
                    *crate::HIDING_BEHAVIOUR.lock(),
                    crate::core::HidingBehaviour::Cloak
                );
            if Some(h) == target
                || !win.is_window()
                || !win.is_visible()
                || win.is_miminized()
                || (!departing_cloak && win.is_cloaked().unwrap_or(true))
                || crate::native_fullscreen::active(h)
                || WindowsApi::has_owner(h)
                || !unsafe { IsWindowEnabled(HWND(h as *mut _)) }.as_bool()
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
                if departing_cloak && !win.restore_real(false) {
                    tracing::warn!(h, "could not release departing float cloak");
                    continue;
                }
                let ws = self.focused_workspace_mut()?;
                ws.remember_minimized_window(h);
                ws.remove_window(h)?;
            }
        }
        let ws = self.focused_workspace_mut()?;
        if ws.floating_windows().is_empty() || target.is_some_and(|id| tile(ws, id)) {
            ws.layer = WorkspaceLayer::Tiling;
        }
        self.update_known_hwnds();
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::container::Container;
    #[test]
    fn blur_only_dismisses_the_source_not_the_new_float_or_its_parent() {
        let mut ws = Workspace::default();
        ws.floating_windows_mut().push_back(Window::from(10));
        ws.floating_windows_mut().push_back(Window::from(11));
        assert_eq!(lost_float(&ws, Some(10), 11, 11), Some(10));
        assert_eq!(lost_float(&ws, Some(10), 12, 12), Some(10));
        assert_eq!(lost_float(&ws, Some(10), 12, 10), None);
        assert_eq!(lost_float(&ws, Some(10), 10, 10), None);
        assert_eq!(lost_float(&ws, Some(33), 10, 10), None);
    }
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
