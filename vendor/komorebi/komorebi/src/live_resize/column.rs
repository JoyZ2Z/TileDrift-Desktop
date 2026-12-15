//! Scrolling Alt-resizes have one writer for their whole lifetime. The hotkey
//! supplies desktop coordinates. No SC_SIZE, raw input or cursor clipping.
use super::edge::{Bounds, Side};
use super::*;
use crate::core::SocketMessage;
use crate::workspace::Workspace;
use komorebi_layouts::scrolling::MINIMUM_COLUMN_WIDTH;
use komorebi_scrolling::ColumnWidth;
use std::io::{BufRead, Read, Write};
use uds_windows::UnixStream;

/// The input coordinate is always in desktop pixels. A small, continuous
/// attraction zone joins the flat part of a preset to normal 1:1 travel.
/// Reversals on either side of a preset retrace the same coordinates.
struct Width {
    raw: i32,
    origin: i32,
    unarmed: Option<i32>,
    px: i32,
    min: i32,
    max: i32,
    stops: Vec<(ColumnWidth, i32)>,
    radius: i32,
    held: Option<ColumnWidth>,
}

impl Width {
    // The plateau spans two radii. The distance at which attraction starts
    // stays the same as before, so the free part of the drag is unchanged.
    const REACH: i32 = 3;

    fn new(space: &ScrollingSpace<String>, id: &String) -> Option<Self> {
        let px = space.column_width(id)?.round() as i32;
        let (lower, upper) = space.width_limits(id)?;
        let min = lower.unwrap_or_default().max(MINIMUM_COLUMN_WIDTH);
        let max = (space.viewport().width - 2 * space.options().gaps)
            .min(upper.unwrap_or(i32::MAX))
            .max(min);
        let radius = 2 * (space.viewport().width / 150).clamp(8, 24);
        let stops: Vec<_> = space
            .resize_stops(id, MINIMUM_COLUMN_WIDTH)
            .into_iter()
            .map(|(preset, delta)| (preset, px + delta))
            .collect();
        let unarmed = stops
            .iter()
            .map(|&(_, w)| w)
            .find(|&w| (w - px).abs() < radius * Self::REACH);
        Some(Self {
            raw: px,
            origin: px,
            unarmed,
            px,
            min,
            max,
            stops,
            radius,
            held: None,
        })
    }

    // Native constraints belong to the current HWNDs, DPI and drag only.
    // Never turn a transient measurement into a permanent column minimum.
    fn limit_minimum(&mut self, min: i32) {
        if min <= self.min || min > self.max {
            return;
        }
        self.min = min;
        self.stops.retain(|&(_, width)| width >= min);
        self.unarmed = self.unarmed.filter(|&width| width >= min);
    }

    fn advance(&mut self, delta: i32) {
        if delta == 0 {
            return;
        }
        self.raw = (self.raw + delta).clamp(self.min, self.max);
        self.px = self.raw;
        self.held = None;
        let reach = Self::REACH * self.radius;
        let Some(&(preset, stop)) = self
            .stops
            .iter()
            .min_by_key(|(_, px)| px.abs_diff(self.raw))
        else {
            return;
        };
        // Starting on a preset allows immediate fine tuning. A press just
        // outside it gets a shorter ramp, so the first pixel never jumps
        // and the user can still approach the line without backing up.
        if self.unarmed.is_some_and(|w| (self.raw - w).abs() >= reach) {
            self.unarmed = None;
        }
        let radius = if self.unarmed == Some(stop) {
            let initial = (stop - self.origin).abs();
            if initial <= self.radius / 2 {
                return;
            }
            initial / Self::REACH
        } else {
            self.radius
        };
        // End the ramp at the real limit. Otherwise a nearby stop can pull
        // the window away from its minimum even with input clamped there.
        let room = if self.raw < stop {
            stop - self.min
        } else {
            self.max - stop
        };
        let radius = radius.min(room / Self::REACH);
        let reach = radius * Self::REACH;
        let distance = (self.raw - stop).abs();
        if distance <= radius {
            self.px = stop;
            self.held = Some(preset);
        } else if distance < reach {
            let t = f64::from(distance - radius) / f64::from(reach - radius);
            let fade = (1.0 - t) * (1.0 - t) * (1.0 + 2.0 * t);
            let pull = (f64::from(radius) * fade).round() as i32;
            self.px += (stop - self.raw).signum() * pull;
        }
    }
}

