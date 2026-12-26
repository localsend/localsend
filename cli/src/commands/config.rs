//! `config`: read or change `config.toml`, so the settings survive restarts
//! instead of having to be repeated on every command line.
//!
//! Only the keys this CLI understands are accepted — anything else would be
//! rejected by the loader, which denies unknown fields.

use crate::{Args, storage};
use anyhow::Context;
use std::io::ErrorKind;
use std::path::Path;

pub struct Options {
    /// `KEY=VALUE` assignments, applied in order.
    pub set: Vec<String>,

    /// Delete the file.
    pub reset: bool,
}

/// The keys `--set` accepts, with the type they are stored as.
const KEYS: [&str; 3] = ["alias", "port", "destination"];

pub fn run(args: &Args, options: Options) -> anyhow::Result<()> {
    let dir = storage::dir();
    std::fs::create_dir_all(&dir).with_context(|| format!("Could not create {}", dir.display()))?;
    let path = storage::config::path(&dir);

    if options.reset {
        return reset(&path);
    }
    if !options.set.is_empty() {
        set(&path, &options.set)?;
    }
    show(args, &dir, &path)
}

/// Prints the file, then the settings the CLI would actually use — the flags
/// and environment variables of this invocation included.
fn show(args: &Args, dir: &Path, path: &Path) -> anyhow::Result<()> {
    let resolved = storage::config::load_with_fallback(dir, args)?;
    let contents = match std::fs::read_to_string(path) {
        Ok(contents) => contents,
        Err(err) if err.kind() == ErrorKind::NotFound => String::from("(missing; defaults apply)"),
        Err(err) => return Err(err).context(format!("Could not read {}", path.display())),
    };

    println!("Config file:  {}", path.display());
    println!("{:<13}{}", "Alias:", resolved.alias);
    println!("{:<13}{}", "Port:", resolved.port);
    println!("{:<13}{}", "Destination:", resolved.destination.display());
    println!("\n--- {} ---", path.display());
    match contents.ends_with('\n') {
        true => print!("{contents}"),
        false => println!("{contents}"),
    }
    Ok(())
}

/// Applies the `KEY=VALUE` assignments to the file, keeping the keys it
/// already holds.
fn set(path: &Path, assignments: &[String]) -> anyhow::Result<()> {
    let mut table = read_table(path)?;
    for assignment in assignments {
        let (key, value) = assignment
            .split_once('=')
            .with_context(|| format!("Expected KEY=VALUE, got {assignment:?}"))?;
        // The key and the typed values are trimmed; a destination is a path
        // and is kept as it was written, spaces included.
        let key = key.trim();
        let stored = store_value(key, value)?;
        table.insert(key.to_string(), stored);
        println!("{key} = {}", value.trim());
    }
    write_table(path, &table)
}

fn read_table(path: &Path) -> anyhow::Result<toml::Table> {
    match std::fs::read_to_string(path) {
        Ok(contents) if contents.trim().is_empty() => Ok(toml::Table::new()),
        Ok(contents) => toml::from_str(&contents)
            .with_context(|| format!("Invalid config file: {}", path.display())),
        Err(err) if err.kind() == ErrorKind::NotFound => Ok(toml::Table::new()),
        Err(err) => Err(err).context(format!("Could not read {}", path.display())),
    }
}

fn store_value(key: &str, value: &str) -> anyhow::Result<toml::Value> {
    let trimmed = value.trim();
    anyhow::ensure!(!trimmed.is_empty(), "{key} cannot be empty");
    match key {
        "alias" => {
            anyhow::ensure!(
                !trimmed.contains(['\n', '\r']),
                "alias must be a single line"
            );
            Ok(toml::Value::String(trimmed.to_string()))
        }
        "port" => {
            let port: u16 = trimmed
                .parse()
                .with_context(|| format!("{trimmed:?} is not a port number"))?;
            anyhow::ensure!(port > 0, "port must not be 0");
            Ok(toml::Value::Integer(port as i64))
        }
        // Verbatim: a path may legitimately begin or end with a space.
        "destination" => Ok(toml::Value::String(value.to_string())),
        key => anyhow::bail!("Unknown key {key:?}; supported keys: {}", KEYS.join(", ")),
    }
}

