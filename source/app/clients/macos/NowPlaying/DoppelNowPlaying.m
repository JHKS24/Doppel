#import <AppKit/AppKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <dlfcn.h>
#import <unistd.h>
#import "DoppelArtwork.h"

static void *media;
static void (*observe)(dispatch_queue_t);
static void (*readInfo)(dispatch_queue_t, void (^)(CFDictionaryRef));
static void (*readPID)(dispatch_queue_t, void (^)(pid_t));
static void (*readPlaying)(dispatch_queue_t, void (^)(Boolean));
static void (*readCommands)(dispatch_queue_t, void (^)(NSArray *));
static int (*commandCode)(id);
static Boolean (*commandEnabled)(id);
static Boolean (*sendCommand)(int, NSDictionary *);
static dispatch_queue_t worker, replies, artworkWorker;
static NSDictionary *lastPlayer, *codes;
static NSTimeInterval sampledAt;
static NSArray *identity;
static NSString *revision, *trackKey;
static NSNumber *timeStamp;
static NSArray *callCommands;
static BOOL sentInitial, changePending;
static NSData *artworkData;
static NSString *itemIdentifier;
static BOOL publishedArtwork;

static NSString *constant(const char *symbol) {
    CFStringRef *address = dlsym(media, symbol);
    return address ? (__bridge NSString *)*address : nil;
}

static id field(NSDictionary *info, const char *symbol) {
    NSString *key = constant(symbol);
    return key ? info[key] : nil;
}

static NSString *bounded(id value, NSUInteger limit) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSString *text = value;
    if ([text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= limit) return text;
    char bytes[256];
    NSUInteger count = 0;
    [text getBytes:bytes maxLength:MIN(limit, sizeof(bytes)) usedLength:&count encoding:NSUTF8StringEncoding
        options:0 range:NSMakeRange(0, text.length) remainingRange:NULL];
    return [[NSString alloc] initWithBytes:bytes length:count encoding:NSUTF8StringEncoding];
}

static double number(id value, double fallback, double limit) {
    if (![value isKindOfClass:NSNumber.class]) return fallback;
    double n = [value doubleValue];
    return isfinite(n) && n >= 0 && n <= limit ? n : fallback;
}

static pid_t currentPID(void) {
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    __block pid_t pid = 0;
    readPID(replies, ^(pid_t value) {
        pid = value;
        dispatch_semaphore_signal(ready);
    });
    if (dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC))) _exit(3);
    return pid;
}

static NSDictionary *sample(void) {
    pid_t pid = currentPID();
    if (pid <= 0) return nil;
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    NSString *bundleID = app.bundleIdentifier;
    if (!bundleID.length || bundleID.length > 255 || app.terminated) return nil;
    dispatch_group_t group = dispatch_group_create();
    __block NSDictionary *info;
    __block BOOL playing;
    __block NSMutableSet *allowed = [NSMutableSet new];
    dispatch_group_enter(group);
    readInfo(replies, ^(CFDictionaryRef value) {
        info = [(__bridge NSDictionary *)value copy];
        dispatch_group_leave(group);
    });
    dispatch_group_enter(group);
    readPlaying(replies, ^(Boolean value) {
        playing = value;
        dispatch_group_leave(group);
    });
    if (readCommands && commandCode && commandEnabled && sendCommand) {
        dispatch_group_enter(group);
        readCommands(replies, ^(NSArray *commands) {
            for (id item in commands) {
                if (commandEnabled(item)) [allowed addObject:@(commandCode(item))];
            }
            dispatch_group_leave(group);
        });
    }
    if (dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC))) _exit(3);
    if (![info isKindOfClass:NSDictionary.class] || !info.count || app.terminated || currentPID() != pid) return nil;
    NSString *name = bounded(app.localizedName, 96);
    id title = field(info, "kMRMediaRemoteNowPlayingInfoTitle");
    id artist = field(info, "kMRMediaRemoteNowPlayingInfoArtist");
    double duration = number(field(info, "kMRMediaRemoteNowPlayingInfoDuration"), 0, 604800);
    double position = number(field(info, "kMRMediaRemoteNowPlayingInfoElapsedTime"), 0, 604800);
    double rate = playing ? number(field(info, "kMRMediaRemoteNowPlayingInfoPlaybackRate"), 1, 16) : 0;
    NSDate *stamp = field(info, "kMRMediaRemoteNowPlayingInfoTimestamp");
    if ([stamp isKindOfClass:NSDate.class]) position += MAX(0, -stamp.timeIntervalSinceNow) * rate;
    if (!name.length || !isfinite(position)) return nil;
    id artwork = field(info, "kMRMediaRemoteNowPlayingInfoArtworkData");
    artworkData = [artwork isKindOfClass:NSData.class] ? artwork : nil;
    id item = field(info, "kMRMediaRemoteNowPlayingInfoContentItemIdentifier");
    id unique = field(info, "kMRMediaRemoteNowPlayingInfoUniqueIdentifier");
    itemIdentifier = [item isKindOfClass:NSString.class] ? item : nil;
    if (!itemIdentifier.length && [unique isKindOfClass:NSNumber.class]) itemIdentifier = [unique stringValue];
    NSArray *track = @[@(pid), app.launchDate ?: @0, bundleID, title ?: @"", artist ?: @"", item ?: @"",
        unique ?: @0];
    if (![identity isEqual:track]) {
        identity = track;
        NSData *bytes = [NSPropertyListSerialization dataWithPropertyList:track
            format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
        unsigned char hash[CC_SHA256_DIGEST_LENGTH];
        trackKey = nil;
        if (bytes.length && bytes.length <= UINT32_MAX) {
            CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, hash);
            NSMutableString *key = [NSMutableString stringWithCapacity:sizeof(hash) * 2];
            for (NSUInteger i = 0; i < sizeof(hash); i++) [key appendFormat:@"%02x", hash[i]];
            trackKey = [key copy];
        }
        revision = [[[NSUUID.UUID.UUIDString stringByAppendingString:NSUUID.UUID.UUIDString]
            stringByReplacingOccurrencesOfString:@"-" withString:@""] lowercaseString];
    }
    NSMutableArray *operations = [NSMutableArray new];
    for (NSString *operation in @[@"play", @"pause", @"next", @"previous", @"seek"]) {
        if (![allowed containsObject:codes[operation]]) continue;
        if ([operation isEqual:@"seek"] && (duration <= 0 || !constant("kMRMediaRemoteOptionPlaybackPosition"))) continue;
        [operations addObject:operation];
    }
    timeStamp = [stamp isKindOfClass:NSDate.class] ? @(stamp.timeIntervalSinceReferenceDate) : nil;
    callCommands = [operations copy];
    if ([bundleID isEqual:@"com.apple.Music"] || [bundleID isEqual:@"com.spotify.client"]) [operations removeAllObjects];
    NSMutableDictionary *player = [@{@"id":bundleID, @"name":name, @"revision":revision,
        @"playing":@(playing), @"position":@(MIN(position,duration)), @"duration":@(duration),
        @"playbackRate":@(rate), @"commands":operations} mutableCopy];
    player[@"title"] = bounded(title, 256);
    player[@"artist"] = bounded(artist, 256);
    return player;
}

