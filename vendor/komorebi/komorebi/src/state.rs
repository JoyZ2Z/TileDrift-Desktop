use crate::BorderColours;
use crate::BorderStyle;
use crate::CURRENT_VIRTUAL_DESKTOP;
use crate::CUSTOM_FFM;
use crate::DATA_DIR;
use crate::DISPLAY_INDEX_PREFERENCES;
use crate::DUPLICATE_MONITOR_SERIAL_IDS;
use crate::FocusFollowsMouseImplementation;
use crate::HIDING_BEHAVIOUR;
use crate::HOME_DIR;
use crate::HidingBehaviour;
use crate::IGNORE_IDENTIFIERS;
use crate::LAYERED_WHITELIST;
use crate::MANAGE_IDENTIFIERS;
use crate::MONITOR_INDEX_PREFERENCES;
use crate::MonocleFocusBehaviour;
use crate::MoveBehaviour;
use crate::OBJECT_NAME_CHANGE_ON_LAUNCH;
use crate::OperationBehaviour;
use crate::REMOVE_TITLEBARS;
use crate::Rect;
use crate::StackbarLabel;
use crate::StackbarMode;
use crate::TRANSPARENCY_BLACKLIST;
use crate::TRAY_AND_MULTI_WINDOW_IDENTIFIERS;
use crate::WORKSPACE_MATCHING_RULES;
use crate::WindowContainerBehaviour;
use crate::WindowManager;
use crate::border_manager;
use crate::border_manager::STYLE;
use crate::config_generation::MatchingRule;
use crate::config_generation::WorkspaceMatchingRule;
use crate::monitor::Monitor;
use crate::ring::Ring;
use crate::stackbar_manager::STACKBAR_FOCUSED_TEXT_COLOUR;
use crate::stackbar_manager::STACKBAR_LABEL;
use crate::stackbar_manager::STACKBAR_MODE;
use crate::stackbar_manager::STACKBAR_TAB_BACKGROUND_COLOUR;
use crate::stackbar_manager::STACKBAR_TAB_HEIGHT;
use crate::stackbar_manager::STACKBAR_TAB_WIDTH;
use crate::stackbar_manager::STACKBAR_UNFOCUSED_TEXT_COLOUR;
use crate::transparency_manager::TRANSPARENCY_ALPHA;
use crate::transparency_manager::TRANSPARENCY_ENABLED;
use crate::workspace::MinimizedOrigin;
use crate::workspace::Workspace;
use komorebi_themes::colour::Colour;
use komorebi_themes::colour::Rgb;
use serde::Deserialize;
use serde::Serialize;
use std::collections::HashMap;
use std::collections::VecDeque;
use std::path::PathBuf;
use std::sync::atomic::Ordering;

#[allow(clippy::struct_excessive_bools)]
#[derive(Clone, Debug, Serialize, Deserialize)]
#[cfg_attr(feature = "schemars", derive(schemars::JsonSchema))]
pub struct State {
    pub monitors: Ring<Monitor>,
    pub monitor_usr_idx_map: HashMap<usize, usize>,
    #[serde(default)]
    pub pan_active: bool,
    #[serde(default)]
    pub scratchpad: Vec<isize>,
    // Only written on a clean daemon exit, never in IPC notifications.
    #[serde(default, skip_serializing_if = "HashMap::is_empty")]
    pub(crate) restart_owners: HashMap<isize, u32>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    restart_minimized: Vec<(usize, usize, isize, u32, MinimizedOrigin)>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub(crate) restart_pad: Vec<crate::scratchpad::RestartMember>,
    // Decode each optional strip separately so a bad one cannot invalidate the session.
    #[cfg_attr(feature = "schemars", schemars(skip))]
    #[serde(default, skip_serializing_if = "serde_json::Value::is_null")]
    pub(crate) restart_scrolling: serde_json::Value,
    pub is_paused: bool,
    pub resize_delta: i32,
    pub new_window_behaviour: WindowContainerBehaviour,
    pub float_override: bool,
    pub cross_monitor_move_behaviour: MoveBehaviour,
    pub monocle_focus_behaviour: MonocleFocusBehaviour,
    pub unmanaged_window_operation_behaviour: OperationBehaviour,
    pub work_area_offset: Option<Rect>,
    pub focus_follows_mouse: Option<FocusFollowsMouseImplementation>,
    pub mouse_follows_focus: bool,
    pub has_pending_raise_op: bool,
    pub virtual_desktop_id: Option<Vec<u8>>,
}

