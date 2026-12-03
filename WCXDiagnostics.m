#import "WCXDiagnostics.h"
#import "WCXConfig.h"
#import "WCXSettingsViewController.h"
#import <os/lock.h>
#import <os/log.h>
#import <unistd.h>

static const NSUInteger kWCXMaxMemoryEntries = 800;
static const NSUInteger kWCXMaxLineLength = 512;
static const NSUInteger kWCXMaxThrottleKeys = 256;
static const unsigned long long kWCXMaxSingleLogFileBytes = 2ULL * 1024ULL * 1024ULL; // 2 MB x 2 files max (~4 MB)

static os_unfair_lock kWCXDiagLock = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<NSString *> *kWCXDiagEvents = nil;
static NSMutableDictionary<NSString *, NSNumber *> *kWCXDiagLastLoggedAt = nil;
static NSMutableArray<NSString *> *kWCXDiagProviderOrder = nil;
static NSMutableDictionary<NSString *, WCXDiagSectionProviderBlock> *kWCXDiagProviders = nil;

static os_log_t WCXDiagOSLog(void) {
    static os_log_t logger = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        logger = os_log_create("com.solhk.wechatx", "diagnostics");
    });
    return logger;
}

static dispatch_queue_t WCXDiagIOQueue(void) {
    static dispatch_queue_t queue = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
        queue = dispatch_queue_create("com.solhk.wechatx.log.io", attr);
    });
    return queue;
}

static NSString *WCXDiagLogDirectory(void) {
    static NSString *dir = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
        NSString *base = caches.firstObject ?: NSTemporaryDirectory();
        dir = [[base stringByAppendingPathComponent:@"WeChatX"] stringByAppendingPathComponent:@"Logs"];
    });
    return dir;
}

static NSString *WCXDiagCurrentLogPath(void) {
    return [WCXDiagLogDirectory() stringByAppendingPathComponent:@"wechatx.log"];
}

static NSString *WCXDiagPreviousLogPath(void) {
    return [WCXDiagLogDirectory() stringByAppendingPathComponent:@"wechatx.prev.log"];
}

static void WCXDiagEnsureStorageLocked(void) {
    if (!kWCXDiagEvents) kWCXDiagEvents = [NSMutableArray arrayWithCapacity:256];
    if (!kWCXDiagLastLoggedAt) kWCXDiagLastLoggedAt = [NSMutableDictionary dictionaryWithCapacity:64];
    if (!kWCXDiagProviderOrder) kWCXDiagProviderOrder = [NSMutableArray arrayWithCapacity:8];
    if (!kWCXDiagProviders) kWCXDiagProviders = [NSMutableDictionary dictionaryWithCapacity:8];
}

static NSString *WCXDiagCurrentTimestamp(void) {
    static NSDateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
    });
    @synchronized(formatter) {
        return [formatter stringFromDate:[NSDate date]] ?: @"0000-00-00 00:00:00.000";
    }
}

static void WCXDiagAppendLineToDiskAsync(NSString *line) {
    if (!line.length) return;
    NSString *payload = [line stringByAppendingString:@"\n"];
    dispatch_async(WCXDiagIOQueue(), ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *dir = WCXDiagLogDirectory();
        if (![fm fileExistsAtPath:dir]) {
            [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        }
        NSString *currentPath = WCXDiagCurrentLogPath();
        NSString *prevPath = WCXDiagPreviousLogPath();

        NSDictionary *attrs = [fm attributesOfItemAtPath:currentPath error:nil];
        unsigned long long fileSize = [attrs fileSize];
        if (fileSize >= kWCXMaxSingleLogFileBytes) {
            [fm removeItemAtPath:prevPath error:nil];
            [fm moveItemAtPath:currentPath toPath:prevPath error:nil];
        }

        NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding];
        if (!data.length) return;
        if (![fm fileExistsAtPath:currentPath]) {
            [data writeToFile:currentPath atomically:YES];
        } else {
            NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:currentPath];
            if (handle) {
                @try {
                    [handle seekToEndOfFile];
                    [handle writeData:data];
                } @catch (NSException *exception) {
                    (void)exception;
                } @finally {
                    [handle closeFile];
                }
            }
        }
    });
}

