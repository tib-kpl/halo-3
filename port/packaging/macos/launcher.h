#pragma once
#import <Foundation/Foundation.h>

// Called on the AppKit thread before starting the game. A negative result
// continues into the game, otherwise main exits with the returned status.
int h3_prepare_game(bool headless);

@interface H3Setup : NSObject
@property(nonatomic, copy) NSString *data, *dlc, *profile;
@property(nonatomic) BOOL skip;
@property(atomic, copy) NSString *disc;
@property(atomic) BOOL cancelled;
@property(nonatomic, copy) void (^progress)(NSString *stage, NSString *detail, int percent);
- (instancetype)initWithData:(NSString *)data;
- (NSString *)savePreferences:(NSString *)disc;
- (NSString *)installBase:(NSString *)source extra:(NSString *)extra detectODST:(BOOL)detect;
- (BOOL)hasDLC;
@end

static inline NSString *joinPath(NSString *dir, NSString *path)
{
    return [dir stringByAppendingPathComponent:path];
}
static inline NSString *envPath(const char *name)
{
    const char *value = getenv(name);
    return value && *value ? [NSURL fileURLWithPath:@(value)].standardizedURL.path : nil;
}

BOOL h3_run_launcher(H3Setup *setup, NSString *source, NSString *extra);
