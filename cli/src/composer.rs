use crate::util;
use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use ratatui::Terminal;
use ratatui::backend::CrosstermBackend;
use ratatui::layout::{Constraint, Layout};
use ratatui::text::Line;
use ratatui::widgets::{Block, Borders, Paragraph};
use std::io::Stdout;
use unicode_width::UnicodeWidthChar;

/// A modal, terminal-native editor for a text message, rendered on the
/// alternate screen while the log UI is suspended.
///
/// Enter starts a new line and Ctrl+S sends: most terminals deliver a paste
/// as a series of key presses, so a pasted line break must not send the
/// message halfway through. Esc cancels. Long lines wrap at the screen edge.
pub struct Composer {
    /// The device the message is for.
    pub fingerprint: String,
    alias: String,

    terminal: Terminal<CrosstermBackend<Stdout>>,
    text: TextBuffer,

    /// The first visible row. Kept between draws, so that the view only
    /// scrolls when the cursor would leave it.
    scroll: usize,

    /// The width rows were wrapped at in the last draw: Up and Down move
    /// through the rows of that layout.
    width: usize,

    /// Whether the buffer changed since the last draw.
    dirty: bool,
}

/// What a key press did to the composer.
pub enum ComposerOutcome {
    /// The composer stays open.
    Open,

    /// The user sent this text.
    Send(String),

    /// The user cancelled.
    Cancelled,
}

impl Composer {
    /// Enters the alternate screen and shows the composer.
    /// The caller must suspend the log UI first and resume it after [Composer::close].
    pub fn open(fingerprint: String, alias: String) -> anyhow::Result<Self> {
        util::enter_alternate_screen()?;
        match Self::show(fingerprint, alias) {
            Ok(composer) => Ok(composer),
            Err(err) => {
                util::leave_alternate_screen();
                Err(err)
            }
        }
    }

    /// Shows the composer on the blank alternate screen a previous modal left
    /// behind (see [crate::device_list::DeviceList::close_keeping_screen]);
    /// [Composer::close] leaves it as usual. When this fails, the caller must
    /// leave the alternate screen itself.
    pub fn open_on_alternate_screen(fingerprint: String, alias: String) -> anyhow::Result<Self> {
        Self::show(fingerprint, alias)
    }

    fn show(fingerprint: String, alias: String) -> anyhow::Result<Self> {
        let terminal = Terminal::new(CrosstermBackend::new(std::io::stdout()))?;
        let mut composer = Self {
            fingerprint,
            alias,
            terminal,
            text: TextBuffer::new(),
            scroll: 0,
            width: util::terminal_width(),
            dirty: false,
        };
        composer.try_draw()?;
        Ok(composer)
    }

    /// Leaves the alternate screen. Must be called exactly once.
    pub fn close(self) {
        util::leave_alternate_screen();
    }

    pub fn handle_key(&mut self, key: KeyEvent) -> ComposerOutcome {
        match key.code {
            KeyCode::Esc => return ComposerOutcome::Cancelled,
            KeyCode::Char(c)
                if c.eq_ignore_ascii_case(&'s')
                    && key.modifiers.contains(KeyModifiers::CONTROL)
                    && !key.modifiers.contains(KeyModifiers::ALT) =>
            {
                // Nothing to send: a blank message would arrive empty.
                if !self.text.is_blank() {
                    return ComposerOutcome::Send(self.text.text());
                }
            }
            _ => {
                self.text.edit(key, self.width);
                self.dirty = true;
            }
        }
        ComposerOutcome::Open
    }

    pub fn handle_paste(&mut self, text: &str) {
        self.text.paste(text);
        self.dirty = true;
    }

    pub fn draw_if_dirty(&mut self) {
        if self.dirty {
            self.draw();
        }
    }

    pub fn draw(&mut self) {
        self.dirty = false;
        let _ = self.try_draw();
    }

