#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#include <stdlib.h>
#include <string.h>

static NSImage *gDockIconImage = nil;
static NSString *gMenuTitle = nil;
static NSColor *gAccentColor = nil;
static BOOL gHasSeenBrowserWindow = NO;
static uint64_t gQuitCheckGeneration = 0;
static const NSInteger kTopBarTag = 0x41425442;       // 'ABTB'
static const NSInteger kRightPillTag = 0x41425042;    // 'ABPB'
static const NSInteger kLeftPillTag = 0x41424C50;     // 'ABLP'

/// Click-through overlay view so native window badges never intercept mouse clicks or drags.
@interface ABPassThroughView : NSView
@property (nonatomic, assign) NSInteger abTag;
@end

@implementation ABPassThroughView
- (NSInteger)tag {
    return self.abTag;
}
- (NSView *)hitTest:(NSPoint)point {
    return nil;
}
@end

static NSColor *ColorFromHex(NSString *hex) {
    if (!hex || hex.length < 6) {
        return [NSColor colorWithSRGBRed:0.09 green:0.45 blue:0.91 alpha:1.0];
    }
    NSString *clean = [hex hasPrefix:@"#"] ? [hex substringFromIndex:1] : hex;
    unsigned int rgb = 0;
    if (![[NSScanner scannerWithString:clean] scanHexInt:&rgb]) {
        return [NSColor colorWithSRGBRed:0.09 green:0.45 blue:0.91 alpha:1.0];
    }
    CGFloat r = ((rgb >> 16) & 0xFF) / 255.0;
    CGFloat g = ((rgb >> 8) & 0xFF) / 255.0;
    CGFloat b = (rgb & 0xFF) / 255.0;
    return [NSColor colorWithSRGBRed:r green:g blue:b alpha:1.0];
}

static BOOL IsBrowserWindow(NSWindow *window) {
    if (!window || !window.isVisible) return NO;
    if (window.isSheet) return NO;
    if ((window.styleMask & NSWindowStyleMaskTitled) == 0) return NO;
    if (window.frame.size.width < 320 || window.frame.size.height < 200) return NO;
    NSString *className = NSStringFromClass([window class]);
    // Skip tiny popups/tooltips/status windows; decorate Chromium browser windows.
    if ([className containsString:@"Panel"] || [className containsString:@"Menu"]) return NO;
    return YES;
}

static void EnsurePillBadge(NSView *frameView, NSInteger tag, NSRect frame, NSAutoresizingMaskOptions mask, NSFont *font, NSSize textSize) {
    NSView *existing = [frameView viewWithTag:tag];
    if (!existing) {
        ABPassThroughView *badge = [[ABPassThroughView alloc] initWithFrame:frame];
        badge.abTag = tag;
        badge.wantsLayer = YES;
        badge.layer.backgroundColor = (gAccentColor ?: NSColor.systemBlueColor).CGColor;
        badge.layer.cornerRadius = frame.size.height / 2.0;
        badge.layer.borderColor = [NSColor.whiteColor colorWithAlphaComponent:0.85].CGColor;
        badge.layer.borderWidth = 1.0;
        badge.autoresizingMask = mask;

        NSTextField *label = [[NSTextField alloc] initWithFrame:NSMakeRect(0, (frame.size.height - ceil(textSize.height)) / 2.0 - 0.5, frame.size.width, ceil(textSize.height) + 1.0)];
        label.stringValue = gMenuTitle;
        label.font = font;
        label.textColor = NSColor.whiteColor;
        label.alignment = NSTextAlignmentCenter;
        label.bordered = NO;
        label.drawsBackground = NO;
        label.editable = NO;
        label.selectable = NO;
        [badge addSubview:label];

        [frameView addSubview:badge positioned:NSWindowAbove relativeTo:nil];
    } else {
        existing.frame = frame;
        [frameView addSubview:existing positioned:NSWindowAbove relativeTo:nil];
    }
}

static void LayoutWindowBadges(NSWindow *window) {
    if (!IsBrowserWindow(window)) return;
    NSView *frameView = window.contentView.superview;
    if (!frameView) return;

    CGFloat w = frameView.bounds.size.width;
    CGFloat h = frameView.bounds.size.height;

    // 1. Full-width 3px colored accent strip along the top edge of the window.
    NSView *topBar = [frameView viewWithTag:kTopBarTag];
    if (!topBar) {
        ABPassThroughView *bar = [[ABPassThroughView alloc] initWithFrame:NSMakeRect(0, h - 3, w, 3)];
        bar.abTag = kTopBarTag;
        bar.wantsLayer = YES;
        bar.layer.backgroundColor = (gAccentColor ?: NSColor.systemBlueColor).CGColor;
        bar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
        [frameView addSubview:bar positioned:NSWindowAbove relativeTo:nil];
    } else {
        topBar.frame = NSMakeRect(0, h - 3, w, 3);
        [frameView addSubview:topBar positioned:NSWindowAbove relativeTo:nil];
    }

    // 2. Dual colored pill badges (top-right titlebar + top-left bookmark bar start).
    if (gMenuTitle.length > 0) {
        NSFont *font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightHeavy];
        NSDictionary *attrs = @{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: NSColor.whiteColor
        };
        NSSize textSize = [gMenuTitle sizeWithAttributes:attrs];
        CGFloat pillW = ceil(textSize.width) + 16.0;
        CGFloat pillH = 20.0;

        // Top-right titlebar area (left of the tab-search chevron).
        CGFloat rightX = MAX(80.0, w - pillW - 44.0);
        CGFloat rightY = h - 30.0;
        EnsurePillBadge(frameView, kRightPillTag,
                        NSMakeRect(rightX, rightY, pillW, pillH),
                        NSViewMinXMargin | NSViewMinYMargin, font, textSize);

        // Top-left bookmark bar start (right after the Apps `⊞ |` button, never overlaps tabs).
        CGFloat leftX = 44.0;
        CGFloat leftY = h - 103.0;
        EnsurePillBadge(frameView, kLeftPillTag,
                        NSMakeRect(leftX, leftY, pillW, pillH),
                        NSViewMaxXMargin | NSViewMinYMargin, font, textSize);
    }
}

