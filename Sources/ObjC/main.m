#import <AppKit/AppKit.h>

static const NSSize BallSize = {88, 88};
static const NSSize DetailSize = {252, 108};
static const CGFloat SlideDistance = 22;
static const NSTimeInterval AnimationDuration = 0.18;

static NSColor *Color(uint32_t hex, CGFloat alpha) {
    return [NSColor colorWithCalibratedRed:((hex >> 16) & 0xff) / 255.0
                                     green:((hex >> 8) & 0xff) / 255.0
                                      blue:(hex & 0xff) / 255.0
                                     alpha:alpha];
}

static CGFloat RectArea(NSRect rect) {
    return NSIsEmptyRect(rect) ? 0 : rect.size.width * rect.size.height;
}

@interface QuotaSnapshot : NSObject
@property NSInteger fivePercent;
@property NSInteger weeklyPercent;
@property BOOL fiveAvailable;
@property BOOL weeklyAvailable;
@property NSDate *fiveReset;
@property NSDate *weeklyReset;
@property NSDate *updatedAt;
@property BOOL demo;
@end
@implementation QuotaSnapshot @end

@interface DemoQuotaStore : NSObject
@property(readonly) QuotaSnapshot *snapshot;
@property(copy) void (^onChange)(void);
- (void)updateFivePercent:(NSInteger)five weeklyPercent:(NSInteger)weekly
          fiveResetAfter:(NSTimeInterval)fiveAfter weeklyResetAfter:(NSTimeInterval)weeklyAfter;
@end

@implementation DemoQuotaStore {
    NSUserDefaults *_defaults;
}

- (instancetype)init {
    if ((self = [super init])) {
        _defaults = NSUserDefaults.standardUserDefaults;
        _snapshot = [QuotaSnapshot new];
        _snapshot.demo = YES;
        _snapshot.fiveAvailable = YES;
        _snapshot.weeklyAvailable = YES;
        _snapshot.updatedAt = NSDate.date;
        if ([_defaults boolForKey:@"demo.initialized"]) {
            _snapshot.fivePercent = [_defaults integerForKey:@"demo.fiveHourPercent"];
            _snapshot.weeklyPercent = [_defaults integerForKey:@"demo.weeklyPercent"];
            _snapshot.fiveReset = [_defaults objectForKey:@"demo.fiveHourReset"] ?: [NSDate dateWithTimeIntervalSinceNow:9480];
            _snapshot.weeklyReset = [_defaults objectForKey:@"demo.weeklyReset"] ?: [NSDate dateWithTimeIntervalSinceNow:579600];
        } else {
            _snapshot.fivePercent = 59;
            _snapshot.weeklyPercent = 94;
            _snapshot.fiveReset = [NSDate dateWithTimeIntervalSinceNow:9480];
            _snapshot.weeklyReset = [NSDate dateWithTimeIntervalSinceNow:579600];
            [self persist];
            [_defaults setBool:YES forKey:@"demo.initialized"];
        }
    }
    return self;
}

- (void)persist {
    [_defaults setInteger:_snapshot.fivePercent forKey:@"demo.fiveHourPercent"];
    [_defaults setInteger:_snapshot.weeklyPercent forKey:@"demo.weeklyPercent"];
    [_defaults setObject:_snapshot.fiveReset forKey:@"demo.fiveHourReset"];
    [_defaults setObject:_snapshot.weeklyReset forKey:@"demo.weeklyReset"];
}

- (void)updateFivePercent:(NSInteger)five weeklyPercent:(NSInteger)weekly
          fiveResetAfter:(NSTimeInterval)fiveAfter weeklyResetAfter:(NSTimeInterval)weeklyAfter {
    _snapshot.fiveAvailable = YES;
    _snapshot.weeklyAvailable = YES;
    _snapshot.fivePercent = MIN(100, MAX(0, five));
    _snapshot.weeklyPercent = MIN(100, MAX(0, weekly));
    _snapshot.fiveReset = [NSDate dateWithTimeIntervalSinceNow:MAX(0, fiveAfter)];
    _snapshot.weeklyReset = [NSDate dateWithTimeIntervalSinceNow:MAX(0, weeklyAfter)];
    _snapshot.updatedAt = NSDate.date;
    [self persist];
    if (self.onChange) self.onChange();
}
@end

@interface CodexAppServerClient : NSObject
@property(copy) void (^onSnapshot)(QuotaSnapshot *snapshot);
@property(copy) void (^onStatus)(NSString *status);
- (void)start;
- (void)stop;
- (void)refresh;
@end

@implementation CodexAppServerClient {
    NSTask *_task;
    NSPipe *_inputPipe;
    NSPipe *_outputPipe;
    NSMutableData *_readBuffer;
    NSTimer *_restartTimer;
    NSInteger _nextRequestID;
    BOOL _initialized;
    BOOL _stopping;
}

- (instancetype)init {
    if ((self = [super init])) {
        _readBuffer = [NSMutableData data];
        _nextRequestID = 10;
    }
    return self;
}

- (NSString *)codexExecutablePath {
    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSMutableOrderedSet<NSString *> *candidates = [NSMutableOrderedSet orderedSet];

    // Prefer the currently running/Launch Services registered OpenAI desktop app.
    // Recent builds can be installed as either Codex.app or ChatGPT.app while
    // retaining the com.openai.codex bundle identifier.
    for (NSRunningApplication *application in NSWorkspace.sharedWorkspace.runningApplications) {
        if ([application.bundleIdentifier isEqualToString:@"com.openai.codex"] && application.bundleURL.path.length)
            [candidates addObject:[application.bundleURL.path stringByAppendingPathComponent:@"Contents/Resources/codex"]];
    }
    NSURL *registeredApp = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.openai.codex"];
    if (registeredApp.path.length)
        [candidates addObject:[registeredApp.path stringByAppendingPathComponent:@"Contents/Resources/codex"]];

    NSString *home = NSHomeDirectory();
    NSArray<NSString *> *appPaths = @[
        @"/Applications/Codex.app", @"/Applications/ChatGPT.app",
        [home stringByAppendingPathComponent:@"Applications/Codex.app"],
        [home stringByAppendingPathComponent:@"Applications/ChatGPT.app"]
    ];
    for (NSString *appPath in appPaths)
        [candidates addObject:[appPath stringByAppendingPathComponent:@"Contents/Resources/codex"]];

    NSString *lastKnown = [NSUserDefaults.standardUserDefaults stringForKey:@"codex.executable.lastKnown"];
    if (lastKnown.length) [candidates addObject:lastKnown];
    NSString *override = NSProcessInfo.processInfo.environment[@"CODEX_EXECUTABLE"];
    if (override.length) [candidates addObject:[override stringByExpandingTildeInPath]];
    [candidates addObjectsFromArray:@[
        @"/opt/homebrew/bin/codex", @"/usr/local/bin/codex",
        [home stringByAppendingPathComponent:@".local/bin/codex"],
        [home stringByAppendingPathComponent:@".npm-global/bin/codex"]
    ]];
    for (NSString *directory in [NSProcessInfo.processInfo.environment[@"PATH"] componentsSeparatedByString:@":"]) {
        if (directory.length) [candidates addObject:[directory stringByAppendingPathComponent:@"codex"]];
    }

    for (NSString *path in candidates) {
        NSString *resolved = path.stringByStandardizingPath.stringByResolvingSymlinksInPath;
        if ([fileManager isExecutableFileAtPath:resolved]) {
            [NSUserDefaults.standardUserDefaults setObject:resolved forKey:@"codex.executable.lastKnown"];
            return resolved;
        }
    }
    return nil;
}

