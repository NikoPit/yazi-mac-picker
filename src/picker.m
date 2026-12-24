#import "picker.h"
#import "config.h"
#import "terminal.h"

#include <stdatomic.h>
#include <unistd.h>

@implementation YMPPickOptions
@end

static _Atomic uint64_t gCounter = 0;

NSArray<NSString *> *YMPRunYaziPicker(YMPPickOptions *opts) {
  uint64_t runId = atomic_fetch_add_explicit(&gCounter, 1, memory_order_relaxed);
  NSString *chooserFile = [NSTemporaryDirectory() stringByAppendingPathComponent:
      [NSString stringWithFormat:@"yazi-mac-picker-%d-%llu.txt", getpid(), runId]];

  NSFileManager *fm = [NSFileManager defaultManager];
  [fm removeItemAtPath:chooserFile error:nil];

  NSString *startDir = opts.startDir;
  BOOL isDir = NO;
  if (!startDir || ![fm fileExistsAtPath:startDir isDirectory:&isDir] || !isDir) {
    startDir = YMPHomeDirectory();
  }

  if (!YMPLaunchYazi(chooserFile, startDir, runId)) {
    [fm removeItemAtPath:chooserFile error:nil];
    return @[];
  }

  NSString *raw = [NSString stringWithContentsOfFile:chooserFile
                                            encoding:NSUTF8StringEncoding
                                               error:nil];
  [fm removeItemAtPath:chooserFile error:nil];
  if (!raw) {
    return @[];
  }

  NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
  NSMutableArray<NSString *> *paths = [NSMutableArray array];
  for (NSString *line in [raw componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
    NSString *trimmed = [line stringByTrimmingCharactersInSet:ws];
    if (trimmed.length == 0) {
      continue;
    }
    BOOL entryIsDir = NO;
    BOOL exists = [fm fileExistsAtPath:trimmed isDirectory:&entryIsDir];
    if ((exists && entryIsDir) ? !opts.canChooseDirs : !opts.canChooseFiles) {
      continue;
    }
    [paths addObject:trimmed];
  }

  if (!opts.allowsMultiple && paths.count > 1) {
    [paths removeObjectsInRange:NSMakeRange(1, paths.count - 1)];
  }

  YMPLogDebug(@"picked %lu path(s): %@", (unsigned long)paths.count, paths);
  return paths;
}
