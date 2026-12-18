use crate::AnimationStyle;
use crate::FLOATING_APPLICATIONS;
use crate::FLOATING_WINDOW_TOGGLE_ASPECT_RATIO;
use crate::HIDDEN_HWNDS;
use crate::HIDING_BEHAVIOUR;
use crate::IGNORE_IDENTIFIERS;
use crate::LAYERED_WHITELIST;
use crate::MANAGE_IDENTIFIERS;
use crate::NO_TITLEBAR;
use crate::PERMAIGNORE_CLASSES;
use crate::REGEX_IDENTIFIERS;
use crate::SLOW_APPLICATION_COMPENSATION_TIME;
use crate::SLOW_APPLICATION_IDENTIFIERS;
use crate::WSL2_UI_PROCESSES;
use crate::animation::ANIMATION_DURATION_GLOBAL;
use crate::animation::ANIMATION_DURATION_PER_ANIMATION;
use crate::animation::ANIMATION_ENABLED_GLOBAL;
use crate::animation::ANIMATION_ENABLED_PER_ANIMATION;
use crate::animation::ANIMATION_MANAGER;
use crate::animation::ANIMATION_STYLE_GLOBAL;
use crate::animation::ANIMATION_STYLE_PER_ANIMATION;
use crate::animation::AnimationEngine;
use crate::animation::RenderDispatcher;
use crate::animation::lerp::Lerp;
use crate::animation::native_dispatcher::NativeDispatcher;
use crate::animation::prefix::AnimationPrefix;
use crate::animation::prefix::new_animation_key;
use crate::animation::transition;
use crate::border_manager;
use crate::cloaked;
use crate::com::try_set_cloak;
use crate::core::ApplicationIdentifier;
use crate::core::HidingBehaviour;
use crate::core::Rect;
use crate::core::config_generation::IdWithIdentifier;
use crate::core::config_generation::MatchingRule;
use crate::core::config_generation::MatchingStrategy;
use crate::live_resize;
use crate::styles::ExtendedWindowStyle;
use crate::styles::WindowStyle;
use crate::transparency_manager;
use crate::window_manager_event::WindowManagerEvent;
use crate::windows_api;
use crate::windows_api::WindowsApi;
use color_eyre::eyre;
use crossbeam_utils::atomic::AtomicConsume;
use regex::Regex;
use serde::Deserialize;
use serde::Serialize;
use serde::Serializer;
use serde::ser::SerializeStruct;
use std::cell::Cell;
use std::collections::HashMap;
use std::convert::TryFrom;
use std::fmt::Display;
use std::fmt::Formatter;
use std::fmt::Write as _;
use std::sync::Arc;
use std::sync::atomic::AtomicI32;
use std::sync::atomic::Ordering;
use std::thread;
use std::time::Duration;
use strum::Display;
use strum::EnumString;
use windows::Win32::Foundation::HWND;
use windows::Win32::Graphics::Dwm::{DWMWA_TRANSITIONS_FORCEDISABLED, DwmSetWindowAttribute};
use windows_core::BOOL;

pub static MINIMUM_WIDTH: AtomicI32 = AtomicI32::new(0);
pub static MINIMUM_HEIGHT: AtomicI32 = AtomicI32::new(0);

thread_local! {
    static INITIAL_PLACEMENT: Cell<Option<isize>> = const { Cell::new(None) };
    static SAVING_RESTART: Cell<bool> = const { Cell::new(false) };
}

// Window deserialization needs only the HWND. Avoid querying or persisting
// document titles during shutdown. Other threads still serve full IPC messages.
pub(crate) fn restart_bytes(value: &impl Serialize) -> serde_json::Result<Vec<u8>> {
    struct Reset(bool);
    impl Drop for Reset {
        fn drop(&mut self) {
            SAVING_RESTART.set(self.0);
        }
    }
    let _reset = Reset(SAVING_RESTART.replace(true));
    serde_json::to_vec(value)
}

#[test]
fn restart_serialization_is_scoped_and_does_not_include_window_metadata() {
    let window = Window::from(0);
    let bytes = restart_bytes(&[window]).unwrap();
    assert_eq!(bytes, br#"[{"hwnd":0}]"#);
    assert_eq!(
        serde_json::from_slice::<Vec<Window>>(&bytes).unwrap(),
        vec![window]
    );
    assert!(!SAVING_RESTART.get());
    let invalid = std::collections::HashMap::from([((1, 2), window)]);
    assert!(restart_bytes(&invalid).is_err());
    assert!(!SAVING_RESTART.get());
}

/// Places one newly managed window directly and temporarily suppresses its DWM transitions
/// through the first layout pass, including any restore from a maximized startup size.
pub(crate) struct InitialPlacement {
    previous: Option<isize>,
    _transitions: Option<DwmTransitionPause>,
}

impl InitialPlacement {
    pub(crate) fn begin(window: Window) -> Self {
        let previous = INITIAL_PLACEMENT.with(|target| target.replace(Some(window.hwnd)));
        Self {
            previous,
            _transitions: if previous == Some(window.hwnd) {
                None
            } else {
                DwmTransitionPause::begin(window)
            },
        }
    }

    fn targets(hwnd: isize) -> bool {
        INITIAL_PLACEMENT.with(|target| target.get() == Some(hwnd))
    }
}

impl Drop for InitialPlacement {
    fn drop(&mut self) {
        INITIAL_PLACEMENT.with(|target| target.set(self.previous));
    }
}

// Scope the write-only DWM override to the operation or native switcher session.
// Never enable animations on a different window if the app exits in the call.
#[must_use]
pub(crate) struct DwmTransitionPause {
    window: Window,
    owner: (u32, u32),
}

impl DwmTransitionPause {
    fn begin(window: Window) -> Option<Self> {
        let owner = WindowsApi::window_thread_process_id(window.hwnd);
        if owner.0 == 0 || owner.1 == 0 || !Self::set_transitions_disabled(window, true) {
            return None;
        }
        Some(Self { window, owner })
    }

    pub(crate) fn for_switcher(hwnd: isize) -> Option<Self> {
        Self::begin(Window::from(hwnd))
    }

    pub(crate) fn for_scratchpad(hwnd: isize) -> Option<Self> {
        if InitialPlacement::targets(hwnd) {
            return None;
        }
        Self::begin(Window::from(hwnd))
    }

    fn set_transitions_disabled(window: Window, disabled: bool) -> bool {
        let value = BOOL::from(disabled);
        // SAFETY: The attribute takes a pointer to a BOOL of the supplied size.
        unsafe {
            DwmSetWindowAttribute(
                window.hwnd(),
                DWMWA_TRANSITIONS_FORCEDISABLED,
                std::ptr::addr_of!(value).cast(),
                size_of::<BOOL>() as u32,
            )
        }
        .is_ok()
    }
}

impl Drop for DwmTransitionPause {
    fn drop(&mut self) {
        if WindowsApi::window_thread_process_id(self.window.hwnd) == self.owner {
            Self::set_transitions_disabled(self.window, false);
        }
    }
}

#[cfg(test)]
#[test]
fn initial_placement_targets_only_the_first_window_for_the_duration_of_the_layout() {
    let window = Window::from(-10);
    let neighbour = Window::from(-11);
    assert!(!InitialPlacement::targets(window.hwnd));
    {
        let _placement = InitialPlacement::begin(window);
        assert!(InitialPlacement::targets(window.hwnd));
        assert!(!InitialPlacement::targets(neighbour.hwnd));
    }
    assert!(!InitialPlacement::targets(window.hwnd));
}

#[derive(Debug, Default, Clone, Copy, Deserialize, PartialEq)]
#[cfg_attr(feature = "schemars", derive(schemars::JsonSchema))]
pub struct Window {
    pub hwnd: isize,
}

impl From<isize> for Window {
    fn from(value: isize) -> Self {
        Self { hwnd: value }
    }
}

impl From<HWND> for Window {
    fn from(value: HWND) -> Self {
        Self {
            hwnd: value.0 as isize,
        }
    }
}

#[allow(clippy::module_name_repetitions)]
#[derive(Debug, Clone, Serialize)]
#[cfg_attr(feature = "schemars", derive(schemars::JsonSchema))]
pub struct WindowDetails {
    pub title: String,
    pub exe: String,
    pub class: String,
}

impl TryFrom<Window> for WindowDetails {
    type Error = eyre::ErrReport;

    fn try_from(value: Window) -> std::result::Result<Self, Self::Error> {
        Ok(Self {
            title: value.title()?,
            exe: value.exe()?,
            class: value.class()?,
        })
    }
}

impl Display for Window {
    fn fmt(&self, f: &mut Formatter<'_>) -> std::fmt::Result {
        let mut display = format!("(hwnd: {}", self.hwnd);

        if let Ok(title) = self.title() {
            write!(display, ", title: {title}")?;
        }

        if let Ok(exe) = self.exe() {
            write!(display, ", exe: {exe}")?;
        }

        if let Ok(class) = self.class() {
            write!(display, ", class: {class}")?;
        }

        write!(display, ")")?;

        write!(f, "{display}")
    }
}

impl Serialize for Window {
    fn serialize<S>(&self, serializer: S) -> eyre::Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        if SAVING_RESTART.get() {
            let mut state = serializer.serialize_struct("Window", 1)?;
            state.serialize_field("hwnd", &self.hwnd)?;
            return state.end();
        }
        let mut state = serializer.serialize_struct("Window", 5)?;
        state.serialize_field("hwnd", &self.hwnd)?;
        state.serialize_field(
            "title",
            &self
                .title()
                .unwrap_or_else(|_| String::from("could not get window title")),
        )?;
        state.serialize_field(
            "exe",
            &self
                .exe()
                .unwrap_or_else(|_| String::from("could not get window exe")),
        )?;
        state.serialize_field(
            "class",
            &self
                .class()
                .unwrap_or_else(|_| String::from("could not get window class")),
        )?;
        state.serialize_field(
            "rect",
            &WindowsApi::window_rect(self.hwnd).unwrap_or_default(),
        )?;
        state.end()
    }
}