- (void)start {
    if (_task.running) return;
    _stopping = NO;
    [_restartTimer invalidate]; _restartTimer = nil;
    NSString *executable = [self codexExecutablePath];
    if (!executable) {
        [self reportStatus:@"未找到 Codex，正在重试"];
        [self scheduleRestart];
        return;
    }

    _initialized = NO;
    _nextRequestID = 10;
    [_readBuffer setLength:0];
    _inputPipe = [NSPipe pipe];
    _outputPipe = [NSPipe pipe];
    _task = [NSTask new];
    _task.executableURL = [NSURL fileURLWithPath:executable];
    _task.arguments = @[@"app-server", @"--stdio"];
    _task.standardInput = _inputPipe;
    _task.standardOutput = _outputPipe;
    _task.standardError = NSFileHandle.fileHandleWithNullDevice;

    __weak typeof(self) weakSelf = self;
    _outputPipe.fileHandleForReading.readabilityHandler = ^(NSFileHandle *handle) {
        NSData *chunk = handle.availableData;
        if (chunk.length == 0) return;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf consumeData:chunk]; });
    };
    _task.terminationHandler = ^(NSTask *task) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf processTerminated]; });
    };

    NSError *error = nil;
    if (![_task launchAndReturnError:&error]) {
        [self reportStatus:[NSString stringWithFormat:@"Codex 启动失败：%@", error.localizedDescription]];
        [self scheduleRestart];
        return;
    }
    [self reportStatus:@"正在连接 Codex"];
    [self sendObject:@{
        @"id": @1,
        @"method": @"initialize",
        @"params": @{
            @"clientInfo": @{@"name": @"codex-quota-ball", @"title": @"Codex 额度悬浮球", @"version": @"1.2.4"},
            @"capabilities": @{@"experimentalApi": @YES}
        }
    }];
}

- (void)stop {
    _stopping = YES;
    [_restartTimer invalidate]; _restartTimer = nil;
    _outputPipe.fileHandleForReading.readabilityHandler = nil;
    if (_task.running) [_task terminate];
    _task = nil; _inputPipe = nil; _outputPipe = nil;
}

- (void)refresh {
    if (!_task.running) { [self start]; return; }
    if (!_initialized) return;
    [self sendObject:@{@"id": @(_nextRequestID++), @"method": @"account/rateLimits/read", @"params": NSNull.null}];
}

- (void)consumeData:(NSData *)data {
    [_readBuffer appendData:data];
    while (YES) {
        const uint8_t *bytes = _readBuffer.bytes;
        NSUInteger newline = NSNotFound;
        for (NSUInteger i = 0; i < _readBuffer.length; i++) {
            if (bytes[i] == '\n') { newline = i; break; }
        }
        if (newline == NSNotFound) break;
        NSData *line = [_readBuffer subdataWithRange:NSMakeRange(0, newline)];
        [_readBuffer replaceBytesInRange:NSMakeRange(0, newline + 1) withBytes:NULL length:0];
        if (line.length == 0) continue;
        NSDictionary *message = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
        if (![message isKindOfClass:NSDictionary.class]) continue;
        [self handleMessage:message];
    }
}

- (void)handleMessage:(NSDictionary *)message {
    if ([message[@"error"] isKindOfClass:NSDictionary.class]) {
        NSDictionary *error = message[@"error"];
        NSString *detail = [error[@"message"] isKindOfClass:NSString.class] ? error[@"message"] : @"账户额度不可用";
        [self reportStatus:[NSString stringWithFormat:@"Codex 额度不可用：%@", detail]];
        return;
    }
    if ([message[@"id"] integerValue] == 1 && message[@"result"]) {
        _initialized = YES;
        [self sendObject:@{@"method": @"initialized"}];
        [self reportStatus:@"Codex 已连接"];
        [self refresh];
        return;
    }
    if ([message[@"method"] isEqual:@"account/rateLimits/updated"]) {
        [self refresh];
        return;
    }
    NSDictionary *result = message[@"result"];
    if (![result isKindOfClass:NSDictionary.class]) return;
    NSDictionary *snapshot = [self rateLimitSnapshotFromResult:result];
    QuotaSnapshot *parsed = [self parseSnapshot:snapshot];
    if (parsed && self.onSnapshot) self.onSnapshot(parsed);
}

- (NSDictionary *)rateLimitSnapshotFromResult:(NSDictionary *)result {
    NSDictionary *byID = result[@"rateLimitsByLimitId"];
    if ([byID isKindOfClass:NSDictionary.class]) {
        NSDictionary *codex = byID[@"codex"];
        if ([codex isKindOfClass:NSDictionary.class]) return codex;
        for (id value in byID.allValues) if ([value isKindOfClass:NSDictionary.class]) return value;
    }
    return [result[@"rateLimits"] isKindOfClass:NSDictionary.class] ? result[@"rateLimits"] : nil;
}

