#import "config.h"
#import "swizzle.h"

#import <Foundation/Foundation.h>
#import <mach-o/dyld.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

static _Atomic bool gInstalled = false;

static void tryInstall(void) {
  if (atomic_load_explicit(&gInstalled, memory_order_acquire)) {
    return;
  }
  if (!NSClassFromString(@"NSOpenPanel")) {
    return;
  }

  if (atomic_exchange_explicit(&gInstalled, true, memory_order_acq_rel)) {
    return;
  }

  @autoreleasepool {
    NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
    YMPConfig *cfg = [YMPConfig sharedConfig];
    if (bundleID.length > 0 && [cfg.blocklist containsObject:bundleID]) {
      YMPLogDebug(@"skipping blocklisted bundle: %@", bundleID);
      return;
    }

    YMPLogDebug(@"initializing yazi-mac-picker in bundle=%@", bundleID);
    YMPInstallSwizzles();
  }
}

static void onImageAdded(const struct mach_header *mh, intptr_t vmaddr_slide) {
  (void)mh;
  (void)vmaddr_slide;
  if (!atomic_load_explicit(&gInstalled, memory_order_acquire)) {
    tryInstall();
  }
}

__attribute__((constructor)) static void ymp_init(void) {
  // 1. Explicit opt-out (also set when spawning our own picker terminal).
  const char *disable = getenv("YAZI_PICKER_DISABLE");
  if (disable && strcmp(disable, "1") == 0) {
    return;
  }

  // 2. Sandboxed apps rely on Powerbox security-scoped bookmarks; bypassing
  //    NSOpenPanel causes EPERM when the app tries to read chosen files.
  if (getenv("APP_SANDBOX_CONTAINER_ID") != NULL) {
    return;
  }

  // 3. Install immediately if AppKit is already loaded; otherwise watch for
  //    AppKit being dlopen'd later without forcing CLI tools to load AppKit.
  if (NSClassFromString(@"NSOpenPanel")) {
    tryInstall();
  } else {
    _dyld_register_func_for_add_image(onImageAdded);
  }
}
