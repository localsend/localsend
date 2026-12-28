//! Filename sanitization for untrusted, peer-supplied file names.

use unicode_normalization::UnicodeNormalization;

/// Characters that are illegal on Windows and FAT volumes.
const ILLEGAL_WINDOWS_CHARS: &[char] = &['<', '>', ':', '"', '/', '\\', '|', '?', '*'];

/// Characters that are illegal on HFS/APFS. `:` is the classic Mac path
/// separator and still shows up as `/` in Finder.
const ILLEGAL_HFS_CHARS: &[char] = &['/', ':'];

/// Characters that are illegal on POSIX filesystems.
const ILLEGAL_POSIX_CHARS: &[char] = &['/'];

/// Device names Windows reserves regardless of extension.
const RESERVED_WINDOWS_NAMES: &[&str] = &[
    "con", "prn", "aux", "nul", "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8",
    "com9", "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9",
];

/// Maximum file name length: 255 UTF-8 bytes on ext4 and APFS, 255 UTF-16
/// code units on NTFS (see [`Rules::name_len`]).
const MAX_LEN: usize = 255;

/// Longest extension (with its `.`, in the rules' units) that truncation keeps
/// at the end of a long name, so `.mp4` survives instead of being cut off.
const MAX_EXT_LEN: usize = 10;

/// The naming rules to apply, selected by target filesystem rather than by OS
/// so that callers can sanitize for a destination that is not the local one
/// (a SAF tree on external FAT storage, for instance).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Rules {
    /// NTFS: illegal characters, reserved device names, no trailing `.` or ` `.
    Windows,
    /// HFS+/APFS: `/` and `:`.
    Hfs,
    /// FAT/exFAT, the common case for Android external storage: the Windows
    /// character set without the reserved names.
    Fat,
    /// POSIX: `/` and NUL only.
    Posix,
    /// The intersection of all of the above. Use when the destination
    /// filesystem is unknown or the file may be copied between platforms.
    Universal,
}

impl Rules {
    /// The rules for the platform this binary was compiled for.
    pub const fn current() -> Self {
        if cfg!(target_os = "windows") {
            Self::Windows
        } else if cfg!(any(target_os = "macos", target_os = "ios")) {
            Self::Hfs
        } else if cfg!(target_os = "android") {
            Self::Fat
        } else if cfg!(unix) {
            Self::Posix
        } else {
            Self::Universal
        }
    }

    fn illegal_chars(self) -> &'static [char] {
        match self {
            Self::Windows | Self::Fat => ILLEGAL_WINDOWS_CHARS,
            Self::Hfs => ILLEGAL_HFS_CHARS,
            Self::Posix => ILLEGAL_POSIX_CHARS,
            // `Universal` is handled by combining the sets, see `is_illegal_char`.
            Self::Universal => &[],
        }
    }

    fn is_illegal_char(self, c: char) -> bool {
        if c.is_control() {
            return true;
        }
        match self {
            Self::Universal => ILLEGAL_WINDOWS_CHARS.contains(&c) || ILLEGAL_HFS_CHARS.contains(&c),
            _ => self.illegal_chars().contains(&c),
        }
    }

    /// Whether reserved device names and trailing `.`/` ` matter.
    fn is_windows_like(self) -> bool {
        matches!(self, Self::Windows | Self::Universal)
    }

    /// The length of `c` in the unit the filesystem limits names by: UTF-16
    /// code units on NTFS, UTF-8 bytes elsewhere. `Fat` counts bytes too:
    /// Android selects it for all storage, and internal storage (ext4, f2fs)
    /// limits names to 255 bytes. Bytes are never fewer than UTF-16 code units,
    /// so a name within the byte limit also fits FAT/exFAT, as with `Universal`.
    fn char_len(self, c: char) -> usize {
        match self {
            Self::Windows => c.len_utf16(),
            Self::Fat | Self::Hfs | Self::Posix | Self::Universal => c.len_utf8(),
        }
    }

    /// The length of `name` in the unit of [`Rules::char_len`].
    fn name_len(self, name: &str) -> usize {
        name.chars().map(|c| self.char_len(c)).sum()
    }
}

/// Options for [`sanitize_with`].
#[derive(Debug, Clone, Copy)]
pub struct Options<'a> {
    /// Substituted for each illegal character.
    pub replacement: &'a str,
    /// Used when sanitization leaves the name empty.
    pub placeholder: &'a str,
}

