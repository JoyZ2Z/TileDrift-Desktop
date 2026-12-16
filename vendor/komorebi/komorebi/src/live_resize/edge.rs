//! Direction and anchoring are independent of the source of pointer travel.
use super::ScrollingSpace;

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

// Choose the fixed edge once, after the focus animation has finished.
pub(super) fn flush(
    space: &ScrollingSpace<String>,
    idx: usize,
    room: i32,
    side: Side,
) -> Option<bool> {
    let layout = space.layout();
    let col = &layout.get(idx)?.rect;
    let gap = space.options().gaps;
    let end = space.viewport().width - gap;
    let inset = (space.viewport().width - room).max(0) / 2;
    Some(match side {
        Side::Left => (gap - inset - 2..=gap + 2).contains(&col.x),
        Side::Right => (end - 2..=end + inset + 2).contains(&col.right()),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::Rect;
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
            let side = if left { Side::Left } else { Side::Right };
            assert!(!flush(&start, 1, 3098, side).unwrap());
            for shrink in [0, 282, 283, 284, 752, 820, 600, 283, 100, 0] {
                let dx = if left { shrink } else { -shrink };
                let width = widths[1] + side.width_delta(dx);
                let mut frame = start.clone();
                super::super::column::place_width(
                    &mut frame,
                    &id,
                    side,
                    true,
                    ColumnWidth::Fixed(width),
                    width,
                    width - widths[1],
                );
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
    fn inner_drag_keeps_the_opposite_edge_through_reversal() {
        for side in [Side::Left, Side::Right] {
            for shrink in [866, 940, 500, 0, -100] {
                let dx = if side == Side::Left { shrink } else { -shrink };
                assert_eq!(side.width_delta(dx), -shrink);
                assert_eq!(side.moves_left_edge(true), side == Side::Left);
            }
        }
    }

    #[test]
    fn outer_drag_keeps_its_edge_without_changing_the_sign() {
        for side in [Side::Left, Side::Right] {
            for dx in [-300, 0, 300, 1442, -300] {
                assert_eq!(
                    side.width_delta(dx),
                    if side == Side::Left { -dx } else { dx }
                );
                assert_eq!(side.moves_left_edge(false), side == Side::Right);
            }
        }
    }
}