struct TransparencyRenderDispatcher {
    hwnd: isize,
    revision: Arc<()>,
    start_opacity: u8,
    target_opacity: u8,
    style: AnimationStyle,
    is_opaque: bool,
}

impl TransparencyRenderDispatcher {
    const PREFIX: AnimationPrefix = AnimationPrefix::Transparency;

    pub fn new(
        hwnd: isize,
        revision: Arc<()>,
        is_opaque: bool,
        start_opacity: u8,
        target_opacity: u8,
        style: AnimationStyle,
    ) -> Self {
        Self {
            hwnd,
            revision,
            start_opacity,
            target_opacity,
            style,
            is_opaque,
        }
    }
}

impl RenderDispatcher for TransparencyRenderDispatcher {
    fn get_animation_key(&self) -> String {
        new_animation_key(TransparencyRenderDispatcher::PREFIX, self.hwnd.to_string())
    }

    fn pre_render(&self) -> eyre::Result<()> {
        if !self.is_opaque {
            transparency_manager::apply(self.hwnd, &self.revision, false, || {
                Window::from(self.hwnd).set_layered_style()
            })?;
        }

        Ok(())
    }

    fn render(&self, progress: f64) -> eyre::Result<()> {
        transparency_manager::apply(self.hwnd, &self.revision, false, || {
            WindowsApi::set_transparent(
                self.hwnd,
                self.start_opacity
                    .lerp(self.target_opacity, progress, self.style),
            )
        })
    }

    fn post_render(&self) -> eyre::Result<()> {
        if self.is_opaque {
            transparency_manager::apply(self.hwnd, &self.revision, true, || {
                Window::from(self.hwnd).clear_layered_style()
            })?;
        }

        Ok(())
    }
}

#[derive(Copy, Clone, Debug, Display, EnumString, Serialize, Deserialize, PartialEq)]
#[cfg_attr(feature = "schemars", derive(schemars::JsonSchema))]
#[serde(untagged)]
/// Aspect ratio for temporarily floating windows
pub enum AspectRatio {
    /// Predefined aspect ratio
    #[cfg_attr(feature = "schemars", schemars(title = "Predefined"))]
    Predefined(PredefinedAspectRatio),
    /// Custom W:H aspect ratio
    #[cfg_attr(feature = "schemars", schemars(title = "Custom"))]
    Custom(i32, i32),
}

impl Default for AspectRatio {
    fn default() -> Self {
        AspectRatio::Predefined(PredefinedAspectRatio::default())
    }
}

#[derive(Copy, Clone, Debug, Default, Display, EnumString, Serialize, Deserialize, PartialEq)]
#[cfg_attr(feature = "schemars", derive(schemars::JsonSchema))]
/// Predefined aspect ratio
pub enum PredefinedAspectRatio {
    /// 21:9
    Ultrawide,
    /// 16:9
    Widescreen,
    /// 4:3
    #[default]
    Standard,
}

impl AspectRatio {
    pub fn width_and_height(self) -> (i32, i32) {
        match self {
            AspectRatio::Predefined(predefined) => match predefined {
                PredefinedAspectRatio::Ultrawide => (21, 9),
                PredefinedAspectRatio::Widescreen => (16, 9),
                PredefinedAspectRatio::Standard => (4, 3),
            },
            AspectRatio::Custom(w, h) => (w, h),
        }
    }
}

impl Window {
    pub const fn hwnd(self) -> HWND {
        HWND(windows_api::as_ptr!(self.hwnd))
    }

    pub fn move_to_area(&mut self, current_area: &Rect, target_area: &Rect) -> eyre::Result<()> {
        let current_rect = WindowsApi::window_rect(self.hwnd)?;
        let x_diff = target_area.left - current_area.left;
        let y_diff = target_area.top - current_area.top;
        let x_ratio = f32::abs((target_area.right as f32) / (current_area.right as f32));
        let y_ratio = f32::abs((target_area.bottom as f32) / (current_area.bottom as f32));
        let window_relative_x = current_rect.left - current_area.left;
        let window_relative_y = current_rect.top - current_area.top;
        let corrected_relative_x = (window_relative_x as f32 * x_ratio) as i32;
        let corrected_relative_y = (window_relative_y as f32 * y_ratio) as i32;
        let window_x = current_area.left + corrected_relative_x;
        let window_y = current_area.top + corrected_relative_y;
        let left = x_diff + window_x;
        let top = y_diff + window_y;

        let corrected_width = (current_rect.right as f32 * x_ratio) as i32;
        let corrected_height = (current_rect.bottom as f32 * y_ratio) as i32;

        let new_rect = Rect {
            left,
            top,
            right: corrected_width,
            bottom: corrected_height,
        };

        let is_maximized = &new_rect == target_area;
        if is_maximized {
            windows_api::WindowsApi::unmaximize_window(self.hwnd);
            let animation_enabled = ANIMATION_ENABLED_PER_ANIMATION.lock();
            let move_enabled = animation_enabled
                .get(&NativeDispatcher::PREFIX)
                .is_some_and(|v| *v);
            drop(animation_enabled);

            if move_enabled || ANIMATION_ENABLED_GLOBAL.load(Ordering::SeqCst) {
                let anim_count = ANIMATION_MANAGER
                    .lock()
                    .count_in_progress(NativeDispatcher::PREFIX);
                self.set_position(&new_rect, true)?;
                let hwnd = self.hwnd;
                // Wait for the animation to finish before maximizing the window again, otherwise
                // we would be maximizing the window on the current monitor anyway
                thread::spawn(move || {
                    let mut new_anim_count = ANIMATION_MANAGER
                        .lock()
                        .count_in_progress(NativeDispatcher::PREFIX);
                    let mut max_wait = 2000; // Max waiting time. No one will be using an animation longer than 2s, right? RIGHT??? WHY?
                    while new_anim_count > anim_count && max_wait > 0 {
                        thread::sleep(Duration::from_millis(10));
                        new_anim_count = ANIMATION_MANAGER
                            .lock()
                            .count_in_progress(NativeDispatcher::PREFIX);
                        max_wait -= 1;
                    }
                    windows_api::WindowsApi::maximize_window(hwnd);
                });
            } else {
                self.set_position(&new_rect, true)?;
                windows_api::WindowsApi::maximize_window(self.hwnd);
            }
        } else {
            self.set_position(&new_rect, true)?;
        }

        Ok(())
    }

