pub mod config;
pub mod picker;
mod swizzle;
pub mod terminal;

use config::{Config, log_debug};
use objc2::runtime::AnyClass;
use objc2_foundation::NSBundle;

#[ctor::ctor]
fn init() {
    // 1. Explicit opt-out (also set when spawning our own picker terminal).
    if std::env::var("YAZI_PICKER_DISABLE").ok().as_deref() == Some("1") {
        return;
    }

    // 2. Sandboxed apps rely on Powerbox security-scoped bookmarks; bypassing
    //    NSOpenPanel causes EPERM when the app tries to read chosen files.
    if std::env::var_os("APP_SANDBOX_CONTAINER_ID").is_some() {
        return;
    }

    // 3. Bail out immediately for CLI tools / non-AppKit processes.
    if AnyClass::get(c"NSOpenPanel").is_none() {
        return;
    }

    // 4. Check bundle ID blocklist (terminals, etc.).
    let bundle_id = NSBundle::mainBundle()
        .bundleIdentifier()
        .map(|s| s.to_string())
        .unwrap_or_default();

    let cfg = Config::get();
    if !bundle_id.is_empty() && cfg.blocklist.iter().any(|b| b == &bundle_id) {
        log_debug(&format!("skipping blocklisted bundle: {bundle_id}"));
        return;
    }

    log_debug(&format!("initializing yazi-mac-picker in bundle={bundle_id:?}"));
    unsafe {
        swizzle::install_swizzles();
    }
}
