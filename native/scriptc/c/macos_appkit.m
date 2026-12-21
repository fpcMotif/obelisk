// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

#import <AppKit/AppKit.h>
#import <CoreServices/CoreServices.h>
#import <Foundation/Foundation.h>

#include "obelisk_shim.h"

#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define OB_MACOS_MAX_PATH 4096
#define OB_BUILD_OUTPUT_CAP 32768
#define OB_EVENT_QUEUE_CAP 512

@interface ObEventEntry : NSObject
@property (nonatomic, assign) int32_t kind;
@property (nonatomic, assign) int32_t arg;
@property (nonatomic, copy) NSString *text;
@end

@implementation ObEventEntry
@end

@interface ObTimelineRowData : NSObject
@property (nonatomic, copy) NSString *badge;
@property (nonatomic, copy) NSString *meta;
@property (nonatomic, copy) NSString *preview;
@property (nonatomic, assign) BOOL isError;
@end

@implementation ObTimelineRowData
- (instancetype)init {
    self = [super init];
    if (self != nil) {
        _badge = @"";
        _meta = @"";
        _preview = @"";
        _isError = NO;
    }
    return self;
}
@end

@interface ObSidebarCellView : NSTableCellView
@property (nonatomic, strong) NSTextField *primaryLabel;
@property (nonatomic, strong) NSTextField *secondaryLabel;
@end

@implementation ObSidebarCellView
- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        NSTextField *primary = [NSTextField labelWithString:@""];
        primary.translatesAutoresizingMaskIntoConstraints = NO;
        primary.font = [NSFont systemFontOfSize:13.0 weight:NSFontWeightSemibold];
        primary.textColor = [NSColor labelColor];
        primary.lineBreakMode = NSLineBreakByTruncatingTail;
        primary.maximumNumberOfLines = 1;

        NSTextField *secondary = [NSTextField labelWithString:@""];
        secondary.translatesAutoresizingMaskIntoConstraints = NO;
        secondary.font = [NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular];
        secondary.textColor = [NSColor secondaryLabelColor];
        secondary.lineBreakMode = NSLineBreakByTruncatingTail;
        secondary.maximumNumberOfLines = 1;

        [self addSubview:primary];
        [self addSubview:secondary];

        [NSLayoutConstraint activateConstraints:@[
            [primary.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10.0],
            [primary.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10.0],
            [primary.topAnchor constraintEqualToAnchor:self.topAnchor constant:6.0],

            [secondary.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10.0],
            [secondary.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10.0],
            [secondary.topAnchor constraintEqualToAnchor:primary.bottomAnchor constant:2.0],
        ]];

        _primaryLabel = primary;
        _secondaryLabel = secondary;
    }
    return self;
}
@end

@interface ObTimelineCellView : NSTableCellView
@property (nonatomic, strong) NSTextField *headerLabel;
@property (nonatomic, strong) NSTextField *previewLabel;
@end

@implementation ObTimelineCellView
- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self != nil) {
        self.wantsLayer = YES;

        NSTextField *header = [NSTextField labelWithString:@""];
        header.translatesAutoresizingMaskIntoConstraints = NO;
        header.font = [NSFont monospacedSystemFontOfSize:11.5 weight:NSFontWeightSemibold];
        header.textColor = [NSColor labelColor];
        header.lineBreakMode = NSLineBreakByTruncatingTail;
        header.maximumNumberOfLines = 1;

        NSTextField *preview = [NSTextField wrappingLabelWithString:@""];
        preview.translatesAutoresizingMaskIntoConstraints = NO;
        preview.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular];
        preview.textColor = [NSColor secondaryLabelColor];
        preview.lineBreakMode = NSLineBreakByTruncatingTail;
        preview.maximumNumberOfLines = 2;

        [self addSubview:header];
        [self addSubview:preview];

        [NSLayoutConstraint activateConstraints:@[
            [header.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10.0],
            [header.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10.0],
            [header.topAnchor constraintEqualToAnchor:self.topAnchor constant:5.0],

            [preview.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10.0],
            [preview.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10.0],
            [preview.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:2.0],
        ]];

        _headerLabel = header;
        _previewLabel = preview;
    }
    return self;
}
@end

static NSMutableArray<ObEventEntry *> *g_event_queue = nil;
static FSEventStreamRef g_fs_stream = NULL;
static uint8_t g_fs_dirty = 0;

static NSLock *g_build_lock = nil;
static NSTask *g_build_task = nil;
static int32_t g_build_state = OB_BUILD_IDLE;
static int32_t g_build_exit_code = 0;
static NSMutableData *g_build_output = nil;

static void ob_ensure_globals(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        g_event_queue = [[NSMutableArray alloc] initWithCapacity:32];
        g_build_lock = [[NSLock alloc] init];
        g_build_output = [[NSMutableData alloc] initWithCapacity:4096];
    });
}

static NSString *ob_nsstring_from_utf8(const uint8_t *ptr, size_t len) {
    if (ptr == NULL || len == 0) {
        return @"";
    }
    NSString *s = [[NSString alloc] initWithBytes:ptr length:len encoding:NSUTF8StringEncoding];
    if (s != nil) {
        return s;
    }
    NSString *fallback = [[NSString alloc] initWithBytes:ptr length:len encoding:NSISOLatin1StringEncoding];
    return (fallback != nil) ? fallback : @"";
}

static NSArray<NSString *> *ob_split_newline_items(const uint8_t *ptr, size_t len, BOOL omitEmpty) {
    if (ptr == NULL || len == 0) {
        return @[];
    }
    NSString *joined = ob_nsstring_from_utf8(ptr, len);
    if (joined.length == 0) {
        return @[];
    }
    NSArray<NSString *> *parts = [joined componentsSeparatedByString:@"\n"];
    if (!omitEmpty) {
        return parts;
    }
    NSMutableArray<NSString *> *filtered = [NSMutableArray arrayWithCapacity:parts.count];
    for (NSString *item in parts) {
        if (item.length > 0) {
            [filtered addObject:item];
        }
    }
    return filtered;
}

static void ob_wake_runloop(void) {
    if (NSApp != nil) {
        NSEvent *ev = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                         location:NSZeroPoint
                                    modifierFlags:0
                                        timestamp:0.0
                                     windowNumber:0
                                          context:nil
                                          subtype:0
                                            data1:0
                                            data2:0];
        if (ev != nil) {
            [NSApp postEvent:ev atStart:NO];
        }
    }
}

static void ob_push_event(int32_t kind, int32_t arg, NSString *text) {
    ob_ensure_globals();
    NSString *safeText = (text != nil) ? text : @"";

    ObEventEntry *last = g_event_queue.lastObject;
    if (last != nil) {
        if (kind == OB_EVT_FS_CHANGED && last.kind == OB_EVT_FS_CHANGED) {
            ob_wake_runloop();
            return;
        }
        if (kind == OB_EVT_SEARCH_CHANGED && last.kind == OB_EVT_SEARCH_CHANGED) {
            last.text = safeText;
            ob_wake_runloop();
            return;
        }
    }

    if (g_event_queue.count >= OB_EVENT_QUEUE_CAP) {
        [g_event_queue removeObjectAtIndex:0];
    }

    ObEventEntry *entry = [[ObEventEntry alloc] init];
    entry.kind = kind;
    entry.arg = arg;
    entry.text = safeText;
    [g_event_queue addObject:entry];
    ob_wake_runloop();
}

static void ob_append_build_data_locked(NSData *chunk) {
    if (chunk == nil || chunk.length == 0) {
        return;
    }
    const NSUInteger cap = OB_BUILD_OUTPUT_CAP;
    if (chunk.length >= cap) {
        NSData *tail = [chunk subdataWithRange:NSMakeRange(chunk.length - cap, cap)];
        [g_build_output setData:tail];
        return;
    }
    if (g_build_output.length + chunk.length > cap) {
        NSUInteger drop = (g_build_output.length + chunk.length) - cap;
        [g_build_output replaceBytesInRange:NSMakeRange(0, drop) withBytes:NULL length:0];
    }
    [g_build_output appendData:chunk];
}

static int ob_write_all_fd(int fd, const char *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, buf + off, len - off);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return -1;
        }
        if (n == 0) {
            return -1;
        }
        off += (size_t)n;
    }
    return 0;
}

static NSString *ob_resolve_executable_in_path(NSString *name, NSString *searchPath) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([name containsString:@"/"]) {
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:name isDirectory:&isDir] && !isDir) {
            return name;
        }
        return nil;
    }
    NSArray<NSString *> *dirs = [searchPath componentsSeparatedByString:@":"];
    for (NSString *dir in dirs) {
        if (dir.length == 0) {
            continue;
        }
        NSString *candidate = [dir stringByAppendingPathComponent:name];
        if ([fm isExecutableFileAtPath:candidate]) {
            return candidate;
        }
    }
    return nil;
}

@interface ObUiBridge : NSObject <
    NSWindowDelegate,
    NSTableViewDataSource,
    NSTableViewDelegate,
    NSSearchFieldDelegate,
    NSSplitViewDelegate
>

@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) NSSegmentedControl *modeControl;
@property (nonatomic, strong) NSSearchField *searchField;
@property (nonatomic, strong) NSPopUpButton *sourcePopup;
@property (nonatomic, strong) NSPopUpButton *projectPopup;
@property (nonatomic, strong) NSButton *refreshButton;
@property (nonatomic, strong) NSButton *buildButton;

@property (nonatomic, strong) NSSplitView *mainSplitView;
@property (nonatomic, strong) NSView *leftPane;
@property (nonatomic, strong) NSView *rightPane;

@property (nonatomic, strong) NSTextField *statusLabel;
@property (nonatomic, strong) NSTableView *sidebarTable;

