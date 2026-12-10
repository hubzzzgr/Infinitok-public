#import "LiquidGlassChrome.h"
#import "BHIManager.h"
#import "InfinitokLog.h"
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach/mach.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <string.h>

// Swift passes the class context in x20 for both routines.
typedef bool __attribute__((swiftcall)) GlassPredicate(void *context __attribute__((swift_context)));

static GlassPredicate *originalGlassGate;
static GlassPredicate *glassEligibilityCheck;

static bool __attribute__((swiftcall)) GlassGateFromDataSlot(void *context __attribute__((swift_context))) {
    bool native = originalGlassGate(context);
    bool eligible = native || glassEligibilityCheck(context);
    static dispatch_once_t logged;
    dispatch_once(&logged, ^{
        ITLog("glassbar", @"Swift data-slot gate evaluated: native=%d eligible=%d", native, eligible);
    });
    return eligible;
}

static BOOL glassEnabledAtLaunch;

static BOOL GlassLogEnabled(void) {
    return glassEnabledAtLaunch || InfinitokDebugLoggingEnabled();
}

static BOOL GlassMatchIMP(Class cls, SEL selector, BOOL classMethod, NSInteger slide, uintptr_t address) {
    Method method = classMethod ? class_getClassMethod(cls, selector) : class_getInstanceMethod(cls, selector);
    return method && (uintptr_t)method_getImplementation(method) == address + slide;
}

static BOOL GlassImageContains(const struct mach_header_64 *image, uintptr_t address, size_t size, vm_prot_t access) {
    if (image->magic != MH_MAGIC_64 || image->cputype != CPU_TYPE_ARM64) return NO;
    const uint8_t *cursor = (const uint8_t *)(image + 1);
    const uint8_t *end = cursor + image->sizeofcmds;
    for (uint32_t i = 0; i < image->ncmds; i++) {
        if ((size_t)(end - cursor) < sizeof(struct load_command)) return NO;
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmdsize < sizeof(*command) || command->cmdsize > (size_t)(end - cursor)) return NO;
        if (command->cmd == LC_SEGMENT_64 && command->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
            if ((segment->initprot & access) == access && address >= segment->vmaddr &&
                size <= segment->vmsize && address - segment->vmaddr <= segment->vmsize - size) {
                return YES;
            }
        }
        cursor += command->cmdsize;
    }
    return NO;
}

static int64_t GlassSignExtend(uint32_t value, uint32_t signBit) {
    return (int64_t)(value ^ signBit) - signBit;
}

static uintptr_t GlassBranchTarget(uintptr_t pc, uint32_t instruction) {
    return pc + GlassSignExtend(instruction & 0x03ffffff, 0x02000000) * 4;
}

static uint32_t GlassReadInstruction(const struct mach_header_64 *image, uintptr_t pc, NSInteger slide) {
    if (pc % sizeof(uint32_t) ||
        !GlassImageContains(image, pc, sizeof(uint32_t), VM_PROT_READ | VM_PROT_EXECUTE)) return 0;
    return *(const uint32_t *)(pc + slide);
}

