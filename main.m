#import <AppKit/AppKit.h>
#import <UserNotifications/UserNotifications.h>
#import <limits.h>
#import <math.h>
#import "PomodoroTimer.h"

static NSString *const TimerCompletionCategory = @"timer-completion";
static NSString *const ContinueTimerAction = @"continue-timer";
static NSString *const CancelTimerAction = @"cancel-timer";

static void MigrateLegacyTimerPreferences(NSUserDefaults *defaults) {
    NSString *migrationKey = @"DidMigrateLegacyTimerPreferences";
    if ([defaults boolForKey:migrationKey]) return;

    NSDictionary *legacy = [defaults persistentDomainForName:@"local.yami.pomodoro"];
    for (NSString *key in @[@"Durations", @"Session"]) {
        if (![defaults objectForKey:key] && legacy[key]) {
            [defaults setObject:legacy[key] forKey:key];
        }
    }
    [defaults setBool:YES forKey:migrationKey];
}

static NSString *CountdownText(NSTimeInterval remaining) {
    long long seconds = (long long)ceil(remaining);
    if (seconds >= 3600) {
        return [NSString stringWithFormat:@"%lld:%02lld:%02lld",
                seconds / 3600, (seconds / 60) % 60, seconds % 60];
    }
    return [NSString stringWithFormat:@"%02lld:%02lld", seconds / 60, seconds % 60];
}

static NSInteger ReadMinutes(NSTextField *field) {
    NSString *input = [field.stringValue stringByTrimmingCharactersInSet:
                       NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSScanner *scanner = [NSScanner scannerWithString:input];
    long long minutes = 0;
    if (![scanner scanLongLong:&minutes] || !scanner.isAtEnd || minutes <= 0 || minutes > INT_MAX) {
        return 0;
    }
    return (NSInteger)minutes;
}

static NSStackView *Stack(NSArray<NSView *> *views, NSUserInterfaceLayoutOrientation orientation) {
    NSStackView *stack = [NSStackView stackViewWithViews:views];
    stack.orientation = orientation;
    stack.alignment = orientation == NSUserInterfaceLayoutOrientationVertical
        ? NSLayoutAttributeCenterX : NSLayoutAttributeCenterY;
    stack.spacing = 8;
    stack.detachesHiddenViews = YES;
    return stack;
}

@interface AppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate>
@property(nonatomic, strong) PomodoroTimer *timer;
@property(nonatomic, strong) UNUserNotificationCenter *notifications;
@property(nonatomic, strong) NSMutableArray<dispatch_block_t> *pendingNotificationActions;
@property(nonatomic, copy) dispatch_block_t notificationActionCompletion;
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NSTimer *displayTimer;
@property(nonatomic, strong) NSStackView *idlePanel;
@property(nonatomic, strong) NSStackView *timerPanel;
@property(nonatomic, strong) NSStackView *settingsPanel;
@property(nonatomic, strong) NSStackView *notificationPanel;
@property(nonatomic, strong) NSButton *focusButton;
@property(nonatomic, strong) NSButton *breakButton;
@property(nonatomic, strong) NSButton *pauseButton;
@property(nonatomic, strong) NSButton *skipButton;
@property(nonatomic, strong) NSButton *cancelButton;
@property(nonatomic, strong) NSButton *settingsButton;
@property(nonatomic, strong) NSButton *notificationButton;
@property(nonatomic, strong) NSTextField *phaseLabel;
@property(nonatomic, strong) NSTextField *countdownLabel;
@property(nonatomic, strong) NSTextField *focusField;
@property(nonatomic, strong) NSTextField *breakField;
@property(nonatomic, strong) NSTextField *settingsMessage;
@property(nonatomic, strong) NSTextField *notificationMessage;
@property(nonatomic) BOOL editingSettings;
@property(nonatomic) BOOL notificationWorkInProgress;
@property(nonatomic) BOOL notificationsDisabled;
@property(nonatomic) BOOL notificationFailed;
@property(nonatomic) BOOL finishedLaunching;
@property(nonatomic) BOOL startupWindowRequested;
@property(nonatomic) BOOL launchedFromNotification;
@property(nonatomic) BOOL closingWindow;
@property(nonatomic) BOOL terminationPending;
@end

@implementation AppDelegate

- (void)applicationWillFinishLaunching:(NSNotification *)notification {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    MigrateLegacyTimerPreferences(defaults);
    self.timer = [[PomodoroTimer alloc] initWithDefaults:defaults];
    self.notifications = UNUserNotificationCenter.currentNotificationCenter;
    self.notifications.delegate = self;
    self.pendingNotificationActions = [NSMutableArray array];

    UNNotificationAction *continueAction = [UNNotificationAction actionWithIdentifier:ContinueTimerAction
                                                                                title:@"继续计时" options:0];
    UNNotificationAction *cancelAction = [UNNotificationAction actionWithIdentifier:CancelTimerAction
                                                                              title:@"取消计时" options:0];
    UNNotificationCategory *category = [UNNotificationCategory categoryWithIdentifier:TimerCompletionCategory
                                                                             actions:@[continueAction, cancelAction]
                                                                   intentIdentifiers:@[] options:0];
    [self.notifications setNotificationCategories:[NSSet setWithObject:category]];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.finishedLaunching = YES;
    if (notification.userInfo[NSApplicationLaunchUserNotificationKey]) {
        self.launchedFromNotification = YES;
    }
    if (self.startupWindowRequested && !self.launchedFromNotification) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self.window && !self.launchedFromNotification) [self openTimerWindow];
        });
    }
}