@property (nonatomic, strong) NSTextField *headerTitleLabel;
@property (nonatomic, strong) NSTextField *headerMetaLabel;
@property (nonatomic, strong) NSPopUpButton *subagentPopup;
@property (nonatomic, strong) NSButton *primaryActionButton;
@property (nonatomic, strong) NSButton *secondaryActionButton;
@property (nonatomic, strong) NSButton *jumpActionButton;

@property (nonatomic, strong) NSSplitView *rightSplitView;
@property (nonatomic, strong) NSView *timelinePane;
@property (nonatomic, strong) NSTableView *timelineTable;
@property (nonatomic, strong) NSView *detailPane;
@property (nonatomic, strong) NSScrollView *detailScrollView;
@property (nonatomic, strong) NSTextView *detailTextView;

@property (nonatomic, strong) NSMutableArray<NSString *> *sidebarPrimaries;
@property (nonatomic, strong) NSMutableArray<NSString *> *sidebarSecondaries;
@property (nonatomic, strong) NSMutableArray<NSString *> *stagedSidebarPrimaries;
@property (nonatomic, strong) NSMutableArray<NSString *> *stagedSidebarSecondaries;

@property (nonatomic, strong) NSMutableArray<ObTimelineRowData *> *timelineRows;
@property (nonatomic, strong) NSMutableArray<ObTimelineRowData *> *stagedTimelineRows;

@property (nonatomic, assign) BOOL isUpdatingUI;
@property (nonatomic, assign) int32_t currentMode;

@end

@implementation ObUiBridge

- (instancetype)init {
    self = [super init];
    if (self != nil) {
        _sidebarPrimaries = [NSMutableArray array];
        _sidebarSecondaries = [NSMutableArray array];
        _stagedSidebarPrimaries = [NSMutableArray array];
        _stagedSidebarSecondaries = [NSMutableArray array];
        _timelineRows = [NSMutableArray array];
        _stagedTimelineRows = [NSMutableArray array];
        _isUpdatingUI = NO;
        _currentMode = OB_MODE_SESSIONS;
    }
    return self;
}

