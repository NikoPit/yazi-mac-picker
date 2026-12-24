#import "terminal.h"
#import "config.h"

#include <sys/stat.h>
#include <unistd.h>

typedef struct {
  NSString *yaziPath;
  NSString *chooserFile;
  NSString *startDir;
  uint64_t runId;
} YMPLaunchSpec;

typedef BOOL (*YMPAvailableFn)(void);
typedef BOOL (*YMPLaunchFn)(const YMPLaunchSpec *spec);

typedef struct {
  const char *name;
  const char *bundleID;
  YMPAvailableFn isAvailable;
  YMPLaunchFn launch;
} YMPTerminalBackend;

// ---------------------------------------------------------------------------
// Discovery & process execution helpers
// ---------------------------------------------------------------------------

static NSString *_Nullable findAppBundle(NSArray<NSString *> *names) {
  NSMutableArray<NSString *> *dirs = [NSMutableArray arrayWithObjects:
      @"/Applications",
      @"/Applications/Nix Apps",
      @"/System/Applications/Utilities",
      nil];

  const char *homeEnv = getenv("HOME");
  if (homeEnv && homeEnv[0] != '\0') {
    NSString *home = [NSString stringWithUTF8String:homeEnv];
    [dirs addObject:[home stringByAppendingPathComponent:@"Applications"]];
    [dirs addObject:[home stringByAppendingPathComponent:@"Applications/Home Manager Apps"]];
  }

  NSFileManager *fm = [NSFileManager defaultManager];
  for (NSString *dir in dirs) {
    for (NSString *name in names) {
      NSString *bundle = [dir stringByAppendingPathComponent:[name stringByAppendingString:@".app"]];
      BOOL isDir = NO;
      if ([fm fileExistsAtPath:bundle isDirectory:&isDir] && isDir) {
        return bundle;
      }
    }
  }
  return nil;
}

static NSString *_Nullable findAppExecutable(NSArray<NSString *> *names, NSString *execName) {
  NSString *bundle = findAppBundle(names);
  if (!bundle) {
    return nil;
  }
  NSString *bin = [[bundle stringByAppendingPathComponent:@"Contents/MacOS"]
      stringByAppendingPathComponent:execName];
  BOOL isDir = NO;
  if ([[NSFileManager defaultManager] fileExistsAtPath:bin isDirectory:&isDir] && !isDir) {
    return bin;
  }
  return nil;
}

NSString *_Nullable YMPFindBinary(NSString *name) {
  NSMutableArray<NSString *> *candidates = [NSMutableArray array];

  const char *userEnv = getenv("USER");
  if (userEnv && userEnv[0] != '\0') {
    NSString *user = [NSString stringWithUTF8String:userEnv];
    [candidates addObject:[NSString stringWithFormat:@"/etc/profiles/per-user/%@/bin/%@", user, name]];
  }
  [candidates addObject:[@"/run/current-system/sw/bin" stringByAppendingPathComponent:name]];
  [candidates addObject:[@"/opt/homebrew/bin" stringByAppendingPathComponent:name]];
  [candidates addObject:[@"/usr/local/bin" stringByAppendingPathComponent:name]];

  const char *pathEnv = getenv("PATH");
  if (pathEnv && pathEnv[0] != '\0') {
    NSString *pathStr = [NSString stringWithUTF8String:pathEnv];
    for (NSString *dir in [pathStr componentsSeparatedByString:@":"]) {
      if (dir.length > 0) {
        [candidates addObject:[dir stringByAppendingPathComponent:name]];
      }
    }
  }

  NSFileManager *fm = [NSFileManager defaultManager];
  for (NSString *candidate in candidates) {
    BOOL isDir = NO;
    if ([fm fileExistsAtPath:candidate isDirectory:&isDir] && !isDir) {
      return candidate;
    }
  }
  return nil;
}

