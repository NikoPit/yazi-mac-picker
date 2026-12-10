use crate::terminal::{builtin_terminals, find_binary};
use serde::Deserialize;
use std::path::PathBuf;
use std::sync::OnceLock;

#[derive(Debug, Clone, Deserialize)]
#[serde(default)]
pub struct Config {
    /// Terminal backend name (`"auto"` or any registered [`Terminal::name`]).
    pub terminal: String,
    /// Optional custom command template that overrides `terminal`.
    /// Supported placeholders: `{yazi}`, `{chooser_file}`, `{start_dir}`.
    pub terminal_cmd: Vec<String>,
    /// Explicit path to the `yazi` binary (auto-detected if empty).
    pub yazi_path: String,
    /// Bundle IDs that should never be hooked.
    pub blocklist: Vec<String>,
    /// Enable debug logging to `/tmp/yazi-mac-picker.log`.
    pub debug: bool,
}

impl Default for Config {
    fn default() -> Self {
        let blocklist = builtin_terminals()
            .into_iter()
            .filter_map(|t| t.bundle_id().map(String::from))
            .collect();

        Self {
            terminal: "auto".into(),
            terminal_cmd: Vec::new(),
            yazi_path: String::new(),
            blocklist,
            debug: false,
        }
    }
}

impl Config {
    pub fn get() -> &'static Config {
        static CONFIG: OnceLock<Config> = OnceLock::new();
        CONFIG.get_or_init(Self::load)
    }

    fn load() -> Self {
        let mut cfg = Self::config_path()
            .and_then(|p| std::fs::read_to_string(p).ok())
            .and_then(|s| toml::from_str::<Config>(&s).ok())
            .unwrap_or_default();

        if std::env::var("YAZI_PICKER_DEBUG").ok().as_deref() == Some("1") {
            cfg.debug = true;
        }

        if cfg.yazi_path.is_empty() {
            cfg.yazi_path = find_binary("yazi")
                .map(|p| p.to_string_lossy().into_owned())
                .unwrap_or_else(|| "yazi".into());
        }

        cfg
    }

    fn config_path() -> Option<PathBuf> {
        let home = std::env::var_os("HOME")?;
        Some(PathBuf::from(home).join(".config/yazi-mac-picker/config.toml"))
    }
}

pub fn log_debug(msg: &str) {
    if !Config::get().debug {
        return;
    }
    use std::io::Write;
    if let Ok(mut f) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open("/tmp/yazi-mac-picker.log")
    {
        let pid = std::process::id();
        let _ = writeln!(f, "[pid={pid}] {msg}");
    }
}