- (void)setupMenus {
    NSMenu *mainMenu = [[NSMenu alloc] initWithTitle:@"MainMenu"];

    // Application menu
    NSMenuItem *appMenuItem = [[NSMenuItem alloc] initWithTitle:@"Obelisk" action:nil keyEquivalent:@""];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"Obelisk"];
    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"Quit Obelisk"
                                                      action:@selector(onMenuQuit:)
                                               keyEquivalent:@"q"];
    quitItem.target = self;
    [appMenu addItem:quitItem];
    appMenuItem.submenu = appMenu;
    [mainMenu addItem:appMenuItem];

    // Edit menu (standard responder-chain copy/paste/selectAll + Cmd+F find)
    NSMenuItem *editMenuItem = [[NSMenuItem alloc] initWithTitle:@"Edit" action:nil keyEquivalent:@""];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [editMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *findItem = [[NSMenuItem alloc] initWithTitle:@"Find…"
                                                      action:@selector(onMenuFocusSearch:)
                                               keyEquivalent:@"f"];
    findItem.target = self;
    [editMenu addItem:findItem];
    editMenuItem.submenu = editMenu;
    [mainMenu addItem:editMenuItem];

    // View menu (Cmd+1/2/3 modes + Cmd+R refresh)
    NSMenuItem *viewMenuItem = [[NSMenuItem alloc] initWithTitle:@"View" action:nil keyEquivalent:@""];
    NSMenu *viewMenu = [[NSMenu alloc] initWithTitle:@"View"];

    NSMenuItem *sessionsItem = [[NSMenuItem alloc] initWithTitle:@"Sessions"
                                                          action:@selector(onMenuSwitchMode:)
                                                   keyEquivalent:@"1"];
    sessionsItem.target = self;
    sessionsItem.tag = OB_MODE_SESSIONS;
    [viewMenu addItem:sessionsItem];

    NSMenuItem *memoriesItem = [[NSMenuItem alloc] initWithTitle:@"Memories"
                                                          action:@selector(onMenuSwitchMode:)
                                                   keyEquivalent:@"2"];
    memoriesItem.target = self;
    memoriesItem.tag = OB_MODE_MEMORIES;
    [viewMenu addItem:memoriesItem];

    NSMenuItem *settingsItem = [[NSMenuItem alloc] initWithTitle:@"Settings"
                                                          action:@selector(onMenuSwitchMode:)
                                                   keyEquivalent:@"3"];
    settingsItem.target = self;
    settingsItem.tag = OB_MODE_SETTINGS;
    [viewMenu addItem:settingsItem];

    [viewMenu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *refreshItem = [[NSMenuItem alloc] initWithTitle:@"Refresh"
                                                         action:@selector(onRefreshClicked:)
                                                  keyEquivalent:@"r"];
    refreshItem.target = self;
    [viewMenu addItem:refreshItem];

    viewMenuItem.submenu = viewMenu;
    [mainMenu addItem:viewMenuItem];

    [NSApp setMainMenu:mainMenu];
}

- (BOOL)setupWindowWithTitle:(NSString *)title width:(int32_t)width height:(int32_t)height {
    CGFloat w = (width >= 860) ? (CGFloat)width : 1240.0;
    CGFloat h = (height >= 540) ? (CGFloat)height : 820.0;

    NSWindowStyleMask style = NSWindowStyleMaskTitled |
                              NSWindowStyleMaskClosable |
                              NSWindowStyleMaskMiniaturizable |
                              NSWindowStyleMaskResizable;

    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0.0, 0.0, w, h)
                                                styleMask:style
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    if (win == nil) {
        return NO;
    }

    win.title = (title.length > 0) ? title : @"Obelisk";
    win.minSize = NSMakeSize(860.0, 540.0);
    win.releasedWhenClosed = NO;
    win.delegate = self;
    [win center];

    NSView *root = win.contentView;

    // Top control bar
    NSView *topBar = [[NSView alloc] initWithFrame:NSMakeRect(0.0, h - 46.0, w, 46.0)];
    topBar.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:topBar];

    NSSegmentedControl *seg = [NSSegmentedControl segmentedControlWithLabels:@[@"Sessions", @"Memories", @"Settings"]
                                                                trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                      target:self
                                                                      action:@selector(onModeSegmentChanged:)];
    seg.translatesAutoresizingMaskIntoConstraints = NO;
    seg.selectedSegment = OB_MODE_SESSIONS;
    [topBar addSubview:seg];

    NSSearchField *search = [[NSSearchField alloc] initWithFrame:NSMakeRect(0.0, 0.0, 240.0, 28.0)];
    search.translatesAutoresizingMaskIntoConstraints = NO;
    search.placeholderString = @"Search sessions, messages, projects…";
    search.sendsSearchStringImmediately = YES;
    search.delegate = self;
    search.target = self;
    search.action = @selector(onSearchFieldAction:);
    [topBar addSubview:search];

    NSPopUpButton *srcPop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, 140.0, 26.0) pullsDown:NO];
    srcPop.translatesAutoresizingMaskIntoConstraints = NO;
    srcPop.target = self;
    srcPop.action = @selector(onSourcePopupChanged:);
    [[srcPop menu] addItemWithTitle:@"All sources" action:nil keyEquivalent:@""];
    [topBar addSubview:srcPop];

    NSPopUpButton *projPop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, 160.0, 26.0) pullsDown:NO];
    projPop.translatesAutoresizingMaskIntoConstraints = NO;
    projPop.target = self;
    projPop.action = @selector(onProjectPopupChanged:);
    [[projPop menu] addItemWithTitle:@"All projects" action:nil keyEquivalent:@""];
    [topBar addSubview:projPop];

    NSButton *refreshBtn = [NSButton buttonWithTitle:@"Refresh" target:self action:@selector(onRefreshClicked:)];
    refreshBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [topBar addSubview:refreshBtn];

    NSButton *buildBtn = [NSButton buttonWithTitle:@"obelisk --build" target:self action:@selector(onBuildClicked:)];
    buildBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [topBar addSubview:buildBtn];

    NSBox *topDivider = [[NSBox alloc] initWithFrame:NSMakeRect(0.0, 0.0, w, 1.0)];
    topDivider.boxType = NSBoxSeparator;
    topDivider.translatesAutoresizingMaskIntoConstraints = NO;
    [topBar addSubview:topDivider];

    // Main vertical split view (left sidebar | right inspector)
    NSSplitView *mainSplit = [[NSSplitView alloc] initWithFrame:NSMakeRect(0.0, 0.0, w, h - 46.0)];
    mainSplit.translatesAutoresizingMaskIntoConstraints = NO;
    mainSplit.vertical = YES;
    mainSplit.dividerStyle = NSSplitViewDividerStyleThin;
    mainSplit.delegate = self;
    [root addSubview:mainSplit];

    [NSLayoutConstraint activateConstraints:@[
        [topBar.topAnchor constraintEqualToAnchor:root.topAnchor],
        [topBar.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [topBar.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [topBar.heightAnchor constraintEqualToConstant:46.0],

        [seg.leadingAnchor constraintEqualToAnchor:topBar.leadingAnchor constant:12.0],
        [seg.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],

        [search.leadingAnchor constraintEqualToAnchor:seg.trailingAnchor constant:12.0],
        [search.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],
        [search.widthAnchor constraintGreaterThanOrEqualToConstant:170.0],

        [srcPop.leadingAnchor constraintEqualToAnchor:search.trailingAnchor constant:8.0],
        [srcPop.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],
        [srcPop.widthAnchor constraintEqualToConstant:140.0],

        [projPop.leadingAnchor constraintEqualToAnchor:srcPop.trailingAnchor constant:8.0],
        [projPop.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],
        [projPop.widthAnchor constraintEqualToConstant:160.0],

        [refreshBtn.leadingAnchor constraintEqualToAnchor:projPop.trailingAnchor constant:8.0],
        [refreshBtn.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],

        [buildBtn.leadingAnchor constraintEqualToAnchor:refreshBtn.trailingAnchor constant:6.0],
        [buildBtn.trailingAnchor constraintEqualToAnchor:topBar.trailingAnchor constant:-12.0],
        [buildBtn.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],

        [topDivider.leadingAnchor constraintEqualToAnchor:topBar.leadingAnchor],
        [topDivider.trailingAnchor constraintEqualToAnchor:topBar.trailingAnchor],
        [topDivider.bottomAnchor constraintEqualToAnchor:topBar.bottomAnchor],

        [mainSplit.topAnchor constraintEqualToAnchor:topBar.bottomAnchor],
        [mainSplit.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [mainSplit.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [mainSplit.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
    ]];

    [search setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [seg setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    [refreshBtn setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    [buildBtn setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    // Left pane (~330pt): status label + virtualized sidebar NSTableView
    CGFloat splitH = h - 46.0;
    CGFloat leftW = 330.0;
    NSView *left = [[NSView alloc] initWithFrame:NSMakeRect(0.0, 0.0, leftW, splitH)];
    left.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    NSTextField *statusLbl = [NSTextField labelWithString:@"Ready"];
    statusLbl.translatesAutoresizingMaskIntoConstraints = NO;
    statusLbl.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    statusLbl.textColor = [NSColor secondaryLabelColor];
    statusLbl.lineBreakMode = NSLineBreakByTruncatingTail;
    [left addSubview:statusLbl];

    NSScrollView *sidebarScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0.0, 0.0, leftW, splitH - 28.0)];
    sidebarScroll.translatesAutoresizingMaskIntoConstraints = NO;
    sidebarScroll.hasVerticalScroller = YES;
    sidebarScroll.hasHorizontalScroller = NO;
    sidebarScroll.autohidesScrollers = YES;
    sidebarScroll.borderType = NSNoBorder;

    NSTableView *sideTbl = [[NSTableView alloc] initWithFrame:sidebarScroll.bounds];
    sideTbl.headerView = nil;
    sideTbl.rowHeight = 46.0;
    sideTbl.intercellSpacing = NSMakeSize(0.0, 2.0);
    sideTbl.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    sideTbl.style = NSTableViewStyleFullWidth;
    NSTableColumn *sideCol = [[NSTableColumn alloc] initWithIdentifier:@"ObSidebarCol"];
    sideCol.resizingMask = NSTableColumnAutoresizingMask;
    sideCol.width = leftW;
    [sideTbl addTableColumn:sideCol];
    sideTbl.delegate = self;
    sideTbl.dataSource = self;
    sidebarScroll.documentView = sideTbl;
    [left addSubview:sidebarScroll];

    [NSLayoutConstraint activateConstraints:@[
        [statusLbl.topAnchor constraintEqualToAnchor:left.topAnchor constant:7.0],
        [statusLbl.leadingAnchor constraintEqualToAnchor:left.leadingAnchor constant:10.0],
        [statusLbl.trailingAnchor constraintEqualToAnchor:left.trailingAnchor constant:-10.0],

        [sidebarScroll.topAnchor constraintEqualToAnchor:statusLbl.bottomAnchor constant:6.0],
        [sidebarScroll.leadingAnchor constraintEqualToAnchor:left.leadingAnchor],
        [sidebarScroll.trailingAnchor constraintEqualToAnchor:left.trailingAnchor],
        [sidebarScroll.bottomAnchor constraintEqualToAnchor:left.bottomAnchor],
    ]];

    // Right pane: header bar + nested horizontal split view (timeline table | detail text view)
    CGFloat rightW = w - leftW - 1.0;
    NSView *right = [[NSView alloc] initWithFrame:NSMakeRect(0.0, 0.0, rightW, splitH)];
    right.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    NSView *headerBar = [[NSView alloc] initWithFrame:NSMakeRect(0.0, splitH - 58.0, rightW, 58.0)];
    headerBar.translatesAutoresizingMaskIntoConstraints = NO;
    [right addSubview:headerBar];

    NSTextField *hdrTitle = [NSTextField labelWithString:@"Obelisk"];
    hdrTitle.translatesAutoresizingMaskIntoConstraints = NO;
    hdrTitle.font = [NSFont systemFontOfSize:14.0 weight:NSFontWeightBold];
    hdrTitle.textColor = [NSColor labelColor];
    hdrTitle.lineBreakMode = NSLineBreakByTruncatingTail;
    [headerBar addSubview:hdrTitle];

    NSTextField *hdrMeta = [NSTextField labelWithString:@""];
    hdrMeta.translatesAutoresizingMaskIntoConstraints = NO;
    hdrMeta.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular];
    hdrMeta.textColor = [NSColor secondaryLabelColor];
    hdrMeta.lineBreakMode = NSLineBreakByTruncatingTail;
    [headerBar addSubview:hdrMeta];

    NSPopUpButton *subPop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, 150.0, 26.0) pullsDown:NO];
    subPop.translatesAutoresizingMaskIntoConstraints = NO;
    subPop.controlSize = NSControlSizeSmall;
    subPop.font = [NSFont systemFontOfSize:11.5];
    subPop.target = self;
    subPop.action = @selector(onSubagentPopupChanged:);
    subPop.hidden = YES;
    [headerBar addSubview:subPop];

    NSButton *primaryBtn = [NSButton buttonWithTitle:@"Reveal" target:self action:@selector(onPrimaryActionClicked:)];
    primaryBtn.translatesAutoresizingMaskIntoConstraints = NO;
    primaryBtn.controlSize = NSControlSizeSmall;
    primaryBtn.font = [NSFont systemFontOfSize:11.5];
    primaryBtn.enabled = NO;
    [headerBar addSubview:primaryBtn];

    NSButton *secondaryBtn = [NSButton buttonWithTitle:@"Inspect" target:self action:@selector(onSecondaryActionClicked:)];
    secondaryBtn.translatesAutoresizingMaskIntoConstraints = NO;
    secondaryBtn.controlSize = NSControlSizeSmall;
    secondaryBtn.font = [NSFont systemFontOfSize:11.5];
    secondaryBtn.enabled = NO;
    secondaryBtn.hidden = YES;
    [headerBar addSubview:secondaryBtn];

    NSButton *jumpBtn = [NSButton buttonWithTitle:@"Jump to Session" target:self action:@selector(onJumpActionClicked:)];
    jumpBtn.translatesAutoresizingMaskIntoConstraints = NO;
    jumpBtn.controlSize = NSControlSizeSmall;
    jumpBtn.font = [NSFont systemFontOfSize:11.5];
    jumpBtn.enabled = NO;
    jumpBtn.hidden = YES;
    [headerBar addSubview:jumpBtn];

    NSBox *hdrDivider = [[NSBox alloc] initWithFrame:NSMakeRect(0.0, 0.0, rightW, 1.0)];
    hdrDivider.boxType = NSBoxSeparator;
    hdrDivider.translatesAutoresizingMaskIntoConstraints = NO;
    [headerBar addSubview:hdrDivider];

    NSSplitView *rightSplit = [[NSSplitView alloc] initWithFrame:NSMakeRect(0.0, 0.0, rightW, splitH - 58.0)];
    rightSplit.translatesAutoresizingMaskIntoConstraints = NO;
    rightSplit.vertical = NO;
    rightSplit.dividerStyle = NSSplitViewDividerStyleThin;
    rightSplit.delegate = self;
    [right addSubview:rightSplit];

    [NSLayoutConstraint activateConstraints:@[
        [headerBar.topAnchor constraintEqualToAnchor:right.topAnchor],
        [headerBar.leadingAnchor constraintEqualToAnchor:right.leadingAnchor],
        [headerBar.trailingAnchor constraintEqualToAnchor:right.trailingAnchor],
        [headerBar.heightAnchor constraintEqualToConstant:58.0],

        [jumpBtn.trailingAnchor constraintEqualToAnchor:headerBar.trailingAnchor constant:-12.0],
        [jumpBtn.centerYAnchor constraintEqualToAnchor:headerBar.centerYAnchor],

        [secondaryBtn.trailingAnchor constraintEqualToAnchor:jumpBtn.leadingAnchor constant:-6.0],
        [secondaryBtn.centerYAnchor constraintEqualToAnchor:headerBar.centerYAnchor],

        [primaryBtn.trailingAnchor constraintEqualToAnchor:secondaryBtn.leadingAnchor constant:-6.0],
        [primaryBtn.centerYAnchor constraintEqualToAnchor:headerBar.centerYAnchor],

        [subPop.trailingAnchor constraintEqualToAnchor:primaryBtn.leadingAnchor constant:-8.0],
        [subPop.centerYAnchor constraintEqualToAnchor:headerBar.centerYAnchor],
        [subPop.widthAnchor constraintLessThanOrEqualToConstant:190.0],

        [hdrTitle.topAnchor constraintEqualToAnchor:headerBar.topAnchor constant:9.0],
        [hdrTitle.leadingAnchor constraintEqualToAnchor:headerBar.leadingAnchor constant:14.0],
        [hdrTitle.trailingAnchor constraintLessThanOrEqualToAnchor:subPop.leadingAnchor constant:-10.0],

        [hdrMeta.topAnchor constraintEqualToAnchor:hdrTitle.bottomAnchor constant:3.0],
        [hdrMeta.leadingAnchor constraintEqualToAnchor:headerBar.leadingAnchor constant:14.0],
        [hdrMeta.trailingAnchor constraintLessThanOrEqualToAnchor:subPop.leadingAnchor constant:-10.0],

        [hdrDivider.leadingAnchor constraintEqualToAnchor:headerBar.leadingAnchor],
        [hdrDivider.trailingAnchor constraintEqualToAnchor:headerBar.trailingAnchor],
        [hdrDivider.bottomAnchor constraintEqualToAnchor:headerBar.bottomAnchor],

        [rightSplit.topAnchor constraintEqualToAnchor:headerBar.bottomAnchor],
        [rightSplit.leadingAnchor constraintEqualToAnchor:right.leadingAnchor],
        [rightSplit.trailingAnchor constraintEqualToAnchor:right.trailingAnchor],
        [rightSplit.bottomAnchor constraintEqualToAnchor:right.bottomAnchor],
    ]];

    [hdrTitle setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                       forOrientation:NSLayoutConstraintOrientationHorizontal];
    [hdrMeta setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                      forOrientation:NSLayoutConstraintOrientationHorizontal];

    // Top of rightSplit: virtualized timeline table
    CGFloat rightSplitH = splitH - 58.0;
    CGFloat timelineH = 230.0;
    NSView *tPane = [[NSView alloc] initWithFrame:NSMakeRect(0.0, 0.0, rightW, timelineH)];
    tPane.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    NSScrollView *timelineScroll = [[NSScrollView alloc] initWithFrame:tPane.bounds];
    timelineScroll.translatesAutoresizingMaskIntoConstraints = NO;
    timelineScroll.hasVerticalScroller = YES;
    timelineScroll.hasHorizontalScroller = NO;
    timelineScroll.autohidesScrollers = YES;
    timelineScroll.borderType = NSNoBorder;

    NSTableView *timeTbl = [[NSTableView alloc] initWithFrame:timelineScroll.bounds];
    timeTbl.headerView = nil;
    timeTbl.rowHeight = 54.0;
    timeTbl.intercellSpacing = NSMakeSize(0.0, 2.0);
    timeTbl.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    timeTbl.style = NSTableViewStyleFullWidth;
    NSTableColumn *timeCol = [[NSTableColumn alloc] initWithIdentifier:@"ObTimelineCol"];
    timeCol.resizingMask = NSTableColumnAutoresizingMask;
    timeCol.width = rightW;
    [timeTbl addTableColumn:timeCol];
    timeTbl.delegate = self;
    timeTbl.dataSource = self;
    timelineScroll.documentView = timeTbl;
    [tPane addSubview:timelineScroll];

    [NSLayoutConstraint activateConstraints:@[
        [timelineScroll.topAnchor constraintEqualToAnchor:tPane.topAnchor],
        [timelineScroll.leadingAnchor constraintEqualToAnchor:tPane.leadingAnchor],
        [timelineScroll.trailingAnchor constraintEqualToAnchor:tPane.trailingAnchor],
        [timelineScroll.bottomAnchor constraintEqualToAnchor:tPane.bottomAnchor],
    ]];

    // Bottom of rightSplit: selectable read-only NSTextView
    NSView *dPane = [[NSView alloc] initWithFrame:NSMakeRect(0.0, 0.0, rightW, rightSplitH - timelineH - 1.0)];
    dPane.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    NSScrollView *detailScroll = [NSTextView scrollableTextView];
    detailScroll.translatesAutoresizingMaskIntoConstraints = NO;
    detailScroll.borderType = NSNoBorder;
    detailScroll.hasVerticalScroller = YES;
    detailScroll.hasHorizontalScroller = NO;

    NSTextView *detailTV = (NSTextView *)detailScroll.documentView;
    detailTV.editable = NO;
    detailTV.selectable = YES;
    detailTV.richText = YES;
    detailTV.importsGraphics = NO;
    detailTV.automaticQuoteSubstitutionEnabled = NO;
    detailTV.automaticDashSubstitutionEnabled = NO;
    detailTV.automaticTextReplacementEnabled = NO;
    detailTV.drawsBackground = YES;
    detailTV.backgroundColor = [NSColor textBackgroundColor];
    detailTV.textContainerInset = NSMakeSize(14.0, 12.0);

    [dPane addSubview:detailScroll];
    [NSLayoutConstraint activateConstraints:@[
        [detailScroll.topAnchor constraintEqualToAnchor:dPane.topAnchor],
        [detailScroll.leadingAnchor constraintEqualToAnchor:dPane.leadingAnchor],
        [detailScroll.trailingAnchor constraintEqualToAnchor:dPane.trailingAnchor],
        [detailScroll.bottomAnchor constraintEqualToAnchor:dPane.bottomAnchor],
    ]];

    [rightSplit addSubview:tPane];
    [rightSplit addSubview:dPane];
    [rightSplit adjustSubviews];
    [rightSplit setPosition:timelineH ofDividerAtIndex:0];

    [mainSplit addSubview:left];
    [mainSplit addSubview:right];
    [mainSplit adjustSubviews];
    [mainSplit setPosition:leftW ofDividerAtIndex:0];

    self.window = win;
    self.modeControl = seg;
    self.searchField = search;
    self.sourcePopup = srcPop;
    self.projectPopup = projPop;
    self.refreshButton = refreshBtn;
    self.buildButton = buildBtn;
    self.mainSplitView = mainSplit;
    self.leftPane = left;
    self.rightPane = right;
    self.statusLabel = statusLbl;
    self.sidebarTable = sideTbl;
    self.headerTitleLabel = hdrTitle;
    self.headerMetaLabel = hdrMeta;
    self.subagentPopup = subPop;
    self.primaryActionButton = primaryBtn;
    self.secondaryActionButton = secondaryBtn;
    self.jumpActionButton = jumpBtn;
    self.rightSplitView = rightSplit;
    self.timelinePane = tPane;
    self.timelineTable = timeTbl;
    self.detailPane = dPane;
    self.detailScrollView = detailScroll;
    self.detailTextView = detailTV;

    return YES;
}

#pragma mark - Actions & Delegates

- (BOOL)windowShouldClose:(NSWindow *)sender {
    (void)sender;
    ob_push_event(OB_EVT_QUIT, 0, @"");
    return NO;
}

- (void)onMenuQuit:(id)sender {
    (void)sender;
    ob_push_event(OB_EVT_QUIT, 0, @"");
}

- (void)onMenuFocusSearch:(id)sender {
    (void)sender;
    if (self.window != nil && self.searchField != nil) {
        [self.window makeFirstResponder:self.searchField];
    }
}

- (void)onMenuSwitchMode:(NSMenuItem *)sender {
    int32_t mode = (int32_t)sender.tag;
    if (mode < OB_MODE_SESSIONS || mode > OB_MODE_SETTINGS) {
        return;
    }
    self.isUpdatingUI = YES;
    self.modeControl.selectedSegment = mode;
    self.isUpdatingUI = NO;
    ob_push_event(OB_EVT_MODE_CHANGED, mode, @"");
}

- (void)onModeSegmentChanged:(NSSegmentedControl *)sender {
    if (self.isUpdatingUI) {
        return;
    }
    int32_t mode = (int32_t)sender.selectedSegment;
    ob_push_event(OB_EVT_MODE_CHANGED, mode, @"");
}

- (void)onSearchFieldAction:(NSSearchField *)sender {
    if (self.isUpdatingUI) {
        return;
    }
    ob_push_event(OB_EVT_SEARCH_CHANGED, 0, sender.stringValue ?: @"");
}

- (void)controlTextDidChange:(NSNotification *)obj {
    if (self.isUpdatingUI) {
        return;
    }
    if (obj.object == self.searchField) {
        ob_push_event(OB_EVT_SEARCH_CHANGED, 0, self.searchField.stringValue ?: @"");
    }
}

- (void)onSourcePopupChanged:(NSPopUpButton *)sender {
    if (self.isUpdatingUI) {
        return;
    }
    int32_t idx = (int32_t)sender.indexOfSelectedItem;
    if (idx >= 0) {
        ob_push_event(OB_EVT_SOURCE_CHANGED, idx, @"");
    }
}

- (void)onProjectPopupChanged:(NSPopUpButton *)sender {
    if (self.isUpdatingUI) {
        return;
    }
    int32_t idx = (int32_t)sender.indexOfSelectedItem;
    if (idx >= 0) {
        ob_push_event(OB_EVT_PROJECT_CHANGED, idx, @"");
    }
}

- (void)onSubagentPopupChanged:(NSPopUpButton *)sender {
    if (self.isUpdatingUI) {
        return;
    }
    int32_t idx = (int32_t)sender.indexOfSelectedItem;
    if (idx >= 0) {
        ob_push_event(OB_EVT_SUBAGENT_SELECTED, idx, @"");
    }
}

- (void)onPrimaryActionClicked:(id)sender {
    (void)sender;
    ob_push_event(OB_EVT_ACTION_PRIMARY, 0, @"");
}

- (void)onSecondaryActionClicked:(id)sender {
    (void)sender;
    ob_push_event(OB_EVT_ACTION_SECONDARY, 0, @"");
}

- (void)onJumpActionClicked:(id)sender {
    (void)sender;
    ob_push_event(OB_EVT_ACTION_JUMP, 0, @"");
}

- (void)onRefreshClicked:(id)sender {
    (void)sender;
    ob_push_event(OB_EVT_REFRESH, 0, @"");
}

- (void)onBuildClicked:(id)sender {
    (void)sender;
    ob_push_event(OB_EVT_TRIGGER_BUILD, 0, @"");
}

#pragma mark - NSSplitViewDelegate

- (CGFloat)splitView:(NSSplitView *)splitView
    constrainMinCoordinate:(CGFloat)proposedMinimumPosition
               ofSubviewAt:(NSInteger)dividerIndex {
    (void)dividerIndex;
    if (splitView == self.mainSplitView) {
        return 240.0;
    }
    if (splitView == self.rightSplitView) {
        return 120.0;
    }
    return proposedMinimumPosition;
}

- (CGFloat)splitView:(NSSplitView *)splitView
    constrainMaxCoordinate:(CGFloat)proposedMaximumPosition
               ofSubviewAt:(NSInteger)dividerIndex {
    (void)dividerIndex;
    if (splitView == self.mainSplitView) {
        CGFloat maxPos = splitView.bounds.size.width - 460.0;
        return (maxPos > 260.0) ? maxPos : proposedMaximumPosition;
    }
    if (splitView == self.rightSplitView) {
        CGFloat maxPos = splitView.bounds.size.height - 160.0;
        return (maxPos > 140.0) ? maxPos : proposedMaximumPosition;
    }
    return proposedMaximumPosition;
}

- (BOOL)splitView:(NSSplitView *)splitView canCollapseSubview:(NSView *)subview {
    if (splitView == self.rightSplitView && subview == self.timelinePane) {
        return YES;
    }
    return NO;
}

- (BOOL)splitView:(NSSplitView *)splitView shouldHideDividerAtIndex:(NSInteger)dividerIndex {
    (void)dividerIndex;
    if (splitView == self.rightSplitView && self.timelinePane.isHidden) {
        return YES;
    }
    return NO;
}

#pragma mark - NSTableViewDataSource & NSTableViewDelegate

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    if (tableView == self.sidebarTable) {
        return (NSInteger)self.sidebarPrimaries.count;
    }
    if (tableView == self.timelineTable) {
        return (NSInteger)self.timelineRows.count;
    }
    return 0;
}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    (void)tableColumn;
    if (tableView == self.sidebarTable) {
        if (row < 0 || (NSUInteger)row >= self.sidebarPrimaries.count) {
            return nil;
        }
        ObSidebarCellView *cell = [tableView makeViewWithIdentifier:@"ObSidebarCell" owner:self];
        if (cell == nil) {
            cell = [[ObSidebarCellView alloc] initWithFrame:NSMakeRect(0.0, 0.0, tableView.bounds.size.width, 46.0)];
            cell.identifier = @"ObSidebarCell";
        }
        cell.primaryLabel.stringValue = self.sidebarPrimaries[(NSUInteger)row] ?: @"";
        cell.secondaryLabel.stringValue = ((NSUInteger)row < self.sidebarSecondaries.count)
            ? (self.sidebarSecondaries[(NSUInteger)row] ?: @"")
            : @"";
        return cell;
    }

    if (tableView == self.timelineTable) {
        if (row < 0 || (NSUInteger)row >= self.timelineRows.count) {
            return nil;
        }
        ObTimelineCellView *cell = [tableView makeViewWithIdentifier:@"ObTimelineCell" owner:self];
        if (cell == nil) {
            cell = [[ObTimelineCellView alloc] initWithFrame:NSMakeRect(0.0, 0.0, tableView.bounds.size.width, 54.0)];
            cell.identifier = @"ObTimelineCell";
        }
        ObTimelineRowData *item = self.timelineRows[(NSUInteger)row];
        NSString *badge = item.badge ?: @"";
        NSString *meta = item.meta ?: @"";
        if (meta.length > 0) {
            cell.headerLabel.stringValue = [NSString stringWithFormat:@"[%@]  %@", badge, meta];
        } else {
            cell.headerLabel.stringValue = [NSString stringWithFormat:@"[%@]", badge];
        }
        cell.previewLabel.stringValue = item.preview ?: @"";
        if (item.isError) {
            cell.headerLabel.textColor = [NSColor systemRedColor];
            cell.layer.backgroundColor = [[NSColor systemRedColor] colorWithAlphaComponent:0.08].CGColor;
        } else {
            cell.headerLabel.textColor = [NSColor labelColor];
            cell.layer.backgroundColor = nil;
        }
        return cell;
    }

    return nil;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    if (self.isUpdatingUI) {
        return;
    }
    NSTableView *tbl = (NSTableView *)notification.object;
    if (tbl == self.sidebarTable) {
        NSInteger row = self.sidebarTable.selectedRow;
        if (row >= 0) {
            ob_push_event(OB_EVT_SIDEBAR_SELECTED, (int32_t)row, @"");
        }
    } else if (tbl == self.timelineTable) {
        NSInteger row = self.timelineTable.selectedRow;
        if (row >= 0) {
            ob_push_event(OB_EVT_TIMELINE_SELECTED, (int32_t)row, @"");
        }
    }
}

@end

static ObUiBridge *g_ui = nil;
static BOOL g_app_launched = NO;

static void ob_fsevents_callback(
    ConstFSEventStreamRef streamRef,
    void *clientCallBackInfo,
    size_t numEvents,
    void *eventPaths,
    const FSEventStreamEventFlags eventFlags[],
    const FSEventStreamEventId eventIds[]
) {
    (void)streamRef;
    (void)clientCallBackInfo;
    (void)eventPaths;
    (void)eventFlags;
    (void)eventIds;
    @autoreleasepool {
        @try {
            if (numEvents > 0) {
                g_fs_dirty = 1;
                ob_push_event(OB_EVT_FS_CHANGED, 0, @"");
            }
        } @catch (NSException *ex) {
            (void)ex;
        }
    }
}

static NSAttributedString *ob_build_styled_detail(NSString *rawText) {
    static NSFont *monoRegular = nil;
    static NSFont *monoMedium = nil;
    static NSFont *proseFont = nil;
    static NSFont *h1Font = nil;
    static NSFont *h2Font = nil;
    static NSFont *h3Font = nil;
    static dispatch_once_t fontOnce;
    dispatch_once(&fontOnce, ^{
        monoRegular = [NSFont monospacedSystemFontOfSize:12.0 weight:NSFontWeightRegular];
        monoMedium = [NSFont monospacedSystemFontOfSize:12.0 weight:NSFontWeightMedium];
        proseFont = [NSFont systemFontOfSize:13.0 weight:NSFontWeightRegular];
        h1Font = [NSFont boldSystemFontOfSize:15.0];
        h2Font = [NSFont boldSystemFontOfSize:14.0];
        h3Font = [NSFont boldSystemFontOfSize:13.0];
    });

    NSColor *labelColor = [NSColor labelColor];
    NSColor *secondaryColor = [NSColor secondaryLabelColor];
    NSColor *greenFg = [NSColor systemGreenColor];
    NSColor *greenBg = [greenFg colorWithAlphaComponent:0.10];
    NSColor *redFg = [NSColor systemRedColor];
    NSColor *redBg = [redFg colorWithAlphaComponent:0.10];
    NSColor *tealFg = [NSColor systemTealColor];
    NSColor *blueFg = [NSColor systemBlueColor];

    NSDictionary *proseAttrs = @{
        NSFontAttributeName: proseFont,
        NSForegroundColorAttributeName: labelColor,
    };
    NSDictionary *codeAttrs = @{
        NSFontAttributeName: monoRegular,
        NSForegroundColorAttributeName: labelColor,
    };
    NSDictionary *fenceAttrs = @{
        NSFontAttributeName: monoRegular,
        NSForegroundColorAttributeName: secondaryColor,
    };
    NSDictionary *diffAddAttrs = @{
        NSFontAttributeName: monoRegular,
        NSForegroundColorAttributeName: greenFg,
        NSBackgroundColorAttributeName: greenBg,
    };
    NSDictionary *diffDelAttrs = @{
        NSFontAttributeName: monoRegular,
        NSForegroundColorAttributeName: redFg,
        NSBackgroundColorAttributeName: redBg,
    };
    NSDictionary *diffHunkAttrs = @{
        NSFontAttributeName: monoMedium,
        NSForegroundColorAttributeName: tealFg,
    };
    NSDictionary *diffFileAttrs = @{
        NSFontAttributeName: monoMedium,
        NSForegroundColorAttributeName: blueFg,
    };
    NSDictionary *h1Attrs = @{
        NSFontAttributeName: h1Font,
        NSForegroundColorAttributeName: labelColor,
    };
    NSDictionary *h2Attrs = @{
        NSFontAttributeName: h2Font,
        NSForegroundColorAttributeName: labelColor,
    };
    NSDictionary *h3Attrs = @{
        NSFontAttributeName: h3Font,
        NSForegroundColorAttributeName: labelColor,
    };

    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    if (rawText.length == 0) {
        return out;
    }

    NSArray<NSString *> *lines = [rawText componentsSeparatedByString:@"\n"];
    NSUInteger count = lines.count;
    BOOL inCodeFence = NO;
    BOOL fenceIsDiff = NO;

    for (NSUInteger i = 0; i < count; i++) {
        NSString *line = lines[i];
        NSDictionary *attrs = proseAttrs;

        if ([line hasPrefix:@"```"]) {
            attrs = fenceAttrs;
            if (!inCodeFence) {
                inCodeFence = YES;
                NSString *tag = [[line substringFromIndex:3] lowercaseString];
                fenceIsDiff = ([tag hasPrefix:@"diff"] || [tag hasPrefix:@"patch"]);
            } else {
                inCodeFence = NO;
                fenceIsDiff = NO;
            }
        } else if (inCodeFence && !fenceIsDiff) {
            attrs = codeAttrs;
        } else if ([line hasPrefix:@"@@"] || [line hasPrefix:@"*** "]) {
            attrs = diffHunkAttrs;
        } else if ([line hasPrefix:@"+++ "] || [line hasPrefix:@"--- "]) {
            attrs = diffFileAttrs;
        } else if ([line isEqualToString:@"---"]) {
            attrs = fenceAttrs;
        } else if ([line hasPrefix:@"+"] && ![line hasPrefix:@"+++"]) {
            attrs = diffAddAttrs;
        } else if ([line hasPrefix:@"-"] && ![line hasPrefix:@"---"]) {
            attrs = diffDelAttrs;
        } else if (inCodeFence || [line hasPrefix:@"  "] || [line hasPrefix:@"$ "]) {
            attrs = codeAttrs;
        } else if ([line hasPrefix:@"# "]) {
            attrs = h1Attrs;
        } else if ([line hasPrefix:@"## "] || [line hasPrefix:@"=== "]) {
            attrs = h2Attrs;
        } else if ([line hasPrefix:@"### "]) {
            attrs = h3Attrs;
        }

        NSString *piece = (i + 1 < count) ? [line stringByAppendingString:@"\n"] : line;
        NSAttributedString *attrLine = [[NSAttributedString alloc] initWithString:piece attributes:attrs];
        [out appendAttributedString:attrLine];
    }

    return out;
}

#pragma mark - Exported C FFI Functions

uint8_t ob_platform_is_macos(void) {
    @autoreleasepool {
        @try {
            return 1;
        } @catch (NSException *ex) {
            (void)ex;
            return 1;
        }
    }
}

uint8_t ob_reveal_file(const uint8_t *path_ptr, size_t path_len) {
    @autoreleasepool {
        @try {
            if (path_ptr == NULL || path_len == 0 || path_len >= OB_MACOS_MAX_PATH) {
                return 0;
            }
            if (memchr(path_ptr, '\0', path_len) != NULL) {
                return 0;
            }

            NSString *nsPath = [[NSString alloc] initWithBytes:path_ptr
                                                        length:path_len
                                                      encoding:NSUTF8StringEncoding];
            if (nsPath == nil || nsPath.length == 0) {
                return 0;
            }

            struct stat st;
            const char *fsRep = nsPath.fileSystemRepresentation;
            if (fsRep == NULL) {
                return 0;
            }
            if (lstat(fsRep, &st) != 0 && ![[NSFileManager defaultManager] fileExistsAtPath:nsPath]) {
                return 0;
            }

            const char *revealLog = getenv("OBELISK_TEST_REVEAL_LOG");
            if (revealLog != NULL && revealLog[0] != '\0') {
                int fd = open(revealLog, O_WRONLY | O_CREAT | O_APPEND, 0644);
                if (fd < 0) {
                    return 0;
                }
                NSData *utf8 = [nsPath dataUsingEncoding:NSUTF8StringEncoding];
                int ok = 0;
                if (utf8 != nil) {
                    ok = (ob_write_all_fd(fd, (const char *)utf8.bytes, utf8.length) == 0 &&
                          ob_write_all_fd(fd, "\n", 1) == 0);
                }
                close(fd);
                return ok ? 1 : 0;
            }

            NSURL *fileURL = [NSURL fileURLWithPath:nsPath];
            if (fileURL == nil) {
                return 0;
            }
            [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[fileURL]];
            return 1;
        } @catch (NSException *ex) {
            (void)ex;
            return 0;
        }
    }
}

uint8_t ob_fsevents_start(const uint8_t *dirs_newline_ptr, size_t dirs_newline_len) {
    @autoreleasepool {
        @try {
            ob_ensure_globals();
            if (g_fs_stream != NULL) {
                FSEventStreamStop(g_fs_stream);
                FSEventStreamInvalidate(g_fs_stream);
                FSEventStreamRelease(g_fs_stream);
                g_fs_stream = NULL;
            }

            NSArray<NSString *> *dirs = ob_split_newline_items(dirs_newline_ptr, dirs_newline_len, YES);
            if (dirs.count == 0) {
                return 0;
            }

            FSEventStreamCreateFlags flags = kFSEventStreamCreateFlagFileEvents |
                                             kFSEventStreamCreateFlagNoDefer;
            g_fs_stream = FSEventStreamCreate(
                kCFAllocatorDefault,
                &ob_fsevents_callback,
                NULL,
                (__bridge CFArrayRef)dirs,
                kFSEventStreamEventIdSinceNow,
                0.20,
                flags
            );
            if (g_fs_stream == NULL) {
                return 0;
            }

            FSEventStreamSetDispatchQueue(g_fs_stream, dispatch_get_main_queue());
            if (!FSEventStreamStart(g_fs_stream)) {
                FSEventStreamInvalidate(g_fs_stream);
                FSEventStreamRelease(g_fs_stream);
                g_fs_stream = NULL;
                return 0;
            }

            return 1;
        } @catch (NSException *ex) {
            (void)ex;
            return 0;
        }
    }
}

void ob_fsevents_stop(void) {
    @autoreleasepool {
        @try {
            if (g_fs_stream != NULL) {
                FSEventStreamStop(g_fs_stream);
                FSEventStreamInvalidate(g_fs_stream);
                FSEventStreamRelease(g_fs_stream);
                g_fs_stream = NULL;
            }
        } @catch (NSException *ex) {
            (void)ex;
        }
    }
}

uint8_t ob_fsevents_consume_dirty(void) {
    @autoreleasepool {
        @try {
            uint8_t was = g_fs_dirty;
            g_fs_dirty = 0;
            return was;
        } @catch (NSException *ex) {
            (void)ex;
            return 0;
        }
    }
}

uint8_t ob_build_trigger(const uint8_t *obelisk_home_ptr, size_t obelisk_home_len) {
    @autoreleasepool {
        @try {
            ob_ensure_globals();

            NSString *customHome = nil;
            if (obelisk_home_len > 0) {
                if (obelisk_home_ptr == NULL || obelisk_home_len >= OB_MACOS_MAX_PATH) {
                    return 0;
                }
                if (memchr(obelisk_home_ptr, '\0', obelisk_home_len) != NULL) {
                    return 0;
                }
                customHome = [[NSString alloc] initWithBytes:obelisk_home_ptr
                                                      length:obelisk_home_len
                                                    encoding:NSUTF8StringEncoding];
                if (customHome == nil) {
                    return 0;
                }
            }

            [g_build_lock lock];
            if (g_build_state == OB_BUILD_RUNNING && g_build_task != nil && g_build_task.isRunning) {
                [g_build_lock unlock];
                return 0;
            }
            [g_build_output setLength:0];
            g_build_exit_code = 0;
            [g_build_lock unlock];

            NSDictionary<NSString *, NSString *> *procEnv = [[NSProcessInfo processInfo] environment];
            NSMutableDictionary<NSString *, NSString *> *childEnv = [procEnv mutableCopy];
            if (childEnv == nil) {
                childEnv = [NSMutableDictionary dictionary];
            }

            NSString *homeDir = procEnv[@"HOME"] ?: NSHomeDirectory();
            NSString *basePath = procEnv[@"PATH"] ?: @"/usr/bin:/bin";
            NSString *augmentedPath = [NSString stringWithFormat:@"%@:/opt/homebrew/bin:/usr/local/bin:%@/.local/bin:/usr/bin:/bin",
                                       basePath,
                                       homeDir];
            childEnv[@"PATH"] = augmentedPath;
            if (customHome != nil && customHome.length > 0) {
                childEnv[@"OBELISK_HOME"] = customHome;
            }

            NSString *requestedCli = procEnv[@"OBELISK_CLI_BIN"];
            if (requestedCli == nil || requestedCli.length == 0) {
                requestedCli = @"obelisk";
            }

            NSString *resolvedBin = ob_resolve_executable_in_path(requestedCli, augmentedPath);
            NSArray<NSString *> *taskArgs = @[@"--build"];

            if (resolvedBin != nil &&
                ![[NSFileManager defaultManager] isExecutableFileAtPath:resolvedBin] &&
                ([resolvedBin hasSuffix:@".js"] || [resolvedBin hasSuffix:@".mjs"])) {
                NSString *nodeBin = ob_resolve_executable_in_path(@"node", augmentedPath);
                if (nodeBin != nil) {
                    taskArgs = @[resolvedBin, @"--build"];
                    resolvedBin = nodeBin;
                }
            }

            if (resolvedBin == nil) {
                NSString *errMsg = [NSString stringWithFormat:@"Failed to locate %@ in PATH\n", requestedCli];
                [g_build_lock lock];
                ob_append_build_data_locked([errMsg dataUsingEncoding:NSUTF8StringEncoding]);
                g_build_exit_code = 127;
                g_build_state = OB_BUILD_FAILED;
                g_build_task = nil;
                [g_build_lock unlock];
                return 0;
            }

            NSTask *task = [[NSTask alloc] init];
            task.executableURL = [NSURL fileURLWithPath:resolvedBin];
            task.arguments = taskArgs;
            task.environment = childEnv;

            NSPipe *outPipe = [NSPipe pipe];
            task.standardInput = [NSFileHandle fileHandleWithNullDevice];
            task.standardOutput = outPipe;
            task.standardError = outPipe;

            NSFileHandle *readHandle = outPipe.fileHandleForReading;
            readHandle.readabilityHandler = ^(NSFileHandle *fh) {
                @autoreleasepool {
                    @try {
                        NSData *chunk = [fh availableData];
                        if (chunk.length == 0) {
                            fh.readabilityHandler = nil;
                            return;
                        }
                        [g_build_lock lock];
                        ob_append_build_data_locked(chunk);
                        [g_build_lock unlock];
                    } @catch (NSException *ex) {
                        (void)ex;
                        fh.readabilityHandler = nil;
                    }
                }
            };

            task.terminationHandler = ^(NSTask *finishedTask) {
                @autoreleasepool {
                    @try {
                        readHandle.readabilityHandler = nil;
                        NSData *rem = nil;
                        @try {
                            rem = [readHandle readDataToEndOfFile];
                        } @catch (NSException *readEx) {
                            (void)readEx;
                        }
                        int32_t code = (int32_t)finishedTask.terminationStatus;
                        [g_build_lock lock];
                        if (rem != nil && rem.length > 0) {
                            ob_append_build_data_locked(rem);
                        }
                        g_build_exit_code = code;
                        g_build_state = (code == 0) ? OB_BUILD_SUCCEEDED : OB_BUILD_FAILED;
                        if (g_build_task == finishedTask) {
                            g_build_task = nil;
                        }
                        [g_build_lock unlock];

                        dispatch_async(dispatch_get_main_queue(), ^{
                            @autoreleasepool {
                                @try {
                                    ob_push_event(OB_EVT_BUILD_FINISHED, code, @"");
                                } @catch (NSException *uiEx) {
                                    (void)uiEx;
                                }
                            }
                        });
                    } @catch (NSException *ex) {
                        (void)ex;
                    }
                }
            };

            [g_build_lock lock];
            g_build_state = OB_BUILD_RUNNING;
            g_build_task = task;
            [g_build_lock unlock];

            NSError *launchErr = nil;
            if (![task launchAndReturnError:&launchErr]) {
                readHandle.readabilityHandler = nil;
                NSString *msg = [NSString stringWithFormat:@"Failed to launch %@: %@\n",
                                 resolvedBin,
                                 launchErr.localizedDescription ?: @"unknown error"];
                [g_build_lock lock];
                ob_append_build_data_locked([msg dataUsingEncoding:NSUTF8StringEncoding]);
                g_build_exit_code = 127;
                g_build_state = OB_BUILD_FAILED;
                g_build_task = nil;
                [g_build_lock unlock];
                return 0;
            }

            return 1;
        } @catch (NSException *ex) {
            (void)ex;
            return 0;
        }
    }
}

int32_t ob_build_status(ob_status_cb cb, void *ctx) {
    @autoreleasepool {
        @try {
            ob_ensure_globals();
            [g_build_lock lock];
            int32_t state = g_build_state;
            int32_t code = g_build_exit_code;
            NSData *snapshot = [g_build_output copy];
            [g_build_lock unlock];

            if (cb != NULL) {
                const uint8_t *bytes = (snapshot != nil && snapshot.bytes != NULL)
                    ? (const uint8_t *)snapshot.bytes
                    : (const uint8_t *)"";
                size_t len = (snapshot != nil) ? (size_t)snapshot.length : 0;
                cb(state, code, bytes, len, ctx);
            }
            return state;
        } @catch (NSException *ex) {
            (void)ex;
            return OB_BUILD_FAILED;
        }
    }
}

uint8_t ob_ui_init(const uint8_t *title_ptr, size_t title_len, int32_t width, int32_t height) {
    @autoreleasepool {
        @try {
            ob_ensure_globals();
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];

            if (g_ui == nil) {
                ObUiBridge *bridge = [[ObUiBridge alloc] init];
                [bridge setupMenus];
                NSString *title = ob_nsstring_from_utf8(title_ptr, title_len);
                if (![bridge setupWindowWithTitle:title width:width height:height]) {
                    return 0;
                }
                g_ui = bridge;
            }

            if (!g_app_launched) {
                [NSApp finishLaunching];
                g_app_launched = YES;
            }

            [g_ui.window makeKeyAndOrderFront:nil];
            [NSApp activate];
            [NSApp updateWindows];
            return 1;
        } @catch (NSException *ex) {
            (void)ex;
            return 0;
        }
    }
}

