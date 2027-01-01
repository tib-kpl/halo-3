#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <QuartzCore/CABase.h>
#import <Foundation/Foundation.h>
#include "metal_internal.h"
#include "../../shaders/shader_pack.h"
#include <memory>
#include <time.h>
extern "C" {
#include "../runtime/port_window.h"
#include "../runtime/port_runtime.h"
}
#ifdef HALO3_METAL_STRESS
#include "metal_stress.h"
#endif

namespace h3metal {
constexpr unsigned slots = 3;
constexpr size_t slice = 64 * 1024;
struct Probe {
    id<MTLBuffer> upload;
    id<MTLLibrary> library;
    NSMutableDictionary<NSNumber *, id<MTLFunction>> *functions;
    id<MTLRenderPipelineState> pipeline;
    id<MTLTexture> depth;
    size_t cursor = 0;
};
void report(NSError *error)
{
    if (error) { port_write_error(error.localizedDescription.UTF8String); port_write_error("\n"); }
}

bool make_pipeline(Metal &m, NSString *path)
{
    NSError *error = nil;
    if ([path.pathExtension isEqualToString:@"metal"]) {
        NSString *source = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&error];
        if (source) m.probe->library = [m.device newLibraryWithSource:source options:nil error:&error];
    } else {
        m.probe->library = [m.device newLibraryWithURL:[NSURL fileURLWithPath:path] error:&error];
    }
    if (!m.probe->library) { report(error); return false; }
    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
    p.vertexFunction = [m.probe->library newFunctionWithName:@"h3_rect"];
    p.fragmentFunction = [m.probe->library newFunctionWithName:@"h3_rect_color"];
    if (!p.vertexFunction || !p.fragmentFunction) return false;
    p.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    p.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    id<MTLBinaryArchive> archive;
    NSURL *archiveURL;
    NSFileManager *fs = NSFileManager.defaultManager;
    NSURL *cache = [[fs URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject
                    URLByAppendingPathComponent:@"Halo3" isDirectory:YES];
    if ([fs createDirectoryAtURL:cache withIntermediateDirectories:YES attributes:nil error:nil]) {
        archiveURL = [cache URLByAppendingPathComponent:@"metal3-pipelines.bin"];
        MTLBinaryArchiveDescriptor *desc = [MTLBinaryArchiveDescriptor new];
        if ([fs fileExistsAtPath:archiveURL.path]) desc.url = archiveURL;
        archive = [m.device newBinaryArchiveWithDescriptor:desc error:nil];
        if (!archive && desc.url) { desc.url = nil; archive = [m.device newBinaryArchiveWithDescriptor:desc error:nil]; }
        if (archive && [archive addRenderPipelineFunctionsWithDescriptor:p error:nil]) {
            p.binaryArchives = @[archive];
            NSURL *tmp = [cache URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
            if ([archive serializeToURL:tmp error:nil]) {
                if (rename(tmp.fileSystemRepresentation, archiveURL.fileSystemRepresentation)) [fs removeItemAtURL:tmp error:nil];
            }
        }
    }
    m.probe->pipeline = [m.device newRenderPipelineStateWithDescriptor:p error:&error];
    report(error);
    return m.probe->pipeline != nil;
}

gpu_result wait_slot(s_gpu_backend *gpu, uint32_t slot)
{
    Metal &m = state(gpu);
    if (slot >= gpu->caps.frames_in_flight) return k_gpu_error;
    [m.pending[slot] waitUntilCompleted];
    if (m.pending[slot].error) { report(m.pending[slot].error); return k_gpu_device_lost; }
    if (m.pending[slot]) {
        m.stats.gpu_frame_ms = 1000.f * (m.pending[slot].GPUEndTime - m.pending[slot].GPUStartTime);
        if (m.profile) finish_profile(m, slot);
        m.pending[slot] = nil;
    }
    return k_gpu_ok;
}
gpu_result begin(s_gpu_backend *gpu)
{
    Metal &m = state(gpu);
    if (wait_slot(gpu, m.frame) != k_gpu_ok) return k_gpu_device_lost;
    if (m.commands) return k_gpu_error;
    m.texture_offset = 0;
    m.frame_aa = 0;
    reset_draws(m);
    if (!begin_queries(m)) return k_gpu_out_of_memory;
    if (m.probe) m.probe->cursor = 0;
    m.frame_pool = open_frame_pool();
    m.commands = [m.queue commandBuffer];
    if (!m.commands) {
        close_frame_pool(m.frame_pool);
        m.frame_pool = nullptr;
        return k_gpu_device_lost;
    }
    if (m.profile) begin_profile(m);
    return k_gpu_ok;
}
// CPU writes only the current completed frame slot. Offsets serve both
// setVertexBuffer and direct GPU pointers in Metal 3 argument buffers.
bool allocate(Metal &m, size_t n, size_t &offset)
{
    size_t start = (m.probe->cursor + 255) & ~size_t(255);
    if (n > slice - start) return false;
    offset = slice * m.frame + start;
    m.probe->cursor = start + n;
    return true;
}
gpu_result surface(s_gpu_backend *gpu, uint32_t system, void *, uintptr_t native)
{
    if (system != k_gpu_window_system_metal || !native) return k_gpu_unsupported;
    Metal &m = state(gpu);
    m.layer = (__bridge CAMetalLayer *)(void *)native;
    m.layer.device = m.device;
    m.layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    m.layer.framebufferOnly = !m.probe; // Only the validation pass reads back the drawable.
    return k_gpu_ok;
}
gpu_result acquire(s_gpu_backend *gpu, uint32_t *index)
{
    Metal &m = state(gpu);
    const uint64_t start = (m.profile || m.trace_present) ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0;
    m.drawable = [m.layer nextDrawable];
    if (start) {
        m.drawable_wait_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start;
        if (m.profile) profile_drawable(m, m.drawable_wait_ns);
    }
    if (!m.drawable) return k_gpu_not_ready;
    if (index) *index = m.frame;
    return k_gpu_ok;
}
gpu_result present(s_gpu_backend *gpu)
{
    Metal &m = state(gpu);
    // The frontend presents after frame_end. Metal requires the present
    // to be scheduled on the command buffer before commit.
    if (!m.presented) return k_gpu_not_ready;
    m.presented = false;
    return k_gpu_ok;
}
gpu_result end(s_gpu_backend *gpu, uint32_t wait)
{
    Metal &m = state(gpu);
    if (!m.commands) return k_gpu_error;
    end_exports(m);
    gpu_cmd_end_rendering(gpu);
    unsigned slot = m.frame;
    m.presented = m.drawable != nil;
#ifdef HALO3_METAL_STRESS
    if (m.stress) m.stress->pace(m);
#endif
    if (m.drawable && m.trace_present) {
        // A submitted drawable can be skipped. Capture only scalars here:
        // Metal can invoke the handler after the renderer has been destroyed.
        const double submitted = CACurrentMediaTime();
        const double wait_ms = m.drawable_wait_ns * 1e-6;
        const unsigned aa = m.frame_aa;
        const int focused = port_window_is_focused();
        [m.drawable addPresentedHandler:^(id<MTLDrawable> drawable) {
            char line[192];
            snprintf(line, sizeof(line), "Metal present %llu submit %.6f shown %.6f wait %.3f aa %u focused %d\n",
                     (unsigned long long)drawable.drawableID, submitted, drawable.presentedTime, wait_ms, aa, focused);
            port_write_error(line);
        }];
    }
    if (m.drawable) [m.commands presentDrawable:m.drawable];
    m.pending[slot] = m.commands;
    [m.commands commit];
    m.frame = (slot + 1) % gpu->caps.frames_in_flight;
    m.drawable = nil;
    m.commands = nil;
    close_frame_pool(m.frame_pool);
    m.frame_pool = nullptr;
    return wait ? wait_slot(gpu,slot) : k_gpu_ok;
}
bool draw(Metal &m, size_t &readback)
{
    id<MTLTexture> color = m.drawable.texture;
    if (!m.probe->depth || m.probe->depth.width != color.width || m.probe->depth.height != color.height) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
            width:color.width height:color.height mipmapped:NO];
        d.storageMode = MTLStorageModeMemoryless;
        d.usage = MTLTextureUsageRenderTarget;
        m.probe->depth = [m.device newTextureWithDescriptor:d];
        if (!m.probe->depth) return false;
    }
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = color;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0.02,0.05,0.09,1);
    pass.depthAttachment.texture = m.probe->depth;
    pass.depthAttachment.loadAction = MTLLoadActionClear;
    pass.depthAttachment.storeAction = MTLStoreActionDontCare;
    pass.depthAttachment.clearDepth = 1;
    static const float vertices[][8] = {
        {-.6f,-.5f,0,1, 0,1,0,1}, {-.6f,.5f,0,1, 0,1,0,1}, {.6f,-.5f,0,1, 0,1,0,1}
    };
    size_t v, args;
    if (!allocate(m,sizeof(vertices),v) || !allocate(m,sizeof(uint64_t),args) || !allocate(m,256,readback))
        return false;
    char *cpu = (char *)m.probe->upload.contents;
    memcpy(cpu + v, vertices, sizeof(vertices));
    *(uint64_t *)(cpu + args) = m.probe->upload.gpuAddress + v;
    id<MTLRenderCommandEncoder> enc = [m.commands renderCommandEncoderWithDescriptor:pass];
    if (!enc) return false;
    [enc setRenderPipelineState:m.probe->pipeline];
    [enc useResource:m.probe->upload usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
    [enc setVertexBuffer:m.probe->upload offset:args atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    [enc endEncoding];
    id<MTLBlitCommandEncoder> blit = [m.commands blitCommandEncoder];
    // In the synthesized corner, outside the triangle of the three inputs.
    [blit copyFromTexture:color sourceSlice:0 sourceLevel:0
        sourceOrigin:MTLOriginMake(color.width * 7/10,color.height * 3/10,0) sourceSize:MTLSizeMake(1,1,1)
        toBuffer:m.probe->upload destinationOffset:readback destinationBytesPerRow:256 destinationBytesPerImage:256];
    [blit endEncoding];
    return true;
}

gpu_result idle(s_gpu_backend *gpu)
{
    for (unsigned i = 0; i < gpu->caps.frames_in_flight; ++i)
        if (wait_slot(gpu, i) != k_gpu_ok) return k_gpu_device_lost;
    return k_gpu_ok;
}

s_gpu_buffer *make_buffer(s_gpu_backend *gpu, uint32_t size, uint32_t, uint32_t)
{
    if (!size) return nullptr;
    ++state(gpu).stats.memory_allocations;
    id<MTLBuffer> resource = [state(gpu).device newBufferWithLength:size options:MTLResourceStorageModeShared];
    if (!resource) return nullptr;
    return reinterpret_cast<s_gpu_buffer *>(new (std::nothrow) Buffer{resource});
}
Buffer *buffer(s_gpu_buffer *b) { return reinterpret_cast<Buffer *>(b); }

gpu_result transfer(s_gpu_buffer *b, uint32_t offset, uint32_t len, void *data, bool upload)
{
    id<MTLBuffer> r = resource(b);
    if (!r || offset > r.length || len > r.length-offset) return k_gpu_error;
    void *mapped = (char *)r.contents + offset;
    if (upload) memcpy(mapped,data,len);
    else memcpy(data,mapped,len);
    return k_gpu_ok;
}

gpu_shader load_xenos(s_gpu_backend *gpu, s_shader_pack *pack, uint32_t index)
{
    if (!state(gpu).probe || shader_pack_version(pack) != SHADER_PACK_VERSION_XENOS || index >= shader_pack_module_count(pack))
        return GPU_NULL_HANDLE;
    Metal &m = state(gpu);
    uint64_t key = shader_pack_module_hash(pack, index);
    @synchronized (m.probe->functions) {
        id<MTLFunction> shader = m.probe->functions[@(key)];
        if (!shader) {
            NSString *name = [NSString stringWithFormat:@"h3_module_%016llx", (unsigned long long)key];
            shader = [m.probe->library newFunctionWithName:name];
            if (!shader) return GPU_NULL_HANDLE;
            m.probe->functions[@(key)] = shader;
        }
        return (gpu_shader)(__bridge void *)shader;
    }
}

const s_gpu_backend_ops &operations()
{
    static const s_gpu_backend_ops ops = [] {
        s_gpu_backend_ops o = {};
        install_render(o);
        install_draws(o);
        install_images(o);
        install_pipelines(o);
        o.destroy = [](s_gpu_backend *gpu) {
            if (state(gpu).commands) end(gpu, 0);
            idle(gpu);
            delete &state(gpu);
        };
        o.get_stats = [](const s_gpu_backend *g, s_gpu_stats *out) { *out = state(g).stats; };
        o.view_epoch = [](const s_gpu_backend *g) { return state(g).view_epoch; };
        o.pipelines_created = [](const s_gpu_backend *g) { return state(g).pipelines_created.load(); };
        o.get_pipeline_cache = [](s_gpu_backend *, void *, size_t *n) -> gpu_result {
            *n = 0;
            return k_gpu_unsupported;
        };
        o.set_checkpoint_describe = [](s_gpu_backend *, gpu_checkpoint_describe_function, void *) {};
        o.cmd_checkpoint = [](s_gpu_backend *, const void *) {};
        // Default Metal resources are hazard tracked. End the active
        // encoder to make render writes visible to a later compute/blit pass.
        o.cmd_memory_barrier = [](s_gpu_backend *g) {
            gpu_cmd_end_rendering(g);
            ++state(g).stats.barriers;
        };
        o.wait_idle = idle;
        o.frame_index = [](const s_gpu_backend *g) { return reinterpret_cast<const Metal *>(g)->frame; };
        o.frame_begin = begin; o.frame_end = end; o.frame_wait = wait_slot;
        o.surface_create = surface;
        o.surface_destroy = [](s_gpu_backend *g) { state(g).layer = nil; };
        o.swapchain_create = [](s_gpu_backend *g, uint32_t, uint32_t, uint32_t vsync) -> gpu_result {
            if (!state(g).layer) return k_gpu_surface_lost;
            state(g).layer.displaySyncEnabled = vsync != 0;
            if (getenv("HALO3_FRAME_STATS") || state(g).trace_present) {
                CAMetalLayer *layer = state(g).layer;
                char line[160];
                snprintf(line, sizeof(line), "Metal layer sync %d, transaction %d, drawables %lu, frames in flight %u\n",
                         layer.displaySyncEnabled, layer.presentsWithTransaction,
                         (unsigned long)layer.maximumDrawableCount, g->caps.frames_in_flight);
                port_write_error(line);
            }
            return k_gpu_ok;
        };
        o.swapchain_destroy = [](s_gpu_backend *g) { state(g).drawable = nil; };
        o.swapchain_acquire = acquire; o.swapchain_present = present;
        o.pack_xenos_module = load_xenos;
        // Signal just after the export blit. A CPU water-event lock can then
        // consume its snapshot while the GPU renders the rest of the frame.
        o.cmd_export_snapshot = [](s_gpu_backend *gpu, s_gpu_buffer *src, s_gpu_buffer *dst,
                                   uint32_t bytes) -> uint32_t {
            Metal &m = state(gpu);
            if (!m.commands || m.encoder || !bytes || bytes > resource(src).length || bytes > resource(dst).length)
                return 0;
            auto &b = *buffer(dst);
            if (!b.copied) b.copied = [m.device newSharedEvent];
            if (!b.copied) return 0;
            end_exports(m);
            auto blit = m.profile ? profile_blit(m, "export-snapshot", bytes, 1) : [m.commands blitCommandEncoder];
            if (!blit) return 0;
            [blit copyFromBuffer:resource(src) sourceOffset:0 toBuffer:b.resource destinationOffset:0 size:bytes];
            [blit endEncoding];
            [m.commands encodeSignalEvent:b.copied value:++b.generation];
            return 1;
        };
        o.wait_export_snapshot = [](s_gpu_backend *, s_gpu_buffer *dst) -> uint32_t {
            auto &b = *buffer(dst);
            return b.copied && (b.copied.signaledValue >= b.generation ||
                                [b.copied waitUntilSignaledValue:b.generation timeoutMS:50]);
        };
        o.buffer_create = make_buffer;
        o.buffer_destroy = [](s_gpu_backend *, s_gpu_buffer *b) { delete buffer(b); };
        o.buffer_retire = o.buffer_destroy; // normal command buffers retain referenced Metal resources
        o.buffer_mapped = [](const s_gpu_backend *, const s_gpu_buffer *b) { return resource(b).contents; };
        o.buffer_invalidate = [](s_gpu_backend *, s_gpu_buffer *) {}; // CPU/GPU shared storage is coherent
        o.buffer_download = [](s_gpu_backend *, s_gpu_buffer *b, uint32_t off, void *dst, uint32_t n) {
            return transfer(b,off,n,dst,false);
        };
        o.buffer_upload = [](s_gpu_backend *, s_gpu_buffer *b, uint32_t off, const void *src, uint32_t n) {
            return transfer(b,off,n,const_cast<void *>(src),true);
        };
        o.buffer_device_address = [](const s_gpu_backend *, const s_gpu_buffer *b, uint32_t *lo,uint32_t *hi) {
            uint64_t address = resource(b).gpuAddress;
            *lo = uint32_t(address); *hi = uint32_t(address >> 32);
        };
        return o;
    }();
    return ops;
}
}