struct ColumnDrag {
    origin: ScrollingSpace<String>,
    ids: Vec<String>,
    index: usize,
    side: Side,
    inner: bool,
    width: Width,
    pointer: i32,
    height_sign: i32,
    height: i32,
}

// A client can ignore WM_GETMINMAXINFO or enforce a larger width later.
// Require the same refusal at the requested origin twice, separated by an
// explicit retry. Reflow just this layout; do not teach a persistent minimum.
pub(super) struct Landing {
    hwnd: isize,
    id: String,
    target: Rect,
    side: Side,
    inner: bool,
    observed: Option<i32>,
}

impl Landing {
    fn new(drag: &ColumnDrag, hwnd: isize, ws: &Workspace) -> Option<Self> {
        if drag.width.px >= drag.width.origin {
            return None;
        }
        Some(Self {
            hwnd,
            id: drag.ids[drag.index].clone(),
            target: *ws.latest_layout.get(drag.index)?,
            side: drag.side,
            inner: drag.inner,
            observed: None,
        })
    }

    pub(super) fn refused(&mut self, hwnd: isize, target: &Rect, actual: &Rect) -> bool {
        if hwnd != self.hwnd
            || *target != self.target
            || actual.left.abs_diff(target.left) > SETTLE_TOLERANCE as u32
            || actual.top.abs_diff(target.top) > SETTLE_TOLERANCE as u32
            || actual.bottom.abs_diff(target.bottom) > SETTLE_TOLERANCE as u32
            || actual.right <= target.right + SETTLE_TOLERANCE
        {
            return false;
        }
        self.observed.replace(actual.right) == Some(actual.right)
    }

    pub(super) fn reflow(&self, ws: &mut Workspace, actual: i32) -> bool {
        if !eligible(ws)
            || ws.focused_container().is_none_or(|c| {
                c.id != self.id || c.focused_window().is_none_or(|w| w.hwnd != self.hwnd)
            })
        {
            return false;
        }
        let Some(room) = resize_room(ws) else {
            return false;
        };
        let Some(space) = ws.scrolling.as_mut() else {
            return false;
        };
        let padding = space.viewport().width - room;
        let px = actual + padding;
        if actual > room
            || space
                .column_width(&self.id)
                .is_none_or(|w| w.round() as i32 != self.target.right + padding)
        {
            return false;
        }
        place_width(
            space,
            &self.id,
            self.side,
            self.inner,
            ColumnWidth::Fixed(px),
            px,
            actual - self.target.right,
        );
        true
    }
}

fn place_width(
    space: &mut ScrollingSpace<String>,
    id: &String,
    side: Side,
    inner: bool,
    width: ColumnWidth,
    px: i32,
    change: i32,
) {
    let gap = f64::from(space.options().gaps);
    let start = space.active_x().unwrap();
    let target = start
        - if side.moves_left_edge(inner) {
            f64::from(change)
        } else {
            0.0
        };
    let end = f64::from(space.viewport().width - px) - gap;
    space.set_width(id, width);
    space.pan_by(target.clamp(gap, end.max(gap)) - space.active_x().unwrap());
    space.constrain_resize(side == Side::Right);
}

fn eligible(ws: &Workspace) -> bool {
    ws.tile
        && ws.layer == WorkspaceLayer::Tiling
        && ws.is_scrolling()
        && ws.maximized_window.is_none()
        && ws.monocle_container.is_none()
}

impl ColumnDrag {
    fn column_windows(&self, ws: &Workspace) -> Option<Vec<isize>> {
        let members = self.origin.column_of(&self.ids[self.index])?;
        Some(
            ws.containers()
                .iter()
                .filter(|c| members.contains(&c.id))
                .filter_map(|c| c.focused_window().map(|w| w.hwnd))
                .collect(),
        )
    }