void ob_ui_set_mode(int32_t mode) {
    @autoreleasepool {
        @try {
            if (g_ui == nil) {
                return;
            }
            int32_t clamped = mode;
            if (clamped < OB_MODE_SESSIONS || clamped > OB_MODE_SETTINGS) {
                clamped = OB_MODE_SESSIONS;
            }
            g_ui.isUpdatingUI = YES;
            g_ui.currentMode = clamped;
            g_ui.modeControl.selectedSegment = clamped;

            BOOL inSessions = (clamped == OB_MODE_SESSIONS);
            g_ui.sourcePopup.enabled = inSessions;
            g_ui.projectPopup.enabled = inSessions;
            g_ui.subagentPopup.hidden = (!inSessions || g_ui.subagentPopup.numberOfItems == 0);

            if (g_ui.timelinePane.isHidden == inSessions) {
                g_ui.timelinePane.hidden = !inSessions;
                [g_ui.rightSplitView adjustSubviews];
                if (inSessions) {
                    [g_ui.rightSplitView setPosition:230.0 ofDividerAtIndex:0];
                }
            }
            g_ui.isUpdatingUI = NO;
        } @catch (NSException *ex) {
            (void)ex;
            if (g_ui != nil) {
                g_ui.isUpdatingUI = NO;
            }
        }
    }
}