/// Writes the table with a short header: the template's comments are lost,
/// but the file stays valid and readable.
///
/// The replacement is written next to the original and moved over it only once
/// the whole file is on disk: a failed write leaves the previous configuration
/// untouched instead of truncating it.
fn write_table(path: &Path, table: &toml::Table) -> anyhow::Result<()> {
    let mut contents = String::from(
        "# LocalSend CLI configuration.\n\
         # Command-line flags and environment variables (LOCALSEND_ALIAS, LOCALSEND_PORT,\n\
         # LOCALSEND_DESTINATION, LOCALSEND_PIN) take precedence.\n\n",
    );
    contents.push_str(&toml::to_string(table).context("Could not serialize the configuration")?);

    // The staged file is unique to this write: two overlapping `config --set`
    // runs must not share one name, or one process could move the other's
    // half-written contents over the real file.
    let name = path
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_else(|| "config.toml".to_string());
    let temporary = path.with_file_name(format!("{name}.{}.tmp", std::process::id()));

    let result = write_and_replace(&temporary, path, contents.as_bytes());
    if result.is_err() {
        let _ = std::fs::remove_file(&temporary);
    }
    result
}

/// Stages the new contents in `temporary` and moves it over `path` once the
/// whole file is on disk.
///
/// There is deliberately no "remove, then rename" fallback: Windows `rename`
/// replaces an existing file, and a replacement error leaves the previous
/// configuration intact instead of destroying it.
fn write_and_replace(temporary: &Path, path: &Path, contents: &[u8]) -> anyhow::Result<()> {
    use std::io::Write;
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(temporary)
        .with_context(|| format!("Could not create {}", temporary.display()))?;
    file.write_all(contents)
        .with_context(|| format!("Could not write {}", temporary.display()))?;
    file.sync_all()
        .with_context(|| format!("Could not flush {}", temporary.display()))?;
    drop(file);
    std::fs::rename(temporary, path)
        .with_context(|| format!("Could not replace {}", path.display()))
}

fn reset(path: &Path) -> anyhow::Result<()> {
    match std::fs::remove_file(path) {
        Ok(()) => println!("Removed {}", path.display()),
        Err(err) if err.kind() == ErrorKind::NotFound => {
            println!("No configuration file at {}", path.display())
        }
        Err(err) => return Err(err).context(format!("Could not remove {}", path.display())),
    }
    println!("The defaults apply on the next run.");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{store_value, write_table};

    #[test]
    fn replaces_an_existing_file_and_leaves_no_temporary() {
        let dir = std::env::temp_dir().join(format!("localsend-cli-config-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("config.toml");
        std::fs::write(&path, "alias = \"Old\"\n").unwrap();
        let mut table = toml::Table::new();
        table.insert("alias".to_string(), toml::Value::String("Desk".to_string()));

        write_table(&path, &table).unwrap();

        let text = std::fs::read_to_string(&path).unwrap();
        assert!(
            text.contains("alias = \"Desk\""),
            "the file was not replaced: {text}"
        );
        let temporary: Vec<String> = std::fs::read_dir(&dir)
            .unwrap()
            .filter_map(|entry| entry.ok())
            .map(|entry| entry.file_name().to_string_lossy().into_owned())
            .filter(|name| name.ends_with(".tmp"))
            .collect();
        assert!(
            temporary.is_empty(),
            "a staged file was left behind: {temporary:?}"
        );
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn trims_a_typed_value() {
        assert_eq!(
            store_value("alias", "  Desk ").unwrap(),
            toml::Value::String("Desk".to_string())
        );
        assert_eq!(
            store_value("port", " 53318 ").unwrap(),
            toml::Value::Integer(53318)
        );
    }

    #[test]
    fn keeps_a_destination_verbatim() {
        assert_eq!(
            store_value("destination", " /srv/ incoming ").unwrap(),
            toml::Value::String(" /srv/ incoming ".to_string())
        );
    }

    #[test]
    fn rejects_an_empty_or_unknown_value() {
        assert!(store_value("alias", "   ").is_err());
        assert!(store_value("port", "not-a-port").is_err());
        assert!(store_value("timestamp", "1").is_err());
    }
}
