#import "terminal.h"
#import "config.h"

#include <sys/stat.h>
#include <unistd.h>

typedef enum {
  YMPLaunchOpenOnly,
  YMPLaunchDirectOrOpen,
  YMPLaunchAppleScriptITerm,
  YMPLaunchAppleScriptTerminal,
} YMPLaunchMode;

typedef struct {
  const char *name;
  const char *bundleID;
  const char *binaryName;
  const char *appNames[3];
  const char *prefixArgs[4];
  YMPLaunchMode mode;
} YMPTerminalBackend;

static const YMPTerminalBackend kBackends[] = {
  {
    .name = "ghostty",
    .bundleID = "com.mitchellh.ghostty",
    .binaryName = "ghostty",
    .appNames = {"Ghostty", NULL},
    .prefixArgs = {"--quit-after-last-window-closed=true", "-e", NULL},
    .mode = YMPLaunchOpenOnly,
  },
  {
    .name = "kitty",
    .bundleID = "net.kovidgoyal.kitty",
    .binaryName = "kitty",
    .appNames = {"kitty", "Kitty", NULL},
    .prefixArgs = {"--single-instance=no", NULL},
    .mode = YMPLaunchDirectOrOpen,
  },
  {
    .name = "alacritty",
    .bundleID = "org.alacritty",
    .binaryName = "alacritty",
    .appNames = {"Alacritty", NULL},
    .prefixArgs = {"-e", NULL},
    .mode = YMPLaunchDirectOrOpen,
  },
  {
    .name = "wezterm",
    .bundleID = "com.github.wez.wezterm",
    .binaryName = "wezterm",
    .appNames = {"WezTerm", NULL},
    .prefixArgs = {"start", "--always-new-process", "--", NULL},
    .mode = YMPLaunchDirectOrOpen,
  },
  {
    .name = "rio",
    .bundleID = "com.raphaelamorim.rio",
    .binaryName = "rio",
    .appNames = {"Rio", NULL},
    .prefixArgs = {"-e", NULL},
    .mode = YMPLaunchDirectOrOpen,
  },
  {
    .name = "iterm2",
    .bundleID = "com.googlecode.iterm2",
    .binaryName = NULL,
    .appNames = {"iTerm", NULL},
    .prefixArgs = {NULL},
    .mode = YMPLaunchAppleScriptITerm,
  },
  {
    .name = "terminal",
    .bundleID = "com.apple.Terminal",
    .binaryName = NULL,
    .appNames = {NULL},
    .prefixArgs = {NULL},
    .mode = YMPLaunchAppleScriptTerminal,
  },
};

static const size_t kBackendCount = sizeof(kBackends) / sizeof(kBackends[0]);

// ---------------------------------------------------------------------------
// Discovery & process execution helpers
// ---------------------------------------------------------------------------

static NSString *_Nullable findAppBundle(const char *const *appNames) {
  NSString *home = YMPHomeDirectory();
  NSArray<NSString *> *dirs = @[
    @"/Applications",
    @"/Applications/Nix Apps",
    @"/System/Applications/Utilities",
    [home stringByAppendingPathComponent:@"Applications"],
    [home stringByAppendingPathComponent:@"Applications/Home Manager Apps"],
  ];

  NSFileManager *fm = [NSFileManager defaultManager];
  for (NSString *dir in dirs) {
    for (size_t i = 0; appNames[i] != NULL; i++) {
      NSString *name = [NSString stringWithUTF8String:appNames[i]];
      NSString *bundle = [dir stringByAppendingPathComponent:[name stringByAppendingString:@".app"]];
      BOOL isDir = NO;
      if ([fm fileExistsAtPath:bundle isDirectory:&isDir] && isDir) {
        return bundle;
      }
    }
  }
  return nil;
}

