// Phase (iPod Game) Playlist Fixer for old Intel Macs (OS X 10.10 and later).
// Same file formats, rules and analyzer helper as the main app, in plain AppKit because
// SwiftUI and the Swift runtime don't exist there. Manual memory management: current
// tools can't build ARC code for 10.10.
#import <Cocoa/Cocoa.h>
#import <CommonCrypto/CommonDigest.h>
#import <zlib.h>

static NSString *const kSHA = @"2abf0eb8193e9b5f41ef7a40252c154d004884c8b68d16763a53fd47714cb6df";
static NSString *const kURL = @"https://secure-appldnld.apple.com/iTunes10/041-7195.20120912.d3uzQ/iTunes10.7.dmg";
static const NSUInteger kSongCap = 1000;

#define FM [NSFileManager defaultManager]
#define S(...) [NSString stringWithFormat:__VA_ARGS__]
static void fail(NSString *why) { @throw [NSException exceptionWithName:@"PlaylistFixer" reason:why userInfo:nil]; }
static void need(BOOL ok, NSError *e, NSString *what) { if (!ok) fail(S(@"%@: %@", what, e.localizedDescription ?: @"unknown error")); }
static void makeDir(NSString *p) { NSError *e = nil; need([FM createDirectoryAtPath:p withIntermediateDirectories:YES attributes:nil error:&e], e, @"Couldn't create a folder"); }
static void copyFile(NSString *a, NSString *b) { NSError *e = nil; [FM removeItemAtPath:b error:NULL]; need([FM copyItemAtPath:a toPath:b error:&e], e, @"Couldn't copy a file"); }
static void swapIn(NSString *tmp, NSString *dst) { if (rename(tmp.fileSystemRepresentation, dst.fileSystemRepresentation)) fail(S(@"Couldn't write %@: %s", dst.lastPathComponent, strerror(errno))); }
static NSString *tempPath(void) { return [NSTemporaryDirectory() stringByAppendingPathComponent:S(@"playlistfixer-%@", [[NSUUID UUID] UUIDString])]; }

// Reads past the end give 0, so damaged files end in an error instead of a crash.
static uint32_t le32(NSData *d, NSUInteger o) { uint32_t v = 0; if (o + 4 <= d.length) memcpy(&v, (const char *)d.bytes + o, 4); return CFSwapInt32LittleToHost(v); }
static uint64_t le64(NSData *d, NSUInteger o) { return (uint64_t)le32(d, o + 4) << 32 | le32(d, o); }
static BOOL tag(NSData *d, NSUInteger o, const char *t) { return o + 4 <= d.length && !memcmp((const char *)d.bytes + o, t, 4); }
static void put32(NSMutableData *d, uint32_t v) { v = CFSwapInt32HostToLittle(v); [d appendBytes:&v length:4]; }

#pragma mark - Running tools

// Output goes to a file, not a pipe, so several tools can run at once without blocking each other.
static void run(NSString *tool, NSArray *args) {
    NSString *log = tempPath();
    [FM createFileAtPath:log contents:nil attributes:nil];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:log];
    NSTask *t = [[[NSTask alloc] init] autorelease];
    t.launchPath = tool; t.arguments = args; t.standardError = h;
    t.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    t.terminationHandler = ^(NSTask *x) { dispatch_semaphore_signal(done); };
    [t launch];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    dispatch_release(done);
    [h closeFile];
    NSString *err = [[[NSString alloc] initWithData:[NSData dataWithContentsOfFile:log] ?: [NSData data] encoding:NSUTF8StringEncoding] autorelease];
    [FM removeItemAtPath:log error:NULL];
    if (t.terminationReason != NSTaskTerminationReasonExit) fail(S(@"%@ stopped unexpectedly", tool.lastPathComponent));
    if (t.terminationStatus)
        fail(S(@"%@ failed: %@", tool.lastPathComponent, [[err stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]] componentsSeparatedByString:@"\n"].lastObject));
}

#pragma mark - iTunes 10.7 (the user's own copy)