static BOOL runBlocking(NSString *program, NSArray<NSString *> *args) {
  YMPLogDebug(@"spawning: %@ %@", program, args);

  NSTask *task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:program];
  task.arguments = args;

  // Prevent recursive injection into the picker terminal / yazi itself.
  NSMutableDictionary<NSString *, NSString *> *env =
      [[[NSProcessInfo processInfo] environment] mutableCopy];
  [env removeObjectForKey:@"DYLD_INSERT_LIBRARIES"];
  env[@"YAZI_PICKER_DISABLE"] = @"1";
  task.environment = env;

  NSError *err = nil;
  if (![task launchAndReturnError:&err]) {
    YMPLogDebug(@"failed to spawn %@: %@", program, err.localizedDescription);
    return NO;
  }

  [task waitUntilExit];
  YMPLogDebug(@"command exited with status: %d", task.terminationStatus);
  return task.terminationReason == NSTaskTerminationReasonExit && task.terminationStatus == 0;
}

static NSString *chooserArg(const YMPLaunchSpec *spec) {
  return [@"--chooser-file=" stringByAppendingString:spec->chooserFile];
}

static NSString *shQuote(NSString *s) {
  NSString *escaped = [s stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];
  return [NSString stringWithFormat:@"'%@'", escaped];
}