    pub fn center(&mut self, work_area: &Rect, resize: bool) -> eyre::Result<()> {
        let (target_width, target_height) = if resize {
            let (aspect_ratio_width, aspect_ratio_height) = FLOATING_WINDOW_TOGGLE_ASPECT_RATIO
                .lock()
                .width_and_height();
            let target_height = work_area.bottom / 2;
            let target_width = (target_height * aspect_ratio_width) / aspect_ratio_height;
            (target_width, target_height)
        } else {
            let current_rect = WindowsApi::window_rect(self.hwnd)?;
            (current_rect.right, current_rect.bottom)
        };

        let x = work_area.left + ((work_area.right - target_width) / 2);
        let y = work_area.top + ((work_area.bottom - target_height) / 2);

        self.set_position(
            &Rect {
                left: x,
                top: y,
                right: target_width,
                bottom: target_height,
            },
            true,
        )
    }

    pub fn set_position(&self, layout: &Rect, top: bool) -> eyre::Result<()> {
        // a window of the workspace that has been switched to slides in from the
        // side of the monitor, which is so even if it is where the layout puts it
        // already, as it was when it was hidden
        if let Some(slid) = transition::slide_in(*self, layout, top) {
            return slid;
        }

        // and it is put where it goes by that animation, which a layout that is
        // done while it is on its way is not to cancel
        if transition::is_sliding_in(self.hwnd) {
            return Ok(());
        }

        // a window that the user has hold of by an edge is where they put it, until
        // they let go
        if live_resize::native_drag_owns(self.hwnd) {
            return Ok(());
        }

        if !live_resize::is_stepping()
            && (live_resize::tracked_by_pan(self.hwnd)
                || crate::animation::native_frame::settling_to(self.hwnd, layout))
        {
            return Ok(());
        }

        let window_rect = WindowsApi::window_rect(self.hwnd)?;

        NativeDispatcher::supersede_move(self.hwnd);
        if live_resize::is_stepping() && crate::animation::native_frame::collecting_column() {
            // Include unchanged rectangles too: on a rapid reversal a previous
            // asynchronous move may still be on its way to this HWND.
            if window_rect != *layout {
                crate::windows_api::chromium::forget(self.hwnd);
            }
            crate::animation::native_frame::position(self.hwnd, *layout);
            return Ok(());
        }
        if window_rect.eq(layout) {
            if live_resize::is_stepping() {
                tracing::debug!(
                    "live resize: hwnd {} is where it is to be, {layout:?}",
                    self.hwnd
                );
                live_resize::record_pan_target(self.hwnd, layout);
            }

            return Ok(());
        }

        crate::windows_api::chromium::forget(self.hwnd);
        // the neighbours of a window being dragged follow it as it goes, which is
        // not to be seen catching up
        if live_resize::is_stepping() {
            // A Pan landing is collected as a single batch on the render worker.
            if live_resize::record_pan_target(self.hwnd, layout) {
                return Ok(());
            }

            if live_resize::is_catching_up(self.hwnd, layout) {
                tracing::debug!(
                    "live resize: hwnd {} is at {window_rect:?}, not yet where it was sent, left alone for {layout:?}",
                    self.hwnd
                );
                return Ok(());
            }

            tracing::debug!(
                "live resize: hwnd {} sent to {layout:?} from {window_rect:?} ({})",
                self.hwnd,
                if live_resize::is_pacing() {
                    "step"
                } else {
                    "end"
                }
            );
            live_resize::sent(self.hwnd, layout);
            if live_resize::is_pacing() {
                crate::animation::native_frame::position(self.hwnd, *layout);
                return Ok(());
            }
            return WindowsApi::position_window(self.hwnd, layout, top, true);
        }

        // a command that resizes windows puts them where they go at once: one that is on its
        // way somewhere is stopped where it is, first
        let initial_placement = InitialPlacement::targets(self.hwnd);
        if initial_placement || live_resize::is_in_place() {
            let key = new_animation_key(NativeDispatcher::PREFIX, self.hwnd.to_string());
            if ANIMATION_MANAGER.lock().in_progress(&key) {
                AnimationEngine::cancel(&key);
            }

            // Commit the first rectangle before ending the DWM transition override.
            return WindowsApi::position_window(self.hwnd, layout, top, !initial_placement);
        }

        let animation_enabled = ANIMATION_ENABLED_PER_ANIMATION.lock();
        let move_enabled = animation_enabled.get(&NativeDispatcher::PREFIX);

        if move_enabled.is_some_and(|enabled| *enabled)
            || ANIMATION_ENABLED_GLOBAL.load(Ordering::SeqCst)
        {
            let duration = Duration::from_millis(
                *ANIMATION_DURATION_PER_ANIMATION
                    .lock()
                    .get(&NativeDispatcher::PREFIX)
                    .unwrap_or(&ANIMATION_DURATION_GLOBAL.load(Ordering::SeqCst)),
            );
            let style = *ANIMATION_STYLE_PER_ANIMATION
                .lock()
                .get(&NativeDispatcher::PREFIX)
                .unwrap_or(&ANIMATION_STYLE_GLOBAL.lock());

            let render_dispatcher =
                NativeDispatcher::new(self.hwnd, window_rect, *layout, top, style);

            AnimationEngine::animate(render_dispatcher, duration)
        } else {
            WindowsApi::position_window(self.hwnd, layout, top, true)
        }
    }

    pub fn is_maximized(self) -> bool {
        WindowsApi::is_zoomed(self.hwnd)
    }

    pub fn is_miminized(self) -> bool {
        WindowsApi::is_iconic(self.hwnd)
    }

    pub fn is_visible(self) -> bool {
        WindowsApi::is_window_visible(self.hwnd)
    }

    pub fn hide_with_border(self, hide_border: bool) {
        self.try_hide(hide_border);
    }

    pub(crate) fn try_hide(self, hide_border: bool) -> bool {
        crate::windows_api::chromium::forget(self.hwnd);
        // Workspace transitions hide their own outgoing windows.
        if transition::is_exiting(self.hwnd) {
            return false;
        }
        if !self.set_hidden(true) {
            return false;
        }
        if hide_border {
            border_manager::hide_border(self.hwnd);
        }
        true
    }

    // Only commit the recovery record after Shell accepted the operation.
    #[allow(deprecated)]
    fn set_hidden(self, hide: bool) -> bool {
        let mut hidden = HIDDEN_HWNDS.lock();
        let mode = *HIDING_BEHAVIOUR.lock();
        // Layout tests use synthetic HWNDs. Never issue shell operations for them.
        if !cfg!(test) {
            match (mode, hide) {
                (HidingBehaviour::Cloak, _) => {
                    if !try_set_cloak(self.hwnd(), 1, if hide { 2 } else { 0 }) {
                        return false;
                    }
                }
                (HidingBehaviour::Hide, true) => WindowsApi::hide_window(self.hwnd),
                (HidingBehaviour::Minimize, true) => WindowsApi::minimize_window(self.hwnd),
                (_, false) => WindowsApi::restore_window(self.hwnd),
            }
        }
        let changed = update_hidden(&mut hidden, self.hwnd, hide);
        if changed && matches!(mode, HidingBehaviour::Cloak) {
            cloaked::record(&hidden);
        }
        true
    }

    pub fn hide(self) {
        self.hide_with_border(true);
    }

    pub fn restore_with_border(self, restore_border: bool) {
        // a workspace that is sliding in shows its windows itself, when they have
        // got there
        if transition::is_entering(self.hwnd) {
            return;
        }

        self.restore_real(restore_border);
    }

