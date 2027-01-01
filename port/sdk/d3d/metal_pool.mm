// A screenshot readback can submit a render thread's frame from another
// thread. Cocoa pools belong to the thread that pushed them. If submission
// moves, drain on the owner's next frame or when that thread exits.
#import <Foundation/Foundation.h>

namespace h3metal {
namespace {
struct FramePool {
    NSAutoreleasePool *pool = nil;

    void drain()
    {
        NSAutoreleasePool *old = pool;
        pool = nil;
        [old drain];
    }

    ~FramePool() { drain(); }
};
thread_local FramePool local_pool;
}

void *open_frame_pool()
{
    local_pool.drain();
    local_pool.pool = [[NSAutoreleasePool alloc] init];
    return local_pool.pool;
}

void close_frame_pool(void *pool)
{
    if (pool == local_pool.pool)
        local_pool.drain();
}
}
