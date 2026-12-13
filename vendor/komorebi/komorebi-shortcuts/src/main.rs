#![windows_subsystem = "windows"]

use eframe::egui::{self, TextStyle, ViewportBuilder};
use std::path::PathBuf;
use whkd_core::Whkdrc;

#[derive(Default)]
struct Quicklook {
    whkdrc: Option<Whkdrc>,
    filter: String,
}

impl Quicklook {
    fn new(cc: &eframe::CreationContext<'_>) -> Self {
        cc.egui_ctx.all_styles_mut(|style| {
            for kind in [TextStyle::Body, TextStyle::Button] {
                if let Some(font) = style.text_styles.get_mut(&kind) {
                    font.size = 18.0;
                }
            }
            style.spacing.interact_size.y = 30.0;
        });
        let mut home = std::env::var("WHKD_CONFIG_HOME").map_or_else(
            |_| {
                dirs::home_dir()
                    .expect("no home directory found")
                    .join(".config")
            },
            |home_path| {
                let home = PathBuf::from(&home_path);

                if home.as_path().is_dir() {
                    home
                } else {
                    panic!(
                        "$Env:WHKD_CONFIG_HOME is set to '{home_path}', which is not a valid directory",
                    );
                }
            },
        );
        home.push("whkdrc");

        Self {
            whkdrc: whkd_parser::load(&home).ok(),
            filter: String::new(),
        }
    }
}

// Keep the command visible even when the launcher lives under a long path.
// Only shorten known executable calls. Keep the full text for hover and search.
fn display_command(command: &str) -> &str {
    let Some((path, args)) = command.strip_prefix("& '").and_then(|s| s.split_once("'")) else {
        return command;
    };
    let args = args.trim();
    match path.rsplit(['/', '\\']).next().unwrap_or("") {
        "komorebic-no-console.exe" if !args.is_empty() => args,
        "FocusScrollingColumn.ps1" => match args {
            "-Direction left" => "focus left",
            "-Direction right" => "focus right",
            _ => command,
        },
        "komorebi-remember-float.exe" => "toggle float and remember",
        "komorebi-empty-workspace.exe" => match args {
            "focus" => "focus empty workspace",
            "move" => "move to empty workspace",
            _ => command,
        },
        _ => command,
    }
}

impl eframe::App for Quicklook {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        egui::CentralPanel::default()
            .frame(egui::Frame::central_panel(&ctx.style()).inner_margin(18))
            .show(ctx, |ui| {
                let Some(config) = &self.whkdrc else {
                    ui.label("Could not load whkdrc");
                    return;
                };
                ui.horizontal(|ui| {
                    ui.label("Filter");
                    ui.add(
                        egui::TextEdit::singleline(&mut self.filter)
                            .desired_width(ui.available_width())
                            .hint_text("Filter by shortcut or command..."),
                    );
                });
                ui.add_space(10.0);
                let query = self.filter.to_lowercase();
                egui::ScrollArea::vertical().show(ui, |ui| {
                    let width = ui.available_width();
                    egui::Grid::new("grid")
                        .num_columns(2)
                        .striped(true)
                        .spacing([28.0, 8.0])
                        .min_col_width((width * 0.33).min(370.0))
                        .max_col_width((width - 28.0).max(120.0) * 0.60)
                        .show(ui, |ui| {
                            for binding in &config.bindings {
                                let keys = binding.keys.join(" + ");
                                let raw = binding.command.as_str();
                                let label = if raw.contains("ReloadHotkeys") {
                                    "reload hotkeys"
                                } else if raw.ends_with(" toggle-shortcuts") {
                                    "toggle shortcuts"
                                } else {
                                    display_command(raw)
                                };
                                if query.is_empty()
                                    || [keys.as_str(), label, raw]
                                        .iter()
                                        .any(|v| v.to_lowercase().contains(&query))
                                {
                                    ui.label(keys);
                                    ui.add(egui::Label::new(label).truncate())
                                        .on_hover_text(raw);
                                    ui.end_row();
                                }
                            }
                        });
                });
            });
    }
}

fn main() {
    let viewport_builder = ViewportBuilder::default()
        .with_inner_size([1120.0, 760.0])
        .with_resizable(true)
        .with_decorations(false);

    let native_options = eframe::NativeOptions {
        viewport: viewport_builder,
        centered: true,
        ..Default::default()
    };

    eframe::run_native(
        "komorebi-shortcuts",
        native_options,
        Box::new(|cc| Ok(Box::new(Quicklook::new(cc)))),
    )
    .unwrap();
}
