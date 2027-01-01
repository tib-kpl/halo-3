#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "launcher.h"
#include "../launcher_theme.h"
#include "../launcher_lang.h"
#include "../../sdk/runtime/port_config.h"
#include "../../sdk/xam/xam_profile.h"

// Use the desktop launcher's artwork and logical rectangles. AppKit supplies
// text input, keyboard navigation, accessibility, drag and drop, and pickers.
static NSRect rect(UiRect r) { return NSMakeRect(r.x, r.y, r.w, r.h); }
static NSColor *color(uint32_t rgb)
{
    return [NSColor colorWithSRGBRed:(rgb >> 16) / 255.0 green:((rgb >> 8) & 255) / 255.0
                                blue:(rgb & 255) / 255.0 alpha:1];
}

@interface H3Button : NSButton
@property(nonatomic) BOOL primary;
@end

@implementation H3Button
- (void)drawRect:(NSRect)dirty
{
    BOOL hot = self.enabled && [self mouse:[self convertPoint:self.window.mouseLocationOutsideOfEventStream
                                                     fromView:nil] inRect:self.bounds];
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, .5, .5) xRadius:9 yRadius:9];
    uint32_t bg = !self.enabled ? COL_BTN_DIS :
        self.primary ? (self.highlighted ? COL_GOLD_DN : hot ? COL_GOLD_HI : COL_GOLD) :
                       (self.highlighted ? COL_BTN_DN : hot ? COL_BTN_HI : COL_BTN);
    [color(bg) setFill];
    [shape fill];
    [color(self.primary ? bg : hot ? COL_ACCENT : COL_LINE) setStroke];
    [shape stroke];
    NSDictionary *attrs = @{NSFontAttributeName:[NSFont systemFontOfSize:self.primary ? UI_FONT_ACTION : UI_FONT_BODY
                                                                 weight:self.primary ? NSFontWeightSemibold : NSFontWeightMedium],
        NSForegroundColorAttributeName:color(!self.enabled ? COL_TEXT_DIS : self.primary ? COL_INK : COL_TEXT)};
    NSSize size = [self.title sizeWithAttributes:attrs];
    [self.title drawAtPoint:NSMakePoint(round((NSWidth(self.bounds)-size.width)/2), round((NSHeight(self.bounds)-size.height)/2))
             withAttributes:attrs];
}
- (void)mouseEntered:(NSEvent *)event { self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { self.needsDisplay = YES; }
@end

@interface H3Launcher : NSView <NSWindowDelegate, NSApplicationDelegate, NSDraggingDestination> {
    H3Setup *_setup;
    NSImage *_background;
    NSTextField *_stage, *_detail, *_percent, *_validation;
    NSComboBox *_profile;
    NSPopUpButton *_language;
    NSButton *_skip;
    H3Button *_play, *_iso, *_folder, *_odst, *_close;
    NSProgressIndicator *_bar;
    BOOL _busy, _quit;
}
- (instancetype)initWithSetup:(H3Setup *)setup;
- (void)start:(NSString *)source extra:(NSString *)extra;
@end

@implementation H3Launcher
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)drawRect:(NSRect)dirty
{
    if (!_background) {
        int scale = (int)ceil(self.window.backingScaleFactor);
        Surface s = {UI_WIDTH * scale, UI_HEIGHT * scale, (float)scale, nullptr};
        NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nullptr
            pixelsWide:s.w pixelsHigh:s.h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
            colorSpaceName:NSDeviceRGBColorSpace bitmapFormat:0
            bytesPerRow:4 * s.w bitsPerPixel:32];
        s.px = (uint32_t *)bitmap.bitmapData;
        paint_backdrop(&s, 0);
        // launcher_theme writes 0x00RRGGBB. The AppKit bitmap expects RGBA bytes.
        for (int i = 0; i < s.w * s.h; ++i) s.px[i] = __builtin_bswap32((s.px[i] << 8) | 255);
        _background = [[NSImage alloc] initWithSize:self.bounds.size];
        [_background addRepresentation:bitmap];
    }
    [_background drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:nil];
}
- (void)viewDidChangeBackingProperties { _background = nil; self.needsDisplay = YES; }

- (NSTextField *)label:(NSString *)text box:(UiRect)box size:(int)size tint:(uint32_t)tint
{
    NSTextField *field = [NSTextField labelWithString:text];
    field.font = [NSFont systemFontOfSize:size weight:size >= UI_FONT_SECTION ? NSFontWeightSemibold : NSFontWeightRegular];
    field.textColor = color(tint);
    field.lineBreakMode = NSLineBreakByTruncatingTail;
    [field sizeToFit];
    field.frame = NSMakeRect(box.x, box.y + round((box.h - field.frame.size.height) / 2), box.w, field.frame.size.height);
    [self addSubview:field];
    return field;
}