    fn query_limits(&mut self, windows: &[isize], padding: i32) {
        // One budget for the whole vertical split. No messages during motion.
        let deadline = Instant::now() + Duration::from_millis(24);
        for &hwnd in windows {
            let budget = deadline
                .saturating_duration_since(Instant::now())
                .as_millis() as u32;
            if budget == 0 {
                break;
            }
            if let Some(visible) = WindowsApi::minimum_visible_width(hwnd, budget) {
                self.width.limit_minimum(visible.saturating_add(padding));
            }
        }
    }

    fn new(ws: &Workspace, index: usize, grip: u8) -> Option<Self> {
        if !eligible(ws) || !matches!(grip, 1 | 2 | 4 | 5 | 7 | 8) {
            return None;
        }
        let id = &ws.containers().get(index)?.id;
        let mut origin = ws.scrolling.clone()?;
        let ids = origin.ids();
        if ids.get(index) != Some(id) || !origin.focus(id) {
            return None;
        }
        let side = if grip % 3 == 1 {
            Side::Left
        } else {
            Side::Right
        };
        let inner = !Bounds::new(&origin, index, resize_room(ws)?)?.flush(side);
        let height_sign = if origin.column_of(id)?.len() == 1 {
            0
        } else {
            match grip / 3 {
                1 => -1,
                2 => 1,
                _ => 0,
            }
        };
        let width = Width::new(&origin, id)?;
        Some(Self {
            origin,
            ids,
            index,
            side,
            inner,
            width,
            pointer: 0,
            height_sign,
            height: 0,
        })
    }

    fn step(&mut self, ws: &mut Workspace, x: i32, y: i32) -> bool {
        let dx = x - self.pointer;
        self.pointer = x;
        let before = self.width.px;
        self.width.advance(self.side.width_delta(dx));
        let height = self.height_sign * y;
        if before == self.width.px && self.height == height {
            return false;
        }
        self.height = height;

        let id = &self.ids[self.index];
        let mut next = self.origin.clone();
        let px = self.width.px;
        let change = px - self.width.origin;
        if change != 0 {
            let width = self.width.held.unwrap_or(ColumnWidth::Fixed(px));
            // The grabbed edge and the sign are immutable. Only the viewport
            // can slide when the first/last column runs out of overhang.
            place_width(&mut next, id, self.side, self.inner, width, px, change);
        }
        if height != 0 {
            next.resize_tile_height(id, f64::from(height));
        }
        if ws.focused_container_idx() != self.index {
            ws.focus_container(self.index);
        }
        ws.scrolling = Some(next);
        true
    }

    fn matches(&self, ws: &Workspace, hwnd: isize) -> bool {
        eligible(ws)
            && ws.containers().iter().map(|c| &c.id).eq(self.ids.iter())
            && ws.containers()[self.index]
                .focused_window()
                .is_some_and(|w| w.hwnd == hwnd)
            && ws.scrolling.as_ref().is_some_and(|s| {
                s.viewport() == self.origin.viewport() && s.len() == self.origin.len()
            })
    }
}

// One bounded line [phase, dx, dy] per acknowledged frame. No button state,
// window property, listener or timer survives the connection. A dropped client
// commits the last visible frame, just like lifting the button.
fn sample(input: &mut impl BufRead) -> std::io::Result<Option<[i32; 3]>> {
    let mut line = String::new();
    if input.take(64).read_line(&mut line)? == 0 || !line.ends_with('\n') {
        return Ok(None);
    }
    Ok(serde_json::from_str::<[i32; 3]>(&line)
        .ok()
        .filter(|[phase, x, y]| {
            (0..=2).contains(phase) && x.unsigned_abs() <= 131072 && y.unsigned_abs() <= 131072
        }))
}

