#import "OfflineVideoConfiguration.h"
#import "BHIManager.h"
#import "InfinitokLog.h"
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <string.h>

static NSNumber *(^offlineCountReadback)(void);

static BOOL OfflineDiagnosticsEnabled(void) {
    return InfinitokDebugLoggingEnabled() || [BHIManager offlineVideoDownloadTarget] != nil;
}

static NSString *OfflineCallerFrame(NSNumber *address) {
    uintptr_t pc = address.unsignedLongLongValue;
    Dl_info image = {0};
    if (!dladdr((const void *)pc, &image) || !image.dli_fname) {
        return [NSString stringWithFormat:@"0x%llx", address.unsignedLongLongValue];
    }

    const char *basename = strrchr(image.dli_fname, '/');
    basename = basename ? basename + 1 : image.dli_fname;
    if (image.dli_sname && image.dli_saddr) {
        return [NSString stringWithFormat:@"%s %s+0x%lx", basename, image.dli_sname,
                (unsigned long)(pc - (uintptr_t)image.dli_saddr)];
    }
    return [NSString stringWithFormat:@"%s+0x%lx", basename, (unsigned long)(pc - (uintptr_t)image.dli_fbase)];
}

static NSNumber *OfflineTierQuantity(id value) {
    if ([value isKindOfClass:[NSNumber class]]) return value;
    if (![value isKindOfClass:[NSString class]] || [value length] > 20) return nil;

    NSScanner *scanner = [NSScanner scannerWithString:value];
    long long quantity = 0;
    if (![scanner scanLongLong:&quantity] || !scanner.isAtEnd || quantity < 0) return nil;
    return @(quantity);
}

static void OfflineLogTier(NSString *returnType, NSString *runtimeType, NSNumber *quantity) {
    NSArray<NSNumber *> *addresses = NSThread.callStackReturnAddresses;
    NSUInteger first = MIN(addresses.count, 2);
    if (first == addresses.count) return;

    static NSMutableSet<NSString *> *seenCallers;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ seenCallers = [NSMutableSet new]; });
    NSString *key = [NSString stringWithFormat:@"%@|%@", runtimeType, addresses[first]];
    @synchronized (seenCallers) {
        if (seenCallers.count >= 12 || [seenCallers containsObject:key]) return;
        [seenCallers addObject:key];
    }

    NSMutableArray<NSString *> *callers = [NSMutableArray array];
    for (NSUInteger i = first; i < MIN(addresses.count, first + 6); i++) {
        [callers addObject:OfflineCallerFrame(addresses[i])];
    }
    ITLog("offline", @"+currentDownloadTierForTracker encoding=%@ runtime type=%@ numeric value=%@ callers=%@",
          returnType, runtimeType, quantity ?: @"unavailable", [callers componentsJoinedByString:@" <- "]);
}

static void OfflineInstallTierDiagnostics(Class config) {
    static BOOL installed;
    if (installed || !config) return;

    SEL selector = NSSelectorFromString(@"currentDownloadTierForTracker");
    Method method = class_getClassMethod(config, selector);
    if (!method || method_getNumberOfArguments(method) != 2) {
        if (OfflineDiagnosticsEnabled()) ITLog("offline", @"+currentDownloadTierForTracker unavailable");
        return;
    }

    IMP original = method_getImplementation(method);
    char returnType[16] = {0};
    method_getReturnType(method, returnType, sizeof(returnType));
    NSString *encoding = [NSString stringWithUTF8String:returnType] ?: @"unavailable";
    Class meta = object_getClass(config);

#define INFINITOK_TRACE_TIER(TYPE) do { \
    TYPE (^trace)(id) = ^TYPE(id receiver) { \
        TYPE value = ((TYPE (*)(id, SEL))original)(receiver, selector); \
        if (OfflineDiagnosticsEnabled()) OfflineLogTier(encoding, @"scalar", @(value)); \
        return value; \
    }; \
    class_replaceMethod(meta, selector, imp_implementationWithBlock(trace), method_getTypeEncoding(method)); \
} while (0)

    switch (returnType[0]) {
        case '@': {
            if (returnType[1] == '?') return;
            id (^trace)(id) = ^id(id receiver) {
                id value = ((id (*)(id, SEL))original)(receiver, selector);
                if (OfflineDiagnosticsEnabled()) {
                    NSString *type = value ? NSStringFromClass(object_getClass(value)) : @"nil";
                    OfflineLogTier(encoding, type, OfflineTierQuantity(value));
                }
                return value;
            };
            class_replaceMethod(meta, selector, imp_implementationWithBlock(trace), method_getTypeEncoding(method));
            break;
        }
        case 'c': INFINITOK_TRACE_TIER(signed char); break;
        case 'C': INFINITOK_TRACE_TIER(unsigned char); break;
        case 's': INFINITOK_TRACE_TIER(short); break;
        case 'S': INFINITOK_TRACE_TIER(unsigned short); break;
        case 'i': INFINITOK_TRACE_TIER(int); break;
        case 'I': INFINITOK_TRACE_TIER(unsigned int); break;
        case 'l': INFINITOK_TRACE_TIER(long); break;
        case 'L': INFINITOK_TRACE_TIER(unsigned long); break;
        case 'q': INFINITOK_TRACE_TIER(long long); break;
        case 'Q': INFINITOK_TRACE_TIER(unsigned long long); break;
        default:
            if (OfflineDiagnosticsEnabled()) ITLog("offline", @"+currentDownloadTierForTracker unsupported return encoding %@", encoding);
            return;
    }

