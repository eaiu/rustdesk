#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <IOKit/hidsystem/IOHIDLib.h>
#include <Security/Authorization.h>
#include <Security/AuthorizationTags.h>

#include <CoreGraphics/CoreGraphics.h>
#include <vector>
#include <map>
#include <set>
#include <mutex>
#include <string>

extern "C" bool CanUseNewApiForScreenCaptureCheck() {
    #ifdef NO_InputMonitoringAuthStatus
    return false;
    #else
    NSOperatingSystemVersion version = [[NSProcessInfo processInfo] operatingSystemVersion];
    return version.majorVersion >= 11;
    #endif
}

extern "C" uint32_t majorVersion() {
    NSOperatingSystemVersion version = [[NSProcessInfo processInfo] operatingSystemVersion];
    return version.majorVersion;
}

extern "C" bool IsCanScreenRecording(bool prompt) {
    #ifdef NO_InputMonitoringAuthStatus
    return false;
    #else
    bool res = CGPreflightScreenCaptureAccess();
    if (!res && prompt) {
        CGRequestScreenCaptureAccess();
    }
    return res;
    #endif
}


// https://github.com/codebytere/node-mac-permissions/blob/main/permissions.mm

extern "C" bool InputMonitoringAuthStatus(bool prompt) {
    #ifdef NO_InputMonitoringAuthStatus
    return true;
    #else
    if (floor(NSAppKitVersionNumber) >= NSAppKitVersionNumber10_15) {
        IOHIDAccessType theType = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent);
        NSLog(@"IOHIDCheckAccess = %d, kIOHIDAccessTypeGranted = %d", theType, kIOHIDAccessTypeGranted);
        switch (theType) {
            case kIOHIDAccessTypeGranted:
                return true;
                break;
            case kIOHIDAccessTypeDenied: {
                if (prompt) {
                    NSString *urlString = @"x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent";
                    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:urlString]];
                }
                break;
            }
            case kIOHIDAccessTypeUnknown: {
                if (prompt) {
                    bool result = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent);
                    NSLog(@"IOHIDRequestAccess result = %d", result);
                }
                break;
            }
            default:
                break;
        }
    } else {
        return true;
    }
    return false;
    #endif
}

extern "C" bool Elevate(char* process, char** args) {
    AuthorizationRef authRef;
    OSStatus status;

    status = AuthorizationCreate(NULL, kAuthorizationEmptyEnvironment,
                                kAuthorizationFlagDefaults, &authRef);
    if (status != errAuthorizationSuccess) {
        printf("Failed to create AuthorizationRef\n");
        return false;
    }

    AuthorizationItem authItem = {kAuthorizationRightExecute, 0, NULL, 0};
    AuthorizationRights authRights = {1, &authItem};
    AuthorizationFlags flags = kAuthorizationFlagDefaults |
                                kAuthorizationFlagInteractionAllowed |
                                kAuthorizationFlagPreAuthorize |
                                kAuthorizationFlagExtendRights;
    status = AuthorizationCopyRights(authRef, &authRights, kAuthorizationEmptyEnvironment, flags, NULL);
    if (status != errAuthorizationSuccess) {
        printf("Failed to authorize\n");
        return false;
    }

    if (process != NULL) {
        FILE *pipe = NULL;
        status = AuthorizationExecuteWithPrivileges(authRef, process, kAuthorizationFlagDefaults, args, &pipe);
        if (status != errAuthorizationSuccess) {
            printf("Failed to run as root\n");
            AuthorizationFree(authRef, kAuthorizationFlagDefaults);
            return false;
        }
    }

    AuthorizationFree(authRef, kAuthorizationFlagDefaults);
    return true;
}

extern "C" bool MacCheckAdminAuthorization() {
    return Elevate(NULL, NULL);
}

// https://gist.github.com/briankc/025415e25900750f402235dbf1b74e42
extern "C" float BackingScaleFactor(uint32_t display) {
    @autoreleasepool {
        NSArray<NSScreen *> *screens = [NSScreen screens];
        for (NSScreen *screen in screens) {
            NSDictionary *deviceDescription = [screen deviceDescription];
            NSNumber *screenNumber = [deviceDescription objectForKey:@"NSScreenNumber"];
            CGDirectDisplayID screenDisplayID = [screenNumber unsignedIntValue];
            if (screenDisplayID == display) {
                return [screen backingScaleFactor];
            }
        }
        return 1;
    }
}

// https://github.com/jhford/screenresolution/blob/master/cg_utils.c
// https://github.com/jdoupe/screenres/blob/master/setgetscreen.m

size_t bitDepth(CGDisplayModeRef mode) {
    size_t depth = 0;
    // Deprecated, same display same bpp? 
    // https://stackoverflow.com/questions/8210824/how-to-avoid-cgdisplaymodecopypixelencoding-to-get-bpp
    // https://github.com/libsdl-org/SDL/pull/6628
	CFStringRef pixelEncoding = CGDisplayModeCopyPixelEncoding(mode);	
    // my numerical representation for kIO16BitFloatPixels and kIO32bitFloatPixels	
    // are made up and possibly non-sensical	
    if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(kIO32BitFloatPixels), kCFCompareCaseInsensitive)) {	
        depth = 96;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(kIO64BitDirectPixels), kCFCompareCaseInsensitive)) {	
        depth = 64;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(kIO16BitFloatPixels), kCFCompareCaseInsensitive)) {	
        depth = 48;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(IO32BitDirectPixels), kCFCompareCaseInsensitive)) {	
        depth = 32;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(kIO30BitDirectPixels), kCFCompareCaseInsensitive)) {	
        depth = 30;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(IO16BitDirectPixels), kCFCompareCaseInsensitive)) {	
        depth = 16;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(IO8BitIndexedPixels), kCFCompareCaseInsensitive)) {	
        depth = 8;	
    }	
    CFRelease(pixelEncoding);	
    return depth;	
}

static bool isHiDPIMode(CGDisplayModeRef mode) {
    // Check if the mode is HiDPI by comparing pixel width to width
    // If pixel width is greater than width, it's a HiDPI mode
    return CGDisplayModeGetPixelWidth(mode) > CGDisplayModeGetWidth(mode);
}

CFArrayRef getAllModes(CGDirectDisplayID display) {
    // Create options dictionary to include HiDPI modes
    CFMutableDictionaryRef options = CFDictionaryCreateMutable(
        kCFAllocatorDefault,
        0,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks);
    // Include HiDPI modes
    CFDictionarySetValue(options, kCGDisplayShowDuplicateLowResolutionModes, kCFBooleanTrue);
    CFArrayRef allModes = CGDisplayCopyAllDisplayModes(display, options);
    CFRelease(options);
    return allModes;
}

extern "C" bool MacGetModeNum(CGDirectDisplayID display, uint32_t *numModes) {
    CFArrayRef allModes = getAllModes(display);
    if (allModes == NULL) {
        return false;
    }
    *numModes = CFArrayGetCount(allModes);
    CFRelease(allModes);
    return true;
}

