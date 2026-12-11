#import "MorseInput.h"
#import <math.h>

// Letters and digits use ITU-R M.1677-1. The input gesture maps one desk tap
// to a dot and two quick taps to a dash, since a desk impact has no hold time.
static const NSTimeInterval DoubleTapGap = 0.45;
static const NSTimeInterval LetterGap = 2.40;
static const NSTimeInterval WordGap = 4.70;
static NSString *const ErrorSignal = @"........";

static NSString *DecodeSymbols(NSString *symbols) {
    static NSDictionary<NSString *, NSString *> *characters;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        characters = @{
            @".-": @"A", @"-...": @"B", @"-.-.": @"C", @"-..": @"D", @".": @"E",
            @"..-.": @"F", @"--.": @"G", @"....": @"H", @"..": @"I", @".---": @"J",
            @"-.-": @"K", @".-..": @"L", @"--": @"M", @"-.": @"N", @"---": @"O",
            @".--.": @"P", @"--.-": @"Q", @".-.": @"R", @"...": @"S", @"-": @"T",
            @"..-": @"U", @"...-": @"V", @".--": @"W", @"-..-": @"X", @"-.--": @"Y",
            @"--..": @"Z", @"-----": @"0", @".----": @"1", @"..---": @"2",
            @"...--": @"3", @"....-": @"4", @".....": @"5", @"-....": @"6",
            @"--...": @"7", @"---..": @"8", @"----.": @"9", @".-.-.-": @"."
        };
    });
    return characters[symbols];
}

@implementation MorseInput {
    NSMutableString *_text;
    NSMutableString *_symbols;
    BOOL _startsWord;
    BOOL _pendingDot;
    NSTimeInterval _lastTap;
    NSUInteger _tapCount;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _text = [NSMutableString string];
        _symbols = [NSMutableString string];
        _automaticSpacing = YES;
    }
    return self;
}

- (NSString *)text { return _text; }
- (NSString *)symbols { return _symbols; }
- (NSString *)candidate { return !_pendingDot && _symbols.length ? DecodeSymbols(_symbols) : nil; }
- (BOOL)pendingDot { return _pendingDot; }
- (BOOL)pendingBackspace { return !_pendingDot && [_symbols isEqualToString:ErrorSignal]; }
- (NSUInteger)tapCount { return _tapCount; }

- (void)tapAt:(NSTimeInterval)time {
    [self advanceTo:time];
    if (!_pendingDot && !_symbols.length) {
        _startsWord = self.automaticSpacing && _text.length && _lastTap && time - _lastTap >= WordGap;
    }
    if (_pendingDot) {
        [_symbols appendString:@"-"];
        _pendingDot = NO;
    } else {
        _pendingDot = YES;
    }
    _lastTap = time;
    _tapCount++;
}

- (void)advanceTo:(NSTimeInterval)time {
    if (!_lastTap) return;
    NSTimeInterval gap = time - _lastTap;
    if (_pendingDot && gap >= DoubleTapGap) {
        [_symbols appendString:@"."];
        _pendingDot = NO;
    }
    if (self.automaticSpacing && _symbols.length && gap >= LetterGap) [self finishLetter];
}

- (void)finishLetter {
    if (_pendingDot) {
        [_symbols appendString:@"."];
        _pendingDot = NO;
    }
    if (!_symbols.length) return;
    if (self.pendingBackspace) {
        [self deleteLastCharacter];
    } else {
        if (_startsWord && _text.length && ![_text hasSuffix:@" "]) [_text appendString:@" "];
        [_text appendString:DecodeSymbols(_symbols) ?: @"?"];
    }
    [_symbols setString:@""];
    _startsWord = NO;
}

- (void)insertSpace {
    [self finishLetter];
    if (_text.length && ![_text hasSuffix:@" "]) [_text appendString:@" "];
}

- (void)deleteLastCharacter {
    if (_text.length) [_text deleteCharactersInRange:NSMakeRange(_text.length - 1, 1)];
}

- (void)undo {
    if (_pendingDot) {
        _pendingDot = NO;
    } else if (_symbols.length) {
        [_symbols deleteCharactersInRange:NSMakeRange(_symbols.length - 1, 1)];
    } else {
        [self deleteLastCharacter];
    }
}

- (void)clear {
    [_text setString:@""];
    [_symbols setString:@""];
    _pendingDot = NO;
    _startsWord = NO;
    _lastTap = 0;
    _tapCount = 0;
}
@end

double TapThreshold(TapDetector detector, double sensitivity) {
    return fmax(sensitivity, 3.8 * detector.background);
}

BOOL ObserveVibration(TapDetector *detector, double magnitude, double sensitivity, NSTimeInterval time) {
    double threshold = TapThreshold(*detector, sensitivity);
    if (!detector->lastSample) detector->onsetFloor = magnitude;
    double rise = magnitude - detector->onsetFloor;
    double weight = fmin(1, (time - detector->lastSample) / 0.018);
    detector->onsetFloor += rise < 0 ? rise : weight * rise;
    detector->lastSample = time;
    NSTimeInterval sinceTap = time - detector->lastTap;
    if (detector->lastTap && sinceTap < 0.09) {
        detector->impactPeak = fmax(detector->impactPeak, magnitude);
    }
    double residual = detector->impactPeak * 0.8 * exp(-sinceTap / 0.27);
    double impactThreshold = fmax(threshold, residual);
    if (magnitude < threshold * 0.62) {
        detector->background += 0.006 * (magnitude - detector->background);
        if (!detector->quietSince) detector->quietSince = time;
        if (time - detector->quietSince >= 0.010) detector->armed = YES;
    } else {
        detector->quietSince = 0;
    }
    // Track the trough after a hit. A second sharp impact can rise above it
    // before the surface has returned all the way to its idle noise level.
    if (sinceTap >= 0.08) detector->ringFloor = fmin(detector->ringFloor, magnitude);
    BOOL fromQuiet = detector->armed
        && magnitude >= impactThreshold && rise >= impactThreshold * 0.45;
    BOOL overRinging = detector->lastTap && !detector->armed
        && magnitude >= fmax(1.4 * impactThreshold, 1.65 * detector->ringFloor)
        && rise >= fmax(0.65 * impactThreshold, 0.45 * detector->ringFloor);
    if (sinceTap < 0.17 || (!fromQuiet && !overRinging)) return NO;

    detector->armed = NO;
    detector->quietSince = 0;
    detector->ringFloor = magnitude;
    detector->impactPeak = magnitude;
    detector->lastTap = time;
    return YES;
}