    fn try_draw(&mut self) -> anyhow::Result<()> {
        let Self {
            alias,
            terminal,
            text,
            scroll,
            width,
            ..
        } = self;

        let help = " Enter: new line  Ctrl+S: send  Esc: cancel";
        terminal.draw(|frame| {
            let [main_area, help_area] =
                Layout::vertical([Constraint::Fill(1), Constraint::Length(1)]).areas(frame.area());

            let block = Block::default()
                .borders(Borders::ALL)
                .title_top(" Text message ")
                .title_top(Line::from(format!(" To: {alias} ")).right_aligned());
            let text_area = block.inner(main_area);
            // One column stays free for the cursor after a full row.
            *width = usize::from(text_area.width).saturating_sub(1).max(1);
            let height = usize::from(text_area.height).max(1);

            let rows = layout(&text.lines, *width);
            let (cursor_row, cursor_column) = text.cursor_position(&rows);
            *scroll = (*scroll)
                .min(rows.len().saturating_sub(height))
                .min(cursor_row)
                .max((cursor_row + 1).saturating_sub(height));

            let lines: Vec<Line> = rows
                .iter()
                .skip(*scroll)
                .take(height)
                .map(|row| Line::raw(text.row_text(row)))
                .collect();
            frame.render_widget(Paragraph::new(lines).block(block), main_area);
            frame.set_cursor_position((
                text_area.x + cursor_column.min(*width) as u16,
                text_area.y + (cursor_row - *scroll) as u16,
            ));
            frame.render_widget(Paragraph::new(help), help_area);
        })?;
        Ok(())
    }
}

/// The text being written: its lines (without the line breaks) and a cursor
/// between two characters.
struct TextBuffer {
    /// Never empty: an empty text is one empty line.
    lines: Vec<String>,

    /// The line of the cursor.
    line: usize,

    /// The cursor position within its line, in characters (not bytes).
    column: usize,
}

/// A row on the screen: the characters `start..end` of the line `line`.
#[derive(Debug, PartialEq)]
struct Row {
    line: usize,
    start: usize,
    end: usize,
}

impl TextBuffer {
    fn new() -> Self {
        Self {
            lines: vec![String::new()],
            line: 0,
            column: 0,
        }
    }

    fn text(&self) -> String {
        self.lines.join("\n")
    }

    fn is_blank(&self) -> bool {
        self.lines.iter().all(|line| line.trim().is_empty())
    }

    /// Applies an editing key. `width` is the width rows are wrapped at, which
    /// Up and Down need to find the row above or below.
    fn edit(&mut self, key: KeyEvent, width: usize) {
        match key.code {
            KeyCode::Enter => self.insert_line_break(),
            KeyCode::Tab => self.insert('\t'),
            KeyCode::Backspace => self.backspace(),
            KeyCode::Delete => self.delete(),
            KeyCode::Left => self.move_left(),
            KeyCode::Right => self.move_right(),
            KeyCode::Up => self.move_vertically(-1, width),
            KeyCode::Down => self.move_vertically(1, width),
            KeyCode::Home => self.column = 0,
            KeyCode::End => self.column = self.line_len(),
            KeyCode::Char(c) if is_typed(key.modifiers) && !c.is_control() => self.insert(c),
            _ => {}
        }
    }

    /// Inserts pasted text as a single operation, normalizing CRLF and
    /// standalone CR line endings to LF.
    fn paste(&mut self, text: &str) {
        let mut segment = String::new();
        let mut chars = text.chars().peekable();
        while let Some(c) = chars.next() {
            match c {
                '\r' | '\n' => {
                    if c == '\r' && chars.peek() == Some(&'\n') {
                        chars.next();
                    }
                    self.insert_str(&segment);
                    segment.clear();
                    self.insert_line_break();
                }
                c if c == '\t' || !c.is_control() => segment.push(c),
                _ => {}
            }
        }
        self.insert_str(&segment);
    }

    fn insert_str(&mut self, text: &str) {
        let line = &mut self.lines[self.line];
        line.insert_str(byte_index(line, self.column), text);
        self.column += text.chars().count();
    }

    fn line_len(&self) -> usize {
        self.lines[self.line].chars().count()
    }