void ob_ui_set_search_text(const uint8_t *text_ptr, size_t text_len) {
    @autoreleasepool {
        @try {
            if (g_ui == nil) {
                return;
            }
            NSString *txt = ob_nsstring_from_utf8(text_ptr, text_len);
            g_ui.isUpdatingUI = YES;
            if (![g_ui.searchField.stringValue isEqualToString:txt]) {
                g_ui.searchField.stringValue = txt;
            }
            g_ui.isUpdatingUI = NO;
        } @catch (NSException *ex) {
            (void)ex;
            if (g_ui != nil) {
                g_ui.isUpdatingUI = NO;
            }
        }
    }
}

void ob_ui_set_status(
    const uint8_t *status_ptr,
    size_t status_len,
    const uint8_t *header_title_ptr,
    size_t header_title_len,
    const uint8_t *header_meta_ptr,
    size_t header_meta_len
) {
    @autoreleasepool {
        @try {
            if (g_ui == nil) {
                return;
            }
            g_ui.statusLabel.stringValue = ob_nsstring_from_utf8(status_ptr, status_len);
            g_ui.headerTitleLabel.stringValue = ob_nsstring_from_utf8(header_title_ptr, header_title_len);
            g_ui.headerMetaLabel.stringValue = ob_nsstring_from_utf8(header_meta_ptr, header_meta_len);
        } @catch (NSException *ex) {
            (void)ex;
        }
    }
}