static NSString *appleScriptEscape(NSString *s) {
  NSString *escaped = [s stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
  return [escaped stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
}

static BOOL launchViaAppleScript(BOOL isITerm2, const YMPLaunchSpec *spec) {
  pid_t pid = getpid();
  NSString *tmp = NSTemporaryDirectory();
  NSString *fifoPath = [tmp stringByAppendingPathComponent:
      [NSString stringWithFormat:@"yazi-mac-picker-fifo-%d-%llu", pid, spec->runId]];
  NSString *scriptPath = [tmp stringByAppendingPathComponent:
      [NSString stringWithFormat:@"yazi-mac-picker-run-%d-%llu.sh", pid, spec->runId]];

  NSFileManager *fm = [NSFileManager defaultManager];
  [fm removeItemAtPath:fifoPath error:nil];
  [fm removeItemAtPath:scriptPath error:nil];

  if (mkfifo(fifoPath.fileSystemRepresentation, 0600) != 0) {
    YMPLogDebug(@"failed to create FIFO for AppleScript terminal wait");
    return NO;
  }

  NSString *wrapper = [NSString stringWithFormat:
      @"#!/bin/sh\n"
       "trap 'printf done > %@ 2>/dev/null' EXIT\n"
       "unset DYLD_INSERT_LIBRARIES\n"
       "export YAZI_PICKER_DISABLE=1\n"
       "%@ --chooser-file=%@ %@\n",
      shQuote(fifoPath),
      shQuote(spec->yaziPath),
      shQuote(spec->chooserFile),
      shQuote(spec->startDir)];

  NSError *err = nil;
  if (![wrapper writeToFile:scriptPath atomically:YES encoding:NSUTF8StringEncoding error:&err]) {
    YMPLogDebug(@"failed to write wrapper script: %@", err.localizedDescription);
    [fm removeItemAtPath:fifoPath error:nil];
    return NO;
  }

  NSString *shCmd = [NSString stringWithFormat:@"/bin/sh %@", shQuote(scriptPath)];
  NSString *script = nil;
  if (isITerm2) {
    script = [NSString stringWithFormat:
        @"tell application \"iTerm\"\n"
         "\tactivate\n"
         "\tcreate window with default profile command \"%@\"\n"
         "end tell",
        appleScriptEscape(shCmd)];
  } else {
    script = [NSString stringWithFormat:
        @"tell application \"Terminal\"\n"
         "\tactivate\n"
         "\tdo script \"exec %@; exit\"\n"
         "end tell",
        appleScriptEscape(shCmd)];
  }

  YMPLogDebug(@"running osascript for terminal launch");
  BOOL launched = runBlocking(@"/usr/bin/osascript", @[@"-e", script]);
  if (launched) {
    // Blocks until the wrapper script's EXIT trap writes to the FIFO.
    (void)[NSData dataWithContentsOfFile:fifoPath];
  }

  [fm removeItemAtPath:fifoPath error:nil];
  [fm removeItemAtPath:scriptPath error:nil];
  return launched;
}

// ---------------------------------------------------------------------------
// Built-in Terminal backends
// ---------------------------------------------------------------------------

static BOOL ghosttyAvailable(void) {
  return findAppBundle(@[@"Ghostty"]) != nil || YMPFindBinary(@"ghostty") != nil;
}

static BOOL ghosttyLaunch(const YMPLaunchSpec *spec) {
  NSString *app = findAppBundle(@[@"Ghostty"]) ?: @"Ghostty";
  return runBlocking(@"/usr/bin/open", @[
    @"-W", @"-n", @"-a", app,
    @"--args",
    @"--quit-after-last-window-closed=true",
    @"-e", spec->yaziPath, chooserArg(spec), spec->startDir,
  ]);
}

static BOOL kittyAvailable(void) {
  return findAppBundle(@[@"kitty", @"Kitty"]) != nil || YMPFindBinary(@"kitty") != nil;
}

static BOOL kittyLaunch(const YMPLaunchSpec *spec) {
  NSString *bin = YMPFindBinary(@"kitty") ?: findAppExecutable(@[@"kitty", @"Kitty"], @"kitty");
  if (bin) {
    return runBlocking(bin, @[@"--single-instance=no", spec->yaziPath, chooserArg(spec), spec->startDir]);
  }
  NSString *app = findAppBundle(@[@"kitty", @"Kitty"]) ?: @"kitty";
  return runBlocking(@"/usr/bin/open", @[
    @"-W", @"-n", @"-a", app,
    @"--args", @"--single-instance=no", spec->yaziPath, chooserArg(spec), spec->startDir,
  ]);
}

static BOOL alacrittyAvailable(void) {
  return findAppBundle(@[@"Alacritty"]) != nil || YMPFindBinary(@"alacritty") != nil;
}

static BOOL alacrittyLaunch(const YMPLaunchSpec *spec) {
  NSString *bin = YMPFindBinary(@"alacritty") ?: findAppExecutable(@[@"Alacritty"], @"alacritty");
  if (bin) {
    return runBlocking(bin, @[@"-e", spec->yaziPath, chooserArg(spec), spec->startDir]);
  }
  NSString *app = findAppBundle(@[@"Alacritty"]) ?: @"Alacritty";
  return runBlocking(@"/usr/bin/open", @[
    @"-W", @"-n", @"-a", app,
    @"--args", @"-e", spec->yaziPath, chooserArg(spec), spec->startDir,
  ]);
}

static BOOL weztermAvailable(void) {
  return findAppBundle(@[@"WezTerm"]) != nil || YMPFindBinary(@"wezterm") != nil;
}

static BOOL weztermLaunch(const YMPLaunchSpec *spec) {
  NSString *bin = YMPFindBinary(@"wezterm") ?: findAppExecutable(@[@"WezTerm"], @"wezterm");
  if (bin) {
    return runBlocking(bin, @[
      @"start", @"--always-new-process", @"--", spec->yaziPath, chooserArg(spec), spec->startDir,
    ]);
  }
  NSString *app = findAppBundle(@[@"WezTerm"]) ?: @"WezTerm";
  return runBlocking(@"/usr/bin/open", @[
    @"-W", @"-n", @"-a", app,
    @"--args", @"start", @"--always-new-process", @"--", spec->yaziPath, chooserArg(spec), spec->startDir,
  ]);
}

static BOOL rioAvailable(void) {
  return findAppBundle(@[@"Rio"]) != nil || YMPFindBinary(@"rio") != nil;
}

static BOOL rioLaunch(const YMPLaunchSpec *spec) {
  NSString *bin = YMPFindBinary(@"rio") ?: findAppExecutable(@[@"Rio"], @"rio");
  if (bin) {
    return runBlocking(bin, @[@"-e", spec->yaziPath, chooserArg(spec), spec->startDir]);
  }
  NSString *app = findAppBundle(@[@"Rio"]) ?: @"Rio";
  return runBlocking(@"/usr/bin/open", @[
    @"-W", @"-n", @"-a", app,
    @"--args", @"-e", spec->yaziPath, chooserArg(spec), spec->startDir,
  ]);
}

static BOOL iterm2Available(void) {
  return findAppBundle(@[@"iTerm"]) != nil;
}

static BOOL iterm2Launch(const YMPLaunchSpec *spec) {
  return launchViaAppleScript(YES, spec);
}

static BOOL terminalAppAvailable(void) {
  return YES;
}

static BOOL terminalAppLaunch(const YMPLaunchSpec *spec) {
  return launchViaAppleScript(NO, spec);
}

static const YMPTerminalBackend kBackends[] = {
  {"ghostty",   "com.mitchellh.ghostty",   ghosttyAvailable,     ghosttyLaunch},
  {"kitty",     "net.kovidgoyal.kitty",    kittyAvailable,       kittyLaunch},
  {"alacritty", "org.alacritty",           alacrittyAvailable,   alacrittyLaunch},
  {"wezterm",   "com.github.wez.wezterm",  weztermAvailable,     weztermLaunch},
  {"rio",       "com.raphaelamorim.rio",   rioAvailable,         rioLaunch},
  {"iterm2",    "com.googlecode.iterm2",   iterm2Available,      iterm2Launch},
  {"terminal",  "com.apple.Terminal",      terminalAppAvailable, terminalAppLaunch},
};

static const size_t kBackendCount = sizeof(kBackends) / sizeof(kBackends[0]);

NSArray<NSString *> *YMPBuiltinTerminalBundleIDs(void) {
  NSMutableArray<NSString *> *ids = [NSMutableArray arrayWithCapacity:kBackendCount];
  for (size_t i = 0; i < kBackendCount; i++) {
    if (kBackends[i].bundleID) {
      [ids addObject:[NSString stringWithUTF8String:kBackends[i].bundleID]];
    }
  }
  return ids;
}

static const YMPTerminalBackend *detectTerminal(void) {
  for (size_t i = 0; i < kBackendCount; i++) {
    if (kBackends[i].isAvailable()) {
      return &kBackends[i];
    }
  }
  return &kBackends[kBackendCount - 1];
}

static const YMPTerminalBackend *resolveTerminal(YMPConfig *cfg) {
  if (cfg.terminal.length == 0 || [cfg.terminal caseInsensitiveCompare:@"auto"] == NSOrderedSame) {
    return detectTerminal();
  }
  for (size_t i = 0; i < kBackendCount; i++) {
    NSString *name = [NSString stringWithUTF8String:kBackends[i].name];
    if ([name caseInsensitiveCompare:cfg.terminal] == NSOrderedSame) {
      return &kBackends[i];
    }
  }
  YMPLogDebug(@"unknown terminal '%@', falling back to auto-detection", cfg.terminal);
  return detectTerminal();
}

BOOL YMPLaunchYazi(NSString *chooserFile, NSString *startDir, uint64_t runId) {
  YMPConfig *cfg = [YMPConfig sharedConfig];
  YMPLaunchSpec spec = {
    .yaziPath = cfg.yaziPath,
    .chooserFile = chooserFile,
    .startDir = startDir,
    .runId = runId,
  };

  if (cfg.terminalCmd.count > 0) {
    YMPLogDebug(@"using terminal backend: custom");
    NSMutableArray<NSString *> *expanded = [NSMutableArray arrayWithCapacity:cfg.terminalCmd.count];
    for (NSString *arg in cfg.terminalCmd) {
      NSString *s = [arg stringByReplacingOccurrencesOfString:@"{yazi}" withString:spec.yaziPath];
      s = [s stringByReplacingOccurrencesOfString:@"{chooser_file}" withString:spec.chooserFile];
      s = [s stringByReplacingOccurrencesOfString:@"{start_dir}" withString:spec.startDir];
      [expanded addObject:s];
    }
    NSString *program = expanded[0];
    NSArray<NSString *> *args = [expanded subarrayWithRange:NSMakeRange(1, expanded.count - 1)];
    return runBlocking(program, args);
  }

  const YMPTerminalBackend *backend = resolveTerminal(cfg);
  YMPLogDebug(@"using terminal backend: %s", backend->name);
  return backend->launch(&spec);
}
