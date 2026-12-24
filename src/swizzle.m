#import "swizzle.h"
#import "config.h"
#import "picker.h"

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

static const NSInteger kNSModalResponseCancel = 0;
static const NSInteger kNSModalResponseOK = 1;
static const NSUInteger kNSEventModifierFlagOption = 1UL << 19;
static char kPickedPathsKey;

typedef void (^YMPCompletionHandler)(NSInteger response);

typedef NSInteger (*RunModalIMP)(id, SEL);
typedef void (*BeginWithHandlerIMP)(id, SEL, YMPCompletionHandler);
typedef void (*BeginSheetModalIMP)(id, SEL, id, YMPCompletionHandler);
typedef NSArray<NSURL *> *(*URLsIMP)(id, SEL);
typedef NSURL *(*URLIMP)(id, SEL);

static RunModalIMP gOrigRunModal = NULL;
static BeginWithHandlerIMP gOrigBeginWithHandler = NULL;
static BeginSheetModalIMP gOrigBeginSheetModal = NULL;
static URLsIMP gOrigURLs = NULL;
static URLIMP gOrigURL = NULL;

static void clearPicked(id panel) {
  objc_setAssociatedObject(panel, &kPickedPathsKey, nil, OBJC_ASSOCIATION_COPY);
}

static NSInteger storePicked(id panel, NSArray<NSString *> *paths) {
  objc_setAssociatedObject(panel, &kPickedPathsKey, paths.count > 0 ? paths : nil,
                           OBJC_ASSOCIATION_COPY);
  return paths.count > 0 ? kNSModalResponseOK : kNSModalResponseCancel;
}

static NSArray<NSString *> *_Nullable getPicked(id panel) {
  return objc_getAssociatedObject(panel, &kPickedPathsKey);
}

static BOOL shouldIntercept(id panel) {
  if (!panel) {
    return NO;
  }
  Class openPanelCls = NSClassFromString(@"NSOpenPanel");
  if (!openPanelCls || ![panel isKindOfClass:openPanelCls]) {
    return NO;
  }

  // Holding Option falls back to the native macOS dialog.
  Class eventCls = NSClassFromString(@"NSEvent");
  if (eventCls && [eventCls respondsToSelector:@selector(modifierFlags)]) {
    NSUInteger flags = ((NSUInteger (*)(Class, SEL))objc_msgSend)(eventCls, @selector(modifierFlags));
    if ((flags & kNSEventModifierFlagOption) != 0) {
      YMPLogDebug(@"Option key held; falling back to native NSOpenPanel");
      return NO;
    }
  }
  return YES;
}

static YMPPickOptions *readPanelOptions(id panel) {
  YMPPickOptions *opts = [[YMPPickOptions alloc] init];
  NSURL *dirURL = ((NSURL * (*)(id, SEL))objc_msgSend)(panel, @selector(directoryURL));
  opts.startDir = dirURL.path.length > 0 ? dirURL.path : YMPHomeDirectory();
  opts.allowsMultiple =
      ((BOOL (*)(id, SEL))objc_msgSend)(panel, @selector(allowsMultipleSelection));
  opts.canChooseFiles = ((BOOL (*)(id, SEL))objc_msgSend)(panel, @selector(canChooseFiles));
  opts.canChooseDirs = ((BOOL (*)(id, SEL))objc_msgSend)(panel, @selector(canChooseDirectories));
  return opts;
}

static void runAsyncPick(id panel, YMPCompletionHandler handler) {
  YMPPickOptions *opts = readPanelOptions(panel);
  YMPCompletionHandler copiedHandler = [handler copy];

  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSArray<NSString *> *paths = YMPRunYaziPicker(opts);
    NSInteger response = storePicked(panel, paths);
    if (copiedHandler) {
      dispatch_async(dispatch_get_main_queue(), ^{
        copiedHandler(response);
      });
    }
  });
}

static NSInteger hookRunModal(id self, SEL _cmd) {
  if (!shouldIntercept(self)) {
    clearPicked(self);
    return gOrigRunModal(self, _cmd);
  }
  YMPLogDebug(@"intercepted -[NSOpenPanel runModal]");
  YMPPickOptions *opts = readPanelOptions(self);
  return storePicked(self, YMPRunYaziPicker(opts));
}

static void hookBeginWithHandler(id self, SEL _cmd, YMPCompletionHandler handler) {
  if (!shouldIntercept(self)) {
    clearPicked(self);
    gOrigBeginWithHandler(self, _cmd, handler);
    return;
  }
  YMPLogDebug(@"intercepted -[NSOpenPanel beginWithCompletionHandler:]");
  runAsyncPick(self, handler);
}

static void hookBeginSheetModal(id self, SEL _cmd, id window, YMPCompletionHandler handler) {
  if (!shouldIntercept(self)) {
    clearPicked(self);
    gOrigBeginSheetModal(self, _cmd, window, handler);
    return;
  }
  YMPLogDebug(@"intercepted -[NSOpenPanel beginSheetModalForWindow:completionHandler:]");
  runAsyncPick(self, handler);
}

static NSArray<NSURL *> *hookURLs(id self, SEL _cmd) {
  NSArray<NSString *> *picked = getPicked(self);
  if (picked) {
    NSMutableArray<NSURL *> *urls = [NSMutableArray arrayWithCapacity:picked.count];
    for (NSString *path in picked) {
      [urls addObject:[NSURL fileURLWithPath:path]];
    }
    return urls;
  }
  return gOrigURLs(self, _cmd);
}

static NSURL *hookURL(id self, SEL _cmd) {
  NSString *firstPath = getPicked(self).firstObject;
  if (firstPath) {
    return [NSURL fileURLWithPath:firstPath];
  }
  return gOrigURL(self, _cmd);
}

static IMP swizzleMethod(Class cls, SEL selector, IMP replacement) {
  Method method = class_getInstanceMethod(cls, selector);
  if (!method) {
    YMPLogDebug(@"method not found for selector %@", NSStringFromSelector(selector));
    return NULL;
  }
  return method_setImplementation(method, replacement);
}

void YMPInstallSwizzles(void) {
  Class saveCls = NSClassFromString(@"NSSavePanel");
  Class openCls = NSClassFromString(@"NSOpenPanel");
  if (!saveCls || !openCls) {
    return;
  }

  gOrigRunModal = (RunModalIMP)swizzleMethod(saveCls, @selector(runModal), (IMP)hookRunModal);
  gOrigBeginWithHandler = (BeginWithHandlerIMP)swizzleMethod(
      saveCls, @selector(beginWithCompletionHandler:), (IMP)hookBeginWithHandler);
  gOrigBeginSheetModal = (BeginSheetModalIMP)swizzleMethod(
      saveCls, @selector(beginSheetModalForWindow:completionHandler:), (IMP)hookBeginSheetModal);
  gOrigURLs = (URLsIMP)swizzleMethod(openCls, @selector(URLs), (IMP)hookURLs);
  gOrigURL = (URLIMP)swizzleMethod(saveCls, @selector(URL), (IMP)hookURL);

  YMPLogDebug(@"swizzles installed on NSOpenPanel / NSSavePanel");
}