static BOOL WCXDiagShouldThrottle(NSString *eventKey, NSTimeInterval minInterval) {
    if (!eventKey.length || minInterval <= 0) return NO;
    CFTimeInterval now = CFAbsoluteTimeGetCurrent();
    os_unfair_lock_lock(&kWCXDiagLock);
    WCXDiagEnsureStorageLocked();
    NSNumber *last = kWCXDiagLastLoggedAt[eventKey];
    if (last && (now - last.doubleValue) < minInterval) {
        os_unfair_lock_unlock(&kWCXDiagLock);
        return YES;
    }
    if (kWCXDiagLastLoggedAt.count >= kWCXMaxThrottleKeys) {
        [kWCXDiagLastLoggedAt removeAllObjects];
    }
    kWCXDiagLastLoggedAt[eventKey] = @(now);
    os_unfair_lock_unlock(&kWCXDiagLock);
    return NO;
}

static void WCXDiagRecordFormattedLine(NSString *category, NSString *message, BOOL forceRecord) {
    if (!message.length) return;
    BOOL loggingOn = WCXConfigLoggingEnabled();
    if (!loggingOn && !forceRecord) return;

    NSString *clipped = message;
    if (clipped.length > kWCXMaxLineLength) {
        clipped = [[clipped substringToIndex:kWCXMaxLineLength] stringByAppendingString:@"..."];
    }
    NSString *safeCategory = category.length ? category : @"core";
    NSString *threadTag = NSThread.isMainThread ? @"M" : @"B";
    NSString *entry = [NSString stringWithFormat:@"[%@][pid:%d][%@][%@] %@",
                       WCXDiagCurrentTimestamp(), getpid(), threadTag, safeCategory, clipped];

    os_unfair_lock_lock(&kWCXDiagLock);
    WCXDiagEnsureStorageLocked();
    if (kWCXDiagEvents.count >= kWCXMaxMemoryEntries) {
        [kWCXDiagEvents removeObjectAtIndex:0];
    }
    [kWCXDiagEvents addObject:entry];
    os_unfair_lock_unlock(&kWCXDiagLock);

    os_log_info(WCXDiagOSLog(), "%{public}@", entry);
    if (loggingOn || forceRecord) {
        WCXDiagAppendLineToDiskAsync(entry);
    }
}

void WCXDiagStartSession(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *info = NSBundle.mainBundle.infoDictionary;
        NSString *appShort = info[@"CFBundleShortVersionString"] ?: @"unknown";
        NSString *appBuild = info[@"CFBundleVersion"] ?: @"unknown";
        NSString *iosVersion = UIDevice.currentDevice.systemVersion ?: @"unknown";
#if defined(WCX_DEV_BUILD) && WCX_DEV_BUILD
        NSString *buildKind = @"dev";
#else
        NSString *buildKind = @"release";
#endif
        NSString *banner = [NSString stringWithFormat:
                            @"==== Session Start | WeChatX %@ (%@) | Upstream %@ (%@) | WeChat %@ (%@) | iOS %@ | logging=%@ ====",
                            WCXVersion, buildKind, WCXUpstreamVersion, [WCXUpstreamCommit substringToIndex:7],
                            appShort, appBuild, iosVersion, WCXConfigLoggingEnabled() ? @"ON" : @"OFF"];
        WCXDiagRecordFormattedLine(@"session", banner, NO);
    });
}

void WCXDiagLog(NSString *category, NSString *eventKey, NSTimeInterval minInterval, NSString *format, ...) {
    if (!format.length) return;
    if (!WCXConfigLoggingEnabled()) return;
    if (WCXDiagShouldThrottle(eventKey, minInterval)) return;

    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    WCXDiagRecordFormattedLine(category, message, NO);
}