void ob_ui_set_filter_options(
    const uint8_t *sources_ptr,
    size_t sources_len,
    int32_t selected_source_idx,
    const uint8_t *projects_ptr,
    size_t projects_len,
    int32_t selected_project_idx
) {
    @autoreleasepool {
        @try {
            if (g_ui == nil) {
                return;
            }
            NSArray<NSString *> *sources = ob_split_newline_items(sources_ptr, sources_len, NO);
            NSArray<NSString *> *projects = ob_split_newline_items(projects_ptr, projects_len, NO);

            g_ui.isUpdatingUI = YES;

            [g_ui.sourcePopup removeAllItems];
            for (NSString *src in sources) {
                [[g_ui.sourcePopup menu] addItemWithTitle:src action:nil keyEquivalent:@""];
            }
            if (selected_source_idx >= 0 && selected_source_idx < g_ui.sourcePopup.numberOfItems) {
                [g_ui.sourcePopup selectItemAtIndex:selected_source_idx];
            }

            [g_ui.projectPopup removeAllItems];
            for (NSString *proj in projects) {
                [[g_ui.projectPopup menu] addItemWithTitle:proj action:nil keyEquivalent:@""];
            }
            if (selected_project_idx >= 0 && selected_project_idx < g_ui.projectPopup.numberOfItems) {
                [g_ui.projectPopup selectItemAtIndex:selected_project_idx];
            }

            g_ui.isUpdatingUI = NO;
        } @catch (NSException *ex) {
            (void)ex;
            if (g_ui != nil) {
                g_ui.isUpdatingUI = NO;
            }
        }
    }
}