    pub(crate) fn restore_real(self, restore_border: bool) -> bool {
        if !self.set_hidden(false) {
            return false;
        }
        if restore_border {
            border_manager::show_border(self.hwnd);
        }
        true
    }

    pub fn restore(self) {
        self.restore_with_border(true);
    }

    pub fn minimize(self) {
        let exe = self.exe().unwrap_or_default();
        if !exe.contains("komorebi-bar") {
            WindowsApi::minimize_window(self.hwnd);
        }
    }

    pub fn close(self) -> eyre::Result<()> {
        WindowsApi::close_window(self.hwnd)
    }

    pub fn maximize(self) {
        let mut programmatically_hidden_hwnds = HIDDEN_HWNDS.lock();
        if let Some(idx) = programmatically_hidden_hwnds
            .iter()
            .position(|&hwnd| hwnd == self.hwnd)
        {
            programmatically_hidden_hwnds.remove(idx);
        }

        WindowsApi::maximize_window(self.hwnd);
    }

    pub fn unmaximize(self) {
        let mut programmatically_hidden_hwnds = HIDDEN_HWNDS.lock();
        if let Some(idx) = programmatically_hidden_hwnds
            .iter()
            .position(|&hwnd| hwnd == self.hwnd)
        {
            programmatically_hidden_hwnds.remove(idx);
        }

        WindowsApi::unmaximize_window(self.hwnd);
    }

    pub fn focus(self, mouse_follows_focus: bool) -> eyre::Result<()> {
        // Focusing a window that is hidden shows it, which is not for it to be
        // when it is yet to slide in: it is focused when its animation shows it
        if transition::is_entering(self.hwnd) {
            transition::focus_when_shown(self.hwnd, mouse_follows_focus);
            return Ok(());
        }

        // If the target window is already focused, do nothing.
        if let Ok(ihwnd) = WindowsApi::foreground_window()
            && ihwnd == self.hwnd
        {
            // Center cursor in Window
            if mouse_follows_focus {
                WindowsApi::center_cursor_in_rect(&WindowsApi::window_rect(self.hwnd)?)?;
            }

            return Ok(());
        }

        WindowsApi::raise_and_focus_window(self.hwnd)?;

        // Center cursor in Window
        if mouse_follows_focus {
            WindowsApi::center_cursor_in_rect(&WindowsApi::window_rect(self.hwnd)?)?;
        }

        Ok(())
    }

    pub fn is_focused(self) -> bool {
        WindowsApi::foreground_window().unwrap_or_default() == self.hwnd
    }

    pub fn transparent(self) -> eyre::Result<()> {
        let Some(revision) = transparency_manager::begin(self, false)? else {
            return Ok(());
        };
        let animation_enabled = ANIMATION_ENABLED_PER_ANIMATION.lock();
        let transparent_enabled = animation_enabled.get(&TransparencyRenderDispatcher::PREFIX);

        if transparent_enabled.is_some_and(|enabled| *enabled)
            || ANIMATION_ENABLED_GLOBAL.load(Ordering::SeqCst)
        {
            let duration = Duration::from_millis(
                *ANIMATION_DURATION_PER_ANIMATION
                    .lock()
                    .get(&TransparencyRenderDispatcher::PREFIX)
                    .unwrap_or(&ANIMATION_DURATION_GLOBAL.load(Ordering::SeqCst)),
            );
            let style = *ANIMATION_STYLE_PER_ANIMATION
                .lock()
                .get(&TransparencyRenderDispatcher::PREFIX)
                .unwrap_or(&ANIMATION_STYLE_GLOBAL.lock());

            let render_dispatcher = TransparencyRenderDispatcher::new(
                self.hwnd,
                revision,
                false,
                WindowsApi::get_transparent(self.hwnd).unwrap_or(255),
                transparency_manager::TRANSPARENCY_ALPHA.load_consume(),
                style,
            );

            AnimationEngine::animate(render_dispatcher, duration)
        } else {
            transparency_manager::apply(self.hwnd, &revision, false, || {
                self.apply_configured_alpha()
            })
        }
    }

    pub(crate) fn transparent_for_workspace_preview(self) -> eyre::Result<bool> {
        let Some(revision) = transparency_manager::begin(self, false)? else {
            return Ok(false);
        };
        let applied = transparency_manager::apply(self.hwnd, &revision, false, || {
            self.apply_configured_alpha()
        });
        if applied.is_err() {
            transparency_manager::release(self.hwnd);
        }
        applied.map(|()| true)
    }

    fn apply_configured_alpha(self) -> eyre::Result<()> {
        self.set_layered_style()?;
        WindowsApi::set_transparent(
            self.hwnd,
            transparency_manager::TRANSPARENCY_ALPHA.load_consume(),
        )
    }

    pub fn opaque(self) -> eyre::Result<()> {
        let Some(revision) = transparency_manager::begin(self, true)? else {
            return Ok(());
        };
        let animation_enabled = ANIMATION_ENABLED_PER_ANIMATION.lock();
        let transparent_enabled = animation_enabled.get(&TransparencyRenderDispatcher::PREFIX);

        if transparent_enabled.is_some_and(|enabled| *enabled)
            || ANIMATION_ENABLED_GLOBAL.load(Ordering::SeqCst)
        {
            let duration = Duration::from_millis(
                *ANIMATION_DURATION_PER_ANIMATION
                    .lock()
                    .get(&TransparencyRenderDispatcher::PREFIX)
                    .unwrap_or(&ANIMATION_DURATION_GLOBAL.load(Ordering::SeqCst)),
            );
            let style = *ANIMATION_STYLE_PER_ANIMATION
                .lock()
                .get(&TransparencyRenderDispatcher::PREFIX)
                .unwrap_or(&ANIMATION_STYLE_GLOBAL.lock());

            let render_dispatcher = TransparencyRenderDispatcher::new(
                self.hwnd,
                revision,
                true,
                WindowsApi::get_transparent(self.hwnd)
                    .unwrap_or(transparency_manager::TRANSPARENCY_ALPHA.load_consume()),
                255,
                style,
            );

            AnimationEngine::animate(render_dispatcher, duration)
        } else {
            transparency_manager::apply(self.hwnd, &revision, true, || self.clear_layered_style())
        }
    }

    fn set_layered_style(self) -> eyre::Result<()> {
        let mut style = self.ex_style()?;
        if !style.contains(ExtendedWindowStyle::LAYERED) {
            style.insert(ExtendedWindowStyle::LAYERED);
            self.update_ex_style(&style)?;
        }
        Ok(())
    }

    pub(crate) fn clear_layered_style(self) -> eyre::Result<()> {
        let mut style = self.ex_style()?;
        if style.contains(ExtendedWindowStyle::LAYERED) {
            style.remove(ExtendedWindowStyle::LAYERED);
            self.update_ex_style(&style)?;
        }
        Ok(())
    }

    pub fn set_accent(self, colour: u32) -> eyre::Result<()> {
        WindowsApi::set_window_accent(self.hwnd, Some(colour))
    }

    pub fn remove_accent(self) -> eyre::Result<()> {
        WindowsApi::set_window_accent(self.hwnd, None)
    }

    #[cfg(target_pointer_width = "64")]
    pub fn update_style(self, style: &WindowStyle) -> eyre::Result<()> {
        WindowsApi::update_style(self.hwnd, isize::try_from(style.bits())?)
    }

    #[cfg(target_pointer_width = "32")]
    pub fn update_style(self, style: &WindowStyle) -> eyre::Result<()> {
        WindowsApi::update_style(self.hwnd, i32::try_from(style.bits())?)
    }

    #[cfg(target_pointer_width = "64")]
    pub fn update_ex_style(self, style: &ExtendedWindowStyle) -> eyre::Result<()> {
        WindowsApi::update_ex_style(self.hwnd, isize::try_from(style.bits())?)
    }

