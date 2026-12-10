#import "OfflineVideoConfiguration.h"
#import "InfinitokLog.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <string.h>

static Class OfflinePickerClass(void) {
    Class cls = objc_getClass("AWEOfflineVideoSettingViewController");
    return [cls isSubclassOfClass:[UIViewController class]] ? cls : Nil;
}

static Method OfflineMethod(Class cls, SEL selector, NSUInteger argumentCount, const char *types) {
    Method method = cls ? class_getInstanceMethod(cls, selector) : NULL;
    if (!method || method_getNumberOfArguments(method) != argumentCount + 2) return NULL;

    char encoding[16] = {0};
    method_getReturnType(method, encoding, sizeof(encoding));
    if (encoding[0] != types[0] || (types[0] == '@' && encoding[1] == '?')) return NULL;
    for (NSUInteger i = 0; i < argumentCount; i++) {
        method_getArgumentType(method, (unsigned int)i + 2, encoding, sizeof(encoding));
        if (encoding[0] != types[i + 1]) return NULL;
    }
    return method;
}

static NSNumber *OfflineRowCount(id message) {
    SEL selector = NSSelectorFromString(@"downloadCount");
    if (!OfflineMethod(object_getClass(message), selector, 0, "i")) return nil;
    return @(((int (*)(id, SEL))objc_msgSend)(message, selector));
}

void InfinitokInstallOfflineVideoDiagnostics(void) {
    static BOOL installedRows, installedApply, installedDownload, installedStorage, installedNormalizer;
    Class model = objc_getClass("AWEOfflineVideoSettingViewModel");
    Class picker = OfflinePickerClass();

    SEL rows = NSSelectorFromString(@"downloadCountMessageArray");
    Method rowsMethod = OfflineMethod(model, rows, 0, "@");
    if (!installedRows && rowsMethod) {
        IMP original = method_getImplementation(rowsMethod);
        class_replaceMethod(model, rows, imp_implementationWithBlock(^id(id receiver) {
            id result = ((id (*)(id, SEL))original)(receiver, rows);
            if (InfinitokDebugLoggingEnabled() && [result isKindOfClass:[NSArray class]]) {
                NSMutableArray *counts = [NSMutableArray array];
                for (id message in result) [counts addObject:OfflineRowCount(message) ?: @"unavailable"];
                static NSArray *previous;
                @synchronized (model) {
                    if (![counts isEqualToArray:previous]) {
                        previous = [counts copy];
                        ITLog("offline", @"Native picker rows %@", counts);
                    }
                }
            }
            return result;
        }), method_getTypeEncoding(rowsMethod));
        installedRows = YES;
    }

    SEL apply = NSSelectorFromString(@"p_applyDownloadCountMessage:");
    Method applyMethod = OfflineMethod(picker, apply, 1, "q@");
    if (!installedApply && applyMethod) {
        IMP original = method_getImplementation(applyMethod);
        class_replaceMethod(picker, apply, imp_implementationWithBlock(^long long(id receiver, id message) {
            long long effective = ((long long (*)(id, SEL, id))original)(receiver, apply, message);
            ITDebug("offline", @"Native picker applied row %@ and returned %lld", OfflineRowCount(message), effective);
            return effective;
        }), method_getTypeEncoding(applyMethod));
        installedApply = YES;
    }

    SEL download = NSSelectorFromString(@"downloadButtonClick");
    Method downloadMethod = OfflineMethod(picker, download, 0, "v");
    if (!installedDownload && downloadMethod) {
        IMP original = method_getImplementation(downloadMethod);
        class_replaceMethod(picker, download, imp_implementationWithBlock(^(id receiver) {
            ITDebug("offline", @"Native picker confirmed");
            ((void (*)(id, SEL))original)(receiver, download);
        }), method_getTypeEncoding(downloadMethod));
        installedDownload = YES;
    }

    Class config = objc_getClass("AWEOfflineVideoConfigUtils");
    Class meta = config ? object_getClass(config) : Nil;
    SEL normalize = NSSelectorFromString(@"getFinalCountWithCount:");
    Method normalizeMethod = OfflineMethod(meta, normalize, 1, "ii");
    if (!installedNormalizer && normalizeMethod) {
        IMP original = method_getImplementation(normalizeMethod);
        class_replaceMethod(meta, normalize, imp_implementationWithBlock(^int(id receiver, int count) {
            int result = ((int (*)(id, SEL, int))original)(receiver, normalize, count);
            if (InfinitokDebugLoggingEnabled() && result != count) {
                ITLog("offline", @"Native normalization %d → %d", count, result);
            }
            return result;
        }), method_getTypeEncoding(normalizeMethod));
        installedNormalizer = YES;
    }

    SEL store = NSSelectorFromString(@"setShouldDownloadCount:");
    Method storeMethod = OfflineMethod(meta, store, 1, "vq");
    if (!installedStorage && storeMethod) {
        IMP original = method_getImplementation(storeMethod);
        class_replaceMethod(meta, store, imp_implementationWithBlock(^(id receiver, long long target) {
            ITDebug("offline", @"Native storage setter received target %lld", target);
            ((void (*)(id, SEL, long long))original)(receiver, store, target);
        }), method_getTypeEncoding(storeMethod));
        installedStorage = YES;
    }
}

BOOL InfinitokOpenOfflineVideoPicker(UIViewController *presenter) {
    InfinitokInstallOfflineVideoDiagnostics();
    Class picker = OfflinePickerClass();
    Class model = objc_getClass("AWEOfflineVideoSettingViewModel");
    if (!presenter.navigationController ||
        !OfflineMethod(picker, NSSelectorFromString(@"downloadButtonClick"), 0, "v") ||
        !OfflineMethod(model, NSSelectorFromString(@"downloadCountMessageArray"), 0, "@")) {
        ITLog("offline", @"Native Offline Videos picker unavailable or incompatible");
        return NO;
    }

    @try {
        UIViewController *controller = [[picker alloc] init];
        if (!controller) return NO;
        [controller loadViewIfNeeded];
        if (!controller.view) return NO;
        [presenter.navigationController pushViewController:controller animated:YES];
        ITLog("offline", @"Opened TikTok's Offline Videos picker");
        return YES;
    } @catch (NSException *exception) {
        ITError("offline", @"Could not open native picker: %@", exception.name);
        return NO;
    }
}