void ob_ui_set_subagent_options(
    const uint8_t *subagents_ptr,
    size_t subagents_len,
    int32_t selected_idx
) {
    @autoreleasepool {
        @try {
            if (g_ui == nil) {
                return;
            }
            NSArray<NSString *> *items = ob_split_newline_items(subagents_ptr, subagents_len, NO);
            g_ui.isUpdatingUI = YES;
            [g_ui.subagentPopup removeAllItems];
            for (NSString *label in items) {
                [[g_ui.subagentPopup menu] addItemWithTitle:label action:nil keyEquivalent:@""];
            }
            if (selected_idx >= 0 && selected_idx < g_ui.subagentPopup.numberOfItems) {
                [g_ui.subagentPopup selectItemAtIndex:selected_idx];
            }
            g_ui.subagentPopup.hidden = (g_ui.currentMode != OB_MODE_SESSIONS || g_ui.subagentPopup.numberOfItems == 0);
            g_ui.isUpdatingUI = NO;
        } @catch (NSException *ex) {
            (void)ex;
            if (g_ui != nil) {
                g_ui.isUpdatingUI = NO;
            }
        }
    }
}

void ob_ui_sidebar_begin(int32_t count) {
    @autoreleasepool {
        @try {
            if (g_ui == nil) {
                return;
            }
            NSUInteger cap = (count > 0) ? (NSUInteger)count : 0;
            NSMutableArray<NSString *> *primaries = [NSMutableArray arrayWithCapacity:cap];
            NSMutableArray<NSString *> *secondaries = [NSMutableArray arrayWithCapacity:cap];
            for (NSUInteger i = 0; i < cap; i++) {
                [primaries addObject:@""];
                [secondaries addObject:@""];
            }
            g_ui.stagedSidebarPrimaries = primaries;
            g_ui.stagedSidebarSecondaries = secondaries;
        } @catch (NSException *ex) {
            (void)ex;
        }
    }
}

