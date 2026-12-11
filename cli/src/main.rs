mod app;
mod banner;
mod commands;
mod device_list;
mod picker;
mod sanitize;
mod send_task;
mod slots;
mod storage;
mod ui;
mod util;

use clap::{Parser, Subcommand};
use std::path::PathBuf;

#[derive(Subcommand)]
pub enum Command {
    /// Send one or more files or directories, or a text message
    Send {
        /// Destination device: an exact alias or IP address
        #[arg(long, value_name = "TARGET")]
        to: Option<String>,

        /// Send this text as a message instead of files; `-` reads it from stdin
        #[arg(long, value_name = "TEXT", requires = "to", conflicts_with = "paths")]
        text: Option<String>,

        /// Files or directories to send (directories are collected recursively)
        #[arg(value_name = "PATH", required_unless_present = "text", num_args = 1..)]
        paths: Vec<PathBuf>,
    },

    /// Discover the LocalSend devices around this host
    Scan {
        /// Seconds to listen for announcements before printing the result
        #[arg(short = 't', long, value_name = "SECONDS", default_value_t = 5)]
        timeout: u64,

        /// Print the devices as JSON, for scripts
        #[arg(long)]
        json: bool,

        /// Probe this address (`HOST[:PORT]`) instead of announcing, e.g. across subnets
        #[arg(long, value_name = "HOST[:PORT]")]
        ip: Option<String>,
    },

    /// Receive files until interrupted (Ctrl+C), without the full-screen UI
    Serve {
        /// Accept every request without asking
        #[arg(long, conflicts_with = "confirm")]
        auto_accept: bool,

        /// Always ask before accepting a request (the default in a terminal)
        #[arg(long)]
        confirm: bool,

        /// Also serve the browser upload page at `/` (plain HTTP, no TLS)
        #[arg(long)]
        web: bool,
    },

    /// Print this device's information
    Info {
        /// Print the information as JSON
        #[arg(long)]
        json: bool,
    },

    /// Read or change the configuration file
    Config {
        /// Print the configuration file and the settings in effect
        #[arg(long, conflicts_with_all = ["set", "reset"])]
        show: bool,

        /// Set a key to a value (alias, port, destination); repeatable
        #[arg(long, value_name = "KEY=VALUE", conflicts_with = "reset")]
        set: Vec<String>,

        /// Delete the configuration file and fall back to the defaults
        #[arg(long)]
        reset: bool,
    },

    /// Diagnose why other devices cannot reach this one
    Troubleshoot,
}

/// LocalSend CLI
#[derive(Parser)]
#[command(name = "localsend-cli", version, about, after_help = HELP_SECTIONS)]
pub struct Args {
    /// Device name shown to other devices [default: config.toml, else the hostname]
    #[arg(long, env = "LOCALSEND_ALIAS")]
    pub alias: Option<String>,

    /// Port of the HTTP server [default: config.toml, else 53317]
    #[arg(long, env = "LOCALSEND_PORT")]
    pub port: Option<u16>,

    /// Directory where received files are saved [default: config.toml, else the Downloads folder]
    #[arg(long, env = "LOCALSEND_DESTINATION")]
    pub destination: Option<PathBuf>,

    /// PIN protecting the receiver, or the PIN of the receiver to send to
    #[arg(
        long,
        env = "LOCALSEND_PIN",
        value_name = "PIN",
        global = true,
        hide_env_values = true
    )]
    pub pin: Option<String>,

    #[command(subcommand)]
    pub command: Option<Command>,
}

const HELP_SECTIONS: &str = "Commands:\n  \
                             (none)         Interactive mode: discover, send and receive\n  \
                             send           Send files, directories or a text message\n  \
                             serve          Receive files until interrupted\n  \
                             scan           Discover devices (add --json for scripts)\n  \
                             info           Print this device's information\n  \
                             config         Show or change the configuration file\n  \
                             troubleshoot   Diagnose unreachable devices\n\
                             \nEvents:\n  \
                             D      Discovery\n  \
                             S      Sending files\n  \
                             R      Receiving files\n\
                             \nHotkeys:\n  \
                             1-9    Send files to the device with that number\n  \
                             D      Show the paired and discovered devices\n  \
                             W+S    Toggle share via link: serve files to browsers over plain HTTP\n  \
                             W+R    Toggle receive via link: let browsers upload files over plain HTTP\n  \
                             Y/N/P  Accept / Decline / Accept-and-Pair an incoming request\n  \
                             Ctrl+C Cancel the current transfer or request, or quit when idle\n \
                             \nEnvironment Variables:\n  \
                             XDG_CONFIG_HOME, LOCALSEND_ALIAS, LOCALSEND_PORT, LOCALSEND_DESTINATION, \
                             LOCALSEND_PIN";

fn main() -> anyhow::Result<()> {
    let args = Args::parse();
    tokio::runtime::Runtime::new()?.block_on(app::run(args))
}

#[cfg(test)]
mod tests {
    use super::{Args, Command};
    use clap::Parser;
    use std::path::PathBuf;

    #[test]
    fn accepts_mixed_send_paths() {
        let args = Args::try_parse_from(["localsend-cli", "send", "one.txt", "two.txt", "backup"])
            .unwrap();

        let Some(Command::Send { to, paths, .. }) = args.command else {
            panic!("expected the send command");
        };
        assert_eq!(to, None);
        assert_eq!(
            paths,
            vec![
                PathBuf::from("one.txt"),
                PathBuf::from("two.txt"),
                PathBuf::from("backup"),
            ]
        );
    }

