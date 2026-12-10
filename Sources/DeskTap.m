#import <AppKit/AppKit.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/hid/IOHIDLib.h>
#import <math.h>
#import "MorseInput.h"

// HID report layout and scale documented by olvvier/apple-silicon-accelerometer.
// https://github.com/olvvier/apple-silicon-accelerometer
// Driver wake sequence cross-checked against AbdullahFID/MacSlapApp.

typedef void (^SampleHandler)(double, double, double);

@interface Accelerometer : NSObject
- (NSString *)startWithHandler:(SampleHandler)handler;
@property (copy) SampleHandler handler;
@end

static void ReceiveReport(void *context, IOReturn result, void *sender, IOHIDReportType type,
                          uint32_t ident, uint8_t *bytes, CFIndex length) {
    if (result != kIOReturnSuccess || length != 22) return;
    double axes[3];
    for (size_t axis = 0; axis < 3; axis++) {
        uint32_t raw;
        memcpy(&raw, bytes + 6 + 4 * axis, sizeof(raw));
        axes[axis] = (int32_t)CFSwapInt32LittleToHost(raw) / 65536.0;
    }
    Accelerometer *sensor = (__bridge Accelerometer *)context;
    sensor.handler(axes[0], axes[1], axes[2]);
}

static BOOL IsAccelerometer(io_service_t service) {
    id page = CFBridgingRelease(IORegistryEntryCreateCFProperty(service, CFSTR("PrimaryUsagePage"), NULL, 0));
    id usage = CFBridgingRelease(IORegistryEntryCreateCFProperty(service, CFSTR("PrimaryUsage"), NULL, 0));
    return [page isEqual:@0xFF00] && [usage isEqual:@3];
}

static void WakeAccelerometer(void) {
    io_iterator_t drivers;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSPUHIDDriver"), &drivers) != KERN_SUCCESS) {
        return;
    }
    io_service_t driver;
    while ((driver = IOIteratorNext(drivers))) {
        if (IsAccelerometer(driver)) {
            const CFStringRef keys[] = {CFSTR("SensorPropertyReportingState"),
                CFSTR("SensorPropertyPowerState"), CFSTR("ReportInterval")};
            const int32_t values[] = {1, 1, 1000};
            for (size_t index = 0; index < 3; index++) {
                CFNumberRef value = CFNumberCreate(NULL, kCFNumberSInt32Type, &values[index]);
                IORegistryEntrySetCFProperty(driver, keys[index], value);
                CFRelease(value);
            }
        }
        IOObjectRelease(driver);
    }
    IOObjectRelease(drivers);
}

@implementation Accelerometer {
    IOHIDDeviceRef _device;
    uint8_t _reportBuffer[64];
}

- (NSString *)startWithHandler:(SampleHandler)handler {
    WakeAccelerometer();
    io_iterator_t devices;
    kern_return_t status = IOServiceGetMatchingServices(kIOMainPortDefault,
        IOServiceMatching("AppleSPUHIDDevice"), &devices);
    if (status != KERN_SUCCESS) return @"Could not enumerate the motion sensor.";

    io_service_t node;
    while ((node = IOIteratorNext(devices))) {
        if (IsAccelerometer(node)) {
            _device = IOHIDDeviceCreate(NULL, node);
        }
        IOObjectRelease(node);
        if (_device) break;
    }
    IOObjectRelease(devices);
    if (!_device) return @"This Mac did not expose a supported accelerometer.";

    status = IOHIDDeviceOpen(_device, kIOHIDOptionsTypeNone);
    if (status != kIOReturnSuccess) {
        CFRelease(_device);
        _device = NULL;
        return [NSString stringWithFormat:@"macOS denied sensor access (0x%08x).", status];
    }

    self.handler = handler;
    IOHIDDeviceRegisterInputReportCallback(_device, _reportBuffer, sizeof(_reportBuffer),
                                           ReceiveReport, (__bridge void *)self);
    IOHIDDeviceScheduleWithRunLoop(_device, CFRunLoopGetCurrent(), kCFRunLoopCommonModes);
    WakeAccelerometer();
    return nil;
}

- (void)dealloc {
    if (_device) {
        IOHIDDeviceUnscheduleFromRunLoop(_device, CFRunLoopGetCurrent(), kCFRunLoopCommonModes);
        IOHIDDeviceClose(_device, kIOHIDOptionsTypeNone);
        CFRelease(_device);
    }
}
@end

static const NSUInteger historyLength = 180;
static const CGFloat panelInset = 32;
static const CGFloat transcriptTop = 131;