void ob_ui_sidebar_set_row(
    int32_t idx,
    const uint8_t *primary_ptr,
    size_t primary_len,
    const uint8_t *secondary_ptr,
    size_t secondary_len
) {
    @autoreleasepool {
        @try {
            if (g_ui == nil || idx < 0) {
                return;
            }
            NSUInteger uIdx = (NSUInteger)idx;
            if (uIdx >= g_ui.stagedSidebarPrimaries.count || uIdx >= g_ui.stagedSidebarSecondaries.count) {
                return;
            }
            g_ui.stagedSidebarPrimaries[uIdx] = ob_nsstring_from_utf8(primary_ptr, primary_len);
            g_ui.stagedSidebarSecondaries[uIdx] = ob_nsstring_from_utf8(secondary_ptr, secondary_len);
        } @catch (NSException *ex) {
            (void)ex;
        }
    }
}

void ob_ui_sidebar_commit(int32_t selected_idx) {
    @autoreleasepool {
        @try {
            if (g_ui == nil) {
                return;
            }
            g_ui.isUpdatingUI = YES;
            g_ui.sidebarPrimaries = g_ui.stagedSidebarPrimaries;
            g_ui.sidebarSecondaries = g_ui.stagedSidebarSecondaries;
            g_ui.stagedSidebarPrimaries = [NSMutableArray array];
            g_ui.stagedSidebarSecondaries = [NSMutableArray array];

            [g_ui.sidebarTable reloadData];
            if (selected_idx >= 0 && (NSUInteger)selected_idx < g_ui.sidebarPrimaries.count) {
                NSIndexSet *sel = [NSIndexSet indexSetWithIndex:(NSUInteger)selected_idx];
                [g_ui.sidebarTable selectRowIndexes:sel byExtendingSelection:NO];
                [g_ui.sidebarTable scrollRowToVisible:(NSInteger)selected_idx];
            } else {
                [g_ui.sidebarTable deselectAll:nil];
            }
            g_ui.isUpdatingUI = NO;
        } @catch (NSException *ex) {
            (void)ex;
            if (g_ui != nil) {
                g_ui.isUpdatingUI = NO;
            }
        }
    }
}

void ob_ui_timeline_begin(int32_t count) {
    @autoreleasepool {
        @try {
            if (g_ui == nil) {
                return;
            }
            NSUInteger cap = (count > 0) ? (NSUInteger)count : 0;
            NSMutableArray<ObTimelineRowData *> *rows = [NSMutableArray arrayWithCapacity:cap];
            for (NSUInteger i = 0; i < cap; i++) {
                [rows addObject:[[ObTimelineRowData alloc] init]];
            }
            g_ui.stagedTimelineRows = rows;
        } @catch (NSException *ex) {
            (void)ex;
        }
    }
}

void ob_ui_timeline_set_row(
    int32_t idx,
    const uint8_t *badge_ptr,
    size_t badge_len,
    const uint8_t *meta_ptr,
    size_t meta_len,
    const uint8_t *preview_ptr,
    size_t preview_len,
    uint8_t is_error
) {
    @autoreleasepool {
        @try {
            if (g_ui == nil || idx < 0) {
                return;
            }
            NSUInteger uIdx = (NSUInteger)idx;
            if (uIdx >= g_ui.stagedTimelineRows.count) {
                return;
            }
            ObTimelineRowData *item = g_ui.stagedTimelineRows[uIdx];
            item.badge = ob_nsstring_from_utf8(badge_ptr, badge_len);
            item.meta = ob_nsstring_from_utf8(meta_ptr, meta_len);
            item.preview = ob_nsstring_from_utf8(preview_ptr, preview_len);
            item.isError = (is_error != 0);
        } @catch (NSException *ex) {
            (void)ex;
        }
    }
}

void ob_ui_timeline_commit(int32_t selected_idx) {
    @autoreleasepool {
        @try {
            if (g_ui == nil) {
                return;
            }
            g_ui.isUpdatingUI = YES;
            g_ui.timelineRows = g_ui.stagedTimelineRows;
            g_ui.stagedTimelineRows = [NSMutableArray array];

            [g_ui.timelineTable reloadData];
            if (selected_idx >= 0 && (NSUInteger)selected_idx < g_ui.timelineRows.count) {
                NSIndexSet *sel = [NSIndexSet indexSetWithIndex:(NSUInteger)selected_idx];
                [g_ui.timelineTable selectRowIndexes:sel byExtendingSelection:NO];
                [g_ui.timelineTable scrollRowToVisible:(NSInteger)selected_idx];
            } else {
                [g_ui.timelineTable deselectAll:nil];
            }
            g_ui.isUpdatingUI = NO;
        } @catch (NSException *ex) {
            (void)ex;
            if (g_ui != nil) {
                g_ui.isUpdatingUI = NO;
            }
        }
    }
}

void ob_ui_set_detail_text(const uint8_t *text_ptr, size_t text_len) {
    @autoreleasepool {
        @try {
            if (g_ui == nil || g_ui.detailTextView == nil) {
                return;
            }
            NSString *raw = ob_nsstring_from_utf8(text_ptr, text_len);
            NSAttributedString *styled = ob_build_styled_detail(raw);
            NSTextStorage *storage = g_ui.detailTextView.textStorage;
            [storage beginEditing];
            [storage setAttributedString:styled];
            [storage endEditing];
            [g_ui.detailTextView scrollRangeToVisible:NSMakeRange(0, 0)];
        } @catch (NSException *ex) {
            (void)ex;
        }
    }
}

void ob_ui_set_actions(
    uint8_t can_primary,
    const uint8_t *primary_ptr,
    size_t primary_len,
    uint8_t can_secondary,
    const uint8_t *secondary_ptr,
    size_t secondary_len,
    uint8_t can_jump
) {
    @autoreleasepool {
        @try {
            if (g_ui == nil) {
                return;
            }
            NSString *primaryTitle = ob_nsstring_from_utf8(primary_ptr, primary_len);
            g_ui.primaryActionButton.title = (primaryTitle.length > 0) ? primaryTitle : @"Reveal";
            g_ui.primaryActionButton.enabled = (can_primary != 0);
            g_ui.primaryActionButton.hidden = (can_primary == 0 && primaryTitle.length == 0);

            NSString *secondaryTitle = ob_nsstring_from_utf8(secondary_ptr, secondary_len);
            g_ui.secondaryActionButton.title = (secondaryTitle.length > 0) ? secondaryTitle : @"Action";
            g_ui.secondaryActionButton.enabled = (can_secondary != 0);
            g_ui.secondaryActionButton.hidden = (can_secondary == 0 && secondaryTitle.length == 0);

            g_ui.jumpActionButton.enabled = (can_jump != 0);
            g_ui.jumpActionButton.hidden = (can_jump == 0);
        } @catch (NSException *ex) {
            (void)ex;
        }
    }
}

int32_t ob_ui_next_event(int32_t wait_ms, ob_event_cb cb, void *ctx) {
    @autoreleasepool {
        @try {
            ob_ensure_globals();
            if (g_ui == nil || NSApp == nil) {
                if (cb != NULL) {
                    cb(OB_EVT_QUIT, 0, (const uint8_t *)"", 0, ctx);
                }
                return OB_EVT_QUIT;
            }

            if (g_event_queue.count == 0) {
                NSDate *deadline = (wait_ms < 0)
                    ? [NSDate distantFuture]
                    : [NSDate dateWithTimeIntervalSinceNow:((double)wait_ms) / 1000.0];

                NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny
                                                 untilDate:deadline
                                                    inMode:NSDefaultRunLoopMode
                                                   dequeue:YES];
                if (ev != nil) {
                    if (ev.type != NSEventTypeApplicationDefined) {
                        [NSApp sendEvent:ev];
                    }
                    // Drain up to 16 immediately pending AppKit events so UI interactions stay crisp.
                    for (int i = 0; i < 16 && g_event_queue.count == 0; i++) {
                        NSEvent *more = [NSApp nextEventMatchingMask:NSEventMaskAny
                                                           untilDate:[NSDate distantPast]
                                                              inMode:NSDefaultRunLoopMode
                                                             dequeue:YES];
                        if (more == nil) {
                            break;
                        }
                        if (more.type != NSEventTypeApplicationDefined) {
                            [NSApp sendEvent:more];
                        }
                    }
                    [NSApp updateWindows];
                }
            }

            if (g_event_queue.count > 0) {
                ObEventEntry *entry = g_event_queue[0];
                [g_event_queue removeObjectAtIndex:0];
                NSData *utf8 = [entry.text dataUsingEncoding:NSUTF8StringEncoding];
                if (cb != NULL) {
                    const uint8_t *bytes = (utf8 != nil && utf8.bytes != NULL)
                        ? (const uint8_t *)utf8.bytes
                        : (const uint8_t *)"";
                    size_t len = (utf8 != nil) ? (size_t)utf8.length : 0;
                    cb(entry.kind, entry.arg, bytes, len, ctx);
                }
                return entry.kind;
            }

            if (cb != NULL) {
                cb(OB_EVT_NONE, 0, (const uint8_t *)"", 0, ctx);
            }
            return OB_EVT_NONE;
        } @catch (NSException *ex) {
            (void)ex;
            if (cb != NULL) {
                cb(OB_EVT_NONE, 0, (const uint8_t *)"", 0, ctx);
            }
            return OB_EVT_NONE;
        }
    }
}

void ob_ui_shutdown(void) {
    @autoreleasepool {
        @try {
            ob_fsevents_stop();
            if (g_ui != nil) {
                if (g_ui.window != nil) {
                    g_ui.window.delegate = nil;
                    [g_ui.window orderOut:nil];
                    [g_ui.window close];
                    g_ui.window = nil;
                }
                g_ui = nil;
            }
            if (g_event_queue != nil) {
                [g_event_queue removeAllObjects];
            }
        } @catch (NSException *ex) {
            (void)ex;
        }
    }
}
