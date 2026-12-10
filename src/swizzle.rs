use crate::config::log_debug;
use crate::picker::{PickOptions, run_yazi_picker};
use block2::{DynBlock, RcBlock};
use objc2::ffi::{class_getInstanceMethod, method_setImplementation};
use objc2::rc::Retained;
use objc2::runtime::{AnyObject, Imp, Sel};
use objc2::{ClassType, msg_send, sel};
use objc2_app_kit::{NSEvent, NSEventModifierFlags, NSOpenPanel, NSSavePanel};
use objc2_foundation::{NSArray, NSString, NSURL};
use std::collections::HashMap;
use std::ffi::c_void;
use std::path::PathBuf;
use std::sync::atomic::{AtomicPtr, Ordering};
use std::sync::{Mutex, OnceLock};

const NS_MODAL_RESPONSE_CANCEL: isize = 0;
const NS_MODAL_RESPONSE_OK: isize = 1;

static ORIG_RUN_MODAL: AtomicPtr<c_void> = AtomicPtr::new(std::ptr::null_mut());
static ORIG_BEGIN_WITH_HANDLER: AtomicPtr<c_void> = AtomicPtr::new(std::ptr::null_mut());
static ORIG_BEGIN_SHEET_MODAL: AtomicPtr<c_void> = AtomicPtr::new(std::ptr::null_mut());
static ORIG_URLS: AtomicPtr<c_void> = AtomicPtr::new(std::ptr::null_mut());
static ORIG_URL: AtomicPtr<c_void> = AtomicPtr::new(std::ptr::null_mut());

/// Stores picked paths per `NSOpenPanel` pointer address.
fn picked_store() -> &'static Mutex<HashMap<usize, Vec<PathBuf>>> {
    static STORE: OnceLock<Mutex<HashMap<usize, Vec<PathBuf>>>> = OnceLock::new();
    STORE.get_or_init(|| Mutex::new(HashMap::new()))
}

unsafe extern "C" {
    static _dispatch_main_q: c_void;
    fn dispatch_async_f(
        queue: *const c_void,
        context: *mut c_void,
        work: extern "C" fn(*mut c_void),
    );
}

fn dispatch_to_main<F: FnOnce() + Send + 'static>(f: F) {
    extern "C" fn trampoline(ctx: *mut c_void) {
        let boxed: Box<Box<dyn FnOnce() + Send>> = unsafe { Box::from_raw(ctx.cast()) };
        boxed();
    }

    let boxed: Box<Box<dyn FnOnce() + Send>> = Box::new(Box::new(f));
    let raw = Box::into_raw(boxed).cast::<c_void>();
    unsafe {
        dispatch_async_f(&_dispatch_main_q, raw, trampoline);
    }
}

struct SendBlock(RcBlock<dyn Fn(isize)>);
unsafe impl Send for SendBlock {}

impl SendBlock {
    fn call(&self, response: isize) {
        self.0.call((response,));
    }
}

/// Install Objective-C method swizzles on `NSSavePanel` / `NSOpenPanel`.
///
/// # Safety
/// Must be called once during process initialization after AppKit is loaded.
pub unsafe fn install_swizzles() {
    let save_cls = NSSavePanel::class();
    let open_cls = NSOpenPanel::class();

    unsafe {
        swizzle(
            save_cls,
            sel!(runModal),
            std::mem::transmute::<extern "C" fn(*mut AnyObject, Sel) -> isize, Imp>(hook_run_modal),
            &ORIG_RUN_MODAL,
        );
        swizzle(
            save_cls,
            sel!(beginWithCompletionHandler:),
            std::mem::transmute::<
                extern "C" fn(*mut AnyObject, Sel, *mut DynBlock<dyn Fn(isize)>),
                Imp,
            >(hook_begin_with_handler),
            &ORIG_BEGIN_WITH_HANDLER,
        );
        swizzle(
            save_cls,
            sel!(beginSheetModalForWindow:completionHandler:),
            std::mem::transmute::<
                extern "C" fn(*mut AnyObject, Sel, *mut AnyObject, *mut DynBlock<dyn Fn(isize)>),
                Imp,
            >(hook_begin_sheet_modal),
            &ORIG_BEGIN_SHEET_MODAL,
        );
        swizzle(
            open_cls,
            sel!(URLs),
            std::mem::transmute::<extern "C" fn(*mut AnyObject, Sel) -> *mut AnyObject, Imp>(
                hook_urls,
            ),
            &ORIG_URLS,
        );
        swizzle(
            save_cls,
            sel!(URL),
            std::mem::transmute::<extern "C" fn(*mut AnyObject, Sel) -> *mut AnyObject, Imp>(
                hook_url,
            ),
            &ORIG_URL,
        );
    }

    log_debug("swizzles installed on NSOpenPanel / NSSavePanel");
}

unsafe fn swizzle(
    cls: &objc2::runtime::AnyClass,
    selector: Sel,
    replacement: Imp,
    orig_slot: &AtomicPtr<c_void>,
) {
    let method = unsafe { class_getInstanceMethod(cls as *const _ as *mut _, selector) };
    if method.is_null() {
        log_debug(&format!("method not found for selector {selector:?}"));
        return;
    }
    if let Some(orig) = unsafe { method_setImplementation(method, replacement) } {
        orig_slot.store(orig as *mut c_void, Ordering::SeqCst);
    }
}

fn should_intercept(this: *mut AnyObject) -> bool {
    if this.is_null() {
        return false;
    }
    let is_open: bool = unsafe { msg_send![this, isKindOfClass: NSOpenPanel::class()] };
    if !is_open {
        return false;
    }
    // Holding Option falls back to the native macOS dialog.
    let flags = NSEvent::modifierFlags_class();
    if flags.contains(NSEventModifierFlags::Option) {
        log_debug("Option key held; falling back to native NSOpenPanel");
        return false;
    }
    true
}

