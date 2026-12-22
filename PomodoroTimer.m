#import "PomodoroTimer.h"

static NSString *const DurationsKey = @"Durations";
static NSString *const SessionKey = @"Session";

NSString *PomodoroPhaseName(PomodoroPhase phase) {
    return phase == PomodoroPhaseFocus ? @"专注" : @"休息";
}

@interface PomodoroTimer ()
@property(nonatomic, strong) NSUserDefaults *defaults;
@property(nonatomic, readwrite) NSInteger focusMinutes;
@property(nonatomic, readwrite) NSInteger breakMinutes;
@property(nonatomic, readwrite) PomodoroPhase phase;
@property(nonatomic, copy) NSDate *deadline;
@property(nonatomic) NSTimeInterval pausedSeconds;
@property(nonatomic, readwrite, copy) NSString *notificationIdentifier;
@end

@implementation PomodoroTimer

- (instancetype)initWithDefaults:(NSUserDefaults *)defaults {
    self = [super init];
    if (self) {
        _defaults = defaults;
        NSDictionary *durations = [defaults dictionaryForKey:DurationsKey];
        _focusMinutes = [durations[@"focus"] integerValue];
        _breakMinutes = [durations[@"break"] integerValue];
        if (_focusMinutes <= 0) _focusMinutes = 25;
        if (_breakMinutes <= 0) _breakMinutes = 5;

        NSDictionary *session = [defaults dictionaryForKey:SessionKey];
        _phase = [session[@"phase"] integerValue];
        _deadline = session[@"deadline"];
        _pausedSeconds = [session[@"pausedSeconds"] doubleValue];
        _notificationIdentifier = session[@"notificationIdentifier"];
    }
    return self;
}

- (void)saveFocusMinutes:(NSInteger)focusMinutes breakMinutes:(NSInteger)breakMinutes {
    self.focusMinutes = focusMinutes;
    self.breakMinutes = breakMinutes;
    [self.defaults setObject:@{@"focus": @(focusMinutes), @"break": @(breakMinutes)}
                      forKey:DurationsKey];
}

- (BOOL)isPaused {
    return self.pausedSeconds > 0;
}

- (NSTimeInterval)remainingAtDate:(NSDate *)now {
    if (self.isPaused) return self.pausedSeconds;
    return MAX(0, [self.deadline timeIntervalSinceDate:now]);
}

- (void)persistSession {
    if (self.isPaused) {
        [self.defaults setObject:@{@"phase": @(self.phase), @"pausedSeconds": @(self.pausedSeconds)}
                          forKey:SessionKey];
    } else if (self.deadline) {
        [self.defaults setObject:@{@"phase": @(self.phase), @"deadline": self.deadline,
                                   @"notificationIdentifier": self.notificationIdentifier}
                          forKey:SessionKey];
    } else {
        [self.defaults removeObjectForKey:SessionKey];
    }
}

- (void)runPhase:(PomodoroPhase)phase forSeconds:(NSTimeInterval)seconds fromDate:(NSDate *)now {
    self.phase = phase;
    self.pausedSeconds = 0;
    self.deadline = [now dateByAddingTimeInterval:seconds];
    self.notificationIdentifier = NSUUID.UUID.UUIDString;
    [self persistSession];
}

- (BOOL)startPhase:(PomodoroPhase)phase atDate:(NSDate *)now {
    if ([self remainingAtDate:now] > 0) return NO;
    [self runConfiguredPhase:phase atDate:now];
    return YES;
}

- (void)runConfiguredPhase:(PomodoroPhase)phase atDate:(NSDate *)now {
    NSInteger minutes = phase == PomodoroPhaseFocus ? self.focusMinutes : self.breakMinutes;
    [self runPhase:phase forSeconds:minutes * 60.0 fromDate:now];
}

- (void)startNextPhaseAtDate:(NSDate *)now {
    PomodoroPhase next = self.phase == PomodoroPhaseFocus ? PomodoroPhaseBreak : PomodoroPhaseFocus;
    [self runConfiguredPhase:next atDate:now];
}

- (NSString *)pauseAtDate:(NSDate *)now {
    NSTimeInterval remaining = [self remainingAtDate:now];
    if (remaining <= 0 || self.isPaused) return nil;
    NSString *identifier = self.notificationIdentifier;
    self.pausedSeconds = remaining;
    self.deadline = nil;
    self.notificationIdentifier = nil;
    [self persistSession];
    return identifier;
}

- (BOOL)resumeAtDate:(NSDate *)now {
    if (!self.isPaused) return NO;
    [self runPhase:self.phase forSeconds:self.pausedSeconds fromDate:now];
    return YES;
}

- (NSString *)skipAtDate:(NSDate *)now {
    if ([self remainingAtDate:now] <= 0) return nil;
    NSString *identifier = self.notificationIdentifier;
    [self startNextPhaseAtDate:now];
    return identifier;
}

- (NSString *)cancel {
    NSString *identifier = self.notificationIdentifier;
    self.pausedSeconds = 0;
    self.deadline = nil;
    self.notificationIdentifier = nil;
    [self persistSession];
    return identifier;
}

- (BOOL)completePhaseForNotification:(NSString *)identifier
                            continue:(BOOL)continueTiming
                              atDate:(NSDate *)now {
    if (![self.notificationIdentifier isEqualToString:identifier]) return NO;
    if (continueTiming) {
        [self startNextPhaseAtDate:now];
    } else {
        [self cancel];
    }
    return YES;
}

@end