- (BOOL)applicationOpenUntitledFile:(NSApplication *)application {
    if (!self.finishedLaunching) {
        self.startupWindowRequested = YES;
    } else if (!self.launchedFromNotification) {
        [self openTimerWindow];
    }
    return YES;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)application hasVisibleWindows:(BOOL)visible {
    [self openTimerWindow];
    return NO;
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    if (self.window.isVisible && !self.closingWindow) {
        [self syncNotificationsRemoving:nil requestPermission:NO];
    }
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)application {
    if (!self.notificationWorkInProgress) return NSTerminateNow;
    self.terminationPending = YES;
    return NSTerminateLater;
}

- (void)windowWillClose:(NSNotification *)notification {
    self.closingWindow = YES;
    [self.displayTimer invalidate];
    self.displayTimer = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self quitAfterClosingIfReady];
    });
}

- (void)quitAfterClosingIfReady {
    if (self.closingWindow && !self.notificationWorkInProgress && !self.terminationPending) {
        [NSApp terminate:nil];
    }
}

- (NSButton *)button:(NSString *)title action:(SEL)action {
    return [NSButton buttonWithTitle:title target:self action:action];
}

- (NSStackView *)minutesRow:(NSString *)title field:(NSTextField *)field {
    NSTextField *label = [NSTextField labelWithString:title];
    field.accessibilityLabel = title;
    [field.widthAnchor constraintEqualToConstant:70].active = YES;
    return Stack(@[label, field, [NSTextField labelWithString:@"分钟"]],
                 NSUserInterfaceLayoutOrientationHorizontal);
}