    #[cfg(target_pointer_width = "32")]
    pub fn update_ex_style(self, style: &ExtendedWindowStyle) -> eyre::Result<()> {
        WindowsApi::update_ex_style(self.hwnd, i32::try_from(style.bits())?)
    }

    pub fn style(self) -> eyre::Result<WindowStyle> {
        // GWL_STYLE is a DWORD even on Win64. WS_POPUP can set the sign
        // bit on a borderless presentation window.
        let bits = WindowsApi::gwl_style(self.hwnd)? as u32;
        Ok(WindowStyle::from_bits_truncate(bits))
    }

    pub fn ex_style(self) -> eyre::Result<ExtendedWindowStyle> {
        let bits = u32::try_from(WindowsApi::gwl_ex_style(self.hwnd)?)?;
        Ok(ExtendedWindowStyle::from_bits_truncate(bits))
    }

    pub fn title(self) -> eyre::Result<String> {
        WindowsApi::window_text_w(self.hwnd)
    }

    pub fn path(self) -> eyre::Result<String> {
        let (process_id, _) = WindowsApi::window_thread_process_id(self.hwnd);
        let handle = WindowsApi::process_handle(process_id)?;
        let path = WindowsApi::exe_path(handle);
        WindowsApi::close_process(handle)?;
        path
    }

    pub fn exe(self) -> eyre::Result<String> {
        let (process_id, _) = WindowsApi::window_thread_process_id(self.hwnd);
        let handle = WindowsApi::process_handle(process_id)?;
        let exe = WindowsApi::exe(handle);
        WindowsApi::close_process(handle)?;
        exe
    }

    pub fn process_id(self) -> u32 {
        let (process_id, _) = WindowsApi::window_thread_process_id(self.hwnd);
        process_id
    }

    pub fn class(self) -> eyre::Result<String> {
        WindowsApi::real_window_class_w(self.hwnd)
    }

    pub fn is_cloaked(self) -> eyre::Result<bool> {
        WindowsApi::is_window_cloaked(self.hwnd)
    }

    pub fn is_window(self) -> bool {
        WindowsApi::is_window(self.hwnd)
    }

    pub fn remove_title_bar(self) -> eyre::Result<()> {
        let mut style = self.style()?;
        style.remove(WindowStyle::CAPTION);
        style.remove(WindowStyle::THICKFRAME);
        self.update_style(&style)
    }

    pub fn add_title_bar(self) -> eyre::Result<()> {
        let mut style = self.style()?;
        style.insert(WindowStyle::CAPTION);
        style.insert(WindowStyle::THICKFRAME);
        self.update_style(&style)
    }

    /// Raise the window to the top of the Z order, but do not activate or focus
    /// it. Use raise_and_focus_window to activate and focus a window.
    /// It also checks if there is a border attached to this window and if it is
    /// it raises it as well.
    pub fn raise(self) -> eyre::Result<()> {
        WindowsApi::raise_window(self.hwnd)?;
        if let Some(border_info) = crate::border_manager::window_border(self.hwnd) {
            WindowsApi::raise_window(border_info.border_hwnd)?;
        }
        Ok(())
    }

    /// Lower the window to the bottom of the Z order, but do not activate or focus
    /// it.
    /// It also checks if there is a border attached to this window and if it is
    /// it lowers it as well.
    pub fn lower(self) -> eyre::Result<()> {
        WindowsApi::lower_window(self.hwnd)?;
        if let Some(border_info) = crate::border_manager::window_border(self.hwnd) {
            WindowsApi::lower_window(border_info.border_hwnd)?;
        }
        Ok(())
    }

    #[tracing::instrument(fields(exe, title), skip(debug))]
    pub fn should_manage(
        self,
        event: Option<WindowManagerEvent>,
        debug: &mut RuleDebug,
    ) -> eyre::Result<bool> {
        if !self.is_window() {
            return Ok(false);
        }

        debug.is_window = true;

        let rect = WindowsApi::window_rect(self.hwnd).unwrap_or_default();

        if rect.right < MINIMUM_WIDTH.load(Ordering::SeqCst).max(2) {
            return Ok(false);
        }

        debug.has_minimum_width = true;

        if rect.bottom < MINIMUM_HEIGHT.load(Ordering::SeqCst).max(2) {
            return Ok(false);
        }

        debug.has_minimum_height = true;

        let Ok(title) = self.title() else {
            return Ok(false);
        };

        debug.has_title = !title.trim().is_empty();
        if !debug.has_title
            && !matches!((self.style(), self.ex_style()), (Ok(s), Ok(ex)) if main_window_hint(s, ex))
            && !self.class().is_ok_and(|class| class == "#32770")
        {
            return Ok(false);
        }

        let is_cloaked = self.is_cloaked().unwrap_or_default();

        debug.is_cloaked = is_cloaked;

        let mut allow_cloaked = false;

        if let Some(event) = event
            && matches!(
                event,
                WindowManagerEvent::Hide(_, _) | WindowManagerEvent::Cloak(_, _)
            )
        {
            allow_cloaked = true;
        }

        debug.allow_cloaked = allow_cloaked;

        match (allow_cloaked, is_cloaked) {
            // If allowing cloaked windows, we don't need to check the cloaked status
            (true, _) |
            // If not allowing cloaked windows, we need to ensure the window is not cloaked
            (false, false) => {
                if let (Ok(class), Ok(path)) = (self.class(), self.path()) {
                    // Use the same process identity for both kinds of rule.
                    let exe_name = path.rsplit('\\').next().unwrap_or_default().to_owned();
                    debug.title = Some(title.clone());
                    debug.exe_name = Some(exe_name.clone());
                    debug.class = Some(class.clone());
                    debug.path = Some(path.clone());
                    // calls for styles can fail quite often for events with windows that aren't really "windows"
                    // since we have moved up calls of should_manage to the beginning of the process_event handler,
                    // we should handle failures here gracefully to be able to continue the execution of process_event
                    if let (Ok(style), Ok(ex_style)) = (&self.style(), &self.ex_style()) {
                        debug.window_style = Some(*style);
                        debug.extended_window_style = Some(*ex_style);
                        let eligible = window_is_eligible(self.hwnd, &title, &exe_name, &class, &path, style, ex_style, event, debug);
                        debug.should_manage = eligible;
                        return Ok(eligible);
                    }
                }
            }
            _ => {}
        }

        Ok(false)
    }
}

#[derive(Debug, Default, Serialize, Deserialize)]
pub struct RuleDebug {
    pub should_manage: bool,
    pub is_window: bool,
    pub has_minimum_width: bool,
    pub has_minimum_height: bool,
    pub has_title: bool,
    pub is_cloaked: bool,
    pub allow_cloaked: bool,
    pub allow_layered_transparency: bool,
    pub window_style: Option<WindowStyle>,
    pub extended_window_style: Option<ExtendedWindowStyle>,
    pub title: Option<String>,
    pub exe_name: Option<String>,
    pub class: Option<String>,
    pub path: Option<String>,
    pub matches_permaignore_class: Option<String>,
    pub matches_ignore_identifier: Option<MatchingRule>,
    pub matches_managed_override: Option<MatchingRule>,
    pub matches_layered_whitelist: Option<MatchingRule>,
    pub matches_floating_applications: Option<MatchingRule>,
    #[serde(skip)]
    pub(crate) workspace_popup: bool,
    pub matches_wsl2_gui: Option<String>,
    pub matches_no_titlebar: Option<MatchingRule>,
}

impl RuleDebug {
    // Use the same decision for windows enumerated at startup and live Show.
    pub(crate) fn prefers_float(&self) -> bool {
        self.workspace_popup
            || self.matches_floating_applications.is_some()
            || (self.matches_managed_override.is_none()
                && self
                    .window_style
                    .is_some_and(|s| !s.contains(WindowStyle::THICKFRAME)))
    }

