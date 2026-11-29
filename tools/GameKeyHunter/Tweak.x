#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <substrate.h>
#import <sys/stat.h>
#import <unistd.h>
#import <string.h>
#import <stdarg.h>
#import <fcntl.h>
#import <errno.h>

#define GK_VERSION @"10.9.0-SyncPOSIX"
#define GK_PRIMARY_DIRECTORY @"/var/mobile/Media/GameKeyHunter"
#define GK_PRIMARY_LOG_FILE GK_PRIMARY_DIRECTORY @"/events.log"
#define GK_FALLBACK_DIRECTORY @"/var/mobile/Library/Caches/GameKeyHunter"
#define GK_FALLBACK_LOG_FILE GK_FALLBACK_DIRECTORY @"/events.log"
#define GK_MAX_SIZE (4 * 1024 * 1024)

static BOOL GKActive = NO;
static __thread BOOL GKInLogger = NO;
static NSString *GKLogDirectory = GK_PRIMARY_DIRECTORY;
static NSString *GKLogPath = GK_PRIMARY_LOG_FILE;

static void GKEnsureLogFile(void) {
    NSString *appCaches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    NSString *appDirectory = appCaches.length ? [appCaches stringByAppendingPathComponent:@"GameKeyHunter"] : nil;
    NSString *appLogPath = appDirectory.length ? [appDirectory stringByAppendingPathComponent:@"events.log"] : nil;
    NSMutableArray<NSDictionary *> *candidates = [NSMutableArray arrayWithObjects:
        @{ @"directory": GK_PRIMARY_DIRECTORY, @"file": GK_PRIMARY_LOG_FILE },
        @{ @"directory": GK_FALLBACK_DIRECTORY, @"file": GK_FALLBACK_LOG_FILE }, nil];
    if (appDirectory.length && appLogPath.length) {
        [candidates addObject:@{ @"directory": appDirectory, @"file": appLogPath }];
    }
    for (NSDictionary *candidate in candidates) {
        NSString *directory = candidate[@"directory"];
        NSString *file = candidate[@"file"];
        mkdir(directory.UTF8String, 0755);
        int fd = open(file.UTF8String, O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (fd >= 0) {
            close(fd);
            GKLogDirectory = directory;
            GKLogPath = file;
            return;
        }
    }
}

static void GKLog(NSString *category, NSString *format, ...) {
    if (GKInLogger) return;
    GKInLogger = YES;
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    if (message) {
        NSString *line = [NSString stringWithFormat:@"%@ | %@ | %@\n", category ?: @"UNKNOWN", GK_VERSION, message];
        const char *bytes = line.UTF8String;
        if (bytes) {
            int fd = open(GKLogPath.UTF8String, O_WRONLY | O_CREAT | O_APPEND, 0644);
            if (fd >= 0) {
                size_t remaining = strlen(bytes);
                while (remaining > 0) {
                    ssize_t written = write(fd, bytes, remaining);
                    if (written <= 0) break;
                    bytes += written;
                    remaining -= (size_t)written;
                }
                close(fd);
            }
        }
    }
    GKInLogger = NO;
}

#pragma mark - UI Helpers

static NSString *GKClassName(id object) {
    if (!object) return @"NULL";
    return NSStringFromClass([object class]);
}

%group GKInputMonitor
%hook UITextField
- (void)setText:(NSString *)text {
    NSString *extracted = (text.length > 0 && text.length < 100) ? text : @"[TOO_LONG_OR_EMPTY]";
    GKLog(@"INPUT", @"UITextField | Length=%lu | Text='%@'", (unsigned long)text.length, extracted);
    %orig;
}
%end
%hook UITextView
- (void)setText:(NSString *)text {
    NSString *extracted = (text.length > 0 && text.length < 100) ? text : @"[TOO_LONG_OR_EMPTY]";
    GKLog(@"INPUT", @"UITextView | Length=%lu | Text='%@'", (unsigned long)text.length, extracted);
    %orig;
}
%end
%end

%group GKActionMonitor
%hook UIControl
- (void)sendAction:(SEL)action to:(id)target forEvent:(UIEvent *)event {
    GKLog(@"ACTION", @"Action=%@ | Sender=%@ | Target=%@", NSStringFromSelector(action), GKClassName(self), GKClassName(target));
    %orig;
}
%end
%end

%group GKAlertMonitor
%hook UIAlertController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    NSString *msg = self.message ?: @"No Message";
    NSString *title = self.title ?: @"No Title";
    GKLog(@"ALERT", @"Title='%@' | Message='%@'", title, msg);
}
%end
%end

// NSString hook removed: global Foundation hooks can destabilize early app initialization.

// C-level strcmp hook removed: symbol scanning in the constructor can exceed the iOS launch watchdog.

%group GKRuntimeMonitor
%hook UIApplication
- (void)applicationDidBecomeActive:(UIApplication *)application {
    %orig;
    GKLog(@"LIFECYCLE", @"Application became active");
}
%end
%end

%ctor {
    @autoreleasepool {
        // Create the log synchronously before any hooks run.
        GKEnsureLogFile();
        GKLog(@"SYSTEM", @"GameKeyHunter %@ INITIALIZED", GK_VERSION);
        GKLog(@"SYSTEM", @"Process=%@ | PID=%d", NSProcessInfo.processInfo.processName, getpid());

        %init(GKInputMonitor);
        %init(GKActionMonitor);
        %init(GKAlertMonitor);
        %init(GKRuntimeMonitor);

        // Do not scan or hook C-level strcmp during process launch.
        // MSFindSymbol can block long enough to trigger iOS 0x8BADF00D.
        GKActive = YES;
    }
}