- (void)makeWindow {
    self.focusButton = [self button:@"专注" action:@selector(start:)];
    self.focusButton.tag = PomodoroPhaseFocus;
    self.breakButton = [self button:@"休息" action:@selector(start:)];
    self.breakButton.tag = PomodoroPhaseBreak;
    self.idlePanel = Stack(@[self.focusButton, self.breakButton], NSUserInterfaceLayoutOrientationVertical);
    [self.focusButton.widthAnchor constraintEqualToConstant:180].active = YES;
    [self.breakButton.widthAnchor constraintEqualToAnchor:self.focusButton.widthAnchor].active = YES;

    self.phaseLabel = [NSTextField labelWithString:@""];
    self.phaseLabel.font = [NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
    self.countdownLabel = [NSTextField labelWithString:@""];
    self.countdownLabel.font = [NSFont monospacedDigitSystemFontOfSize:40 weight:NSFontWeightMedium];
    self.countdownLabel.alignment = NSTextAlignmentCenter;
    self.countdownLabel.lineBreakMode = NSLineBreakByClipping;
    self.countdownLabel.cell.scrollable = YES;
    [self.countdownLabel.widthAnchor constraintLessThanOrEqualToConstant:310].active = YES;
    self.pauseButton = [self button:@"暂停" action:@selector(togglePause:)];
    self.skipButton = [self button:@"跳到休息" action:@selector(skip:)];
    self.cancelButton = [self button:@"取消" action:@selector(cancel:)];
    NSStackView *actions = Stack(@[self.pauseButton, self.skipButton, self.cancelButton],
                                NSUserInterfaceLayoutOrientationHorizontal);
    self.timerPanel = Stack(@[self.phaseLabel, self.countdownLabel, actions],
                            NSUserInterfaceLayoutOrientationVertical);

    self.settingsButton = [self button:@"设置…" action:@selector(openSettings:)];
    self.settingsButton.bezelStyle = NSBezelStyleInline;
    self.focusField = [NSTextField textFieldWithString:@""];
    self.breakField = [NSTextField textFieldWithString:@""];
    self.settingsMessage = [NSTextField labelWithString:@"请输入大于 0 的整数分钟。"];
    self.settingsMessage.textColor = NSColor.systemRedColor;
    NSButton *save = [self button:@"保存" action:@selector(saveSettings:)];
    save.keyEquivalent = @"\r";
    NSButton *back = [self button:@"返回" action:@selector(closeSettings:)];
    back.keyEquivalent = @"\033";
    NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    NSTextField *versionLabel = [NSTextField labelWithString:[NSString stringWithFormat:@"版本 %@", version]];
    versionLabel.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    versionLabel.textColor = NSColor.secondaryLabelColor;
    self.settingsPanel = Stack(@[[self minutesRow:@"专注" field:self.focusField],
                                [self minutesRow:@"休息" field:self.breakField],
                                self.settingsMessage,
                                Stack(@[back, save], NSUserInterfaceLayoutOrientationHorizontal),
                                versionLabel],
                               NSUserInterfaceLayoutOrientationVertical);

    self.notificationMessage = [NSTextField labelWithString:@""];
    self.notificationMessage.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    self.notificationMessage.textColor = NSColor.secondaryLabelColor;
    self.notificationButton = [self button:@"" action:@selector(notificationAction:)];
    self.notificationButton.bezelStyle = NSBezelStyleInline;
    self.notificationPanel = Stack(@[self.notificationMessage, self.notificationButton],
                                    NSUserInterfaceLayoutOrientationHorizontal);

    NSStackView *content = Stack(@[self.idlePanel, self.timerPanel, self.settingsPanel,
                                  self.settingsButton, self.notificationPanel],
                                 NSUserInterfaceLayoutOrientationVertical);
    content.spacing = 13;
    content.translatesAutoresizingMaskIntoConstraints = NO;

    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 350, 235)
                                               styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                 backing:NSBackingStoreBuffered
                                                   defer:NO];
    NSString *appName = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDisplayName"];
    self.window.title = appName;
    self.window.delegate = self;
    self.window.releasedWhenClosed = NO;
    self.window.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace;
    NSView *container = self.window.contentView;
    [container addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.centerXAnchor constraintEqualToAnchor:container.centerXAnchor],
        [content.centerYAnchor constraintEqualToAnchor:container.centerYAnchor],
        [content.leadingAnchor constraintGreaterThanOrEqualToAnchor:container.leadingAnchor constant:16],
        [content.trailingAnchor constraintLessThanOrEqualToAnchor:container.trailingAnchor constant:-16],
    ]];
    self.focusField.nextKeyView = self.breakField;
    self.breakField.nextKeyView = save;
    self.window.autorecalculatesKeyViewLoop = YES;
    [self.window center];

    NSMenu *mainMenu = [[NSMenu alloc] initWithTitle:@""];
    NSMenuItem *appMenuItem = [[NSMenuItem alloc] init];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:appName];
    [appMenu addItemWithTitle:@"关闭窗口" action:@selector(performClose:) keyEquivalent:@"w"];
    [appMenu addItemWithTitle:[NSString stringWithFormat:@"退出 %@", appName]
                      action:@selector(terminate:) keyEquivalent:@"q"];
    appMenuItem.submenu = appMenu;
    [mainMenu addItem:appMenuItem];
    NSApp.mainMenu = mainMenu;
}

