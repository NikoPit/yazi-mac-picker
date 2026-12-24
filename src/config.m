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
      stringByAppendingPathComponent:@".config/yazi-mac-picker/config.toml"];
}

// ---------------------------------------------------------------------------
// Minimal TOML parser for flat key = value config files
// Supports booleans, basic/literal strings, and (possibly multiline) string
// arrays with comments.
// ---------------------------------------------------------------------------

typedef struct {
  const char *src;
  size_t len;
  size_t pos;
} YMPTomlParser;

static void skipWSAndComments(YMPTomlParser *p, BOOL skipNewlines) {
  while (p->pos < p->len) {
    char c = p->src[p->pos];
    if (c == ' ' || c == '\t' || c == '\r' || (skipNewlines && c == '\n')) {
      p->pos++;
    } else if (c == '#') {
      while (p->pos < p->len && p->src[p->pos] != '\n') {
        p->pos++;
      }
    } else {
      break;
    }
  }
}

static void skipToNextLine(YMPTomlParser *p) {
  while (p->pos < p->len && p->src[p->pos] != '\n') {
    p->pos++;
  }
  if (p->pos < p->len && p->src[p->pos] == '\n') {
    p->pos++;
  }
}

static NSString *_Nullable parseString(YMPTomlParser *p) {
  if (p->pos >= p->len) {
    return nil;
  }
  char quote = p->src[p->pos];
  if (quote != '"' && quote != '\'') {
    return nil;
  }
  p->pos++;

  NSMutableString *out = [NSMutableString string];
  while (p->pos < p->len) {
    char c = p->src[p->pos++];
    if (c == quote) {
      return out;
    }
    if (quote == '"' && c == '\\' && p->pos < p->len) {
      char esc = p->src[p->pos++];
      switch (esc) {
        case '\\': [out appendString:@"\\"]; break;
        case '"':  [out appendString:@"\""]; break;
        case 'n':  [out appendString:@"\n"]; break;
        case 'r':  [out appendString:@"\r"]; break;
        case 't':  [out appendString:@"\t"]; break;
        default:   [out appendFormat:@"%c", esc]; break;
      }
    } else {
      // Collect UTF-8 byte sequence safely.
      size_t start = p->pos - 1;
      while (p->pos < p->len) {
        char next = p->src[p->pos];
        if (next == quote || (quote == '"' && next == '\\')) {
          break;
        }
        p->pos++;
      }
      NSString *chunk = [[NSString alloc] initWithBytes:p->src + start
                                                 length:p->pos - start
                                               encoding:NSUTF8StringEncoding];
      if (chunk) {
        [out appendString:chunk];
      }
    }
  }
  return nil;
}

static NSArray<NSString *> *_Nullable parseStringArray(YMPTomlParser *p) {
  if (p->pos >= p->len || p->src[p->pos] != '[') {
    return nil;
  }
  p->pos++;

  NSMutableArray<NSString *> *items = [NSMutableArray array];
  for (;;) {
    skipWSAndComments(p, YES);
    if (p->pos >= p->len) {
      return nil;
    }
    if (p->src[p->pos] == ']') {
      p->pos++;
      return items;
    }
    NSString *str = parseString(p);
    if (!str) {
      return nil;
    }
    [items addObject:str];
    skipWSAndComments(p, YES);
    if (p->pos < p->len && p->src[p->pos] == ',') {
      p->pos++;
    } else if (p->pos < p->len && p->src[p->pos] == ']') {
      p->pos++;
      return items;
    } else {
      return nil;
    }
  }
}

static void applyTomlString(YMPConfig *cfg, NSString *content) {
  NSData *data = [content dataUsingEncoding:NSUTF8StringEncoding];
  if (!data) {
    return;
  }
  YMPTomlParser p = {.src = (const char *)data.bytes, .len = data.length, .pos = 0};

  while (p.pos < p.len) {
    skipWSAndComments(&p, YES);
    if (p.pos >= p.len) {
      break;
    }
    // Skip section headers if present.
    if (p.src[p.pos] == '[') {
      skipToNextLine(&p);
      continue;
    }

    size_t keyStart = p.pos;
    while (p.pos < p.len) {
      char c = p.src[p.pos];
      if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
          (c >= '0' && c <= '9') || c == '_' || c == '-') {
        p.pos++;
      } else {
        break;
      }
    }
    if (p.pos == keyStart) {
      skipToNextLine(&p);
      continue;
    }
    NSString *key = [[NSString alloc] initWithBytes:p.src + keyStart
                                             length:p.pos - keyStart
                                           encoding:NSUTF8StringEncoding];

    skipWSAndComments(&p, NO);
    if (p.pos >= p.len || p.src[p.pos] != '=') {
      skipToNextLine(&p);
      continue;
    }
    p.pos++;
    skipWSAndComments(&p, NO);

    if ([key isEqualToString:@"terminal"]) {
      NSString *val = parseString(&p);
      if (val) {
        cfg.terminal = val;
      }
    } else if ([key isEqualToString:@"yazi_path"]) {
      NSString *val = parseString(&p);
      if (val) {
        cfg.yaziPath = val;
      }
    } else if ([key isEqualToString:@"terminal_cmd"]) {
      NSArray<NSString *> *val = parseStringArray(&p);
      if (val) {
        cfg.terminalCmd = val;
      }
    } else if ([key isEqualToString:@"blocklist"]) {
      NSArray<NSString *> *val = parseStringArray(&p);
      if (val) {
        cfg.blocklist = val;
      }
    } else if ([key isEqualToString:@"debug"]) {
      if (p.pos + 4 <= p.len && strncmp(p.src + p.pos, "true", 4) == 0) {
        cfg.debug = YES;
        p.pos += 4;
      } else if (p.pos + 5 <= p.len && strncmp(p.src + p.pos, "false", 5) == 0) {
        cfg.debug = NO;
        p.pos += 5;
      }
    }
    skipToNextLine(&p);
  }
}

+ (instancetype)loadConfig {
  YMPConfig *cfg = [self defaultConfig];

  NSString *path = YMPConfigPath();
  if (path) {
    NSString *content = [NSString stringWithContentsOfFile:path
                                                  encoding:NSUTF8StringEncoding
                                                     error:nil];
    if (content) {
      applyTomlString(cfg, content);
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
