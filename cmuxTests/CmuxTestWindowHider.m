//  CmuxTestWindowHider.m
//
//  Fork: App-host tests open and close hundreds of windows on the screen of
//  the person who runs them. This constructor runs when the test bundle loads
//  (before the app makes its first window) and makes every window of the test
//  process fully transparent, lets clicks through it, and ignores the app's
//  requests to come to the front. xcodebuild starts it in the background.
//
//  The windows stay ordered in, with their real frames. Code that reads a
//  window's `alphaValue` or `ignoresMouseEvents` gets the value that was set,
//  as if nothing were hidden. This file is only in the cmuxTests bundle, so
//  the app itself doesn't have it.
//
//  TEST_RUNNER_CMUX_SHOW_TEST_WINDOWS=1 in the environment of xcodebuild turns
//  it off, for watching a test. Guarded by AppHostWindowHidingTests.

#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

static const void *const CmuxRequestedAlphaKey = &CmuxRequestedAlphaKey;
static const void *const CmuxRequestedMouseKey = &CmuxRequestedMouseKey;

static void (*CmuxSetAlpha)(NSWindow *, SEL, CGFloat);
static CGFloat (*CmuxGetAlpha)(NSWindow *, SEL);
static void (*CmuxSetIgnoresMouse)(NSWindow *, SEL, BOOL);
static BOOL (*CmuxGetIgnoresMouse)(NSWindow *, SEL);

/// Replaces an instance method and returns the implementation it had.
static IMP CmuxReplace(Class cls, SEL selector, id block) {
    Method method = class_getInstanceMethod(cls, selector);
    NSCAssert(method != NULL, @"%@ has no %@", cls, NSStringFromSelector(selector));
    return method_setImplementation(method, imp_implementationWithBlock(block));
}

static void CmuxRequest(NSWindow *window, const void *key, NSNumber *value) {
    objc_setAssociatedObject(window, key, value, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

/// Whether the code at this return address belongs to macOS. AppKit reads the
/// alpha value when it makes or moves a window, and has to get the hidden one.
static BOOL CmuxIsSystemCode(void *address) {
    Dl_info info;
    return dladdr(address, &info) != 0 && strncmp(info.dli_fname, "/System/", 8) == 0;
}

static void CmuxHideWindow(NSWindow *window) {
    // Setting the value it already has records it and applies the hidden one.
    window.alphaValue = window.alphaValue;
    window.ignoresMouseEvents = window.ignoresMouseEvents;
}

static void CmuxHideWindowsOfTestProcess(void) {
    Class window = NSWindow.class;
    CmuxSetAlpha = (void *)CmuxReplace(window, @selector(setAlphaValue:), ^(NSWindow *self, CGFloat alpha) {
        CmuxRequest(self, CmuxRequestedAlphaKey, @(alpha));
        CmuxSetAlpha(self, @selector(setAlphaValue:), 0);
    });
    CmuxGetAlpha = (void *)CmuxReplace(window, @selector(alphaValue), ^CGFloat(NSWindow *self) {
        BOOL isSystem = CmuxIsSystemCode(__builtin_return_address(0));
        NSNumber *requested = isSystem ? nil : objc_getAssociatedObject(self, CmuxRequestedAlphaKey);
        return requested ? requested.doubleValue : CmuxGetAlpha(self, @selector(alphaValue));
    });
    CmuxSetIgnoresMouse = (void *)CmuxReplace(window, @selector(setIgnoresMouseEvents:), ^(NSWindow *self, BOOL ignores) {
        CmuxRequest(self, CmuxRequestedMouseKey, @(ignores));
        CmuxSetIgnoresMouse(self, @selector(setIgnoresMouseEvents:), YES);
    });
    CmuxGetIgnoresMouse = (void *)CmuxReplace(window, @selector(ignoresMouseEvents), ^BOOL(NSWindow *self) {
        BOOL isSystem = CmuxIsSystemCode(__builtin_return_address(0));
        NSNumber *requested = isSystem ? nil : objc_getAssociatedObject(self, CmuxRequestedMouseKey);
        return requested ? requested.boolValue : CmuxGetIgnoresMouse(self, @selector(ignoresMouseEvents));
    });

    // Every window, panel, sheet, popover and menu goes through one of these.
    SEL plain = @selector(initWithContentRect:styleMask:backing:defer:);
    __block NSWindow *(*initPlain)(NSWindow *, SEL, NSRect, NSWindowStyleMask, NSBackingStoreType, BOOL);
    initPlain = (void *)CmuxReplace(window, plain, ^NSWindow *(NSWindow *self, NSRect rect, NSWindowStyleMask style,
                                                              NSBackingStoreType backing, BOOL defer) {
        NSWindow *made = initPlain(self, plain, rect, style, backing, defer);
        CmuxHideWindow(made);
        return made;
    });
    SEL onScreen = @selector(initWithContentRect:styleMask:backing:defer:screen:);
    __block NSWindow *(*initOnScreen)(NSWindow *, SEL, NSRect, NSWindowStyleMask, NSBackingStoreType, BOOL, NSScreen *);
    initOnScreen = (void *)CmuxReplace(window, onScreen, ^NSWindow *(NSWindow *self, NSRect rect, NSWindowStyleMask style,
                                                                    NSBackingStoreType backing, BOOL defer, NSScreen *screen) {
        NSWindow *made = initOnScreen(self, onScreen, rect, style, backing, defer, screen);
        CmuxHideWindow(made);
        return made;
    });
}

static void CmuxKeepTestProcessInBackground(void) {
    CmuxReplace(NSApplication.class, @selector(activateIgnoringOtherApps:), ^(NSApplication *self, BOOL ignoring) {});
    if (@available(macOS 14.0, *)) {
        CmuxReplace(NSApplication.class, @selector(activate), ^(NSApplication *self) {});
    }
    SEL selector = @selector(activateWithOptions:);
    __block BOOL (*activate)(NSRunningApplication *, SEL, NSApplicationActivationOptions);
    activate = (void *)CmuxReplace(NSRunningApplication.class, selector,
                                   ^BOOL(NSRunningApplication *self, NSApplicationActivationOptions options) {
        return self.processIdentifier == getpid() ? NO : activate(self, selector, options);
    });
}

__attribute__((constructor)) static void CmuxInstallTestWindowHider(void) {
    if ([NSProcessInfo.processInfo.environment[@"CMUX_SHOW_TEST_WINDOWS"] isEqualToString:@"1"]) {
        return;
    }
    CmuxHideWindowsOfTestProcess();
    CmuxKeepTestProcessInBackground();
}