// Recognize an ARM64 linker thunk and read its rebased pointer slot.
// An arbitrary function body is never executed as part of the lookup.
static uintptr_t GlassReadVeneerTarget(const struct mach_header_64 *image, uintptr_t pc,
                                       NSInteger slide, uintptr_t *pointerSlot) {
    uint32_t first = GlassReadInstruction(image, pc, slide);
    if ((first & 0xfc000000) == 0x14000000) return GlassBranchTarget(pc, first);
    if ((first & 0x9f000000) != 0x90000000) return 0;

    unsigned addressRegister = first & 31;
    if (addressRegister < 8 || addressRegister > 17) return 0;
    uint32_t pages = ((first >> 5) & 0x7ffff) << 2 | ((first >> 29) & 3);
    uintptr_t address = (pc & ~(uintptr_t)0xfff) + GlassSignExtend(pages, 0x100000) * 4096;

    pc += sizeof(uint32_t);
    uint32_t next = GlassReadInstruction(image, pc, slide);
    if ((next & 0xff800000) == 0x91000000) {
        if (((next >> 5) & 31) != addressRegister || (next & 31) != addressRegister) return 0;
        address += ((next >> 10) & 0xfff) << ((next & (1u << 22)) ? 12 : 0);
        pc += sizeof(uint32_t);
        next = GlassReadInstruction(image, pc, slide);
    }

    uintptr_t slot = 0;
    if ((next & 0xffc00000) == 0xf9400000) {
        unsigned branchRegister = next & 31;
        if (((next >> 5) & 31) != addressRegister || branchRegister < 8 || branchRegister > 17) return 0;
        slot = address + ((next >> 10) & 0xfff) * sizeof(uintptr_t);
        if (slot % sizeof(uintptr_t) || !GlassImageContains(image, slot, sizeof(uintptr_t), VM_PROT_READ)) return 0;
        uintptr_t target = *(const uintptr_t *)(slot + slide);
        if (!target) return 0;
        address = target - slide;
        addressRegister = branchRegister;
        next = GlassReadInstruction(image, pc + sizeof(uint32_t), slide);
    }

    uint32_t branch = 0xd61f0000 | addressRegister << 5;
    if (next != branch) return 0;
    if (pointerSlot) *pointerSlot = slot;
    return address;
}

static uintptr_t GlassResolveCall(const struct mach_header_64 *image, uintptr_t address,
                                  uintptr_t verifiedEntry, NSInteger slide) {
    for (NSUInteger hop = 0; hop < 4; hop++) {
        if (address == verifiedEntry) return address;
        if (!GlassReadInstruction(image, address, slide)) return 0;
        uintptr_t target = GlassReadVeneerTarget(image, address, slide, NULL);
        if (!target) return address;
        if (target == address) return 0;
        address = target;
    }
    return address == verifiedEntry ? address : 0;
}

static NSArray<NSNumber *> *GlassDirectCalls(uintptr_t start, uintptr_t end, NSInteger slide) {
    NSMutableArray<NSNumber *> *calls = [NSMutableArray array];
    for (uintptr_t address = start; address < end; address += sizeof(uint32_t)) {
        uint32_t instruction = *(const uint32_t *)(address + slide);
        if ((instruction & 0xfc000000) == 0x94000000) {
            [calls addObject:@(GlassBranchTarget(address, instruction))];
        }
    }
    return calls;
}

static BOOL GlassValidatePrecheck(const struct mach_header_64 *image, NSArray<NSNumber *> *calls,
                                 uintptr_t precheck, NSInteger slide) {
    NSMutableArray<NSString *> *resolved = [NSMutableArray array];
    for (NSNumber *call in calls) {
        uintptr_t address = call.unsignedLongLongValue;
        uintptr_t destination = GlassResolveCall(image, address, precheck, slide);
        if (destination == precheck) {
            ITLog("glassbar", @"Verified Swift precheck: call target 0x%lx resolves to 0x%lx",
                  (unsigned long)address, (unsigned long)precheck);
            return YES;
        }
        [resolved addObject:[NSString stringWithFormat:@"0x%lx → 0x%lx (%08x %08x %08x %08x)",
                             (unsigned long)address, (unsigned long)destination,
                             GlassReadInstruction(image, address, slide),
                             GlassReadInstruction(image, address + 4, slide),
                             GlassReadInstruction(image, address + 8, slide),
                             GlassReadInstruction(image, address + 12, slide)]];
    }
    ITLog("glassbar", @"Swift gate precheck call at 0x%lx was not verified. Resolved calls: %@",
          (unsigned long)precheck, [resolved componentsJoinedByString:@", "]);
    return NO;
}

static NSArray<NSString *> *GlassCallSymbols(NSArray<NSNumber *> *calls, NSInteger slide) {
    NSMutableArray<NSString *> *symbols = [NSMutableArray array];
    for (NSNumber *address in calls) {
        Dl_info info = {0};
        dladdr((const void *)(address.unsignedLongLongValue + slide), &info);
        [symbols addObject:[NSString stringWithFormat:@"0x%llx %s", address.unsignedLongLongValue,
                            info.dli_sname ?: "(no symbol)"]];
    }
    return symbols;
}

