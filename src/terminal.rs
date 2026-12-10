use crate::config::{Config, log_debug};
use std::path::{Path, PathBuf};
use std::process::Command;

/// Parameters passed to a [`Terminal`] backend when launching Yazi.
#[derive(Debug, Clone, Copy)]
pub struct LaunchSpec<'a> {
    pub yazi_path: &'a str,
    pub chooser_file: &'a Path,
    pub start_dir: &'a Path,
    pub run_id: u64,
}

impl<'a> LaunchSpec<'a> {
    pub fn chooser_arg(&self) -> String {
        format!("--chooser-file={}", self.chooser_file.display())
    }
}

/// Unified interface for terminal emulators capable of hosting a blocking Yazi
/// picker session on macOS.
pub trait Terminal: Send + Sync {
    /// Short identifier used in config (e.g. `"ghostty"`, `"kitty"`).
    fn name(&self) -> &str;

    /// macOS bundle identifier, used to avoid recursively injecting into the
    /// terminal itself.
    fn bundle_id(&self) -> Option<&str> {
        None
    }

    /// Returns `true` if this terminal is installed and usable on this machine.
    fn is_available(&self) -> bool;

    /// Launches Yazi in a new terminal window and blocks until Yazi exits.
    fn launch(&self, spec: &LaunchSpec<'_>) -> bool;
}

/// Returns all built-in terminal backends in auto-detection priority order.
pub fn builtin_terminals() -> Vec<Box<dyn Terminal>> {
    vec![
        Box::new(Ghostty),
        Box::new(Kitty),
        Box::new(Alacritty),
        Box::new(WezTerm),
        Box::new(Rio),
        Box::new(ITerm2),
        Box::new(TerminalApp),
    ]
}

/// Looks up a built-in terminal backend by name (case-insensitive).
pub fn find_terminal(name: &str) -> Option<Box<dyn Terminal>> {
    builtin_terminals()
        .into_iter()
        .find(|t| t.name().eq_ignore_ascii_case(name))
}

/// Detects the first available built-in terminal, falling back to `TerminalApp`.
pub fn detect_terminal() -> Box<dyn Terminal> {
    builtin_terminals()
        .into_iter()
        .find(|t| t.is_available())
        .unwrap_or_else(|| Box::new(TerminalApp))
}

/// Resolves the active [`Terminal`] backend from [`Config`].
pub fn resolve_terminal(cfg: &Config) -> Box<dyn Terminal> {
    if !cfg.terminal_cmd.is_empty() {
        return Box::new(CustomTerminal::new(cfg.terminal_cmd.clone()));
    }
    if cfg.terminal.is_empty() || cfg.terminal.eq_ignore_ascii_case("auto") {
        return detect_terminal();
    }
    find_terminal(&cfg.terminal).unwrap_or_else(|| {
        log_debug(&format!(
            "unknown terminal '{}', falling back to auto-detection",
            cfg.terminal
        ));
        detect_terminal()
    })
}

/// Launches Yazi using the resolved [`Terminal`] backend and blocks until exit.
pub fn launch_yazi(chooser_file: &Path, start_dir: &Path, run_id: u64) -> bool {
    let cfg = Config::get();
    let backend = resolve_terminal(cfg);
    log_debug(&format!("using terminal backend: {}", backend.name()));

    let spec = LaunchSpec {
        yazi_path: &cfg.yazi_path,
        chooser_file,
        start_dir,
        run_id,
    };
    backend.launch(&spec)
}

// ---------------------------------------------------------------------------
// Built-in Terminal implementations
// ---------------------------------------------------------------------------

pub struct Ghostty;

impl Terminal for Ghostty {
    fn name(&self) -> &str {
        "ghostty"
    }

    fn bundle_id(&self) -> Option<&str> {
        Some("com.mitchellh.ghostty")
    }

    fn is_available(&self) -> bool {
        find_app_bundle(&["Ghostty"]).is_some() || find_binary("ghostty").is_some()
    }

