//! A mouse already at the display edge has no more desktop coordinates.
//! Listen for relative mouse travel only for this one native sizing gesture.
use super::*;
use std::sync::atomic::AtomicI32;
use windows::Win32::Foundation::{HWND, RECT};
use windows::Win32::UI::Input::KeyboardAndMouse::{GetAsyncKeyState, VK_ESCAPE, VK_LBUTTON};
use windows::Win32::UI::Input::{
    GetRawInputData, HRAWINPUT, MOUSE_MOVE_ABSOLUTE, RAWINPUT, RAWINPUTDEVICE, RAWINPUTHEADER,
    RID_INPUT, RIDEV_INPUTSINK, RIDEV_REMOVE, RIM_TYPEMOUSE, RegisterRawInputDevices,
};
use windows::Win32::UI::WindowsAndMessaging::{
    CURSORINFO, ClipCursor, CreateWindowExW, DestroyWindow, DispatchMessageW, GUI_INMOVESIZE,
    GUITHREADINFO, GetClipCursor, GetCursorInfo, GetGUIThreadInfo, GetMessageW, HWND_MESSAGE,
    IDC_SIZEWE, LoadCursorW, MSG, SetTimer, WM_INPUT,
};
use windows::core::w;

#[derive(Clone, Copy, PartialEq, Debug)]
pub(super) enum Side {
    Left,
    Right,
}

impl Side {
    // The grip chosen at button-down is the only source of direction.
    // Pinning an edge changes the anchor, never the sign of the input.
    pub(super) fn width_delta(self, dx: i32) -> i32 {
        match self {
            Self::Left => -dx,
            Self::Right => dx,
        }
    }

    pub(super) fn moves_left_edge(self, inner: bool) -> bool {
        match self {
            Self::Left => inner,
            Self::Right => !inner,
        }
    }
}

// The Alt shortcut consumes LButton down before posting SC_SIZE. In that
// native loop GetAsyncKeyState(VK_LBUTTON) can be up for the entire gesture.
fn sizing(hwnd: isize) -> bool {
    let mut info = GUITHREADINFO {
        cbSize: size_of::<GUITHREADINFO>() as u32,
        ..Default::default()
    };
    unsafe {
        GetGUIThreadInfo(0, &mut info).is_ok()
            && info.flags.contains(GUI_INMOVESIZE)
            && info.hwndMoveSize.0 as isize == hwnd
    }
}

// Measure in the original strip, not the screen coordinates of parked HWNDs.
// Padding cancels out: moving the native edge by d moves that strip end by d.
#[derive(Clone, Copy)]
pub(super) struct Bounds {
    left: i32,
    right: i32,
    flush_left: bool,
    flush_right: bool,
    room: i32,
}

impl Bounds {
    pub(super) fn new(space: &ScrollingSpace<String>, idx: usize, room: i32) -> Option<Self> {
        if space.len() < 2 || room <= 0 {
            return None;
        }
        let layout = space.layout();
        let col = &layout.get(idx)?.rect;
        let gap = space.options().gaps;
        let end = space.viewport().width - gap;
        // The focus policy can clip unpainted insets by a few pixels.
        let inset = (space.viewport().width - room).max(0) / 2;
        Some(Self {
            left: (gap - layout.first()?.rect.x).max(0),
            right: (layout.last()?.rect.right() - end).max(0),
            flush_left: (gap - inset - 2..=gap + 2).contains(&col.x),
            flush_right: (end - 2..=end + inset + 2).contains(&col.right()),
            room: room - 2 * gap,
        })
    }

    pub(super) fn flush(self, side: Side) -> bool {
        match side {
            Side::Left => self.flush_left,
            Side::Right => self.flush_right,
        }
    }

    fn grip(self, tile: Rect) -> Option<Side> {
        let p = Drag::sizing_cursor()?.ptScreenPos;
        if p.y <= tile.top + 20 || p.y >= tile.top + tile.bottom - 20 {
            return None;
        }
        let side = if p.x.abs_diff(tile.left) <= 20 {
            Side::Left
        } else if p.x.abs_diff(tile.left + tile.right) <= 20 {
            Side::Right
        } else {
            return None;
        };
        self.flush(side).then_some(side)
    }

    // A custom sizing cursor or a delayed start event can miss the hit test.
    // A real change to exactly one horizontal edge also identifies the grip.
    fn crossing(self, tile: Rect, now: Rect) -> Option<(Side, i32)> {
        let shrink = tile.right - now.right;
        if shrink == 0 || tile.top != now.top || tile.bottom != now.bottom {
            return None;
        }
        let moved = now.left - tile.left;
        let (side, dx, available) = if moved == 0 {
            (Side::Right, -shrink, self.right)
        } else if (moved - shrink).abs() <= 2 {
            (Side::Left, shrink, self.left)
        } else {
            return None;
        };
        (self.flush(side) || shrink > available).then_some((side, dx))
    }
}