impl Default for Options<'_> {
    fn default() -> Self {
        Self {
            replacement: "_",
            placeholder: "untitled",
        }
    }
}

/// Rewrites `name` into a file name that is legal under `rules`, using the
/// default [`Options`].
///
/// `name` must already be a single path segment; this does not split paths and
/// will replace any separator it finds. Callers holding a peer-supplied path
/// should take the last segment first — see [`sanitize_path`].
pub fn sanitize(name: &str, rules: Rules) -> String {
    sanitize_with(name, rules, &Options::default())
}

/// Adds a collision counter to an already sanitized component. Count the
/// suffix first so truncation can never remove it and repeat a candidate.
pub fn with_counter(name: &str, counter: u64, rules: Rules) -> String {
    let suffix = format!(" ({counter})");
    let budget = MAX_LEN - suffix.len(); // ASCII in both length units
    let (stem, ext) = match name.rfind('.') {
        Some(dot) if dot > 0 && rules.name_len(&name[dot..]) < budget => name.split_at(dot),
        _ => (name, ""),
    };
    let end = prefix_end(stem, budget - rules.name_len(ext), rules);
    format!("{}{suffix}{ext}", &stem[..end])
}

/// Normalizes `name` to Unicode NFC without any other rewriting.
///
/// macOS (HFS+/APFS) emits NFD; Windows and most Linux desktops expect NFC.
/// Without this, Korean jamo and accented Latin characters arrive decomposed.
pub fn normalize(name: &str) -> String {
    name.nfc().collect()
}

/// [`sanitize`] with explicit replacement and placeholder strings.
pub fn sanitize_with(name: &str, rules: Rules, options: &Options) -> String {
    let normalized = normalize(name);
    let mut result = String::with_capacity(normalized.len());
    for c in normalized.chars() {
        if rules.is_illegal_char(c) {
            result.push_str(options.replacement);
        } else {
            result.push(c);
        }
    }

    if rules.is_windows_like() {
        collapse_trailing_run(&mut result, options.replacement);

        if let Some(reserved) = reserved_prefix(&result) {
            result = format!("{}{}", options.replacement, &result[reserved.len()..]);
        }
    }

    truncate_name(&mut result, rules);

    if rules.is_windows_like() {
        // Truncation can cut right after a `.` or ` `, leaving a trailing run
        // that did not exist before the cut.
        collapse_trailing_run(&mut result, options.replacement);
        truncate_name(&mut result, rules);
    }

    if result.is_empty() || is_relative(&result) {
        result = options.placeholder.to_string();
        truncate_name(&mut result, rules);
    }

    result
}

/// Replaces a trailing run of `.`/` ` with a single `replacement`.
fn collapse_trailing_run(result: &mut String, replacement: &str) {
    let trimmed_len = result.trim_end_matches(['.', ' ']).len();
    if trimmed_len != result.len() {
        result.truncate(trimmed_len);
        result.push_str(replacement);
    }
}

/// Whether `name` is already legal under `rules`, i.e. whether [`sanitize`]
/// would leave it untouched apart from NFC normalization. Suitable for
/// validating user input before it is written.
///
/// Decomposed input (e.g. a name pasted from macOS Finder) is legal: sanitize
/// only composes it, so it is checked in its composed form.
pub fn is_valid(name: &str, rules: Rules) -> bool {
    let normalized = normalize(name);
    let name = normalized.as_str();

    if name.is_empty() || rules.name_len(name) > MAX_LEN || is_relative(name) {
        return false;
    }

    if name.chars().any(|c| rules.is_illegal_char(c)) {
        return false;
    }

    if rules.is_windows_like()
        && (name.ends_with('.') || name.ends_with(' ') || reserved_prefix(name).is_some())
    {
        return false;
    }

    true
}

/// Sanitizes a peer-supplied *path* — a name that may carry directory
/// components, as protocol v2 allows for folder transfers — into a single
/// legal file name.
///
/// Only the last segment survives, so `../../etc/passwd` becomes `passwd`:
/// this collapses the path rather than preserving the directory structure.
pub fn sanitize_path(path: &str, rules: Rules) -> String {
    let last = path
        .rsplit(['/', '\\'])
        .find(|segment| !segment.is_empty() && !is_relative(segment))
        .unwrap_or("");

    sanitize(last, rules)
}

