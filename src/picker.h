#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface YMPPickOptions : NSObject

@property(nonatomic, copy) NSString *startDir;
@property(nonatomic, assign) BOOL allowsMultiple;
@property(nonatomic, assign) BOOL canChooseFiles;
@property(nonatomic, assign) BOOL canChooseDirs;

@end

NSArray<NSString *> *YMPRunYaziPicker(YMPPickOptions *opts);

NS_ASSUME_NONNULL_END