static void writeEvent(NSDictionary *event) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:event options:NSJSONWritingWithoutEscapingSlashes error:nil];
    if (event[@"artwork"] && fputc('@', stdout) == EOF) _exit(1);
    if (!data || fwrite(data.bytes, 1, data.length, stdout) != data.length ||
        fputc('\n', stdout) == EOF || fflush(stdout)) _exit(1);
}

static void publish(NSDictionary *player, BOOL confirmingSeek) {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!player) {
        identity = nil;
        revision = nil;
        artworkData = nil;
        itemIdentifier = nil;
        trackKey = nil;
        if (sentInitial && !lastPlayer) return;
    } else if (!confirmingSeek && [lastPlayer[@"revision"] isEqual:player[@"revision"]]) {
        double predicted = [lastPlayer[@"position"] doubleValue] +
            (now - sampledAt) * [lastPlayer[@"playbackRate"] doubleValue];
        predicted = MIN(predicted, [lastPlayer[@"duration"] doubleValue]);
        if (publishedArtwork == (artworkData.length > 0) && [lastPlayer[@"playing"] isEqual:player[@"playing"]] &&
            [lastPlayer[@"duration"] isEqual:player[@"duration"]] &&
            [lastPlayer[@"playbackRate"] isEqual:player[@"playbackRate"]] &&
            [lastPlayer[@"commands"] isEqual:player[@"commands"]] &&
            fabs(predicted - [player[@"position"] doubleValue]) < 0.2) return;
    }
    sentInitial = YES;
    lastPlayer = player;
    publishedArtwork = artworkData.length > 0;
    sampledAt = now;
    NSMutableDictionary *event = [@{@"player": player ?: NSNull.null} mutableCopy];
    if (player) {
        event[@"trackKey"] = trackKey;
        event[@"timeStamp"] = timeStamp;
        event[@"callCommands"] = callCommands;
        event[@"hasArtwork"] = @(publishedArtwork);
    }
    writeEvent(event);
}

static void changed(void) {
    dispatch_async(worker, ^{
        if (changePending) return;
        changePending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), worker, ^{
            @autoreleasepool {
                changePending = NO;
                publish(sample(), NO);
            }
        });
    });
}

static void sendArtwork(NSDictionary *request) {
    if (![revision isEqual:request[@"revision"]] || !trackKey ||
        ![@[@96, @600] containsObject:request[@"pixels"]]) return;
    NSString *key = trackKey, *identifier = itemIdentifier;
    NSData *original = artworkData;
    NSNumber *pixels = request[@"pixels"];
    dispatch_async(artworkWorker, ^{ @autoreleasepool {
        NSData *jpeg = DoppelArtworkJPEG(original, identifier, pixels.integerValue);
        NSMutableDictionary *cover = [@{@"id":key, @"pixels":pixels} mutableCopy];
        cover[@"jpeg"] = [jpeg base64EncodedStringWithOptions:0];
        dispatch_async(worker, ^{
            if ([revision isEqual:request[@"revision"]]) writeEvent(@{@"artwork":cover});
        });
    } });
}