- (QuotaSnapshot *)parseSnapshot:(NSDictionary *)value {
    if (![value isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *primary = [value[@"primary"] isKindOfClass:NSDictionary.class] ? value[@"primary"] : nil;
    NSDictionary *secondary = [value[@"secondary"] isKindOfClass:NSDictionary.class] ? value[@"secondary"] : nil;
    if (!primary && !secondary) return nil;

    NSDictionary *five = nil, *week = nil;
    for (NSDictionary *window in @[primary ?: @{}, secondary ?: @{}]) {
        if (window.count == 0) continue;
        NSInteger minutes = [window[@"windowDurationMins"] integerValue];
        if (minutes >= 24 * 60) week = window;
        else if (minutes > 0) five = window;
    }
    // Keep compatibility with older responses that omitted windowDurationMins.
    if (!five && !week && primary && secondary) { five = primary; week = secondary; }
    else if (!five && !week && primary) five = primary;

    QuotaSnapshot *snapshot = [QuotaSnapshot new];
    id fiveUsed = five[@"usedPercent"];
    id weekUsed = week[@"usedPercent"];
    snapshot.fiveAvailable = [fiveUsed respondsToSelector:@selector(integerValue)];
    snapshot.weeklyAvailable = [weekUsed respondsToSelector:@selector(integerValue)];
    if (snapshot.fiveAvailable) {
        snapshot.fivePercent = MIN(100, MAX(0, 100 - [fiveUsed integerValue]));
        snapshot.fiveReset = [self dateFromUnixValue:five[@"resetsAt"]];
    }
    if (snapshot.weeklyAvailable) {
        snapshot.weeklyPercent = MIN(100, MAX(0, 100 - [weekUsed integerValue]));
        snapshot.weeklyReset = [self dateFromUnixValue:week[@"resetsAt"]];
    }
    if (!snapshot.fiveAvailable && !snapshot.weeklyAvailable) return nil;
    snapshot.updatedAt = NSDate.date;
    snapshot.demo = NO;
    return snapshot;
}

- (NSDate *)dateFromUnixValue:(id)value {
    if ([value respondsToSelector:@selector(doubleValue)] && [value doubleValue] > 0)
        return [NSDate dateWithTimeIntervalSince1970:[value doubleValue]];
    return NSDate.date;
}

- (void)sendObject:(NSDictionary *)object {
    if (!_task.running) return;
    NSData *json = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    if (!json) return;
    NSMutableData *line = [json mutableCopy];
    const uint8_t newline = '\n'; [line appendBytes:&newline length:1];
    @try { [_inputPipe.fileHandleForWriting writeData:line]; }
    @catch (__unused NSException *exception) { [self processTerminated]; }
}

- (void)processTerminated {
    _outputPipe.fileHandleForReading.readabilityHandler = nil;
    _task = nil; _inputPipe = nil; _outputPipe = nil; _initialized = NO;
    if (_stopping) return;
    [self reportStatus:@"Codex 已断开，正在重连"];
    [self scheduleRestart];
}

- (void)scheduleRestart {
    if (_stopping || _restartTimer) return;
    __weak typeof(self) weakSelf = self;
    _restartTimer = [NSTimer scheduledTimerWithTimeInterval:5 repeats:NO block:^(__unused NSTimer *timer) {
        typeof(self) selfRef = weakSelf; if (!selfRef) return;
        selfRef->_restartTimer = nil; [selfRef start];
    }];
}

- (void)reportStatus:(NSString *)status { if (self.onStatus) self.onStatus(status); }
@end

@protocol HoverReporting <NSObject>
- (void)hoverBoundaryChanged;
@end

@interface BallView : NSView
@property(weak) id<HoverReporting> hoverReporter;
@property(nonatomic) QuotaSnapshot *snapshot;
@property(nonatomic) BOOL pinned;
@property(copy) void (^onTogglePinned)(void);
@property(copy) void (^onMove)(void);
@property(copy) void (^onMoveEnded)(void);
@property(copy) void (^onEdit)(void);
@property(copy) void (^onUseReal)(void);
@property(copy) void (^onUseDemo)(void);
@property(copy) void (^onRefresh)(void);
@property(copy) void (^onMinimizeToMenuBar)(void);
@property(copy) void (^onQuit)(void);
@property(nonatomic) BOOL useRealData;
@property(nonatomic) BOOL codexConnected;
@end

@implementation BallView {
    NSTrackingArea *_tracking;
    NSPoint _mouseDownLocation;
    NSPoint _windowOriginAtMouseDown;
    BOOL _didDrag;
}

- (void)setSnapshot:(QuotaSnapshot *)snapshot { _snapshot = snapshot; self.needsDisplay = YES; }
- (void)setPinned:(BOOL)pinned { _pinned = pinned; self.needsDisplay = YES; }
- (void)setUseRealData:(BOOL)useRealData { _useRealData = useRealData; self.needsDisplay = YES; }
- (void)setCodexConnected:(BOOL)codexConnected { _codexConnected = codexConnected; self.needsDisplay = YES; }

- (void)updateTrackingAreas {
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:self.bounds
                                            options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                              owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
    [super updateTrackingAreas];
}

- (void)mouseEntered:(NSEvent *)event { [self.hoverReporter hoverBoundaryChanged]; }
- (void)mouseExited:(NSEvent *)event { [self.hoverReporter hoverBoundaryChanged]; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (void)mouseDown:(NSEvent *)event {
    _mouseDownLocation = NSEvent.mouseLocation;
    _windowOriginAtMouseDown = self.window.frame.origin;
    _didDrag = NO;
}

- (void)mouseDragged:(NSEvent *)event {
    NSPoint current = NSEvent.mouseLocation;
    CGFloat dx = current.x - _mouseDownLocation.x;
    CGFloat dy = current.y - _mouseDownLocation.y;
    if (hypot(dx, dy) > 3) _didDrag = YES;
    if (!_didDrag) return;
    NSPoint proposed = NSMakePoint(_windowOriginAtMouseDown.x + dx, _windowOriginAtMouseDown.y + dy);
    NSRect frame = NSMakeRect(proposed.x, proposed.y, self.window.frame.size.width, self.window.frame.size.height);
    NSScreen *best = NSScreen.mainScreen;
    CGFloat bestArea = -1;
    for (NSScreen *screen in NSScreen.screens) {
        CGFloat area = RectArea(NSIntersectionRect(screen.visibleFrame, frame));
        if (area > bestArea) { best = screen; bestArea = area; }
    }
    NSRect visible = best.visibleFrame;
    proposed.x = MIN(MAX(proposed.x, NSMinX(visible)), NSMaxX(visible) - self.window.frame.size.width);
    proposed.y = MIN(MAX(proposed.y, NSMinY(visible)), NSMaxY(visible) - self.window.frame.size.height);
    [self.window setFrameOrigin:proposed];
    if (self.onMove) self.onMove();
}

- (void)mouseUp:(NSEvent *)event {
    if (_didDrag) { if (self.onMoveEnded) self.onMoveEnded(); }
    else if (self.onTogglePinned) self.onTogglePinned();
}

- (void)rightMouseDown:(NSEvent *)event {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Codex 额度"];
    NSMenuItem *real = [[NSMenuItem alloc] initWithTitle:@"使用 Codex 实际额度" action:@selector(useReal:) keyEquivalent:@""];
    real.target = self; real.state = self.useRealData ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:real];
    NSMenuItem *demo = [[NSMenuItem alloc] initWithTitle:@"使用演示数据" action:@selector(useDemo:) keyEquivalent:@""];
    demo.target = self; demo.state = self.useRealData ? NSControlStateValueOff : NSControlStateValueOn;
    [menu addItem:demo];
    NSMenuItem *refresh = [[NSMenuItem alloc] initWithTitle:self.codexConnected ? @"立即刷新" : @"连接并刷新" action:@selector(refreshReal:) keyEquivalent:@"r"];
    refresh.target = self; refresh.enabled = self.useRealData;
    [menu addItem:refresh];
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *edit = [[NSMenuItem alloc] initWithTitle:@"编辑演示额度…" action:@selector(editDemo:) keyEquivalent:@""];
    edit.target = self;
    [menu addItem:edit];
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *minimize = [[NSMenuItem alloc] initWithTitle:@"最小化到菜单栏" action:@selector(minimizeToMenuBar:) keyEquivalent:@"m"];
    minimize.target = self;
    [menu addItem:minimize];
    NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"退出" action:@selector(quitApp:) keyEquivalent:@"q"];
    quit.target = self;
    [menu addItem:quit];
    [NSMenu popUpContextMenu:menu withEvent:event forView:self];
}

- (void)useReal:(id)sender { if (self.onUseReal) self.onUseReal(); }
- (void)useDemo:(id)sender { if (self.onUseDemo) self.onUseDemo(); }
- (void)refreshReal:(id)sender { if (self.onRefresh) self.onRefresh(); }
- (void)editDemo:(id)sender { if (self.onEdit) self.onEdit(); }
- (void)minimizeToMenuBar:(id)sender { if (self.onMinimizeToMenuBar) self.onMinimizeToMenuBar(); }
- (void)quitApp:(id)sender { if (self.onQuit) self.onQuit(); }

- (void)drawRingAt:(NSPoint)center radius:(CGFloat)radius width:(CGFloat)width
             track:(NSColor *)track color:(NSColor *)color progress:(CGFloat)progress {
    NSBezierPath *trackPath = [NSBezierPath bezierPath];
    [trackPath appendBezierPathWithArcWithCenter:center radius:radius startAngle:0 endAngle:360];
    trackPath.lineWidth = width;
    [track setStroke];
    [trackPath stroke];
    CGFloat value = MIN(1, MAX(0, progress));
    if (value <= 0) return;
    NSBezierPath *valuePath = [NSBezierPath bezierPath];
    [valuePath appendBezierPathWithArcWithCenter:center radius:radius startAngle:90 endAngle:90 - 360 * value clockwise:YES];
    valuePath.lineWidth = width;
    valuePath.lineCapStyle = NSLineCapStyleRound;
    [color setStroke];
    [valuePath stroke];
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    [Color(0x151820, .98) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(self.bounds, 3.5, 3.5)] fill];
    NSPoint center = NSMakePoint(NSMidX(self.bounds), NSMidY(self.bounds));
    [self drawRingAt:center radius:36.2 width:4.2 track:Color(0x2C3140, 1) color:Color(0x7478FF, 1)
              progress:_snapshot.weeklyAvailable ? _snapshot.weeklyPercent / 100.0 : 0];
    [self drawRingAt:center radius:27.8 width:4.0 track:Color(0x263A34, 1) color:Color(0x4DDE9A, 1)
              progress:_snapshot.fiveAvailable ? _snapshot.fivePercent / 100.0 : 0];
    NSMutableParagraphStyle *centered = [NSMutableParagraphStyle new];
    centered.alignment = NSTextAlignmentCenter;
    BOOL offline = _useRealData && !_codexConnected;
    BOOL showWeekly = !_snapshot.fiveAvailable && _snapshot.weeklyAvailable;
    BOOL displayAvailable = _snapshot.fiveAvailable || showWeekly;
    NSInteger displayPercent = showWeekly ? _snapshot.weeklyPercent : _snapshot.fivePercent;
    NSString *percent = displayAvailable ? [NSString stringWithFormat:@"%ld%%", (long)displayPercent] : (offline ? @"!" : @"—");
    [percent drawInRect:NSMakeRect(13, 39, self.bounds.size.width - 26, 23) withAttributes:@{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:18 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: offline ? Color(0xFF667A, 1) : Color(0xF5F7FB, 1), NSParagraphStyleAttributeName: centered
    }];
    NSString *caption = offline ? @"离线" : (showWeekly ? @"7D" : @"5H");
    [caption drawInRect:NSMakeRect(20, 28, self.bounds.size.width - 40, 13) withAttributes:@{
        NSFontAttributeName: [NSFont systemFontOfSize:9 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: offline ? Color(0xFF667A, 1) : Color(0xAEB5C4, 1), NSParagraphStyleAttributeName: centered
    }];
    if (_pinned) {
        [Color(0x4DDE9A, 1) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMaxX(self.bounds) - 18, 12, 8, 8)] fill];
    }
}
@end