static NSString *support(void) {
    NSString *p = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"Phase Playlist Fixer"];
    makeDir(p);
    return p;
}
static NSString *itunesPath(void) { return [support() stringByAppendingPathComponent:@"iTunes-10.7-x86_64"]; }
static BOOL isITunes107(NSData *d) {
    if (!d) return NO;
    unsigned char m[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, m);
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [s appendFormat:@"%02x", m[i]];
    return [s isEqualToString:kSHA];
}
static NSData *intelPart(NSData *d) {
    const uint32_t *w = d.bytes;
    if (d.length < 8 || CFSwapInt32BigToHost(w[0]) != 0xcafebabe) return d;
    uint32_t n = CFSwapInt32BigToHost(w[1]);
    for (uint32_t i = 0; i < n && 8 + (i + 1) * 20 <= d.length; i++) {
        const uint32_t *a = w + 2 + i * 5;
        NSUInteger start = CFSwapInt32BigToHost(a[2]), size = CFSwapInt32BigToHost(a[3]);
        if (CFSwapInt32BigToHost(a[0]) == 0x01000007 && start + size <= d.length) return [d subdataWithRange:NSMakeRange(start, size)];
    }
    return d;
}
static void installITunes(NSString *src) {
    NSString *tmp = tempPath(), *mnt = [tmp stringByAppendingPathComponent:@"mnt"], *exe = src, *pkg = nil;
    makeDir(tmp);
    NSString *ext = src.pathExtension.lowercaseString;
    BOOL mounted = NO;
    @try {
        if ([ext isEqualToString:@"app"]) exe = [src stringByAppendingPathComponent:@"Contents/MacOS/iTunes"];
        if ([ext isEqualToString:@"pkg"]) pkg = src;
        if ([ext isEqualToString:@"dmg"]) {
            run(@"/usr/bin/hdiutil", @[@"attach", @"-readonly", @"-nobrowse", @"-noverify", @"-mountpoint", mnt, src]);
            mounted = YES;
            for (NSString *f in [FM contentsOfDirectoryAtPath:mnt error:NULL]) if ([f.pathExtension isEqualToString:@"pkg"]) pkg = [mnt stringByAppendingPathComponent:f];
            if (!pkg) fail(@"That disk image doesn't contain an iTunes installer.");
        }
        if (pkg) {
            NSString *x = [tmp stringByAppendingPathComponent:@"pkg"], *out = [tmp stringByAppendingPathComponent:@"x"], *member = @"./Applications/iTunes.app/Contents/MacOS/iTunes";
            run(@"/usr/sbin/pkgutil", @[@"--expand", pkg, x]);
            NSString *payload = [x stringByAppendingPathComponent:@"iTunesX.pkg/Payload"];
            if (![FM fileExistsAtPath:payload]) fail(@"That installer doesn't contain iTunes.");
            makeDir(out);
            run(@"/bin/sh", @[@"-c", @"cd \"$1\" && /usr/bin/gunzip -c \"$2\" | /usr/bin/cpio -id \"$3\"", @"sh", out, payload, member]);
            exe = [out stringByAppendingPathComponent:member];
        }
        NSData *d = intelPart([NSData dataWithContentsOfFile:exe] ?: [NSData data]);
        if (!isITunes107(d)) fail(@"This isn't iTunes 10.7. The app needs exactly iTunes 10.7 for Mac (iTunes10.7.dmg).");
        if (![d writeToFile:itunesPath() atomically:YES]) fail(@"Couldn't save the iTunes copy.");
    } @finally {
        if (mounted) { @try { run(@"/usr/bin/hdiutil", @[@"detach", @"-force", mnt]); } @catch (id e) { mounted = YES; } }
        // never delete into a disk image that failed to unmount
        if (!mounted || [FM contentsOfDirectoryAtPath:mnt error:NULL].count == 0) [FM removeItemAtPath:tmp error:NULL];
    }
}

#pragma mark - iPod database

static NSDictionary *strings(NSData *d, NSUInteger p, uint32_t header, uint32_t count) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    NSUInteger q = p + header;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t type = le32(d, q + 12), total = le32(d, q + 8), n = le32(d, q + 28);
        if (q + 40 > d.length || !tag(d, q, "mhod") || !total) break;
        if (type < 50 && q + 40 + n <= d.length) {
            NSString *s = [[[NSString alloc] initWithBytes:(const char *)d.bytes + q + 40 length:n encoding:le32(d, q + 32) == 2 ? NSUTF8StringEncoding : NSUTF16LittleEndianStringEncoding] autorelease];
            if (s) out[@(type)] = s;
        }
        q += total;
    }
    return out;
}

// iTunesCDB (newer nanos): a plain header followed by a zlib stream.
static NSData *inflateCDB(NSData *d) {
    uint32_t header = le32(d, 4);
    if (!tag(d, 0, "mhbd") || header < 8 || header >= d.length) fail(@"The iPod's database is incomplete. Let the iTunes sync finish, then refresh.");
    NSMutableData *out = [NSMutableData dataWithData:[d subdataWithRange:NSMakeRange(0, header)]], *buf = [NSMutableData dataWithLength:1 << 20];
    z_stream z = {0};
    z.next_in = (Bytef *)d.bytes + header; z.avail_in = (uInt)(d.length - header);
    inflateInit(&z);
    int r = Z_OK;
    while (r == Z_OK) {
        z.next_out = buf.mutableBytes; z.avail_out = (uInt)buf.length;
        r = inflate(&z, Z_NO_FLUSH);
        [out appendBytes:buf.bytes length:buf.length - z.avail_out];
    }
    inflateEnd(&z);
    if (r != Z_STREAM_END) fail(@"Couldn't read the iPod's compressed database.");
    return out;
}

