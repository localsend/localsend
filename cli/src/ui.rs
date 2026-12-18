use crate::util;
use crossterm::style::{Color, Print, Stylize};
use crossterm::terminal::{Clear, ClearType};
use crossterm::{QueueableCommand, cursor};
use std::io::{Stdout, Write, stdout};
use unicode_segmentation::UnicodeSegmentation;
use unicode_width::UnicodeWidthStr;

/// The category of a log event, shown as its colored `D` / `R` / `S` tag.
#[derive(Clone, Copy, Debug)]
pub enum Category {
    Discovery,
    Receive,
    Send,
}

impl Category {
    pub fn tag(self) -> &'static str {
        match self {
            Category::Discovery => "D",
            Category::Receive => "R",
            Category::Send => "S",
        }
    }

    fn color(self) -> Color {
        match self {
            Category::Discovery => Color::Cyan,
            Category::Receive => Color::Green,
            Category::Send => Color::Magenta,
        }
    }

    pub fn colored_tag(self) -> String {
        self.tag().with(self.color()).to_string()
    }
}

/// An append-only log (like `docker logs`) with a single in-place updated
/// status line at the bottom for transfer progress.
///
/// The terminal is in raw mode, so every line break must be `\r\n`.
pub struct Ui {
    out: Stdout,
    status: Option<String>,

    /// While suspended (the file picker owns the alternate screen), log lines
    /// are buffered and flushed on [Ui::resume].
    suspended: bool,
    buffer: Vec<String>,
}

impl Ui {
    pub fn new() -> Self {
        Self {
            out: stdout(),
            status: None,
            suspended: false,
            buffer: Vec::new(),
        }
    }

    /// Stops writing to the terminal; log lines are buffered instead. The
    /// picker draws on the alternate screen, so the main screen stays intact
    /// underneath.
    pub fn suspend(&mut self) {
        self.suspended = true;
    }

    /// Resumes terminal output and flushes the buffered log lines.
    pub fn resume(&mut self) {
        self.suspended = false;
        for line in std::mem::take(&mut self.buffer) {
            let _ = self.out.queue(Print(line));
        }
        self.redraw_status();
        let _ = self.out.flush();
    }

    /// Prints a log block: the first line is prefixed with the category tag,
    /// further lines are indented below it.
    pub fn log(&mut self, category: Category, text: &str) {
        self.print_block(Some(category), text);
    }

    /// Prints a log line that is not tied to an event category.
    pub fn log_plain(&mut self, text: &str) {
        self.print_block(None, text);
    }

    fn print_block(&mut self, category: Option<Category>, text: &str) {
        self.clear_status_line();
        for (i, line) in text.lines().enumerate() {
            let formatted = match (i, category) {
                (0, Some(category)) => format!("{} {line}\r\n", category.colored_tag()),
                (0, None) => format!("{line}\r\n"),
                (_, Some(_)) => format!("  {line}\r\n"),
                (_, None) => format!("{line}\r\n"),
            };
            match self.suspended {
                true => self.buffer.push(formatted),
                false => {
                    let _ = self.out.queue(Print(formatted));
                }
            }
        }
        self.redraw_status();
        let _ = self.out.flush();
    }

    /// Replaces the status line at the bottom, or removes it with `None`.
    pub fn set_status(&mut self, status: Option<String>) {
        if status == self.status {
            return;
        }
        self.clear_status_line();
        self.status = status;
        self.redraw_status();
        let _ = self.out.flush();
    }

    fn clear_status_line(&mut self) {
        if !self.suspended && self.status.is_some() {
            let _ = self.out.queue(cursor::MoveToColumn(0));
            let _ = self.out.queue(Clear(ClearType::CurrentLine));
        }
    }

    fn redraw_status(&mut self) {
        if self.suspended {
            return;
        }
        if let Some(status) = &self.status {
            let line = truncate_visible(status, util::terminal_width().saturating_sub(1));
            let _ = self.out.queue(Print(line));
        }
    }
}

/// A piece of a string that may contain ANSI escape sequences: either a
/// sequence, which takes no columns, or a run of visible text.
enum Segment<'a> {
    Escape(&'a str),
    Visible(&'a str),
}

/// Splits `s` into escape sequences and runs of visible text, so that
/// everything measuring or cutting a formatted string agrees on what occupies
/// a column.
///
/// A trailing escape sequence that is never terminated runs to the end of `s`.
fn segments(s: &str) -> impl Iterator<Item = Segment<'_>> {
    let mut rest = s;
    std::iter::from_fn(move || {
        if rest.is_empty() {
            return None;
        }
        let (segment, tail) = if rest.starts_with('\u{1b}') {
            // A CSI sequence like `\x1b[36m` is terminated by a letter.
            let end = rest
                .find(|c: char| c.is_ascii_alphabetic())
                .map_or(rest.len(), |i| i + 1);
            let (escape, tail) = rest.split_at(end);
            (Segment::Escape(escape), tail)
        } else {
            let end = rest.find('\u{1b}').unwrap_or(rest.len());
            let (text, tail) = rest.split_at(end);
            (Segment::Visible(text), tail)
        };
        rest = tail;
        Some(segment)
    })
}

/// Truncates to at most `max` visible columns, keeping ANSI escape sequences
/// intact (they take no columns and must not be cut in half). CJK and emoji
/// take two columns. A displayed character such as `❤️` (U+2764 U+FE0F) is
/// measured and kept or dropped as a whole, because its columns are not the
/// sum of its code points.
fn truncate_visible(s: &str, max: usize) -> String {
    let mut out = String::new();
    let mut visible = 0usize;
    'segments: for segment in segments(s) {
        match segment {
            Segment::Escape(escape) => out.push_str(escape),
            Segment::Visible(text) => {
                for grapheme in text.graphemes(true) {
                    let width = grapheme.width();
                    if visible + width > max {
                        break 'segments;
                    }
                    visible += width;
                    out.push_str(grapheme);
                }
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::truncate_visible;

    #[test]
    fn truncates_ascii_to_the_column_limit() {
        assert_eq!(truncate_visible("abcdef", 4), "abcd");
        assert_eq!(truncate_visible("abc", 4), "abc");
    }

    #[test]
    fn keeps_escape_sequences_whole() {
        assert_eq!(
            truncate_visible("\u{1b}[36mD\u{1b}[0m abcdef", 4),
            "\u{1b}[36mD\u{1b}[0m ab"
        );
    }

    #[test]
    fn counts_wide_characters_as_two_columns() {
        assert_eq!(truncate_visible("小米手机ab", 5), "小米");
        assert_eq!(truncate_visible("小米手机ab", 8), "小米手机");
        assert_eq!(truncate_visible("a🍅b", 2), "a");
    }

    #[test]
    fn counts_an_emoji_presentation_sequence_as_two_columns() {
        let heart = "\u{2764}\u{fe0f}";
        let hearts = heart.repeat(40);

        assert_eq!(truncate_visible(&hearts, 79), heart.repeat(39));
        assert_eq!(truncate_visible(&hearts, 80), hearts);
        assert_eq!(truncate_visible(heart, 1), "");
    }

    #[test]
    fn keeps_escape_sequences_around_wide_text() {
        assert_eq!(
            truncate_visible("\u{1b}[36m小米手机\u{1b}[0m", 5),
            "\u{1b}[36m小米"
        );
    }
}