#undef INFINITOK_TRACE_TIER

    installed = YES;
}


void InfinitokInstallOfflineVideoCountHook(void) {
    Class config = objc_getClass("AWEOfflineVideoConfigUtils");
    OfflineInstallTierDiagnostics(config);
    if (offlineCountReadback) return;

    SEL selector = @selector(shouldDownloadCount);
    Method method = config ? class_getClassMethod(config, selector) : NULL;
    if (!method || method_getNumberOfArguments(method) != 2) {
        ITDebug("offline", @"+[AWEOfflineVideoConfigUtils shouldDownloadCount] unavailable");
        return;
    }

    IMP original = method_getImplementation(method);
    char returnType[8] = {0};
    method_getReturnType(method, returnType, sizeof(returnType));
    NSObject *logLock = [NSObject new];
    __block NSNumber *lastRequest;
    __block NSNumber *lastEffective;

    // The native quantity is the largest count we can verify for this call.
    // Preserve native sentinel values and leave unverified requests to TikTok.
#define INFINITOK_OFFLINE_COUNT(TYPE) do { \
    TYPE (^hook)(id) = ^TYPE(id receiver) { \
        TYPE nativeCount = ((TYPE (*)(id, SEL))original)(receiver, selector); \
        NSNumber *requested = [BHIManager offlineVideoDownloadTarget]; \
        if (!requested) return nativeCount; \
        BOOL supported = nativeCount > 0 && requested.unsignedLongLongValue <= (uint64_t)nativeCount; \
        TYPE effective = supported ? (TYPE)requested.unsignedLongLongValue : nativeCount; \
        NSNumber *reported = @(effective); \
        @synchronized (logLock) { \
            if (![requested isEqual:lastRequest] || ![reported isEqual:lastEffective]) { \
                lastRequest = requested; \
                lastEffective = reported; \
                ITLog("offline", @"+shouldDownloadCount encoding=%s requested=%@ native=%@ effective=%@ decision=%@", \
                      method_getTypeEncoding(method), requested, @(nativeCount), reported, \
                      supported ? @"configured count" : @"native count (request unavailable or above verified quantity)"); \
            } \
        } \
        return effective; \
    }; \
    class_replaceMethod(object_getClass(config), selector, imp_implementationWithBlock(hook), method_getTypeEncoding(method)); \
    offlineCountReadback = ^NSNumber *{ \
        return @(((TYPE (*)(id, SEL))objc_msgSend)(config, selector)); \
    }; \
} while (0)

    switch (returnType[0]) {
        case 'i': INFINITOK_OFFLINE_COUNT(int); break;
        case 'I': INFINITOK_OFFLINE_COUNT(unsigned int); break;
        case 'l': INFINITOK_OFFLINE_COUNT(long); break;
        case 'L': INFINITOK_OFFLINE_COUNT(unsigned long); break;
        case 'q': INFINITOK_OFFLINE_COUNT(long long); break;
        case 'Q': INFINITOK_OFFLINE_COUNT(unsigned long long); break;
        default:
            ITDebug("offline", @"+shouldDownloadCount unsupported return type %s", returnType);
            break;
    }

#undef INFINITOK_OFFLINE_COUNT
}

NSNumber *InfinitokEffectiveOfflineVideoCount(void) {
    InfinitokInstallOfflineVideoCountHook();
    if (!offlineCountReadback) return nil;

    @try {
        NSNumber *value = offlineCountReadback();
        return [value compare:@0] == NSOrderedAscending ? nil : value;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}