static BOOL IsStandardBrowserWindow(NSWindow *win) {
    if (!win) return NO;
    if ([win isKindOfClass:[NSPanel class]]) return NO;
    if ([win level] != NSNormalWindowLevel) return NO;
    NSWindowStyleMask mask = [win styleMask];
    if ((mask & NSWindowStyleMaskTitled) == 0) return NO;
    if ((mask & NSWindowStyleMaskClosable) == 0) return NO;
    return YES;
}

static BOOL HasOpenBrowserWindow(void) {
    if (!NSApp) return NO;
    for (NSWindow *win in [NSApp windows]) {
        if (!IsStandardBrowserWindow(win)) continue;
        if ([win isVisible] || [win isMiniaturized]) {
            return YES;
        }
    }
    return NO;
}

static void ScheduleAutoQuitIfNoWindows(void) {
    if (!gHasSeenBrowserWindow) return;
    uint64_t generation = ++gQuitCheckGeneration;
    // Wait briefly so tab tear-off / window recreation transitions never trigger a false quit.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (generation != gQuitCheckGeneration) return;
        if (!NSApp) return;
        if (!HasOpenBrowserWindow()) {
            [NSApp terminate:nil];
        }
    });
}

static void ApplyAllWindowBadges(void) {
    if (!NSApp) return;
    for (NSWindow *win in [NSApp windows]) {
        LayoutWindowBadges(win);
    }
}

static void ApplyDockBranding(void) {
    if (!NSApp) return;
    if (gDockIconImage) {
        [NSApp setApplicationIconImage:gDockIconImage];
        [[NSApp dockTile] display];
    }
    if (gMenuTitle.length > 0) {
        NSMenu *mainMenu = [NSApp mainMenu];
        if (mainMenu && mainMenu.numberOfItems > 0) {
            NSMenuItem *appItem = [mainMenu itemAtIndex:0];
            if (appItem) {
                appItem.title = gMenuTitle;
                if (appItem.submenu) {
                    appItem.submenu.title = gMenuTitle;
                }
            }
        }
    }
    ApplyAllWindowBadges();
}

__attribute__((constructor))
static void AnyBrowserDockIconInit(int argc, const char **argv) {
    // Only run in the main Chromium browser process; never touch GPU/Renderer/Utility helpers.
    for (int i = 1; i < argc; i++) {
        if (argv[i] && strncmp(argv[i], "--type=", 7) == 0) {
            return;
        }
    }

    const char *iconPathC = getenv("ANYBROWSER_DOCK_ICON_PATH");
    const char *tagC = getenv("ANYBROWSER_DOCK_TAG");
    const char *colorC = getenv("ANYBROWSER_DOCK_COLOR");

    NSString *iconPath = (iconPathC && iconPathC[0] != '\0') ? [NSString stringWithUTF8String:iconPathC] : nil;
    NSString *tag = (tagC && tagC[0] != '\0') ? [NSString stringWithUTF8String:tagC] : nil;
    NSString *colorHex = (colorC && colorC[0] != '\0') ? [NSString stringWithUTF8String:colorC] : nil;

    // Strip injection env vars immediately so spawned child processes never load this dylib.
    unsetenv("DYLD_INSERT_LIBRARIES");
    unsetenv("ANYBROWSER_DOCK_ICON_PATH");
    unsetenv("ANYBROWSER_DOCK_TAG");
    unsetenv("ANYBROWSER_DOCK_COLOR");

    if (!iconPath && !tag) {
        return;
    }

    if (iconPath) {
        gDockIconImage = [[NSImage alloc] initWithContentsOfFile:iconPath];
    }
    gMenuTitle = tag;
    gAccentColor = ColorFromHex(colorHex);

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:NSApplicationDidFinishLaunchingNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
                    ApplyDockBranding();
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{ ApplyDockBranding(); });
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{ ApplyDockBranding(); });
                }];

    [nc addObserverForName:NSApplicationDidBecomeActiveNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
                    ApplyDockBranding();
                }];

    [nc addObserverForName:NSWindowDidBecomeMainNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
                    if ([note.object isKindOfClass:[NSWindow class]]) {
                        NSWindow *win = (NSWindow *)note.object;
                        if (IsStandardBrowserWindow(win)) {
                            gHasSeenBrowserWindow = YES;
                        }
                        LayoutWindowBadges(win);
                    }
                }];

    [nc addObserverForName:NSWindowDidResizeNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
                    if ([note.object isKindOfClass:[NSWindow class]]) {
                        LayoutWindowBadges((NSWindow *)note.object);
                    }
                }];

    [nc addObserverForName:NSWindowWillCloseNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
                    if ([note.object isKindOfClass:[NSWindow class]]) {
                        NSWindow *win = (NSWindow *)note.object;
                        if (IsStandardBrowserWindow(win)) {
                            if ([win isVisible] || [win isMiniaturized]) {
                                gHasSeenBrowserWindow = YES;
                            }
                            ScheduleAutoQuitIfNoWindows();
                        }
                    }
                }];
}