static BOOL isIPod(NSString *root) {
    NSString *dir = [root stringByAppendingPathComponent:@"iPod_Control/iTunes"];
    return [FM fileExistsAtPath:[dir stringByAppendingPathComponent:@"iTunesDB"]] || [FM fileExistsAtPath:[dir stringByAppendingPathComponent:@"iTunesCDB"]];
}

// @{ @"tracks": id -> track, @"lists": [ @{pid, name, items, library} ] }
static NSDictionary *loadDB(NSString *root) {
    NSString *dir = [root stringByAppendingPathComponent:@"iPod_Control/iTunes"], *partial = @"The iPod's database is incomplete, probably because iTunes is still syncing. Let it finish, then refresh.";
    NSData *d = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"iTunesCDB"]];
    d = d.length ? inflateCDB(d) : [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"iTunesDB"]];
    if (!tag(d, 0, "mhbd")) fail(@"No readable iTunes database on this iPod. Sync it with iTunes first.");
    NSMutableDictionary *tracks = [NSMutableDictionary dictionary], *at = [NSMutableDictionary dictionary];
    NSMutableArray *lists = [NSMutableArray array];
    NSUInteger o = le32(d, 4), sections = 0;
    while (tag(d, o, "mhsd")) {
        NSUInteger size = le32(d, o + 8), p = o + le32(d, o + 4);
        uint32_t type = le32(d, o + 12), n = le32(d, p + 8);
        if (size < 16 || o + size > d.length) fail(partial);
        sections++;
        if (type == 1 && tag(d, p, "mhlt")) {
            p += le32(d, p + 4);
            for (uint32_t i = 0; i < n; i++) {
                uint32_t total = le32(d, p + 8);
                if (!tag(d, p, "mhit") || p + 0x78 > d.length || !total) fail(partial);
                NSDictionary *s = strings(d, p, le32(d, p + 4), le32(d, p + 12));
                tracks[@(le32(d, p + 16))] = @{@"dbid": @(le64(d, p + 0x70)), @"ms": @(le32(d, p + 40)),
                    @"title": s[@1] ?: @"?", @"loc": s[@2] ?: @"", @"artist": s[@4] ?: @"?"};
                p += total;
            }
        } else if ((type == 2 || type == 3) && tag(d, p, "mhlp")) {
            p += le32(d, p + 4);
            for (uint32_t i = 0; i < n; i++) {
                uint32_t total = le32(d, p + 8);
                if (!tag(d, p, "mhyp") || p + 0x30 > d.length || !total) fail(partial);
                NSMutableArray *items = [NSMutableArray array];
                const char *b = d.bytes, *q = b + p, *end = b + MIN(p + total, d.length);
                while (q + 28 <= end && (q = memmem(q, end - q, "mhip", 4))) { [items addObject:@(le32(d, q - b + 24))]; q += 4; }
                NSNumber *pid = @(le64(d, p + 28));
                NSDictionary *l = @{@"pid": pid, @"name": strings(d, p, le32(d, p + 4), le32(d, p + 12))[@1] ?: @"", @"items": items, @"library": @(b[p + 20] == 1)};
                if (!at[pid]) { at[pid] = @(lists.count); [lists addObject:l]; }
                else if (type == 2) lists[[at[pid] unsignedIntegerValue]] = l;   // the plain list, without podcast groups
                p += total;
            }
        }
        o += size;
    }
    if (!sections || sections < le32(d, 20)) fail(partial);
    return @{@"tracks": tracks, @"lists": lists};
}
static NSDictionary *findList(NSDictionary *db, NSNumber *pid) {
    for (NSDictionary *l in db[@"lists"]) if ([l[@"pid"] isEqual:pid]) return l;
    return nil;
}

#pragma mark - Phase Library

static NSString *phaseDir(NSString *root) { return [root stringByAppendingPathComponent:@"iPod_Control/GameData_RW/1D000/Phase Data"]; }
static NSString *libraryPath(NSString *root) { return [phaseDir(root) stringByAppendingPathComponent:@"Phase Library"]; }
static NSString *songPath(NSNumber *dbid) { uint64_t v = dbid.unsignedLongLongValue; return S(@"F%03u/%016llX", (unsigned)(v % 100) + 1, v); }

// @{ @"pid", @"next", @"records": dbid -> @{index, size} }, or nil when there is none
static NSDictionary *readLibrary(NSString *root) {
    NSData *d = [NSData dataWithContentsOfFile:libraryPath(root)];
    if (!d) return nil;
    NSUInteger o = le32(d, 4);
    BOOL ok = tag(d, 0, "mhfd") && d.length >= 0x74 && tag(d, o, "mhsd");
    o += le32(d, o + 4);
    if (!ok || !tag(d, o, "mhlr")) fail(@"The iPod's Phase Library file is damaged.");
    uint32_t n = le32(d, o + 8);
    o += le32(d, o + 4);
    NSMutableDictionary *r = [NSMutableDictionary dictionary];
    for (uint32_t i = 0; i < n; i++) {
        if (!tag(d, o, "mhrd") || o + 0x24 > d.length || !le32(d, o + 8)) fail(@"The iPod's Phase Library file is damaged.");
        r[@(le64(d, o + 20))] = @{@"index": @(le32(d, o + 16)), @"size": @(le32(d, o + 32))};
        o += le32(d, o + 8);
    }
    return @{@"pid": @(le64(d, 0x24)), @"next": @(le32(d, 0x1c)), @"records": r};
}

