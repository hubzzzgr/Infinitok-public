#import "LiquidGlassChrome.h"
#import "BHIManager.h"
#import "InfinitokLog.h"
#import <objc/runtime.h>
#import <stdlib.h>
#import <string.h>

NSString * const InfinitokLiquidGlassPreferenceDidChange = @"InfinitokLiquidGlassPreferenceDidChange";

@interface InfinitokGlassChromeState : NSObject
@property(nonatomic, strong) NSNumber *originalBackground;
@property(nonatomic, weak) UIWindow *window;
@property(nonatomic) UIUserInterfaceStyle lastStyle;
@property(nonatomic) NSUInteger attempts;
@property(nonatomic) BOOL laidOut;
@property(nonatomic) BOOL loggedDetachedLayout;
@property(nonatomic) BOOL pending;
@property(nonatomic) BOOL updating;
@property(nonatomic) BOOL settingBackground;
@property(nonatomic) BOOL applied;
@end

@implementation InfinitokGlassChromeState
@end

static char GlassChromeStateKey;
static NSHashTable<UIView *> *glassTabBars;

BOOL InfinitokIsSettingLiquidGlassBackground(id bar) {
    InfinitokGlassChromeState *state = objc_getAssociatedObject(bar, &GlassChromeStateKey);
    return state.settingBackground;
}

static Ivar GlassBackingIvar(Class cls, const char *property, const char *underscored) {
    objc_property_t declaration = class_getProperty(cls, property);
    char *name = declaration ? property_copyAttributeValue(declaration, "V") : NULL;
    Ivar ivar = name ? class_getInstanceVariable(cls, name) : NULL;
    free(name);
    return ivar ?: class_getInstanceVariable(cls, property) ?: class_getInstanceVariable(cls, underscored);
}

static NSNumber *GlassBackgroundValue(UIView *bar) {
    Ivar ivar = GlassBackingIvar(bar.class, "liquidGlassFullBarBackgroundEnabled", "_liquidGlassFullBarBackgroundEnabled");
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    if (!type || (*type != 'B' && *type != 'c') || type[1]) return nil;

    ptrdiff_t offset = ivar_getOffset(ivar);
    if (offset < 0 || (size_t)offset >= class_getInstanceSize(bar.class)) return nil;
    unsigned char value = 0;
    memcpy(&value, (const char *)(__bridge const void *)bar + offset, sizeof(value));
    return @(value != 0);
}

static NSString *GlassChromeLayerType(UIView *bar) {
    Ivar ivar = GlassBackingIvar(bar.class, "liquidGlassChromeLayer", "_liquidGlassChromeLayer");
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    if (!type || *type != '@') return @"unavailable";

    id layer = object_getIvar(bar, ivar);
    return layer ? NSStringFromClass(object_getClass(layer)) : @"nil";
}

static UIUserInterfaceStyle GlassInterfaceStyle(UIView *bar) {
    UIUserInterfaceStyle style = bar.traitCollection.userInterfaceStyle;
    return style == UIUserInterfaceStyleUnspecified ? bar.window.traitCollection.userInterfaceStyle : style;
}

static BOOL GlassDiagnosticsEnabled(void) {
    return [BHIManager enableLiquidGlassTabBar] || InfinitokDebugLoggingEnabled();
}

static void GlassLogState(UIView *bar, NSString *phase) {
    ITLog("glassbar", @"%@ %@: attached=%d style=%ld bounds=%@ background ivar=%@ chrome layer=%@ uptime=%.3f s",
          NSStringFromClass(bar.class), phase, bar.window != nil, (long)GlassInterfaceStyle(bar),
          NSStringFromCGRect(bar.bounds), GlassBackgroundValue(bar) ?: @"unavailable",
          GlassChromeLayerType(bar), NSProcessInfo.processInfo.systemUptime);
}

static NSMethodSignature *GlassVoidMethod(Class cls, SEL selector, NSUInteger explicitArguments) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method || method_getNumberOfArguments(method) != explicitArguments + 2) return nil;
    NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    return signature.methodReturnType[0] == 'v' ? signature : nil;
}