/// Returns the reserved device name `name` starts with, if its stem (the part
/// before the first `.`) is reserved.
fn reserved_prefix(name: &str) -> Option<&'static str> {
    let stem = name.split('.').next().unwrap_or(name);
    RESERVED_WINDOWS_NAMES
        .iter()
        .copied()
        .find(|reserved| stem.eq_ignore_ascii_case(reserved))
}

fn is_relative(name: &str) -> bool {
    name == "." || name == ".."
}

/// Truncates in place to at most [`MAX_LEN`] in the units of `rules`, cutting
/// on a character boundary. A short extension (see [`MAX_EXT_LEN`]) is kept
/// and the part before it is cut instead.
fn truncate_name(value: &mut String, rules: Rules) {
    if rules.name_len(value) <= MAX_LEN {
        return;
    }

    if let Some(dot) = value.rfind('.').filter(|&dot| dot > 0) {
        let ext_len = rules.name_len(&value[dot..]);
        if ext_len <= MAX_EXT_LEN {
            let stem_end = prefix_end(&value[..dot], MAX_LEN - ext_len, rules);
            value.replace_range(stem_end..dot, "");
            return;
        }
    }

    let end = prefix_end(value, MAX_LEN, rules);
    value.truncate(end);
}

/// The end (a byte index on a character boundary) of the longest prefix of
/// `value` that is at most `max` long in the units of `rules`.
fn prefix_end(value: &str, max: usize, rules: Rules) -> usize {
    let mut len = 0;
    for (i, c) in value.char_indices() {
        len += rules.char_len(c);
        if len > max {
            return i;
        }
    }
    value.len()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn counters_fit_the_destination_limit() {
        let name = format!("{}.mp4", "あ".repeat(251));
        for (counter, keep) in [(2, 247), (10, 246)] {
            assert_eq!(
                with_counter(&name, counter, Rules::Windows),
                format!("{} ({counter}).mp4", "あ".repeat(keep))
            );
        }
        let name = format!("{}.mp4", "😀".repeat(62));
        assert_eq!(
            with_counter(&name, 2, Rules::Posix),
            format!("{} (2).mp4", "😀".repeat(61))
        );
        let name = format!("a.{}", "x".repeat(253));
        let next = with_counter(&name, 2, Rules::Windows);
        assert!(next.ends_with(" (2)"));
        assert!(is_valid(&next, Rules::Windows));
    }

    #[test]
    fn test_replaces_illegal_characters() {
        assert_eq!(
            sanitize("a<b>c:d\"e/f\\g|h?i*j", Rules::Windows),
            "a_b_c_d_e_f_g_h_i_j"
        );
        assert_eq!(sanitize("a/b:c", Rules::Hfs), "a_b_c");
        assert_eq!(sanitize("a/b:c", Rules::Posix), "a_b:c");
        assert_eq!(sanitize("a\u{0}b\u{7f}c", Rules::Posix), "a_b_c");
    }

    #[test]
    fn test_keeps_legal_names() {
        for rules in [
            Rules::Windows,
            Rules::Hfs,
            Rules::Fat,
            Rules::Posix,
            Rules::Universal,
        ] {
            assert_eq!(
                sanitize("holiday photo (1).jpg", rules),
                "holiday photo (1).jpg"
            );
            assert_eq!(sanitize("Ünïcödé — 文件.txt", rules), "Ünïcödé — 文件.txt");
        }
    }

    #[test]
    fn test_windows_trailing_characters() {
        assert_eq!(sanitize("report.", Rules::Windows), "report_");
        assert_eq!(sanitize("report...  ", Rules::Windows), "report_");
        assert_eq!(sanitize("report.", Rules::Posix), "report.");
        assert_eq!(sanitize("report.", Rules::Fat), "report.");
    }

    #[test]
    fn test_reserved_windows_names() {
        assert_eq!(sanitize("con", Rules::Windows), "_");
        assert_eq!(sanitize("NUL.txt", Rules::Windows), "_.txt");
        assert_eq!(sanitize("com9.tar.gz", Rules::Windows), "_.tar.gz");
        // Only the exact stem is reserved.
        assert_eq!(sanitize("console.txt", Rules::Windows), "console.txt");
        assert_eq!(sanitize("com10.txt", Rules::Windows), "com10.txt");
        // FAT has no reserved names.
        assert_eq!(sanitize("con", Rules::Fat), "con");
    }

    #[test]
    fn test_placeholder() {
        assert_eq!(sanitize("", Rules::Posix), "untitled");
        assert_eq!(sanitize(".", Rules::Posix), "untitled");
        assert_eq!(sanitize("..", Rules::Posix), "untitled");
        assert_eq!(sanitize("///", Rules::Posix), "___");

        let options = Options {
            replacement: "",
            placeholder: "unnamed",
        };
        assert_eq!(sanitize_with("///", Rules::Posix, &options), "unnamed");
        assert_eq!(sanitize_with("a/b", Rules::Posix, &options), "ab");
    }

    #[test]
    fn test_truncates_on_char_boundary() {
        let long = "ä".repeat(200); // 400 bytes
        let sanitized = sanitize(&long, Rules::Posix);
        assert_eq!(sanitized.len(), MAX_LEN - 1); // 254: 127 × 2 bytes
        assert!(sanitized.chars().all(|c| c == 'ä'));
    }

    /// The name from issue #3536: 116 characters but 314 UTF-8 bytes. NTFS
    /// limits names to 255 UTF-16 code units, so it is legal there as is; on
    /// a byte-limited filesystem the cut keeps the extension. `Fat` is
    /// byte-limited because Android also uses it for ext4/f2fs storage.
    #[test]
    fn test_long_names_by_the_filesystem_limit() {
        let name = "土曜のあさはほめるちゃん 20260926 ＃124「関西のいま気になるエリアのええところ“ほめるポイント＝ほめポ”を見つけながら、ぶらりするほっこりトークがたっぷりのほめぶら番組！今回は、“グラングリーン大阪”をぶらり！」.mp4";
        assert_eq!(name.len(), 314);
        assert_eq!(sanitize(name, Rules::Windows), name);
        assert!(is_valid(name, Rules::Windows));
        for rules in [Rules::Fat, Rules::Hfs, Rules::Posix, Rules::Universal] {
            let sanitized = sanitize(name, rules);
            assert!(sanitized.len() <= MAX_LEN, "{rules:?}");
            assert!(
                sanitized.ends_with("番組！今.mp4"),
                "{rules:?}: {sanitized}"
            );
            assert!(name.starts_with(sanitized.trim_end_matches(".mp4")));
            assert!(!is_valid(name, rules), "{rules:?}");
        }

        // Characters outside the BMP are two UTF-16 code units each.
        let emoji = format!("{}.jpg", "😀".repeat(200));
        let sanitized = sanitize(&emoji, Rules::Windows);
        assert_eq!(sanitized, format!("{}.jpg", "😀".repeat(125)));
        assert_eq!(sanitized.encode_utf16().count(), 254);
    }

    #[test]
    fn test_truncation_keeps_a_short_extension() {
        let long = format!("{}.jpeg", "a".repeat(300));
        assert_eq!(
            sanitize(&long, Rules::Posix),
            format!("{}.jpeg", "a".repeat(250))
        );

        // A long "extension" is not one: the name is cut at the end.
        let dotted = format!("{}.{}", "a".repeat(250), "b".repeat(20));
        assert_eq!(
            sanitize(&dotted, Rules::Posix),
            format!("{}.{}", "a".repeat(250), "b".repeat(4))
        );

        // A leading dot is a hidden file's name, not an extension.
        let hidden = format!(".{}", "a".repeat(300));
        assert_eq!(sanitize(&hidden, Rules::Posix).len(), MAX_LEN);
    }

    /// Truncation must not leave a trailing `.` or ` ` behind on Windows-like
    /// rules — the cut can land right after one.
    #[test]
    fn test_truncation_does_not_expose_trailing_run() {
        let dot = format!("{}.{}", "a".repeat(254), "b".repeat(10));
        let sanitized = sanitize(&dot, Rules::Windows);
        assert_eq!(sanitized, format!("{}_", "a".repeat(254)));
        assert!(is_valid(&sanitized, Rules::Windows));

        let space = format!("{} {}", "a".repeat(254), "b".repeat(10));
        assert_eq!(
            sanitize(&space, Rules::Windows),
            format!("{}_", "a".repeat(254))
        );

        // POSIX allows trailing dots, so the cut stays as-is there.
        assert_eq!(
            sanitize(&dot, Rules::Posix),
            format!("{}.", "a".repeat(254))
        );
    }

    #[test]
    fn test_sanitize_path_collapses_directories() {
        assert_eq!(sanitize_path("../../etc/passwd", Rules::Posix), "passwd");
        assert_eq!(sanitize_path("a/b/c.txt", Rules::Posix), "c.txt");
        assert_eq!(
            sanitize_path("C:\\Windows\\evil.exe", Rules::Windows),
            "evil.exe"
        );
        assert_eq!(sanitize_path("dir/", Rules::Posix), "dir");
        assert_eq!(sanitize_path("..", Rules::Posix), "untitled");
        assert_eq!(sanitize_path("/", Rules::Posix), "untitled");
    }

    #[test]
    fn test_is_valid() {
        assert!(is_valid("photo.jpg", Rules::Windows));
        assert!(!is_valid("", Rules::Windows));
        assert!(!is_valid("a:b", Rules::Windows));
        assert!(!is_valid("a:b", Rules::Hfs));
        assert!(is_valid("a:b", Rules::Posix));
        assert!(!is_valid("con.txt", Rules::Windows));
        assert!(is_valid("con.txt", Rules::Posix));
        assert!(!is_valid("trailing.", Rules::Windows));
        assert!(!is_valid("..", Rules::Posix));
        assert!(!is_valid(&"a".repeat(256), Rules::Posix));
        assert!(is_valid(&"a".repeat(255), Rules::Posix));
    }

    /// NFD names (e.g. Korean jamo from macOS) are normalized to NFC so they
    /// display correctly on Windows and Linux.
    #[test]
    fn test_nfc_normalization() {
        // Korean "오삐한테" in NFD (decomposed jamo)
        let nfd = "\u{110B}\u{1169}\u{1108}\u{1175}\u{1112}\u{1161}\u{11AB}\u{1110}\u{1166}";
        // Same string in NFC (precomposed syllables)
        let nfc = "오삐한테";
        assert_ne!(nfd, nfc);

        for rules in [
            Rules::Windows,
            Rules::Hfs,
            Rules::Fat,
            Rules::Posix,
            Rules::Universal,
        ] {
            assert_eq!(
                sanitize(nfd, rules),
                nfc,
                "NFD not normalized for {rules:?}"
            );
            assert!(is_valid(nfc, rules), "NFC should be valid for {rules:?}");
            assert!(is_valid(nfd, rules), "NFD should be valid for {rules:?}");
        }

        // Latin with combining accent: e + combining acute → é
        let nfd_latin = "re\u{0301}sume\u{0301}.txt";
        let nfc_latin = "résumé.txt";
        assert_eq!(sanitize(nfd_latin, Rules::Posix), nfc_latin);

        // normalize only composes; it must not rewrite separators or illegal characters.
        assert_eq!(
            normalize(&format!("dir/{nfd}:.txt")),
            format!("dir/{nfc}:.txt")
        );
    }

    /// `is_valid` must agree with `sanitize` (up to NFC normalization) —
    /// otherwise a name the UI accepts still gets rewritten on save, or vice
    /// versa.
    #[test]
    fn test_is_valid_matches_sanitize() {
        let names = [
            "photo.jpg",
            "",
            ".",
            "..",
            "a:b",
            "a/b",
            "a\\b",
            "a\u{0}b",
            "a\u{1f}b",
            "con",
            "con.txt",
            "console",
            "lpt9.tar.gz",
            "trailing.",
            "trailing ",
            "trailing...",
            " leading",
            "Ünïcödé.txt",
            "文件.txt",
            &"a".repeat(255),
            &"a".repeat(256),
            // NFD: "오삐한테" as jamo, and "résumé" with combining accents.
            "\u{110B}\u{1169}\u{1108}\u{1175}\u{1112}\u{1161}\u{11AB}\u{1110}\u{1166}.txt",
            "re\u{0301}sume\u{0301}.txt",
            "a\u{0301}:b",
            "con\u{0301}",
            // Over the limit in NFD (720 bytes) but not in NFC (240 bytes).
            &"\u{1112}\u{1161}\u{11AB}".repeat(80),
            // Over the limit even in NFC (400 bytes).
            &"e\u{0301}".repeat(200),
        ];

        for rules in [
            Rules::Windows,
            Rules::Hfs,
            Rules::Fat,
            Rules::Posix,
            Rules::Universal,
        ] {
            for name in names {
                assert_eq!(
                    is_valid(name, rules),
                    sanitize(name, rules) == normalize(name),
                    "mismatch for {name:?} under {rules:?}"
                );
            }
        }
    }
}