void WCXDiagLogMultiline(NSString *category, NSString *eventKey, NSTimeInterval minInterval, NSString *header, NSString *multilineBody) {
    if (!WCXConfigLoggingEnabled()) return;
    if (WCXDiagShouldThrottle(eventKey, minInterval)) return;

    if (header.length) {
        WCXDiagRecordFormattedLine(category, header, NO);
    }
    if (!multilineBody.length) return;
    NSArray<NSString *> *lines = [multilineBody componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    NSUInteger count = 0;
    for (NSString *rawLine in lines) {
        if (!rawLine.length) continue;
        if (count >= 80) {
            WCXDiagRecordFormattedLine(category, @"...(multiline snapshot truncated)", NO);
            break;
        }
        WCXDiagRecordFormattedLine(category, rawLine, NO);
        count++;
    }
}

void WCXDiagRegisterSectionProvider(NSString *sectionName, WCXDiagSectionProviderBlock provider) {
    if (!sectionName.length || !provider) return;
    os_unfair_lock_lock(&kWCXDiagLock);
    WCXDiagEnsureStorageLocked();
    if (!kWCXDiagProviders[sectionName]) {
        [kWCXDiagProviderOrder addObject:sectionName];
    }
    kWCXDiagProviders[sectionName] = [provider copy];
    os_unfair_lock_unlock(&kWCXDiagLock);
}

void WCXDiagClearEvents(void) {
    os_unfair_lock_lock(&kWCXDiagLock);
    [kWCXDiagEvents removeAllObjects];
    [kWCXDiagLastLoggedAt removeAllObjects];
    os_unfair_lock_unlock(&kWCXDiagLock);

    dispatch_sync(WCXDiagIOQueue(), ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        [fm removeItemAtPath:WCXDiagCurrentLogPath() error:nil];
        [fm removeItemAtPath:WCXDiagPreviousLogPath() error:nil];
    });
}

unsigned long long WCXDiagTotalLogFileBytes(void) {
    __block unsigned long long total = 0;
    dispatch_sync(WCXDiagIOQueue(), ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        for (NSString *path in @[ WCXDiagPreviousLogPath(), WCXDiagCurrentLogPath() ]) {
            NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
            if (attrs) total += [attrs fileSize];
        }
    });
    return total;
}

NSUInteger WCXDiagInMemoryEventCount(void) {
    os_unfair_lock_lock(&kWCXDiagLock);
    NSUInteger count = kWCXDiagEvents.count;
    os_unfair_lock_unlock(&kWCXDiagLock);
    return count;
}

NSString *WCXDiagFormattedStorageSummary(void) {
    unsigned long long bytes = WCXDiagTotalLogFileBytes();
    NSUInteger memCount = WCXDiagInMemoryEventCount();
    NSString *sizeText = nil;
    if (bytes < 1024ULL) {
        sizeText = [NSString stringWithFormat:@"%llu B", bytes];
    } else if (bytes < 1024ULL * 1024ULL) {
        sizeText = [NSString stringWithFormat:@"%.1f KB", (double)bytes / 1024.0];
    } else {
        sizeText = [NSString stringWithFormat:@"%.2f MB", (double)bytes / (1024.0 * 1024.0)];
    }
    return [NSString stringWithFormat:@"日志文件 %@ · 本次内存 %lu 条", sizeText, (unsigned long)memCount];
}