/// Readers (including the hotkey process) must only see complete snapshots.
/// Create in the target directory so replacement does not cross volumes.
pub(crate) fn save_json(path: &std::path::Path, data: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    let staging = path.with_file_name(format!(".komorebi-{}.tmp", nanoid::nanoid!()));
    let mut file = std::fs::File::create_new(&staging)?;
    let saved = file.write_all(data);
    drop(file);
    if let Err(error) = saved.and_then(|_| std::fs::rename(&staging, path)) {
        let _ = std::fs::remove_file(&staging);
        return Err(error);
    }
    Ok(())
}

#[test]
fn staging_failure_cleans_up_its_own_file() {
    let root = std::env::temp_dir().join(format!("state-{}", uuid::Uuid::new_v4()));
    let destination = root.join("reserved");
    std::fs::create_dir_all(&destination).unwrap();
    assert!(save_json(&destination, b"[]").is_err());
    assert_eq!(std::fs::read_dir(&root).unwrap().count(), 1);
    std::fs::remove_dir(destination).unwrap();
    std::fs::remove_dir(root).unwrap();
}

// Work on the deserialized value only. The live removal paths would focus,
// unmaximize or hide real windows during startup.
pub(crate) fn restart_windows(ws: &Workspace) -> impl Iterator<Item = &crate::Window> {
    ws.containers()
        .iter()
        .chain(&ws.monocle_container)
        .flat_map(|c| c.windows())
        .chain(ws.floating_windows())
        .chain(&ws.maximized_window)
}

fn keep_restart_members(ws: &mut Workspace, keep: impl Fn(isize) -> bool) {
    let prune_stack = |c: &mut crate::container::Container| {
        let focused = c.focused_window().copied();
        let index = c.focused_window_idx();
        c.windows_mut().retain(|win| keep(win.hwnd));
        c.focus_window(
            focused
                .and_then(|win| c.idx_for_window(win.hwnd))
                .unwrap_or_else(|| index.min(c.windows().len().saturating_sub(1))),
        );
    };
    let selected = ws.focused_container().map(|c| c.id.clone());
    let index = ws.focused_container_idx();
    for i in (0..ws.containers().len()).rev() {
        let c = &mut ws.containers_mut()[i];
        prune_stack(c);
        if !c.windows().is_empty() || c.is_preselect() {
            continue;
        }
        ws.containers_mut().remove(i);
        if i < ws.resize_dimensions.len() {
            ws.resize_dimensions.remove(i);
        }
        if i < ws.latest_layout.len() {
            ws.latest_layout.remove(i);
        }
        for saved in [
            &mut ws.monocle_container_restore_idx,
            &mut ws.maximized_window_restore_idx,
        ]
        .into_iter()
        .flatten()
        {
            if *saved > i {
                *saved -= 1;
            }
        }
    }
    ws.focus_container(
        selected
            .and_then(|id| ws.containers().iter().position(|c| c.id == id))
            .unwrap_or_else(|| index.min(ws.containers().len().saturating_sub(1))),
    );
    if let Some(c) = ws.monocle_container.as_mut() {
        prune_stack(c);
        if c.windows().is_empty() {
            ws.monocle_container = None;
            ws.monocle_container_restore_idx = None;
        }
    }
    if ws.maximized_window.is_some_and(|win| !keep(win.hwnd)) {
        ws.maximized_window = None;
        ws.maximized_window_restore_idx = None;
    }
    let focused = ws.focused_floating_window().copied();
    ws.floating_windows_mut().retain(|win| keep(win.hwnd));
    let index = ws
        .floating_windows()
        .iter()
        .position(|w| Some(*w) == focused)
        .unwrap_or(0);
    ws.floating_windows.focus(index);
    if ws.floating_windows().is_empty() {
        ws.layer = crate::workspace::WorkspaceLayer::Tiling;
    }
}

