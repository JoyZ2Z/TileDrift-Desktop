use crate::window::Window;
use crate::windows_api::WindowsApi;
use crate::workspace::{Workspace, WorkspaceLayer};
use windows::Win32::UI::Input::KeyboardAndMouse::{GetAsyncKeyState, VK_LWIN, VK_RWIN};
use windows::Win32::UI::WindowsAndMessaging::GetShellWindow;

fn visible(hwnd: isize) -> bool {
    Window::from(hwnd).is_visible()
        && !WindowsApi::is_iconic(hwnd)
        && WindowsApi::is_window_cloaked(hwnd).is_ok_and(|cloaked| !cloaked)
}

pub(crate) fn recover_focus(workspace: &Workspace, hwnd: isize) {
    let selected = workspace
        .monocle_container
        .as_ref()
        .or_else(|| workspace.focused_container())
        .and_then(|container| container.focused_window());
    // SAFETY: These reads neither activate windows nor simulate keystrokes.
    let shell = unsafe { GetShellWindow() }.0 as isize;
    let win_key_down = unsafe {
        GetAsyncKeyState(i32::from(VK_LWIN.0)) < 0 || GetAsyncKeyState(i32::from(VK_RWIN.0)) < 0
    };
    if !workspace.tile
        || workspace.layer != WorkspaceLayer::Floating
        || !workspace.floating_windows().is_empty()
        || workspace.maximized_window.is_some()
        || selected.is_none_or(|selected| selected.hwnd != hwnd)
        || WindowsApi::alt_is_down()
        || win_key_down
        || !visible(hwnd)
    {
        return;
    }
    let before = WindowsApi::foreground_window().ok();
    if before == Some(hwnd)
        || before.is_some_and(|active| {
            active != shell
                && visible(active)
                && !Window::from(active)
                    .class()
                    .is_ok_and(|class| matches!(class.as_str(), "Progman" | "WorkerW"))
        })
    {
        return;
    }
    if WindowsApi::foreground_window().ok() == before && visible(hwnd) {
        let _ = Window::from(hwnd).focus(false);
    }
}