- (H3Button *)button:(NSString *)name box:(UiRect)box action:(SEL)action
{
    H3Button *button = [[H3Button alloc] initWithFrame:rect(box)];
    button.bordered = NO;
    button.title = name;
    button.target = self;
    button.action = action;
    [button addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
          options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:button userInfo:nil]];
    [self addSubview:button];
    return button;
}

- (instancetype)initWithSetup:(H3Setup *)setup
{
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, UI_WIDTH, UI_HEIGHT)])) return nil;
    _setup = setup;
    [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    [self label:@"H3" box:(UiRect){25, 22, 48, 48} size:UI_FONT_SECTION tint:COL_TEXT].alignment = NSTextAlignmentCenter;
    NSTextField *title = [self label:@"HALO 3" box:ui_text_title size:UI_FONT_TITLE tint:COL_TEXT];
    title.attributedStringValue = [[NSAttributedString alloc] initWithString:title.stringValue attributes:@{
        NSFontAttributeName:title.font, NSForegroundColorAttributeName:title.textColor, NSKernAttributeName:@(UI_TITLE_SPACING)}];
    NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";
    [self label:[@"v" stringByAppendingString:version] box:(UiRect){681, 32, 95, 28} size:UI_FONT_SMALL tint:COL_TEXT_DIM].alignment = NSTextAlignmentRight;
    _language = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(496, 32, 193, 28) pullsDown:NO];
    _language.target = self;
    _language.action = @selector(languageChanged:);
    [_language setAccessibilityLabel:@"Language"];
    [self addSubview:_language];

    _stage = [self label:@"First-time setup" box:ui_text_stage size:UI_FONT_STAGE tint:COL_TEXT];
    _detail = [NSTextField wrappingLabelWithString:@""];
    _detail.frame = rect(ui_text_detail);
    _detail.font = [NSFont systemFontOfSize:UI_FONT_BODY];
    _detail.textColor = color(COL_TEXT_DIM);
    [self addSubview:_detail];
    _play = [self button:@"Play Halo 3" box:ui_primary action:@selector(play:)];
    _play.primary = YES;
    _iso = [self button:@"Select Halo 3 ISO" box:ui_primary action:@selector(pick:)];
    _folder = [self button:@"Choose extracted folder" box:ui_folder action:@selector(pick:)];
    _odst = [self button:@"Add DLC maps from ODST Disc 2 ISO" box:ui_odst action:@selector(pick:)];
    _bar = [[NSProgressIndicator alloc] initWithFrame:rect(ui_progress_bar)];
    _bar.indeterminate = NO;
    _bar.maxValue = 100;
    [self addSubview:_bar];
    _percent = [self label:@"0%" box:ui_text_percent size:UI_FONT_BODY tint:COL_ACCENT];
    _percent.alignment = NSTextAlignmentRight;

    [self label:@"Player profile" box:ui_text_profile size:UI_FONT_SECTION tint:COL_TEXT];
    [self label:@"Gamertag" box:ui_text_gamertag size:UI_FONT_BODY tint:COL_TEXT_DIM];
    [self label:@"1–15 characters" box:ui_text_limit size:UI_FONT_SMALL tint:COL_TEXT_DIM].alignment = NSTextAlignmentRight;
    _profile = [[NSComboBox alloc] initWithFrame:NSMakeRect(UI_INP_X, UI_INP_Y, UI_CHK_W, UI_INP_H)];
    _profile.controlSize = NSControlSizeLarge;
    _profile.font = [NSFont systemFontOfSize:UI_FONT_BODY];
    [_profile setAccessibilityLabel:@"Gamertag"];
    _profile.stringValue = setup.profile;
    [_profile addItemWithObjectValue:@"Player 1"];
    NSString *catalog = [NSString stringWithContentsOfFile:joinPath(setup.data, @"profiles/catalog.txt")
                                                  encoding:NSUTF8StringEncoding error:nil];
    for (NSString *entry in [catalog componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if (entry.length < 18 || [entry characterAtIndex:16] != ' ') continue;
        NSString *tag = [entry substringFromIndex:17];
        if (port_profile_gamertag_valid(tag.UTF8String)) [_profile addItemWithObjectValue:tag];
    }
    if (![_profile.objectValues containsObject:setup.profile]) [_profile addItemWithObjectValue:setup.profile];
    [self addSubview:_profile];
    _validation = [self label:@" " box:(UiRect){480, 204, 280, 22} size:UI_FONT_SMALL tint:COL_ERR];
    _skip = [NSButton checkboxWithTitle:@"Skip launcher on startup" target:self action:@selector(toggleSkip:)];
    _skip.state = setup.skip ? NSControlStateValueOn : NSControlStateValueOff;
    _skip.frame = NSMakeRect(UI_CHK_X, UI_CHK_Y - 4, UI_CHK_W, 26);
    _skip.font = [NSFont systemFontOfSize:UI_FONT_BODY];
    [self addSubview:_skip];
    [self label:@"Hold Shift on launch to reopen." box:ui_text_reopen size:UI_FONT_SMALL tint:COL_TEXT_DIM];
    [self label:@"Apple Metal" box:(UiRect){480, 277, 276, 29} size:UI_FONT_BODY tint:COL_TEXT];
    [self label:@"Performance shaders included" box:(UiRect){480, 301, 276, 26} size:UI_FONT_SMALL tint:COL_TEXT_DIM];

    [self label:@"Shader Cache" box:ui_text_extra size:UI_FONT_SECTION tint:COL_TEXT];
    [self label:@"Shaders warm up when the game starts." box:ui_text_extra_detail size:UI_FONT_SMALL tint:COL_TEXT_DIM];
    [self button:@"Rebuild Shaders" box:ui_rebuild action:nil].enabled = NO;
    [self label:@"Data folder" box:ui_text_data size:UI_FONT_SECTION tint:COL_TEXT];
    NSTextField *path = [self label:setup.data.stringByAbbreviatingWithTildeInPath box:ui_text_path size:UI_FONT_SMALL tint:COL_TEXT_DIM];
    path.lineBreakMode = NSLineBreakByTruncatingMiddle;
    path.toolTip = setup.data;
    [self button:@"Open data folder" box:ui_data action:@selector(openData:)];
    _close = [self button:@"Close" box:ui_close action:@selector(cancel:)];
    _close.keyEquivalent = @"\e";
    [self refresh:nil];
    return self;
}