#[test]
fn restart_prunes_only_missing_members_and_keeps_indices_aligned() {
    use crate::{Window, container::Container, workspace::WorkspaceLayer};
    let mut ws = Workspace::default();
    for id in 1..=3 {
        let mut c = Container::default();
        c.windows_mut().push_back(Window::from(-id));
        ws.containers_mut().push_back(c);
        let rect = Rect {
            left: id as i32 * 100,
            ..Default::default()
        };
        ws.latest_layout.push(rect);
        ws.resize_dimensions.push(Some(rect));
    }
    ws.focus_container(2);
    let c = ws.focused_container_mut().unwrap();
    c.windows_mut().push_back(Window::from(-4));
    c.focus_window(1);
    ws.floating_windows_mut()
        .extend([Window::from(-5), Window::from(-6)]);
    ws.floating_windows.focus(1);
    ws.layer = WorkspaceLayer::Floating;
    keep_restart_members(&mut ws, |h| ![-2, -3, -5].contains(&h));
    assert_eq!(
        restart_windows(&ws).map(|w| w.hwnd).collect::<Vec<_>>(),
        [-1, -4, -6]
    );
    assert_eq!(ws.focused_container_idx(), 1);
    assert_eq!(
        ws.focused_container()
            .unwrap()
            .focused_window()
            .unwrap()
            .hwnd,
        -4
    );
    assert_eq!(ws.latest_layout[1].left, 300);
    assert_eq!(ws.resize_dimensions[1], Some(ws.latest_layout[1]));
    assert_eq!(ws.focused_floating_window().unwrap().hwnd, -6);
    assert_eq!(ws.layer, WorkspaceLayer::Floating);
    keep_restart_members(&mut ws, |h| h != -6);
    assert_eq!(ws.layer, WorkspaceLayer::Tiling);
    assert_eq!(ws.focused_container_idx(), 1);
}

impl State {
    pub fn for_restart(wm: &WindowManager) -> Self {
        let mut state = Self::from(wm);
        state.restart_pad = wm.scratchpad.for_restart();
        for &hwnd in &state.scratchpad {
            state
                .restart_owners
                .insert(hwnd, crate::Window::from(hwnd).process_id());
        }
        for (m, monitor) in wm.monitors().iter().enumerate() {
            for (w, ws) in monitor.workspaces().iter().enumerate() {
                state
                    .restart_owners
                    .extend(restart_windows(ws).map(|win| (win.hwnd, win.process_id())));
                if let Some(strip) = ws.scrolling_for_restart() {
                    state.restart_scrolling[format!("{m}:{w}")] = strip;
                }
                for (&hwnd, &origin) in &ws.minimized_origins {
                    let window = crate::Window::from(hwnd);
                    let pid = window.process_id();
                    if pid != 0 && window.is_miminized() && !wm.scratchpad.contains(hwnd) {
                        state.restart_minimized.push((m, w, hwnd, pid, origin));
                    }
                }
            }
        }
        state
    }

    // Only trust survivors from the same process. Older snapshots without
    // ownership metadata still use the previous strict validation.
    pub(crate) fn prune_restart(&mut self) -> bool {
        let mut any_live = false;
        for (m, monitor) in self.monitors.elements_mut().iter_mut().enumerate() {
            for (w, ws) in monitor.workspaces_mut().iter_mut().enumerate() {
                let mut missing = std::collections::HashSet::new();
                for win in restart_windows(ws) {
                    let pid = win.process_id();
                    if pid != 0 && self.restart_owners.get(&win.hwnd) == Some(&pid) {
                        any_live = true;
                    } else {
                        missing.insert(win.hwnd);
                    }
                }
                if !missing.is_empty() {
                    tracing::info!(
                        monitor = m,
                        workspace = w,
                        removed = missing.len(),
                        "discarding stale restart windows"
                    );
                    keep_restart_members(ws, |h| !missing.contains(&h));
                    if let Some(strip) = self.restart_scrolling.get_mut(format!("{m}:{w}")) {
                        ws.prune_restart_strip(strip, &missing);
                    }
                }
            }
        }
        // Do not import a stale desktop on a later login. A live parked
        // member or minimized window is also a valid sign of continuity.
        any_live
            || self.scratchpad.iter().any(|&h| {
                self.restart_owners
                    .get(&h)
                    .is_some_and(|&pid| pid != 0 && crate::Window::from(h).process_id() == pid)
            })
            || self
                .restart_minimized
                .iter()
                .any(|&(_, _, h, pid, _)| pid != 0 && crate::Window::from(h).process_id() == pid)
    }