- (void)openTimerWindow {
    if (self.terminationPending) return;
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    if (!self.window) [self makeWindow];
    self.closingWindow = NO;
    BOOL running = !self.timer.isPaused && [self.timer remainingAtDate:NSDate.date] > 0;
    [self syncNotificationsRemoving:nil requestPermission:running];
    [self render];
    if (NSApp.isHidden) [NSApp unhide:nil];
    if (!NSApp.isActive) {
        if (@available(macOS 14.0, *)) {
            [NSApp activate];
        } else {
            [NSApp activateIgnoringOtherApps:YES];
        }
    }
    [self.window makeKeyAndOrderFront:nil];
    if (!NSApp.isActive) [self.window orderFrontRegardless];
}

- (void)render {
    NSTimeInterval remaining = [self.timer remainingAtDate:NSDate.date];
    BOOL active = remaining > 0;
    BOOL paused = self.timer.isPaused;
    self.idlePanel.hidden = self.editingSettings || active;
    self.timerPanel.hidden = self.editingSettings || !active;
    self.settingsPanel.hidden = !self.editingSettings;
    self.settingsButton.hidden = self.editingSettings;
    self.focusButton.title = [NSString stringWithFormat:@"专注 · %ld 分钟", (long)self.timer.focusMinutes];
    self.breakButton.title = [NSString stringWithFormat:@"休息 · %ld 分钟", (long)self.timer.breakMinutes];
    self.focusButton.keyEquivalent = self.idlePanel.isHidden ? @"" : @"\r";
    NSString *phase = PomodoroPhaseName(self.timer.phase);
    self.phaseLabel.stringValue = paused ? [phase stringByAppendingString:@" · 已暂停"] : phase;
    self.countdownLabel.stringValue = CountdownText(remaining);
    self.pauseButton.title = paused ? @"继续" : @"暂停";
    self.skipButton.title = self.timer.phase == PomodoroPhaseFocus ? @"跳到休息" : @"跳到专注";
    for (NSButton *button in @[self.focusButton, self.breakButton, self.pauseButton,
                                self.skipButton, self.cancelButton]) {
        button.enabled = !self.notificationWorkInProgress;
    }

    self.notificationPanel.hidden = self.editingSettings || (!self.notificationsDisabled && !self.notificationFailed);
    self.notificationMessage.stringValue = self.notificationsDisabled ? @"通知未开启" : @"未能安排通知";
    self.notificationButton.title = self.notificationsDisabled ? @"打开系统设置" : @"重试";
    self.notificationButton.enabled = !self.notificationWorkInProgress;

    if (active && !paused && !self.editingSettings && !self.displayTimer) {
        __weak AppDelegate *weakSelf = self;
        self.displayTimer = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *tick) {
            [weakSelf updateCountdown];
        }];
        self.displayTimer.tolerance = 0.05;
        [NSRunLoop.mainRunLoop addTimer:self.displayTimer forMode:NSRunLoopCommonModes];
    } else if (!active || paused || self.editingSettings) {
        [self.displayTimer invalidate];
        self.displayTimer = nil;
    }
}

- (void)updateCountdown {
    NSTimeInterval remaining = [self.timer remainingAtDate:NSDate.date];
    if (remaining <= 0) {
        [self render];
        return;
    }
    NSString *text = CountdownText(remaining);
    if (![self.countdownLabel.stringValue isEqualToString:text]) self.countdownLabel.stringValue = text;
}

- (void)start:(NSButton *)sender {
    if ([self.timer startPhase:sender.tag atDate:NSDate.date]) {
        [self syncNotificationsRemoving:nil requestPermission:YES];
    }
}