static NSInvocation *GlassInvocation(UIView *bar, SEL selector, const char *supportedTypes) {
    NSMethodSignature *signature = GlassVoidMethod(bar.class, selector, 1);
    const char *argumentType = [signature getArgumentTypeAtIndex:2];
    if (!argumentType || !argumentType[0] || argumentType[1] || !strchr(supportedTypes, argumentType[0])) {
        ITLog("glassbar", @"-%@ unavailable or incompatible (argument %s)", NSStringFromSelector(selector), argumentType ?: "missing");
        return nil;
    }

    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = bar;
    invocation.selector = selector;
    return invocation;
}

static void GlassSetBackground(UIView *bar, InfinitokGlassChromeState *state, BOOL enabled) {
    SEL selector = NSSelectorFromString(@"setLiquidGlassFullBarBackgroundEnabled:");
    NSInvocation *invocation = GlassInvocation(bar, selector, "Bc");
    if (!invocation) return;

    unsigned char argument = enabled ? 1 : 0;
    state.settingBackground = YES;
    @try {
        [invocation setArgument:&argument atIndex:2];
        [invocation invoke];
    } @finally {
        state.settingBackground = NO;
    }
    GlassLogState(bar, enabled ? @"after background setter YES" : @"after background setter NO");
}

static void GlassUpdateChrome(UIView *bar, UIUserInterfaceStyle style) {
    SEL selector = NSSelectorFromString(@"updateLiquidGlassChromeWithInterfaceStyle:");
    NSInvocation *invocation = GlassInvocation(bar, selector, "iIlLqQ");
    if (!invocation) return;

    // NSInvocation copies the ABI width, and supported ARM64 targets are little-endian.
    uint64_t argument = (uint64_t)style;
    [invocation setArgument:&argument atIndex:2];
    [invocation invoke];
    GlassLogState(bar, @"after native chrome update");
}

static void GlassScheduleUpdate(UIView *bar, InfinitokGlassChromeState *state) {
    BOOL enabled = [BHIManager enableLiquidGlassTabBar];
    if (state.pending || state.updating || !state.laidOut || !bar.window || (!enabled && !state.applied)) return;

    UIUserInterfaceStyle style = GlassInterfaceStyle(bar);
    if (style != UIUserInterfaceStyleLight && style != UIUserInterfaceStyleDark) return;
    if (style != state.lastStyle) {
        state.lastStyle = style;
        state.attempts = 0;
    }
    if (enabled && state.attempts >= 2) return;

    state.pending = YES;
    __weak UIView *weakBar = bar;
    dispatch_async(dispatch_get_main_queue(), ^{
        state.pending = NO;
        UIView *view = weakBar;
        if (!view || !view.window || !state.laidOut || state.window != view.window) return;
        UIUserInterfaceStyle actualStyle = GlassInterfaceStyle(view);
        if (actualStyle != UIUserInterfaceStyleLight && actualStyle != UIUserInterfaceStyleDark) return;

        BOOL apply = [BHIManager enableLiquidGlassTabBar];
        if (!apply && !state.applied) return;
        if (state.lastStyle != actualStyle) {
            state.lastStyle = actualStyle;
            state.attempts = 0;
        }
        state.updating = YES;
        @try {
            NSNumber *background = GlassBackgroundValue(view);
            if (!apply) {
                if (state.originalBackground && ![background isEqual:state.originalBackground]) {
                    GlassSetBackground(view, state, state.originalBackground.boolValue);
                }
                GlassUpdateChrome(view, actualStyle);
                state.originalBackground = nil;
                state.applied = NO;
                state.attempts = 0;
                return;
            }

            state.attempts++;
            state.applied = YES;
            if (background && !background.boolValue) {
                if (!state.originalBackground) state.originalBackground = background;
                GlassSetBackground(view, state, YES);
            } else if (!background) {
                GlassLogState(view, @"background unreadable before sync");
            }
            GlassUpdateChrome(view, actualStyle);
        } @catch (NSException *exception) {
            ITError("glassbar", @"Chrome synchronization failed: %@", exception.name);
        } @finally {
            state.updating = NO;
        }

        NSNumber *background = GlassBackgroundValue(view);
        if (state.attempts < 2 && ((background && !background.boolValue) || [GlassChromeLayerType(view) isEqualToString:@"nil"])) {
            GlassScheduleUpdate(view, state);
        } else {
            state.attempts = 2;
        }
    });
}

