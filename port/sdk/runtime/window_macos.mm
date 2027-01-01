#import <Cocoa/Cocoa.h>
#import <QuartzCore/CAMetalLayer.h>
#include <pthread.h>
#include "../d3d/gpu_backend.h"
#import "../../packaging/macos/launcher.h"
extern "C" {
#include "port_window.h"
#include "port_config.h"
#include "port_runtime.h"
#include "../input/port_input.h"
#include "../xam/clipboard.h"
int PORT_MS_ABI port_game_main(void);
}

static void on_main(dispatch_block_t block)
{
    if ([NSThread isMainThread]) block();
    else dispatch_sync(dispatch_get_main_queue(), block);
}
static pthread_mutex_t input_mutex = PTHREAD_MUTEX_INITIALIZER;
extern "C" void port_window_input_lock(void) { pthread_mutex_lock(&input_mutex); }
extern "C" void port_window_input_unlock(void) { pthread_mutex_unlock(&input_mutex); }

int port_window_key_code(uintptr_t key, intptr_t)
{
    // Hardware key codes for the ANSI keyboard positions, independent of layout.
    static const e_port_key keys[] = {
        k_port_key_a,k_port_key_s,k_port_key_d,k_port_key_f,k_port_key_h,k_port_key_g,k_port_key_z,k_port_key_x,
        k_port_key_c,k_port_key_v,k_port_key_none,k_port_key_b,k_port_key_q,k_port_key_w,k_port_key_e,k_port_key_r,
        k_port_key_y,k_port_key_t,k_port_key_1,k_port_key_2,k_port_key_3,k_port_key_4,k_port_key_6,k_port_key_5,
        k_port_key_equals,k_port_key_9,k_port_key_7,k_port_key_minus,k_port_key_8,k_port_key_0,k_port_key_rbracket,k_port_key_o,
        k_port_key_u,k_port_key_lbracket,k_port_key_i,k_port_key_p,k_port_key_return,k_port_key_l,k_port_key_j,k_port_key_apostrophe,
        k_port_key_k,k_port_key_semicolon,k_port_key_backslash,k_port_key_comma,k_port_key_slash,k_port_key_n,k_port_key_m,k_port_key_period,
        k_port_key_tab,k_port_key_space,k_port_key_grave,k_port_key_backspace,k_port_key_none,k_port_key_escape,
        k_port_key_none,k_port_key_none,k_port_key_lshift,k_port_key_capslock,k_port_key_lalt,k_port_key_lctrl,
        k_port_key_rshift,k_port_key_ralt,k_port_key_rctrl
    };
    if (key < sizeof(keys)/sizeof(*keys)) return keys[key];
    switch (key) {
    case 96: return k_port_key_f5; case 97: return k_port_key_f6; case 98: return k_port_key_f7;
    case 99: return k_port_key_f3; case 100: return k_port_key_f8; case 101: return k_port_key_f9;
    case 103: return k_port_key_f11; case 109: return k_port_key_f10; case 111: return k_port_key_f12;
    case 114: return k_port_key_insert; case 115: return k_port_key_home; case 116: return k_port_key_pageup;
    case 117: return k_port_key_delete; case 118: return k_port_key_f4; case 119: return k_port_key_end;
    case 120: return k_port_key_f2; case 121: return k_port_key_pagedown; case 122: return k_port_key_f1;
    case 123: return k_port_key_left; case 124: return k_port_key_right;
    case 125: return k_port_key_down; case 126: return k_port_key_up;
    default: return k_port_key_none;
    }
}

static constexpr NSWindowStyleMask framed = NSWindowStyleMaskTitled | NSWindowStyleMaskResizable |
    NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable;