    fn launch(&self, spec: &LaunchSpec<'_>) -> bool {
        let app = find_app_bundle(&["Ghostty"])
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_else(|| "Ghostty".into());
        let chooser_arg = spec.chooser_arg();
        let start_dir = spec.start_dir.to_string_lossy();

        run_blocking(
            "/usr/bin/open",
            &[
                "-W",
                "-n",
                "-a",
                &app,
                "--args",
                "--quit-after-last-window-closed=true",
                "-e",
                spec.yazi_path,
                &chooser_arg,
                &start_dir,
            ],
        )
    }
}

pub struct Kitty;

impl Terminal for Kitty {
    fn name(&self) -> &str {
        "kitty"
    }

    fn bundle_id(&self) -> Option<&str> {
        Some("net.kovidgoyal.kitty")
    }

    fn is_available(&self) -> bool {
        find_app_bundle(&["kitty", "Kitty"]).is_some() || find_binary("kitty").is_some()
    }

    fn launch(&self, spec: &LaunchSpec<'_>) -> bool {
        let chooser_arg = spec.chooser_arg();
        let start_dir = spec.start_dir.to_string_lossy();

        if let Some(bin) =
            find_binary("kitty").or_else(|| find_app_executable(&["kitty", "Kitty"], "kitty"))
        {
            return run_blocking(
                &bin.to_string_lossy(),
                &["--single-instance=no", spec.yazi_path, &chooser_arg, &start_dir],
            );
        }

        let app = find_app_bundle(&["kitty", "Kitty"])
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_else(|| "kitty".into());
        run_blocking(
            "/usr/bin/open",
            &[
                "-W",
                "-n",
                "-a",
                &app,
                "--args",
                "--single-instance=no",
                spec.yazi_path,
                &chooser_arg,
                &start_dir,
            ],
        )
    }
}

pub struct Alacritty;

impl Terminal for Alacritty {
    fn name(&self) -> &str {
        "alacritty"
    }

    fn bundle_id(&self) -> Option<&str> {
        Some("org.alacritty")
    }

    fn is_available(&self) -> bool {
        find_app_bundle(&["Alacritty"]).is_some() || find_binary("alacritty").is_some()
    }

    fn launch(&self, spec: &LaunchSpec<'_>) -> bool {
        let chooser_arg = spec.chooser_arg();
        let start_dir = spec.start_dir.to_string_lossy();

        if let Some(bin) =
            find_binary("alacritty").or_else(|| find_app_executable(&["Alacritty"], "alacritty"))
        {
            return run_blocking(
                &bin.to_string_lossy(),
                &["-e", spec.yazi_path, &chooser_arg, &start_dir],
            );
        }

        let app = find_app_bundle(&["Alacritty"])
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_else(|| "Alacritty".into());
        run_blocking(
            "/usr/bin/open",
            &["-W", "-n", "-a", &app, "--args", "-e", spec.yazi_path, &chooser_arg, &start_dir],
        )
    }
}

pub struct WezTerm;

impl Terminal for WezTerm {
    fn name(&self) -> &str {
        "wezterm"
    }

    fn bundle_id(&self) -> Option<&str> {
        Some("com.github.wez.wezterm")
    }

    fn is_available(&self) -> bool {
        find_app_bundle(&["WezTerm"]).is_some() || find_binary("wezterm").is_some()
    }

    fn launch(&self, spec: &LaunchSpec<'_>) -> bool {
        let chooser_arg = spec.chooser_arg();
        let start_dir = spec.start_dir.to_string_lossy();

        if let Some(bin) =
            find_binary("wezterm").or_else(|| find_app_executable(&["WezTerm"], "wezterm"))
        {
            return run_blocking(
                &bin.to_string_lossy(),
                &["start", "--always-new-process", "--", spec.yazi_path, &chooser_arg, &start_dir],
            );
        }

        let app = find_app_bundle(&["WezTerm"])
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_else(|| "WezTerm".into());
        run_blocking(
            "/usr/bin/open",
            &[
                "-W",
                "-n",
                "-a",
                &app,
                "--args",
                "start",
                "--always-new-process",
                "--",
                spec.yazi_path,
                &chooser_arg,
                &start_dir,
            ],
        )
    }
}

pub struct Rio;

impl Terminal for Rio {
    fn name(&self) -> &str {
        "rio"
    }

    fn bundle_id(&self) -> Option<&str> {
        Some("com.raphaelamorim.rio")
    }