extern "C" bool MacGetModes(CGDirectDisplayID display, uint32_t *widths, uint32_t *heights, bool *hidpis, uint32_t max, uint32_t *numModes) {
    CGDisplayModeRef currentMode = CGDisplayCopyDisplayMode(display);
    if (currentMode == NULL) {
        return false;
    }
    CFArrayRef allModes = getAllModes(display);
    if (allModes == NULL) {
        CGDisplayModeRelease(currentMode);
        return false;
    }
    uint32_t allModeCount = CFArrayGetCount(allModes);
    uint32_t realNum = 0;
    for (uint32_t i = 0; i < allModeCount && realNum < max; i++) {
        CGDisplayModeRef mode = (CGDisplayModeRef)CFArrayGetValueAtIndex(allModes, i);
        if (CGDisplayModeGetRefreshRate(currentMode) == CGDisplayModeGetRefreshRate(mode) &&
            bitDepth(currentMode) == bitDepth(mode)) {
            widths[realNum] = (uint32_t)CGDisplayModeGetWidth(mode);
            heights[realNum] = (uint32_t)CGDisplayModeGetHeight(mode);
            hidpis[realNum] = isHiDPIMode(mode);
            realNum++;
        }
    }
    *numModes = realNum;
    CGDisplayModeRelease(currentMode);
    CFRelease(allModes);
    return true;
}

extern "C" bool MacGetMode(CGDirectDisplayID display, uint32_t *width, uint32_t *height) {
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(display);
    if (mode == NULL) {
        return false;
    }
    *width = (uint32_t)CGDisplayModeGetWidth(mode);
    *height = (uint32_t)CGDisplayModeGetHeight(mode);
    CGDisplayModeRelease(mode);
    return true;
}

static bool setDisplayToMode(CGDirectDisplayID display, CGDisplayModeRef mode) {
    CGError rc;
    CGDisplayConfigRef config;
    rc = CGBeginDisplayConfiguration(&config);
    if (rc != kCGErrorSuccess) {
        return false;
    }
    rc = CGConfigureDisplayWithDisplayMode(config, display, mode, NULL);
    if (rc != kCGErrorSuccess) {
        return false;
    }
    rc = CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
    if (rc != kCGErrorSuccess) {
        return false;
    }
    return true;
}

// Set the display to a specific mode based on width and height.
// Returns true if the display mode was successfully changed, false otherwise.
// If no such mode is available, it will not change the display mode.
//
// If `tryHiDPI` is true, it will try to set the display to a HiDPI mode if available.
// If no HiDPI mode is available, it will fall back to a non-HiDPI mode with the same resolution.
// If `tryHiDPI` is false, it sets the display to the first mode with the same resolution, no matter if it's HiDPI or not.
extern "C" bool MacSetMode(CGDirectDisplayID display, uint32_t width, uint32_t height, bool tryHiDPI)
{
    bool ret = false;
    CGDisplayModeRef currentMode = CGDisplayCopyDisplayMode(display);
    if (currentMode == NULL) {
        return ret;
    }
    CFArrayRef allModes = getAllModes(display);

    if (allModes == NULL) {
        CGDisplayModeRelease(currentMode);
        return ret;
    }
    int numModes = CFArrayGetCount(allModes);
    CGDisplayModeRef preferredHiDPIMode = NULL;
    CGDisplayModeRef fallbackMode = NULL;
    for (int i = 0; i < numModes; i++) {
        CGDisplayModeRef mode = (CGDisplayModeRef)CFArrayGetValueAtIndex(allModes, i);
        if (width == CGDisplayModeGetWidth(mode) &&
            height == CGDisplayModeGetHeight(mode) && 
            CGDisplayModeGetRefreshRate(currentMode) == CGDisplayModeGetRefreshRate(mode) &&
            bitDepth(currentMode) == bitDepth(mode)) {

            if (isHiDPIMode(mode)) {
                preferredHiDPIMode = mode;
                break;
            } else {
                fallbackMode = mode;
                if (!tryHiDPI) {
                    break;
                }
            }
        }
    }

    if (preferredHiDPIMode) {
        ret = setDisplayToMode(display, preferredHiDPIMode);
    } else if (fallbackMode) {
        ret = setDisplayToMode(display, fallbackMode);
    }

    CGDisplayModeRelease(currentMode);
    CFRelease(allModes);
    return ret;
}

#import <Carbon/Carbon.h>
#include <atomic>

typedef void (*MacPrivacyModeExitCallback)(int32_t reason);
typedef void (*MacPrivacyOverlayWindowsCallback)(const uint32_t *windowIds, size_t count);

static const int32_t MAC_PRIVACY_EXIT_LOCAL_ESCAPE = 1;
static const int32_t MAC_PRIVACY_EXIT_ERROR = 2;

// Default local escape hotkey: Ctrl + Option + Command + P.
static const CGKeyCode PRIVACY_ESCAPE_KEYCODE = kVK_ANSI_P;
static const CGEventFlags PRIVACY_ESCAPE_REQUIRED_MODIFIERS =
    kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand;
static const CGEventFlags PRIVACY_ESCAPE_CHECKED_MODIFIERS =
    kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand |
    kCGEventFlagMaskShift;
static const UInt32 PRIVACY_ESCAPE_HOTKEY_SIGNATURE = 'RDPV';
static const UInt32 PRIVACY_ESCAPE_HOTKEY_ID = 1;

static CFMachPortRef g_eventTap = NULL;
static CFRunLoopSourceRef g_runLoopSource = NULL;
static EventHotKeyRef g_escapeHotKeyRef = NULL;
static EventHandlerRef g_escapeHotKeyHandler = NULL;
static EventHandlerUPP g_escapeHotKeyUPP = NULL;
static std::mutex g_privacyModeMutex;
static bool g_privacyModeActive = false;
static std::atomic<bool> g_privacyModeActiveAtomic(false);
static std::atomic<uint64_t> g_privacySessionGen(0);
static MacPrivacyModeExitCallback g_privacyModeExitCallback = nullptr;
static MacPrivacyOverlayWindowsCallback g_overlayWindowsCallback = nullptr;

// Flag to deduplicate asynchronous shutdown requests (from local escape hotkey or fatal errors).
static std::atomic<bool> g_privacyModeShutdownRequested(false);

// Flag to coalesce rapid screen parameter / display reconfiguration refreshes.
static std::atomic<bool> g_screenRefreshScheduled(false);

// Per-display fullscreen NSWindowSharingNone privacy overlay windows (owned/+1 retained under MRC).
static std::map<CGDirectDisplayID, NSWindow*> g_overlayWindows;
static std::vector<uint32_t> g_overlayWindowIds;
static std::string g_overlayStyle("black");
static std::string g_overlayImagePath;
static std::string g_overlayCustomText;
static id g_screenParamsObserver = nil;
static dispatch_source_t g_levelWatchdogTimer = NULL;
static int32_t g_overlayBaseLevel = 0;
static int32_t g_overlayWindowLevel = 0;

// The event source user data value used by enigo library for injected events.
// This allows us to distinguish remote input (which should be allowed) from local physical input.
// See: libs/enigo/src/macos/macos_impl.rs - ENIGO_INPUT_EXTRA_VALUE
static const int64_t ENIGO_INPUT_EXTRA_VALUE = 100;

static const uint64_t SCREEN_REFRESH_DEBOUNCE_MS = 150;
static const uint64_t LEVEL_WATCHDOG_INTERVAL_MS = 1000;
static const uint64_t LEVEL_WATCHDOG_LEEWAY_MS = 200;

// Forward declarations - defined later in the file
// Must be called on the main thread while holding g_privacyModeMutex
static bool TurnOffPrivacyModeInternal();
static void RefreshOverlayWindowsContentOnMainThread();