static NSRect TranscriptFrame(NSSize size) {
    CGFloat height = MAX(158, MIN(380, floor(size.height * 0.35)));
    return NSMakeRect(panelInset, transcriptTop, size.width - 2 * panelInset, height);
}

@interface VibrationView : NSView
@property (copy) NSString *sensorError;
- (void)receiveX:(double)x y:(double)y z:(double)z;
- (void)advance;
@end

static NSColor *RGB(unsigned value) {
    return [NSColor colorWithSRGBRed:((value >> 16) & 255) / 255.0
                              green:((value >> 8) & 255) / 255.0
                               blue:(value & 255) / 255.0 alpha:1];
}

static void DrawText(NSString *text, CGFloat x, CGFloat y, NSFont *font, NSColor *color) {
    [text drawAtPoint:NSMakePoint(x, y) withAttributes:@{
        NSFontAttributeName: font, NSForegroundColorAttributeName: color
    }];
}

@implementation VibrationView {
    double _history[180];
    BOOL _tapHistory[180];
    double _gravity[3];
    double _pendingPeak;
    CFTimeInterval _queuedTap;
    NSUInteger _queuedSlot;
    NSUInteger _next;
    NSUInteger _filled;
    NSUInteger _sampleCount;
    CFTimeInterval _firstSample;
    CFTimeInterval _lastSample;
    CFTimeInterval _opened;
    CFTimeInterval _ignoreUntil;
    MorseInput *_morse;
    NSButton *_backspaceButton;
    TapDetector _detector;
    double _sensitivity;
    BOOL _paused;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _opened = CACurrentMediaTime();
        _morse = [MorseInput new];
        _sensitivity = 6.5;
        _backspaceButton = [NSButton buttonWithTitle:@"Backspace" target:self action:@selector(backspace:)];
        _backspaceButton.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        _backspaceButton.enabled = NO;
        _backspaceButton.toolTip = @"Erase the last symbol or letter. Keyboard shortcut: Delete.";
        _backspaceButton.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_backspaceButton];
        [NSLayoutConstraint activateConstraints:@[
            [_backspaceButton.topAnchor constraintEqualToAnchor:self.topAnchor constant:transcriptTop + 11],
            [_backspaceButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-50]
        ]];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)receiveX:(double)x y:(double)y z:(double)z {
    CFTimeInterval now = CACurrentMediaTime();
    if (!_sampleCount) {
        _gravity[0] = x;
        _gravity[1] = y;
        _gravity[2] = z;
        _firstSample = now;
    }
    double axes[] = {x, y, z};
    double energy = 0;
    for (NSUInteger axis = 0; axis < 3; axis++) {
        double change = axes[axis] - _gravity[axis];
        _gravity[axis] += 0.025 * change;
        energy += change * change;
    }
    _sampleCount++;
    _lastSample = now;
    if (!_paused && now - _firstSample > 0.6) {
        double magnitude = sqrt(energy) * 1000;
        // Retain the largest sample per display interval so short taps remain visible.
        _pendingPeak = fmax(_pendingPeak, magnitude);
        if (ObserveVibration(&_detector, magnitude, _sensitivity, now) && now >= _ignoreUntil) {
            _queuedTap = now;
            _queuedSlot = _next;
        }
    }
}

- (void)advance {
    CFTimeInterval now = CACurrentMediaTime();
    if (!_paused && _lastSample && now - _lastSample < 1) {
        _history[_next] = _pendingPeak;
        _tapHistory[_next] = NO;
        // Give an incoming key event time to cancel its own chassis vibration.
        if (_queuedTap && now - _queuedTap >= 0.075) {
            [_morse tapAt:_queuedTap];
            _tapHistory[_queuedSlot] = YES;
            _queuedTap = 0;
        }
        [_morse advanceTo:_queuedTap ?: now];
        _next = (_next + 1) % historyLength;
        _filled = MIN(_filled + 1, historyLength);
    }
    _pendingPeak = 0;
    BOOL canBackspace = _morse.pendingDot || _morse.symbols.length || _morse.text.length;
    if (_backspaceButton.enabled != canBackspace) _backspaceButton.enabled = canBackspace;
    self.needsDisplay = YES;
}

- (void)finishControlInput {
    // A physical keypress or mouse click can vibrate the chassis.
    _queuedTap = 0;
    _ignoreUntil = CACurrentMediaTime() + 0.28;
    self.needsDisplay = YES;
}

- (void)backspace:(id)sender {
    [_morse undo];
    [self finishControlInput];
    if (sender) [self.window makeFirstResponder:self];
}

