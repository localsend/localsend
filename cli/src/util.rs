use crossterm::terminal::{Clear, ClearType};
use crossterm::{cursor, execute};
use localsend::util::filename;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};
use unicode_width::UnicodeWidthChar;

/// Enters the alternate screen for a modal widget (the file picker or the
/// device list). The caller must suspend the log UI first and resume it
/// after [leave_alternate_screen].
pub fn enter_alternate_screen() -> anyhow::Result<()> {
    execute!(
        std::io::stdout(),
        crossterm::terminal::EnterAlternateScreen,
        cursor::Hide
    )?;
    Ok(())
}

/// Leaves the alternate screen. Must be called exactly once per enter.
///
/// Clears via crossterm, not `Terminal::clear`: the latter queries the
/// cursor position, whose response is read from the event stream but
/// the keyboard reader thread is parked in `crossterm::event::read()`,
/// so the query only ever returns after crossterm's 2s timeout.
pub fn leave_alternate_screen() {
    let _ = execute!(
        std::io::stdout(),
        Clear(ClearType::All),
        cursor::MoveTo(0, 0),
        crossterm::terminal::LeaveAlternateScreen,
        cursor::Show
    );
}

/// Clears the alternate screen without leaving it, for handing it over from
/// one modal to the next — leaving and re-entering would flash the main
/// screen in between.
pub fn clear_alternate_screen() {
    let _ = execute!(
        std::io::stdout(),
        Clear(ClearType::All),
        cursor::MoveTo(0, 0)
    );
}

pub fn format_bytes(bytes: u64) -> String {
    const UNITS: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut value = bytes as f64;
    let mut unit = 0;
    while value >= 1000.0 && unit < UNITS.len() - 1 {
        value /= 1000.0;
        unit += 1;
    }
    match unit {
        0 => format!("{bytes} B"),
        _ => format!("{value:.1} {}", UNITS[unit]),
    }
}

pub fn format_speed(bytes_per_sec: f64) -> String {
    format!("{}/s", format_bytes(bytes_per_sec.max(0.0) as u64))
}

pub fn format_duration(duration: Duration) -> String {
    let secs = duration.as_secs();
    let (h, m, s) = (secs / 3600, (secs % 3600) / 60, secs % 60);
    if h > 0 {
        format!("{h}h {m}m")
    } else if m > 0 {
        format!("{m}m {s}s")
    } else {
        format!("{s}s")
    }
}

/// The width of the terminal in columns, falling back to 120 when it cannot be
/// determined (e.g. when the output is not a terminal).
pub fn terminal_width() -> usize {
    crossterm::terminal::size()
        .map(|(w, _)| w as usize)
        .unwrap_or(120)
}

/// How many terminal columns to reserve for `c` in a line that must not wrap:
/// two for CJK and emoji, one for everything else. Combining characters count
/// as well, since the Windows console gives them a column of their own.
pub fn char_columns(c: char) -> usize {
    c.width().unwrap_or(0).max(1)
}

pub fn progress_bar(fraction: f64, width: usize) -> String {
    let filled = (fraction.clamp(0.0, 1.0) * width as f64).round() as usize;
    format!("{}{}", "#".repeat(filled), "-".repeat(width - filled))
}

/// Creates an empty file in `dir` for `file_name`, appending ` (1)`, ` (2)`, …
/// before the extension on collisions, and returns its path.
///
/// Creating the file reserves the name, so that uploads running at the same
/// time never share a path.
///
/// `file_name` comes from the sender and is untrusted: it is collapsed to its
/// final path component and sanitized for the local filesystem, so it can
/// neither escape the target directory nor carry illegal characters.
pub fn create_unique(dir: &Path, file_name: &str) -> std::io::Result<PathBuf> {
    let name = filename::sanitize_path(file_name, filename::Rules::current());
    let (stem, extension) = match name.rsplit_once('.') {
        Some((stem, extension)) if !stem.is_empty() => (stem, format!(".{extension}")),
        _ => (name.as_str(), String::new()),
    };

    let mut path = dir.join(&name);
    let mut i = 0;
    loop {
        match std::fs::File::create_new(&path) {
            Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => {
                i += 1;
                path = dir.join(format!("{stem} ({i}){extension}"));
            }
            result => return result.map(|_| path),
        }
    }
}

/// Estimates the transfer speed from cumulative byte counts, smoothed with an
/// exponential moving average.
pub struct SpeedMeter {
    last_bytes: u64,
    last_time: Instant,
    ema: f64,
}

impl SpeedMeter {
    pub fn new() -> Self {
        Self {
            last_bytes: 0,
            last_time: Instant::now(),
            ema: 0.0,
        }
    }

    pub fn update(&mut self, bytes_now: u64) -> f64 {
        let now = Instant::now();
        let dt = now.duration_since(self.last_time).as_secs_f64();
        if dt < 0.1 {
            return self.ema;
        }
        let instantaneous = bytes_now.saturating_sub(self.last_bytes) as f64 / dt;
        self.ema = match self.ema {
            0.0 => instantaneous,
            ema => ema * 0.7 + instantaneous * 0.3,
        };
        self.last_bytes = bytes_now;
        self.last_time = now;
        self.ema
    }
}

#[cfg(test)]
mod tests {
    use super::{char_columns, create_unique};
    use std::path::PathBuf;

    #[test]
    fn wide_characters_take_two_columns() {
        for (c, columns) in [
            ('a', 1),
            ('é', 1),
            ('果', 2),
            ('사', 2),
            ('🍅', 2),
            ('\u{301}', 1),
        ] {
            assert_eq!(char_columns(c), columns, "{c:?}");
        }
    }

    fn temp_dir() -> PathBuf {
        let dir = std::env::temp_dir().join(format!("localsend-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir(&dir).unwrap();
        dir
    }

    #[test]
    fn a_created_name_is_taken() {
        let dir = temp_dir();

        for (name, expected) in [
            ("a.txt", "a.txt"),
            ("a.txt", "a (1).txt"),
            ("a.txt", "a (2).txt"),
            ("folder/a.txt", "a (3).txt"),
            ("a", "a"),
            ("a", "a (1)"),
            (".a", ".a"),
            (".a", ".a (1)"),
        ] {
            assert_eq!(create_unique(&dir, name).unwrap(), dir.join(expected));
        }

        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn existing_files_and_directories_are_left_alone() {
        let dir = temp_dir();
        std::fs::write(dir.join("a.txt"), "content").unwrap();
        std::fs::create_dir(dir.join("a (1).txt")).unwrap();

        assert_eq!(create_unique(&dir, "a.txt").unwrap(), dir.join("a (2).txt"));
        assert_eq!(std::fs::read(dir.join("a.txt")).unwrap(), b"content");

        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_missing_directory_is_an_error() {
        let dir = std::env::temp_dir().join(format!("localsend-{}", uuid::Uuid::new_v4()));

        let err = create_unique(&dir, "a.txt").unwrap_err();

        assert_eq!(err.kind(), std::io::ErrorKind::NotFound);
    }
}
