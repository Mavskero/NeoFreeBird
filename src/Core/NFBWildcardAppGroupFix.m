// Mavskero fork: wildcard provisioning profiles cannot carry the
// `com.apple.security.application-groups` entitlement. The sideloaded IPA's
// bundled zxPluginsInject provides a Documents fallback for NSFileManager's
// containerURLForSecurityApplicationGroupIdentifier:, but its NSUserDefaults
// hook returns the original call unchanged when no App Group entitlement is
// present. On sandboxed iOS, cfprefsd rejects reads/writes to a `group.*`
// suite without a container path, causing X's sharedUserDefaults account store
// (group.com.atebits.Tweetie2) to fail to persist logins across launches and
// leaving the timeline in a broken logged-out state.
//
// When no usable App Group entitlement is available, point `group.*` suites at
// the app's own sandbox container (NSHomeDirectory()) so cfprefsd persists
// `<HOME>/Library/Preferences/<suiteName>.plist` within the app sandbox.

#import <CoreFoundation/CoreFoundation.h>
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

typedef struct __SecTask* NFBSecTaskRef;
typedef NFBSecTaskRef (*NFBSecTaskCreateFromSelfFn)(CFAllocatorRef);
typedef CFTypeRef (*NFBSecTaskCopyValueForEntitlementFn)(NFBSecTaskRef, CFStringRef, CFErrorRef*);

static id (*sOrigInitWithSuiteNameContainer)(id, SEL, NSString*, NSURL*) = NULL;

static NSArray<NSString*>* NFBEntitledAppGroups(void) {
    static NSArray<NSString*>* cached = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NFBSecTaskCreateFromSelfFn createSelf =
            (NFBSecTaskCreateFromSelfFn)dlsym(RTLD_DEFAULT, "SecTaskCreateFromSelf");
        NFBSecTaskCopyValueForEntitlementFn copyEntitlement =
            (NFBSecTaskCopyValueForEntitlementFn)dlsym(RTLD_DEFAULT, "SecTaskCopyValueForEntitlement");
        if (!createSelf || !copyEntitlement) {
            cached = @[];
            return;
        }
        NFBSecTaskRef task = createSelf(kCFAllocatorDefault);
        if (!task) {
            cached = @[];
            return;
        }
        CFTypeRef value = copyEntitlement(task, CFSTR("com.apple.security.application-groups"), NULL);
        CFRelease(task);
        id obj = CFBridgingRelease(value);
        if ([obj isKindOfClass:[NSArray class]]) {
            cached = (NSArray<NSString*>*)obj;
        } else {
            cached = @[];
        }
    });
    return cached;
}

// Mirrors zxPluginsInject's getAppGroupPathIfExists(): if the process already
// has a valid entitled App Group container URL, zxPluginsInject redirects
// `group.*` suites there and we must not interfere.
static BOOL NFBHasZXAppGroupContainer(void) {
    static BOOL cached = NO;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        @try {
            Class proxyClass = objc_getClass("LSBundleProxy");
            SEL currentSel = NSSelectorFromString(@"bundleProxyForCurrentProcess");
            if (!proxyClass || ![proxyClass respondsToSelector:currentSel]) {
                return;
            }
            id proxy = ((id (*)(id, SEL))objc_msgSend)(proxyClass, currentSel);
            if (!proxy) {
                return;
            }
            SEL entitlementsSel = NSSelectorFromString(@"entitlements");
            SEL groupURLsSel = NSSelectorFromString(@"groupContainerURLs");
            if (![proxy respondsToSelector:entitlementsSel] || ![proxy respondsToSelector:groupURLsSel]) {
                return;
            }
            id entitlements = ((id (*)(id, SEL))objc_msgSend)(proxy, entitlementsSel);
            if (![entitlements isKindOfClass:[NSDictionary class]]) {
                return;
            }
            id appGroups = entitlements[@"com.apple.security.application-groups"];
            if (![appGroups isKindOfClass:[NSArray class]] || [(NSArray*)appGroups count] == 0) {
                return;
            }
            id firstGroup = [(NSArray*)appGroups firstObject];
            if (![firstGroup isKindOfClass:[NSString class]]) {
                return;
            }
            id groupURLs = ((id (*)(id, SEL))objc_msgSend)(proxy, groupURLsSel);
            if (![groupURLs isKindOfClass:[NSDictionary class]]) {
                return;
            }
            id resolvedURL = groupURLs[firstGroup];
            cached = [resolvedURL isKindOfClass:[NSURL class]];
        } @catch (__unused NSException* exception) {
            cached = NO;
        }
    });
    return cached;
}

static BOOL NFBShouldRedirectGroupSuite(NSString* suiteName, NSURL* container) {
    if (container != nil) {
        return NO;
    }
    if (![suiteName isKindOfClass:[NSString class]] || suiteName.length == 0) {
        return NO;
    }
    if (![suiteName hasPrefix:@"group."] || [suiteName hasPrefix:@"group.com.apple."]) {
        return NO;
    }
    if (NFBHasZXAppGroupContainer()) {
        return NO;
    }
    if ([NFBEntitledAppGroups() containsObject:suiteName]) {
        return NO;
    }
    return YES;
}

static NSURL* NFBFallbackDefaultsContainerURL(void) {
    static NSURL* cached = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString* home = NSHomeDirectory();
        if (home.length == 0) {
            return;
        }
        NSString* prefsDir = [home stringByAppendingPathComponent:@"Library/Preferences"];
        [[NSFileManager defaultManager] createDirectoryAtPath:prefsDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        cached = [NSURL fileURLWithPath:home isDirectory:YES];
    });
    return cached;
}

static id NFBInitWithSuiteNameContainer(id self, SEL _cmd, NSString* suiteName, NSURL* container) {
    if (NFBShouldRedirectGroupSuite(suiteName, container)) {
        NSURL* fallback = NFBFallbackDefaultsContainerURL();
        if (fallback != nil) {
            return sOrigInitWithSuiteNameContainer(self, _cmd, suiteName, fallback);
        }
    }
    return sOrigInitWithSuiteNameContainer(self, _cmd, suiteName, container);
}

__attribute__((constructor(101))) static void NFBInstallWildcardAppGroupFix(void) {
    SEL sel = NSSelectorFromString(@"_initWithSuiteName:container:");
    Method method = class_getInstanceMethod([NSUserDefaults class], sel);
    if (!method) {
        return;
    }
    sOrigInitWithSuiteNameContainer =
        (id (*)(id, SEL, NSString*, NSURL*))method_setImplementation(method, (IMP)NFBInitWithSuiteNameContainer);
}