- (void)keyDown:(NSEvent *)event {
    NSString *key = event.charactersIgnoringModifiers.lowercaseString;
    unichar character = key.length ? [key characterAtIndex:0] : 0;
    if ([key isEqualToString:@"p"] && _sampleCount) {
        if (event.isARepeat) return;
        _paused = !_paused;
    } else if (character == NSCarriageReturnCharacter || character == NSEnterCharacter) {
        [_morse finishLetter];
    } else if ([key isEqualToString:@" "] || character == NSTabCharacter) {
        [_morse insertSpace];
    } else if ([key isEqualToString:@"m"]) {
        if (event.isARepeat) return;
        [_morse finishLetter];
        _morse.automaticSpacing = !_morse.automaticSpacing;
    } else if ([key isEqualToString:@"c"]) {
        if (event.modifierFlags & NSEventModifierFlagCommand) {
            if (_morse.text.length) {
                [NSPasteboard.generalPasteboard clearContents];
                [NSPasteboard.generalPasteboard setString:_morse.text forType:NSPasteboardTypeString];
            }
        } else {
            [_morse clear];
            memset(_history, 0, sizeof(_history));
            memset(_tapHistory, 0, sizeof(_tapHistory));
            _next = 0;
            _filled = 0;
        }
    } else if (character == NSDeleteCharacter || character == NSBackspaceCharacter || character == NSDeleteFunctionKey) {
        [self backspace:nil];
        return;
    } else if (character == NSUpArrowFunctionKey) {
        _sensitivity = fmax(3, _sensitivity / 1.25);
    } else if (character == NSDownArrowFunctionKey) {
        _sensitivity = fmin(80, _sensitivity * 1.25);
    } else {
        [super keyDown:event];
        return;
    }
    [self finishControlInput];
}

- (void)drawTranscriptInRect:(NSRect)card foreground:(NSColor *)bright
                       muted:(NSColor *)muted accent:(NSColor *)mint {
    [RGB(0x101a2b) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:card xRadius:16 yRadius:16] fill];
    NSFont *label = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    CGFloat left = NSMinX(card) + 22;
    CGFloat top = NSMinY(card);
    NSRect textArea = NSMakeRect(left, top + 39, card.size.width - 44, card.size.height - 100);
    CGFloat letterSize = MAX(30, MIN(80, floor(textArea.size.height / 2.35)));
    NSFont *letterFont = [NSFont systemFontOfSize:letterSize weight:NSFontWeightBold];
    DrawText(@"DECODED TEXT", left, top + 17, label, muted);

    NSString *transcript = _morse.text;
    if (transcript.length) {
        CGFloat lineHeight = ceil(letterFont.ascender - letterFont.descender + letterFont.leading);
        NSUInteger rows = MAX(1, (NSUInteger)floor(textArea.size.height / lineHeight));
        NSUInteger capacity = MAX(1, (NSUInteger)floor(textArea.size.width / letterSize)) * rows;
        if (transcript.length > capacity) {
            transcript = [@"…" stringByAppendingString:[transcript substringFromIndex:transcript.length - capacity]];
        }
        [transcript drawWithRect:textArea
             options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine
          attributes:@{NSFontAttributeName: letterFont, NSForegroundColorAttributeName: bright}
             context:nil];
    } else {
        DrawText(@"Tap to start typing", left, top + 51,
                 [NSFont systemFontOfSize:32 weight:NSFontWeightSemibold], muted);
    }

    NSMutableArray<NSString *> *marks = [NSMutableArray array];
    for (NSUInteger index = 0; index < _morse.symbols.length; index++) {
        [marks addObject:[_morse.symbols characterAtIndex:index] == '.' ? @"•" : @"—"];
    }
    if (_morse.pendingDot) [marks addObject:@"·"];
    NSString *sequence = marks.count ? [marks componentsJoinedByString:@"  "] : @"Waiting for a tap";
    NSString *candidate = _morse.pendingBackspace ? @"Backspace" : _morse.candidate;
    if (candidate) sequence = [sequence stringByAppendingFormat:@"    →    %@", candidate];
    DrawText(@"CURRENT LETTER", left, NSMaxY(card) - 57, label, muted);
    NSMutableParagraphStyle *sequenceStyle = [NSMutableParagraphStyle new];
    sequenceStyle.lineBreakMode = NSLineBreakByTruncatingTail;
    [sequence drawInRect:NSMakeRect(left, NSMaxY(card) - 38, textArea.size.width, 30)
          withAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:20 weight:NSFontWeightSemibold],
                           NSForegroundColorAttributeName: marks.count ? mint : muted,
                           NSParagraphStyleAttributeName: sequenceStyle}];
}

