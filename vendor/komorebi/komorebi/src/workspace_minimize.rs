//! A single snapshot of the focused workspace. WinEvents remain the only
//! writer of minimized slots, including when an application refuses a request.
use crate::styles::WindowStyle;
use crate::window_manager::WindowManager;
use crate::workspace::{MinimizedOrigin, Workspace};
use crate::{Window, WindowsApi};
use color_eyre::eyre;
use windows::Win32::UI::WindowsAndMessaging::SW_RESTORE;

#[derive(Debug, PartialEq)]
enum Plan {
    Minimize(Vec<isize>),
    Restore(Vec<isize>),
}

fn plan(
    workspace: &Workspace,
    eligible: impl Fn(isize, bool) -> bool,
    foreground: Option<isize>,
) -> Plan {
    // A mixed workspace restores its already-minimized members in one press.
    let mut minimized: Vec<_> = workspace
        .minimized_origins
        .iter()
        .filter_map(|(&h, origin)| {
            let order = match origin {
                MinimizedOrigin::Tiling(index) => *index,
                MinimizedOrigin::Floating => usize::MAX,
            };
            eligible(h, true).then_some((order, h))
        })
        .collect();
    minimized.sort_unstable();
    if !minimized.is_empty() {
        return Plan::Restore(minimized.into_iter().map(|(_, h)| h).collect());
    }
    let mut shown = Vec::new();
    for window in workspace.visible_windows().into_iter().flatten() {
        let h = window.hwnd;
        if eligible(h, false) && !shown.contains(&h) {
            shown.push(h);
        }
    }
    // Minimize the focused window last to avoid refocusing each neighbour.
    shown.sort_by_key(|&h| Some(h) == foreground);
    Plan::Minimize(shown)
}

impl WindowManager {
    pub(crate) fn toggle_workspace_minimize(&self) -> eyre::Result<()> {
        if self.is_paused || self.pan_active || self.switcher_active {
            return Ok(());
        }
        let workspace = self.focused_workspace()?;
        let foreground = WindowsApi::foreground_window().ok();
        let eligible = |h, restoring| {
            let window = Window::from(h);
            if self.scratchpad.contains(h)
                || crate::HIDDEN_HWNDS.lock().contains(&h)
                || !window.is_visible()
                || window.is_miminized() != restoring
                || !window.is_cloaked().is_ok_and(|cloaked| !cloaked)
            {
                return false;
            }
            window.style().is_ok_and(|style| {
                !style.contains(WindowStyle::DISABLED)
                    && (restoring || style.contains(WindowStyle::MINIMIZEBOX))
            })
        };
        match plan(workspace, eligible, foreground) {
            Plan::Minimize(windows) => {
                for h in windows {
                    WindowsApi::minimize_window(h);
                }
            }
            Plan::Restore(windows) => {
                // Restore without activation when focus is already on an app.
                // If only the desktop remains, activate a single primary tile.
                let need_focus = !foreground.is_some_and(|h| workspace.contains_window(h));
                for (i, &h) in windows.iter().enumerate().rev() {
                    if i == 0 && need_focus {
                        WindowsApi::show_window(h, SW_RESTORE);
                    } else {
                        WindowsApi::restore_window(h);
                    }
                }
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::container::Container;

    #[test]
    fn toggle_minimize_uses_only_current_tiles_and_ordinary_floats() {
        let mut ws = Workspace::default();
        assert_eq!(plan(&ws, |_, _| true, None), Plan::Minimize(vec![]));
        for id in [1, 2, 3] {
            let mut tile = Container::default();
            tile.windows_mut().push_back(Window::from(id));
            ws.containers_mut().push_back(tile);
        }
        ws.floating_windows_mut()
            .extend([Window::from(4), Window::from(5)]);
        let allowed = |h, restoring: bool| !restoring && ![3, 5].contains(&h);
        assert_eq!(plan(&ws, allowed, Some(1)), Plan::Minimize(vec![2, 4, 1]));
        ws.minimized_origins.insert(3, MinimizedOrigin::Tiling(1));
        // A stale minimized handle or a Scratchpad member is not a live restore target.
        assert_eq!(plan(&ws, allowed, Some(1)), Plan::Minimize(vec![2, 4, 1]));
        ws.minimized_origins.insert(6, MinimizedOrigin::Floating);
        ws.minimized_origins.insert(7, MinimizedOrigin::Tiling(0));
        let mixed = |h, restoring| [3, 6, 7].contains(&h) == restoring;
        assert_eq!(plan(&ws, mixed, Some(2)), Plan::Restore(vec![7, 3, 6]));
        ws.containers_mut().clear();
        ws.floating_windows_mut().clear();
        assert_eq!(plan(&ws, mixed, None), Plan::Restore(vec![7, 3, 6]));
    }

    #[test]
    fn hotkey_wire_format_is_stable() {
        use crate::core::{ScratchpadAction as Pad, SocketMessage as Msg, StateQuery};
        for (msg, expected) in [
            (
                Msg::ToggleWorkspaceMinimize,
                r#"{"type":"ToggleWorkspaceMinimize"}"#,
            ),
            (
                Msg::Query(StateQuery::MinimizeContext),
                r#"{"type":"Query","content":"MinimizeContext"}"#,
            ),
            (
                Msg::ToggleScratchpad(Pad::Recent),
                r#"{"type":"ToggleScratchpad","content":"Recent"}"#,
            ),
            (
                Msg::ToggleScratchpad(Pad::Add(123)),
                r#"{"type":"ToggleScratchpad","content":{"Add":123}}"#,
            ),
            (
                Msg::ToggleScratchpad(Pad::Remove(123)),
                r#"{"type":"ToggleScratchpad","content":{"Remove":123}}"#,
            ),
            (
                Msg::ToggleScratchpad(Pad::Pick(123)),
                r#"{"type":"ToggleScratchpad","content":{"Pick":123}}"#,
            ),
        ] {
            assert_eq!(serde_json::to_string(&msg).unwrap(), expected);
        }
    }
}
