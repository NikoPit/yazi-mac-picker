#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface YMPConfig : NSObject

@property(nonatomic, copy) NSString *terminal;
@property(nonatomic, copy, nullable) NSArray<NSString *> *terminalCmd;
@property(nonatomic, copy) NSString *yaziPath;
@property(nonatomic, copy) NSArray<NSString *> *blocklist;
@property(nonatomic, assign) BOOL debug;

+ (instancetype)sharedConfig;

@end

NSString *YMPHomeDirectory(void);
void YMPLogDebug(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

NS_ASSUME_NONNULL_END