fn travel_limits(tile: Rect, room: i32, side: Side) -> (i32, i32) {
    let growth = (room - tile.right).max(0);
    let shrink = (tile.right - 100).max(0);
    match side {
        Side::Left => (-growth, shrink),
        Side::Right => (-shrink, growth),
    }
}

#[derive(Default)]
struct Motion {
    active: AtomicBool,
    cancelled: AtomicBool,
    dx: AtomicI32,
}

pub(super) struct Drag {
    motion: Arc<Motion>,
    tile: Rect,
    side: Side,
    inner: bool,
}

impl Drag {
    fn sizing_cursor() -> Option<CURSORINFO> {
        let mut cursor = CURSORINFO {
            cbSize: size_of::<CURSORINFO>() as u32,
            ..Default::default()
        };
        unsafe {
            if GetAsyncKeyState(VK_LBUTTON.0 as i32) >= 0 {
                return None;
            }
            GetCursorInfo(&mut cursor).ok()?;
            if cursor.hCursor != LoadCursorW(None, IDC_SIZEWE).ok()? {
                return None;
            }
        }
        Some(cursor)
    }

    pub(super) fn start(hwnd: isize, tile: Rect, now: Rect, bounds: Bounds) -> Option<Self> {
        let side = bounds.grip(tile)?;
        let initial = bounds
            .crossing(tile, now)
            .filter(|(edge, _)| *edge == side)
            .map_or(0, |(_, dx)| dx);
        Self::spawn(hwnd, tile, bounds, side, initial)
    }

    // A shrinking interior edge has used up the scrollable part of the
    // strip. Continue the same drag from its measured displacement.
    pub(super) fn handoff(hwnd: isize, tile: Rect, now: Rect, bounds: Bounds) -> Option<Self> {
        let (side, dx) = bounds.crossing(tile, now)?;
        if !sizing(hwnd) {
            return None;
        }
        Self::spawn(hwnd, tile, bounds, side, dx)
    }

    fn spawn(hwnd: isize, tile: Rect, bounds: Bounds, side: Side, initial: i32) -> Option<Self> {
        let motion = Arc::new(Motion::default());
        let inner = !bounds.flush(side);
        let limits = travel_limits(tile, bounds.room, side);
        motion
            .dx
            .store(initial.clamp(limits.0, limits.1), Ordering::Relaxed);
        let worker = motion.clone();
        let generation = GENERATION.load(Ordering::SeqCst);
        std::thread::Builder::new()
            .name("edge-resize".into())
            .spawn(move || {
                listen(hwnd, generation, worker, limits);
            })
            .ok()?;
        Some(Self {
            motion,
            tile,
            side,
            inner,
        })
    }

    pub(super) fn initial_target(&self) -> Rect {
        self.project(self.motion.dx.load(Ordering::Acquire))
    }

    pub(super) fn keep_right(&self) -> bool {
        self.side == Side::Right
    }

    pub(super) fn target(&self) -> Option<Rect> {
        if !self.motion.active.load(Ordering::Acquire) {
            return None;
        }
        let dx = if self.motion.cancelled.load(Ordering::Acquire)
            || unsafe { GetAsyncKeyState(VK_ESCAPE.0 as i32) < 0 }
        {
            0
        } else {
            self.motion.dx.load(Ordering::Acquire)
        };
        // For an inner edge keep measuring against the ORIGINAL opposite
        // edge. Only the viewport is constrained, never another column.
        Some(self.project(dx))
    }

    fn project(&self, dx: i32) -> Rect {
        let growth = self.side.width_delta(dx);
        Rect {
            left: if self.side.moves_left_edge(self.inner) {
                self.tile.left - growth
            } else {
                self.tile.left
            },
            right: self.tile.right + growth,
            ..self.tile
        }
    }
}

impl Drop for Drag {
    fn drop(&mut self) {
        self.motion.cancelled.store(true, Ordering::Release);
    }
}

// A message-only window, private to the short-lived drag thread. Never hold
// the manager lock while the cursor is confined. The timer is a release guard
// for lost button-up/end notifications, not a source of animation frames.
struct Input {
    receiver: HWND,
    pin: Option<RECT>,
    registered: bool,
}
impl Input {
    fn pin(&mut self) -> bool {
        unsafe {
            let Ok(p) = WindowsApi::cursor_pos() else {
                return false;
            };
            let pin = RECT {
                left: p.x,
                top: p.y,
                right: p.x + 1,
                bottom: p.y + 1,
            };
            if ClipCursor(Some(&pin)).is_err() {
                return false;
            }
            self.pin = Some(pin);
            true
        }
    }
}

