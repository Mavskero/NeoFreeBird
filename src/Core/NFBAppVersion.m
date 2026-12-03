// Mavskero fork: fork IPAs stamp their own version into Info.plist so SideStore
// offers every fork release as an update: CFBundleShortVersionString is
// "<X version>.N" (e.g. "12.46.1.4") and CFBundleVersion the fork version
// ("7.4.0-mav.4"). X reads both keys as its own app version and sends them to
// its servers, so .github/fork/repack-ipa.sh keeps X's real ones under
// NFBXVersion / NFBXBuildVersion; put them back in the in-memory Info.plist
// before any X code runs (this image initializes before the app's own).

#import <CoreFoundation/CoreFoundation.h>
#import <Foundation/Foundation.h>

static CFStringRef NFBInfoString(CFDictionaryRef info, CFStringRef key) {
    CFTypeRef value = CFDictionaryGetValue(info, key);
    if (value == NULL || CFGetTypeID(value) != CFStringGetTypeID() ||
        CFStringGetLength((CFStringRef)value) == 0) {
        return NULL;
    }
    return (CFStringRef)value;
}

__attribute__((constructor(101))) static void NFBRestoreAppVersion(void) {
    CFBundleRef bundle = CFBundleGetMainBundle();
    if (bundle == NULL) return;
    CFDictionaryRef info = CFBundleGetInfoDictionary(bundle);
    if (info == NULL) return;

    CFStringRef version = NFBInfoString(info, CFSTR("NFBXVersion"));
    if (version == NULL) return;  // not a fork IPA
    CFStringRef build = NFBInfoString(info, CFSTR("NFBXBuildVersion"));

    @try {
        CFMutableDictionaryRef mutableInfo = (CFMutableDictionaryRef)info;
        CFDictionarySetValue(mutableInfo, CFSTR("CFBundleShortVersionString"), version);
        CFDictionarySetValue(mutableInfo, kCFBundleVersionKey, build ?: version);
    } @catch (__unused NSException* exception) {
    }
}