@interface DetailView : NSView
@property(weak) id<HoverReporting> hoverReporter;
@property(nonatomic) QuotaSnapshot *snapshot;
@property(nonatomic) NSDate *refreshedAt;
@property(nonatomic,copy) NSString *sourceText;
@property(nonatomic) BOOL useRealData;
@property(nonatomic) BOOL codexConnected;
@property(nonatomic) BOOL statusIsError;
@end

@implementation DetailView {
    NSTrackingArea *_tracking;
}
- (void)setSnapshot:(QuotaSnapshot *)snapshot { _snapshot = snapshot; self.needsDisplay = YES; }
- (void)setRefreshedAt:(NSDate *)date { _refreshedAt = date; self.needsDisplay = YES; }
- (void)setSourceText:(NSString *)sourceText { _sourceText = [sourceText copy]; self.needsDisplay = YES; }
- (void)setUseRealData:(BOOL)useRealData { _useRealData = useRealData; self.needsDisplay = YES; }
- (void)setCodexConnected:(BOOL)codexConnected { _codexConnected = codexConnected; self.needsDisplay = YES; }
- (void)setStatusIsError:(BOOL)statusIsError { _statusIsError = statusIsError; self.needsDisplay = YES; }
- (void)updateTrackingAreas {
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
    [super updateTrackingAreas];
}
- (void)mouseEntered:(NSEvent *)event { [self.hoverReporter hoverBoundaryChanged]; }
- (void)mouseExited:(NSEvent *)event { [self.hoverReporter hoverBoundaryChanged]; }

- (void)drawText:(NSString *)text rect:(NSRect)rect size:(CGFloat)size weight:(NSFontWeight)weight color:(NSColor *)color alignment:(NSTextAlignment)alignment monospaced:(BOOL)mono {
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = alignment;
    NSFont *font = mono ? [NSFont monospacedDigitSystemFontOfSize:size weight:weight] : [NSFont systemFontOfSize:size weight:weight];
    [text drawInRect:rect withAttributes:@{NSFontAttributeName:font, NSForegroundColorAttributeName:color, NSParagraphStyleAttributeName:style}];
}

- (NSString *)countdownTo:(NSDate *)date weekly:(BOOL)weekly {
    NSTimeInterval seconds = MAX(0, date.timeIntervalSinceNow);
    if (seconds <= 0) return @"等待重置";
    if (weekly && seconds >= 86400) {
        NSInteger hours = (NSInteger)ceil(seconds / 3600);
        return [NSString stringWithFormat:@"%ld天%ld小时后", (long)(hours / 24), (long)(hours % 24)];
    }
    NSInteger minutes = (NSInteger)ceil(seconds / 60);
    return [NSString stringWithFormat:@"%ld小时%ld分后", (long)(minutes / 60), (long)(minutes % 60)];
}