    // A rule for the application's non-main titles/classes is a secondary
    // window hint. A blanket "float this exe" rule is not.
    pub(crate) fn secondary(&self) -> bool {
        if self.workspace_popup {
            return true;
        }
        let Some(MatchingRule::Composite(rules)) = &self.matches_floating_applications else {
            return false;
        };
        rules.iter().any(|r| {
            matches!(r.kind, ApplicationIdentifier::Exe | ApplicationIdentifier::Class)
                && matches!(r.matching_strategy, Some(MatchingStrategy::Equals))
        }) && rules.iter().any(|r| {
            matches!(r.kind, ApplicationIdentifier::Title | ApplicationIdentifier::Class)
                && matches!(
                    r.matching_strategy,
                    Some(MatchingStrategy::DoesNotEqual
                        | MatchingStrategy::DoesNotContain
                        | MatchingStrategy::DoesNotStartWith
                        | MatchingStrategy::DoesNotEndWith)
                )
        })
    }

    // Scratchpad remembers applications, not every transient surface that can
    // be placed on a workspace. Keep a stronger signal for automatic enrollment.
    pub(crate) fn main_window_hint(&self) -> bool {
        matches!((self.window_style, self.extended_window_style), (Some(s), Some(ex))
            if main_window_hint(s, ex))
    }
}

fn main_window_hint(s: WindowStyle, ex: ExtendedWindowStyle) -> bool {
    ex.contains(ExtendedWindowStyle::APPWINDOW)
        || s.intersects(
            WindowStyle::THICKFRAME | WindowStyle::MINIMIZEBOX | WindowStyle::MAXIMIZEBOX,
        )
}

// A dialog can outlive a workspace switch even if it is absent from Alt+Tab.
// WS_POPUP by itself is also common on ordinary borderless main windows.
fn application_popup(
    s: WindowStyle,
    ex: ExtendedWindowStyle,
    exe: &str,
    class: &str,
    title: &str,
    owned: bool,
) -> bool {
    use ExtendedWindowStyle as Ex;
    use WindowStyle as Style;
    if s.contains(Style::CHILD)
        || ex.intersects(Ex::NOACTIVATE | Ex::TOOLWINDOW | Ex::TRANSPARENT)
        || matches!(class, "tooltips_class32" | "SysShadow" | "IME" | "MSCTFIME UI")
        || !crate::native_fullscreen::is_app_surface_candidate(exe, class)
    {
        return false;
    }
    let titled = !title.trim().is_empty();
    if crate::windows_api::float_layer::dialog_surface(s, ex, class) {
        return titled || class == "#32770";
    }
    if owned {
        return titled && (s.contains(Style::CAPTION) || s.contains(Style::POPUP));
    }
    titled
        && s.contains(Style::POPUP)
        && !main_window_hint(s, ex)
        && !ex.contains(Ex::TOPMOST)
}

// A task-switchable application need not use the system frame. Reject helper
// surfaces instead of requiring resize buttons or an explicit APPWINDOW bit.
fn app_frame(
    s: WindowStyle,
    ex: ExtendedWindowStyle,
    exe: &str,
    class: &str,
    titled: bool,
    owned: bool,
) -> bool {
    use ExtendedWindowStyle as Ex;
    use WindowStyle as Style;
    if s.contains(Style::CHILD)
        || ex.intersects(Ex::TOOLWINDOW | Ex::NOACTIVATE | Ex::DLGMODALFRAME | Ex::TRANSPARENT)
        || (owned && !s.contains(Style::CAPTION))
        || matches!(
            class,
            "#32768"
                | "#32769"
                | "#32770"
                | "tooltips_class32"
                | "SysShadow"
                | "IME"
                | "MSCTFIME UI"
        )
    {
        return false;
    }
    let decorated = s.contains(Style::CAPTION) && ex.contains(Ex::WINDOWEDGE);
    if !decorated && !crate::native_fullscreen::is_app_surface_candidate(exe, class) {
        return false;
    }
    // Do not capture a click-through layer, a bare pinned overlay or an
    // anonymous helper. Normal borderless windows can have just WS_POPUP.
    let hint = main_window_hint(s, ex);
    if !hint && (!titled || (ex.contains(Ex::TOPMOST) && !decorated)) {
        return false;
    }
    true
}

#[cfg(test)]
mod app_frame_tests {
    use super::{ExtendedWindowStyle as Ex, RuleDebug, WindowStyle as Style, app_frame};

    #[test]
    fn matches_switcher_filter_across_frame_variants() {
        // All combinations of ordinary app frames and the four task-switcher
        // exclusions in GlazeWM's Windows check_is_manageable.
        let styles = [
            Style::CAPTION,
            Style::POPUP,
            Style::THICKFRAME,
            Style::MINIMIZEBOX,
            Style::MAXIMIZEBOX,
            Style::CHILD,
        ];
        let extended = [
            Ex::APPWINDOW,
            Ex::WINDOWEDGE,
            Ex::LAYERED,
            Ex::NOACTIVATE,
            Ex::TOOLWINDOW,
        ];
        for bits in 0..4096 {
            let mut s = Style::VISIBLE;
            let mut ex = Ex::empty();
            for (i, flag) in styles.iter().enumerate() {
                if bits & (1 << i) != 0 {
                    s |= *flag;
                }
            }
            for (i, flag) in extended.iter().enumerate() {
                if bits & (1 << (i + styles.len())) != 0 {
                    ex |= *flag;
                }
            }
            let owner = bits & 2048 != 0;
            let expected = bits & (32 | 512 | 1024) == 0 && (!owner || bits & 1 != 0);
            assert_eq!(
                app_frame(s, ex, "App.exe", "Custom", true, owner),
                expected,
                "style={s:?} ex={ex:?} owner={owner}"
            );
        }
    }

    #[test]
    fn no_frame_or_caption_buttons_required_for_named_apps() {
        for s in [Style::VISIBLE, Style::VISIBLE | Style::POPUP] {
            assert!(app_frame(s, Ex::empty(), "App.exe", "Custom", true, false));
            assert!(app_frame(s, Ex::LAYERED, "App.exe", "Custom", true, false));
            assert!(!app_frame(
                s,
                Ex::empty(),
                "App.exe",
                "Custom",
                false,
                false
            ));
            assert!(app_frame(
                s,
                Ex::APPWINDOW,
                "App.exe",
                "Custom",
                false,
                false
            ));
            assert!(app_frame(
                s | Style::THICKFRAME,
                Ex::empty(),
                "App.exe",
                "Custom",
                false,
                false
            ));
        }
    }

    #[test]
    fn reject_shell_popups_and_pinned_overlays() {
        let popup = Style::VISIBLE | Style::POPUP;
        for ex in [
            Ex::NOACTIVATE,
            Ex::TOOLWINDOW,
            Ex::TRANSPARENT,
            Ex::DLGMODALFRAME,
        ] {
            assert!(!app_frame(
                popup,
                Ex::APPWINDOW | ex,
                "App.exe",
                "Custom",
                true,
                false
            ));
        }
        for class in [
            "#32770",
            "#32768",
            "WorkerW",
            "tooltips_class32",
            "SysShadow",
        ] {
            assert!(!app_frame(
                popup,
                Ex::APPWINDOW,
                "App.exe",
                class,
                true,
                false
            ));
        }
        assert!(!app_frame(
            popup,
            Ex::TOPMOST,
            "App.exe",
            "Overlay",
            true,
            false
        ));
        assert!(!app_frame(
            popup,
            Ex::empty(),
            "ShellExperienceHost.exe",
            "Custom",
            true,
            false
        ));
        assert!(app_frame(
            Style::OVERLAPPEDWINDOW,
            Ex::WINDOWEDGE,
            "explorer.exe",
            "CabinetWClass",
            true,
            false
        ));
    }