static std::string NormalizeOverlayStyle(const char *style) {
    if (style == nullptr || style[0] == '\0') {
        return "black";
    }
    std::string value(style);
    if (value == "image" || value == "text") {
        return value;
    }
    return "black";
}

static void InvokeOverlayWindowsCallback(
    MacPrivacyOverlayWindowsCallback callback,
    const std::vector<uint32_t> &windowIds
) {
    if (callback != nullptr) {
        callback(windowIds.empty() ? nullptr : windowIds.data(), windowIds.size());
    }
}

extern "C" void MacSetPrivacyModeExitCallback(MacPrivacyModeExitCallback callback) {
    std::lock_guard<std::mutex> lock(g_privacyModeMutex);
    g_privacyModeExitCallback = callback;
}

extern "C" void MacSetPrivacyOverlayWindowsCallback(MacPrivacyOverlayWindowsCallback callback) {
    std::lock_guard<std::mutex> lock(g_privacyModeMutex);
    g_overlayWindowsCallback = callback;
}

// If outIds is null, returns the total count of active overlay window IDs.
// Otherwise copies up to maxCount IDs into outIds and returns the number written.
extern "C" size_t MacGetPrivacyOverlayWindowIds(uint32_t *outIds, size_t maxCount) {
    std::lock_guard<std::mutex> lock(g_privacyModeMutex);
    if (outIds == nullptr) {
        return g_overlayWindowIds.size();
    }
    size_t toCopy = g_overlayWindowIds.size() < maxCount ? g_overlayWindowIds.size() : maxCount;
    for (size_t i = 0; i < toCopy; ++i) {
        outIds[i] = g_overlayWindowIds[i];
    }
    return toCopy;
}

extern "C" void MacConfigurePrivacyOverlay(
    const char *style,
    const char *imagePath,
    const char *customText
) {
    std::string normalizedStyle = NormalizeOverlayStyle(style);
    std::string newImagePath = (imagePath != nullptr) ? std::string(imagePath) : std::string();
    std::string newCustomText = (customText != nullptr) ? std::string(customText) : std::string();

    bool shouldRefresh = false;
    uint64_t targetGen = 0;
    {
        std::lock_guard<std::mutex> lock(g_privacyModeMutex);
        bool changed = (g_overlayStyle != normalizedStyle) ||
                       (g_overlayImagePath != newImagePath) ||
                       (g_overlayCustomText != newCustomText);
        g_overlayStyle = std::move(normalizedStyle);
        g_overlayImagePath = std::move(newImagePath);
        g_overlayCustomText = std::move(newCustomText);
        if (g_privacyModeActive && changed) {
            shouldRefresh = true;
            targetGen = g_privacySessionGen.load(std::memory_order_acquire);
        }
    }

    if (shouldRefresh) {
        dispatch_async(dispatch_get_main_queue(), ^{
            std::lock_guard<std::mutex> lock(g_privacyModeMutex);
            if (!g_privacyModeActive ||
                g_privacySessionGen.load(std::memory_order_acquire) != targetGen) {
                return;
            }
            @autoreleasepool {
                RefreshOverlayWindowsContentOnMainThread();
            }
        });
    }
}

extern "C" bool MacIsPrivacyModeActive() {
    return g_privacyModeActiveAtomic.load(std::memory_order_acquire);
}

// Requests asynchronous privacy mode teardown on the main queue and notifies Rust
// on a background queue after releasing g_privacyModeMutex to avoid lock-order deadlocks.
// Safe to call from event tap / hotkey / display callbacks without holding g_privacyModeMutex.
static void RequestAsyncPrivacyModeExit(int32_t exitReason, const char* logReason) {
    if (!g_privacyModeActiveAtomic.load(std::memory_order_acquire)) {
        return;
    }
    uint64_t targetGen = g_privacySessionGen.load(std::memory_order_acquire);
    if (g_privacyModeShutdownRequested.exchange(true, std::memory_order_acq_rel)) {
        return;
    }
    NSLog(@"Privacy mode shutdown requested (%s, reason=%d)", logReason, exitReason);

    dispatch_async(dispatch_get_main_queue(), ^{
        MacPrivacyModeExitCallback callback = nullptr;
        MacPrivacyOverlayWindowsCallback overlayCallback = nullptr;
        std::vector<uint32_t> overlayIds;
        bool didTurnOff = false;
        {
            std::lock_guard<std::mutex> lock(g_privacyModeMutex);
            if (g_privacyModeActive &&
                g_privacySessionGen.load(std::memory_order_acquire) == targetGen) {
                NSLog(@"Executing deferred privacy mode shutdown (reason=%d)", exitReason);
                TurnOffPrivacyModeInternal();
                didTurnOff = true;
                callback = g_privacyModeExitCallback;
                overlayCallback = g_overlayWindowsCallback;
                overlayIds = g_overlayWindowIds;
            }
            if (g_privacySessionGen.load(std::memory_order_acquire) == targetGen) {
                g_privacyModeShutdownRequested.store(false, std::memory_order_release);
            }
        }
        if (didTurnOff) {
            InvokeOverlayWindowsCallback(overlayCallback, overlayIds);
        }
        if (didTurnOff && callback != nullptr) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                callback(exitReason);
            });
        }
    });
}

static CGDirectDisplayID GetScreenDisplayID(NSScreen *screen) {
    if (screen == nil) {
        return kCGNullDirectDisplay;
    }
    NSDictionary *deviceDescription = [screen deviceDescription];
    NSNumber *screenNumber = [deviceDescription objectForKey:@"NSScreenNumber"];
    return screenNumber != nil ? (CGDirectDisplayID)[screenNumber unsignedIntValue] : kCGNullDirectDisplay;
}

static bool GetCFDictionaryInt64(CFDictionaryRef dict, CFStringRef key, int64_t *outValue) {
    CFTypeRef raw = CFDictionaryGetValue(dict, key);
    if (raw == NULL || CFGetTypeID(raw) != CFNumberGetTypeID()) {
        return false;
    }
    return CFNumberGetValue((CFNumberRef)raw, kCFNumberSInt64Type, outValue);
}

static bool GetCFDictionaryDouble(CFDictionaryRef dict, CFStringRef key, double *outValue) {
    CFTypeRef raw = CFDictionaryGetValue(dict, key);
    if (raw == NULL || CFGetTypeID(raw) != CFNumberGetTypeID()) {
        return false;
    }
    return CFNumberGetValue((CFNumberRef)raw, kCFNumberDoubleType, outValue);
}

// Ensures fullscreen overlays cover menu bar / notch areas without AppKit frame clamping
// and never steal keyboard focus from underlying apps during remote control.
@interface RustDeskPrivacyOverlayWindow : NSWindow
@end

@implementation RustDeskPrivacyOverlayWindow
- (NSRect)constrainFrameRect:(NSRect)frameRect toScreen:(NSScreen *)screen {
    (void)screen;
    return frameRect;
}

- (BOOL)canBecomeKeyWindow {
    return NO;
}

- (BOOL)canBecomeMainWindow {
    return NO;
}
@end