- (void)drawRow:(NSString *)label available:(BOOL)available percent:(NSInteger)percent countdown:(NSString *)countdown y:(CGFloat)y {
    [self drawText:label rect:NSMakeRect(16, y, 57, 17) size:11.5 weight:NSFontWeightRegular color:Color(0xB8BFCD,1) alignment:NSTextAlignmentLeft monospaced:NO];
    NSString *percentText = available ? [NSString stringWithFormat:@"%ld%%",(long)percent] : @"—";
    [self drawText:percentText rect:NSMakeRect(76,y,42,17) size:11.5 weight:NSFontWeightSemibold color:Color(0xF0F3F8,1) alignment:NSTextAlignmentLeft monospaced:YES];
    [self drawText:(available ? countdown : @"暂不可用") rect:NSMakeRect(124,y,112,17) size:11 weight:NSFontWeightRegular color:Color(0xA8B0C0,1) alignment:NSTextAlignmentRight monospaced:NO];
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,1,1) xRadius:14 yRadius:14];
    [Color(0x191C25,.985) setFill]; [card fill];
    [Color(0x343948,.9) setStroke]; card.lineWidth = 1; [card stroke];
    [self drawText:@"CODEX 额度" rect:NSMakeRect(16,80,120,18) size:13 weight:NSFontWeightSemibold color:Color(0xF5F7FB,1) alignment:NSTextAlignmentLeft monospaced:NO];
    NSRect pill = NSMakeRect(177,80,59,18);
    NSColor *pillColor = _statusIsError ? Color(0x512933,1) : Color(0x2A3040,1);
    [pillColor setFill]; [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:9 yRadius:9] fill];
    NSString *pillText = _snapshot.demo ? @"演示数据" : (_statusIsError ? @"连接失败" : (_codexConnected ? @"实际额度" : @"连接中"));
    [self drawText:pillText rect:NSMakeRect(177,82,59,13) size:9 weight:NSFontWeightMedium color:_statusIsError ? Color(0xFF8796,1) : Color(0xAEB8FF,1) alignment:NSTextAlignmentCenter monospaced:NO];
    [self drawRow:@"5 小时" available:_snapshot.fiveAvailable percent:_snapshot.fivePercent countdown:[self countdownTo:_snapshot.fiveReset weekly:NO] y:55];
    [self drawRow:@"每周" available:_snapshot.weeklyAvailable percent:_snapshot.weeklyPercent countdown:[self countdownTo:_snapshot.weeklyReset weekly:YES] y:32];
    NSDateFormatter *formatter = [NSDateFormatter new]; formatter.dateFormat = @"HH:mm";
    NSString *update = [NSString stringWithFormat:@"%@ · 更新 %@", _sourceText ?: @"演示数据", [formatter stringFromDate:_refreshedAt ?: NSDate.date]];
    [self drawText:update rect:NSMakeRect(14,8,self.bounds.size.width-28,14) size:9.5 weight:NSFontWeightRegular color:_statusIsError ? Color(0xFF667A,1) : Color(0x7F8798,1) alignment:NSTextAlignmentCenter monospaced:NO];
}
@end

@interface BallPanel : NSPanel @end
@implementation BallPanel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end
@interface DetailPanel : NSPanel @end
@implementation DetailPanel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

typedef NS_ENUM(NSInteger, ExpansionState) {
    ExpansionStateCollapsed, ExpansionStateExpanding, ExpansionStateExpanded,
    ExpansionStateCollapsing, ExpansionStatePinned
};

@interface HoverController : NSObject <HoverReporting>
- (instancetype)initWithBallPanel:(BallPanel *)ball detailPanel:(DetailPanel *)detail ballView:(BallView *)view;
- (void)togglePinned;
- (void)ballMoved;
- (void)refreshGeometryForScreens;
- (void)hideImmediately;
@end

@implementation HoverController {
    BallPanel *_ballPanel;
    DetailPanel *_detailPanel;
    __weak BallView *_ballView;
    ExpansionState _state;
    BOOL _pinnedIntent;
    NSTimer *_animationTimer;
    NSTimer *_hoverTimer;
    NSInteger _generation;
    NSRect _expandedFrame;
    NSRect _collapsedFrame;
}

- (instancetype)initWithBallPanel:(BallPanel *)ball detailPanel:(DetailPanel *)detail ballView:(BallView *)view {
    if ((self=[super init])) {
        _ballPanel=ball; _detailPanel=detail; _ballView=view; _state=ExpansionStateCollapsed;
        [self recalculateFrames]; [_detailPanel setFrame:_collapsedFrame display:NO];
    }
    return self;
}

- (void)hoverBoundaryChanged {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.018 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [weakSelf reconcileHover]; });
}

- (void)togglePinned {
    if (_pinnedIntent || _state == ExpansionStatePinned) {
        _pinnedIntent=NO; _ballView.pinned=NO;
        if ([self pointerInsideUnion]) { if (_state==ExpansionStatePinned) _state=ExpansionStateExpanded; }
        else [self collapse];
    } else {
        _pinnedIntent=YES; _ballView.pinned=YES; [self expand];
    }
}

- (void)ballMoved {
    [_animationTimer invalidate]; _animationTimer=nil;
    [self recalculateFrames];
    switch (_state) {
        case ExpansionStateCollapsed: [_detailPanel setFrame:_collapsedFrame display:NO]; break;
        case ExpansionStateCollapsing:
            [_detailPanel setFrame:_collapsedFrame display:NO]; [_detailPanel orderOut:nil];
            _state=ExpansionStateCollapsed; [self stopHoverPolling]; break;
        default:
            [_detailPanel setFrame:_expandedFrame display:YES];
            _state=_pinnedIntent ? ExpansionStatePinned : ExpansionStateExpanded; break;
    }
}

- (void)refreshGeometryForScreens {
    [self recalculateFrames];
    if (_state==ExpansionStateExpanded || _state==ExpansionStatePinned || _state==ExpansionStateExpanding)
        [_detailPanel setFrame:_expandedFrame display:YES];
    else [_detailPanel setFrame:_collapsedFrame display:NO];
}

- (void)hideImmediately {
    _pinnedIntent=NO; _ballView.pinned=NO;
    [_animationTimer invalidate]; _animationTimer=nil;
    [self stopHoverPolling];
    _state=ExpansionStateCollapsed;
    [self recalculateFrames];
    [_detailPanel setFrame:_collapsedFrame display:NO];
    [_detailPanel orderOut:nil];
}

- (void)reconcileHover {
    if (_pinnedIntent || _state==ExpansionStatePinned) return;
    [self pointerInsideUnion] ? [self expand] : [self collapse];
}

- (BOOL)pointerInsideUnion {
    NSPoint point=NSEvent.mouseLocation;
    if (NSPointInRect(point,_ballPanel.frame)) return YES;
    if (!_detailPanel.isVisible) return NO;
    if (NSPointInRect(point,_detailPanel.frame)) return YES;
    return _state==ExpansionStateExpanding && NSPointInRect(point,_expandedFrame);
}

- (void)expand {
    if (_state==ExpansionStateExpanded || _state==ExpansionStatePinned) {
        _state=_pinnedIntent?ExpansionStatePinned:ExpansionStateExpanded; return;
    }
    [self recalculateFrames];
    if (_state==ExpansionStateCollapsed) [_detailPanel setFrame:_collapsedFrame display:NO];
    [_detailPanel orderFront:nil]; [_ballPanel orderFront:nil];
    _state=ExpansionStateExpanding; [self startHoverPolling];
    __weak typeof(self) weakSelf=self;
    [self animateTo:_expandedFrame.origin duration:AnimationDuration completion:^{
        typeof(self) selfRef=weakSelf; if (!selfRef) return;
        selfRef->_state=selfRef->_pinnedIntent?ExpansionStatePinned:ExpansionStateExpanded;
    }];
}