static NSString *WCXDiagBuildSnapshotHeader(void) {
    NSMutableString *report = [NSMutableString string];
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSString *appShort = info[@"CFBundleShortVersionString"] ?: @"unknown";
    NSString *appBuild = info[@"CFBundleVersion"] ?: @"unknown";
    NSString *iosVersion = UIDevice.currentDevice.systemVersion ?: @"unknown";
    BOOL isRTL = UIApplication.sharedApplication.userInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
#if defined(WCX_DEV_BUILD) && WCX_DEV_BUILD
    NSString *buildKind = @"dev (debugger allowed)";
#else
    NSString *buildKind = @"release";
#endif

    [report appendString:@"=== WeChatX Sanitized Diagnostic Snapshot ===\n"];
    [report appendFormat:@"Generated: %@\n", WCXDiagCurrentTimestamp()];
    [report appendFormat:@"WeChatX: %@ (%@)\n", WCXVersion, buildKind];
    [report appendFormat:@"Upstream Base: WCTabBarGlass %@ (%@)\n", WCXUpstreamVersion, [WCXUpstreamCommit substringToIndex:7]];
    [report appendFormat:@"Host WeChat: %@ (%@)\n", appShort, appBuild];
    [report appendFormat:@"iOS: %@ | Layout: %@ | ReduceTransparency: %@ | ReduceMotion: %@\n",
     iosVersion,
     isRTL ? @"RTL" : @"LTR",
     UIAccessibilityIsReduceTransparencyEnabled() ? @"YES" : @"NO",
     UIAccessibilityIsReduceMotionEnabled() ? @"YES" : @"NO"];
    [report appendFormat:@"Switches: glass=%@ hideTabLabels=%@ contentPop=%@ hideInvite=%@ logging=%@ settingsLocal=%@\n",
     WCXConfigGlassEnabled() ? @"ON" : @"OFF",
     WCXConfigHideTabLabels() ? @"ON" : @"OFF",
     WCXConfigContentPopEnabled() ? @"ON" : @"OFF",
     WCXConfigHideInviteFriendEnabled() ? @"ON" : @"OFF",
     WCXConfigLoggingEnabled() ? @"ON" : @"OFF",
     WCXSettingsMethodsAreLocal() ? @"YES" : @"NO"];
    [report appendFormat:@"Glass Params: duration=%@ transparency=%@ blur=%@\n",
     WCXConfigGlassDisplayValue(WCXGlassDuration, WCXConfigGlassValue(WCXGlassDuration)),
     WCXConfigGlassDisplayValue(WCXGlassTransparency, WCXConfigGlassValue(WCXGlassTransparency)),
     WCXConfigGlassDisplayValue(WCXGlassBlur, WCXConfigGlassValue(WCXGlassBlur))];

    NSArray<NSString *> *order = nil;
    NSDictionary<NSString *, WCXDiagSectionProviderBlock> *providers = nil;
    os_unfair_lock_lock(&kWCXDiagLock);
    WCXDiagEnsureStorageLocked();
    order = [kWCXDiagProviderOrder copy];
    providers = [kWCXDiagProviders copy];
    os_unfair_lock_unlock(&kWCXDiagLock);

    for (NSString *sectionName in order) {
        WCXDiagSectionProviderBlock block = providers[sectionName];
        if (!block) continue;
        [report appendFormat:@"\n--- %@ ---\n", sectionName];
        NSString *body = block();
        if (body.length) {
            [report appendString:body];
            if (![body hasSuffix:@"\n"]) [report appendString:@"\n"];
        } else {
            [report appendString:@"(empty)\n"];
        }
    }
    return report;
}

static NSString *WCXDiagReadDiskLogsTail(NSUInteger maxBytes) {
    __block NSMutableData *combined = [NSMutableData data];
    dispatch_sync(WCXDiagIOQueue(), ^{
        for (NSString *path in @[ WCXDiagPreviousLogPath(), WCXDiagCurrentLogPath() ]) {
            NSData *part = [NSData dataWithContentsOfFile:path];
            if (part.length) [combined appendData:part];
        }
    });
    if (combined.length == 0) return @"";
    NSData *slice = combined;
    BOOL truncated = NO;
    if (maxBytes > 0 && combined.length > maxBytes) {
        NSUInteger offset = combined.length - maxBytes;
        // Advance to next newline so UTF-8 and line boundaries stay intact.
        const uint8_t *bytes = (const uint8_t *)combined.bytes;
        while (offset < combined.length && bytes[offset] != '\n') offset++;
        if (offset < combined.length) offset++;
        slice = [combined subdataWithRange:NSMakeRange(offset, combined.length - offset)];
        truncated = YES;
    }
    NSString *text = [[NSString alloc] initWithData:slice encoding:NSUTF8StringEncoding];
    if (!text) text = @"";
    if (truncated) {
        return [@"...(earlier persisted logs truncated for preview; use Export for full .log file)\n" stringByAppendingString:text];
    }
    return text;
}