// Loads the configured custom overlay image once. Returns a +1 retained NSImage on success
// (caller owns release under MRC), or nil if unavailable/invalid (logging a single warning).
// Must be called while holding g_privacyModeMutex.
static NSImage* LoadConfiguredOverlayImage() {
    if (g_overlayStyle != "image") {
        return nil;
    }
    if (g_overlayImagePath.empty()) {
        NSLog(@"MacPrivacyOverlay: Image style selected with empty image path; falling back to pure black");
        return nil;
    }
    NSString *path = [NSString stringWithUTF8String:g_overlayImagePath.c_str()];
    if (path == nil || [path length] == 0) {
        NSLog(@"MacPrivacyOverlay: Invalid UTF-8 overlay image path; falling back to pure black");
        return nil;
    }
    BOOL isDir = NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDir] || isDir) {
        NSLog(@"MacPrivacyOverlay: Overlay image not found at '%@'; falling back to pure black", path);
        return nil;
    }
    NSImage *image = [[NSImage alloc] initWithContentsOfFile:path];
    if (image == nil || ![image isValid] ||
        [image size].width <= 0.0 || [image size].height <= 0.0) {
        NSLog(@"MacPrivacyOverlay: Failed to load valid overlay image at '%@'; falling back to pure black", path);
        [image release];
        return nil;
    }
    return image;
}

// Applies the currently configured overlay content (pure black, custom image, or custom text)
// to an overlay window's contentView.
// Must be called on the main thread while holding g_privacyModeMutex.
static void ApplyPrivacyOverlayContent(NSWindow *window, NSImage *preloadedImage = nil) {
    if (window == nil) {
        return;
    }
    NSView *contentView = [window contentView];
    if (contentView == nil) {
        return;
    }

    NSArray<NSView *> *existingSubviews = [[contentView subviews] copy];
    for (NSView *subview in existingSubviews) {
        [subview removeFromSuperview];
    }
    [existingSubviews release];

    [contentView setWantsLayer:YES];
    if ([contentView layer] != nil) {
        [[contentView layer] setBackgroundColor:[[NSColor blackColor] CGColor]];
    }

    if (g_overlayStyle == "image") {
        if (preloadedImage == nil) {
            return;
        }
        NSImageView *imageView = [[NSImageView alloc] initWithFrame:[contentView bounds]];
        [imageView setImage:preloadedImage];
        [imageView setImageScaling:NSImageScaleProportionallyUpOrDown];
        [imageView setImageAlignment:NSImageAlignCenter];
        [imageView setImageFrameStyle:NSImageFrameNone];
        [imageView setEditable:NO];
        [imageView setAnimates:NO];
        [imageView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
        [contentView addSubview:imageView];
        [imageView release];
        return;
    }

    if (g_overlayStyle == "text") {
        NSString *text = nil;
        if (!g_overlayCustomText.empty()) {
            text = [NSString stringWithUTF8String:g_overlayCustomText.c_str()];
        }
        if (text == nil ||
            [[text stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]] length] == 0) {
            text = @"Remote control active\nPress Ctrl + Option + Cmd + P to exit privacy mode";
        }

        NSTextField *hintLabel = [[NSTextField alloc] initWithFrame:NSZeroRect];
        [hintLabel setStringValue:text];
        [hintLabel setBezeled:NO];
        [hintLabel setDrawsBackground:NO];
        [hintLabel setEditable:NO];
        [hintLabel setSelectable:NO];
        [hintLabel setAlignment:NSTextAlignmentCenter];
        [hintLabel setTextColor:[NSColor colorWithCalibratedWhite:0.78 alpha:1.0]];
        [hintLabel setFont:[NSFont systemFontOfSize:20.0 weight:NSFontWeightMedium]];
        [hintLabel setLineBreakMode:NSLineBreakByWordWrapping];
        [hintLabel setUsesSingleLineMode:NO];
        [hintLabel setMaximumNumberOfLines:0];
        [hintLabel setTranslatesAutoresizingMaskIntoConstraints:NO];
        [contentView addSubview:hintLabel];
        [NSLayoutConstraint activateConstraints:@[
            [hintLabel.centerXAnchor constraintEqualToAnchor:contentView.centerXAnchor],
            [hintLabel.centerYAnchor constraintEqualToAnchor:contentView.centerYAnchor],
            [hintLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:contentView.leadingAnchor constant:48.0],
            [hintLabel.trailingAnchor constraintLessThanOrEqualToAnchor:contentView.trailingAnchor constant:-48.0],
        ]];
        [hintLabel release];
        return;
    }

    // Default ("black" or unknown): pure opaque black with no subviews.
}

// Must be called on the main thread while holding g_privacyModeMutex.
static void RefreshOverlayWindowsContentOnMainThread() {
    if (![NSThread isMainThread] || g_overlayWindows.empty()) {
        return;
    }
    NSImage *loadedImage = (g_overlayStyle == "image") ? LoadConfiguredOverlayImage() : nil;
    for (const auto &entry : g_overlayWindows) {
        if (entry.second != nil) {
            ApplyPrivacyOverlayContent(entry.second, loadedImage);
            [entry.second displayIfNeeded];
        }
    }
    [loadedImage release];
}

// Refreshes the thread-safe cache of positive CGWindowIDs for active overlays.
// Must be called on the main thread while holding g_privacyModeMutex.
static void RefreshOverlayWindowIdsCacheOnMainThread() {
    g_overlayWindowIds.clear();
    g_overlayWindowIds.reserve(g_overlayWindows.size());
    for (const auto &entry : g_overlayWindows) {
        if (entry.second != nil) {
            NSInteger num = [entry.second windowNumber];
            if (num > 0 && num <= (NSInteger)UINT32_MAX) {
                g_overlayWindowIds.push_back((uint32_t)num);
            }
        }
    }
}

// Creates a borderless fullscreen overlay window with NSWindowSharingNone so screen capture
// continues seeing the real desktop while local screens show the blackout shield.
// Returns a +1 retained NSWindow (caller owns release under MRC).
static NSWindow* CreatePrivacyOverlayWindowForScreen(
    NSScreen *screen,
    int32_t level,
    NSImage *preloadedImage
) {
    NSRect screenFrame = [screen frame];
    // initWithContentRect:...:screen: interprets contentRect relative to screen's origin.
    NSRect localContentRect = NSMakeRect(0, 0, screenFrame.size.width, screenFrame.size.height);
    NSWindow *window = [[RustDeskPrivacyOverlayWindow alloc]
        initWithContentRect:localContentRect
                  styleMask:NSWindowStyleMaskBorderless
                    backing:NSBackingStoreBuffered
                      defer:NO
                     screen:screen];
    if (window == nil) {
        return nil;
    }

    [window setFrame:screenFrame display:NO];
    [window setBackgroundColor:[NSColor blackColor]];
    [window setOpaque:YES];
    [window setHasShadow:NO];
    [window setLevel:(NSWindowLevel)level];
    [window setSharingType:NSWindowSharingNone];
    // Remote input (ENIGO_INPUT_EXTRA_VALUE) allowed through CGEventTap must reach underlying
    // windows, while ordinary local physical mouse/keyboard input is blocked by CGEventTap.
    [window setIgnoresMouseEvents:YES];
    [window setCollectionBehavior:(NSWindowCollectionBehaviorCanJoinAllSpaces |
                                   NSWindowCollectionBehaviorStationary |
                                   NSWindowCollectionBehaviorIgnoresCycle |
                                   NSWindowCollectionBehaviorFullScreenAuxiliary)];
    [window setReleasedWhenClosed:NO];
    [window setAnimationBehavior:NSWindowAnimationBehaviorNone];

    ApplyPrivacyOverlayContent(window, preloadedImage);

    return window;
}

enum OverlaySyncResult {
    OVERLAY_SYNC_OK,
    OVERLAY_SYNC_NO_SCREENS,
    OVERLAY_SYNC_CREATE_FAILED,
};

