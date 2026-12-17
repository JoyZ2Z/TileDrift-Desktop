//! Windows owns focus and ordering within the floating layer. Only a
//! confirmed foreground tile can dismiss the workspace's group of floats.
#[cfg(test)]
use crate::window::Window;
use crate::window_manager::WindowManager;
use crate::windows_api::WindowsApi;
use crate::workspace::{MinimizedOrigin, Workspace, WorkspaceLayer};
use windows::Win32::Foundation::HWND;
use windows::Win32::UI::Input::KeyboardAndMouse::IsWindowEnabled;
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

// An unknown foreground HWND (including an ownerless viewer or side panel)
// is never evidence of a return to tiling. Don't infer this from the last
// focused float: several floats can be visible and focus can pass via a popup.
fn dismiss_on_activation(
    src: &Workspace,
    dst: &Workspace,
    target: isize,
    pinned: bool,
    switch_from: Option<isize>,
) -> bool {
    !src.floating_windows().is_empty()
        && (!pinned || source_float(src, switch_from).is_some_and(|h| h != target))
        && tile(dst, target)
}

impl WindowManager {
    pub(crate) fn returning_to_tile(
        &self,
        from: Option<isize>,
        target: isize,
        owner: Option<(usize, usize)>,
        explicit_switch: bool,
    ) -> bool {
        let pinned = self.float_layer.enabled();
        if self.pan_active
            || self.workspace_pan.is_some()
            || self.switcher_active
            || (pinned && !(explicit_switch && self.hide_floats_on_alt_tab))
        {
            return false;
        }
        let Some((m, w)) = owner else { return false };
        if !explicit_switch
            && (self.focused_monitor_idx() != m || self.focused_workspace_idx().ok() != Some(w))
        {
            return false;
        }
        let Ok(src) = self.focused_workspace() else {
            return false;
        };
        self.monitors()
            .get(m)
            .and_then(|mon| mon.workspaces().get(w))
            .is_some_and(|dst| dismiss_on_activation(src, dst, target, pinned, from))
            && !(pinned && source_float(src, from).is_some_and(crate::native_fullscreen::active))
            && !WindowsApi::has_owner(target)
            && WindowsApi::is_window_visible(target)
            && !WindowsApi::is_iconic(target)
            && WindowsApi::is_window_cloaked(target).is_ok_and(|cloaked| !cloaked)
            && !crate::animation::transition::is_entering(target)
            && !crate::animation::transition::is_exiting(target)
            && !crate::animation::transition::is_passive_departure(target)
            && WindowsApi::foreground_window().ok() == Some(target)
    }

    pub(crate) fn dismiss_source_floats(&mut self, target: isize) -> color_eyre::Result<()> {
        let windows = self
            .focused_workspace()?
            .floating_windows()
            .iter()
            .copied()
            .collect::<Vec<_>>();
        for win in windows {
            if WindowsApi::foreground_window().ok() != Some(target) {
                break;
            }
            let h = win.hwnd;
            if h == target
                || !win.is_window()
                || !win.is_visible()
                || win.is_miminized()
                || win.is_cloaked().unwrap_or(true)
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
                let ws = self.focused_workspace_mut()?;
                ws.remember_minimized_window(h);
                ws.remove_window(h)?;
            }
        }
        let ws = self.focused_workspace_mut()?;
        if ws.floating_windows().is_empty()
            || (tile(ws, target) && WindowsApi::foreground_window().ok() == Some(target))
        {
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
    fn only_a_tile_dismisses_the_float_group() {
        let mut ws = Workspace::default();
        ws.tile = true;
        let mut c = Container::default();
        c.add_window(Window::from(1));
        ws.insert_container_at_idx(0, c);
        for h in [10, 11, 12] {
            ws.floating_windows_mut().push_back(Window::from(h));
        }
        // A -> B -> Scratchpad -> unowned popup -> side panel -> A.
        for (from, to) in [(10, 11), (11, 12), (12, 30), (30, 31), (31, 10)] {
            assert!(!dismiss_on_activation(&ws, &ws, to, false, Some(from)));
        }
        for from in [None, Some(10), Some(31)] {
            assert!(dismiss_on_activation(&ws, &ws, 1, false, from));
        }
        assert!(!dismiss_on_activation(&ws, &ws, 1, true, Some(31)));
        assert!(dismiss_on_activation(&ws, &ws, 1, true, Some(10)));
        ws.tile = false;
        assert!(!dismiss_on_activation(&ws, &ws, 1, false, Some(10)));
    }
    #[test]
    fn no_dismissal_for_a_different_workspace_or_a_restoring_float() {
        let mut ws = Workspace::default();
        ws.tile = true;
        ws.floating_windows_mut().push_back(Window::from(10));
        ws.minimized_origins.insert(11, MinimizedOrigin::Floating);
        let mut other = Workspace::default();
        other.tile = true;
        let mut c = Container::default();
        c.add_window(Window::from(20));
        other.insert_container_at_idx(0, c);
        for h in [10, 11, 20, 99] {
            assert!(!dismiss_on_activation(&ws, &ws, h, false, Some(10)));
        }
        assert!(!dismiss_on_activation(&other, &other, 20, false, None));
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