static void GlassLogProviderCandidates(NSArray<NSNumber *> *gateCalls, NSArray<NSNumber *> *experimentCalls, NSInteger slide) {
    NSMutableOrderedSet<NSNumber *> *shared = [NSMutableOrderedSet orderedSetWithArray:gateCalls];
    [shared intersectOrderedSet:[NSOrderedSet orderedSetWithArray:experimentCalls]];
    ITLog("glassbar", @"Experiment ttk_tabbar_liquid_glass_enabled: native gate calls=%@ AB calls=%@ shared provider candidates=%@",
          GlassCallSymbols(gateCalls, slide), GlassCallSymbols(experimentCalls, slide), GlassCallSymbols(shared.array, slide));
}

static BOOL GlassRedirectDataSlot(uintptr_t slot, uintptr_t original, uintptr_t replacement) {
    const vm_map_t task = mach_task_self();
    vm_address_t regionStart = slot;
    vm_size_t regionSize = 0;
    vm_region_basic_info_data_64_t region = {0};
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t status = vm_region_64(task, &regionStart, &regionSize, VM_REGION_BASIC_INFO_64,
                                        (vm_region_info_t)&region, &count, &object);
    if (object != MACH_PORT_NULL) mach_port_deallocate(task, object);
    if (status != KERN_SUCCESS || count < VM_REGION_BASIC_INFO_COUNT_64 ||
        regionStart > slot || regionSize < sizeof(uintptr_t) ||
        slot - regionStart > regionSize - sizeof(uintptr_t) ||
        !(region.protection & VM_PROT_READ) || (region.protection & VM_PROT_EXECUTE)) {
        ITError("glassbar", @"Swift pointer slot did not resolve to readable, non-executable memory");
        return NO;
    }

    if (!(region.max_protection & VM_PROT_WRITE)) {
        ITLog("glassbar", @"Swift pointer slot is read-only on this loader; keeping native Liquid Glass behavior");
        return NO;
    }

    vm_address_t page = slot - slot % vm_page_size;
    BOOL needsWrite = !(region.protection & VM_PROT_WRITE);
    if (needsWrite) {
        status = vm_protect(task, page, vm_page_size, FALSE, region.protection | VM_PROT_WRITE);
        if (status != KERN_SUCCESS) {
            ITError("glassbar", @"Could not make the Swift data pointer writable: %d", status);
            return NO;
        }
    }

    uintptr_t *pointer = (uintptr_t *)slot;
    BOOL changed = __atomic_compare_exchange_n(pointer, &original, replacement, false,
                                               __ATOMIC_RELEASE, __ATOMIC_RELAXED);
    if (needsWrite) {
        status = vm_protect(task, page, vm_page_size, FALSE, region.protection);
        if (status != KERN_SUCCESS) {
            if (changed) __atomic_compare_exchange_n(pointer, &replacement, original, false,
                                                     __ATOMIC_RELEASE, __ATOMIC_RELAXED);
            vm_protect(task, page, vm_page_size, FALSE, region.protection);
            ITError("glassbar", @"Could not restore the Swift data page protection: %d", status);
            return NO;
        }
    }
    if (!changed) ITError("glassbar", @"Swift data pointer changed before the override could be installed");
    return changed;
}

