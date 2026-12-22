#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, PomodoroPhase) {
    PomodoroPhaseFocus,
    PomodoroPhaseBreak,
};

NSString *PomodoroPhaseName(PomodoroPhase phase);

@interface PomodoroTimer : NSObject

@property(nonatomic, readonly) NSInteger focusMinutes;
@property(nonatomic, readonly) NSInteger breakMinutes;
@property(nonatomic, readonly) PomodoroPhase phase;
@property(nonatomic, readonly, getter=isPaused) BOOL paused;
@property(nonatomic, readonly, copy) NSString *notificationIdentifier;

- (instancetype)initWithDefaults:(NSUserDefaults *)defaults;
- (void)saveFocusMinutes:(NSInteger)focusMinutes breakMinutes:(NSInteger)breakMinutes;
- (NSTimeInterval)remainingAtDate:(NSDate *)now;
- (BOOL)startPhase:(PomodoroPhase)phase atDate:(NSDate *)now;
- (NSString *)pauseAtDate:(NSDate *)now;
- (BOOL)resumeAtDate:(NSDate *)now;
- (NSString *)skipAtDate:(NSDate *)now;
- (NSString *)cancel;
- (BOOL)completePhaseForNotification:(NSString *)identifier
                            continue:(BOOL)continueTiming
                              atDate:(NSDate *)now;

@end