pub(crate) fn serve(
    wm: &Arc<Mutex<WindowManager>>,
    reader: &mut impl BufRead,
    stream: &mut UnixStream,
    hwnd: isize,
    side: u8,
) -> eyre::Result<()> {
    let ready = |manager: &WindowManager| {
        !manager.is_paused
            && !manager.pan_active
            && manager.workspace_pan.is_none()
            && DRAGGED.load(Ordering::Acquire) == 0
    };
    let start = |manager: &WindowManager| {
        let ws = manager.focused_workspace().ok()?;
        if !ready(manager)
            || manager.virtual_desktop_id.as_ref().is_some_and(|active| {
                crate::current_virtual_desktop().is_some_and(|desktop| desktop != *active)
            })
            || WindowsApi::foreground_window().ok() != Some(hwnd)
            || WindowsApi::is_zoomed(hwnd)
            || crate::native_fullscreen::active(hwnd)
        {
            return None;
        }
        let drag = ColumnDrag::new(ws, ws.container_idx_for_window(hwnd)?, side)?;
        Some((
            drag.column_windows(ws)?,
            drag.origin.viewport().width - resize_room(ws)?,
            drag,
            manager.focused_monitor_idx(),
            manager.focused_workspace_idx().ok()?,
            GENERATION.load(Ordering::SeqCst),
        ))
    };
    let Some((windows, padding, mut drag, monitor, workspace, mut generation)) = wm
        .try_lock_for(Duration::from_millis(80))
        .and_then(|m| start(&m))
    else {
        stream.write_all(b"0")?;
        return Ok(());
    };
    drag.query_limits(&windows, padding);
    stream.set_read_timeout(Some(Duration::from_secs(6)))?;
    let valid = |manager: &WindowManager, drag: &ColumnDrag, generation| {
        ready(manager)
            && GENERATION.load(Ordering::SeqCst) == generation
            && manager.focused_monitor_idx() == monitor
            && manager.focused_workspace_idx().ok() == Some(workspace)
            && manager
                .focused_workspace()
                .is_ok_and(|ws| drag.matches(ws, hwnd))
    };
    let mut started = false;
    let mut cancel = false;
    let mut highlight = None;
    // Never wait for the client under the window manager lock.
    let result = (|| -> eyre::Result<()> {
        let mut retry = false;
        loop {
            // A busy client can still be rendering the previous width. Request
            // another frame even if the pointer has already stopped moving.
            stream.write_all(if retry { b"2" } else { b"1" })?;
            let Some([phase, dx, dy]) = sample(reader)? else {
                break;
            };
            if phase == 2 {
                cancel = true;
                break;
            }
            let mut manager = wm.lock();
            if !valid(&manager, &drag, generation)
                || WindowsApi::foreground_window().ok() != Some(hwnd)
            {
                break;
            }
            let changed = drag.step(manager.focused_workspace_mut()?, dx, dy);
            if !changed && !retry {
                if phase == 1 {
                    break;
                }
                continue;
            }
            if !started {
                begin_steps();
                generation = GENERATION.load(Ordering::SeqCst);
                crate::windows_api::chromium::forget(hwnd);
                started = true;
            }
            if phase == 1 {
                break;
            }
            let offset = manager.work_area_offset;
            let _frame = Snapping::new(true);
            let (layout, submitted) = native_frame::with_column_frame(|| {
                manager
                    .focused_monitor_mut()
                    .ok_or_else(|| eyre::eyre!("missing resize monitor"))?
                    .update_focused_workspace(offset)
            });
            layout?;
            retry = !submitted;
            if submitted {
                if drag.width.held.is_some() {
                    highlight.get_or_insert_with(|| {
                        crate::border_manager::SnapBorder::show(hwnd, generation)
                    });
                } else {
                    highlight = None;
                }
            }
        }
        Ok(())
    })();
    // Release, Escape, disconnect and stale sessions all leave through here.
    drop(highlight);
    if started {
        let mut manager = wm.lock();
        if valid(&manager, &drag, generation) {
            if cancel {
                manager.focused_workspace_mut()?.scrolling = Some(drag.origin.clone());
            }
            let _verify = crate::windows_api::chromium::AfterResize(hwnd);
            // The last pointer sample was applied above. Never re-measure
            // a previous HWND position or run another snap at button-up.
            let until = Instant::now() + Duration::from_millis(48);
            loop {
                let (layout, submitted) = {
                    let _final = Snapping::new(false);
                    native_frame::with_column_frame(|| {
                        manager.update_focused_workspace(false, false)
                    })
                };
                layout?;
                if submitted || Instant::now() >= until {
                    break;
                }
                let last = manager.focused_workspace()?.latest_layout.clone();
                drop(manager);
                std::thread::sleep(RETRY_AFTER);
                manager = wm.lock();
                if !valid(&manager, &drag, generation)
                    || manager.focused_workspace()?.latest_layout != last
                {
                    return result;
                }
            }
            schedule_settle(Release {
                generation,
                monitor,
                workspace,
                column: if cancel {
                    None
                } else {
                    Landing::new(&drag, hwnd, manager.focused_workspace()?)
                },
            });
            crate::border_manager::send_notification(None);
            crate::notify_subscribers(
                crate::Notification {
                    event: crate::NotificationEvent::Socket(SocketMessage::DragColumn(hwnd, side)),
                    state: crate::state::State::from(&*manager),
                },
                true,
            )?;
        }
    }
    result
}