static void GlassInstallVerifiedSwiftGate(void) {
    static BOOL examined;
    if (examined || !GlassLogEnabled()) return;

    NSBundle *bundle = NSBundle.mainBundle;
    if (![bundle.bundleIdentifier isEqualToString:@"com.zhiliaoapp.musically"] ||
        ![[bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] isEqual:@"48.1.0"] ||
        ![[bundle objectForInfoDictionaryKey:@"CFBundleVersion"] isEqual:@"481032"]) {
        examined = YES;
        ITLog("glassbar", @"Swift gate metadata verified for TikTok 48.1.0 (481032). Running %@ (%@) with native eligibility.",
              [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"],
              [bundle objectForInfoDictionaryKey:@"CFBundleVersion"]);
        return;
    }

    Class config = objc_getClass("TTKTabBarLiquidGlassConfig");
    Class bar = objc_getClass("TTKTabBar");
    Class manager = objc_getClass("TTKTabBarManager");
    if (!config || !bar || !manager) return;

    examined = YES;
    SEL allowed = NSSelectorFromString(@"isLiquidGlassTabBarAllowed");
    Method anchor = class_getClassMethod(config, allowed);
    if (!anchor) return;
    IMP anchorIMP = method_getImplementation(anchor);
    Dl_info info = {0};
    if (!dladdr((const void *)anchorIMP, &info) || !info.dli_fname ||
        ![[@(info.dli_fname) lastPathComponent] isEqualToString:@"MusicallyCore"]) {
        ITLog("glassbar", @"Could not locate MusicallyCore through the allowed selector");
        return;
    }

    const struct mach_header_64 *image = (const struct mach_header_64 *)info.dli_fbase;
    NSInteger slide = 0;
    BOOL foundImage = NO;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        if ((const void *)_dyld_get_image_header(i) == info.dli_fbase) {
            slide = _dyld_get_image_vmaddr_slide(i);
            foundImage = YES;
            break;
        }
    }

    const uintptr_t nativeGate = 0x1eea9da4;
    const uintptr_t precheck = 0x1eea9dec;
    const uintptr_t gateSlot = 0x37bacda0;
    const uintptr_t keyReadStart = 0xf4721b0;
    const uintptr_t keyReadEnd = 0xf472294;
    if (!foundImage ||
        !GlassMatchIMP(config, allowed, YES, slide, 0x1eec65d0) ||
        !GlassMatchIMP(config, NSSelectorFromString(@"liquidGlassABEnabled"), YES, slide, 0xf472188) ||
        !GlassMatchIMP(bar, @selector(initWithFrame:), NO, slide, 0x1f020e14) ||
        !GlassMatchIMP(manager, NSSelectorFromString(@"innerViewWithConfig:"), NO, slide, 0x1f0b6d68) ||
        !GlassImageContains(image, nativeGate, precheck - nativeGate + sizeof(uint32_t), VM_PROT_READ | VM_PROT_EXECUTE) ||
        !GlassImageContains(image, keyReadStart, keyReadEnd - keyReadStart, VM_PROT_READ | VM_PROT_EXECUTE) ||
        !GlassImageContains(image, gateSlot, sizeof(uintptr_t), VM_PROT_READ) ||
        *(const uintptr_t *)(gateSlot + slide) != nativeGate + slide) {
        ITLog("glassbar", @"MusicallyCore did not match the verified Swift gate anchors or rebased slot");
        return;
    }

    NSArray<NSNumber *> *gateCalls = GlassDirectCalls(nativeGate, precheck, slide);
    NSArray<NSNumber *> *experimentCalls = GlassDirectCalls(keyReadStart, keyReadEnd, slide);
    GlassLogProviderCandidates(gateCalls, experimentCalls, slide);
    if (!GlassValidatePrecheck(image, gateCalls, precheck, slide)) return;

    if (!glassEnabledAtLaunch || !objc_getClass("UIGlassEffect")) return;
    const uintptr_t gateThunk = 0x1f020e34;
    uintptr_t verifiedSlot = 0;
    if (GlassReadVeneerTarget(image, gateThunk, slide, &verifiedSlot) != nativeGate ||
        verifiedSlot != gateSlot || GlassImageContains(image, gateSlot, sizeof(uintptr_t), VM_PROT_EXECUTE)) {
        ITError("glassbar", @"Swift gate thunk did not use the verified non-executable data pointer");
        return;
    }

    originalGlassGate = (GlassPredicate *)(nativeGate + slide);
    glassEligibilityCheck = (GlassPredicate *)(precheck + slide);
    if (GlassRedirectDataSlot(gateSlot + slide, nativeGate + slide, (uintptr_t)GlassGateFromDataSlot)) {
        ITLog("glassbar", @"Installed Swift data-slot gate on MusicallyCore 481032");
    }
}

static char GlassLastStyleKey;
static char GlassLastWindowKey;
static char GlassPendingChromeLoggedKey;