    pub(crate) fn recover_minimized(&mut self) {
        for (m, w, hwnd, pid, origin) in self.restart_minimized.drain(..) {
            let window = crate::Window::from(hwnd);
            if pid == 0
                || window.process_id() != pid
                || !window.is_miminized()
                || self.scratchpad.contains(&hwnd)
                || self
                    .monitors
                    .elements()
                    .iter()
                    .flat_map(|mon| mon.workspaces())
                    .any(|desk| {
                        desk.contains_window(hwnd) || desk.minimized_origins.contains_key(&hwnd)
                    })
            {
                continue;
            }
            if let Some(ws) = self
                .monitors
                .elements_mut()
                .get_mut(m)
                .and_then(|mon| mon.workspaces_mut().get_mut(w))
            {
                ws.minimized_origins.insert(hwnd, origin);
            }
        }
        for monitor in self.monitors.elements_mut() {
            for ws in monitor.workspaces_mut() {
                ws.rebuild_minimized_slots();
            }
        }
    }

    pub fn has_been_modified(&self, wm: &WindowManager) -> bool {
        let new = Self::from(wm);

        if self.monitors != new.monitors || self.scratchpad != new.scratchpad {
            return true;
        }

        if self.is_paused != new.is_paused {
            return true;
        }

        if self.new_window_behaviour != new.new_window_behaviour {
            return true;
        }

        if self.float_override != new.float_override {
            return true;
        }

        if self.cross_monitor_move_behaviour != new.cross_monitor_move_behaviour {
            return true;
        }

        if self.monocle_focus_behaviour != new.monocle_focus_behaviour {
            return true;
        }

        if self.unmanaged_window_operation_behaviour != new.unmanaged_window_operation_behaviour {
            return true;
        }

        if self.work_area_offset != new.work_area_offset {
            return true;
        }

        if self.focus_follows_mouse != new.focus_follows_mouse {
            return true;
        }

        if self.mouse_follows_focus != new.mouse_follows_focus {
            return true;
        }

        if self.has_pending_raise_op != new.has_pending_raise_op {
            return true;
        }

        false
    }
}

#[allow(clippy::struct_excessive_bools)]
#[derive(Debug, Serialize, Deserialize)]
#[cfg_attr(feature = "schemars", derive(schemars::JsonSchema))]
pub struct GlobalState {
    pub border_enabled: bool,
    pub border_colours: BorderColours,
    pub border_style: BorderStyle,
    pub border_offset: i32,
    pub border_width: i32,
    pub stackbar_mode: StackbarMode,
    pub stackbar_label: StackbarLabel,
    pub stackbar_focused_text_colour: Colour,
    pub stackbar_unfocused_text_colour: Colour,
    pub stackbar_tab_background_colour: Colour,
    pub stackbar_tab_width: i32,
    pub stackbar_height: i32,
    pub transparency_enabled: bool,
    pub transparency_alpha: u8,
    pub transparency_blacklist: Vec<MatchingRule>,
    pub remove_titlebars: bool,
    #[serde(alias = "float_identifiers")]
    pub ignore_identifiers: Vec<MatchingRule>,
    pub manage_identifiers: Vec<MatchingRule>,
    pub layered_whitelist: Vec<MatchingRule>,
    pub tray_and_multi_window_identifiers: Vec<MatchingRule>,
    pub name_change_on_launch_identifiers: Vec<MatchingRule>,
    pub monitor_index_preferences: HashMap<usize, Rect>,
    pub display_index_preferences: HashMap<usize, String>,
    pub ignored_duplicate_monitor_serial_ids: Vec<String>,
    pub workspace_rules: Vec<WorkspaceMatchingRule>,
    pub window_hiding_behaviour: HidingBehaviour,
    pub configuration_dir: PathBuf,
    pub data_dir: PathBuf,
    pub custom_ffm: bool,
    pub current_virtual_desktop_id: Option<Vec<u8>>,
}