using namespace h3metal;

extern "C" gpu_result metal_gpu_backend_create(const s_gpu_backend_create_info *info, s_gpu_backend **out)
{
    *out = nullptr;
    if (!info || (!info->presentation_only && (info->xenos_features ||
        (info->shader_abi && info->shader_abi != SHADER_PACK_VERSION)))) {
        port_write_error("Metal: select the Performance shader pack (H3SP v2).\n");
        return k_gpu_unsupported;
    }
    std::unique_ptr<Metal> m(new (std::nothrow) Metal{});
    if (!m) return k_gpu_out_of_memory;
    m->device = MTLCreateSystemDefaultDevice();
    const char *trace = getenv("HALO3_METAL_PRESENT_TRACE");
    m->trace_present = trace && strcmp(trace, "1") == 0;
    if (![m->device supportsFamily:MTLGPUFamilyMetal3] || !m->device.hasUnifiedMemory ||
        m->device.argumentBuffersSupport < MTLArgumentBuffersTier2) return k_gpu_unsupported;
    m->queue = [m->device newCommandQueue];
    if (!m->queue) return k_gpu_out_of_memory;
    if (info->presentation_only) {
        m->probe = std::make_shared<Probe>();
        m->probe->upload = [m->device newBufferWithLength:slice * slots options:MTLResourceStorageModeShared];
        if (!m->probe->upload) return k_gpu_out_of_memory;
        m->probe->functions = [NSMutableDictionary dictionary];
    }
    m->stats.gpu_frame_ms = -1;
    m->api.ops = &operations();
    m->api.caps.kind = k_gpu_backend_metal;
    m->api.caps.name = "metal";
    m->api.caps.api_name = "Metal";
    m->api.caps.api_major = 3;
    // The game reads an exposure resolve two frames later. With three queued
    // frames this becomes a periodic mid-frame wait, followed by a short frame.
    // Retire the oldest command buffer at frame begin for steadier pacing.
    m->api.caps.frames_in_flight = info->frames_in_flight && info->frames_in_flight <= GPU_FRAMES_MAX
        ? info->frames_in_flight : (info->presentation_only ? slots : 2u);
    if (!info->presentation_only) init_profile(*m);
#ifdef HALO3_METAL_STRESS
    if (!info->presentation_only && !info->compile_only) {
        if (const char *limits = getenv("HALO3_METAL_STRESS"))
            m->stress = std::make_shared<Stress>(limits);
    }
#endif
    m->api.caps.shader_module_format = SHADER_PACK_MODULE_FORMAT_SPIRV;
    m->api.caps.depth_stencil_format = k_gpu_format_d32_sfloat_s8_uint;
    m->api.caps.uniform_offset_alignment = 256;
    m->api.caps.clip_distance = 1;
    m->api.caps.point_sprites = 1;
    m->api.caps.full_draw_index = 1;
    m->api.caps.sampler_mirror_clamp_to_edge = 1;
    m->api.caps.max_stage_sampled_images = 128;
    m->api.caps.max_stage_samplers = 16;
    m->api.caps.max_stage_uniform_buffers = 14;
    m->api.caps.max_bind_groups = 2;
    snprintf(m->api.caps.device_name,sizeof(m->api.caps.device_name),"%s",m->device.name.UTF8String);
    m->api.frame_index_ptr = &m->frame;
    const char *prewarm = getenv("HALO3_PIPELINE_PREWARM");
    if (!info->presentation_only && !info->compile_only && (!prewarm || strcmp(prewarm, "0") != 0))
        prewarm_helpers(*m);
    *out = &m.release()->api;
    return k_gpu_ok;
}