- (void)collapse {
    if (_state==ExpansionStateCollapsed || _state==ExpansionStateCollapsing || _pinnedIntent) return;
    _state=ExpansionStateCollapsing;
    __weak typeof(self) weakSelf=self;
    [self animateTo:_collapsedFrame.origin duration:AnimationDuration completion:^{
        typeof(self) selfRef=weakSelf; if (!selfRef || selfRef->_pinnedIntent) return;
        [selfRef->_detailPanel orderOut:nil]; selfRef->_state=ExpansionStateCollapsed; [selfRef stopHoverPolling];
    }];
}

- (void)animateTo:(NSPoint)target duration:(NSTimeInterval)duration completion:(void(^)(void))completion {
    [_animationTimer invalidate]; _generation++; NSInteger generation=_generation;
    NSPoint start=_detailPanel.frame.origin;
    CGFloat distance=hypot(target.x-start.x,target.y-start.y);
    CGFloat full=MAX(1,hypot(_expandedFrame.origin.x-_collapsedFrame.origin.x,_expandedFrame.origin.y-_collapsedFrame.origin.y));
    NSTimeInterval adjusted=duration*MAX(.25,MIN(1,distance/full));
    if (distance<.5) { [_detailPanel setFrameOrigin:target]; completion(); return; }
    NSTimeInterval started=NSProcessInfo.processInfo.systemUptime;
    __weak typeof(self) weakSelf=self;
    _animationTimer=[NSTimer timerWithTimeInterval:1.0/60.0 repeats:YES block:^(NSTimer *timer) {
        typeof(self) selfRef=weakSelf;
        if (!selfRef || generation!=selfRef->_generation) { [timer invalidate]; return; }
        double t=MIN(1,(NSProcessInfo.processInfo.systemUptime-started)/adjusted);
        double eased=1-pow(1-t,3);
        [selfRef->_detailPanel setFrameOrigin:NSMakePoint(start.x+(target.x-start.x)*eased,start.y+(target.y-start.y)*eased)];
        if (t>=1) { [timer invalidate]; selfRef->_animationTimer=nil; completion(); }
    }];
    [NSRunLoop.mainRunLoop addTimer:_animationTimer forMode:NSRunLoopCommonModes];
}

- (void)recalculateFrames {
    NSRect ball=_ballPanel.frame; NSScreen *best=NSScreen.mainScreen; CGFloat bestArea=-1;
    for (NSScreen *screen in NSScreen.screens) {
        CGFloat area=RectArea(NSIntersectionRect(screen.visibleFrame,ball));
        if (area>bestArea) {best=screen;bestArea=area;}
    }
    NSRect visible=best.visibleFrame;
    BOOL left=NSMinX(ball)-NSMinX(visible)>=DetailSize.width;
    NSPoint origin=NSMakePoint(left?NSMinX(ball)-DetailSize.width:NSMaxX(ball), NSMidY(ball)-DetailSize.height/2);
    origin.y=MIN(MAX(origin.y,NSMinY(visible)),NSMaxY(visible)-DetailSize.height);
    _expandedFrame=NSMakeRect(origin.x,origin.y,DetailSize.width,DetailSize.height);
    _collapsedFrame=NSMakeRect(origin.x+(left?SlideDistance:-SlideDistance),origin.y,DetailSize.width,DetailSize.height);
}

- (void)startHoverPolling {
    if (_hoverTimer) return; __weak typeof(self) weakSelf=self;
    _hoverTimer=[NSTimer timerWithTimeInterval:.05 repeats:YES block:^(NSTimer *timer){[weakSelf reconcileHover];}];
    [NSRunLoop.mainRunLoop addTimer:_hoverTimer forMode:NSRunLoopCommonModes];
}
- (void)stopHoverPolling { [_hoverTimer invalidate]; _hoverTimer=nil; }
@end

@interface QuotaEditorView : NSView
@property NSTextField *fivePercent, *fiveHours, *fiveMinutes;
@property NSTextField *weeklyPercent, *weeklyDays, *weeklyHours, *weeklyMinutes;
- (void)populate:(QuotaSnapshot *)snapshot;
@end

@implementation QuotaEditorView
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        _fivePercent=[self field:@"59" x:120 y:128 w:55];
        _fiveHours=[self field:@"2" x:120 y:90 w:50];
        _fiveMinutes=[self field:@"38" x:220 y:90 w:50];
        _weeklyPercent=[self field:@"94" x:120 y:52 w:55];
        _weeklyDays=[self field:@"6" x:120 y:14 w:42];
        _weeklyHours=[self field:@"17" x:194 y:14 w:42];
        _weeklyMinutes=[self field:@"0" x:268 y:14 w:42];
        [self label:@"5 小时剩余" x:0 y:132 w:105]; [self label:@"%" x:181 y:132 w:20];
        [self label:@"5 小时重置" x:0 y:94 w:105]; [self label:@"小时" x:176 y:94 w:38]; [self label:@"分钟" x:276 y:94 w:38];
        [self label:@"每周剩余" x:0 y:56 w:105]; [self label:@"%" x:181 y:56 w:20];
        [self label:@"每周重置" x:0 y:18 w:105]; [self label:@"天" x:168 y:18 w:20]; [self label:@"时" x:242 y:18 w:20]; [self label:@"分" x:316 y:18 w:20];
    } return self;
}
- (NSTextField *)field:(NSString *)value x:(CGFloat)x y:(CGFloat)y w:(CGFloat)w {
    NSTextField *field=[NSTextField textFieldWithString:value]; field.frame=NSMakeRect(x,y,w,24); field.alignment=NSTextAlignmentRight; [self addSubview:field]; return field;
}
- (void)label:(NSString *)value x:(CGFloat)x y:(CGFloat)y w:(CGFloat)w {
    NSTextField *label=[NSTextField labelWithString:value]; label.frame=NSMakeRect(x,y,w,18); [self addSubview:label];
}
- (void)populate:(QuotaSnapshot *)snapshot {
    _fivePercent.stringValue=[NSString stringWithFormat:@"%ld",(long)snapshot.fivePercent];
    _weeklyPercent.stringValue=[NSString stringWithFormat:@"%ld",(long)snapshot.weeklyPercent];
    NSInteger five=MAX(0,(NSInteger)ceil(snapshot.fiveReset.timeIntervalSinceNow/60));
    _fiveHours.stringValue=[NSString stringWithFormat:@"%ld",(long)(five/60)]; _fiveMinutes.stringValue=[NSString stringWithFormat:@"%ld",(long)(five%60)];
    NSInteger week=MAX(0,(NSInteger)ceil(snapshot.weeklyReset.timeIntervalSinceNow/60));
    _weeklyDays.stringValue=[NSString stringWithFormat:@"%ld",(long)(week/1440)];
    _weeklyHours.stringValue=[NSString stringWithFormat:@"%ld",(long)((week/60)%24)]; _weeklyMinutes.stringValue=[NSString stringWithFormat:@"%ld",(long)(week%60)];
}
@end