impl Default for GlobalState {
    fn default() -> Self {
        Self {
            border_enabled: border_manager::BORDER_ENABLED.load(Ordering::SeqCst),
            border_colours: BorderColours {
                single: Option::from(Colour::Rgb(Rgb::from(
                    border_manager::FOCUSED.load(Ordering::SeqCst),
                ))),
                stack: Option::from(Colour::Rgb(Rgb::from(
                    border_manager::STACK.load(Ordering::SeqCst),
                ))),
                monocle: Option::from(Colour::Rgb(Rgb::from(
                    border_manager::MONOCLE.load(Ordering::SeqCst),
                ))),
                floating: Option::from(Colour::Rgb(Rgb::from(
                    border_manager::FLOATING.load(Ordering::SeqCst),
                ))),
                unfocused: Option::from(Colour::Rgb(Rgb::from(
                    border_manager::UNFOCUSED.load(Ordering::SeqCst),
                ))),
                unfocused_locked: Option::from(Colour::Rgb(Rgb::from(
                    border_manager::UNFOCUSED_LOCKED.load(Ordering::SeqCst),
                ))),
            },
            border_style: STYLE.load(),
            border_offset: border_manager::BORDER_OFFSET.load(Ordering::SeqCst),
            border_width: border_manager::BORDER_WIDTH.load(Ordering::SeqCst),
            stackbar_mode: STACKBAR_MODE.load(),
            stackbar_label: STACKBAR_LABEL.load(),
            stackbar_focused_text_colour: Colour::Rgb(Rgb::from(
                STACKBAR_FOCUSED_TEXT_COLOUR.load(Ordering::SeqCst),
            )),
            stackbar_unfocused_text_colour: Colour::Rgb(Rgb::from(
                STACKBAR_UNFOCUSED_TEXT_COLOUR.load(Ordering::SeqCst),
            )),
            stackbar_tab_background_colour: Colour::Rgb(Rgb::from(
                STACKBAR_TAB_BACKGROUND_COLOUR.load(Ordering::SeqCst),
            )),
            stackbar_tab_width: STACKBAR_TAB_WIDTH.load(Ordering::SeqCst),
            stackbar_height: STACKBAR_TAB_HEIGHT.load(Ordering::SeqCst),
            transparency_enabled: TRANSPARENCY_ENABLED.load(Ordering::SeqCst),
            transparency_alpha: TRANSPARENCY_ALPHA.load(Ordering::SeqCst),
            transparency_blacklist: TRANSPARENCY_BLACKLIST.lock().clone(),
            remove_titlebars: REMOVE_TITLEBARS.load(Ordering::SeqCst),
            ignore_identifiers: IGNORE_IDENTIFIERS.lock().clone(),
            manage_identifiers: MANAGE_IDENTIFIERS.lock().clone(),
            layered_whitelist: LAYERED_WHITELIST.lock().clone(),
            tray_and_multi_window_identifiers: TRAY_AND_MULTI_WINDOW_IDENTIFIERS.lock().clone(),
            name_change_on_launch_identifiers: OBJECT_NAME_CHANGE_ON_LAUNCH.lock().clone(),
            monitor_index_preferences: MONITOR_INDEX_PREFERENCES.lock().clone(),
            display_index_preferences: DISPLAY_INDEX_PREFERENCES.read().clone(),
            ignored_duplicate_monitor_serial_ids: DUPLICATE_MONITOR_SERIAL_IDS.read().clone(),
            workspace_rules: WORKSPACE_MATCHING_RULES.lock().clone(),
            window_hiding_behaviour: *HIDING_BEHAVIOUR.lock(),
            configuration_dir: HOME_DIR.clone(),
            data_dir: DATA_DIR.clone(),
            custom_ffm: CUSTOM_FFM.load(Ordering::SeqCst),
            current_virtual_desktop_id: CURRENT_VIRTUAL_DESKTOP.lock().clone(),
        }
    }
}