    fn is_available(&self) -> bool {
        find_app_bundle(&["Rio"]).is_some() || find_binary("rio").is_some()
    }

    fn launch(&self, spec: &LaunchSpec<'_>) -> bool {
        let chooser_arg = spec.chooser_arg();
        let start_dir = spec.start_dir.to_string_lossy();

        if let Some(bin) = find_binary("rio").or_else(|| find_app_executable(&["Rio"], "rio")) {
            return run_blocking(
                &bin.to_string_lossy(),
                &["-e", spec.yazi_path, &chooser_arg, &start_dir],
            );
        }

        let app = find_app_bundle(&["Rio"])
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_else(|| "Rio".into());
        run_blocking(
            "/usr/bin/open",
            &["-W", "-n", "-a", &app, "--args", "-e", spec.yazi_path, &chooser_arg, &start_dir],
        )
    }
}

pub struct ITerm2;

impl Terminal for ITerm2 {
    fn name(&self) -> &str {
        "iterm2"
    }

    fn bundle_id(&self) -> Option<&str> {
        Some("com.googlecode.iterm2")
    }

    fn is_available(&self) -> bool {
        find_app_bundle(&["iTerm"]).is_some()
    }

    fn launch(&self, spec: &LaunchSpec<'_>) -> bool {
        launch_via_applescript(AppleScriptTarget::ITerm2, spec)
    }
}

pub struct TerminalApp;

impl Terminal for TerminalApp {
    fn name(&self) -> &str {
        "terminal"
    }

    fn bundle_id(&self) -> Option<&str> {
        Some("com.apple.Terminal")
    }

    fn is_available(&self) -> bool {
        true
    }

    fn launch(&self, spec: &LaunchSpec<'_>) -> bool {
        launch_via_applescript(AppleScriptTarget::TerminalApp, spec)
    }
}

/// User-defined command template backend (`terminal_cmd` in config).
/// Supported placeholders: `{yazi}`, `{chooser_file}`, `{start_dir}`.
pub struct CustomTerminal {
    template: Vec<String>,
}

impl CustomTerminal {
    pub fn new(template: Vec<String>) -> Self {
        Self { template }
    }
}

impl Terminal for CustomTerminal {
    fn name(&self) -> &str {
        "custom"
    }

    fn is_available(&self) -> bool {
        !self.template.is_empty()
    }

