#import "config.h"
#import "terminal.h"

#include <fcntl.h>
#include <stdarg.h>
#include <unistd.h>

@implementation YMPConfig

+ (instancetype)defaultConfig {
  YMPConfig *cfg = [[YMPConfig alloc] init];
  cfg.terminal = @"auto";
  cfg.terminalCmd = nil;
  cfg.yaziPath = @"";
  cfg.blocklist = YMPBuiltinTerminalBundleIDs();
  cfg.debug = NO;
  return cfg;
}

static NSString *_Nullable YMPConfigPath(void) {
  const char *home = getenv("HOME");
  if (!home || home[0] == '\0') {
    return nil;
  }
  return [[NSString stringWithUTF8String:home]
      stringByAppendingPathComponent:@".config/yazi-mac-picker/config.json"];
}

static NSArray<NSString *> *_Nullable stringArrayFromJSON(id val) {
  if (![val isKindOfClass:[NSArray class]]) {
    return nil;
  }
  NSMutableArray<NSString *> *out = [NSMutableArray array];
  for (id item in (NSArray *)val) {
    if (![item isKindOfClass:[NSString class]]) {
      return nil;
    }
    [out addObject:item];
  }
  return out;
}

+ (instancetype)loadConfig {
  YMPConfig *cfg = [self defaultConfig];

  NSString *path = YMPConfigPath();
  NSData *data = path ? [NSData dataWithContentsOfFile:path] : nil;
  if (data) {
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([json isKindOfClass:[NSDictionary class]]) {
      NSDictionary *dict = (NSDictionary *)json;
      if ([dict[@"terminal"] isKindOfClass:[NSString class]]) {
        cfg.terminal = dict[@"terminal"];
      }
      if ([dict[@"yazi_path"] isKindOfClass:[NSString class]]) {
        cfg.yaziPath = dict[@"yazi_path"];
      }
      NSArray<NSString *> *terminalCmd = stringArrayFromJSON(dict[@"terminal_cmd"]);
      if (terminalCmd) {
        cfg.terminalCmd = terminalCmd;
      }
      NSArray<NSString *> *blocklist = stringArrayFromJSON(dict[@"blocklist"]);
      if (blocklist) {
        cfg.blocklist = blocklist;
      }
      if ([dict[@"debug"] isKindOfClass:[NSNumber class]]) {
        cfg.debug = [dict[@"debug"] boolValue];
      }
    }
  }

  const char *debugEnv = getenv("YAZI_PICKER_DEBUG");
  if (debugEnv && strcmp(debugEnv, "1") == 0) {
    cfg.debug = YES;
  }

  if (cfg.yaziPath.length == 0) {
    NSString *found = YMPFindBinary(@"yazi");
    cfg.yaziPath = found ?: @"yazi";
  }

  return cfg;
}

+ (instancetype)sharedConfig {
  static YMPConfig *instance = nil;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    instance = [self loadConfig];
  });
  return instance;
}

@end

void YMPLogDebug(NSString *format, ...) {
  if (![YMPConfig sharedConfig].debug) {
    return;
  }

  va_list args;
  va_start(args, format);
  NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
  va_end(args);

  NSString *line = [NSString stringWithFormat:@"[pid=%d] %@\n", getpid(), msg];
  NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
  if (!data) {
    return;
  }

  int fd = open("/tmp/yazi-mac-picker.log", O_WRONLY | O_CREAT | O_APPEND, 0644);
  if (fd >= 0) {
    ssize_t unused = write(fd, data.bytes, data.length);
    (void)unused;
    close(fd);
  }
}
