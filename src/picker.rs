use crate::config::log_debug;
use crate::terminal::launch_yazi;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};

#[derive(Debug, Clone)]
pub struct PickOptions {
    pub start_dir: PathBuf,
    pub allows_multiple: bool,
    pub can_choose_files: bool,
    pub can_choose_dirs: bool,
}

static COUNTER: AtomicU64 = AtomicU64::new(0);

/// Launches the configured terminal with `yazi --chooser-file=...`, waits for it
/// to exit, and returns the selected file paths.
pub fn run_yazi_picker(opts: &PickOptions) -> Vec<PathBuf> {
    let id = COUNTER.fetch_add(1, Ordering::Relaxed);
    let pid = std::process::id();
    let chooser_file = std::env::temp_dir().join(format!("yazi-mac-picker-{pid}-{id}.txt"));
    let _ = std::fs::remove_file(&chooser_file);

    let start_dir = if opts.start_dir.is_dir() {
        opts.start_dir.clone()
    } else {
        PathBuf::from(std::env::var("HOME").unwrap_or_else(|_| "/".into()))
    };

    if !launch_yazi(&chooser_file, &start_dir, id) {
        let _ = std::fs::remove_file(&chooser_file);
        return Vec::new();
    }

    let raw = match std::fs::read_to_string(&chooser_file) {
        Ok(content) => content,
        Err(_) => {
            let _ = std::fs::remove_file(&chooser_file);
            return Vec::new();
        }
    };
    let _ = std::fs::remove_file(&chooser_file);

    let mut paths: Vec<PathBuf> = raw
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .map(PathBuf::from)
        .filter(|p| {
            if p.is_dir() {
                opts.can_choose_dirs
            } else {
                opts.can_choose_files
            }
        })
        .collect();

    if !opts.allows_multiple && paths.len() > 1 {
        paths.truncate(1);
    }

    log_debug(&format!("picked {} path(s): {paths:?}", paths.len()));
    paths
}
