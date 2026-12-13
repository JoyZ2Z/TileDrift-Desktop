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
    CURSORINFO, ClipCursor, CreateWindowExW, DestroyWindow, DispatchMessageW, GetClipCursor,
    GetCursorInfo, GetMessageW, HWND_MESSAGE, IDC_SIZEWE, LoadCursorW, MSG, SetTimer, WM_INPUT,
};
use windows::core::w;

#[derive(Clone, Copy, PartialEq, Debug)]
enum Side {
    Left,
    Right,
}

fn outside_edge(tile: Rect, screen: Rect, x: i32, y: i32) -> Option<Side> {
    // Only straight, flush edges. Exclude title bars, corners and clipped tiles.
    let l = tile.left;
    let r = l + tile.right;
    let end = screen.left + screen.right;
    if y <= tile.top + 20 || y >= tile.top + tile.bottom - 20 || l < screen.left - 2 || r > end + 2
    {
        return None;
    }
    if l - screen.left <= 24 && (x - l).abs() <= 20 {
        Some(Side::Left)
    } else if end - r <= 24 && (x - r).abs() <= 20 {
        Some(Side::Right)
    } else {
        None
    }
}

fn mirror(mut tile: Rect, side: Side, dx: i32) -> Rect {
    // The original edge stays fixed, including when the mouse reverses.
    let growth = if side == Side::Left { -dx } else { dx };
    if side == Side::Right {
        tile.left -= growth;
    }
    tile.right += growth;
    tile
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

    pub(super) fn start(hwnd: isize, tile: Rect, screen: Rect, room: i32) -> Option<Self> {
        let cursor = Self::sizing_cursor()?;
        let p = cursor.ptScreenPos;
        let side = outside_edge(tile, screen, p.x, p.y)?;
        Self::spawn(hwnd, tile, room, side, 0)
    }

    // A shrinking interior edge has used up the scrollable part of the
    // strip. Continue the same drag from its measured displacement.
    pub(super) fn handoff(hwnd: isize, tile: Rect, now: Rect, room: i32) -> Option<Self> {
        if tile.right <= now.right || tile.top != now.top || tile.bottom != now.bottom {
            return None;
        }
        // An Alt drag issued with SC_SIZE keeps the app's pointer image.
        // A real horizontal size delta during the native sizing loop is
        // authoritative here, unlike the initial hit-test on a screen edge.
        if unsafe { GetAsyncKeyState(VK_LBUTTON.0 as i32) } >= 0 {
            return None;
        }
        let distance = tile.right - now.right;
        let (side, dx) = if (now.left - tile.left - distance).abs() <= 2 {
            (Side::Left, distance)
        } else if (now.left - tile.left).abs() <= 2 {
            (Side::Right, -distance)
        } else {
            return None;
        };
        Self::spawn(hwnd, tile, room, side, dx)
    }

    fn spawn(hwnd: isize, tile: Rect, room: i32, side: Side, initial: i32) -> Option<Self> {
        let motion = Arc::new(Motion::default());
        motion.dx.store(initial, Ordering::Relaxed);
        let worker = motion.clone();
        let generation = GENERATION.load(Ordering::SeqCst);
        let growth = (room - tile.right).max(0);
        let shrink = (tile.right - 100).max(0);
        let limits = if side == Side::Left {
            (-growth, shrink)
        } else {
            (-shrink, growth)
        };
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
            inner: initial != 0,
        })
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
        let mut rect = mirror(self.tile, self.side, dx);
        if self.inner {
            rect.left += dx;
        }
        rect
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
    let Some(_owner) = OWNER.try_lock() else {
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
        if motion.dx.load(Ordering::Relaxed) != 0 {
            // A stationary pointer must settle too, even without another packet.
            if motion.cancelled.load(Ordering::Acquire)
                || generation != GENERATION.load(Ordering::SeqCst)
                || !is_dragging(hwnd)
                || GetAsyncKeyState(VK_LBUTTON.0 as i32) >= 0
                || WindowsApi::foreground_window().ok() != Some(hwnd)
                || !input.pin()
            {
                return;
            }
            motion.active.store(true, Ordering::Release);
            window_moved(hwnd);
        }
        let began = Instant::now();
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).0 > 0 {
            if motion.cancelled.load(Ordering::Acquire)
                || generation != GENERATION.load(Ordering::SeqCst)
                || !is_dragging(hwnd)
                || GetAsyncKeyState(VK_LBUTTON.0 as i32) >= 0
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
                        break;
                    }
                    let delta = mouse.lLastX;
                    if delta != 0 {
                        if input.pin.is_none() && !input.pin() {
                            break;
                        }
                        let old = motion.dx.load(Ordering::Relaxed);
                        let next = old.saturating_add(delta).clamp(limits.0, limits.1);
                        motion.dx.store(next, Ordering::Release);
                        if !motion.active.swap(true, Ordering::AcqRel) || next != old {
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
        let screen = Rect {
            left: 0,
            top: 0,
            right: 3120,
            bottom: 2080,
        };
        for (left, side, dx) in [(11, Side::Left, -300), (1567, Side::Right, 300)] {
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
            assert_eq!(outside_edge(tile, screen, x, 900), Some(side));
            assert_eq!(outside_edge(tile, screen, x, 82), None);
            assert_eq!(outside_edge(tile, screen, 1560, 900), None);
            for d in [dx, 0, -dx] {
                let t = mirror(tile, side, d);
                assert_eq!(t.right, 1542 + if side == Side::Left { -d } else { d });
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