static void block(NSMutableData *d, const char *name, NSUInteger size, const uint32_t *v, int n) {
    NSUInteger end = d.length + size;
    [d appendBytes:name length:4];
    for (int i = 0; i < n; i++) put32(d, v[i]);
    if (d.length < end) [d increaseLengthBy:end - d.length];
}
static NSData *buildLibrary(uint64_t pid, uint32_t next, NSDictionary *records) {
    uint32_t n = (uint32_t)records.count, body = 0x64 + 0x5c + n * 0x4c;
    NSMutableData *d = [NSMutableData data];
    block(d, "mhfd", 0x74, (uint32_t[]){0x74, 1, 1, 1, 0x74 + body, 0, next, 1, (uint32_t)pid, (uint32_t)(pid >> 32)}, 10);
    block(d, "mhsd", 0x64, (uint32_t[]){0x64, body, 0, 1}, 4);
    block(d, "mhlr", 0x5c, (uint32_t[]){0x5c, n}, 2);
    for (NSNumber *k in [records keysSortedByValueUsingComparator:^(id a, id b) { return [a[@"index"] compare:b[@"index"]]; }]) {
        uint64_t v = k.unsignedLongLongValue;
        block(d, "mhrd", 0x4c, (uint32_t[]){0x4c, 0x4c, 0, [records[k][@"index"] unsignedIntValue], (uint32_t)v, (uint32_t)(v >> 32), (uint32_t)(v % 100) + 1, [records[k][@"size"] unsignedIntValue]}, 8);
    }
    return d;
}

#pragma mark - Sync