NSString *WCXDiagReadCombinedLogs(NSUInteger maxBytes) {
    NSString *disk = WCXDiagReadDiskLogsTail(maxBytes);
    if (disk.length) return disk;

    NSArray<NSString *> *events = nil;
    os_unfair_lock_lock(&kWCXDiagLock);
    WCXDiagEnsureStorageLocked();
    events = [kWCXDiagEvents copy];
    os_unfair_lock_unlock(&kWCXDiagLock);

    if (!events.count) return @"(no recorded log entries yet)\n";
    return [[events componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
}

NSString *WCXDiagBuildSanitizedReport(void) {
    NSMutableString *report = [NSMutableString stringWithString:WCXDiagBuildSnapshotHeader()];
    NSString *logs = WCXDiagReadCombinedLogs(128 * 1024);
    [report appendFormat:@"\n--- Recorded Logs (%@) ---\n", WCXDiagFormattedStorageSummary()];
    [report appendString:logs];
    if (![logs hasSuffix:@"\n"]) [report appendString:@"\n"];
    [report appendString:@"=== End Report (No chat text/contacts/phone/account IDs collected) ===\n"];
    return report;
}

static void WCXDiagCleanupOldExportsInTmp(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *tmp = NSTemporaryDirectory();
    NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:tmp error:nil];
    NSMutableArray<NSString *> *exports = [NSMutableArray array];
    for (NSString *name in items) {
        if ([name hasPrefix:@"WeChatX-Log-"] && [name hasSuffix:@".log"]) {
            [exports addObject:name];
        }
    }
    [exports sortUsingSelector:@selector(compare:)];
    while (exports.count > 3) {
        NSString *oldest = exports.firstObject;
        [fm removeItemAtPath:[tmp stringByAppendingPathComponent:oldest] error:nil];
        [exports removeObjectAtIndex:0];
    }
}

NSURL *WCXDiagCreateExportFileURL(NSError **errorOut) {
    NSString *snapshotHeader = WCXDiagBuildSnapshotHeader();

    static NSDateFormatter *nameFmt = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        nameFmt = [NSDateFormatter new];
        nameFmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        nameFmt.dateFormat = @"yyyyMMdd-HHmmss";
    });
    NSString *stamp = nil;
    @synchronized(nameFmt) {
        stamp = [nameFmt stringFromDate:[NSDate date]] ?: @"export";
    }

    NSString *fileName = [NSString stringWithFormat:@"WeChatX-Log-%@.log", stamp];
    NSString *exportPath = [NSTemporaryDirectory() stringByAppendingPathComponent:fileName];

    __block BOOL ok = NO;
    __block NSError *writeError = nil;
    dispatch_sync(WCXDiagIOQueue(), ^{
        WCXDiagCleanupOldExportsInTmp();
        NSMutableData *outData = [NSMutableData data];
        NSData *headerData = [snapshotHeader dataUsingEncoding:NSUTF8StringEncoding];
        if (headerData.length) [outData appendData:headerData];

        NSString *divider = @"\n--- Full Persisted Log History ---\n";
        [outData appendData:[divider dataUsingEncoding:NSUTF8StringEncoding]];

        BOOL hadDiskData = NO;
        for (NSString *path in @[ WCXDiagPreviousLogPath(), WCXDiagCurrentLogPath() ]) {
            NSData *part = [NSData dataWithContentsOfFile:path];
            if (part.length) {
                [outData appendData:part];
                hadDiskData = YES;
            }
        }
        if (!hadDiskData) {
            NSArray<NSString *> *events = nil;
            os_unfair_lock_lock(&kWCXDiagLock);
            WCXDiagEnsureStorageLocked();
            events = [kWCXDiagEvents copy];
            os_unfair_lock_unlock(&kWCXDiagLock);
            NSString *memText = events.count ? [[events componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"]
                                             : @"(no persisted log entries yet)\n";
            [outData appendData:[memText dataUsingEncoding:NSUTF8StringEncoding]];
        }

        NSString *footer = @"\n=== End WeChatX Export (Sanitized: no chat text/contacts/phone/account IDs) ===\n";
        [outData appendData:[footer dataUsingEncoding:NSUTF8StringEncoding]];

        ok = [outData writeToFile:exportPath options:NSDataWritingAtomic error:&writeError];
    });

    if (!ok) {
        if (errorOut) *errorOut = writeError;
        return nil;
    }
    return [NSURL fileURLWithPath:exportPath];
}