static NSString *_Nullable findAppExecutable(const char *const *appNames, NSString *execName) {
  NSString *bundle = findAppBundle(appNames);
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

  NSString *user = NSUserName();
  if (user.length > 0) {
    [candidates addObject:[NSString stringWithFormat:@"/etc/profiles/per-user/%@/bin/%@", user, name]];
  }
  [candidates addObject:[@"/run/current-system/sw/bin" stringByAppendingPathComponent:name]];
  [candidates addObject:[@"/opt/homebrew/bin" stringByAppendingPathComponent:name]];
  [candidates addObject:[@"/usr/local/bin" stringByAppendingPathComponent:name]];

  const char *pathEnv = getenv("PATH");
  if (pathEnv && pathEnv[0] != '\0') {
    for (NSString *dir in [[NSString stringWithUTF8String:pathEnv] componentsSeparatedByString:@":"]) {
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

static NSString *shQuote(NSString *s) {
  return [NSString stringWithFormat:@"'%@'",
      [s stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

static NSString *appleScriptEscape(NSString *s) {
  NSString *escaped = [s stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
  return [escaped stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
}

static BOOL launchViaAppleScript(BOOL isITerm2, NSString *yaziPath, NSString *chooserFile,
                                 NSString *startDir, uint64_t runId) {
  pid_t pid = getpid();
  NSString *tmp = NSTemporaryDirectory();
  NSString *fifoPath = [tmp stringByAppendingPathComponent:
      [NSString stringWithFormat:@"yazi-mac-picker-fifo-%d-%llu", pid, runId]];
  NSString *scriptPath = [tmp stringByAppendingPathComponent:
      [NSString stringWithFormat:@"yazi-mac-picker-run-%d-%llu.sh", pid, runId]];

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
      shQuote(fifoPath), shQuote(yaziPath), shQuote(chooserFile), shQuote(startDir)];

  NSError *err = nil;
  if (![wrapper writeToFile:scriptPath atomically:YES encoding:NSUTF8StringEncoding error:&err]) {
    YMPLogDebug(@"failed to write wrapper script: %@", err.localizedDescription);
    [fm removeItemAtPath:fifoPath error:nil];
    return NO;
  }

  NSString *shCmd = [NSString stringWithFormat:@"/bin/sh %@", shQuote(scriptPath)];
  NSString *script = isITerm2
      ? [NSString stringWithFormat:
            @"tell application \"iTerm\"\n"
             "\tactivate\n"
             "\tcreate window with default profile command \"%@\"\n"
             "end tell",
            appleScriptEscape(shCmd)]
      : [NSString stringWithFormat:
            @"tell application \"Terminal\"\n"
             "\tactivate\n"
             "\tdo script \"exec %@; exit\"\n"
             "end tell",
            appleScriptEscape(shCmd)];

  YMPLogDebug(@"running osascript for terminal launch");
  BOOL launched = runBlocking(@"/usr/bin/osascript", @[@"-e", script]);
  if (launched) {
    (void)[NSData dataWithContentsOfFile:fifoPath];
  }

  [fm removeItemAtPath:fifoPath error:nil];
  [fm removeItemAtPath:scriptPath error:nil];
  return launched;
}

static BOOL backendAvailable(const YMPTerminalBackend *b) {
  if (b->mode == YMPLaunchAppleScriptTerminal) {
    return YES;
  }
  if (b->appNames[0] != NULL && findAppBundle(b->appNames) != nil) {
    return YES;
  }
  if (b->binaryName != NULL && YMPFindBinary([NSString stringWithUTF8String:b->binaryName]) != nil) {
    return YES;
  }
  return NO;
}

static BOOL launchBackend(const YMPTerminalBackend *b, NSString *yaziPath, NSString *chooserFile,
                          NSString *startDir, uint64_t runId) {
  if (b->mode == YMPLaunchAppleScriptITerm || b->mode == YMPLaunchAppleScriptTerminal) {
    return launchViaAppleScript(b->mode == YMPLaunchAppleScriptITerm, yaziPath, chooserFile,
                                startDir, runId);
  }

  NSMutableArray<NSString *> *cmdArgs = [NSMutableArray array];
  for (size_t i = 0; b->prefixArgs[i] != NULL; i++) {
    [cmdArgs addObject:[NSString stringWithUTF8String:b->prefixArgs[i]]];
  }
  [cmdArgs addObject:yaziPath];
  [cmdArgs addObject:[@"--chooser-file=" stringByAppendingString:chooserFile]];
  [cmdArgs addObject:startDir];

  if (b->mode == YMPLaunchDirectOrOpen && b->binaryName != NULL) {
    NSString *binName = [NSString stringWithUTF8String:b->binaryName];
    NSString *bin = YMPFindBinary(binName) ?: findAppExecutable(b->appNames, binName);
    if (bin) {
      return runBlocking(bin, cmdArgs);
    }
  }

  NSString *app = findAppBundle(b->appNames) ?: [NSString stringWithUTF8String:b->appNames[0]];
  NSMutableArray<NSString *> *openArgs =
      [NSMutableArray arrayWithObjects:@"-W", @"-n", @"-a", app, @"--args", nil];
  [openArgs addObjectsFromArray:cmdArgs];
  return runBlocking(@"/usr/bin/open", openArgs);
}

NSArray<NSString *> *YMPBuiltinTerminalBundleIDs(void) {
  NSMutableArray<NSString *> *ids = [NSMutableArray arrayWithCapacity:kBackendCount];
  for (size_t i = 0; i < kBackendCount; i++) {
    [ids addObject:[NSString stringWithUTF8String:kBackends[i].bundleID]];
  }
  return ids;
}

static const YMPTerminalBackend *detectTerminal(void) {
  for (size_t i = 0; i < kBackendCount; i++) {
    if (backendAvailable(&kBackends[i])) {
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

  if (cfg.terminalCmd.count > 0) {
    YMPLogDebug(@"using terminal backend: custom");
    NSMutableArray<NSString *> *expanded = [NSMutableArray arrayWithCapacity:cfg.terminalCmd.count];
    for (NSString *arg in cfg.terminalCmd) {
      NSString *s = [arg stringByReplacingOccurrencesOfString:@"{yazi}" withString:cfg.yaziPath];
      s = [s stringByReplacingOccurrencesOfString:@"{chooser_file}" withString:chooserFile];
      s = [s stringByReplacingOccurrencesOfString:@"{start_dir}" withString:startDir];
      [expanded addObject:s];
    }
    return runBlocking(expanded[0], [expanded subarrayWithRange:NSMakeRange(1, expanded.count - 1)]);
  }

  const YMPTerminalBackend *backend = resolveTerminal(cfg);
  YMPLogDebug(@"using terminal backend: %s", backend->name);
  return launchBackend(backend, cfg.yaziPath, chooserFile, startDir, runId);
}