- (void)drawRect:(NSRect)dirtyRect {
    [RGB(0x0b111d) setFill];
    NSRectFill(self.bounds);
    NSColor *muted = RGB(0x9dacc2);
    NSColor *bright = RGB(0xeef5ff);
    NSColor *mint = RGB(0x57f3ca);
    NSColor *gold = RGB(0xf6bb68);
    NSFont *small = [NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
    NSFont *mono = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightMedium];
    CGFloat width = self.bounds.size.width;
    CGFloat height = self.bounds.size.height;

    DrawText(@"Desk Tap Morse", 32, 21, [NSFont systemFontOfSize:36 weight:NSFontWeightBold], bright);
    DrawText(@"1 tap  •     2 quick taps  —", 34, 73, small, mint);
    NSString *timing = _morse.automaticSpacing
        ? @"Auto  ·  1 s between symbols  ·  3 s between letters  ·  5 s for a space"
        : @"Tap at your pace  ·  Enter adds the letter  ·  Space starts a word";
    DrawText(timing, 34, 96, small, muted);

    CFTimeInterval now = CACurrentMediaTime();
    BOOL live = _lastSample && now - _lastSample < 1;
    NSString *status = _paused ? @"PAUSED" : live ? @"LIVE ACCELEROMETER" : @"WAITING FOR SENSOR";
    if (self.sensorError) status = @"SENSOR UNAVAILABLE";
    NSFont *statusFont = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    CGFloat statusWidth = [status sizeWithAttributes:@{NSFontAttributeName: statusFont}].width;
    DrawText(status, width - 32 - statusWidth, 42, statusFont, live && !_paused ? mint : muted);

    double threshold = TapThreshold(_detector, _sensitivity);
    NSString *sensitivity = [NSString stringWithFormat:@"↑/↓  Sensitivity   ·   Tap threshold %.1f milli‑g", threshold];
    NSString *keys = @"M  Mode    P  Pause    Delete  Undo    C  Clear";
    NSDictionary *smallAttributes = @{NSFontAttributeName: small};
    CGFloat sensitivityWidth = [sensitivity sizeWithAttributes:smallAttributes].width;
    CGFloat keysWidth = [keys sizeWithAttributes:smallAttributes].width;
    BOOL stackedFooter = sensitivityWidth + keysWidth + 90 > width;
    CGFloat footerTop = height - (stackedFooter ? 49 : 35);

    NSRect transcript = TranscriptFrame(self.bounds.size);
    [self drawTranscriptInRect:transcript foreground:bright muted:muted accent:mint];
    CGFloat chartTop = NSMaxY(transcript) + 16;
    NSRect card = NSMakeRect(panelInset, chartTop, width - 2 * panelInset, footerTop - chartTop - 13);
    [RGB(0x101a2b) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:card xRadius:16 yRadius:16] fill];
    NSRect plot = NSMakeRect(90, NSMinY(card) + 43, width - 143, NSHeight(card) - 65);
    CGFloat base = NSMaxY(plot);
    DrawText(@"Desk vibration (milli‑g)", 52, chartTop + 14, small, muted);
    NSString *tapCount = [NSString stringWithFormat:@"%lu %@", (unsigned long)_morse.tapCount,
                          _morse.tapCount == 1 ? @"tap detected" : @"taps detected"];
    DrawText(tapCount, NSMaxX(plot) - [tapCount sizeWithAttributes:@{NSFontAttributeName: mono}].width,
             chartTop + 14, mono, gold);

    double peak = threshold;
    for (NSUInteger i = 0; i < historyLength; i++) peak = fmax(peak, _history[i]);
    double fullScale = 8;
    while (peak > fullScale * 0.95) fullScale *= 2;
    for (NSUInteger row = 0; row <= 2; row++) {
        CGFloat y = base - plot.size.height * row / 2;
        [RGB(0x243248) setStroke];
        [NSBezierPath strokeLineFromPoint:NSMakePoint(NSMinX(plot), y)
                                  toPoint:NSMakePoint(NSMaxX(plot), y)];
        DrawText([NSString stringWithFormat:@"%.0f", fullScale * row / 2], 52, y - 8, mono, muted);
    }

    if (_filled && (live || _paused)) {
        CGFloat triggerY = base - plot.size.height * threshold / fullScale;
        [RGB(0x66543d) setStroke];
        NSBezierPath *trigger = [NSBezierPath bezierPath];
        CGFloat dashes[] = {4, 5};
        [trigger setLineDash:dashes count:2 phase:0];
        [trigger moveToPoint:NSMakePoint(NSMinX(plot), triggerY)];
        [trigger lineToPoint:NSMakePoint(NSMaxX(plot), triggerY)];
        [trigger stroke];

        NSBezierPath *trace = [NSBezierPath bezierPath];
        for (NSUInteger i = 0; i < _filled; i++) {
            NSUInteger index = (_next + historyLength - _filled + i) % historyLength;
            CGFloat fraction = (historyLength - _filled + i) / (CGFloat)(historyLength - 1);
            NSPoint point = NSMakePoint(NSMinX(plot) + fraction * plot.size.width,
                                        base - plot.size.height * _history[index] / fullScale);
            if (i == 0) [trace moveToPoint:point]; else [trace lineToPoint:point];
            if (_tapHistory[index]) {
                [gold setFill];
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(point.x - 4, point.y - 4, 8, 8)] fill];
            }
        }
        [mint setStroke];
        trace.lineWidth = 2;
        trace.lineJoinStyle = NSLineJoinStyleRound;
        [trace stroke];
    } else {
        NSString *message = self.sensorError ?: (now - _opened > 4
            ? @"The accelerometer is open, but macOS has sent no samples."
            : @"Connecting to the accelerometer…");
        NSMutableParagraphStyle *center = [NSMutableParagraphStyle new];
        center.alignment = NSTextAlignmentCenter;
        [message drawInRect:NSMakeRect(NSMinX(card) + 18, NSMidY(plot) - 12, NSWidth(card) - 36, 34)
             withAttributes:@{NSFontAttributeName: small, NSForegroundColorAttributeName: bright,
                              NSParagraphStyleAttributeName: center}];
    }

    DrawText(sensitivity, 34, footerTop, small, muted);
    DrawText(keys, stackedFooter ? 34 : width - 33 - keysWidth,
             footerTop + (stackedFooter ? 19 : 0), small, muted);
}
@end


