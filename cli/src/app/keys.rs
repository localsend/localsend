//! Decoding raw key presses into semantic [Intent]s, so the handlers act on
//! what the user meant and the chord bookkeeping stays out of them.

use super::receive::Answer;
use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};

/// A semantic action decoded from a key press.
#[derive(Debug, PartialEq)]
pub(super) enum Intent {
    /// Ctrl+C: cancel the open overlay, the pending request, or the active
    /// transfers, or quit when idle.
    Cancel,

    /// While an overlay is open, it consumes every key.
    Overlay(KeyEvent),

    /// W+S: toggle "share via link".
    ToggleWebShare,

    /// W+R: toggle "receive via link".
    ToggleWebReceive,

    /// Y/N/P: answer the pending transfer request.
    Answer(Answer),

    /// D: open the device list overlay.
    OpenDeviceList,

    /// 1-9: send files to the device on that hotkey slot.
    PickDevice(u8),

    /// T+1-9: write a text message to the device on that hotkey slot.
    ComposeText(u8),
}

/// The first key of a two-key chord.
#[derive(Clone, Copy)]
enum Chord {
    /// `W`, followed by `S` or `R`.
    Web,

    /// `T`, followed by a device slot.
    Text,
}

/// Decodes key presses into [Intent]s, tracking the first half of the
/// W+S / W+R / T+1-9 chords across presses.
pub(super) struct KeyDecoder {
    /// The chord the previously pressed key started.
    chord: Option<Chord>,
}

impl KeyDecoder {
    pub(super) fn new() -> Self {
        Self { chord: None }
    }

