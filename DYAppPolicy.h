#pragma once
#import <Foundation/Foundation.h>

static NSString *const DYDefaultBundleID = @"com.apple.Preferences";

// 设置和插件共用一份规则。过滤器未配置时默认选择系统设置。
static inline BOOL DYAllowsBundle(NSString *bid) {
    if (![bid isKindOfClass:NSString.class] || !bid.length ||
        [bid isEqualToString:@"invalid.dydebugkit.unconfigured"] ||
        [bid rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) return NO;
    if (![bid hasPrefix:@"com.apple."]) return YES;
    return [bid isEqualToString:@"com.apple.mobilesafari"] ||
           [bid isEqualToString:@"com.apple.mobilenotes"] ||
           [bid isEqualToString:@"com.apple.Preferences"];
}