    fn insert(&mut self, c: char) {
        let line = &mut self.lines[self.line];
        line.insert(byte_index(line, self.column), c);
        self.column += 1;
    }

    fn insert_line_break(&mut self) {
        let line = &mut self.lines[self.line];
        let rest = line.split_off(byte_index(line, self.column));
        self.line += 1;
        self.lines.insert(self.line, rest);
        self.column = 0;
    }

    /// Removes the character before the cursor, joining the line with the
    /// previous one at its start.
    fn backspace(&mut self) {
        if self.column > 0 {
            self.column -= 1;
            let line = &mut self.lines[self.line];
            line.remove(byte_index(line, self.column));
        } else if self.line > 0 {
            let rest = self.lines.remove(self.line);
            self.line -= 1;
            self.column = self.line_len();
            self.lines[self.line].push_str(&rest);
        }
    }

    /// Removes the character after the cursor, joining the line with the
    /// next one at its end.
    fn delete(&mut self) {
        if self.column < self.line_len() {
            let line = &mut self.lines[self.line];
            line.remove(byte_index(line, self.column));
        } else if self.line + 1 < self.lines.len() {
            let next = self.lines.remove(self.line + 1);
            self.lines[self.line].push_str(&next);
        }
    }

    fn move_left(&mut self) {
        if self.column > 0 {
            self.column -= 1;
        } else if self.line > 0 {
            self.line -= 1;
            self.column = self.line_len();
        }
    }

    fn move_right(&mut self) {
        if self.column < self.line_len() {
            self.column += 1;
        } else if self.line + 1 < self.lines.len() {
            self.line += 1;
            self.column = 0;
        }
    }

    /// Moves the cursor `delta` rows up or down, as they are wrapped at
    /// `width`, keeping its column where the target row allows.
    fn move_vertically(&mut self, delta: isize, width: usize) {
        let rows = layout(&self.lines, width);
        let (row, column) = self.cursor_position(&rows);
        let Some(target) = row.checked_add_signed(delta) else {
            return;
        };
        let Some(next) = rows.get(target) else {
            return;
        };
        let mut used = 0;
        self.line = next.line;
        self.column = next.start;
        for c in self.lines[next.line]
            .chars()
            .take(next.end)
            .skip(next.start)
        {
            used += char_width(c);
            if used > column {
                break;
            }
            self.column += 1;
        }
        // The end of a row that wraps is the start of the next one.
        let wraps = rows
            .get(target + 1)
            .is_some_and(|after| after.line == next.line);
        if wraps && self.column == next.end && next.end > next.start {
            self.column -= 1;
        }
    }

    /// The row (an index into `rows`) and the screen column of the cursor.
    fn cursor_position(&self, rows: &[Row]) -> (usize, usize) {
        // At a wrap, the cursor is at the start of the next row.
        let Some(index) = rows
            .iter()
            .rposition(|row| row.line == self.line && row.start <= self.column)
        else {
            return (0, 0);
        };
        let column = self.lines[self.line]
            .chars()
            .take(self.column)
            .skip(rows[index].start)
            .map(char_width)
            .sum();
        (index, column)
    }

    /// The characters of `row`, ready to be drawn.
    fn row_text(&self, row: &Row) -> String {
        self.lines[row.line]
            .chars()
            .take(row.end)
            .skip(row.start)
            .map(|c| match c {
                '\t' => ' ',
                c => c,
            })
            .collect()
    }
}

/// Wraps the lines into rows of at most `width` columns. Every line takes at
/// least one row.
fn layout(lines: &[String], width: usize) -> Vec<Row> {
    let width = width.max(1);
    let mut rows = Vec::new();
    for (index, line) in lines.iter().enumerate() {
        let mut start = 0;
        let mut end = 0;
        let mut used = 0;
        for c in line.chars() {
            let char_width = char_width(c);
            // A character wider than the whole row still gets a row of its own.
            if used + char_width > width && end > start {
                rows.push(Row {
                    line: index,
                    start,
                    end,
                });
                start = end;
                used = 0;
            }
            used += char_width;
            end += 1;
        }
        rows.push(Row {
            line: index,
            start,
            end,
        });
    }
    rows
}