- (void)refresh:(NSString *)error
{
    BOOL ready = _setup.disc != nil;
    _play.hidden = _busy || !ready;
    _play.keyEquivalent = ready && !_busy ? @"\r" : @"";
    _iso.hidden = _folder.hidden = _odst.hidden = _busy;
    _iso.title = ready ? @"Change disc ISO" : @"Select Halo 3 ISO";
    _iso.frame = rect(ready ? ui_change_iso : ui_primary);
    _iso.primary = !ready;
    _iso.keyEquivalent = ready || _busy ? @"" : @"\r";
    _folder.title = ready ? @"Choose folder" : @"Choose extracted folder";
    _folder.frame = rect(ready ? ui_change_folder : ui_folder);
    _profile.enabled = _skip.enabled = !_busy;
    _language.enabled = !_busy && !port_config_locked(PORT_SETTING_LANGUAGE);
    _bar.hidden = _percent.hidden = !_busy;
    _bar.doubleValue = 0;
    _percent.stringValue = @"0%";
    _stage.textColor = color(error ? COL_ERR : COL_TEXT);
    _stage.stringValue = _busy ? @"Checking disc" : error ? @"Setup incomplete" : ready ? @"Ready to play" : @"Set up Halo 3";
    _detail.stringValue = _busy ? @"Reading game files…" : error ?: (ready ? @"Retail disc ready." :
        @"Choose your Xbox 360 Halo 3 ISO or extracted folder, or drop it onto this window.");
    _detail.toolTip = _detail.stringValue;
    _close.title = _busy ? @"Cancel" : @"Close";
    _close.enabled = YES;
    if (_busy) return;
    BOOL dlc = [_setup hasDLC];
    _odst.title = dlc ? @"Change ODST Disc 2 ISO (DLC installed)" : @"Add DLC maps from ODST Disc 2 ISO";
    if (dlc && !error) _detail.stringValue = ready ? @"Retail disc and 13 extra multiplayer maps ready." :
        @"ODST Disc 2 maps installed. Choose your Halo 3 disc next.";
    FILE *menu = ready ? fopen(joinPath(_setup.disc, @"maps/mainmenu.map").fileSystemRepresentation, "rb") : nullptr;
    unsigned mask = launcher_scan_map_languages_fp(menu);
    if (menu) fclose(menu);
    int items[LAUNCHER_LANG_COUNT];
    int count = launcher_lang_build_list(mask, items, LAUNCHER_LANG_COUNT);
    char language[24];
    port_config_value(PORT_SETTING_LANGUAGE, language, sizeof(language));
    [_language removeAllItems];
    for (int i = 0; i < count; ++i) {
        const auto &choice = k_launcher_languages[items[i]];
        [_language addItemWithTitle:[@"Language: " stringByAppendingString:@(launcher_lang_short_label(choice.code))]];
        _language.lastItem.representedObject = @(choice.code);
        if (strcmp(choice.code, language) == 0) [_language selectItem:_language.lastItem];
    }
}