@interface AppDelegate : NSObject <NSApplicationDelegate> @end
@implementation AppDelegate {
    DemoQuotaStore *_store; CodexAppServerClient *_codexClient; QuotaSnapshot *_realSnapshot; QuotaSnapshot *_emptyRealSnapshot;
    BallPanel *_ballPanel; DetailPanel *_detailPanel;
    BallView *_ballView; DetailView *_detailView; HoverController *_hover; NSTimer *_refreshTimer;
    BOOL _useRealData; BOOL _codexConnected; NSString *_codexStatus;
    BOOL _menuBarMode; NSStatusItem *_statusItem;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    _store=[DemoQuotaStore new]; _codexClient=[CodexAppServerClient new];
    _emptyRealSnapshot=[QuotaSnapshot new]; _emptyRealSnapshot.demo=NO; _emptyRealSnapshot.updatedAt=NSDate.date;
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    _useRealData=[defaults objectForKey:@"data.useReal"] ? [defaults boolForKey:@"data.useReal"] : YES;
    _menuBarMode=[defaults boolForKey:@"ui.menuBarMode"];
    _codexStatus=@"Codex 连接中";
    [self createPanels]; [self wire]; [self refreshDisplay]; [self scheduleTenSecondRefresh];
    if (_menuBarMode) [self enterMenuBarMode]; else [_ballPanel orderFrontRegardless];
    if (_useRealData) [_codexClient start];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(screenChanged:) name:NSApplicationDidChangeScreenParametersNotification object:nil];
}
- (void)applicationWillTerminate:(NSNotification *)notification { [_refreshTimer invalidate]; [_codexClient stop]; }