static NSString *backupDir(NSString *key) { return [support() stringByAppendingPathComponent:S(@"backups/%@", key)]; }
static void backUpLibrary(NSString *root, NSString *key) {
    if (![FM fileExistsAtPath:libraryPath(root)]) return;
    NSDateFormatter *f = [[[NSDateFormatter alloc] init] autorelease];
    f.locale = [[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"] autorelease];
    f.dateFormat = @"yyyyMMdd-HHmmss-SSS";
    NSString *dir = [backupDir(key) stringByAppendingPathComponent:[f stringFromDate:[NSDate date]]];
    makeDir(dir);
    copyFile(libraryPath(root), [dir stringByAppendingPathComponent:@"Phase Library"]);
}

// @{ list, keep: records that stay, todo: [@{track, file}], usable, skipped, old }
static NSDictionary *makePlan(NSString *root, NSDictionary *db, NSDictionary *list) {
    NSDictionary *old = readLibrary(root), *tracks = db[@"tracks"];
    NSMutableDictionary *keep = [NSMutableDictionary dictionary];
    for (NSDictionary *t in tracks.allValues) { id r = old[@"records"][t[@"dbid"]]; if (r) keep[t[@"dbid"]] = r; }   // drops songs no longer on the iPod
    NSMutableArray *todo = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSSet *types = [NSSet setWithObjects:@"mp3", @"m4a", @"aac", @"m4b", @"wav", @"aif", @"aiff", nil];
    NSUInteger usable = 0, skipped = 0;
    for (NSNumber *i in list[@"items"]) {
        NSDictionary *t = tracks[i];
        if (![t[@"loc"] length] || [seen containsObject:t[@"dbid"]]) continue;
        [seen addObject:t[@"dbid"]];
        NSString *file = [root stringByAppendingPathComponent:[t[@"loc"] stringByReplacingOccurrencesOfString:@":" withString:@"/"]];
        int ms = [t[@"ms"] intValue];
        if (![types containsObject:file.pathExtension.lowercaseString] || ms < 30000 || ms > 1800000 || ![FM fileExistsAtPath:file] || usable >= kSongCap) { skipped++; continue; }
        usable++;
        NSDictionary *a = [FM attributesOfItemAtPath:[phaseDir(root) stringByAppendingPathComponent:songPath(t[@"dbid"])] error:NULL];
        if (keep[t[@"dbid"]] && a && a.fileSize == [keep[t[@"dbid"]][@"size"] unsignedLongLongValue]) continue;
        [keep removeObjectForKey:t[@"dbid"]];
        [todo addObject:@{@"track": t, @"file": file}];
    }
    return @{@"list": list, @"keep": keep, @"todo": todo, @"usable": @(usable), @"skipped": @(skipped), @"old": old ?: @{}};
}

static void analyze(NSString *song, NSString *out) {
    NSString *wav = [tempPath() stringByAppendingString:@".wav"];
    @try {
        @try { run(@"/usr/bin/afconvert", @[@"-f", @"WAVE", @"-d", @"LEF32", song, wav]); }
        @catch (NSException *e) { fail(@"can't decode (protected or unsupported file)"); }
        makeDir(out.stringByDeletingLastPathComponent);
        run([[NSBundle mainBundle] pathForResource:@"phase_analyze" ofType:nil], @[itunesPath(), wav, out]);
    } @finally { [FM removeItemAtPath:wav error:NULL]; }
}

// Returns the message to show. Throws before changing the iPod if something is wrong.
static NSString *runSync(NSString *root, NSString *key, NSDictionary *plan, void (^progress)(NSUInteger done, NSUInteger total)) {
    NSString *stage = tempPath(), *dir = phaseDir(root);
    NSArray *todo = plan[@"todo"];
    NSMutableDictionary *made = [NSMutableDictionary dictionary];
    NSMutableArray *failed = [NSMutableArray array];
    makeDir(stage);
    @try {
        NSOperationQueue *q = [[[NSOperationQueue alloc] init] autorelease];
        q.maxConcurrentOperationCount = MAX(1, (NSInteger)[NSProcessInfo processInfo].activeProcessorCount / 2);
        __block NSUInteger done = 0;
        for (NSDictionary *s in todo) [q addOperationWithBlock:^{ @autoreleasepool {
            NSNumber *dbid = s[@"track"][@"dbid"], *size = nil;
            NSString *out = [stage stringByAppendingPathComponent:songPath(dbid)], *why = nil;
            @try { analyze(s[@"file"], out); size = @([[FM attributesOfItemAtPath:out error:NULL] fileSize]); }
            @catch (NSException *e) { why = e.reason; }
            @synchronized (made) {
                if (size) made[dbid] = size; else [failed addObject:S(@"%@ – %@: %@", s[@"track"][@"artist"], s[@"track"][@"title"], why)];
                progress(++done, todo.count);
            }
        } }];
        [q waitUntilAllOperationsAreFinished];

        // iTunes may have rewritten the iPod's database since the plan was made
        NSDictionary *list = plan[@"list"], *now = findList(loadDB(root), list[@"pid"]);
        if (![now[@"items"] isEqual:list[@"items"]])
            fail(S(@"“%@” changed or is no longer on the iPod. Let iTunes finish syncing, then try again. Nothing was changed.", list[@"name"]));

        NSMutableDictionary *records = [NSMutableDictionary dictionaryWithDictionary:plan[@"keep"]];
        uint32_t next = MAX(100u, [plan[@"old"][@"next"] unsignedIntValue]);
        for (NSDictionary *r in records.allValues) next = MAX(next, [r[@"index"] unsignedIntValue] + 1);
        for (NSDictionary *s in todo) {
            NSNumber *k = s[@"track"][@"dbid"];
            if (made[k]) records[k] = @{@"index": @(next++), @"size": made[k]};
        }
        NSData *lib = buildLibrary([list[@"pid"] unsignedLongLongValue], next, records);
        if (made.count || ![lib isEqual:[NSData dataWithContentsOfFile:libraryPath(root)]]) {
            makeDir(dir);
            backUpLibrary(root, key);
            for (NSNumber *k in made) {
                NSString *dst = [dir stringByAppendingPathComponent:songPath(k)], *part = [dst stringByAppendingString:@".part"];
                makeDir(dst.stringByDeletingLastPathComponent);
                copyFile([stage stringByAppendingPathComponent:songPath(k)], part);
                swapIn(part, dst);
            }
            NSString *part = [libraryPath(root) stringByAppendingString:@".part"];
            if (![lib writeToFile:part atomically:NO]) fail(@"Couldn't write to the iPod.");
            swapIn(part, libraryPath(root));
        }
        NSString *msg = S(@"Done: “%@” has %lu songs ready (%lu new). Eject the iPod, then play.", list[@"name"], (unsigned long)([plan[@"usable"] unsignedIntegerValue] - failed.count), (unsigned long)made.count);
        if (failed.count) msg = S(@"%@\n\nCouldn't analyze:\n%@", msg, [[failed subarrayWithRange:NSMakeRange(0, MIN(failed.count, 15u))] componentsJoinedByString:@"\n"]);
        return msg;
    } @finally { [FM removeItemAtPath:stage error:NULL]; }
}

static void clearSongData(NSString *root, NSString *key) {
    backUpLibrary(root, key);
    for (NSString *n in [FM contentsOfDirectoryAtPath:phaseDir(root) error:NULL]) {
        BOOL folder = n.length == 4 && [n hasPrefix:@"F"] && [n substringFromIndex:1].intValue > 0;
        if (folder || [n isEqualToString:@"Phase Library"] || [n hasSuffix:@".part"]) [FM removeItemAtPath:[phaseDir(root) stringByAppendingPathComponent:n] error:NULL];
    }
}
static void restoreLibrary(NSString *root, NSString *key) {
    NSString *last = [[FM contentsOfDirectoryAtPath:backupDir(key) error:NULL] sortedArrayUsingSelector:@selector(compare:)].lastObject;
    if (!last) fail(@"No backup for this iPod yet.");
    NSString *dir = [backupDir(key) stringByAppendingPathComponent:last], *part = [libraryPath(root) stringByAppendingString:@".part"];
    makeDir(phaseDir(root));
    copyFile([dir stringByAppendingPathComponent:@"Phase Library"], part);
    swapIn(part, libraryPath(root));
    [FM removeItemAtPath:dir error:NULL];
}

#pragma mark - Window

@interface App : NSObject <NSApplicationDelegate> {
    NSWindow *window;
    NSTextField *itunes, *status;
    NSPopUpButton *ipods, *lists, *more;
    NSButton *choose, *sync, *eject, *reload;
    NSProgressIndicator *bar;
    NSDictionary *db;
    BOOL busy;
}
@end

@implementation App

- (NSTextField *)label:(NSString *)s frame:(NSRect)r {
    NSTextField *l = [[[NSTextField alloc] initWithFrame:r] autorelease];
    l.stringValue = s; l.bezeled = NO; l.drawsBackground = NO; l.editable = NO; l.selectable = NO;
    [window.contentView addSubview:l];
    return l;
}
- (NSButton *)button:(NSString *)s frame:(NSRect)r action:(SEL)a {
    NSButton *b = [[[NSButton alloc] initWithFrame:r] autorelease];
    b.title = s; b.bezelStyle = NSRoundedBezelStyle; b.target = self; b.action = a;
    [window.contentView addSubview:b];
    return b;
}
- (NSPopUpButton *)popup:(NSRect)r pullsDown:(BOOL)p action:(SEL)a {
    NSPopUpButton *b = [[[NSPopUpButton alloc] initWithFrame:r pullsDown:p] autorelease];
    b.target = self; b.action = a;
    [window.contentView addSubview:b];
    return b;
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    NSMenu *bar0 = [[[NSMenu alloc] init] autorelease], *m = [[[NSMenu alloc] init] autorelease];
    [m addItemWithTitle:@"Quit Phase Playlist Fixer" action:@selector(terminate:) keyEquivalent:@"q"];
    [bar0 addItemWithTitle:@"" action:nil keyEquivalent:@""].submenu = m;
    NSApp.mainMenu = bar0;

    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 400, 240) styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    window.title = @"Phase (iPod Game) Playlist Fixer";
    window.releasedWhenClosed = NO;
    itunes = [self label:@"" frame:NSMakeRect(16, 202, 240, 18)];
    choose = [self button:@"Choose…" frame:NSMakeRect(290, 194, 100, 32) action:@selector(choose:)];
    [self label:@"iPod" frame:NSMakeRect(16, 166, 60, 18)];
    ipods = [self popup:NSMakeRect(76, 160, 216, 26) pullsDown:NO action:@selector(loadLists)];
    reload = [self button:@"Refresh" frame:NSMakeRect(290, 156, 100, 32) action:@selector(refresh)];
    [self label:@"Playlist" frame:NSMakeRect(16, 132, 60, 18)];
    lists = [self popup:NSMakeRect(76, 126, 310, 26) pullsDown:NO action:NULL];
    sync = [self button:@"Sync Phase songs" frame:NSMakeRect(10, 86, 160, 32) action:@selector(sync:)];
    sync.keyEquivalent = @"\r";
    eject = [self button:@"Eject" frame:NSMakeRect(170, 86, 90, 32) action:@selector(eject:)];
    more = [self popup:NSMakeRect(290, 90, 96, 26) pullsDown:YES action:@selector(more:)];
    [more addItemsWithTitles:@[@"More", @"How it works…", @"Download iTunes 10.7…", @"Clear Phase song data…", @"Restore previous Phase Library"]];
    bar = [[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(16, 66, 368, 16)] autorelease];
    bar.indeterminate = NO; bar.maxValue = 1; bar.hidden = YES;
    [window.contentView addSubview:bar];
    status = [self label:@"" frame:NSMakeRect(16, 8, 368, 54)];
    status.font = [NSFont systemFontOfSize:11];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    NSNotificationCenter *center = [NSWorkspace sharedWorkspace].notificationCenter;
    [center addObserver:self selector:@selector(volumesChanged:) name:NSWorkspaceDidMountNotification object:nil];
    [center addObserver:self selector:@selector(volumesChanged:) name:NSWorkspaceDidUnmountNotification object:nil];
    [self refresh];
    if (!isITunes107([NSData dataWithContentsOfFile:itunesPath()])) [self help];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)a { return YES; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)a {
    if (!busy) return NSTerminateNow;
    [self say:@"Still working" text:@"Wait for the sync to finish before quitting." button:nil];
    return NSTerminateCancel;
}

- (BOOL)say:(NSString *)title text:(NSString *)text button:(NSString *)ok {
    NSAlert *a = [[[NSAlert alloc] init] autorelease];
    a.messageText = title; a.informativeText = text;
    [a addButtonWithTitle:ok ?: @"OK"];
    if (ok) [a addButtonWithTitle:@"Cancel"];
    return [a runModal] == NSAlertFirstButtonReturn;
}
- (void)help {
    [self say:@"Getting started" text:@"1. Open Phase on your iPod once.\n\n2. Optional: make a “Phase Music” playlist in iTunes. Any playlist works. Phase uses up to 1000 songs, 30 seconds to 30 minutes each.\n\n3. Sync the iPod with iTunes and let it finish. Turn on “Enable disk use” for the iPod in iTunes.\n\n4. Download iTunes10.7.dmg (More menu) and pick it with Choose…. You don't install it.\n\n5. Click “Sync Phase songs”, then Eject. Do it again when you add songs." button:nil];
}

- (NSString *)root { return ipods.selectedItem.representedObject; }
- (NSString *)key {
    NSString *u = nil;
    [[NSURL fileURLWithPath:self.root] getResourceValue:&u forKey:NSURLVolumeUUIDStringKey error:NULL];
    return u ?: self.root.lastPathComponent;
}
- (void)update {
    BOOL ready = isITunes107([NSData dataWithContentsOfFile:itunesPath()]), pod = self.root != nil;
    itunes.stringValue = ready ? @"✓ iTunes 10.7 ready" : @"iTunes 10.7 needed";
    choose.enabled = reload.enabled = ipods.enabled = lists.enabled = !busy;
    sync.enabled = !busy && ready && pod && lists.selectedItem;
    eject.enabled = more.enabled = !busy;
    bar.hidden = !busy;
}
- (void)volumesChanged:(NSNotification *)note {
    // Busy operations rescan on completion.
    [self performSelector:@selector(refreshWhenIdle) withObject:nil afterDelay:0];
}
- (void)refreshWhenIdle {
    if (!busy) [self refresh];
}
- (void)refresh {
    NSString *was = [[self.root retain] autorelease];
    [ipods removeAllItems];
    for (NSURL *u in [FM mountedVolumeURLsIncludingResourceValuesForKeys:nil options:NSVolumeEnumerationSkipHiddenVolumes]) if (isIPod(u.path)) {
        [ipods.menu addItemWithTitle:[FM displayNameAtPath:u.path] action:nil keyEquivalent:@""].representedObject = u.path;
        if ([u.path isEqual:was]) [ipods selectItem:ipods.lastItem];
    }
    [self loadLists];
}
- (void)loadLists {
    NSNumber *was = [[lists.selectedItem.representedObject retain] autorelease];
    [lists removeAllItems];
    [db release]; db = nil;
    status.stringValue = @"Connect your iPod with disk use enabled.";
    if (self.root) @try {
        db = [loadDB(self.root) retain];
        NSNumber *used = readLibrary(self.root)[@"pid"];
        NSMenuItem *pick[3] = {nil, nil, nil};
        for (NSDictionary *l in db[@"lists"]) if (![l[@"library"] boolValue] && [l[@"items"] count]) {
            NSMenuItem *i = [lists.menu addItemWithTitle:S(@"%@  (%lu)", l[@"name"], (unsigned long)[l[@"items"] count]) action:nil keyEquivalent:@""];
            i.representedObject = l[@"pid"];
            if ([l[@"pid"] isEqual:was]) pick[0] = i;
            if ([l[@"pid"] isEqual:used]) pick[1] = i;
            if ([l[@"name"] caseInsensitiveCompare:@"Phase Music"] == NSOrderedSame) pick[2] = i;
        }
        for (int i = 2; i >= 0; i--) if (pick[i]) [lists selectItem:pick[i]];
        status.stringValue = used && !findList(db, used) ? @"⚠ The playlist Phase was using is no longer on this iPod. Choose a playlist and sync again." : @"Ready.";
    } @catch (NSException *e) { status.stringValue = e.reason; }
    [self update];
}

// Runs work in the background; it returns the text to show, or throws.
- (void)work:(NSString *)what block:(NSString *(^)(void))work {
    busy = YES; bar.doubleValue = 0; status.stringValue = what;
    [self update];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ @autoreleasepool {
        NSString *msg = nil, *bad = nil;
        @try { msg = work(); } @catch (NSException *e) { bad = e.reason; }
        dispatch_async(dispatch_get_main_queue(), ^{
            busy = NO;
            [self refresh];
            if (bad) [self say:@"That didn't work" text:bad button:nil];
            else if ([msg rangeOfString:@"\n"].length) { status.stringValue = [msg componentsSeparatedByString:@"\n"][0]; [self say:@"Some songs were left out" text:msg button:nil]; }
            else status.stringValue = msg;
        });
    } });
}