- (void)languageChanged:(id)sender
{
    if (port_config_set(PORT_SETTING_LANGUAGE, [_language.selectedItem.representedObject UTF8String]) > 0 &&
        port_config_save()) [self refresh:@"Couldn’t save the language in halo3.ini."];
}
- (void)toggleSkip:(id)sender
{
    _setup.skip = _skip.state == NSControlStateValueOn;
    NSString *error = [_setup savePreferences:_setup.disc];
    if (error) [self refresh:error];
}
- (void)openData:(id)sender
{
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:_setup.data isDirectory:YES]];
}
- (BOOL)readProfile
{
    NSString *name = [_profile.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!name.length) name = @"Player 1";
    if (!port_profile_gamertag_valid(name.UTF8String)) {
        _validation.stringValue = @"Start with a letter. Use single spaces.";
        [self.window makeFirstResponder:_profile];
        return NO;
    }
    _validation.stringValue = @"";
    _profile.stringValue = name;
    _setup.profile = name;
    return YES;
}

- (void)play:(id)sender
{
    if (_busy || !_setup.disc || ![self readProfile]) return;
    if (!port_profile_register_before_start(_setup.profile.UTF8String)) {
        [self refresh:@"Couldn’t save the gamertag. Check profiles/catalog.txt in the data folder."];
        return;
    }
    NSString *error = [_setup savePreferences:_setup.disc];
    if (error) { [self refresh:error]; return; }
    [NSApp stopModalWithCode:NSModalResponseOK];
}
- (void)cancel:(id)sender
{
    if (!_busy) [NSApp stopModalWithCode:NSModalResponseCancel];
    else {
        _setup.cancelled = YES;
        _close.enabled = NO;
        _stage.stringValue = @"Cancelling…";
    }
}
- (BOOL)windowShouldClose:(NSWindow *)sender
{
    _quit = YES;
    [self cancel:nil];
    return NO;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender
{
    [self windowShouldClose:self.window];
    return NSTerminateCancel;
}

- (void)start:(NSString *)source extra:(NSString *)extra
{
    if (_busy || ![self readProfile]) return;
    _busy = YES;
    [self refresh:nil];
    _setup.cancelled = NO;
    __weak H3Launcher *weakSelf = self;
    _setup.progress = ^(NSString *stage, NSString *detail, int percent) {
        dispatch_async(dispatch_get_main_queue(), ^{
            H3Launcher *view = weakSelf;
            if (!view || view->_setup.cancelled) return;
            view->_stage.stringValue = stage;
            view->_detail.stringValue = detail;
            view->_bar.doubleValue = percent;
            view->_percent.stringValue = [NSString stringWithFormat:@"%d%%", percent];
        });
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSString *error = [self->_setup installBase:source extra:extra detectODST:!extra];
            dispatch_async(dispatch_get_main_queue(), ^{
                self->_busy = NO;
                if (self->_quit) [self cancel:nil];
                else [self refresh:self->_setup.cancelled ? nil : error];
            });
        }
    });
}

- (void)pick:(id)sender
{
    NSOpenPanel *picker = [NSOpenPanel openPanel];
    picker.canChooseFiles = sender != _folder;
    picker.canChooseDirectories = sender != _iso;
    picker.prompt = @"Select";
    picker.message = sender == _odst ? @"Choose your Halo 3: ODST Disc 2 (Mythic) ISO or extracted folder." :
                     sender == _iso ? @"Choose your Xbox 360 Halo 3 ISO." :
                                      @"Choose your extracted Halo 3 disc folder or its maps folder.";
    if (sender != _folder) picker.allowedContentTypes = @[[UTType typeWithFilenameExtension:@"iso"]];
    if ([picker runModal] != NSModalResponseOK) return;
    if (sender == _odst) [self start:nil extra:picker.URL.path];
    else [self start:picker.URL.path extra:nil];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender
{
    return _busy ? NSDragOperationNone : NSDragOperationCopy;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender
{
    NSArray<NSURL *> *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class]
                       options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    if (_busy || urls.count != 1) return NO;
    [self start:urls.firstObject.path extra:nil];
    return YES;
}
@end

BOOL h3_run_launcher(H3Setup *setup, NSString *source, NSString *extra)
{
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, UI_WIDTH, UI_HEIGHT)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    window.title = @"Halo 3";
    window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    window.releasedWhenClosed = NO;
    H3Launcher *view = [[H3Launcher alloc] initWithSetup:setup];
    window.delegate = view;
    window.contentView = view;
    window.initialFirstResponder = view;
    NSApp.delegate = view;
    NSMenuItem *edit = [NSApp.mainMenu addItemWithTitle:@"Edit" action:nil keyEquivalent:@""];
    edit.submenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [edit.submenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit.submenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit.submenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit.submenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [window center];
    if (source || extra) [view start:source extra:extra];
    NSModalResponse result = [NSApp runModalForWindow:window];
    [NSApp.mainMenu removeItem:edit];
    NSApp.delegate = nil;
    window.delegate = nil;
    [window orderOut:nil];
    return result == NSModalResponseOK;
}