- (NSPoint)restoredOrigin {
    NSUserDefaults *d=NSUserDefaults.standardUserDefaults; NSRect v=NSScreen.mainScreen.visibleFrame;
    if (![d objectForKey:@"ball.origin.x"] || ![d objectForKey:@"ball.origin.y"])
        return NSMakePoint(NSMaxX(v)-BallSize.width-24,NSMaxY(v)-BallSize.height-70);
    return NSMakePoint(MIN(MAX([d doubleForKey:@"ball.origin.x"],NSMinX(v)),NSMaxX(v)-BallSize.width),
                       MIN(MAX([d doubleForKey:@"ball.origin.y"],NSMinY(v)),NSMaxY(v)-BallSize.height));
}
- (void)configurePanel:(NSPanel *)panel {
    panel.opaque=NO; panel.backgroundColor=NSColor.clearColor; panel.animationBehavior=NSWindowAnimationBehaviorNone;
    panel.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorFullScreenAuxiliary|NSWindowCollectionBehaviorStationary;
    panel.hidesOnDeactivate=NO; panel.releasedWhenClosed=NO; panel.titleVisibility=NSWindowTitleHidden; panel.titlebarAppearsTransparent=YES;
}
- (void)createPanels {
    _ballPanel=[[BallPanel alloc] initWithContentRect:NSMakeRect([self restoredOrigin].x,[self restoredOrigin].y,BallSize.width,BallSize.height)
                                           styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    [self configurePanel:_ballPanel]; _ballPanel.level=NSStatusWindowLevel; _ballPanel.hasShadow=NO;
    _ballView=[[BallView alloc] initWithFrame:NSMakeRect(0,0,BallSize.width,BallSize.height)]; _ballPanel.contentView=_ballView;
    _detailPanel=[[DetailPanel alloc] initWithContentRect:NSMakeRect(0,0,DetailSize.width,DetailSize.height)
                                               styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    [self configurePanel:_detailPanel]; _detailPanel.level=NSFloatingWindowLevel; _detailPanel.hasShadow=YES;
    _detailView=[[DetailView alloc] initWithFrame:NSMakeRect(0,0,DetailSize.width,DetailSize.height)]; _detailPanel.contentView=_detailView;
    _hover=[[HoverController alloc] initWithBallPanel:_ballPanel detailPanel:_detailPanel ballView:_ballView];
    _ballView.hoverReporter=_hover; _detailView.hoverReporter=_hover;
}
- (void)wire {
    __weak typeof(self) weakSelf=self;
    _ballView.onTogglePinned=^{typeof(self) s=weakSelf; if(s)[s->_hover togglePinned];};
    _ballView.onMove=^{typeof(self) s=weakSelf; if(s)[s->_hover ballMoved];};
    _ballView.onMoveEnded=^{[weakSelf saveOrigin];};
    _ballView.onEdit=^{[weakSelf showEditor];};
    _ballView.onUseReal=^{[weakSelf useRealData];};
    _ballView.onUseDemo=^{[weakSelf useDemoData];};
    _ballView.onRefresh=^{[weakSelf refreshRealData];};
    _ballView.onMinimizeToMenuBar=^{[weakSelf enterMenuBarMode];};
    _ballView.onQuit=^{[NSApp terminate:nil];};
    _store.onChange=^{[weakSelf refreshDisplay];};
    _codexClient.onSnapshot=^(QuotaSnapshot *snapshot){
        typeof(self) s=weakSelf; if(!s)return;
        s->_realSnapshot=snapshot; s->_codexConnected=YES; s->_codexStatus=@"Codex 实际额度"; [s refreshDisplay];
    };
    _codexClient.onStatus=^(NSString *status){
        typeof(self) s=weakSelf; if(!s)return;
        s->_codexStatus=status;
        s->_codexConnected=[status isEqualToString:@"Codex 已连接"];
        [s refreshDisplay];
    };
}
- (void)refreshDisplay {
    QuotaSnapshot *snapshot=_useRealData ? (_realSnapshot ?: _emptyRealSnapshot) : _store.snapshot;
    BOOL statusIsError=[_codexStatus containsString:@"未找到"] || [_codexStatus containsString:@"失败"] ||
                       [_codexStatus containsString:@"断开"] || [_codexStatus containsString:@"不可用"];
    _ballView.snapshot=snapshot; _ballView.useRealData=_useRealData; _ballView.codexConnected=_codexConnected;
    _detailView.snapshot=snapshot; _detailView.refreshedAt=snapshot.updatedAt ?: NSDate.date;
    _detailView.useRealData=_useRealData; _detailView.codexConnected=_codexConnected; _detailView.statusIsError=_useRealData && statusIsError;
    if (!_useRealData) _detailView.sourceText=@"演示数据";
    else if (statusIsError) _detailView.sourceText=_realSnapshot ? [NSString stringWithFormat:@"%@ · 显示缓存",_codexStatus] : _codexStatus;
    else if (_realSnapshot && !_realSnapshot.fiveAvailable) _detailView.sourceText=@"Codex 实际额度 · 当前仅每周";
    else if (_realSnapshot && !_realSnapshot.weeklyAvailable) _detailView.sourceText=@"Codex 实际额度 · 每周未返回";
    else if (_realSnapshot) _detailView.sourceText=@"Codex 实际额度";
    else _detailView.sourceText=_codexStatus ?: @"Codex 连接中";
    [self updateStatusItemWithSnapshot:snapshot];
}
- (void)scheduleTenSecondRefresh {
    [_refreshTimer invalidate];
    __weak typeof(self) weakSelf=self;
    _refreshTimer=[NSTimer timerWithTimeInterval:10 repeats:YES block:^(__unused NSTimer *timer){
        typeof(self) selfRef=weakSelf; if(!selfRef)return;
        [selfRef refreshDisplay];
        if(selfRef->_useRealData)[selfRef->_codexClient refresh];
    }];
    [NSRunLoop.mainRunLoop addTimer:_refreshTimer forMode:NSRunLoopCommonModes];
}
- (void)useRealData {
    _useRealData=YES; [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"data.useReal"];
    [self refreshDisplay]; [_codexClient start]; [_codexClient refresh];
}
- (void)useDemoData {
    _useRealData=NO; [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"data.useReal"];
    [_codexClient stop]; _codexConnected=NO; [self refreshDisplay];
}
- (void)refreshRealData { if(_useRealData){[_codexClient start];[_codexClient refresh];} }
- (void)enterMenuBarMode {
    _menuBarMode=YES; [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"ui.menuBarMode"];
    [_hover hideImmediately]; [_ballPanel orderOut:nil];
    if (!_statusItem) {
        _statusItem=[NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
        NSStatusBarButton *button=_statusItem.button;
        button.target=self; button.action=@selector(statusItemClicked:);
        [button sendActionOn:NSEventMaskLeftMouseUp|NSEventMaskRightMouseUp];
        button.toolTip=@"Codex 额度悬浮球";
    }
    QuotaSnapshot *snapshot=_useRealData ? (_realSnapshot ?: _emptyRealSnapshot) : _store.snapshot;
    [self updateStatusItemWithSnapshot:snapshot];
}
- (void)restoreFloatingBall:(id)sender {
    _menuBarMode=NO; [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"ui.menuBarMode"];
    if(_statusItem){[NSStatusBar.systemStatusBar removeStatusItem:_statusItem];_statusItem=nil;}
    [_ballPanel orderFrontRegardless];
}
- (void)statusItemClicked:(id)sender {
    if(NSApp.currentEvent.type==NSEventTypeRightMouseUp){
        NSMenu *menu=[[NSMenu alloc] initWithTitle:@"Codex 额度"];
        NSMenuItem *show=[[NSMenuItem alloc] initWithTitle:@"显示悬浮球" action:@selector(restoreFloatingBall:) keyEquivalent:@""];
        show.target=self; [menu addItem:show];
        NSMenuItem *refresh=[[NSMenuItem alloc] initWithTitle:@"立即刷新" action:@selector(refreshFromStatusItem:) keyEquivalent:@"r"];
        refresh.target=self; refresh.enabled=_useRealData; [menu addItem:refresh];
        [menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *quit=[[NSMenuItem alloc] initWithTitle:@"退出" action:@selector(quitFromStatusItem:) keyEquivalent:@"q"];
        quit.target=self; [menu addItem:quit];
        [NSMenu popUpContextMenu:menu withEvent:NSApp.currentEvent forView:_statusItem.button];
    } else [self restoreFloatingBall:nil];
}
- (void)refreshFromStatusItem:(id)sender { [self refreshRealData]; }
- (void)quitFromStatusItem:(id)sender { [NSApp terminate:nil]; }
- (void)updateStatusItemWithSnapshot:(QuotaSnapshot *)snapshot {
    if(!_statusItem.button)return;
    if(snapshot.fiveAvailable){
        NSString *value=[NSString stringWithFormat:@"%ld%%",(long)snapshot.fivePercent];
        _statusItem.button.title=[NSString stringWithFormat:@"5H %@",value];
        _statusItem.button.accessibilityLabel=[NSString stringWithFormat:@"Codex 5 小时剩余额度 %@",value];
    } else if(snapshot.weeklyAvailable){
        NSString *value=[NSString stringWithFormat:@"%ld%%",(long)snapshot.weeklyPercent];
        _statusItem.button.title=[NSString stringWithFormat:@"%@ 7d",value];
        _statusItem.button.accessibilityLabel=[NSString stringWithFormat:@"Codex 每周剩余额度 %@",value];
    } else {
        _statusItem.button.title=@"额度 --";
        _statusItem.button.accessibilityLabel=@"Codex 额度暂不可用";
    }
}
- (void)saveOrigin { NSPoint o=_ballPanel.frame.origin; [NSUserDefaults.standardUserDefaults setDouble:o.x forKey:@"ball.origin.x"]; [NSUserDefaults.standardUserDefaults setDouble:o.y forKey:@"ball.origin.y"]; }
- (void)showEditor {
    [NSApp activateIgnoringOtherApps:YES]; QuotaEditorView *editor=[[QuotaEditorView alloc] initWithFrame:NSMakeRect(0,0,350,158)]; [editor populate:_store.snapshot];
    NSAlert *alert=[NSAlert new]; alert.messageText=@"编辑演示额度";
    alert.informativeText=@"数据只保存到本机 UserDefaults；不会读取 ChatGPT/Codex 登录 Cookie 或私有账户接口。";
    alert.accessoryView=editor; [alert addButtonWithTitle:@"保存"]; [alert addButtonWithTitle:@"取消"];
    if([alert runModal]!=NSAlertFirstButtonReturn)return;
    NSInteger fp=editor.fivePercent.integerValue, fh=editor.fiveHours.integerValue, fm=editor.fiveMinutes.integerValue;
    NSInteger wp=editor.weeklyPercent.integerValue, wd=editor.weeklyDays.integerValue, wh=editor.weeklyHours.integerValue, wm=editor.weeklyMinutes.integerValue;
    if(fp<0||fp>100||wp<0||wp>100||fh<0||fm<0||fm>59||wd<0||wh<0||wh>23||wm<0||wm>59){NSBeep();NSAlert *e=[NSAlert new];e.messageText=@"输入无效";e.informativeText=@"百分比应为 0–100；分钟应为 0–59；每周小时应为 0–23。";[e runModal];return;}
    [_store updateFivePercent:fp weeklyPercent:wp fiveResetAfter:(fh*60+fm)*60 weeklyResetAfter:((wd*24+wh)*60+wm)*60];
}
- (void)screenChanged:(NSNotification *)note {
    NSRect visible=(_ballPanel.screen?:NSScreen.mainScreen).visibleFrame;
    if(!NSIntersectsRect(visible,_ballPanel.frame)){[_ballPanel setFrameOrigin:NSMakePoint(NSMaxX(visible)-BallSize.width-24,NSMaxY(visible)-BallSize.height-70)];[self saveOrigin];}
    [_hover refreshGeometryForScreens];
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app=NSApplication.sharedApplication;
        AppDelegate *delegate=[AppDelegate new]; app.delegate=delegate; [app run];
    }
    return 0;
}
