#import "OfflineVideoConfiguration.h"
#import "BHIManager.h"
#import "InfinitokLog.h"
#import <objc/message.h>
#import <objc/runtime.h>

static NSNumber *(^offlineCountReadback)(void);

void InfinitokInstallOfflineVideoCountHook(void) {
    if (offlineCountReadback) return;

    Class config = objc_getClass("AWEOfflineVideoConfigUtils");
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

    // Match TikTok's integer return type exactly. Keep zero and negative native sentinel values.
#define INFINITOK_OFFLINE_COUNT(TYPE) do { \
    TYPE (^hook)(id) = ^TYPE(id receiver) { \
        TYPE nativeCount = ((TYPE (*)(id, SEL))original)(receiver, selector); \
        NSNumber *requested = [BHIManager offlineVideoDownloadTarget]; \
        if (!requested) return nativeCount; \
        TYPE effective = nativeCount > 0 ? (TYPE)MIN(requested.unsignedLongLongValue, (uint64_t)nativeCount) : nativeCount; \
        NSNumber *reported = @(effective); \
        @synchronized (logLock) { \
            if (![requested isEqual:lastRequest] || ![reported isEqual:lastEffective]) { \
                lastRequest = requested; \
                lastEffective = reported; \
                ITLog("offline", @"+shouldDownloadCount requested=%@ native=%@ effective=%@", requested, @(nativeCount), reported); \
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