impl Drop for Input {
    fn drop(&mut self) {
        unsafe {
            let mut now = RECT::default();
            if self.pin.is_some() && GetClipCursor(&mut now).is_ok() && Some(now) == self.pin {
                let _ = ClipCursor(None);
            }
            if self.registered {
                let _ = RegisterRawInputDevices(
                    &[RAWINPUTDEVICE {
                        usUsagePage: 1,
                        usUsage: 2,
                        dwFlags: RIDEV_REMOVE,
                        hwndTarget: HWND::default(),
                    }],
                    size_of::<RAWINPUTDEVICE>() as u32,
                );
            }
            let _ = DestroyWindow(self.receiver);
        }
    }
}

fn listen(hwnd: isize, generation: usize, motion: Arc<Motion>, limits: (i32, i32)) {
    static OWNER: Mutex<()> = Mutex::new(());
    // The previous receiver can be waiting for its 32ms release guard.
    // Wait on this worker only, never while holding the manager lock.
    let Some(_owner) = OWNER.try_lock_for(Duration::from_millis(40)) else {
        return;
    };
    unsafe {
        let Ok(receiver) = CreateWindowExW(
            Default::default(),
            w!("STATIC"),
            None,
            Default::default(),
            0,
            0,
            0,
            0,
            Some(HWND_MESSAGE),
            None,
            None,
            None,
        ) else {
            return;
        };
        let mut input = Input {
            receiver,
            pin: None,
            registered: false,
        };
        if SetTimer(Some(receiver), 1, 32, None) == 0 {
            return;
        }
        let device = RAWINPUTDEVICE {
            usUsagePage: 1,
            usUsage: 2,
            dwFlags: RIDEV_INPUTSINK,
            hwndTarget: receiver,
        };
        if RegisterRawInputDevices(&[device], size_of::<RAWINPUTDEVICE>() as u32).is_err() {
            return;
        }
        input.registered = true;
        // Pin before the first packet. Otherwise Windows can still move the
        // outside edge in its native direction while the worker starts.
        if motion.cancelled.load(Ordering::Acquire)
            || generation != GENERATION.load(Ordering::SeqCst)
            || !is_dragging(hwnd)
            || !sizing(hwnd)
            || WindowsApi::foreground_window().ok() != Some(hwnd)
            || !input.pin()
        {
            return;
        }
        motion.active.store(true, Ordering::Release);
        window_moved(hwnd);
        let began = Instant::now();
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).0 > 0 {
            if motion.cancelled.load(Ordering::Acquire)
                || generation != GENERATION.load(Ordering::SeqCst)
                || !is_dragging(hwnd)
                || (msg.message != WM_INPUT && !sizing(hwnd))
            {
                break;
            }
            if GetAsyncKeyState(VK_ESCAPE.0 as i32) < 0
                || began.elapsed() > Duration::from_secs(30)
                || WindowsApi::foreground_window().ok() != Some(hwnd)
            {
                motion.cancelled.store(true, Ordering::Release);
                break;
            }
            if msg.message == WM_INPUT {
                let mut raw = RAWINPUT::default();
                let mut len = size_of::<RAWINPUT>() as u32;
                let read = GetRawInputData(
                    HRAWINPUT(msg.lParam.0 as *mut _),
                    RID_INPUT,
                    Some(std::ptr::from_mut(&mut raw).cast()),
                    &mut len,
                    size_of::<RAWINPUTHEADER>() as u32,
                );
                if read == size_of::<RAWINPUT>() as u32 && raw.header.dwType == RIM_TYPEMOUSE.0 {
                    let mouse = raw.data.mouse;
                    if mouse.usFlags.0 & MOUSE_MOVE_ABSOLUTE.0 != 0 {
                        motion.active.store(false, Ordering::Release);
                        break;
                    }
                    let delta = mouse.lLastX;
                    if delta != 0 {
                        let old = motion.dx.load(Ordering::Relaxed);
                        let next = old.saturating_add(delta).clamp(limits.0, limits.1);
                        motion.dx.store(next, Ordering::Release);
                        if next != old {
                            window_moved(hwnd);
                        }
                    }
                }
            }
            DispatchMessageW(&msg);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use komorebi_layouts::scrolling;
    use komorebi_scrolling::{ColumnWidth, Viewport};

    #[test]
    fn middle_drag_hands_off_only_after_consuming_the_hidden_part_on_either_side() {
        // Captured width 1712 -> 960; trailing edge 3392 -> 2640 would
        // expose 469px. Replay it in both directions with a 14px gutter.
        let area = Rect {
            left: 4,
            top: 72,
            right: 3112,
            bottom: 2004,
        };
        for left in [false, true] {
            let mut start = ScrollingSpace::new(
                Default::default(),
                Viewport {
                    width: 3112,
                    height: 2004,
                },
            );
            let widths = if left {
                [1669, 1726, 1209]
            } else {
                [1209, 1726, 1669]
            };
            for (i, width) in widths.into_iter().enumerate() {
                start.add_column(i.to_string(), None, Some(ColumnWidth::Fixed(width)), true);
            }
            let id = "1".to_owned();
            start.focus(&id);
            let target_x = if left { 1386.0 } else { 0.0 };
            start.pan_by(target_x - start.active_x().unwrap());
            let before = scrolling::place(&start, &area, 7);
            let tile = before[1].rect;
            let bounds = Bounds::new(&start, 1, 3098).unwrap();
            assert_eq!(if left { bounds.left } else { bounds.right }, 283);
            let side = if left { Side::Left } else { Side::Right };
            let drag = Drag {
                motion: Arc::default(),
                tile,
                side,
                inner: true,
            };
            for shrink in [0, 282, 283, 284, 752, 820, 600, 283, 100, 0] {
                let dx = if left { shrink } else { -shrink };
                let at = drag.project(dx);
                assert_eq!(
                    bounds.crossing(tile, at),
                    (shrink > 283).then_some((side, dx))
                );
                let mut frame = start.clone();
                for (edge, sizing, by) in edges_moved(&tile, &at) {
                    scrolling::resize(&mut frame, &id, edge, sizing, by);
                }
                frame.constrain_resize(drag.keep_right());
                let placed = scrolling::place(&frame, &area, 7);
                let [a, b, c] = std::array::from_fn(|i| placed[i].rect);
                assert_eq!(a.right, before[0].rect.right);
                assert_eq!(c.right, before[2].rect.right);
                assert_eq!(b.right, tile.right - shrink);
                assert_eq!(a.left + a.right + 14, b.left);
                assert_eq!(b.left + b.right + 14, c.left);
                assert!(a.left <= 11 && c.left + c.right >= 3109);
                if shrink >= 283 {
                    if left {
                        assert_eq!(a.left, 11)
                    } else {
                        assert_eq!(c.left + c.right, 3109)
                    }
                }
            }
        }
    }
    #[test]
    fn inner_drag_keeps_the_initial_displacement_through_handoff_and_reversal() {
        let tile = Rect {
            left: 1147,
            top: 79,
            right: 1962,
            bottom: 1990,
        };
        for side in [Side::Left, Side::Right] {
            let drag = Drag {
                tile,
                side,
                inner: true,
                motion: Arc::new(Motion::default()),
            };
            drag.motion.active.store(true, Ordering::Release);
            for shrink in [866, 940, 500, 0, -100] {
                let dx = if side == Side::Left { shrink } else { -shrink };
                let r = drag.project(dx);
                assert_eq!(r.right, 1962 - shrink);
                assert_eq!(
                    r.left,
                    if side == Side::Left {
                        1147 + shrink
                    } else {
                        1147
                    }
                );
            }
        }
    }

    #[test]
    fn outer_drag_keeps_its_edge_and_mirrors_mouse_travel() {
        for (left, side) in [(11, Side::Left), (1567, Side::Right)] {
            let tile = Rect {
                left,
                top: 79,
                right: 1542,
                bottom: 1990,
            };
            let x = if side == Side::Left {
                left
            } else {
                left + tile.right
            };
            let bounds = Bounds {
                left: 0,
                right: 0,
                flush_left: side == Side::Left,
                flush_right: side == Side::Right,
                room: 3098,
            };
            assert!(bounds.flush(side));
            let limits = travel_limits(tile, 3098, side);
            assert_eq!(
                limits,
                if side == Side::Left {
                    (-1556, 1442)
                } else {
                    (-1442, 1556)
                }
            );
            let drag = Drag {
                tile,
                side,
                inner: false,
                motion: Arc::default(),
            };
            for dx in [limits.0, -300, 0, 300, limits.1, -300] {
                let t = drag.project(dx);
                if dx != 0 {
                    let native = if side == Side::Right {
                        Rect {
                            right: tile.right + dx,
                            ..tile
                        }
                    } else {
                        Rect {
                            left: tile.left + dx,
                            right: tile.right - dx,
                            ..tile
                        }
                    };
                    assert_eq!(bounds.crossing(tile, native), Some((side, dx)));
                }
                assert_eq!(
                    t.right,
                    if side == Side::Right {
                        1542 + dx
                    } else {
                        1542 - dx
                    }
                );
                assert_eq!(
                    if side == Side::Left {
                        t.left
                    } else {
                        t.left + t.right
                    },
                    x
                );
            }
        }
    }
}
