//! The status line at the bottom of the screen: one progress bar per active
//! transfer, refreshed by the tick of the main loop.

use super::{App, Overlay};
use crate::ui::Category;
use crate::util;
use std::sync::atomic::Ordering;
use std::time::Duration;

impl App {
    pub(super) fn tick(&mut self) {
        if let Overlay::Picker(picker) = &mut self.overlay {
            // Covers terminal resizes; key presses redraw on their own.
            picker.draw();
            return;
        }
        if matches!(self.overlay, Overlay::DeviceList(_)) {
            // Also picks up devices discovered while the list is open.
            let rows = self.device_rows();
            if let Overlay::DeviceList(list) = &mut self.overlay {
                list.set_rows(rows);
                list.draw();
            }
            return;
        }
        self.render_status();
    }

    pub(super) fn render_status(&mut self) {
        const SEPARATOR: &str = "  |  ";
        let mut transfers = Vec::new();
        if let Some(session) = &mut self.receive {
            let done = session.done_bytes();
            let speed = session.speed.update(done);
            transfers.push((
                Category::Receive,
                session.alias.clone(),
                done,
                session.total_bytes,
                speed,
            ));
        }
        if let Some(send) = &mut self.send {
            let done = send.sent.load(Ordering::Relaxed);
            let speed = send.speed.update(done);
            transfers.push((
                Category::Send,
                send.alias.clone(),
                done,
                send.total_bytes,
                speed,
            ));
        }
        if transfers.is_empty() {
            self.ui.set_status(None);
            return;
        }
        // Split the terminal width among the transfers so the status line
        // (mostly the flexible progress bars) spans the whole screen.
        let width = util::terminal_width();
        let part_width =
            width.saturating_sub(1 + SEPARATOR.len() * (transfers.len() - 1)) / transfers.len();
        let parts: Vec<String> = transfers
            .iter()
            .map(|(category, alias, done, total, speed)| {
                transfer_status(*category, alias, *done, *total, *speed, part_width)
            })
            .collect();
        self.ui.set_status(Some(parts.join(SEPARATOR)));
    }
}

/// Formats one transfer for the status line, sizing the progress bar so the
/// whole entry occupies `width` visible columns.
pub(super) fn transfer_status(
    category: Category,
    alias: &str,
    done: u64,
    total: u64,
    speed: f64,
    width: usize,
) -> String {
    let fraction = match total {
        0 => 1.0,
        total => done as f64 / total as f64,
    };
    let eta = match speed > 1.0 && done < total {
        true => util::format_duration(Duration::from_secs(((total - done) as f64 / speed) as u64)),
        false => "--".to_string(),
    };
    let tail = format!(
        " {} / {} [{}] [ETA: {eta}]",
        util::format_bytes(done),
        util::format_bytes(total),
        util::format_speed(speed),
    );
    // Visible columns besides the bar: "T alias [" + "]" + tail, tag = 1 column.
    let alias_width: usize = alias.chars().map(util::char_columns).sum();
    let bar_width = width
        .saturating_sub(alias_width + 5 + tail.chars().count())
        .max(10);
    format!(
        "{} {alias} [{}]{tail}",
        category.colored_tag(),
        util::progress_bar(fraction, bar_width),
    )
}

#[cfg(test)]
mod tests {
    use super::transfer_status;
    use crate::ui::Category;
    use unicode_width::UnicodeWidthStr;

    #[test]
    fn occupies_the_given_width() {
        for alias in ["Cute Tomato", "美丽的苹果", "빨간 토마토", "🍅 Tomato"] {
            let status = transfer_status(Category::Send, alias, 500, 1000, 100.0, 79);

            let visible = status.replace(&Category::Send.colored_tag(), Category::Send.tag());
            assert_eq!(visible.width(), 79, "{visible}");
        }
    }
}