static BOOL perform(NSDictionary *request, NSTimeInterval receivedAt) {
    NSString *operation = request[@"operation"];
    BOOL call = [request[@"call"] isEqual:@YES] && [@[@"play", @"pause"] containsObject:operation];
    if (![operation isKindOfClass:NSString.class] || ![(call ? callCommands : lastPlayer[@"commands"]) containsObject:operation] ||
        ![lastPlayer[@"id"] isEqual:request[@"playerID"]] || ![revision isEqual:request[@"revision"]]) return NO;
    NSDictionary *player = sample();
    BOOL changedByUser = call && ([player[@"playing"] boolValue] != [operation isEqual:@"pause"] ||
        ([operation isEqual:@"play"] && fabs([lastPlayer[@"position"] doubleValue] - [player[@"position"] doubleValue]) > 0.2));
    BOOL seek = [operation isEqual:@"seek"];
    double target = seek ? number(request[@"position"], -1, [player[@"duration"] doubleValue]) : -1;
    BOOL valid = !changedByUser && [player[@"id"] isEqual:request[@"playerID"]] &&
        [player[@"revision"] isEqual:request[@"revision"]] && [(call ? callCommands : player[@"commands"]) containsObject:operation] &&
        (!seek || target >= 0);
    BOOL atTarget = valid && seek && target == [player[@"position"] doubleValue];
    if (!atTarget) publish(player, NO);
    if (!valid || currentPID() != [identity.firstObject intValue] ||
        NSProcessInfo.processInfo.systemUptime - receivedAt >= 1.5) return NO;
    if (atTarget) {
        publish(player, YES);
        return YES;
    }
    NSDictionary *options = seek ? @{constant("kMRMediaRemoteOptionPlaybackPosition"):@(target)} : nil;
    return sendCommand([codes[operation] intValue], options);
}

static void receive(void) {
    char bytes[1024];
    while (fgets(bytes, sizeof(bytes), stdin)) {
        if (!strchr(bytes, '\n')) break;
        @autoreleasepool {
            NSData *data = [NSData dataWithBytes:bytes length:strlen(bytes)];
            id request = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([request isKindOfClass:NSDictionary.class]) {
                NSTimeInterval receivedAt = NSProcessInfo.processInfo.systemUptime;
                dispatch_async(worker, ^{ @autoreleasepool {
                    if (request[@"pixels"]) { sendArtwork(request); return; }
                    BOOL accepted = perform(request, receivedAt);
                    if ([request[@"call"] isEqual:@YES]) writeEvent(@{@"callAccepted":@(accepted)});
                } });
            }
        }
    }
    _exit(0);
}

__attribute__((visibility("default"))) void doppel_now_playing(void *context, void *function) {
    @autoreleasepool {
        media = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LOCAL | RTLD_LAZY);
        if (!media) _exit(2);
        observe = dlsym(media, "MRMediaRemoteRegisterForNowPlayingNotifications");
        readInfo = dlsym(media, "MRMediaRemoteGetNowPlayingInfo");
        readPID = dlsym(media, "MRMediaRemoteGetNowPlayingApplicationPID");
        readPlaying = dlsym(media, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
        readCommands = dlsym(media, "MRMediaRemoteCopySupportedCommands");
        commandCode = dlsym(media, "MRMediaRemoteCommandInfoGetCommand");
        commandEnabled = dlsym(media, "MRMediaRemoteCommandInfoGetEnabled");
        sendCommand = dlsym(media, "MRMediaRemoteSendCommand");
        if (!observe || !readInfo || !readPID || !readPlaying || !constant("kMRMediaRemoteNowPlayingInfoDidChangeNotification")) _exit(2);
        codes = @{@"play":@0, @"pause":@1, @"next":@4, @"previous":@5, @"seek":@24};
        worker = dispatch_queue_create("Doppel.NowPlaying", DISPATCH_QUEUE_SERIAL);
        replies = dispatch_queue_create("Doppel.NowPlaying.replies", DISPATCH_QUEUE_SERIAL);
        artworkWorker = dispatch_queue_create("Doppel.NowPlaying.artwork", DISPATCH_QUEUE_SERIAL);
        for (NSString *symbol in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                @"kMRMediaRemoteNowPlayingApplicationPlaybackStateDidChangeNotification",
                @"kMRMediaRemoteNowPlayingPlaybackQueueDidChangeNotification",
                @"kMRMediaRemoteSupportedCommandsDidChangeNotification"]) {
            NSString *name = constant(symbol.UTF8String);
            if (name) [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil
                usingBlock:^(NSNotification *note) { changed(); }];
        }
        observe(dispatch_get_main_queue());
        changed();
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ receive(); });
    }
    dispatch_main();
}