#[test]
fn alt_drag_frames_are_bounded_and_handle_disconnect() {
    let mut input = &b"[0,-129,12]\n[1,0,0]\n"[..];
    assert_eq!(sample(&mut input).unwrap(), Some([0, -129, 12]));
    assert_eq!(sample(&mut input).unwrap(), Some([1, 0, 0]));
    assert_eq!(sample(&mut input).unwrap(), None);
    for line in ["[0,0,0]", "[0,-2147483648,2]\n", "[3,0,0]\n", "[0,5]\n"] {
        assert_eq!(sample(&mut line.as_bytes()).unwrap(), None);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::container::Container;
    use crate::core::{DefaultLayout, Layout};
    use crate::window::Window;

    const AREA: Rect = Rect {
        left: 4,
        top: 72,
        right: 3112,
        bottom: 2004,
    };

    fn three(index: usize, end: bool) -> Workspace {
        let mut ws = Workspace {
            layout: Layout::Default(DefaultLayout::Scrolling),
            tile: true,
            ..Default::default()
        };
        ws.globals.border_offset = -1;
        ws.globals.border_width = 4;
        ws.container_padding = Some(4);
        ws.set_scrolling_columns(2);
        for i in 0..3 {
            let mut c = Container::default();
            c.add_window(Window::from((i + 1) as isize));
            ws.insert_container_at_idx(i, c);
        }
        ws.focus_container(index);
        ws.layout_scrolling(&AREA, 4);
        ws.scrolling
            .as_mut()
            .unwrap()
            .pan_within_view(if end { -10000. } else { 10000. });
        ws
    }

    // The same workspace entry point runs during preview and release.
    fn frame(ws: &mut Workspace) -> [Rect; 3] {
        let placements = ws.layout_scrolling(&AREA, 4);
        let rects = std::array::from_fn(|i| {
            let mut r = placements[i].rect;
            r.add_padding(3);
            r
        });
        let [a, b, c] = rects;
        assert_eq!(a.left + a.right + 14, b.left);
        assert_eq!(b.left + b.right + 14, c.left);
        assert!(a.left <= 11 && c.left + c.right >= 3109, "{rects:?}");
        rects
    }

    #[test]
    fn stale_drag_cannot_reuse_a_replaced_window_or_layout() {
        let mut ws = three(1, false);
        let drag = ColumnDrag::new(&ws, 1, 2).unwrap();
        assert!(drag.matches(&ws, 2));
        ws.containers_mut()[1].windows_mut()[0] = Window::from(42);
        assert!(!drag.matches(&ws, 2));
        ws.containers_mut()[1].windows_mut()[0] = Window::from(2);
        ws.layout = Layout::Default(DefaultLayout::VerticalStack);
        assert!(!drag.matches(&ws, 2));
        ws.layout = Layout::Default(DefaultLayout::Scrolling);
        ws.containers_mut().swap(0, 2);
        assert!(!drag.matches(&ws, 2));
    }

    #[test]
    fn native_width_floors_hold_across_fast_drags_and_filter_unreachable_stops() {
        for (visible, can_reach_third) in [(924, true), (960, true), (1086, false)] {
            for (grip, direction) in [(1, -1), (2, 1)] {
                let mut ws = three(1, grip == 1);
                let mut drag = ColumnDrag::new(&ws, 1, grip).unwrap();
                drag.width.limit_minimum(visible + 14);
                assert!(drag.step(&mut ws, -519 * direction, 0));
                assert_eq!(drag.width.held.is_some(), can_reach_third);
                assert_eq!(frame(&mut ws)[1].right, visible.max(1023));
                for d in [-3000, -5000, -6000] {
                    drag.step(&mut ws, d * direction, 0);
                    let [a, b, c] = frame(&mut ws);
                    assert_eq!((a.right, b.right, c.right), (1542, visible, 1542));
                    assert_eq!(drag.width.held, None);
                }
                drag.step(&mut ws, -5999 * direction, 0);
                assert_eq!(frame(&mut ws)[1].right, visible + 1);
                assert!(ws.scrolling_min_widths.is_empty());
            }
        }
    }

    #[test]
    fn a_repeated_refusal_reflows_neighbours_but_a_stale_frame_cannot() {
        let mut ws = three(1, true);
        let mut drag = ColumnDrag::new(&ws, 1, 2).unwrap();
        drag.step(&mut ws, -850, 0);
        ws.latest_layout = frame(&mut ws).to_vec();
        let mut landing = Landing::new(&drag, 2, &ws).unwrap();
        let target = ws.latest_layout[1];
        let actual = Rect {
            right: 960,
            ..target
        };
        assert!(!landing.refused(
            2,
            &target,
            &Rect {
                left: target.left + 40,
                ..actual
            }
        ));
        assert!(!landing.refused(3, &target, &actual));
        assert!(!landing.refused(2, &target, &actual));
        assert!(landing.refused(2, &target, &actual));
        assert!(landing.reflow(&mut ws, actual.right));
        let [a, b, c] = frame(&mut ws);
        assert_eq!((a.right, b.right, c.right), (1542, 960, 1542));
        assert!(ws.scrolling_min_widths.is_empty());
        assert!(!landing.reflow(&mut ws, actual.right));
    }

    #[test]
    fn middle_right_grip_in_three_columns_has_one_continuous_desktop_scale() {
        let mut ws = three(1, true);
        let start = frame(&mut ws);
        assert_eq!(start[1].left, 11);
        assert_eq!(start[1].right, 1542);
        let mut drag = ColumnDrag::new(&ws, 1, 2).unwrap();
        assert!(drag.inner);
        let radius = drag.width.radius;
        let reach = Width::REACH * radius;
        assert_eq!((radius, reach), (40, 120));
        for dx in 1..=519 - reach {
            assert!(drag.step(&mut ws, dx, 0));
            assert_eq!(
                frame(&mut ws)[1],
                Rect {
                    right: 1542 + dx,
                    ..start[1]
                }
            );
        }
        for dx in (519 - reach + 1)..(519 - radius) {
            let old = frame(&mut ws)[1];
            drag.step(&mut ws, dx, 0);
            let b = frame(&mut ws)[1];
            assert_eq!(b.left, 11);
            assert!((1..=2).contains(&(b.right - old.right)));
        }
        for dx in 519 - radius..=519 + radius {
            drag.step(&mut ws, dx, 0);
            let [a, b, c] = frame(&mut ws);
            assert_eq!((a.right, b.left, b.right, c.right), (1542, 11, 2061, 1542));
        }
        for px in 1..=95 {
            drag.step(&mut ws, 519 + radius + px, 0);
            let visible = frame(&mut ws);
            let right = visible[1].right;
            if px == 1 {
                assert_eq!(right, 2062);
            }
            assert!(right >= 2061 + px && right <= 2061 + px + radius);
            assert!(!drag.step(&mut ws, 519 + radius + px, 0));
            assert_eq!(frame(&mut ws), visible);
        }
    }

    #[test]
    fn middle_drag_returns_through_half_and_reverses_at_the_real_strip_boundary() {
        for end in [true, false] {
            let mut ws = three(1, end);
            let grip = if end { 2 } else { 1 };
            let mut drag = ColumnDrag::new(&ws, 1, grip).unwrap();
            let dir = if end { 1 } else { -1 };
            let mut last = 1542;
            for x in (0..=1100)
                .chain((0..1100).rev())
                .chain((-850..0).rev())
                .chain(-850..0)
                .chain(0..300)
            {
                drag.step(&mut ws, x * dir, 0);
                let [a, b, c] = frame(&mut ws);
                assert_eq!((a.right, c.right), (1542, 1542));
                assert!((b.right - last).abs() <= 2);
                last = b.right;
                if b.right <= 1542 {
                    if end {
                        assert_eq!(c.left + c.right, 3109);
                    } else {
                        assert_eq!(a.left, 11);
                    }
                } else if end {
                    assert_eq!(b.left, 11);
                } else {
                    assert_eq!(b.left + b.right, 3109);
                }
            }
        }
    }

    #[test]
    fn alt_outer_drag_keeps_edge_and_sign_across_quick_reversals() {
        for (i, grip) in [(0, 1), (2, 2), (1, 1), (1, 2)] {
            let mut ws = three(i, if i == 1 { grip == 1 } else { i == 2 });
            let mut drag = ColumnDrag::new(&ws, i, grip).unwrap();
            assert!(!drag.inner);
            for dx in [-200, -50, 0, 240, 90, 0, -50, 65, -41, 41] {
                drag.step(&mut ws, dx, 0);
                let all = frame(&mut ws);
                let r = all[i];
                // For a middle tile flush with the display, the opposite
                // end of the strip can run out of space. Reveal exactly the
                // missing part of its off-screen neighbour, never wallpaper.
                let reveal = if i == 1 { (1542 - r.right).max(0) } else { 0 };
                if grip == 1 {
                    assert_eq!(r.left, 11 + reveal, "tile {i} dx {dx}");
                } else {
                    assert_eq!(r.left + r.right, 3109 - reveal, "tile {i} dx {dx}");
                }
                for j in 0..3 {
                    if j != i {
                        assert_eq!(all[j].right, 1542);
                    }
                }
                let delta = if grip == 1 { -dx } else { dx };
                let change = r.right - 1542;
                assert_eq!(
                    change.signum(),
                    delta.signum(),
                    "tile {i} grip {grip} dx {dx}"
                );
                // Returning from beyond the capture zone re-arms half width.
                // The pull shortens travel symmetrically on both grips.
                match dx.abs() {
                    41 => assert_eq!(change.abs(), 1),
                    50 => assert_eq!(change.abs(), 12),
                    120.. => assert_eq!(change, delta),
                    _ => assert!(change.abs() <= dx.abs()),
                }
            }
        }
    }

    #[test]
    fn alt_right_grip_pins_the_rightmost_edge_and_shrinks_to_the_left() {
        for grip in [2, 5, 8] {
            // Two visible columns, with the middle one initially focused.
            let mut ws = three(1, true);
            let start = frame(&mut ws);
            assert_eq!((start[2].left, start[2].right), (1567, 1542));
            let mut drag = ColumnDrag::new(&ws, 2, grip).unwrap();
            for dx in [-80, -1, 0, 1, 80, -80, 0] {
                drag.step(&mut ws, dx, 0);
                let [a, b, c] = frame(&mut ws);
                assert_eq!((c.left, c.right), (1567 - dx, 1542 + dx));
                assert_eq!(c.left + c.right, 3109);
                assert_eq!((a.right, b.right), (1542, 1542));
            }
        }
    }

    #[test]
    fn alt_middle_column_grip_keeps_direction_at_both_edges_and_in_between() {
        for x in [0.0, 3.0, 778.0, 1553.0, 1556.0] {
            for (grip, sign) in [(1, -1), (4, -1), (7, -1), (2, 1), (5, 1), (8, 1)] {
                let mut ws = three(1, true);
                let space = ws.scrolling.as_mut().unwrap();
                space.pan_within_view(x - space.active_x().unwrap());
                let start = frame(&mut ws);
                assert_eq!(start[1].left, 11 + x as i32);
                let mut drag = ColumnDrag::new(&ws, 1, grip).unwrap();
                for dx in [-80, -1, 0, 1, 80, 0] {
                    drag.step(&mut ws, dx, 0);
                    let [a, b, c] = frame(&mut ws);
                    assert_eq!(b.right, 1542 + sign * dx, "x {x} grip {grip} dx {dx}");
                    assert_eq!((a.right, c.right), (1542, 1542));
                    if x == 778.0 {
                        assert_eq!(b.left, 789 + if sign < 0 { dx } else { 0 });
                    }
                }
            }
        }
    }

    #[test]
    fn release_preserves_last_geometry_after_fast_real_world_reversals() {
        // Replay the three observed edge trajectories as desktop-pixel
        // travel. On release the old native loop wrote 2053/3075/2100.
        let mut ws = three(1, true);
        for points in [
            &[1553, 1620, 1774, 1916, 2048, 2053, 2072, 2195, 2329, 2322][..],
            &[
                2322, 2696, 3010, 3075, 3109, 2938, 2656, 2247, 2133, 2537, 2839, 2276,
            ],
            &[
                2276, 2499, 2797, 2914, 2724, 2425, 2194, 2100, 2072, 1793, 1593, 1553,
            ],
        ] {
            let mut drag = ColumnDrag::new(&ws, 1, 2).unwrap();
            for x in points {
                drag.step(&mut ws, x - points[0], 0);
                let [a, b, c] = frame(&mut ws);
                assert_eq!((a.right, b.left, c.right), (1542, 11, 1542));
                assert!((b.left + b.right - x).abs() <= drag.width.radius);
            }
            let last = frame(&mut ws);
            assert!(!drag.step(&mut ws, points.last().unwrap() - points[0], 0));
            assert_eq!(frame(&mut ws), last);
        }
        assert_eq!(frame(&mut ws)[1].right, 1542);
    }

    #[test]
    fn starting_44px_from_a_stop_does_not_require_backtracking() {
        for dir in [-1, 1] {
            let mut ws = three(1, true);
            let id = ws.containers()[1].id.clone();
            ws.scrolling
                .as_mut()
                .unwrap()
                .set_width(&id, ColumnWidth::Fixed(2075 - dir * 44));
            let mut drag = ColumnDrag::new(&ws, 1, 2).unwrap();
            for d in 1..=44 {
                let previous = drag.width.px;
                drag.step(&mut ws, d * dir, 0);
                assert!((0..=2).contains(&((drag.width.px - previous) * dir)));
                if d == 1 {
                    assert_eq!(drag.width.px, 2075 - dir * 43);
                }
            }
            assert!(drag.width.held.is_some());
            assert_eq!(frame(&mut ws)[1].right, 2061);
            let mut fine = ColumnDrag::new(&ws, 1, 2).unwrap();
            for d in 1..=95 {
                fine.step(&mut ws, d * dir, 0);
                assert_eq!(frame(&mut ws)[1].right, 2061 + d * dir);
            }
        }
    }

    #[test]
    fn crossed_presets_hold_for_eighty_desktop_pixels_in_both_directions() {
        for shift in [-519, 0, 519] {
            for dir in [-1, 1] {
                let mut ws = three(1, true);
                let mut drag = ColumnDrag::new(&ws, 1, 2).unwrap();
                drag.step(&mut ws, shift - dir * 120, 0);
                drag.step(&mut ws, shift - dir * 41, 0);
                assert_eq!(frame(&mut ws)[1].right, 1542 + shift - dir);
                assert!(drag.step(&mut ws, shift - dir * 40, 0));
                let fixed = frame(&mut ws);
                assert_eq!(fixed[1].right, 1542 + shift);
                for next in -39..=40 {
                    assert!(!drag.step(&mut ws, shift + dir * next, 0));
                    assert_eq!(frame(&mut ws), fixed);
                }
                assert!(drag.step(&mut ws, shift + dir * 41, 0));
                assert_eq!(frame(&mut ws)[1].right, 1542 + shift + dir);
            }
        }
    }

    #[test]
    fn alt_drag_all_stops_allow_a_single_pixel_exit_and_no_release_correction() {
        for shift in [-519, 0, 519, 1556] {
            let mut ws = three(1, true);
            let mut drag = ColumnDrag::new(&ws, 1, 2).unwrap();
            let dx = if shift == 0 {
                drag.step(&mut ws, 120, 0);
                0
            } else {
                shift
            };
            drag.step(&mut ws, dx, 0);
            assert_eq!(frame(&mut ws)[1].right, 1542 + shift);
            assert!(drag.width.held.is_some());
            let dir = if shift == 1556 { -1 } else { 1 };
            let movement = dx + dir * (drag.width.radius + 1);
            drag.step(&mut ws, movement, 0);
            let last = frame(&mut ws);
            assert_eq!(last[1].right, 1542 + shift + dir);
            assert!(!drag.step(&mut ws, movement, 0));
            assert_eq!(last, frame(&mut ws));
        }
    }
}