/// Columns a character occupies. Tabs are drawn as a single space.
fn char_width(c: char) -> usize {
    match c {
        '\t' => 1,
        c => c.width().unwrap_or(0),
    }
}

/// The byte offset of the character at `column`, or the length of `line`
/// for the position after its last character.
fn byte_index(line: &str, column: usize) -> usize {
    line.char_indices()
        .nth(column)
        .map_or(line.len(), |(index, _)| index)
}

/// Whether a character key with these modifiers types its character. Ctrl
/// and Alt shortcuts do not, but AltGr does: Windows reports it as Ctrl+Alt
/// together with the character it produces (`@` on German keyboards).
fn is_typed(modifiers: KeyModifiers) -> bool {
    let modifiers = modifiers.difference(KeyModifiers::SHIFT);
    modifiers.is_empty() || modifiers == KeyModifiers::CONTROL | KeyModifiers::ALT
}

#[cfg(test)]
mod tests {
    use super::{Row, TextBuffer, layout};
    use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};

    fn key(code: KeyCode) -> KeyEvent {
        KeyEvent::new(code, KeyModifiers::NONE)
    }

    /// Types `text` key by key, as a paste arrives without bracketed paste.
    fn typed(text: &str) -> TextBuffer {
        let mut buffer = TextBuffer::new();
        for c in text.chars() {
            let code = match c {
                '\n' => KeyCode::Enter,
                '\t' => KeyCode::Tab,
                c => KeyCode::Char(c),
            };
            buffer.edit(key(code), 80);
        }
        buffer
    }

    fn row(line: usize, start: usize, end: usize) -> Row {
        Row { line, start, end }
    }

    #[test]
    fn enter_starts_a_new_line() {
        let buffer = typed("first\nsecond\n\n\tindented");

        assert_eq!(buffer.text(), "first\nsecond\n\n\tindented");
        assert_eq!((buffer.line, buffer.column), (3, 9));
    }

    #[test]
    fn enter_splits_the_line_at_the_cursor() {
        let mut buffer = typed("héllo");
        buffer.edit(key(KeyCode::Left), 80);
        buffer.edit(key(KeyCode::Left), 80);
        buffer.edit(key(KeyCode::Enter), 80);

        assert_eq!(buffer.text(), "hél\nlo");
        assert_eq!((buffer.line, buffer.column), (1, 0));
    }

    #[test]
    fn backspace_and_delete_join_lines() {
        let mut buffer = typed("ab\ncd");
        buffer.edit(key(KeyCode::Home), 80);
        buffer.edit(key(KeyCode::Backspace), 80);
        assert_eq!(buffer.text(), "abcd");
        assert_eq!((buffer.line, buffer.column), (0, 2));

        buffer.edit(key(KeyCode::Enter), 80);
        buffer.edit(key(KeyCode::Up), 80);
        buffer.edit(key(KeyCode::End), 80);
        buffer.edit(key(KeyCode::Delete), 80);
        assert_eq!(buffer.text(), "abcd");
        assert_eq!((buffer.line, buffer.column), (0, 2));
    }

    #[test]
    fn editing_handles_multibyte_characters() {
        let mut buffer = typed("añ🍅z");
        buffer.edit(key(KeyCode::Left), 80);
        buffer.edit(key(KeyCode::Backspace), 80);
        buffer.edit(key(KeyCode::Home), 80);
        buffer.edit(key(KeyCode::Delete), 80);

        assert_eq!(buffer.text(), "ñz");
    }

    #[test]
    fn shortcuts_do_not_type() {
        let mut buffer = TextBuffer::new();
        buffer.edit(KeyEvent::new(KeyCode::Char('a'), KeyModifiers::CONTROL), 80);
        buffer.edit(KeyEvent::new(KeyCode::Char('b'), KeyModifiers::ALT), 80);
        buffer.edit(KeyEvent::new(KeyCode::Char('C'), KeyModifiers::SHIFT), 80);
        // AltGr on Windows.
        buffer.edit(
            KeyEvent::new(
                KeyCode::Char('@'),
                KeyModifiers::CONTROL | KeyModifiers::ALT,
            ),
            80,
        );

        assert_eq!(buffer.text(), "C@");
    }

    #[test]
    fn whitespace_only_is_blank() {
        assert!(TextBuffer::new().is_blank());
        assert!(typed(" \n\t\n").is_blank());
        assert!(!typed("\n.").is_blank());
    }

    #[test]
    fn wraps_long_lines() {
        let lines = ["abcdefg".to_string(), String::new(), "xy".to_string()];

        assert_eq!(
            layout(&lines, 3),
            [
                row(0, 0, 3),
                row(0, 3, 6),
                row(0, 6, 7),
                row(1, 0, 0),
                row(2, 0, 2)
            ]
        );
    }

    #[test]
    fn the_cursor_follows_a_full_row() {
        let mut buffer = typed("abcdef");
        let rows = layout(&buffer.lines, 3);
        assert_eq!(rows, [row(0, 0, 3), row(0, 3, 6)]);

        // In the column kept free after the row.
        assert_eq!(buffer.cursor_position(&rows), (1, 3));
        // At a wrap, the cursor is at the start of the next row.
        buffer.column = 3;
        assert_eq!(buffer.cursor_position(&rows), (1, 0));
    }

    #[test]
    fn wide_characters_are_not_split() {
        // Each takes two columns: the third does not fit in a row of five.
        assert_eq!(
            layout(&["日本語".to_string()], 5),
            [row(0, 0, 2), row(0, 2, 3)]
        );
    }

    #[test]
    fn up_and_down_move_through_wrapped_rows() {
        // Rows: "abcd", "efgh", "xy".
        let mut buffer = typed("abcdefgh\nxy");
        buffer.line = 0;
        buffer.column = 6;

        buffer.edit(key(KeyCode::Up), 4);
        assert_eq!((buffer.line, buffer.column), (0, 2));
        buffer.edit(key(KeyCode::Up), 4);
        assert_eq!((buffer.line, buffer.column), (0, 2));

        buffer.edit(key(KeyCode::Down), 4);
        assert_eq!((buffer.line, buffer.column), (0, 6));
        buffer.edit(key(KeyCode::Down), 4);
        assert_eq!((buffer.line, buffer.column), (1, 2));
        buffer.edit(key(KeyCode::Down), 4);
        assert_eq!((buffer.line, buffer.column), (1, 2));
    }

    #[test]
    fn up_stays_on_a_wrapped_row() {
        let mut buffer = typed("abcdefgh");

        // From after "efgh" to before the last character of "abcd": after
        // it is the start of "efgh" again.
        buffer.edit(key(KeyCode::Up), 4);
        assert_eq!((buffer.line, buffer.column), (0, 3));
    }

    #[test]
    fn paste_normalizes_line_endings_and_inserts_at_cursor() {
        let mut buffer = typed("ab");
        buffer.column = 1;

        buffer.paste("1\n2\r\n3\r4\t\x07");

        assert_eq!(buffer.text(), "a1\n2\n3\n4\tb");
        assert_eq!((buffer.line, buffer.column), (3, 2));
    }

    #[test]
    fn paste_keeps_multibyte_characters_and_the_cursor_column() {
        let mut buffer = typed("äb");
        buffer.column = 1;

        buffer.paste("ö😀\nü😀");

        assert_eq!(buffer.text(), "äö😀\nü😀b");
        assert_eq!((buffer.line, buffer.column), (1, 2));
    }

    #[test]
    fn paste_handles_a_large_single_line_quickly() {
        let mut buffer = TextBuffer::new();
        let text = "x".repeat(256 * 1024);

        let start = std::time::Instant::now();
        buffer.paste(&text);

        assert!(start.elapsed() < std::time::Duration::from_secs(1));
        assert_eq!(buffer.column, text.len());
        assert_eq!(buffer.lines.len(), 1);
    }
}