extern "C" int port_metal_smoke(const char *library, const char *pack_path)
{
    s_gpu_backend_create_info info = {};
    info.presentation_only = 1;
    s_gpu_backend *gpu;
    if (gpu_backend_create(k_gpu_backend_metal, &info, &gpu) != k_gpu_ok) return 1;
    std::unique_ptr<s_gpu_backend, decltype(&gpu_backend_destroy)> owner(gpu, gpu_backend_destroy);
    Metal &m = state(gpu);
    if (!make_pipeline(m, [NSString stringWithUTF8String:library])) return 1;
    if (pack_path) {
        s_shader_pack *pack = shader_pack_open(pack_path);
        bool loaded = pack && gpu_pack_xenos_module(gpu, pack, 0);
        shader_pack_close(pack);
        if (!loaded) {
            port_write_error("Metal: the library did not supply module zero of the selected Xenos pack.\n");
            return 1;
        }
    }
    if (!port_window_open("Halo 3 Metal", 640, 360) ||
        gpu_surface_create(&m.api, port_window_system(), nullptr, port_window_native_window()) != k_gpu_ok) return 1;
    size_t samples[slots] = {};
    for (unsigned i = 0; i < 120; ++i) { @autoreleasepool {
        unsigned slot = m.frame, image;
        if (!port_window_pump() || gpu_frame_begin(&m.api) != k_gpu_ok) return 1;
        if (i >= slots && ((const uint8_t *)m.probe->upload.contents)[samples[slot]+1] != 255) return 1;
        if (gpu_swapchain_acquire(&m.api,&image) != k_gpu_ok || !draw(m,samples[slot]) ||
            gpu_frame_end(&m.api,0) != k_gpu_ok || gpu_swapchain_present(&m.api) != k_gpu_ok) return 1;
    }}
    for (unsigned i = 0; i < slots; ++i)
        if (wait_slot(&m.api,i) != k_gpu_ok || ((const uint8_t *)m.probe->upload.contents)[samples[i]+1] != 255) return 1;
    port_write_error("Metal: 120 presented frames passed rectangle expansion and color readback.\n");
    return 0;
}