@interface AppDelegate : NSObject <NSApplicationDelegate>
@end

@implementation AppDelegate {
    NSWindow *_window;
    Accelerometer *_accelerometer;
    NSTimer *_timer;
}

- (void)installMenu {
    NSMenu *menu = [NSMenu new];
    NSMenuItem *appItem = [[NSMenuItem alloc] initWithTitle:@"Desk Tap Morse" action:nil keyEquivalent:@""];
    appItem.submenu = [[NSMenu alloc] initWithTitle:@"Desk Tap Morse"];
    [appItem.submenu addItemWithTitle:@"Quit Desk Tap Morse" action:@selector(terminate:) keyEquivalent:@"q"];
    [menu addItem:appItem];

    NSMenuItem *viewItem = [[NSMenuItem alloc] initWithTitle:@"View" action:nil keyEquivalent:@""];
    viewItem.submenu = [[NSMenu alloc] initWithTitle:@"View"];
    NSMenuItem *fullScreen = [viewItem.submenu addItemWithTitle:@"Toggle Full Screen"
                                                       action:@selector(toggleFullScreen:) keyEquivalent:@"f"];
    fullScreen.keyEquivalentModifierMask = NSEventModifierFlagControl | NSEventModifierFlagCommand;
    [menu addItem:viewItem];
    NSApp.mainMenu = menu;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self installMenu];
    NSRect frame = NSMakeRect(0, 0, 900, 600);
    _window = [[NSWindow alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
        | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    _window.title = @"Desk Tap Morse";
    _window.contentMinSize = NSMakeSize(520, 480);
    _window.collectionBehavior |= NSWindowCollectionBehaviorFullScreenPrimary;
    VibrationView *view = [[VibrationView alloc] initWithFrame:frame];
    _window.contentView = view;
    [_window makeFirstResponder:view];
    [_window center];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activate];

    _accelerometer = [Accelerometer new];
    __weak VibrationView *weakView = view;
    view.sensorError = [_accelerometer startWithHandler:^(double x, double y, double z) {
        [weakView receiveX:x y:y z:z];
    }];
    if (view.sensorError) fprintf(stderr, "%s\n", view.sensorError.UTF8String);
    _timer = [NSTimer timerWithTimeInterval:1.0 / 30 repeats:YES block:^(NSTimer *timer) {
        [weakView advance];
    }];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender { return YES; }
- (void)applicationWillTerminate:(NSNotification *)notification {
    [_timer invalidate];
    _accelerometer = nil;
}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        AppDelegate *delegate = [AppDelegate new];
        app.delegate = delegate;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        [app run];
    }
    return 0;
}