- (void)togglePause:(id)sender {
    NSDate *now = NSDate.date;
    if (self.timer.isPaused) {
        [self.timer resumeAtDate:now];
        [self syncNotificationsRemoving:nil requestPermission:YES];
    } else {
        NSString *identifier = [self.timer pauseAtDate:now];
        [self syncNotificationsRemoving:identifier requestPermission:NO];
    }
}

- (void)skip:(id)sender {
    NSString *identifier = [self.timer skipAtDate:NSDate.date];
    [self syncNotificationsRemoving:identifier requestPermission:YES];
}

- (void)cancel:(id)sender {
    NSDate *now = NSDate.date;
    if ([self.timer remainingAtDate:now] > 0) {
        NSString *identifier = [self.timer cancel];
        [self syncNotificationsRemoving:identifier requestPermission:NO];
    } else {
        [self render];
    }
}

- (void)openSettings:(id)sender {
    self.focusField.integerValue = self.timer.focusMinutes;
    self.breakField.integerValue = self.timer.breakMinutes;
    self.settingsMessage.hidden = YES;
    self.editingSettings = YES;
    [self render];
    [self.window makeFirstResponder:self.focusField];
}

- (void)closeSettings:(id)sender {
    self.editingSettings = NO;
    [self render];
}

- (void)saveSettings:(id)sender {
    [self.window makeFirstResponder:nil];
    NSInteger focus = ReadMinutes(self.focusField);
    NSInteger rest = ReadMinutes(self.breakField);
    if (!focus || !rest) {
        self.settingsMessage.hidden = NO;
        [self.window makeFirstResponder:focus ? self.breakField : self.focusField];
        return;
    }
    [self.timer saveFocusMinutes:focus breakMinutes:rest];
    [self closeSettings:nil];
}

- (void)notificationAction:(id)sender {
    if (self.notificationsDisabled) {
        NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.Notifications-Settings.extension"];
        if (![NSWorkspace.sharedWorkspace openURL:url]) {
            [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:
                                                  @"/System/Applications/System Settings.app"]];
        }
    } else {
        [self syncNotificationsRemoving:nil requestPermission:YES];
    }
}

- (void)syncNotificationsRemoving:(NSString *)oldIdentifier requestPermission:(BOOL)requestPermission {
    if (self.notificationWorkInProgress) return;
    self.notificationWorkInProgress = YES;
    if (self.window.isVisible) [self render];
    if (oldIdentifier) {
        [self.notifications removePendingNotificationRequestsWithIdentifiers:@[oldIdentifier]];
    }
    [self readNotificationSettingsRequestingPermission:requestPermission];
}

- (void)readNotificationSettingsRequestingPermission:(BOOL)requestPermission {
    [self.notifications getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (requestPermission && settings.authorizationStatus == UNAuthorizationStatusNotDetermined) {
                [self.notifications requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
                                                   completionHandler:^(BOOL granted, NSError *error) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (error) {
                            [self finishNotificationWorkWithError:error];
                        } else {
                            [self readNotificationSettingsRequestingPermission:NO];
                        }
                    });
                }];
                return;
            }
            BOOL authorized = settings.authorizationStatus == UNAuthorizationStatusAuthorized ||
                              settings.authorizationStatus == UNAuthorizationStatusProvisional;
            self.notificationsDisabled = settings.authorizationStatus == UNAuthorizationStatusDenied ||
                (authorized && settings.alertSetting == UNNotificationSettingDisabled &&
                 settings.notificationCenterSetting == UNNotificationSettingDisabled);
            [self ensureNotificationIfAuthorized:authorized && !self.notificationsDisabled];
        });
    }];
}