@interface H3Window : NSWindow <NSWindowDelegate, NSApplicationDelegate> {
    NSRect framedRect;
    BOOL transitioning, pendingMode, fullscreenFallback, waitingForActivation;
}
- (void)applyDisplayMode;
- (void)updateDrawableSize;
@end
static H3Window *window;
static CAMetalLayer *layer;
static pthread_mutex_t geometry_mutex = PTHREAD_MUTEX_INITIALIZER;
static unsigned pixel_width, pixel_height;
static unsigned render_width, render_height;
static unsigned long revision;
static bool focused = true;
static bool closed;
static bool modifiers[128];
static bool cursor_captured;
static bool smoke;
static int requested_mode;

// Balance AppKit's hide count and release relative input on every focus loss,
// even if the game is paused and never requests a change of cursor mode.
static void update_cursor()
{
    bool capture = !smoke && port_window_is_focused() && !__atomic_load_n(&closed, __ATOMIC_ACQUIRE) &&
                   window.isKeyWindow && port_input_mouse_capture();
    if (capture == cursor_captured) return;
    CGAssociateMouseAndMouseCursorPosition(!capture);
    if (capture) [NSCursor hide];
    else [NSCursor unhide];
    cursor_captured = capture;
}

@implementation H3Window
- (void)applyDisplayMode
{
    if (transitioning) {
        pendingMode = YES;
        return;
    }
    int mode = __atomic_load_n(&requested_mode, __ATOMIC_ACQUIRE);
    waitingForActivation = NO;
    if (self.styleMask & NSWindowStyleMaskFullScreen) {
        if (mode != PORT_WINDOW_MODE_FULLSCREEN) {
            pendingMode = YES;
            [self toggleFullScreen:nil];
        }
        return;
    }
    if (fullscreenFallback) {
        fullscreenFallback = NO;
        NSApp.presentationOptions = NSApplicationPresentationDefault;
    }
    if (mode == PORT_WINDOW_MODE_BORDERLESS) {
        if (self.styleMask & NSWindowStyleMaskTitled) framedRect = self.frame;
        NSScreen *screen = self.screen ?: NSScreen.mainScreen;
        self.styleMask = NSWindowStyleMaskBorderless;
        [self setFrame:screen.visibleFrame display:YES];
    } else {
        if (!(self.styleMask & NSWindowStyleMaskTitled)) {
            self.styleMask = framed;
            [self setFrame:framedRect display:YES];
        }
        if (mode == PORT_WINDOW_MODE_FULLSCREEN) {
            // A launch can race activation of the new app. Asking for a Space
            // before the window is active can leave us on the desktop instead.
            if (!NSApp.isActive || !self.isKeyWindow) {
                waitingForActivation = YES;
                return;
            }
            [self toggleFullScreen:nil];
        }
    }
}
- (void)windowWillEnterFullScreen:(NSNotification *)note { transitioning = YES; }
- (void)windowWillExitFullScreen:(NSNotification *)note { transitioning = YES; }
- (void)finishTransition
{
    transitioning = NO;
    if (pendingMode) {
        pendingMode = NO;
        dispatch_async(dispatch_get_main_queue(), ^{ [window applyDisplayMode]; });
    }
}
- (void)windowDidEnterFullScreen:(NSNotification *)note
{
    if (getenv("HALO3_FRAME_STATS")) NSLog(@"Halo 3 fullscreen native");
    [self finishTransition];
}
- (void)windowDidExitFullScreen:(NSNotification *)note { [self finishTransition]; }
- (void)windowDidFailToEnterFullScreen:(NSWindow *)sender
{
    transitioning = pendingMode = NO;
    // AppKit may reject creation of a new fullscreen Space. Once the
    // rollback finishes, cover the same screen in the existing Space.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self != window || __atomic_load_n(&closed, __ATOMIC_ACQUIRE)) return;
        if (__atomic_load_n(&requested_mode, __ATOMIC_ACQUIRE) != PORT_WINDOW_MODE_FULLSCREEN) {
            [self applyDisplayMode];
            return;
        }
        if (self.styleMask & NSWindowStyleMaskFullScreen) return;
        NSScreen *screen = self.screen ?: NSScreen.mainScreen;
        if (self.styleMask & NSWindowStyleMaskTitled) self->framedRect = self.frame;
        self->fullscreenFallback = YES;
        if (getenv("HALO3_FRAME_STATS")) NSLog(@"Halo 3 fullscreen fallback");
        NSApp.presentationOptions = NSApplicationPresentationAutoHideDock | NSApplicationPresentationAutoHideMenuBar;
        self.styleMask = NSWindowStyleMaskBorderless;
        [self setFrame:screen.frame display:YES];
    });
}
- (void)windowDidFailToExitFullScreen:(NSWindow *)sender { transitioning = pendingMode = NO; }
- (void)updateDrawableSize
{
    NSRect pixels = [self.contentView convertRectToBacking:self.contentView.bounds];
    layer.contentsScale = self.backingScaleFactor;
    // When the game already fills the window, let Core Animation scale the
    // final image. A 1440p game on a 4K display needs only a 1440p drawable.
    // Keep native backing pixels for letterboxing and smaller windows.
    CGSize size = pixels.size;
    if (!smoke && render_width && render_height && render_width * 5 != render_height * 9 &&
        size.width >= render_width && size.height >= render_height &&
        fabs(size.width * render_height - size.height * render_width) <= render_width)
        size = CGSizeMake(render_width, render_height);
    layer.drawableSize = size;
    if (getenv("HALO3_FRAME_STATS")) {
        const bool fullscreen = (self.styleMask & NSWindowStyleMaskFullScreen) || fullscreenFallback;
        NSLog(@"Halo 3 drawable %.0fx%.0f, view %.0fx%.0f, fullscreen %d",
              size.width, size.height, pixels.size.width, pixels.size.height, fullscreen);
    }
    pthread_mutex_lock(&geometry_mutex);
    pixel_width = size.width;
    pixel_height = size.height;
    ++revision;
    pthread_mutex_unlock(&geometry_mutex);
}
- (void)windowDidResize:(NSNotification *)note { [self updateDrawableSize]; }
- (void)windowDidChangeBackingProperties:(NSNotification *)note { [self updateDrawableSize]; }
- (BOOL)canBecomeKeyWindow { return YES; }
- (void)resumeDisplayMode
{
    if (!waitingForActivation) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self == window && self->waitingForActivation && !__atomic_load_n(&closed, __ATOMIC_ACQUIRE))
            [self applyDisplayMode];
    });
}
- (void)applicationDidBecomeActive:(NSNotification *)note { [self resumeDisplayMode]; }
- (void)windowDidBecomeKey:(NSNotification *)note
{
    __atomic_store_n(&focused, true, __ATOMIC_RELEASE);
    update_cursor();
    [self resumeDisplayMode];
}
- (void)windowWillClose:(NSNotification *)note
{
    __atomic_store_n(&closed, true, __ATOMIC_RELEASE);
    update_cursor();
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender
{
    // Let the game thread flush player data and drain the GPU on window close.
    [self close];
    // Keep the main queue running for the render thread's final window teardown.
    return NSTerminateCancel;
}
- (void)windowDidResignKey:(NSNotification *)note
{
    port_window_input_lock();
    __atomic_store_n(&focused, false, __ATOMIC_RELEASE);
    memset(modifiers, 0, sizeof(modifiers));
    port_input_release_all();
    port_window_input_unlock();
    update_cursor();
}
- (void)sendEvent:(NSEvent *)e
{
    port_window_input_lock();
    switch (e.type) {
    case NSEventTypeFlagsChanged: {
        unsigned key = e.keyCode;
        if (key < 128) {
            modifiers[key] = CGEventSourceKeyState(kCGEventSourceStateCombinedSessionState, key);
            port_input_key((e_port_key)port_window_key_code(key,0), modifiers[key]);
        }
        break;
    }
    case NSEventTypeKeyDown: case NSEventTypeKeyUp:
        if (!e.isARepeat) port_input_key((e_port_key)port_window_key_code(e.keyCode,0), e.type == NSEventTypeKeyDown);
        break;
    case NSEventTypeLeftMouseDown: case NSEventTypeLeftMouseUp: case NSEventTypeRightMouseDown:
    case NSEventTypeRightMouseUp: case NSEventTypeOtherMouseDown: case NSEventTypeOtherMouseUp:
        if ((unsigned)e.buttonNumber < k_port_mouse_button_count)
            port_input_mouse_button((e_port_mouse_button)e.buttonNumber, e.type == NSEventTypeLeftMouseDown ||
                e.type == NSEventTypeRightMouseDown || e.type == NSEventTypeOtherMouseDown);
        break;
    case NSEventTypeMouseMoved: case NSEventTypeLeftMouseDragged: case NSEventTypeRightMouseDragged:
    case NSEventTypeOtherMouseDragged: {
        NSRect bounds = self.contentView.bounds;
        NSPoint p = [self.contentView convertPoint:e.locationInWindow fromView:nil];
        port_input_mouse_position(p.x, NSMaxY(bounds)-p.y, bounds.size.width, bounds.size.height);
        if (port_input_mouse_raw()) port_input_mouse_raw_motion(e.deltaX, e.deltaY);
        else port_input_mouse_motion(e.deltaX, e.deltaY);
        break;
    }
    case NSEventTypeScrollWheel: port_input_mouse_wheel((e.scrollingDeltaY > 0) - (e.scrollingDeltaY < 0)); break;
    default: break;
    }
    port_window_input_unlock();
    // The game consumes keyboard events. Forwarding them to the default
    // content view also triggers AppKit's unhandled-key sound.
    if (e.type == NSEventTypeKeyDown || e.type == NSEventTypeKeyUp) return;
    [super sendEvent:e];
}
@end

int port_window_open(const char *title, unsigned width, unsigned height)
{
    __block int ok = 0;
    on_main(^{
        if (!window) {
            render_width = width;
            render_height = height;
            unsigned custom_width, custom_height;
            if (port_config_resolution(&custom_width, &custom_height)) {
                render_width = custom_width;
                render_height = custom_height;
            }
            NSScreen *screen = NSScreen.mainScreen;
            NSRect available = screen.visibleFrame;
            CGFloat scale = MIN(1.0, MIN(available.size.width * 0.9 / width, available.size.height * 0.9 / height));
            NSRect content = NSMakeRect(0, 0, round(width * scale), round(height * scale));
            window = [[H3Window alloc] initWithContentRect:content styleMask:framed
                backing:NSBackingStoreBuffered defer:NO];
            window.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
            window.releasedWhenClosed = NO;
            window.backgroundColor = NSColor.blackColor;
            window.title = [NSString stringWithUTF8String:title];
            window.acceptsMouseMovedEvents = YES;
            window.delegate = window;
            NSApp.delegate = window;
            layer = [CAMetalLayer layer];
            window.contentView.wantsLayer = YES;
            window.contentView.layer = layer;
            [window center];
            int mode = smoke ? PORT_WINDOW_MODE_WINDOWED : port_config_window_mode();
            __atomic_store_n(&requested_mode, mode, __ATOMIC_RELEASE);
            if (mode == PORT_WINDOW_MODE_BORDERLESS) [window applyDisplayMode];
            __atomic_store_n(&closed, false, __ATOMIC_RELEASE);
            [window makeKeyAndOrderFront:nil];
            [window updateDrawableSize];
            if (mode == PORT_WINDOW_MODE_FULLSCREEN)
                dispatch_async(dispatch_get_main_queue(), ^{ [window applyDisplayMode]; });
            port_window_input_lock();
            port_input_keyboard_attach(1);
            port_window_input_unlock();
        }
        ok = window != nil;
    });
    return ok;
}
void port_window_warming(unsigned completed, unsigned total)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        static NSTextField *label;
        if (!window || (total && completed >= total)) {
            [label removeFromSuperview];
            label = nil;
            return;
        }
        if (!label) {
            label = [NSTextField labelWithString:@""];
            label.font = [NSFont monospacedDigitSystemFontOfSize:16 weight:NSFontWeightMedium];
            label.textColor = NSColor.whiteColor;
            label.alignment = NSTextAlignmentCenter;
            label.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin | NSViewMaxYMargin;
            NSRect bounds = window.contentView.bounds;
            label.frame = NSMakeRect(0, NSMidY(bounds) - 14, NSWidth(bounds), 28);
            [window.contentView addSubview:label];
        }
        label.stringValue = total ? [NSString stringWithFormat:@"Warming pipelines   %u / %u", completed, total]
                                  : @"Preparing shaders…";
    });
}
void port_window_extent(unsigned *w, unsigned *h, unsigned long *rev)
{
    pthread_mutex_lock(&geometry_mutex);
    if (w) *w = pixel_width;
    if (h) *h = pixel_height;
    if (rev) *rev = revision;
    pthread_mutex_unlock(&geometry_mutex);
}
int port_window_system(void) { return PORT_WINDOW_SYSTEM_METAL; }
void *port_window_native_display(void) { return NULL; }
uintptr_t port_window_native_window(void)
{
    __block uintptr_t result; on_main(^{result = (uintptr_t)(__bridge void *)layer;}); return result;
}
int port_window_has_viewporter(void) { return 0; }
void port_window_render_size(unsigned width, unsigned height)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!window || smoke || (width == render_width && height == render_height)) return;
        render_width = width;
        render_height = height;
        [window updateDrawableSize];
    });
}
int port_window_pump(void)
{
    if (__atomic_load_n(&closed, __ATOMIC_ACQUIRE)) return 0;
    if (!smoke) {
        int mode = port_config_window_mode();
        if (mode != __atomic_load_n(&requested_mode, __ATOMIC_ACQUIRE)) {
            __atomic_store_n(&requested_mode, mode, __ATOMIC_RELEASE);
            dispatch_async(dispatch_get_main_queue(), ^{ [window applyDisplayMode]; });
        }
    }
    return 1;
}
int port_window_is_focused(void) { return __atomic_load_n(&focused, __ATOMIC_ACQUIRE); }
void port_window_close(void)
{
    on_main(^{
        [window close];
        window = nil;
        layer = nil;
        NSApp.presentationOptions = NSApplicationPresentationDefault;
    });
}
extern "C" void port_window_poll_input(void) {} // AppKit delivers events on the main run loop.
extern "C" void port_window_cursor_mode_changed(void)
{
    dispatch_async(dispatch_get_main_queue(), ^{ update_cursor(); });
}
int port_clipboard_host_set(const char *text)
{
    __block int ok = 0;
    on_main(^{ NSString *s = [NSString stringWithUTF8String:text]; if (s) {
        [NSPasteboard.generalPasteboard clearContents]; ok = [NSPasteboard.generalPasteboard setString:s forType:NSPasteboardTypeString];
    }});
    return ok;
}
int port_clipboard_host_get(char *text, unsigned long capacity)
{
    __block int ok = 0;
    on_main(^{ NSString *s = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
        ok = [s getCString:text maxLength:capacity encoding:NSUTF8StringEncoding]; });
    return ok;
}