static BOOL GlassContainsEffect(UIView *view, Class effectClass, NSUInteger depth) {
    if ([view isKindOfClass:[UIVisualEffectView class]] &&
        [((UIVisualEffectView *)view).effect isKindOfClass:effectClass]) return YES;
    if (depth == 0) return NO;
    for (UIView *child in view.subviews) {
        if (GlassContainsEffect(child, effectClass, depth - 1)) return YES;
    }
    return NO;
}

static BOOL GlassBarHasNativeChrome(UIView *bar) {
    SEL selector = NSSelectorFromString(@"isLiquidGlassTabBarChromeEnabled");
    Method method = class_getInstanceMethod(bar.class, selector);
    char type[8] = {0};
    if (!method || method_getNumberOfArguments(method) != 2) return NO;
    method_getReturnType(method, type, sizeof(type));
    return type[0] == 'B' && !type[1] && ((BOOL (*)(id, SEL))objc_msgSend)(bar, selector);
}

static void GlassRefreshNativeChrome(UIView *bar) {
    if (!glassEnabledAtLaunch || !bar.window || CGRectIsEmpty(bar.bounds)) return;
    Class effectClass = objc_getClass("UIGlassEffect");
    if (!effectClass) return;
    UIUserInterfaceStyle style = bar.traitCollection.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified) style = bar.window.traitCollection.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified) return;

    NSNumber *lastStyle = objc_getAssociatedObject(bar, &GlassLastStyleKey);
    NSValue *lastWindow = objc_getAssociatedObject(bar, &GlassLastWindowKey);
    if (lastStyle && lastStyle.integerValue == style && lastWindow.nonretainedObjectValue == bar.window) return;
    if (!GlassBarHasNativeChrome(bar)) return;
    if (!GlassContainsEffect(bar, effectClass, 6)) {
        if (!objc_getAssociatedObject(bar, &GlassPendingChromeLoggedKey)) {
            objc_setAssociatedObject(bar, &GlassPendingChromeLoggedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            ITLog("glassbar", @"Native gate allowed chrome, waiting for a glass effect view after layout");
        }
        return;
    }

    SEL update = NSSelectorFromString(@"updateLiquidGlassChromeWithInterfaceStyle:");
    Method method = class_getInstanceMethod(bar.class, update);
    char result[8] = {0}, argument[8] = {0};
    if (!method || method_getNumberOfArguments(method) != 3) return;
    method_getReturnType(method, result, sizeof(result));
    method_getArgumentType(method, 2, argument, sizeof(argument));
    if (strcmp(result, "v") || strcmp(argument, "q")) return;

    objc_setAssociatedObject(bar, &GlassLastStyleKey, @(style), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar, &GlassLastWindowKey, [NSValue valueWithNonretainedObject:bar.window], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, long long))objc_msgSend)(bar, update, (long long)style);
    ITLog("glassbar", @"Refreshed native chrome after layout style=%ld bounds=%@ subviews=%lu",
          (long)style, NSStringFromCGRect(bar.bounds), (unsigned long)bar.subviews.count);
}

void InfinitokInstallLiquidGlassChromeLifecycle(void) {
    static dispatch_once_t launchPreference;
    dispatch_once(&launchPreference, ^{ glassEnabledAtLaunch = [BHIManager enableLiquidGlassTabBar]; });
    GlassInstallVerifiedSwiftGate();

    static BOOL installed;
    if (installed || !GlassLogEnabled()) return;
    Class bar = objc_getClass("TTKTabBar");
    SEL selector = @selector(layoutSubviews);
    Method method = bar ? class_getInstanceMethod(bar, selector) : NULL;
    if (!method || method_getNumberOfArguments(method) != 2) return;
    char type[8] = {0};
    method_getReturnType(method, type, sizeof(type));
    if (strcmp(type, "v")) return;

    IMP original = method_getImplementation(method);
    class_replaceMethod(bar, selector, imp_implementationWithBlock(^(UIView *view) {
        ((void (*)(id, SEL))original)(view, selector);
        if (!NSThread.isMainThread) return;
        if (!view.window) {
            objc_setAssociatedObject(view, &GlassLastStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        GlassRefreshNativeChrome(view);
    }), method_getTypeEncoding(method));
    installed = YES;
}