    /// Decodes a key press; keys without a meaning decode to `None`.
    pub(super) fn decode(&mut self, key: KeyEvent, overlay_open: bool) -> Option<Intent> {
        if key.code == KeyCode::Char('c') && key.modifiers.contains(KeyModifiers::CONTROL) {
            self.chord = None;
            return Some(Intent::Cancel);
        }
        if overlay_open {
            return Some(Intent::Overlay(key));
        }
        let KeyCode::Char(c) = key.code else {
            self.chord = None;
            return None;
        };
        if !key.modifiers.difference(KeyModifiers::SHIFT).is_empty() {
            self.chord = None;
            return None;
        }
        match (self.chord.take(), c.to_ascii_lowercase()) {
            (Some(Chord::Web), 's') => Some(Intent::ToggleWebShare),
            (Some(Chord::Web), 'r') => Some(Intent::ToggleWebReceive),
            (Some(Chord::Text), '1'..='9') => Some(Intent::ComposeText(c as u8 - b'0')),
            (_, 'w') => {
                self.chord = Some(Chord::Web);
                None
            }
            (_, 't') => {
                self.chord = Some(Chord::Text);
                None
            }
            (_, 'y') => Some(Intent::Answer(Answer::Accept)),
            (_, 'n') => Some(Intent::Answer(Answer::Decline)),
            (_, 'p') => Some(Intent::Answer(Answer::AcceptAndPair)),
            (_, 'd') => Some(Intent::OpenDeviceList),
            (_, '1'..='9') => Some(Intent::PickDevice(c as u8 - b'0')),
            _ => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{Intent, KeyDecoder};
    use crate::app::receive::Answer;
    use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};

    fn char_key(c: char) -> KeyEvent {
        KeyEvent::new(KeyCode::Char(c), KeyModifiers::NONE)
    }

    #[test]
    fn decodes_the_web_chords() {
        let mut decoder = KeyDecoder::new();

        assert_eq!(decoder.decode(char_key('w'), false), None);
        assert_eq!(
            decoder.decode(char_key('s'), false),
            Some(Intent::ToggleWebShare)
        );

        assert_eq!(decoder.decode(char_key('w'), false), None);
        assert_eq!(
            decoder.decode(char_key('r'), false),
            Some(Intent::ToggleWebReceive)
        );
    }

    #[test]
    fn any_other_key_ends_the_chord() {
        let mut decoder = KeyDecoder::new();

        assert_eq!(decoder.decode(char_key('w'), false), None);
        assert_eq!(
            decoder.decode(char_key('y'), false),
            Some(Intent::Answer(Answer::Accept))
        );
        // The chord was consumed: a plain S means nothing.
        assert_eq!(decoder.decode(char_key('s'), false), None);
    }

    #[test]
    fn non_character_keys_end_the_web_chords() {
        for code in [
            KeyCode::Up,
            KeyCode::Enter,
            KeyCode::Esc,
            KeyCode::Backspace,
        ] {
            for suffix in ['s', 'r'] {
                let mut decoder = KeyDecoder::new();

                assert_eq!(decoder.decode(char_key('w'), false), None);
                assert_eq!(
                    decoder.decode(KeyEvent::new(code, KeyModifiers::NONE), false),
                    None
                );
                assert_eq!(decoder.decode(char_key(suffix), false), None);
            }
        }
    }

    #[test]
    fn ctrl_c_cancels_and_resets_the_chord() {
        let mut decoder = KeyDecoder::new();
        let ctrl_c = KeyEvent::new(KeyCode::Char('c'), KeyModifiers::CONTROL);

        assert_eq!(decoder.decode(char_key('w'), false), None);
        assert_eq!(decoder.decode(ctrl_c, false), Some(Intent::Cancel));
        assert_eq!(decoder.decode(char_key('s'), false), None);
    }

    #[test]
    fn an_open_overlay_consumes_every_key_except_ctrl_c() {
        let mut decoder = KeyDecoder::new();
        let ctrl_c = KeyEvent::new(KeyCode::Char('c'), KeyModifiers::CONTROL);

        assert_eq!(
            decoder.decode(char_key('d'), true),
            Some(Intent::Overlay(char_key('d')))
        );
        assert_eq!(decoder.decode(ctrl_c, true), Some(Intent::Cancel));
    }

    #[test]
    fn decodes_the_text_chord() {
        let mut decoder = KeyDecoder::new();

        assert_eq!(decoder.decode(char_key('t'), false), None);
        assert_eq!(
            decoder.decode(char_key('3'), false),
            Some(Intent::ComposeText(3))
        );
        // The chord was consumed: a plain digit picks files again.
        assert_eq!(
            decoder.decode(char_key('3'), false),
            Some(Intent::PickDevice(3))
        );

        assert_eq!(decoder.decode(char_key('T'), false), None);
        assert_eq!(
            decoder.decode(char_key('9'), false),
            Some(Intent::ComposeText(9))
        );

        let shift_t = KeyEvent::new(KeyCode::Char('T'), KeyModifiers::SHIFT);
        assert_eq!(decoder.decode(shift_t, false), None);
        assert_eq!(
            decoder.decode(char_key('1'), false),
            Some(Intent::ComposeText(1))
        );
    }

    #[test]
    fn modified_keys_do_not_activate_shortcuts() {
        let mut decoder = KeyDecoder::new();
        let ctrl_t = KeyEvent::new(KeyCode::Char('t'), KeyModifiers::CONTROL);
        let ctrl_d = KeyEvent::new(KeyCode::Char('d'), KeyModifiers::CONTROL);
        let alt_1 = KeyEvent::new(KeyCode::Char('1'), KeyModifiers::ALT);

        // Ctrl+T must not start the text chord, so a following 1 picks files.
        assert_eq!(decoder.decode(ctrl_t, false), None);
        assert_eq!(
            decoder.decode(char_key('1'), false),
            Some(Intent::PickDevice(1))
        );

        assert_eq!(decoder.decode(ctrl_d, false), None);
        assert_eq!(decoder.decode(alt_1, false), None);
    }

    #[test]
    fn any_other_key_ends_the_text_chord() {
        let mut decoder = KeyDecoder::new();

        assert_eq!(decoder.decode(char_key('t'), false), None);
        assert_eq!(decoder.decode(char_key('0'), false), None);
        assert_eq!(
            decoder.decode(char_key('1'), false),
            Some(Intent::PickDevice(1))
        );

        assert_eq!(decoder.decode(char_key('t'), false), None);
        assert_eq!(
            decoder.decode(KeyEvent::new(KeyCode::Esc, KeyModifiers::NONE), false),
            None
        );
        assert_eq!(
            decoder.decode(char_key('1'), false),
            Some(Intent::PickDevice(1))
        );

        // T then W: the web chord takes over.
        assert_eq!(decoder.decode(char_key('t'), false), None);
        assert_eq!(decoder.decode(char_key('w'), false), None);
        assert_eq!(
            decoder.decode(char_key('s'), false),
            Some(Intent::ToggleWebShare)
        );
    }

    #[test]
    fn decodes_the_device_slots() {
        let mut decoder = KeyDecoder::new();

        assert_eq!(
            decoder.decode(char_key('1'), false),
            Some(Intent::PickDevice(1))
        );
        assert_eq!(
            decoder.decode(char_key('9'), false),
            Some(Intent::PickDevice(9))
        );
        assert_eq!(decoder.decode(char_key('0'), false), None);
    }
}
