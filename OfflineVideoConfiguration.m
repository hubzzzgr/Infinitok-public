#import "OfflineVideoConfiguration.h"
#import "BHIManager.h"
#import "InfinitokLog.h"
#import <objc/runtime.h>
#import <string.h>

static NSString * const OfflineSnapshotKey = @"offline_video_native_configuration";
static BOOL offlineTargetVerified;

static NSMethodSignature *OfflineMethodSignature(Class cls, SEL selector, NSUInteger arguments) {
    Method method = cls ? class_getClassMethod(cls, selector) : NULL;
    if (!method || method_getNumberOfArguments(method) != arguments + 2) return nil;
    return [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
}

static BOOL OfflineIsCountType(const char *type) {
    return type && type[0] && !type[1] && strchr("iIlLqQ", type[0]);
}

static BOOL OfflineIsBoolType(const char *type) {
    return type && (*type == 'B' || *type == 'c') && !type[1];
}

static NSInvocation *OfflineInvocation(Class cls, SEL selector, NSMethodSignature *signature) {
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = cls;
    invocation.selector = selector;
    return invocation;
}

static NSNumber *OfflineReadCount(Class cls, NSMethodSignature *signature) {
    NSInvocation *invocation = OfflineInvocation(cls, @selector(shouldDownloadCount), signature);
    [invocation invoke];
    uint64_t value = 0;
    [invocation getReturnValue:&value];
    if (value > NSIntegerMax) return nil;
    if (signature.methodReturnLength == 4 &&
        strchr("il", signature.methodReturnType[0]) && value > INT32_MAX) {
        return nil;
    }
    return @(value);
}

static BOOL OfflineCanSetCount(NSMethodSignature *signature, NSUInteger count) {
    const char *type = [signature getArgumentTypeAtIndex:2];
    NSUInteger size = 0;
    NSGetSizeAndAlignment(type, &size, NULL);
    if (size == 4) return count <= (strchr("il", type[0]) ? INT32_MAX : UINT32_MAX);
    return count <= NSIntegerMax;
}

static void OfflineWriteCount(Class cls, NSMethodSignature *signature, NSUInteger count) {
    // Supported iOS targets are little-endian. NSInvocation copies the argument's exact width.
    uint64_t argument = count;
    NSInvocation *invocation = OfflineInvocation(cls, @selector(setShouldDownloadCount:), signature);
    [invocation setArgument:&argument atIndex:2];
    [invocation invoke];
}

static void OfflineWriteAutoAdjust(Class cls, NSMethodSignature *signature, BOOL enabled) {
    char argument = enabled ? 1 : 0;
    NSInvocation *invocation = OfflineInvocation(cls, @selector(setAutoAdjustDownloadCountEnabled:), signature);
    [invocation setArgument:&argument atIndex:2];
    [invocation invoke];
}

NSNumber *InfinitokEffectiveOfflineVideoCount(void) {
    if (!offlineTargetVerified) return nil;
    Class config = NSClassFromString(@"AWEOfflineVideoConfigUtils");
    NSMethodSignature *getter = OfflineMethodSignature(config, @selector(shouldDownloadCount), 0);
    if (!OfflineIsCountType(getter.methodReturnType)) return nil;
    @try {
        return OfflineReadCount(config, getter);
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

void InfinitokApplyOfflineVideoTarget(void) {
    offlineTargetVerified = NO;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSNumber *requested = [BHIManager offlineVideoDownloadTarget];
    NSDictionary *previous = [defaults dictionaryForKey:OfflineSnapshotKey];
    if (!requested && !previous) return;

    Class config = NSClassFromString(@"AWEOfflineVideoConfigUtils");
    NSMethodSignature *countGetter = OfflineMethodSignature(config, @selector(shouldDownloadCount), 0);
    NSMethodSignature *countSetter = OfflineMethodSignature(config, @selector(setShouldDownloadCount:), 1);
    NSMethodSignature *autoSetter = OfflineMethodSignature(config, @selector(setAutoAdjustDownloadCountEnabled:), 1);
    SEL autoSelector = NSSelectorFromString(@"autoAdjustDownloadCountEnabled");
    NSMethodSignature *autoGetter = OfflineMethodSignature(config, autoSelector, 0);
    if (!OfflineIsBoolType(autoGetter.methodReturnType)) {
        autoSelector = NSSelectorFromString(@"isAutoAdjustDownloadCountEnabled");
        autoGetter = OfflineMethodSignature(config, autoSelector, 0);
    }
    if (!OfflineIsCountType(countGetter.methodReturnType) || !countSetter ||
        !OfflineIsCountType([countSetter getArgumentTypeAtIndex:2]) || countSetter.methodReturnType[0] != 'v' ||
        !OfflineIsBoolType(autoGetter.methodReturnType) || !autoSetter ||
        !OfflineIsBoolType([autoSetter getArgumentTypeAtIndex:2]) || autoSetter.methodReturnType[0] != 'v') {
        ITDebug("offline", @"AWEOfflineVideoConfigUtils count or auto-adjust methods unavailable");
        return;
    }

    @try {
        NSInvocation *autoInvocation = OfflineInvocation(config, autoSelector, autoGetter);
        [autoInvocation invoke];
        char autoAdjust = 0;
        [autoInvocation getReturnValue:&autoAdjust];
        NSNumber *current = OfflineReadCount(config, countGetter);

        if (previous) {
            NSNumber *original = previous[@"originalCount"];
            NSNumber *written = previous[@"writtenCount"];
            NSNumber *readback = previous[@"readbackCount"];
            // Preserve native changes made after our last readback.
            if (original && ([current isEqual:written] || [current isEqual:readback]) &&
                ![current isEqual:original] && OfflineCanSetCount(countSetter, original.unsignedIntegerValue)) {
                OfflineWriteCount(config, countSetter, original.unsignedIntegerValue);
                current = OfflineReadCount(config, countGetter);
            }
            if (autoAdjust && ![previous[@"originalAutoAdjust"] boolValue]) {
                OfflineWriteAutoAdjust(config, autoSetter, NO);
                autoAdjust = 0;
                current = OfflineReadCount(config, countGetter);
            }
            [defaults removeObjectForKey:OfflineSnapshotKey];
        }
        if (!requested || !current) return;

        // Re-read the app's storage-aware quantity after enabling its native adjustment.
        if (!autoAdjust) {
            [defaults setObject:@{@"originalCount": current, @"writtenCount": current, @"originalAutoAdjust": @NO}
                          forKey:OfflineSnapshotKey];
        }
        OfflineWriteAutoAdjust(config, autoSetter, YES);
        NSNumber *limit = OfflineReadCount(config, countGetter);
        if (!limit) return;
        NSUInteger candidate = MIN(requested.unsignedIntegerValue, MIN(current.unsignedIntegerValue, limit.unsignedIntegerValue));
        if (candidate == 0 || !OfflineCanSetCount(countSetter, candidate)) {
            offlineTargetVerified = YES;
            return;
        }

        [defaults setObject:@{@"originalCount": current, @"writtenCount": @(candidate), @"originalAutoAdjust": @(autoAdjust != 0)}
                      forKey:OfflineSnapshotKey];
        OfflineWriteCount(config, countSetter, candidate);
        NSNumber *effective = OfflineReadCount(config, countGetter);
        if (effective) {
            [defaults setObject:@{@"originalCount": current, @"writtenCount": @(candidate),
                                  @"readbackCount": effective, @"originalAutoAdjust": @(autoAdjust != 0)}
                          forKey:OfflineSnapshotKey];
            offlineTargetVerified = YES;
        }
        ITDebug("offline", @"Requested %@, submitted %lu, TikTok returned %@", requested, (unsigned long)candidate, effective);
    } @catch (NSException *exception) {
        ITError("offline", @"AWEOfflineVideoConfigUtils failed: %@", exception.name);
    }
}