    fn launch(&self, spec: &LaunchSpec<'_>) -> bool {
        if self.template.is_empty() {
            return false;
        }
        let chooser_str = spec.chooser_file.to_string_lossy();
        let start_dir_str = spec.start_dir.to_string_lossy();

        let expanded: Vec<String> = self
            .template
            .iter()
            .map(|arg| {
                arg.replace("{yazi}", spec.yazi_path)
                    .replace("{chooser_file}", &chooser_str)
                    .replace("{start_dir}", &start_dir_str)
            })
            .collect();

        run_blocking(&expanded[0], &expanded[1..])
    }
}

// ---------------------------------------------------------------------------
// Shared launch & discovery helpers
// ---------------------------------------------------------------------------

enum AppleScriptTarget {
    ITerm2,
    TerminalApp,
}

fn launch_via_applescript(target: AppleScriptTarget, spec: &LaunchSpec<'_>) -> bool {
    let pid = std::process::id();
    let tmp = std::env::temp_dir();
    let fifo_path = tmp.join(format!("yazi-mac-picker-fifo-{pid}-{}", spec.run_id));
    let script_path = tmp.join(format!("yazi-mac-picker-run-{pid}-{}.sh", spec.run_id));

    let _ = std::fs::remove_file(&fifo_path);
    let _ = std::fs::remove_file(&script_path);

    let mkfifo_ok = Command::new("/usr/bin/mkfifo")
        .arg(&fifo_path)
        .status()
        .map(|s| s.success())
        .unwrap_or(false);
    if !mkfifo_ok {
        log_debug("failed to create FIFO for AppleScript terminal wait");
        return false;
    }

    let wrapper = format!(
        "#!/bin/sh\n\
         trap 'printf done > {fifo} 2>/dev/null' EXIT\n\
         unset DYLD_INSERT_LIBRARIES\n\
         export YAZI_PICKER_DISABLE=1\n\
         {yazi} --chooser-file={chooser} {dir}\n",
        fifo = sh_quote(&fifo_path.to_string_lossy()),
        yazi = sh_quote(spec.yazi_path),
        chooser = sh_quote(&spec.chooser_file.to_string_lossy()),
        dir = sh_quote(&spec.start_dir.to_string_lossy()),
    );

    if let Err(e) = std::fs::write(&script_path, wrapper) {
        log_debug(&format!("failed to write wrapper script: {e}"));
        let _ = std::fs::remove_file(&fifo_path);
        return false;
    }

    let sh_cmd = format!("/bin/sh {}", sh_quote(&script_path.to_string_lossy()));
    let applescript = match target {
        AppleScriptTarget::ITerm2 => format!(
            "tell application \"iTerm\"\n\
             \tactivate\n\
             \tcreate window with default profile command \"{}\"\n\
             end tell",
            applescript_escape(&sh_cmd)
        ),
        AppleScriptTarget::TerminalApp => format!(
            "tell application \"Terminal\"\n\
             \tactivate\n\
             \tdo script \"exec {}; exit\"\n\
             end tell",
            applescript_escape(&sh_cmd)
        ),
    };

    log_debug("running osascript for terminal launch");
    let launched = run_blocking("/usr/bin/osascript", &["-e", &applescript]);
    if launched {
        let _ = std::fs::read(&fifo_path);
    }

    let _ = std::fs::remove_file(&fifo_path);
    let _ = std::fs::remove_file(&script_path);
    launched
}

pub fn run_blocking<S: AsRef<str>>(program: &str, args: &[S]) -> bool {
    let args_vec: Vec<&str> = args.iter().map(AsRef::as_ref).collect();
    log_debug(&format!("spawning: {program} {args_vec:?}"));

    let mut cmd = Command::new(program);
    cmd.args(&args_vec);
    // Prevent recursive injection into the picker terminal / yazi itself.
    cmd.env_remove("DYLD_INSERT_LIBRARIES");
    cmd.env("YAZI_PICKER_DISABLE", "1");

    match cmd.status() {
        Ok(status) => {
            log_debug(&format!("command exited with status: {status}"));
            status.success()
        }
        Err(e) => {
            log_debug(&format!("failed to spawn {program}: {e}"));
            false
        }
    }
}

pub fn find_app_bundle(names: &[&str]) -> Option<PathBuf> {
    let mut dirs = vec![
        PathBuf::from("/Applications"),
        PathBuf::from("/Applications/Nix Apps"),
        PathBuf::from("/System/Applications/Utilities"),
    ];
    if let Some(home) = std::env::var_os("HOME") {
        let home = PathBuf::from(home);
        dirs.push(home.join("Applications"));
        dirs.push(home.join("Applications/Home Manager Apps"));
    }

    for dir in dirs {
        for name in names {
            let bundle = dir.join(format!("{name}.app"));
            if bundle.is_dir() {
                return Some(bundle);
            }
        }
    }
    None
}

pub fn find_app_executable(names: &[&str], exec_name: &str) -> Option<PathBuf> {
    let bundle = find_app_bundle(names)?;
    let bin = bundle.join("Contents/MacOS").join(exec_name);
    bin.is_file().then_some(bin)
}

pub fn find_binary(name: &str) -> Option<PathBuf> {
    let mut candidates = Vec::new();
    if let Ok(user) = std::env::var("USER") {
        candidates.push(PathBuf::from(format!("/etc/profiles/per-user/{user}/bin/{name}")));
    }
    candidates.push(PathBuf::from(format!("/run/current-system/sw/bin/{name}")));
    candidates.push(PathBuf::from(format!("/opt/homebrew/bin/{name}")));
    candidates.push(PathBuf::from(format!("/usr/local/bin/{name}")));

    if let Some(path_var) = std::env::var_os("PATH") {
        for dir in std::env::split_paths(&path_var) {
            candidates.push(dir.join(name));
        }
    }

    candidates.into_iter().find(|p| p.is_file())
}

fn sh_quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', "'\\''"))
}

fn applescript_escape(s: &str) -> String {
    s.replace('\\', "\\\\").replace('"', "\\\"")
}