impl From<&WindowManager> for State {
    fn from(wm: &WindowManager) -> Self {
        // This is used to remove any information that doesn't need to be passed on to subscribers
        // or to be shown with the `komorebic state` command. Currently it is only removing the
        // `workspace_config` field from every workspace, but more stripping can be added later if
        // needed.
        let mut stripped_monitors = Ring::default();
        *stripped_monitors.elements_mut() = wm
            .monitors()
            .iter()
            .map(|monitor| Monitor {
                id: monitor.id,
                name: monitor.name.clone(),
                device: monitor.device.clone(),
                device_id: monitor.device_id.clone(),
                serial_number_id: monitor.serial_number_id.clone(),
                size: monitor.size,
                work_area_size: monitor.work_area_size,
                work_area_offset: monitor.work_area_offset,
                window_based_work_area_offset: monitor.window_based_work_area_offset,
                window_based_work_area_offset_limit: monitor.window_based_work_area_offset_limit,
                workspaces: {
                    let mut ws = Ring::default();
                    *ws.elements_mut() = monitor
                        .workspaces()
                        .iter()
                        .map(|workspace| Workspace {
                            name: workspace.name.clone(),
                            containers: workspace.containers.clone(),
                            monocle_container: workspace.monocle_container.clone(),
                            monocle_container_restore_idx: workspace.monocle_container_restore_idx,
                            maximized_window: workspace.maximized_window,
                            maximized_window_restore_idx: workspace.maximized_window_restore_idx,
                            floating_windows: workspace.floating_windows.clone(),
                            layout: workspace.layout.clone(),
                            layout_options: workspace.layout_options,
                            layout_rules: workspace.layout_rules.clone(),
                            layout_options_rules: workspace.layout_options_rules.clone(),
                            layout_defaults_cache: workspace.layout_defaults_cache.clone(),
                            work_area_offset_rules: workspace.work_area_offset_rules.clone(),
                            layout_flip: workspace.layout_flip,
                            workspace_padding: workspace.workspace_padding,
                            container_padding: workspace.container_padding,
                            latest_layout: workspace.latest_layout.clone(),
                            resize_dimensions: workspace.resize_dimensions.clone(),
                            tile: workspace.tile,
                            work_area_offset: workspace.work_area_offset,
                            apply_window_based_work_area_offset: workspace
                                .apply_window_based_work_area_offset,
                            window_container_behaviour: workspace.window_container_behaviour,
                            window_container_behaviour_rules: workspace
                                .window_container_behaviour_rules
                                .clone(),
                            float_override: workspace.float_override,
                            layer: workspace.layer,
                            floating_layer_behaviour: workspace.floating_layer_behaviour,
                            globals: workspace.globals,
                            wallpaper: workspace.wallpaper.clone(),
                            workspace_config: None,
                            preselected_container_idx: None,
                            promotion_swap_container_idx: None,
                            initial_window_placement_rules: workspace
                                .initial_window_placement_rules
                                .clone(),
                            scrolling: None,
                            scrolling_width_targets: Vec::new(),
                            scrolling_min_widths: HashMap::new(),
                            minimized_tiles: Default::default(),
                            minimized_origins: workspace.minimized_origins.clone(),
                        })
                        .collect::<VecDeque<_>>();
                    ws.focus(monitor.workspaces.focused_idx());
                    ws
                },
                last_focused_workspace: monitor.last_focused_workspace,
                workspace_names: monitor.workspace_names.clone(),
                container_padding: monitor.container_padding,
                workspace_padding: monitor.workspace_padding,
                wallpaper: monitor.wallpaper.clone(),
                floating_layer_behaviour: monitor.floating_layer_behaviour,
            })
            .collect::<VecDeque<_>>();
        stripped_monitors.focus(wm.monitors.focused_idx());

        Self {
            monitors: stripped_monitors,
            monitor_usr_idx_map: wm.monitor_usr_idx_map.clone(),
            pan_active: wm.pan_active,
            scratchpad: wm.scratchpad.handles(),
            restart_owners: HashMap::new(),
            restart_minimized: Vec::new(),
            restart_pad: Vec::new(),
            restart_scrolling: serde_json::Value::Null,
            is_paused: wm.is_paused,
            work_area_offset: wm.work_area_offset,
            resize_delta: wm.resize_delta,
            new_window_behaviour: wm.window_management_behaviour.current_behaviour,
            float_override: wm.window_management_behaviour.float_override,
            cross_monitor_move_behaviour: wm.cross_monitor_move_behaviour,
            monocle_focus_behaviour: wm.monocle_focus_behaviour,
            focus_follows_mouse: wm.focus_follows_mouse,
            mouse_follows_focus: wm.mouse_follows_focus,
            has_pending_raise_op: wm.has_pending_raise_op,
            unmanaged_window_operation_behaviour: wm.unmanaged_window_operation_behaviour,
            virtual_desktop_id: wm.virtual_desktop_id.clone(),
        }
    }
}