fn read_panel_options(this: *mut AnyObject) -> PickOptions {
    let start_dir = unsafe {
        let dir_url: Option<Retained<NSURL>> = msg_send![this, directoryURL];
        dir_url
            .and_then(|u| u.path())
            .map(|p| PathBuf::from(p.to_string()))
            .unwrap_or_else(|| PathBuf::from(std::env::var("HOME").unwrap_or_else(|_| "/".into())))
    };

    let allows_multiple: bool = unsafe { msg_send![this, allowsMultipleSelection] };
    let can_choose_files: bool = unsafe { msg_send![this, canChooseFiles] };
    let can_choose_dirs: bool = unsafe { msg_send![this, canChooseDirectories] };

    PickOptions {
        start_dir,
        allows_multiple,
        can_choose_files,
        can_choose_dirs,
    }
}

fn clear_picked(panel_key: usize) {
    if let Ok(mut map) = picked_store().lock() {
        map.remove(&panel_key);
    }
}

fn store_picked(panel_key: usize, paths: Vec<PathBuf>) -> isize {
    let has_results = !paths.is_empty();
    if let Ok(mut map) = picked_store().lock() {
        if has_results {
            map.insert(panel_key, paths);
        } else {
            map.remove(&panel_key);
        }
    }
    if has_results {
        NS_MODAL_RESPONSE_OK
    } else {
        NS_MODAL_RESPONSE_CANCEL
    }
}

extern "C" fn hook_run_modal(this: *mut AnyObject, cmd: Sel) -> isize {
    let key = this as usize;
    if !should_intercept(this) {
        clear_picked(key);
        let orig: extern "C" fn(*mut AnyObject, Sel) -> isize =
            unsafe { std::mem::transmute(ORIG_RUN_MODAL.load(Ordering::SeqCst)) };
        return orig(this, cmd);
    }

    log_debug("intercepted -[NSOpenPanel runModal]");
    let opts = read_panel_options(this);
    let paths = run_yazi_picker(&opts);
    store_picked(key, paths)
}

extern "C" fn hook_begin_with_handler(
    this: *mut AnyObject,
    cmd: Sel,
    handler: *mut DynBlock<dyn Fn(isize)>,
) {
    let key = this as usize;
    if !should_intercept(this) {
        clear_picked(key);
        let orig: extern "C" fn(*mut AnyObject, Sel, *mut DynBlock<dyn Fn(isize)>) =
            unsafe { std::mem::transmute(ORIG_BEGIN_WITH_HANDLER.load(Ordering::SeqCst)) };
        orig(this, cmd, handler);
        return;
    }

    log_debug("intercepted -[NSOpenPanel beginWithCompletionHandler:]");
    run_async_pick(this, handler);
}

extern "C" fn hook_begin_sheet_modal(
    this: *mut AnyObject,
    cmd: Sel,
    window: *mut AnyObject,
    handler: *mut DynBlock<dyn Fn(isize)>,
) {
    let key = this as usize;
    if !should_intercept(this) {
        clear_picked(key);
        let orig: extern "C" fn(
            *mut AnyObject,
            Sel,
            *mut AnyObject,
            *mut DynBlock<dyn Fn(isize)>,
        ) = unsafe { std::mem::transmute(ORIG_BEGIN_SHEET_MODAL.load(Ordering::SeqCst)) };
        orig(this, cmd, window, handler);
        return;
    }

    log_debug("intercepted -[NSOpenPanel beginSheetModalForWindow:completionHandler:]");
    run_async_pick(this, handler);
}

fn run_async_pick(this: *mut AnyObject, handler: *mut DynBlock<dyn Fn(isize)>) {
    let key = this as usize;
    let opts = read_panel_options(this);
    let copied_block = unsafe { RcBlock::copy(handler) }.map(SendBlock);

    std::thread::spawn(move || {
        let paths = run_yazi_picker(&opts);
        let response = store_picked(key, paths);
        if let Some(block) = copied_block {
            dispatch_to_main(move || {
                block.call(response);
            });
        }
    });
}

extern "C" fn hook_urls(this: *mut AnyObject, cmd: Sel) -> *mut AnyObject {
    let key = this as usize;
    let picked = picked_store()
        .lock()
        .ok()
        .and_then(|map| map.get(&key).cloned());

    if let Some(paths) = picked {
        let urls: Vec<Retained<NSURL>> = paths
            .iter()
            .map(|p| {
                let ns_path = NSString::from_str(&p.to_string_lossy());
                NSURL::fileURLWithPath(&ns_path)
            })
            .collect();
        let array = NSArray::from_retained_slice(&urls);
        return Retained::autorelease_return(array) as *mut AnyObject;
    }

    let orig: extern "C" fn(*mut AnyObject, Sel) -> *mut AnyObject =
        unsafe { std::mem::transmute(ORIG_URLS.load(Ordering::SeqCst)) };
    orig(this, cmd)
}

extern "C" fn hook_url(this: *mut AnyObject, cmd: Sel) -> *mut AnyObject {
    let key = this as usize;
    let picked_first = picked_store()
        .lock()
        .ok()
        .and_then(|map| map.get(&key).and_then(|v| v.first()).cloned());

    if let Some(path) = picked_first {
        let ns_path = NSString::from_str(&path.to_string_lossy());
        let url = NSURL::fileURLWithPath(&ns_path);
        return Retained::autorelease_return(url) as *mut AnyObject;
    }

    let orig: extern "C" fn(*mut AnyObject, Sel) -> *mut AnyObject =
        unsafe { std::mem::transmute(ORIG_URL.load(Ordering::SeqCst)) };
    orig(this, cmd)
}
