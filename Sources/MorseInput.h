#import <Foundation/Foundation.h>

@interface MorseInput : NSObject
@property (nonatomic, readonly) NSString *text;
@property (nonatomic, readonly) NSString *symbols;
@property (nonatomic, readonly) NSString *candidate;
@property (nonatomic, readonly) BOOL pendingDot;
@property (nonatomic, readonly) BOOL pendingBackspace;
@property (nonatomic, readonly) NSUInteger tapCount;
@property (nonatomic) BOOL automaticSpacing;

- (void)tapAt:(NSTimeInterval)time;
- (void)advanceTo:(NSTimeInterval)time;
- (void)finishLetter;
- (void)insertSpace;
- (void)undo;
- (void)clear;
@end

// A trigger needs a sharp rise from quiet or above the fading vibration.
typedef struct {
    double background;
    double onsetFloor;
    double ringFloor;
    double impactPeak;
    NSTimeInterval lastSample;
    NSTimeInterval lastTap;
    NSTimeInterval quietSince;
    BOOL armed;
} TapDetector;

double TapThreshold(TapDetector detector, double sensitivity);
BOOL ObserveVibration(TapDetector *detector, double magnitude, double sensitivity, NSTimeInterval time);
