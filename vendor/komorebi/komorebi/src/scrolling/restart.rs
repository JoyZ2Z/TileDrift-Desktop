//! Restart-only data for a Scrolling workspace. Never serialize the live pan,
//! drag, fullscreen, cached bounds or window size limits.
use super::*;
use komorebi_scrolling::{TileHeight, Viewport};
use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize)]
struct Strip {
    width: i32,
    height: i32,
    active_x: f64,
    owners: Vec<(isize, u32)>,
    columns: Vec<SavedColumn>,
}

#[derive(Serialize, Deserialize)]
struct SavedColumn {
    tiles: Vec<(String, Option<Length>)>,
    width: Option<Length>,
    full: bool,
}

#[derive(Serialize, Deserialize)]
enum Length {
    Pixels(i32),
    Fraction(f64),
}

impl Length {
    fn valid(&self) -> bool {
        match *self {
            // A column may legitimately be wider than the current viewport.
            Self::Pixels(n) => (1..=65535).contains(&n),
            Self::Fraction(x) => x > 0.0 && x <= 1.0,
        }
    }
}

impl Workspace {
    fn scrolling_owners(&self) -> Vec<(isize, u32)> {
        self.containers()
            .iter()
            .flat_map(|c| c.windows())
            .map(|win| (win.hwnd, win.process_id()))
            .collect()
    }

    pub(crate) fn scrolling_for_restart(&self) -> Option<serde_json::Value> {
        let space = self.scrolling.as_ref()?;
        if !self.is_scrolling() || space.ids() != self.container_ids() {
            return None;
        }
        let Viewport { width, height } = space.viewport();
        let mut columns = Vec::with_capacity(space.len());
        let mut start = 0;
        while let Some(first) = self.containers().get(start) {
            let (given, full) = space.column_sizing(&first.id)?;
            let tiles: Vec<_> = space
                .column_of(&first.id)?
                .into_iter()
                .map(|id| {
                    let height = match space.height_given(&id) {
                        Some(TileHeight::Fixed(n)) => Some(Length::Pixels(n)),
                        Some(TileHeight::Proportion(x)) => Some(Length::Fraction(x)),
                        _ => None,
                    };
                    (id, height)
                })
                .collect();
            start += tiles.len();
            columns.push(SavedColumn {
                tiles,
                full,
                width: given.map(|w| match w {
                    ColumnWidth::Fixed(n) => Length::Pixels(n),
                    ColumnWidth::Proportion(x) => Length::Fraction(x),
                }),
            });
        }
        // Even an all-default strip can be panned: the focused column
        // alone does not distinguish the left and right half of a viewport.
        serde_json::to_value(Strip {
            width,
            height,
            active_x: space.active_x()?,
            columns,
            owners: self.scrolling_owners(),
        })
        .ok()
    }

    pub(crate) fn prune_restart_strip(
        &self,
        data: &mut serde_json::Value,
        missing: &HashSet<isize>,
    ) {
        let Ok(mut strip) = serde_json::from_value::<Strip>(data.take()) else {
            return;
        };
        let ids: HashSet<_> = self.container_ids().into_iter().collect();
        strip.owners.retain(|(h, _)| !missing.contains(h));
        strip.columns.retain_mut(|col| {
            col.tiles.retain(|(id, _)| ids.contains(id));
            !col.tiles.is_empty()
        });
        // The exact container order and all surviving PIDs are still checked on restore.
        *data = serde_json::to_value(strip).unwrap_or_default();
    }

    pub(crate) fn restore_scrolling(&mut self, data: serde_json::Value) {
        let Ok(strip) = serde_json::from_value::<Strip>(data) else {
            return;
        };
        let ids = self.container_ids();
        if !self.is_scrolling()
            || ids.is_empty()
            || !(1..=65535).contains(&strip.width)
            || !(1..=65535).contains(&strip.height)
            || ids.iter().collect::<HashSet<_>>().len() != ids.len()
            || !strip
                .columns
                .iter()
                .flat_map(|c| c.tiles.iter().map(|t| &t.0))
                .eq(ids.iter())
            || strip.owners.iter().any(|&(_, pid)| pid == 0)
            || strip.owners != self.scrolling_owners()
        {
            return;
        }
        let mut space = ScrollingSpace::new(
            scrolling_options(self.effective_layout_options()),
            Viewport {
                width: strip.width,
                height: strip.height,
            },
        );
        for col in strip.columns {
            let Some((first, _)) = col.tiles.first() else {
                return;
            };
            if col.width.as_ref().is_some_and(|w| !w.valid()) {
                return;
            }
            let width = col.width.map(|w| match w {
                Length::Pixels(n) => ColumnWidth::Fixed(n),
                Length::Fraction(x) => ColumnWidth::Proportion(x),
            });
            space.add_column(first.clone(), Some(space.len()), width, false);
            if col.full {
                space.toggle_full_width(first);
            }
            for (i, (id, _)) in col.tiles.iter().enumerate().skip(1) {
                space.restore_tile(first, id.clone(), i);
            }
            // The engine ignores height requests on a single-tile column.
            for (id, height) in &col.tiles {
                if let Some(h) = height {
                    if !h.valid() {
                        return;
                    }
                    space.set_tile_height(
                        id,
                        match *h {
                            Length::Pixels(n) => TileHeight::Fixed(n),
                            Length::Fraction(x) => TileHeight::Proportion(x),
                        },
                    );
                }
            }
        }
        space.reconcile(&ids, self.focused_container().map(|c| &c.id));
        if let Some(x) = space.active_x()
            && (0.0..strip.width as f64).contains(&strip.active_x)
        {
            space.pan_within_view(strip.active_x - x);
        }
        self.scrolling = Some(space);
    }
}