- (void)choose:(id)x {
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.message = @"Choose iTunes10.7.dmg";
    if ([p runModal] != NSFileHandlingPanelOKButton) return;
    NSString *path = p.URL.path;
    [self work:@"Checking iTunes… this can take a minute." block:^{ installITunes(path); return @"iTunes 10.7 is ready. You can delete the download."; }];
}
- (void)sync:(id)x {
    NSNumber *pid = [[lists.selectedItem.representedObject retain] autorelease];
    NSString *root = [[self.root retain] autorelease], *key = self.key;
    [self loadLists];                        // iTunes may have synced since the list was read
    NSDictionary *list = findList(db, pid), *plan = nil;
    if (!list) { [self say:@"Playlist not found" text:@"It's no longer on the iPod, or iTunes is still syncing. Let it finish, then choose again." button:nil]; return; }
    if (![FM fileExistsAtPath:phaseDir(root).stringByDeletingLastPathComponent]) { [self say:@"Open Phase first" text:@"Open Phase once on the iPod, then reconnect it and sync again." button:nil]; return; }
    @try { plan = makePlan(root, db, list); } @catch (NSException *e) { [self say:@"That didn't work" text:e.reason button:nil]; return; }
    if (![self say:@"Sync Phase songs?" text:S(@"“%@”: %@ songs, %lu to analyze, %@ skipped.\n\nLet iTunes finish syncing the iPod first. The current Phase Library is backed up.", list[@"name"], plan[@"usable"], (unsigned long)[plan[@"todo"] count], plan[@"skipped"]) button:@"Sync"]) return;
    [self work:@"Analyzing songs…" block:^{
        return runSync(root, key, plan, ^(NSUInteger done, NSUInteger total) {
            dispatch_async(dispatch_get_main_queue(), ^{ if (busy) { bar.doubleValue = (double)done / total; status.stringValue = S(@"Analyzed %lu of %lu songs…", (unsigned long)done, (unsigned long)total); } });
        });
    }];
}
- (void)eject:(id)x {
    if (!self.root) return;
    NSError *e = nil;
    if ([[NSWorkspace sharedWorkspace] unmountAndEjectDeviceAtURL:[NSURL fileURLWithPath:self.root] error:&e]) { [self refresh]; status.stringValue = @"Ejected. You can unplug the iPod."; }
    else [self say:@"Couldn't eject" text:e.localizedDescription ?: @"" button:nil];
}
- (void)more:(id)x {
    NSInteger i = more.indexOfSelectedItem;
    if (i == 1) [self help];
    if (i == 2) [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:kURL]];
    if (i < 3 || !self.root) return;
    @try {
        if (i == 3 && [self say:@"Clear Phase song data?" text:@"Deletes the song files this app made and the Phase Library. Your saves and scores are kept." button:@"Clear"]) { clearSongData(self.root, self.key); [self loadLists]; status.stringValue = @"Cleared. Saves were not touched."; }
        if (i == 4) { restoreLibrary(self.root, self.key); [self loadLists]; }
    } @catch (NSException *e) { [self say:@"That didn't work" text:e.reason button:nil]; }
}
@end