// Reconciles overlay windows with current NSScreen list: updates frames in place for existing
// displays, creates windows for newly attached displays, and closes removed display windows.
// Must be called on the main thread while holding g_privacyModeMutex.
static OverlaySyncResult SyncOverlayWindowsOnMainThread() {
    if (![NSThread isMainThread]) {
        NSLog(@"SyncOverlayWindowsOnMainThread must be called on the main thread");
        return OVERLAY_SYNC_CREATE_FAILED;
    }
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSArray<NSScreen *> *screens = [NSScreen screens];
        std::set<CGDirectDisplayID> activeDisplayIds;
        NSImage *loadedImage = nil;
        bool imageLoadAttempted = false;

        for (NSScreen *screen in screens) {
            CGDirectDisplayID displayId = GetScreenDisplayID(screen);
            if (displayId == kCGNullDirectDisplay) {
                continue;
            }
            activeDisplayIds.insert(displayId);

            auto it = g_overlayWindows.find(displayId);
            if (it != g_overlayWindows.end()) {
                NSWindow *existing = it->second;
                NSRect targetFrame = [screen frame];
                if (!NSEqualRects([existing frame], targetFrame)) {
                    [existing setFrame:targetFrame display:YES];
                }
                if ([existing level] != (NSWindowLevel)g_overlayWindowLevel) {
                    [existing setLevel:(NSWindowLevel)g_overlayWindowLevel];
                }
                [existing orderFrontRegardless];
            } else {
                if (!imageLoadAttempted && g_overlayStyle == "image") {
                    loadedImage = LoadConfiguredOverlayImage();
                    imageLoadAttempted = true;
                }
                NSWindow *window = CreatePrivacyOverlayWindowForScreen(
                    screen,
                    g_overlayWindowLevel,
                    loadedImage
                );
                if (window == nil) {
                    [loadedImage release];
                    RefreshOverlayWindowIdsCacheOnMainThread();
                    NSLog(@"MacSetPrivacyMode: Failed to create overlay window for display %u", (unsigned)displayId);
                    return OVERLAY_SYNC_CREATE_FAILED;
                }
                g_overlayWindows[displayId] = window;
                [window orderFrontRegardless];
            }
        }

        [loadedImage release];

        for (auto it = g_overlayWindows.begin(); it != g_overlayWindows.end(); ) {
            if (activeDisplayIds.find(it->first) == activeDisplayIds.end()) {
                NSWindow *window = it->second;
                [window orderOut:nil];
                [window close];
                [window release];
                it = g_overlayWindows.erase(it);
            } else {
                ++it;
            }
        }

        RefreshOverlayWindowIdsCacheOnMainThread();
        return g_overlayWindows.empty() ? OVERLAY_SYNC_NO_SCREENS : OVERLAY_SYNC_OK;
    }
}

// Must be called on the main thread while holding g_privacyModeMutex.
static void TeardownOverlayWindowsOnMainThread() {
    if (![NSThread isMainThread]) {
        NSLog(@"TeardownOverlayWindowsOnMainThread must be called on the main thread");
        return;
    }
    @autoreleasepool {
        for (auto &entry : g_overlayWindows) {
            NSWindow *window = entry.second;
            if (window != nil) {
                [window orderOut:nil];
                [window close];
                [window release];
            }
        }
        g_overlayWindows.clear();
        g_overlayWindowIds.clear();
    }
}

// Checks on-screen windows via CGWindowListCopyWindowInfo and elevates overlay windows
// to maxLevel + 1 (or re-orders them front) if any visible competing window appears above them.
// Must be called on the main thread while holding g_privacyModeMutex.
static void ProtectOverlayWindowLevelOnMainThread() {
    if (![NSThread isMainThread] || !g_privacyModeActive || g_overlayWindows.empty()) {
        return;
    }

    @autoreleasepool {
        std::set<CGWindowID> overlayWindowIds;
        for (const auto &entry : g_overlayWindows) {
            if (entry.second != nil) {
                NSInteger num = [entry.second windowNumber];
                if (num > 0) {
                    overlayWindowIds.insert((CGWindowID)num);
                }
            }
        }
        if (overlayWindowIds.empty()) {
            return;
        }

        CFArrayRef windowList = CGWindowListCopyWindowInfo(
            kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
            kCGNullWindowID
        );
        if (windowList == NULL) {
            return;
        }

        bool competingWindowAbove = false;
        size_t overlaysSeen = 0;
        CFIndex count = CFArrayGetCount(windowList);
        for (CFIndex i = 0; i < count; i++) {
            CFTypeRef item = CFArrayGetValueAtIndex(windowList, i);
            if (item == NULL || CFGetTypeID(item) != CFDictionaryGetTypeID()) {
                continue;
            }
            CFDictionaryRef info = (CFDictionaryRef)item;
            int64_t windowNum = 0;
            if (!GetCFDictionaryInt64(info, kCGWindowNumber, &windowNum) || windowNum <= 0) {
                continue;
            }
            if (overlayWindowIds.find((CGWindowID)windowNum) != overlayWindowIds.end()) {
                overlaysSeen++;
                if (overlaysSeen >= overlayWindowIds.size()) {
                    break;
                }
                continue;
            }

            double alpha = 1.0;
            if (GetCFDictionaryDouble(info, kCGWindowAlpha, &alpha) && alpha <= 0.0) {
                continue;
            }

            int64_t layer = 0;
            if (GetCFDictionaryInt64(info, kCGWindowLayer, &layer) &&
                layer >= g_overlayWindowLevel &&
                layer <= (int64_t)g_overlayBaseLevel + 1) {
                competingWindowAbove = true;
                break;
            }
        }

        CFRelease(windowList);

        if (competingWindowAbove) {
            int32_t upgradedLevel = g_overlayBaseLevel + 1;
            bool levelUpgraded = (g_overlayWindowLevel < upgradedLevel);
            if (levelUpgraded) {
                g_overlayWindowLevel = upgradedLevel;
                NSLog(@"Privacy overlay detected competing max-level window; raising overlay level to %d",
                      g_overlayWindowLevel);
            }
            for (const auto &entry : g_overlayWindows) {
                NSWindow *window = entry.second;
                if (window != nil) {
                    if ([window level] != (NSWindowLevel)g_overlayWindowLevel) {
                        [window setLevel:(NSWindowLevel)g_overlayWindowLevel];
                    }
                    [window orderFrontRegardless];
                }
            }
        }
    }
}