static InfinitokGlassChromeState *GlassState(UIView *bar) {
    InfinitokGlassChromeState *state = objc_getAssociatedObject(bar, &GlassChromeStateKey);
    if (!state) {
        state = [InfinitokGlassChromeState new];
        objc_setAssociatedObject(bar, &GlassChromeStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [glassTabBars addObject:bar];
    }
    if (state.window != bar.window) {
        state.window = bar.window;
        state.laidOut = NO;
        state.attempts = 0;
    }
    return state;
}

void InfinitokInstallLiquidGlassChromeLifecycle(void) {
    static BOOL installed;
    if (installed) return;

    Class cls = objc_getClass("TTKTabBar");
    if (!cls || ![cls isSubclassOfClass:[UIView class]]) return;

    SEL layout = @selector(layoutSubviews);
    if (!GlassVoidMethod(cls, layout, 0)) {
        if (GlassDiagnosticsEnabled()) ITLog("glassbar", @"TTKTabBar layoutSubviews unavailable or incompatible");
        return;
    }
    installed = YES;
    glassTabBars = [NSHashTable weakObjectsHashTable];
    Method method = class_getInstanceMethod(cls, layout);
    IMP original = method_getImplementation(method);
    class_replaceMethod(cls, layout, imp_implementationWithBlock(^(UIView *bar) {
        ((void (*)(id, SEL))original)(bar, layout);
        if (!NSThread.isMainThread) return;
        InfinitokGlassChromeState *state = GlassState(bar);
        BOOL ready = bar.window != nil && !CGRectIsEmpty(bar.bounds);
        if (GlassDiagnosticsEnabled()) {
            if (ready && !state.laidOut) GlassLogState(bar, @"first attached layout");
            if (!bar.window && !state.loggedDetachedLayout) {
                state.loggedDetachedLayout = YES;
                GlassLogState(bar, @"layout before window attachment");
            }
        }
        state.laidOut = ready;
        GlassScheduleUpdate(bar, state);
    }), method_getTypeEncoding(method));

    SEL moved = @selector(didMoveToWindow);
    if (GlassVoidMethod(cls, moved, 0)) {
        Method method = class_getInstanceMethod(cls, moved);
        IMP original = method_getImplementation(method);
        class_replaceMethod(cls, moved, imp_implementationWithBlock(^(UIView *bar) {
            ((void (*)(id, SEL))original)(bar, moved);
            if (!NSThread.isMainThread) return;
            GlassState(bar);
            if (GlassDiagnosticsEnabled()) GlassLogState(bar, @"after native didMoveToWindow");
        }), method_getTypeEncoding(method));
    }

    SEL traits = @selector(traitCollectionDidChange:);
    NSMethodSignature *traitMethod = GlassVoidMethod(cls, traits, 1);
    const char *traitType = [traitMethod getArgumentTypeAtIndex:2];
    if (traitType && traitType[0] == '@') {
        Method method = class_getInstanceMethod(cls, traits);
        IMP original = method_getImplementation(method);
        class_replaceMethod(cls, traits, imp_implementationWithBlock(^(UIView *bar, UITraitCollection *previous) {
            ((void (*)(id, SEL, id))original)(bar, traits, previous);
            if (NSThread.isMainThread) GlassScheduleUpdate(bar, GlassState(bar));
        }), method_getTypeEncoding(method));
    }

    [NSNotificationCenter.defaultCenter addObserverForName:InfinitokLiquidGlassPreferenceDidChange
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *notification) {
        for (UIView *bar in glassTabBars.allObjects) {
            InfinitokGlassChromeState *state = GlassState(bar);
            state.attempts = 0;
            GlassScheduleUpdate(bar, state);
        }
    }];
}