int main(int argc, const char **argv) {
    @autoreleasepool {
        // For testing without the window: --setup <iTunes10.7.dmg>, --lists <iPod folder>, --sync <iPod folder> <playlist ID in hex>
        NSArray *a = [NSProcessInfo processInfo].arguments;
        NSString *mode = a.count > 2 ? a[1] : nil;
        @try {
            if ([mode isEqualToString:@"--setup"]) { installITunes(a[2]); puts("iTunes 10.7 ready"); return 0; }
            if ([mode isEqualToString:@"--lists"]) { for (NSDictionary *l in loadDB(a[2])[@"lists"]) printf("%016llX %lu %s\n", [l[@"pid"] unsignedLongLongValue], (unsigned long)[l[@"items"] count], [l[@"name"] UTF8String]); return 0; }
            if ([mode isEqualToString:@"--sync"] && a.count > 3) {
                NSDictionary *db = loadDB(a[2]), *l = findList(db, @(strtoull([a[3] UTF8String], NULL, 16)));
                if (!l) fail(@"no such playlist");
                puts([runSync(a[2], @"command-line", makePlan(a[2], db, l), ^(NSUInteger d, NSUInteger t) {}) UTF8String]);
                return 0;
            }
        } @catch (NSException *e) { fprintf(stderr, "%s\n", e.reason.UTF8String); return 1; }
        [NSApplication sharedApplication];
        NSApp.activationPolicy = NSApplicationActivationPolicyRegular;
        App *d = [[App alloc] init];
        NSApp.delegate = d;
        [NSApp run];
    }
    return 0;
}