    #[test]
    fn steam_companions_float_but_the_library_and_notifications_stay_distinct() {
        let config: serde_json::Value = serde_json::from_str(include_str!(
            "../../../../templates/komorebi/applications.json"
        )).unwrap();
        let rules: Vec<super::MatchingRule> =
            serde_json::from_value(config["Steam"]["floating"].clone()).unwrap();
        let ignore: Vec<super::MatchingRule> =
            serde_json::from_value(config["Steam Beta"]["ignore"].clone()).unwrap();
        let matches = |title: &str, rules: &[super::MatchingRule]| {
            super::should_act(title, "steamwebhelper.exe", "SDL_app", "", rules, &Default::default())
        };
        assert!(config["Steam"].get("ignore").is_none());
        for app in config.as_object().unwrap().values() {
            if let Some(ignore) = app.get("ignore") {
                let rules: Vec<super::MatchingRule> = serde_json::from_value(ignore.clone()).unwrap();
                assert!(super::should_act("Open", "Unknown.exe", "#32770", "", &rules, &Default::default()).is_none());
            }
        }
        assert!(matches("notificationtoasts_1", &ignore).is_some());
        for (title, style, secondary) in [
            ("Steam", 0x94cf0000, false),
            ("Friends", 0x96cf0000, true),
            ("聊天窗口", 0x96cf0000, true),
        ] {
            let s = Style::from_bits_truncate(style);
            let ex = Ex::from_bits_truncate(0x40100);
            assert!(app_frame(s, ex, "steamwebhelper.exe", "SDL_app", true, false));
            let info = RuleDebug {
                window_style: Some(s),
                extended_window_style: Some(ex),
                matches_floating_applications: matches(title, &rules),
                ..Default::default()
            };
            assert_eq!(info.prefers_float(), secondary);
            assert_eq!(info.secondary(), secondary);
        }
    }

    #[test]
    fn owned_dialogs_are_not_menus_or_click_through_surfaces() {
        let s = Style::VISIBLE | Style::POPUP | Style::CAPTION;
        let accepts = |s, ex, class| super::application_popup(s, ex, "App.exe", class, "Open", true);
        assert!(accepts(s, Ex::DLGMODALFRAME, "#32770"));
        assert!(accepts(s | Style::THICKFRAME, Ex::WINDOWEDGE, "Dialog"));
        for ex in [Ex::NOACTIVATE, Ex::TOOLWINDOW, Ex::TRANSPARENT] {
            assert!(!accepts(s, ex, "#32770"));
        }
        for class in ["#32768", "tooltips_class32", "IME", "Shell_TrayWnd"] {
            assert!(!accepts(s, Ex::empty(), class));
        }
        assert!(!accepts(s | Style::CHILD, Ex::empty(), "Dialog"));
    }

    #[test]
    fn unknown_apps_get_workspace_dialogs_without_a_rule_or_an_owner() {
        let popup = Style::VISIBLE | Style::POPUP;
        let accepts = |s, ex, class, owner| {
            super::application_popup(s, ex, "Unknown.exe", class, "Document", owner)
        };
        assert!(accepts(popup, Ex::DLGMODALFRAME, "#32770", false));
        assert!(accepts(popup | Style::CAPTION, Ex::WINDOWEDGE, "Wizard", false));
        assert!(accepts(popup, Ex::empty(), "Frameless", false));
        assert!(accepts(popup | Style::THICKFRAME, Ex::empty(), "Frameless", true));
        assert!(!accepts(popup | Style::THICKFRAME, Ex::APPWINDOW, "Editor", false));
        assert!(!accepts(popup, Ex::TOPMOST, "Overlay", false));
        assert!(!accepts(popup, Ex::NOACTIVATE, "Toast", false));
        assert!(!accepts(Style::OVERLAPPEDWINDOW, Ex::WINDOWEDGE, "Editor", false));
    }

    #[test]
    fn fixed_size_apps_float_without_becoming_scratchpad_candidates() {
        let mut info = RuleDebug {
            window_style: Some(Style::VISIBLE | Style::POPUP),
            extended_window_style: Some(Ex::empty()),
            ..Default::default()
        };
        assert!(info.prefers_float());
        assert!(!info.main_window_hint());
        info.window_style = Some(Style::VISIBLE | Style::THICKFRAME);
        assert!(!info.prefers_float());
        assert!(info.main_window_hint());
    }

