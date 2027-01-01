// Mac front end to the desktop import tools. The game only ever sees a
// completed disc tree and a flat DLC package. No files go into the app.
#import "launcher.h"
#import <AppKit/AppKit.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

static NSFileManager *files() { return NSFileManager.defaultManager; }
static NSString *discRoot(NSString *path)
{
    return [path.lastPathComponent.lowercaseString isEqual:@"maps"] ? path.stringByDeletingLastPathComponent : path;
}

static BOOL hasFiles(NSString *dir, NSArray<NSString *> *paths)
{
    if (!dir.length) return NO;
    for (NSString *name in paths) {
        struct stat info;
        if (stat(joinPath(dir, name).fileSystemRepresentation, &info) || !S_ISREG(info.st_mode) || !info.st_size)
            return NO;
    }
    return YES;
}

static NSArray *baseFiles()
{
    // ODST and Reach have a main menu too.
    return @[@"default.xex", @"maps/mainmenu.map", @"maps/005_intro.map", @"maps/010_jungle.map",
             @"maps/shared.map", @"maps/campaign.map"];
}

static BOOL installedDLC(NSString *path)
{
    return hasFiles(path, @[@"4D5307E6.spa", @"armory.map", @"docks.map", @"midship.mapinfo"]);
}

// Stage beside each destination, even when HALO3_DLC is on another volume.
// Exchange complete directories atomically. Keep the previous contents until
// both installs and the preference write succeed. Never replace a user's folder.
struct Install {
    NSString *target, *stage;
    bool replaced = false, published = false;

    NSString *begin(NSString *destination)
    {
        target = destination;
        NSString *parent = target.stringByDeletingLastPathComponent;
        NSError *error = nil;
        if (![files() createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:&error])
            return error.localizedDescription;
        replaced = [files() fileExistsAtPath:target];
        if (replaced && !hasFiles(target, @[@".halo3-import"])) {
            return [NSString stringWithFormat:@"Move the existing %@ folder before importing, or choose it as an extracted folder.", target];
        }
        NSString *tmp = joinPath(parent, [@".halo3-import-" stringByAppendingString:NSUUID.UUID.UUIDString]);
        if (mkdir(tmp.fileSystemRepresentation, 0700)) return @(strerror(errno));
        stage = tmp;
        return nil;
    }

    NSString *publish()
    {
        if (!stage) return nil;
        NSError *error = nil;
        if (![@"1" writeToFile:joinPath(stage, @".halo3-import") atomically:YES encoding:NSUTF8StringEncoding error:&error])
            return error.localizedDescription;
        if (renamex_np(stage.fileSystemRepresentation, target.fileSystemRepresentation, replaced ? RENAME_SWAP : RENAME_EXCL))
            return @(strerror(errno));
        published = true;
        return nil;
    }

    ~Install()
    {
        if (published && renamex_np(target.fileSystemRepresentation, stage.fileSystemRepresentation,
                                    replaced ? RENAME_SWAP : RENAME_EXCL)) {
            fprintf(stderr, "Could not restore previous install at %s: %s\n", stage.fileSystemRepresentation, strerror(errno));
            return;
        }
        if (stage) [files() removeItemAtPath:stage error:nil];
    }
};

static volatile sig_atomic_t interrupted;
static void interruptSetup(int) { interrupted = 1; }

struct SetupLock {
    int fd = -1;
    FILE *log = nullptr;
    ~SetupLock()
    {
        if (log) fclose(log);
        if (fd >= 0) close(fd);
    }
};