    #[test]
    fn accepts_a_destination_alias() {
        let args =
            Args::try_parse_from(["localsend-cli", "send", "--to", "Cute Tomato", "one.txt"])
                .unwrap();

        let Some(Command::Send { to, paths, .. }) = args.command else {
            panic!("expected the send command");
        };
        assert_eq!(to.as_deref(), Some("Cute Tomato"));
        assert_eq!(paths, vec![PathBuf::from("one.txt")]);
    }

    #[test]
    fn accepts_a_destination_ip() {
        let args =
            Args::try_parse_from(["localsend-cli", "send", "--to", "192.168.27.26", "one.txt"])
                .unwrap();

        let Some(Command::Send { to, paths, .. }) = args.command else {
            panic!("expected the send command");
        };
        assert_eq!(to.as_deref(), Some("192.168.27.26"));
        assert_eq!(paths, vec![PathBuf::from("one.txt")]);
    }

    #[test]
    fn requires_at_least_one_send_path() {
        assert!(Args::try_parse_from(["localsend-cli", "send"]).is_err());
    }

    #[test]
    fn accepts_a_text_message() {
        let args =
            Args::try_parse_from(["localsend-cli", "send", "--to", "Phone", "--text", "hello"])
                .unwrap();

        let Some(Command::Send { to, text, paths }) = args.command else {
            panic!("expected the send command");
        };
        assert_eq!(to.as_deref(), Some("Phone"));
        assert_eq!(text.as_deref(), Some("hello"));
        assert!(paths.is_empty());
    }

    #[test]
    fn rejects_text_together_with_paths() {
        assert!(
            Args::try_parse_from([
                "localsend-cli",
                "send",
                "--to",
                "Phone",
                "--text",
                "hello",
                "one.txt"
            ])
            .is_err()
        );
    }

    #[test]
    fn requires_a_destination_for_text() {
        assert!(Args::try_parse_from(["localsend-cli", "send", "--text", "hello"]).is_err());
    }

    #[test]
    fn accepts_interactive_mode_without_a_command() {
        let args = Args::try_parse_from(["localsend-cli"]).unwrap();

        assert!(args.command.is_none());
    }

    #[test]
    fn accepts_a_pin_before_the_subcommand() {
        let args =
            Args::try_parse_from(["localsend-cli", "--pin", "1234", "serve", "--auto-accept"])
                .unwrap();

        assert_eq!(args.pin.as_deref(), Some("1234"));
        assert!(matches!(
            args.command,
            Some(Command::Serve {
                auto_accept: true,
                web: false,
                ..
            })
        ));
    }

    #[test]
    fn accepts_a_pin_after_the_subcommand() {
        // The flag is global: `send --to X --pin 4321 file` must parse too.
        let args = Args::try_parse_from([
            "localsend-cli",
            "send",
            "--to",
            "Phone",
            "--pin",
            "4321",
            "a.txt",
        ])
        .unwrap();

        assert_eq!(args.pin.as_deref(), Some("4321"));
        assert!(matches!(args.command, Some(Command::Send { .. })));
    }

    #[test]
    fn rejects_auto_accept_together_with_confirm() {
        assert!(
            Args::try_parse_from(["localsend-cli", "serve", "--auto-accept", "--confirm"]).is_err()
        );
    }

    #[test]
    fn scan_defaults_to_five_seconds() {
        let args = Args::try_parse_from(["localsend-cli", "scan"]).unwrap();

        let Some(Command::Scan { timeout, json, ip }) = args.command else {
            panic!("expected the scan command");
        };
        assert_eq!(timeout, 5);
        assert!(!json);
        assert_eq!(ip, None);
    }

    #[test]
    fn accepts_a_scan_timeout_and_address() {
        let args = Args::try_parse_from([
            "localsend-cli",
            "scan",
            "-t",
            "2",
            "--ip",
            "10.0.0.9:53317",
            "--json",
        ])
        .unwrap();

        let Some(Command::Scan { timeout, json, ip }) = args.command else {
            panic!("expected the scan command");
        };
        assert_eq!(timeout, 2);
        assert!(json);
        assert_eq!(ip.as_deref(), Some("10.0.0.9:53317"));
    }

    #[test]
    fn accepts_repeated_config_sets() {
        let args = Args::try_parse_from([
            "localsend-cli",
            "config",
            "--set",
            "alias=Desk",
            "--set",
            "port=53318",
        ])
        .unwrap();

        let Some(Command::Config { set, reset, .. }) = args.command else {
            panic!("expected the config command");
        };
        assert_eq!(set, vec!["alias=Desk", "port=53318"]);
        assert!(!reset);
    }

    #[test]
    fn rejects_show_together_with_set() {
        assert!(
            Args::try_parse_from(["localsend-cli", "config", "--show", "--set", "port=1"]).is_err()
        );
    }

    #[test]
    fn rejects_reset_together_with_set() {
        // `--reset` deletes the file, so a `--set` next to it would be silently
        // dropped: the combination is an error instead.
        assert!(
            Args::try_parse_from(["localsend-cli", "config", "--reset", "--set", "port=1"])
                .is_err()
        );
    }

    #[test]
    fn accepts_info_and_troubleshoot() {
        let args = Args::try_parse_from(["localsend-cli", "info", "--json"]).unwrap();
        assert!(matches!(args.command, Some(Command::Info { json: true })));

        let args = Args::try_parse_from(["localsend-cli", "troubleshoot"]).unwrap();
        assert!(matches!(args.command, Some(Command::Troubleshoot)));
    }
}
