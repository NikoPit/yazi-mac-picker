#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

NSArray<NSString *> *YMPBuiltinTerminalBundleIDs(void);
NSString *_Nullable YMPFindBinary(NSString *name);
BOOL YMPLaunchYazi(NSString *chooserFile, NSString *startDir, uint64_t runId);

NS_ASSUME_NONNULL_END