    #[test]
    fn hidden_custom_windows_can_leave_but_not_enter_the_workspace() {
        for ex in [Ex::empty(), Ex::LAYERED] {
            for (visible, cleanup, expected) in [
                (true, false, true),
                (false, false, false),
                (false, true, true),
            ] {
                let mut info = RuleDebug {
                    allow_cloaked: cleanup,
                    ..Default::default()
                };
                let mut style = Style::POPUP;
                style.set(Style::VISIBLE, visible);
                assert_eq!(
                    super::window_is_eligible(
                        -1,
                        &"Document".into(),
                        &"Sample.exe".into(),
                        &"Custom".into(),
                        r"C:\Sample.exe",
                        &style,
                        &ex,
                        None,
                        &mut info,
                    ),
                    expected
                );
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn window_is_eligible(
    hwnd: isize,
    title: &String,
    exe_name: &String,
    class: &String,
    path: &str,
    style: &WindowStyle,
    ex_style: &ExtendedWindowStyle,
    event: Option<WindowManagerEvent>,
    debug: &mut RuleDebug,
) -> bool {
    {
        let permaignore_classes = PERMAIGNORE_CLASSES.lock();
        if permaignore_classes.contains(class) {
            debug.matches_permaignore_class = Some(class.clone());
            return false;
        }
    }

    let regex_identifiers = REGEX_IDENTIFIERS.lock();

    let ignore_identifiers = IGNORE_IDENTIFIERS.lock();
    let should_ignore = if let Some(rule) = should_act(
        title,
        exe_name,
        class,
        path,
        &ignore_identifiers,
        &regex_identifiers,
    ) {
        debug.matches_ignore_identifier = Some(rule);
        true
    } else {
        false
    };

    let manage_identifiers = MANAGE_IDENTIFIERS.lock();
    let managed_override = if let Some(rule) = should_act(
        title,
        exe_name,
        class,
        path,
        &manage_identifiers,
        &regex_identifiers,
    ) {
        debug.matches_managed_override = Some(rule);
        true
    } else {
        false
    };

    let floating_identifiers = FLOATING_APPLICATIONS.lock();
    if let Some(rule) = should_act(
        title,
        exe_name,
        class,
        path,
        &floating_identifiers,
        &regex_identifiers,
    ) {
        debug.matches_floating_applications = Some(rule);
    }

    if should_ignore && !managed_override {
        return false;
    }

    if !managed_override
        && (style.contains(WindowStyle::VISIBLE) || debug.allow_cloaked)
        && application_popup(
            *style, *ex_style, exe_name, class, title, WindowsApi::has_owner(hwnd),
        )
    {
        debug.workspace_popup = true;
        return true;
    }

    // A wizard with a caption and WINDOWEDGE can otherwise enter the tiling
    // ring before its first foreground event. Respect explicit placement rules.
    if !managed_override
        && debug.matches_floating_applications.is_none()
        && crate::windows_api::float_layer::dialog_surface(*style, *ex_style, class)
    {
        return false;
    }

    let layered_whitelist = LAYERED_WHITELIST.lock();
    let mut allow_layered = if let Some(rule) = should_act(
        title,
        exe_name,
        class,
        path,
        &layered_whitelist,
        &regex_identifiers,
    ) {
        debug.matches_layered_whitelist = Some(rule);
        true
    } else {
        false
    };

    allow_layered = if transparency_manager::owns_layer(hwnd)
        // we always want to process hide events for windows with transparency, even on other
        // monitors, because we don't want to be left with ghost tiles
        || matches!(event, Some(WindowManagerEvent::Hide(_, _)))
    {
        debug.allow_layered_transparency = true;
        true
    } else {
        allow_layered
    };

    let allow_wsl2_gui = {
        let wsl2_ui_processes = WSL2_UI_PROCESSES.lock();
        let allow = wsl2_ui_processes.contains(exe_name);
        if allow {
            debug.matches_wsl2_gui = Some(exe_name.clone())
        }

        allow
    };

    let titlebars_removed = NO_TITLEBAR.lock();
    let allow_titlebar_removed = if let Some(rule) = should_act(
        title,
        exe_name,
        class,
        path,
        &titlebars_removed,
        &regex_identifiers,
    ) {
        debug.matches_no_titlebar = Some(rule);
        true
    } else {
        false
    };

    {
        let slow_application_identifiers = SLOW_APPLICATION_IDENTIFIERS.lock();
        let should_sleep = should_act(
            title,
            exe_name,
            class,
            path,
            &slow_application_identifiers,
            &regex_identifiers,
        )
        .is_some();

        if should_sleep {
            std::thread::sleep(Duration::from_millis(
                SLOW_APPLICATION_COMPENSATION_TIME.load(Ordering::SeqCst),
            ));
        }
    }

    if managed_override {
        return true;
    }
    if !style.contains(WindowStyle::VISIBLE) && !debug.allow_cloaked {
        return false;
    }
    // Keep the original fullscreen path for presentations. Ordinary layered
    // apps own their opacity (transparency_manager::begin leaves it intact).
    let layered_ok = allow_layered || !ex_style.contains(ExtendedWindowStyle::LAYERED);
    if layered_ok
        && !style.contains(WindowStyle::CHILD)
        && !ex_style.intersects(
            ExtendedWindowStyle::NOACTIVATE
                | ExtendedWindowStyle::TOOLWINDOW
                | ExtendedWindowStyle::DLGMODALFRAME,
        )
        && (allow_wsl2_gui
            || allow_titlebar_removed
            || ((!style.contains(WindowStyle::CAPTION)
                || !ex_style.contains(ExtendedWindowStyle::WINDOWEDGE))
                && crate::native_fullscreen::app_surface(hwnd, exe_name, class)))
    {
        return true;
    }

    // A workspace float can acquire TOPMOST from our own float layer.
    let mut ex = *ex_style;
    if ex.contains(ExtendedWindowStyle::TOPMOST) && crate::windows_api::float_layer::marked(hwnd) {
        ex.remove(ExtendedWindowStyle::TOPMOST);
    }
    app_frame(
        *style,
        ex,
        exe_name,
        class,
        !title.trim().is_empty(),
        !style.contains(WindowStyle::CAPTION) && WindowsApi::has_owner(hwnd),
    )
}

#[allow(clippy::cognitive_complexity, clippy::too_many_lines)]
pub fn should_act(
    title: &str,
    exe_name: &str,
    class: &str,
    path: &str,
    identifiers: &[MatchingRule],
    regex_identifiers: &HashMap<String, Regex>,
) -> Option<MatchingRule> {
    let mut matching_rule = None;
    for rule in identifiers {
        match rule {
            MatchingRule::Simple(identifier) => {
                if should_act_individual(
                    title,
                    exe_name,
                    class,
                    path,
                    identifier,
                    regex_identifiers,
                ) {
                    matching_rule = Some(rule.clone());
                };
            }
            MatchingRule::Composite(identifiers) => {
                let mut composite_results = vec![];
                for identifier in identifiers {
                    composite_results.push(should_act_individual(
                        title,
                        exe_name,
                        class,
                        path,
                        identifier,
                        regex_identifiers,
                    ));
                }

                if composite_results.iter().all(|&x| x) {
                    matching_rule = Some(rule.clone());
                }
            }
        }
    }

    matching_rule
}

pub fn should_act_individual(
    title: &str,
    exe_name: &str,
    class: &str,
    path: &str,
    identifier: &IdWithIdentifier,
    regex_identifiers: &HashMap<String, Regex>,
) -> bool {
    let mut should_act = false;

    match identifier.matching_strategy {
        None | Some(MatchingStrategy::Legacy) => match identifier.kind {
            ApplicationIdentifier::Title => {
                if title.starts_with(&identifier.id) || title.ends_with(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Class => {
                if class.starts_with(&identifier.id) || class.ends_with(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Exe => {
                if exe_name.eq(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Path => {
                if path.eq(&identifier.id) {
                    should_act = true;
                }
            }
        },
        Some(MatchingStrategy::Equals) => match identifier.kind {
            ApplicationIdentifier::Title => {
                if title.eq(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Class => {
                if class.eq(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Exe => {
                if exe_name.eq(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Path => {
                if path.eq(&identifier.id) {
                    should_act = true;
                }
            }
        },
        Some(MatchingStrategy::DoesNotEqual) => match identifier.kind {
            ApplicationIdentifier::Title => {
                if !title.eq(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Class => {
                if !class.eq(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Exe => {
                if !exe_name.eq(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Path => {
                if !path.eq(&identifier.id) {
                    should_act = true;
                }
            }
        },
        Some(MatchingStrategy::StartsWith) => match identifier.kind {
            ApplicationIdentifier::Title => {
                if title.starts_with(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Class => {
                if class.starts_with(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Exe => {
                if exe_name.starts_with(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Path => {
                if path.starts_with(&identifier.id) {
                    should_act = true;
                }
            }
        },
        Some(MatchingStrategy::DoesNotStartWith) => match identifier.kind {
            ApplicationIdentifier::Title => {
                if !title.starts_with(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Class => {
                if !class.starts_with(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Exe => {
                if !exe_name.starts_with(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Path => {
                if !path.starts_with(&identifier.id) {
                    should_act = true;
                }
            }
        },
        Some(MatchingStrategy::EndsWith) => match identifier.kind {
            ApplicationIdentifier::Title => {
                if title.ends_with(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Class => {
                if class.ends_with(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Exe => {
                if exe_name.ends_with(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Path => {
                if path.ends_with(&identifier.id) {
                    should_act = true;
                }
            }
        },
        Some(MatchingStrategy::DoesNotEndWith) => match identifier.kind {
            ApplicationIdentifier::Title => {
                if !title.ends_with(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Class => {
                if !class.ends_with(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Exe => {
                if !exe_name.ends_with(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Path => {
                if !path.ends_with(&identifier.id) {
                    should_act = true;
                }
            }
        },
        Some(MatchingStrategy::Contains) => match identifier.kind {
            ApplicationIdentifier::Title => {
                if title.contains(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Class => {
                if class.contains(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Exe => {
                if exe_name.contains(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Path => {
                if path.contains(&identifier.id) {
                    should_act = true;
                }
            }
        },
        Some(MatchingStrategy::DoesNotContain) => match identifier.kind {
            ApplicationIdentifier::Title => {
                if !title.contains(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Class => {
                if !class.contains(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Exe => {
                if !exe_name.contains(&identifier.id) {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Path => {
                if !path.contains(&identifier.id) {
                    should_act = true;
                }
            }
        },
        Some(MatchingStrategy::Regex) => match identifier.kind {
            ApplicationIdentifier::Title => {
                if let Some(re) = regex_identifiers.get(&identifier.id)
                    && re.is_match(title)
                {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Class => {
                if let Some(re) = regex_identifiers.get(&identifier.id)
                    && re.is_match(class)
                {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Exe => {
                if let Some(re) = regex_identifiers.get(&identifier.id)
                    && re.is_match(exe_name)
                {
                    should_act = true;
                }
            }
            ApplicationIdentifier::Path => {
                if let Some(re) = regex_identifiers.get(&identifier.id)
                    && re.is_match(path)
                {
                    should_act = true;
                }
            }
        },
    }

    should_act
}

// Repeated focus/retile notifications do not require rewriting an identical file.
fn update_hidden(hidden: &mut Vec<isize>, hwnd: isize, hide: bool) -> bool {
    match (hidden.iter().position(|&h| h == hwnd), hide) {
        (None, true) => hidden.push(hwnd),
        (Some(i), false) => {
            hidden.swap_remove(i);
        }
        _ => return false,
    }
    true
}

#[test]
fn hidden_registry_is_idempotent() {
    let mut ids = vec![10];
    assert!(!update_hidden(&mut ids, 10, true));
    assert!(!update_hidden(&mut ids, 20, false));
    assert!(update_hidden(&mut ids, 20, true));
    assert!(update_hidden(&mut ids, 10, false));
    assert_eq!(ids, [20]);
}
