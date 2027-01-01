#pragma once

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include "gpu_backend.h"
#include <atomic>
#include <memory>

namespace h3metal {
struct PipelineCache;
struct DrawState;
struct ImageState;
struct RenderState;
struct Probe;
struct Profile;
// A depth image can contain both foliage and alpha-tested standard materials.
// A draw in one family must never authorize a lighting shortcut for the other.
enum class Cutout : uint8_t { foliage, material };
struct CutoutCoverage {
    uint64_t foliage = 0, material = 0;
    uint64_t &operator[](Cutout type) { return type == Cutout::foliage ? foliage : material; }
};

struct Metal {
    s_gpu_backend api = {};
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    CAMetalLayer *layer;
    id<CAMetalDrawable> drawable;
    id<MTLCommandBuffer> commands, pending[GPU_FRAMES_MAX];
    id<MTLBuffer> texture_uploads[GPU_FRAMES_MAX];
    size_t texture_offset = 0;
    id<MTLRenderCommandEncoder> encoder;
    uint64_t frame_serial = 0;
    CutoutCoverage *pass_coverage = nullptr; // metadata on the active depth image
    id<MTLComputeCommandEncoder> exports;
    uint32_t frame = 0, width = 0, height = 0;
    uint32_t view_epoch = 1;
    std::atomic<uint32_t> pipelines_created{0};
    s_gpu_stats stats = {};
    std::shared_ptr<PipelineCache> pipelines;
    std::shared_ptr<DrawState> draws;
    std::shared_ptr<ImageState> images;
    std::shared_ptr<RenderState> render;
    std::shared_ptr<Probe> probe;
    std::shared_ptr<Profile> profile;
#ifdef HALO3_METAL_STRESS
    std::shared_ptr<struct Stress> stress;
#endif
    bool profile_first_draw = false;
    bool profile_draws = false;
    void *frame_pool = nullptr;
    bool presented = false;
    bool trace_present = false;
    unsigned frame_aa = 0;
    uint64_t drawable_wait_ns = 0;
};

inline void end_exports(Metal &m)
{
    if (!m.exports) return;
    [m.exports endEncoding];
    m.exports = nil;
}

inline Metal &state(s_gpu_backend *gpu) { return *reinterpret_cast<Metal *>(gpu); }
inline const Metal &state(const s_gpu_backend *gpu) { return *reinterpret_cast<const Metal *>(gpu); }
struct Buffer {
    id<MTLBuffer> resource;
    id<MTLSharedEvent> copied = nil;
    uint64_t generation = 0;
};
// Keep the lookup visible to ARC so encoder and descriptor writes can
// borrow a live buffer without an autorelease on every argument.
inline id<MTLBuffer> resource(const s_gpu_buffer *b)
{
    return b ? reinterpret_cast<const Buffer *>(b)->resource : nil;
}

id<MTLTexture> texture(const s_gpu_image *image);
CutoutCoverage &cutout_coverage(s_gpu_image *depth);
id<MTLFunction> image_function(Metal &m, const uint32_t *code, size_t words, NSString *entry);
MTLPixelFormat pixel_format(uint32_t format);
void report(NSError *error);
void init_profile(Metal &m);
void begin_profile(Metal &m);
void finish_profile(Metal &m, unsigned slot);
bool profile_render(Metal &m, MTLRenderPassDescriptor *pass, const char *label, uint32_t w, uint32_t h,
                    uint32_t *visibility_cursor = nullptr);
void profile_draw(Metal &m, const char *shader, uint32_t module, uint64_t vertices);
void profile_drawable(Metal &m, uint64_t nanoseconds);
void profile_upload(Metal &m, size_t bytes);
id<MTLComputeCommandEncoder> profile_compute(Metal &m, const char *label, uint32_t w, uint32_t h,
                                            MTLDispatchType type = MTLDispatchTypeSerial);
id<MTLBlitCommandEncoder> profile_blit(Metal &m, const char *label, uint32_t w, uint32_t h);
void *open_frame_pool();
void close_frame_pool(void *pool);
bool begin_queries(Metal &m);
void prewarm_helpers(Metal &m);
void prewarm_clears(Metal &m);
void install_render(s_gpu_backend_ops &ops);
void install_pipelines(s_gpu_backend_ops &ops);
void install_images(s_gpu_backend_ops &ops);
void install_draws(s_gpu_backend_ops &ops);
void reset_draws(Metal &m);
void reset_draw_view(Metal &m);
void restore_draw_view(Metal &m);
}