// Coalesces rapid screen/display change notifications onto the main queue.
// Safe to call from any thread without holding g_privacyModeMutex.
static void ScheduleOverlayScreenRefresh() {
    if (!g_privacyModeActiveAtomic.load(std::memory_order_acquire)) {
        return;
    }
    if (g_screenRefreshScheduled.exchange(true, std::memory_order_acq_rel)) {
        return;
    }
    uint64_t targetGen = g_privacySessionGen.load(std::memory_order_acquire);
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(SCREEN_REFRESH_DEBOUNCE_MS * NSEC_PER_MSEC)),
        dispatch_get_main_queue(),
        ^{
            MacPrivacyOverlayWindowsCallback overlayCallback = nullptr;
            std::vector<uint32_t> overlayIds;
            bool notifyOverlayWindows = false;
            bool shouldRequestExit = false;
            {
                std::lock_guard<std::mutex> lock(g_privacyModeMutex);
                if (g_privacySessionGen.load(std::memory_order_acquire) == targetGen) {
                    g_screenRefreshScheduled.store(false, std::memory_order_release);
                }
                if (!g_privacyModeActive ||
                    g_privacySessionGen.load(std::memory_order_acquire) != targetGen) {
                    return;
                }
                std::vector<uint32_t> prevIds = g_overlayWindowIds;
                OverlaySyncResult syncResult = SyncOverlayWindowsOnMainThread();
                if (g_overlayWindowIds != prevIds) {
                    overlayCallback = g_overlayWindowsCallback;
                    overlayIds = g_overlayWindowIds;
                    notifyOverlayWindows = true;
                }
                if (syncResult == OVERLAY_SYNC_CREATE_FAILED) {
                    shouldRequestExit = true;
                } else if (syncResult == OVERLAY_SYNC_OK) {
                    ProtectOverlayWindowLevelOnMainThread();
                }
            }
            if (notifyOverlayWindows) {
                InvokeOverlayWindowsCallback(overlayCallback, overlayIds);
            }
            if (shouldRequestExit) {
                RequestAsyncPrivacyModeExit(
                    MAC_PRIVACY_EXIT_ERROR,
                    "Failed to create overlay window after display change"
                );
            }
        }
    );
}

static void DisplayReconfigurationCallback(CGDirectDisplayID display, CGDisplayChangeSummaryFlags flags, void *userInfo) {
    (void)display;
    (void)userInfo;

    if (flags & kCGDisplayBeginConfigurationFlag) {
        return;
    }
    const CGDisplayChangeSummaryFlags relevantFlags =
        kCGDisplayAddFlag | kCGDisplayRemoveFlag | kCGDisplaySetModeFlag |
        kCGDisplayMovedFlag | kCGDisplayEnabledFlag | kCGDisplayDisabledFlag |
        kCGDisplayMirrorFlag | kCGDisplayUnMirrorFlag;
    if (flags & relevantFlags) {
        ScheduleOverlayScreenRefresh();
    }
}

// Must be called on the main thread while holding g_privacyModeMutex.
static void SetupDisplayWatchersOnMainThread() {
    if (![NSThread isMainThread]) {
        return;
    }
    CGDisplayRegisterReconfigurationCallback(DisplayReconfigurationCallback, NULL);

    if (g_screenParamsObserver == nil) {
        @autoreleasepool {
            id observer = [[NSNotificationCenter defaultCenter]
                addObserverForName:NSApplicationDidChangeScreenParametersNotification
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(NSNotification *note) {
                            (void)note;
                            ScheduleOverlayScreenRefresh();
                        }];
            g_screenParamsObserver = [observer retain];
        }
    }

    if (g_levelWatchdogTimer == NULL) {
        uint64_t targetGen = g_privacySessionGen.load(std::memory_order_acquire);
        dispatch_source_t timer = dispatch_source_create(
            DISPATCH_SOURCE_TYPE_TIMER,
            0,
            0,
            dispatch_get_main_queue()
        );
        if (timer != NULL) {
            dispatch_source_set_timer(
                timer,
                dispatch_time(DISPATCH_TIME_NOW, (int64_t)(LEVEL_WATCHDOG_INTERVAL_MS * NSEC_PER_MSEC)),
                LEVEL_WATCHDOG_INTERVAL_MS * NSEC_PER_MSEC,
                LEVEL_WATCHDOG_LEEWAY_MS * NSEC_PER_MSEC
            );
            dispatch_source_set_event_handler(timer, ^{
                std::lock_guard<std::mutex> lock(g_privacyModeMutex);
                if (!g_privacyModeActive ||
                    g_privacySessionGen.load(std::memory_order_acquire) != targetGen) {
                    return;
                }
                ProtectOverlayWindowLevelOnMainThread();
            });
            g_levelWatchdogTimer = timer;
            dispatch_resume(g_levelWatchdogTimer);
        }
    }
}

// Must be called on the main thread while holding g_privacyModeMutex.
static void TeardownDisplayWatchersOnMainThread() {
    if (![NSThread isMainThread]) {
        return;
    }
    if (g_levelWatchdogTimer != NULL) {
        dispatch_source_cancel(g_levelWatchdogTimer);
        dispatch_release(g_levelWatchdogTimer);
        g_levelWatchdogTimer = NULL;
    }
    if (g_screenParamsObserver != nil) {
        @autoreleasepool {
            [[NSNotificationCenter defaultCenter] removeObserver:g_screenParamsObserver];
            [g_screenParamsObserver release];
            g_screenParamsObserver = nil;
        }
    }
    CGDisplayRemoveReconfigurationCallback(DisplayReconfigurationCallback, NULL);
    g_screenRefreshScheduled.store(false, std::memory_order_release);
}

static bool IsPrivacyEscapeHotkeyEvent(CGEventType type, CGEventRef event) {
    if (type != kCGEventKeyDown) {
        return false;
    }
    CGKeyCode keyCode = (CGKeyCode)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
    if (keyCode != PRIVACY_ESCAPE_KEYCODE) {
        return false;
    }
    CGEventFlags flags = CGEventGetFlags(event) & PRIVACY_ESCAPE_CHECKED_MODIFIERS;
    return flags == PRIVACY_ESCAPE_REQUIRED_MODIFIERS;
}

static OSStatus EscapeHotKeyHandler(EventHandlerCallRef nextHandler, EventRef event, void *userData) {
    (void)nextHandler;
    (void)userData;
    EventHotKeyID hotKeyID;
    OSStatus status = GetEventParameter(
        event,
        kEventParamDirectObject,
        typeEventHotKeyID,
        NULL,
        sizeof(hotKeyID),
        NULL,
        &hotKeyID
    );
    if (status == noErr &&
        hotKeyID.signature == PRIVACY_ESCAPE_HOTKEY_SIGNATURE &&
        hotKeyID.id == PRIVACY_ESCAPE_HOTKEY_ID) {
        RequestAsyncPrivacyModeExit(MAC_PRIVACY_EXIT_LOCAL_ESCAPE, "Local escape hotkey (Carbon)");
        return noErr;
    }
    return eventNotHandledErr;
}

// Best-effort Carbon hotkey backup in case the event tap is temporarily disabled.
// Must be called on the main thread while holding g_privacyModeMutex.
static void SetupEscapeHotKeyOnMainThread() {
    if (![NSThread isMainThread] || g_escapeHotKeyRef != NULL) {
        return;
    }
    EventTargetRef target = GetApplicationEventTarget();
    if (target == NULL) {
        NSLog(@"MacSetPrivacyMode: GetApplicationEventTarget returned NULL; Carbon escape hotkey disabled.");
        return;
    }
    EventTypeSpec eventSpec;
    eventSpec.eventClass = kEventClassKeyboard;
    eventSpec.eventKind = kEventHotKeyPressed;

    g_escapeHotKeyUPP = NewEventHandlerUPP(EscapeHotKeyHandler);
    OSStatus status = InstallEventHandler(
        target,
        g_escapeHotKeyUPP,
        1,
        &eventSpec,
        NULL,
        &g_escapeHotKeyHandler
    );
    if (status != noErr) {
        NSLog(@"MacSetPrivacyMode: Failed to install Carbon escape hotkey handler (status %d)", (int)status);
        if (g_escapeHotKeyUPP != NULL) {
            DisposeEventHandlerUPP(g_escapeHotKeyUPP);
            g_escapeHotKeyUPP = NULL;
        }
        g_escapeHotKeyHandler = NULL;
        return;
    }

    EventHotKeyID hotKeyID;
    hotKeyID.signature = PRIVACY_ESCAPE_HOTKEY_SIGNATURE;
    hotKeyID.id = PRIVACY_ESCAPE_HOTKEY_ID;
    status = RegisterEventHotKey(
        PRIVACY_ESCAPE_KEYCODE,
        controlKey | optionKey | cmdKey,
        hotKeyID,
        target,
        0,
        &g_escapeHotKeyRef
    );
    if (status != noErr) {
        NSLog(@"MacSetPrivacyMode: Failed to register Carbon escape hotkey (status %d)", (int)status);
        RemoveEventHandler(g_escapeHotKeyHandler);
        g_escapeHotKeyHandler = NULL;
        if (g_escapeHotKeyUPP != NULL) {
            DisposeEventHandlerUPP(g_escapeHotKeyUPP);
            g_escapeHotKeyUPP = NULL;
        }
        g_escapeHotKeyRef = NULL;
    }
}