@implementation H3Setup
- (instancetype)initWithData:(NSString *)data
{
    if (!(self = [super init])) return nil;
    _data = data;
    _dlc = joinPath(envPath("HALO3_DLC") ?: joinPath(data, @"dlc"), @"odst_mythic");
    NSString *ini = [NSString stringWithContentsOfFile:joinPath(data, @"launcher.ini") encoding:NSUTF8StringEncoding error:nil];
    NSString *saved = nil;
    _profile = @"Player 1";
    for (NSString *line in [ini componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if ([line hasPrefix:@"disc_path="]) saved = [line substringFromIndex:10];
        if ([line hasPrefix:@"profile="]) _profile = [line substringFromIndex:8];
        if ([line hasPrefix:@"skip_launcher="]) _skip = [line substringFromIndex:14].boolValue;
    }
    const char *profile = getenv("HALO3_PROFILE_NAME") ?: getenv("HALO3_GAMERTAG");
    if (profile && *profile) _profile = @(profile);

    NSString *override = envPath("HALO3_DISC");
    NSMutableArray *choices = [NSMutableArray array];
    if (override) [choices addObject:override];
    else {
        if (saved.length) [choices addObject:saved];
        [choices addObject:joinPath(data, @"disc")];
        [choices addObject:data];
        if (!getenv("HALO3_DATA")) {
            NSString *legacy = [NSUserDefaults.standardUserDefaults stringForKey:@"DiscFolder"];
            if (legacy.length) [choices addObject:legacy];
            NSString *dir = NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent;
            [choices addObject:joinPath(dir, @"disc")];
            [choices addObject:joinPath(dir, @"../../disc")];
        }
    }
    for (NSString *choice in choices) {
        NSString *root = discRoot([NSURL fileURLWithPath:choice].standardizedURL.path);
        if (hasFiles(root, baseFiles())) {
            _disc = root;
            break;
        }
    }
    return self;
}

- (BOOL)hasDLC { return installedDLC(_dlc); }

- (NSString *)savePreferences:(NSString *)disc
{
    NSMutableString *ini = [NSMutableString stringWithFormat:@"profile=%@\nskip_launcher=%d\noriginal_shaders=0\n",
                            self.profile, self.skip ? 1 : 0];
    if (disc && ![disc isEqual:joinPath(_data, @"disc")]) {
        if ([disc rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location != NSNotFound)
            return @"Choose a folder without line breaks in its name.";
        [ini appendFormat:@"disc_path=%@\n", disc];
    }
    NSError *error = nil;
    if (![ini writeToFile:joinPath(_data, @"launcher.ini") atomically:YES encoding:NSUTF8StringEncoding error:&error])
        return error.localizedDescription;
    return nil;
}

// The same process runner drives windowless preparation and the AppKit worker.
// Read both streams as the child runs, including lines split across pipe reads.
- (NSString *)run:(NSString *)name args:(NSArray *)arguments log:(FILE *)log line:(void (^)(NSString *))consume
{
    NSString *helper = joinPath(joinPath(NSBundle.mainBundle.bundlePath, @"Contents/Helpers"), name);
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:helper];
    task.arguments = arguments;
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = task.standardError = pipe;
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) return error.localizedDescription;
    struct pollfd channel = {pipe.fileHandleForReading.fileDescriptor, POLLIN, 0};
    char buffer[4096];
    NSMutableData *pending = [NSMutableData data];
    NSString *reason = nil;
    while (true) @autoreleasepool {
        if (self.cancelled || interrupted) {
            reason = @"Import cancelled.";
            break;
        }
        int ready = poll(&channel, 1, 75);
        if (!ready || (ready < 0 && errno == EINTR)) continue;
        ssize_t count = ready < 0 ? -1 : read(channel.fd, buffer, sizeof(buffer));
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) reason = @(strerror(errno));
        if (count <= 0) break;
        fwrite(buffer, 1, count, log);
        [pending appendBytes:buffer length:count];
        const char *bytes = (const char *)pending.bytes;
        size_t start = 0;
        for (size_t i = 0; i < pending.length; ++i) {
            if (bytes[i] != '\n') continue;
            NSString *line = [[NSString alloc] initWithBytes:bytes + start length:i - start encoding:NSUTF8StringEncoding];
            if (line) consume(line);
            start = i + 1;
        }
        if (start) [pending replaceBytesInRange:NSMakeRange(0, start) withBytes:nullptr length:0];
        if (pending.length > 65536) { reason = @"Invalid extractor output."; break; }
    }
    if (reason && task.running) [task terminate];
    [task waitUntilExit];
    if (reason) return reason;
    if (task.terminationStatus)
        return [name isEqual:@"xiso"] ? @"Check your Xbox 360 Halo 3 ISO and available space. See setup.log for details."
                                     : @"Choose Halo 3: ODST Disc 2 (Mythic). See setup.log for details.";
    return nil;
}