- (void)ensureNotificationIfAuthorized:(BOOL)authorized {
    NSString *identifier = self.timer.notificationIdentifier;
    if (!authorized || !identifier || [self.timer remainingAtDate:NSDate.date] <= 0) {
        [self finishNotificationWorkWithError:nil];
        return;
    }
    [self.notifications getPendingNotificationRequestsWithCompletionHandler:^(NSArray<UNNotificationRequest *> *pending) {
        dispatch_async(dispatch_get_main_queue(), ^{
            for (UNNotificationRequest *request in pending) {
                if ([request.identifier isEqualToString:identifier] &&
                    [request.content.categoryIdentifier isEqualToString:TimerCompletionCategory] &&
                    request.content.attachments.count == 0) {
                    [self finishNotificationWorkWithError:nil];
                    return;
                }
            }
            NSTimeInterval remaining = [self.timer remainingAtDate:NSDate.date];
            if (remaining <= 0) {
                [self finishNotificationWorkWithError:nil];
                return;
            }
            UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
            content.title = [PomodoroPhaseName(self.timer.phase) stringByAppendingString:@"结束"];
            content.body = self.timer.phase == PomodoroPhaseFocus ? @"下一段：休息" : @"下一段：专注";
            content.categoryIdentifier = TimerCompletionCategory;
            content.sound = UNNotificationSound.defaultSound;
            UNTimeIntervalNotificationTrigger *trigger =
                [UNTimeIntervalNotificationTrigger triggerWithTimeInterval:remaining repeats:NO];
            UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:identifier
                                                                                  content:content trigger:trigger];
            __weak AppDelegate *weakSelf = self;
            [self.notifications addNotificationRequest:request withCompletionHandler:^(NSError *error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [weakSelf finishNotificationWorkWithError:error];
                });
            }];
        });
    }];
}

- (void)finishNotificationWorkWithError:(NSError *)error {
    self.notificationFailed = error != nil;
    if (error) NSLog(@"Unable to update Pomodoro notification: %@", error);
    self.notificationWorkInProgress = NO;
    dispatch_block_t completion = self.notificationActionCompletion;
    self.notificationActionCompletion = nil;
    if (completion) completion();
    [self finishNotificationActionOrRefreshWindow];
}

- (void)finishNotificationActionOrRefreshWindow {
    if (self.notificationWorkInProgress) return;
    if (self.pendingNotificationActions.count > 0) {
        dispatch_block_t action = self.pendingNotificationActions.firstObject;
        [self.pendingNotificationActions removeObjectAtIndex:0];
        action();
    } else if (self.terminationPending) {
        [NSApp replyToApplicationShouldTerminate:YES];
    } else if (self.closingWindow) {
        [self quitAfterClosingIfReady];
    } else if (self.window.isVisible) {
        [self render];
    }
}

- (void)applyNotificationActionForIdentifier:(NSString *)identifier
                                    continue:(BOOL)continueTiming
                                  completion:(dispatch_block_t)completion {
    if (!self.window) self.closingWindow = YES;
    BOOL applied = [self.timer completePhaseForNotification:identifier
                                                   continue:continueTiming atDate:NSDate.date];
    [self.notifications removeDeliveredNotificationsWithIdentifiers:@[identifier]];
    if (applied) {
        self.notificationActionCompletion = completion;
        [self syncNotificationsRemoving:nil requestPermission:NO];
    } else {
        completion();
        [self finishNotificationActionOrRefreshWindow];
    }
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList |
                      UNNotificationPresentationOptionSound);
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
 didReceiveNotificationResponse:(UNNotificationResponse *)response
         withCompletionHandler:(void (^)(void))completionHandler {
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([response.actionIdentifier isEqualToString:UNNotificationDefaultActionIdentifier]) {
            [self openTimerWindow];
            completionHandler();
            return;
        }
        BOOL continueTiming = [response.actionIdentifier isEqualToString:ContinueTimerAction];
        if (!continueTiming && ![response.actionIdentifier isEqualToString:CancelTimerAction]) {
            completionHandler();
            return;
        }
        if (!self.window) self.launchedFromNotification = YES;
        NSString *identifier = response.notification.request.identifier;
        __weak AppDelegate *weakSelf = self;
        [self.pendingNotificationActions addObject:^{
            [weakSelf applyNotificationActionForIdentifier:identifier
                                                  continue:continueTiming completion:completionHandler];
        }];
        [self finishNotificationActionOrRefreshWindow];
    });
}

@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        __attribute__((objc_precise_lifetime)) AppDelegate *delegate = [[AppDelegate alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