// Must be called on the main thread while holding g_privacyModeMutex.
static void TeardownEscapeHotKeyOnMainThread() {
    if (![NSThread isMainThread]) {
        return;
    }
    if (g_escapeHotKeyRef != NULL) {
        UnregisterEventHotKey(g_escapeHotKeyRef);
        g_escapeHotKeyRef = NULL;
    }
    if (g_escapeHotKeyHandler != NULL) {
        RemoveEventHandler(g_escapeHotKeyHandler);
        g_escapeHotKeyHandler = NULL;
    }
    if (g_escapeHotKeyUPP != NULL) {
        DisposeEventHandlerUPP(g_escapeHotKeyUPP);
        g_escapeHotKeyUPP = NULL;
    }
}

CGEventRef MyEventTapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    (void)proxy;
    (void)refcon;
    
    // Handle EventTap being disabled by system timeout
    if (type == kCGEventTapDisabledByTimeout) {
        NSLog(@"EventTap was disabled by timeout, re-enabling");
        if (g_eventTap) {
            CGEventTapEnable(g_eventTap, true);
        }
        return event;
    }
    
    // Handle EventTap being disabled by user input
    if (type == kCGEventTapDisabledByUserInput) {
        NSLog(@"EventTap was disabled by user input, re-enabling");
        if (g_eventTap) {
            CGEventTapEnable(g_eventTap, true);
        }
        return event;
    }
    
    // Allow events explicitly injected by enigo (remote input), identified via custom user data.
    int64_t userData = CGEventGetIntegerValueField(event, kCGEventSourceUserData);
    if (userData == ENIGO_INPUT_EXTRA_VALUE) {
        if (CGEventGetIntegerValueField(event, kCGEventSourceStateID) == kCGEventSourceStateHIDSystemState) {
            CGEventSetIntegerValueField(event, kCGEventSourceUserData, 0);
        }
        return event;
    }
    // Block local physical HID input, while recognizing the local escape hotkey asynchronously.
    if (CGEventGetIntegerValueField(event, kCGEventSourceStateID) == kCGEventSourceStateHIDSystemState) {
        if (IsPrivacyEscapeHotkeyEvent(type, event)) {
            RequestAsyncPrivacyModeExit(MAC_PRIVACY_EXIT_LOCAL_ESCAPE, "Local escape hotkey (CGEventTap)");
        }
        return NULL;
    }
    return event;
}

// Must be called on the main thread while holding g_privacyModeMutex.
// Returns true if EventTap was successfully created and enabled.
static bool SetupEventTapOnMainThread() {
    if (![NSThread isMainThread]) {
        NSLog(@"SetupEventTapOnMainThread must be called on the main thread");
        return false;
    }
    if (g_eventTap) {
        return true;
    }
    
    // Note: kCGEventTapDisabledByTimeout and kCGEventTapDisabledByUserInput are special
    // notification types (0xFFFFFFFE and 0xFFFFFFFF) that are delivered via the callback's
    // type parameter, not through the event mask. They should NOT be included in eventMask
    // as bit-shifting by these values causes undefined behavior.
    CGEventMask eventMask = (1 << kCGEventKeyDown) | (1 << kCGEventKeyUp) |
                            (1 << kCGEventLeftMouseDown) | (1 << kCGEventLeftMouseUp) |
                            (1 << kCGEventRightMouseDown) | (1 << kCGEventRightMouseUp) |
                            (1 << kCGEventOtherMouseDown) | (1 << kCGEventOtherMouseUp) |
                            (1 << kCGEventLeftMouseDragged) | (1 << kCGEventRightMouseDragged) |
                            (1 << kCGEventOtherMouseDragged) |
                            (1 << kCGEventMouseMoved) | (1 << kCGEventScrollWheel);
    
    g_eventTap = CGEventTapCreate(kCGHIDEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                                  eventMask, MyEventTapCallback, NULL);
    if (g_eventTap) {
        g_runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, g_eventTap, 0);
        CFRunLoopAddSource(CFRunLoopGetMain(), g_runLoopSource, kCFRunLoopCommonModes);
        CGEventTapEnable(g_eventTap, true);
        return true;
    }
    NSLog(@"MacSetPrivacyMode: Failed to create CGEventTap; input blocking not enabled.");
    return false;
}

// Must be called on the main thread while holding g_privacyModeMutex.
static void TeardownEventTapOnMainThread() {
    if (![NSThread isMainThread]) {
        NSLog(@"TeardownEventTapOnMainThread must be called on the main thread");
        return;
    }
    if (g_eventTap) {
        CGEventTapEnable(g_eventTap, false);
        CFRunLoopRemoveSource(CFRunLoopGetMain(), g_runLoopSource, kCFRunLoopCommonModes);
        CFRelease(g_runLoopSource);
        CFRelease(g_eventTap);
        g_eventTap = NULL;
        g_runLoopSource = NULL;
    }
}

// Internal function to turn off privacy mode without acquiring the mutex.
// Must be called on the main thread while holding g_privacyModeMutex.
static bool TurnOffPrivacyModeInternal() {
    if (!g_privacyModeActive) {
        return true;
    }

    // 1. Stop display/screen observers and level watchdog timer
    TeardownDisplayWatchersOnMainThread();

    // 2. Tear down local escape hotkey backup and input EventTap
    TeardownEscapeHotKeyOnMainThread();
    TeardownEventTapOnMainThread();

    // 3. Close and release all fullscreen overlay windows
    TeardownOverlayWindowsOnMainThread();

    g_overlayBaseLevel = 0;
    g_overlayWindowLevel = 0;
    g_privacyModeActive = false;
    g_privacyModeActiveAtomic.store(false, std::memory_order_release);
    g_privacyModeShutdownRequested.store(false, std::memory_order_release);

    return true;
}