extern "C" void PORT_MS_ABI port_write_error(const char *s)
{
    size_t left = strlen(s);
    while (left) {
        ssize_t n = write(STDERR_FILENO, s, left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        s += n; left -= n;
    }
}
extern "C" void PORT_MS_ABI port_exit(int code) { port_input_hardware_shutdown(); _exit(code); }
extern "C" void PORT_MS_ABI port_run_atexit(void) {}
// A dedicated stack keeps game main and its fibers independent of the AppKit run loop.
struct GameArgs { int argc; char **argv; };
static void *game_thread(void *context)
{
    GameArgs args = *static_cast<GameArgs *>(context);
    @autoreleasepool {
        port_install_crash_handler();
        if (smoke) {
            NSString *path = args.argc >= 3 ? [NSString stringWithUTF8String:args.argv[2]] :
                [NSBundle.mainBundle pathForResource:@"metal_rect" ofType:@"metal"];
            port_exit(port_metal_smoke(path.fileSystemRepresentation ?: "halo3.metallib", args.argc >= 4 ? args.argv[3] : nullptr));
        }
        // The simulation and audio mixer depend on sub-frame timer precision
        // even when no drawable is visible. Still allow system idle sleep.
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
        [NSProcessInfo.processInfo performActivityWithOptions:(NSActivityUserInteractive & ~NSActivityIdleSystemSleepDisabled)
            reason:@"Running Halo 3" usingBlock:^{
#ifdef HALO3_TEST_IPC
                port_write_error("port: entering main()\n");
#endif
                int result = port_game_main();
                port_exit_flush();
                port_exit(result);
            }];
    }
    return nullptr;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        smoke = argc >= 2 && !strcmp(argv[1], "--metal-smoke");
        const char *offscreen = getenv("HALO3_HEADLESS");
        const char *show = getenv("HALO3_WINDOW");
        bool headless = !smoke && ([NSProcessInfo.processInfo.arguments containsObject:@"--prepare"] ||
                                    (show ? !strcmp(show, "0") : offscreen && !strcmp(offscreen, "1")));
        [NSApp setActivationPolicy:headless ? NSApplicationActivationPolicyProhibited : NSApplicationActivationPolicyRegular];
        NSMenu *menu = [NSMenu new];
        NSMenuItem *appItem = [menu addItemWithTitle:@"Halo 3" action:nil keyEquivalent:@""];
        appItem.submenu = [[NSMenu alloc] initWithTitle:@"Halo 3"];
        [appItem.submenu addItemWithTitle:@"Hide Halo 3" action:@selector(hide:) keyEquivalent:@"h"];
        [appItem.submenu addItem:[NSMenuItem separatorItem]];
        [appItem.submenu addItemWithTitle:@"Quit Halo 3" action:@selector(terminate:) keyEquivalent:@"q"];
        if (!headless) NSApp.mainMenu = menu;
        [NSApp finishLaunching];
        if (!headless) [NSApp activateIgnoringOtherApps:YES];
        if (smoke) port_config_init();
        else {
            int result = h3_prepare_game(headless);
            if (result >= 0) return result;
        }
        // LaunchServices need not use the app directory as its working directory.
        NSString *nav = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"navmeshes"];
        if ([NSFileManager.defaultManager fileExistsAtPath:nav])
            setenv("HALO3_NAVMESH_DIR", nav.fileSystemRepresentation, 0);
        port_protect_poisoned_data();
        static GameArgs args = {argc, argv};
        pthread_t thread;
        pthread_attr_t attr;
        pthread_attr_init(&attr);
        pthread_attr_setstacksize(&attr, 8 * 1024 * 1024);
        int failed = pthread_create(&thread, &attr, game_thread, &args);
        pthread_attr_destroy(&attr);
        if (failed) return 1;
        pthread_detach(thread);
        [NSApp run];
    }
    return 0;
}

#include "config_host.h"
void port_config_host_display_mode(port_display_mode *out)
{
    CGDirectDisplayID id = CGMainDisplayID();
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(id);
    *out = {};
    if (mode) {
        out->width = CGDisplayModeGetPixelWidth(mode);
        out->height = CGDisplayModeGetPixelHeight(mode);
        out->hz = (unsigned)(CGDisplayModeGetRefreshRate(mode) + .5);
        CGDisplayModeRelease(mode);
    }
}