- (NSString *)installBase:(NSString *)source extra:(NSString *)extra detectODST:(BOOL)detect
{
    SetupLock lock;
    lock.fd = open(joinPath(_data, @".setup.lock").fileSystemRepresentation, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (lock.fd < 0) return @(strerror(errno));
    if (flock(lock.fd, LOCK_EX | LOCK_NB)) return @"Another launcher is preparing this data folder.";
    lock.log = fopen(joinPath(_data, @"setup.log").fileSystemRepresentation, "w");
    if (!lock.log) return @(strerror(errno));

    Install base, dlc;
    NSString *selected = self.disc;
    NSString *error = nil;
    BOOL directory = NO;
    if (source) {
        if (![files() fileExistsAtPath:source isDirectory:&directory]) return @"The selected disc could not be found.";
        self.progress(@"Checking disc", source.lastPathComponent, 0);
        if (directory) {
            source = discRoot(source);
            if (detect && hasFiles(source, @[@"maps/armory.map", @"maps/docks.map"])) {
                extra = source;
                source = nil;
            } else if (!hasFiles(source, baseFiles())) {
                return @"Choose the retail Halo 3 folder with default.xex and the campaign maps.";
            } else selected = source;
        } else {
            NSMutableSet *paths = [NSMutableSet set];
            error = [self run:@"xiso" args:@[@"list", source] log:lock.log line:^(NSString *line) {
                // xiso list emits a decimal byte count followed by the file path.
                NSScanner *scanner = [NSScanner scannerWithString:line];
                long long size;
                if ([scanner scanLongLong:&size] && size > 0) {
                    NSString *path = [line substringFromIndex:scanner.scanLocation];
                    [paths addObject:[path stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]];
                }
            }];
            if (error) return error;
            if (detect && [paths containsObject:@"maps/armory.map"] && [paths containsObject:@"maps/docks.map"]) {
                extra = source;
                source = nil;
            } else if (![[NSSet setWithArray:baseFiles()] isSubsetOfSet:paths]) {
                return @"Select the original Xbox 360 Halo 3 game disc. ODST Disc 2 only adds multiplayer maps.";
            }
        }
    }
    if (extra) {
        if ((error = dlc.begin(_dlc))) return error;
        self.progress(@"Importing ODST Disc 2", @"Reading multiplayer maps…", 0);
        error = [self run:@"extract-odst-dlc" args:@[discRoot(extra), dlc.stage] log:lock.log line:^(NSString *line) {
            int index, total;
            if (sscanf(line.UTF8String, "[%d/%d]", &index, &total) == 2 && total > 0)
                self.progress(@"Importing ODST Disc 2", line, 100 * index / total);
        }];
        if (error) return error;
        if (!installedDLC(dlc.stage)) return @"Incomplete multiplayer map package.";
    }
    if (source && !directory) {
        selected = joinPath(_data, @"disc");
        if ((error = base.begin(selected))) return error;
        error = [self run:@"xiso" args:@[@"extract", @"--progress", source, base.stage] log:lock.log line:^(NSString *line) {
            int percent, offset = 0;
            if (sscanf(line.UTF8String, "PROGRESS %d %n", &percent, &offset) == 1 && offset)
                self.progress(@"Extracting Halo 3", @(line.UTF8String + offset), percent);
        }];
        if (error) return error;
        if (!hasFiles(base.stage, baseFiles())) return @"Incomplete Halo 3 disc. Check the ISO and try again.";
    }
    if (self.cancelled || interrupted) return @"Import cancelled.";
    if ((error = base.publish()) || (error = dlc.publish()) || (error = [self savePreferences:selected]))
        return error;
    base.published = dlc.published = false;
    self.disc = selected;
    return nil;
}
@end

#include "../../sdk/runtime/config_host.h"
#include "../../sdk/runtime/port_config.h"
#include "../../sdk/xam/xam_profile.h"

static int fail(NSString *message)
{
    fprintf(stderr, "Halo 3: %s\n", message.UTF8String);
    return 1;
}

int h3_prepare_game(bool headless)
{
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    BOOL prepare = NO, show = NO, direct = NO, iso = NO;
    NSString *source = nil, *extra = nil;
    NSDictionary *settings = @{@"--data":@"HALO3_DATA", @"--dlc":@"HALO3_DLC", @"--config":@"HALO3_CONFIG",
                               @"--language":@"HALO3_LANGUAGE", @"--profile":@"HALO3_PROFILE_NAME",
                               @"--res":@"HALO3_RESOLUTION", @"--fps":@"HALO3_FPS", @"--window-mode":@"HALO3_WINDOW_MODE"};
    for (NSUInteger i = 1; i < args.count; ++i) {
        NSString *arg = args[i];
        if ([arg isEqual:@"--prepare"]) { prepare = YES; continue; }
        if ([arg isEqual:@"--setup"]) { show = YES; continue; }
        if ([arg isEqual:@"--play"]) { direct = YES; continue; }
        if ([arg isEqual:@"--help"] || [arg isEqual:@"-h"]) {
            puts("halo3 [--setup | --play | --prepare] [--iso FILE | --disc DIR] [--odst-dlc FILE_OR_DIR]\n"
                 "      [--data DIR] [--dlc DIR] [--config FILE] [--language CODE] [--profile NAME]\n"
                 "      [--res WIDTHxHEIGHT] [--fps LIMIT] [--window-mode MODE]");
            return 0;
        }
        if (![arg hasPrefix:@"--"]) continue; // LaunchServices arguments
        NSRange equals = [arg rangeOfString:@"="];
        NSString *value = nil;
        if (equals.location != NSNotFound) {
            value = [arg substringFromIndex:NSMaxRange(equals)];
            arg = [arg substringToIndex:equals.location];
        } else if (i+1 < args.count && ![args[i+1] hasPrefix:@"--"]) value = args[++i];
        if (!value.length) return fail([@"Missing value for " stringByAppendingString:arg]);
        if ([arg isEqual:@"--iso"] || [arg isEqual:@"--disc"]) {
            if (source) return fail(@"Select a single Halo 3 ISO or extracted folder.");
            iso = [arg isEqual:@"--iso"];
            source = [NSURL fileURLWithPath:value].standardizedURL.path;
            BOOL directory = NO;
            if (![files() fileExistsAtPath:source isDirectory:&directory] || directory == iso)
                return fail(iso ? @"--iso requires an ISO file." : @"--disc requires an extracted disc folder.");
        } else if ([arg isEqual:@"--odst-dlc"]) extra = [NSURL fileURLWithPath:value].standardizedURL.path;
        else if (settings[arg]) setenv([settings[arg] UTF8String], value.UTF8String, 1);
        else return fail([@"Unknown option " stringByAppendingString:arg]);
    }

    NSString *managed = envPath("RECOMPLAUNCHER_DATA");
    if (managed) setenv("HALO3_DATA", managed.fileSystemRepresentation, 0);
    const bool automatic = !headless && !getenv("HALO3_WINDOW") && !getenv("HALO3_DISC");
    if (!prepare) {
        if (envPath("HALO3_DATA") && !headless && !getenv("HALO3_CONFIG"))
            setenv("HALO3_CONFIG", joinPath(envPath("HALO3_DATA"), @"halo3.ini").fileSystemRepresentation, 1);
        port_config_init();
    }
    if (!prepare && !source && !extra && !show && !direct &&
        ![NSBundle.mainBundle.bundlePath.pathExtension isEqual:@"app"]) return -1;
    char home[4096];
    NSString *data = envPath("HALO3_DATA");
    if (!data && port_config_host_config_directory(home, sizeof(home))) data = @(home);
    if (!data) return fail(@"Cannot locate the Halo 3 data folder.");
    NSError *error = nil;
    if (![files() createDirectoryAtPath:data withIntermediateDirectories:YES attributes:nil error:&error])
        return fail(error.localizedDescription);
    H3Setup *setup = [[H3Setup alloc] initWithData:data];
    if (!port_profile_gamertag_valid(setup.profile.UTF8String)) setup.profile = @"Player 1";
    if (source && !iso && !prepare) {
        NSString *root = discRoot(source);
        if (!hasFiles(root, baseFiles())) return fail(@"Choose the extracted retail Halo 3 disc folder.");
        setup.disc = root;
        source = nil;
        if (!extra) direct = YES;
    }
    BOOL shift = !headless && (NSEvent.modifierFlags & NSEventModifierFlagShift);
    if (!headless && (show || shift || (!direct && (source || extra || !setup.disc || (automatic && !setup.skip))))) {
        if (!h3_run_launcher(setup, source, extra)) return 0;
    } else if (prepare || source || extra) {
        if (!source && !setup.disc) return fail(@"Select a Halo 3 ISO or extracted folder.");
        setup.progress = ^(NSString *stage, NSString *detail, int percent) {
            printf("PROGRESS %d %s %s\n", percent, stage.UTF8String, detail.UTF8String);
            fflush(stdout);
        };
        auto previousInt = signal(SIGINT, interruptSetup);
        auto previousTerm = signal(SIGTERM, interruptSetup);
        NSString *reason = [setup installBase:source extra:extra detectODST:NO];
        signal(SIGINT, previousInt);
        signal(SIGTERM, previousTerm);
        if (reason) return fail(reason);
        if (prepare) {
            if (![@"1" writeToFile:joinPath(data, @"setup.ready") atomically:YES encoding:NSUTF8StringEncoding error:&error])
                return fail(error.localizedDescription);
            puts("PROGRESS 100 Ready to play");
            return 0;
        }
    }
    if (!setup.disc) return fail(@"Missing Halo 3 data. Open Setup or use --iso or --disc.");
    setenv("HALO3_DISC", setup.disc.fileSystemRepresentation, 1);
    if ([setup.profile caseInsensitiveCompare:@"Player 1"] != NSOrderedSame) {
        setenv("HALO3_PROFILE_NAME", setup.profile.UTF8String, 1);
        setenv("HALO3_GAMERTAG", setup.profile.UTF8String, 1);
    } else {
        unsetenv("HALO3_PROFILE_NAME");
        unsetenv("HALO3_GAMERTAG");
    }
    return -1;
}