extern "C" bool MacSetPrivacyMode(bool on) {
    if (![NSThread isMainThread]) {
        {
            std::lock_guard<std::mutex> lock(g_privacyModeMutex);
            if (g_privacyModeActive == on) {
                return true;
            }
        }
        // Main-thread callbacks (display watchers, level watchdog, deferred shutdown)
        // acquire g_privacyModeMutex, so never wait on the main queue while holding the mutex.
        __block bool result = false;
        dispatch_sync(dispatch_get_main_queue(), ^{
            result = MacSetPrivacyMode(on);
        });
        return result;
    }
    MacPrivacyOverlayWindowsCallback overlayCallback = nullptr;
    std::vector<uint32_t> overlayIds;
    bool notifyOverlayWindows = false;
    bool result = false;
    {
        std::lock_guard<std::mutex> lock(g_privacyModeMutex);
        if (on) {
            if (g_privacyModeActive) {
                return true;
            }

            // 1. Input blocking is mandatory: never display ignoresMouseEvents overlays without
            // blocking ordinary local physical keyboard and mouse input via CGEventTap.
            if (!SetupEventTapOnMainThread()) {
                return false;
            }

            // 2. Create per-screen NSWindowSharingNone fullscreen overlay windows
            g_overlayBaseLevel = CGWindowLevelForKey(kCGMaximumWindowLevelKey);
            g_overlayWindowLevel = g_overlayBaseLevel;
            if (SyncOverlayWindowsOnMainThread() != OVERLAY_SYNC_OK) {
                NSLog(@"MacSetPrivacyMode: Failed to create privacy overlay windows for connected displays");
                TeardownOverlayWindowsOnMainThread();
                TeardownEventTapOnMainThread();
                g_overlayBaseLevel = 0;
                g_overlayWindowLevel = 0;
                return false;
            }

            // 3. Bump session generation before starting observers/timers so they capture it
            g_privacySessionGen.fetch_add(1, std::memory_order_acq_rel);
            g_privacyModeShutdownRequested.store(false, std::memory_order_release);
            g_screenRefreshScheduled.store(false, std::memory_order_release);
            g_privacyModeActive = true;
            g_privacyModeActiveAtomic.store(true, std::memory_order_release);

            // 4. Register backup Carbon escape hotkey, screen/display observers, and level watchdog
            SetupEscapeHotKeyOnMainThread();
            SetupDisplayWatchersOnMainThread();
            ProtectOverlayWindowLevelOnMainThread();

            overlayCallback = g_overlayWindowsCallback;
            overlayIds = g_overlayWindowIds;
            notifyOverlayWindows = true;
            result = true;
        } else {
            bool wasActive = g_privacyModeActive;
            result = TurnOffPrivacyModeInternal();
            if (wasActive) {
                overlayCallback = g_overlayWindowsCallback;
                overlayIds = g_overlayWindowIds;
                notifyOverlayWindows = true;
            }
        }
    }
    if (notifyOverlayWindows) {
        InvokeOverlayWindowsCallback(overlayCallback, overlayIds);
    }
    return result;
}

#include <dlfcn.h>

static bool ReadCFDictBool(CFDictionaryRef dict, CFStringRef key, bool *outValue) {
    CFTypeRef val = CFDictionaryGetValue(dict, key);
    if (!val) {
        return false;
    }
    CFTypeID typeId = CFGetTypeID(val);
    if (typeId == CFBooleanGetTypeID()) {
        *outValue = CFBooleanGetValue(static_cast<CFBooleanRef>(val));
        return true;
    }
    if (typeId == CFNumberGetTypeID()) {
        int num = 0;
        if (CFNumberGetValue(static_cast<CFNumberRef>(val), kCFNumberIntType, &num)) {
            *outValue = (num != 0);
            return true;
        }
    }
    return false;
}

extern "C" bool MacLockScreenImmediate() {
    using LockScreenImmediateFn = void (*)();
    static LockScreenImmediateFn lockFn = []() -> LockScreenImmediateFn {
        void *handle = dlopen(
            "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login",
            RTLD_LAZY);
        if (!handle) {
            return nullptr;
        }
        void *sym = dlsym(handle, "SACLockScreenImmediate");
        if (!sym) {
            dlclose(handle);
            return nullptr;
        }
        return reinterpret_cast<LockScreenImmediateFn>(sym);
    }();
    if (!lockFn) {
        return false;
    }
    lockFn();
    return true;
}

// Returns 1 when locked/off-console, 0 when unlocked on-console, -1 when unavailable.
extern "C" int MacGetSessionLockState() {
    CFDictionaryRef dict = CGSessionCopyCurrentDictionary();
    if (!dict) {
        return -1;
    }
    bool screenLocked = false;
    bool hasScreenLocked = ReadCFDictBool(dict, CFSTR("CGSSessionScreenIsLocked"), &screenLocked);
    bool onConsole = true;
    bool hasOnConsole = ReadCFDictBool(dict, kCGSessionOnConsoleKey, &onConsole);
    CFRelease(dict);

    if (hasScreenLocked && screenLocked) {
        return 1;
    }
    if (hasOnConsole && !onConsole) {
        return 1;
    }
    if (hasScreenLocked || hasOnConsole) {
        return 0;
    }
    return -1;
}

extern "C" bool MacOpenMissionControl() {
    using CoreDockSendNotificationFn = void (*)(CFStringRef, void *);
    static CoreDockSendNotificationFn sendNotification = []() -> CoreDockSendNotificationFn {
        void *handle = dlopen(
            "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices",
            RTLD_LAZY);
        if (!handle) {
            return nullptr;
        }
        void *sym = dlsym(handle, "CoreDockSendNotification");
        if (!sym) {
            dlclose(handle);
            return nullptr;
        }
        return reinterpret_cast<CoreDockSendNotificationFn>(sym);
    }();
    if (sendNotification) {
        sendNotification(CFSTR("com.apple.expose.awake"), nullptr);
        return true;
    }
    @autoreleasepool {
        NSURL *appUrl = [NSURL fileURLWithPath:@"/System/Applications/Mission Control.app"];
        if (@available(macOS 10.15, *)) {
            NSWorkspaceOpenConfiguration *cfg = [NSWorkspaceOpenConfiguration configuration];
            [[NSWorkspace sharedWorkspace] openApplicationAtURL:appUrl
                                                  configuration:cfg
                                              completionHandler:nil];
            return true;
        }
        return [[NSWorkspace sharedWorkspace] openURL:appUrl];
    }
}

// Switches to the adjacent macOS Space using explicit Control down/up edges and
// SecondaryFn|NumericPad flags on the arrow key so WindowServer/Dock accepts the
// symbolic Spaces shortcut on macOS 27+.
extern "C" bool MacSwitchDesktop(bool next) {
    CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
    if (!source) {
        return false;
    }
    const CGKeyCode arrowKey = next ? kVK_RightArrow : kVK_LeftArrow;
    const CGEventFlags ctrlFlags = kCGEventFlagMaskControl;
    const CGEventFlags ctrlArrowFlags =
        kCGEventFlagMaskControl | kCGEventFlagMaskSecondaryFn | kCGEventFlagMaskNumericPad;
    const bool privacyTapActive = (g_eventTap != nullptr);

    auto postKey = [&](CGKeyCode keycode, bool keyDown, CGEventFlags flags) -> bool {
        CGEventRef event = CGEventCreateKeyboardEvent(source, keycode, keyDown);
        if (!event) {
            return false;
        }
        CGEventSetFlags(event, flags);
        if (privacyTapActive) {
            CGEventSetIntegerValueField(event, kCGEventSourceUserData, ENIGO_INPUT_EXTRA_VALUE);
        }
        CGEventPost(kCGHIDEventTap, event);
        CFRelease(event);
        return true;
    };

    bool ok = postKey(kVK_Control, true, ctrlFlags)
        && postKey(arrowKey, true, ctrlArrowFlags)
        && postKey(arrowKey, false, ctrlArrowFlags)
        && postKey(kVK_Control, false, 0);
    CFRelease(source);
    return ok;
}
