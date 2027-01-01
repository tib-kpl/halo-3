// Metal render passes for the shared Xenos frontend. Targets persist across
// encoders because the game may sample or resolve any attachment afterwards.
#include "metal_internal.h"
#include "attachment_load_spirv.h"
#include "../runtime/port_runtime.h"
#include <algorithm>
#include <array>
#include <map>
#include <vector>

namespace h3metal {
namespace {
constexpr uint32_t max_samples = 8192; // Metal's 64 KiB visibility result buffer
struct Query { uint32_t first, count; };
struct Visibility {
    id<MTLBuffer> buffer;
    uint32_t serial = 0, cursor = 0;
    std::vector<Query> queries;
};
using ClearKey = std::array<uint32_t, GPU_MAX_COLOR_ATTACHMENTS + 2>;
// Four color formats, combined depth/stencil format, then the fragment
// shader variant (output slot and copy or PWL direction).
using LoadKey = std::array<uint32_t, GPU_MAX_COLOR_ATTACHMENTS + 2>;
}

struct RenderState {
    MTLRenderPassDescriptor *pass;
    Visibility visibility[GPU_FRAMES_MAX];
    uint32_t serial = 0;
    bool active = false;
    std::map<ClearKey, id<MTLRenderPipelineState>> clears;
    id<MTLLibrary> clear_shaders[1u << GPU_MAX_COLOR_ATTACHMENTS];
    id<MTLDepthStencilState> clear_depth[4];
    std::map<LoadKey, id<MTLRenderPipelineState>> loads;
    id<MTLFunction> load_vertex, load_fragment[6];
};

bool begin_queries(Metal &m)
{
    if (!m.render) m.render = std::make_shared<RenderState>();
    RenderState &r = *m.render;
    Visibility &v = r.visibility[m.frame];
    if (!v.buffer)
        v.buffer = [m.device newBufferWithLength:max_samples * sizeof(uint64_t) options:MTLResourceStorageModeShared];
    if (!v.buffer) return false;
    memset(v.buffer.contents, 0, v.cursor * sizeof(uint64_t));
    v.queries.clear();
    v.cursor = 0;
    v.serial = ++r.serial;
    r.active = false;
    return true;
}

namespace {
// One query may span multiple render passes. Metal writes a separate
// counter for each interval; combine them once the frame has completed.
void resume_query(Metal &m)
{
    Visibility &v = m.render->visibility[m.frame];
    if (!m.render->active || !m.encoder || v.cursor == max_samples) return;
    [m.encoder setVisibilityResultMode:MTLVisibilityResultModeCounting offset:v.cursor++ * sizeof(uint64_t)];
    ++v.queries.back().count;
}

int start_query(s_gpu_backend *gpu, uint32_t *serial, uint32_t *record)
{
    Metal &m = state(gpu);
    if (!m.commands || m.render->active) return 0;
    Visibility &v = m.render->visibility[m.frame];
    if (v.cursor == max_samples) return 0;
    *serial = v.serial;
    *record = (uint32_t)v.queries.size();
    v.queries.push_back({v.cursor, 0});
    m.render->active = true;
    resume_query(m);
    return 1;
}

int query_result(s_gpu_backend *gpu, uint32_t serial, uint32_t index, uint64_t *out)
{
    Metal &m = state(gpu);
    *out = 0;
    for (unsigned i = 0; i < gpu->caps.frames_in_flight; ++i) {
        const Visibility &v = m.render->visibility[i];
        if (v.serial != serial || index >= v.queries.size()) continue;
        if ((i == m.frame && m.commands) ||
            (m.pending[i] && m.pending[i].status < MTLCommandBufferStatusCompleted)) return 0;
        const Query &q = v.queries[index];
        auto samples = static_cast<const uint64_t *>(v.buffer.contents);
        for (uint32_t j = 0; j < q.count; ++j) *out += samples[q.first+j];
        break;
    }
    return 1;
}

void end_pass(s_gpu_backend *gpu)
{
    Metal &m = state(gpu);
    if (!m.encoder) return;
    [m.encoder endEncoding];
    m.encoder = nil;
    m.pass_coverage = nullptr;
    m.render->pass = nil;
}

id<MTLDepthStencilState> clear_depth(Metal &m, uint32_t flags);

void begin_pass(s_gpu_backend *gpu, s_gpu_image *const *colors, uint32_t count,
                s_gpu_image *depth, const s_gpu_clear *clear, const s_gpu_fp_color_load *load,
                const s_gpu_depth_load *depth_load)
{
    Metal &m = state(gpu);
    end_exports(m);
    end_pass(gpu);
    if (!m.commands || count > GPU_MAX_COLOR_ATTACHMENTS) return;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
    uint32_t flags = clear ? clear->flags : 0;
    m.width = m.height = UINT32_MAX;
    auto attach = [&](MTLRenderPassAttachmentDescriptor *a, id<MTLTexture> t, bool reset) {
        m.width = std::min(m.width, uint32_t(t.width));
        m.height = std::min(m.height, uint32_t(t.height));
        a.texture = t;
        a.loadAction = reset ? MTLLoadActionClear : MTLLoadActionLoad;
        a.storeAction = MTLStoreActionStore;
    };
    for (unsigned i = 0; i < count; ++i) {
        if (!colors[i]) continue;
        auto a = pass.colorAttachments[i];
        const bool selected = clear && (clear->color_mask & (1u << i));
        attach(a, texture(colors[i]), selected && (flags & k_gpu_clear_color));
        if (load && i == load->slot)
            a.loadAction = MTLLoadActionDontCare;
        else if (a.loadAction == MTLLoadActionClear)
            a.clearColor = MTLClearColorMake(clear->color[0], clear->color[1], clear->color[2], clear->color[3]);
        else if (selected && (flags & k_gpu_discard_color))
            a.loadAction = MTLLoadActionDontCare;
    }
    if (depth) {
        attach(pass.depthAttachment, texture(depth), flags & k_gpu_clear_depth);
        attach(pass.stencilAttachment, texture(depth), flags & k_gpu_clear_stencil);
        if (depth_load) {
            if (!(flags & k_gpu_clear_depth)) pass.depthAttachment.loadAction = MTLLoadActionDontCare;
            if (!(flags & k_gpu_clear_stencil)) pass.stencilAttachment.loadAction = MTLLoadActionDontCare;
        }
        if (clear) {
            pass.depthAttachment.clearDepth = clear->depth;
            pass.stencilAttachment.clearStencil = clear->stencil;
        }
    }
    if (!m.width || !m.height || m.width == UINT32_MAX) return;
    pass.renderTargetWidth = m.width;
    pass.renderTargetHeight = m.height;
    pass.visibilityResultBuffer = m.render->visibility[m.frame].buffer;
    m.render->pass = pass;
    if (m.profile)
        m.profile_first_draw = profile_render(m, pass, "clear", m.width, m.height,
                                             &m.render->visibility[m.frame].cursor);
    m.encoder = [m.commands renderCommandEncoderWithDescriptor:pass];
    m.pass_coverage = depth && m.encoder ? &cutout_coverage(depth) : nullptr;
    if (m.pass_coverage) {
        // The full-resolution lighting pass loads the immutable albedo
        // snapshot into a different backing. Keep the coverage in a 1:1
        // restore, including a stencil-only clear, but never in a gather.
        if (flags & k_gpu_clear_depth) *m.pass_coverage = {};
        else if (depth_load)
            *m.pass_coverage = depth_load->scale ? CutoutCoverage{} : cutout_coverage(depth_load->source);
    }
    if (depth_load && m.encoder) {
        auto enc = m.encoder;
        const uint32_t params[] = {m.width, m.height, depth_load->scale, depth_load->gather_rows};
        [enc setRenderPipelineState:(__bridge id<MTLRenderPipelineState>)depth_load->pipeline];
        const uint32_t preserve = (k_gpu_clear_depth | k_gpu_clear_stencil) & ~flags;
        [enc setDepthStencilState:clear_depth(m, preserve)];
        [enc setViewport:MTLViewport{0, 0, double(m.width), double(m.height), 0, 1}];
        [enc setFragmentTexture:texture(depth_load->source) atIndex:0];
        [enc setFragmentTexture:(__bridge id<MTLTexture>)depth_load->stencil_view atIndex:1];
        [enc setFragmentBytes:params length:sizeof(params) atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc setFragmentTexture:nil atIndex:0];
        [enc setFragmentTexture:nil atIndex:1];
    }
    if (load && m.encoder) {
        // Load the selected attachment while it is resident in tile memory.
        // No other color, depth, stencil or visibility samples are written.
        auto enc = m.encoder;
        [enc setRenderPipelineState:(__bridge id<MTLRenderPipelineState>)load->pipeline];
        [enc setDepthStencilState:m.render->clear_depth[0]];
        [enc setViewport:MTLViewport{0, 0, double(m.width), double(m.height), 0, 1}];
        [enc setScissorRect:MTLScissorRect{0, 0, m.width, m.height}];
        [enc setFragmentTexture:texture(load->source) atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc setFragmentTexture:nil atIndex:0];
    }
    reset_draw_view(m);
    resume_query(m);
}

// Only the set of written MRT slots affects the MSL. Attachment formats
// affect the render PSO, and depth/stencil writes use separate state.
id<MTLLibrary> clear_shaders(Metal &m, uint32_t mask)
{
    auto &lib = m.render->clear_shaders[mask];
    if (lib) return lib;
    auto fields = [NSMutableString string], writes = [NSMutableString string];
    for (unsigned i = 0; i < GPU_MAX_COLOR_ATTACHMENTS; ++i) {
        if (!(mask & (1u << i))) continue;
        [fields appendFormat:@"float4 c%u [[color(%u)]]; ", i, i];
        [writes appendFormat:@"o.c%u = color; ", i];
    }
    NSString *source = @"#include <metal_stdlib>\nusing namespace metal;\n"
        "vertex float4 clear_v(uint v [[vertex_id]], constant float &z [[buffer(0)]]) {"
        " return float4(v==1 ? 3.0 : -1.0, v==2 ? 3.0 : -1.0, z, 1.0); }\n";
    if (fields.length)
        source = [source stringByAppendingFormat:@"struct Out { %@ }; fragment Out clear_f("
            "constant float4 &color [[buffer(0)]]) { Out o; %@ return o; }", fields, writes];
    NSError *error = nil;
    lib = [m.device newLibraryWithSource:source options:nil error:&error];
    if (!lib) report(error);
    return lib;
}

id<MTLRenderPipelineState> clear_pipeline(Metal &m, const ClearKey &key)
{
    auto [it, added] = m.render->clears.try_emplace(key);
    if (!added) return it->second;
    if (m.profile && m.commands)
        NSLog(@"Metal helper miss: clear %u %u %u %u, depth %u, variant %u",
              key[0], key[1], key[2], key[3], key[4], key[5]);
    const uint32_t mask = key.back();
    auto lib = clear_shaders(m, mask);
    if (!lib) return nil;
    auto desc = [MTLRenderPipelineDescriptor new];
    for (unsigned i = 0; i < GPU_MAX_COLOR_ATTACHMENTS; ++i) {
        if (!key[i]) continue;
        desc.colorAttachments[i].pixelFormat = MTLPixelFormat(key[i]);
        if (!(mask & (1u << i))) desc.colorAttachments[i].writeMask = MTLColorWriteMaskNone;
    }
    desc.depthAttachmentPixelFormat = desc.stencilAttachmentPixelFormat = MTLPixelFormat(key[GPU_MAX_COLOR_ATTACHMENTS]);
    desc.vertexFunction = [lib newFunctionWithName:@"clear_v"];
    if (mask) desc.fragmentFunction = [lib newFunctionWithName:@"clear_f"];
    NSError *error = nil;
    it->second = [m.device newRenderPipelineStateWithDescriptor:desc error:&error];
    if (!it->second) report(error);
    return it->second;
}

id<MTLDepthStencilState> clear_depth(Metal &m, uint32_t flags)
{
    const bool depth = flags & k_gpu_clear_depth, stencil = flags & k_gpu_clear_stencil;
    auto &state = m.render->clear_depth[depth + 2u * stencil];
    if (state) return state;
    auto ds = [MTLDepthStencilDescriptor new];
    ds.depthWriteEnabled = depth;
    if (stencil) {
        auto face = [MTLStencilDescriptor new];
        face.depthStencilPassOperation = MTLStencilOperationReplace;
        ds.frontFaceStencil = ds.backFaceStencil = face;
    }
    state = [m.device newDepthStencilStateWithDescriptor:ds];
    return state;
}

id<MTLRenderPipelineState> load_pipeline(Metal &m, const LoadKey &key)
{
    auto &r = *m.render;
    auto [it, added] = r.loads.try_emplace(key);
    if (!added) return it->second;
    if (m.profile && m.commands)
        NSLog(@"Metal helper miss: load %u %u %u %u, depth %u, variant %u",
              key[0], key[1], key[2], key[3], key[4], key[5]);
    struct Code { const uint32_t *data; size_t words; };
    static constexpr Code variants[] = {
        {k_load_ps_0_0, std::size(k_load_ps_0_0)}, {k_load_ps_0_1, std::size(k_load_ps_0_1)},
        {k_load_ps_0_2, std::size(k_load_ps_0_2)}, {k_load_ps_1_0, std::size(k_load_ps_1_0)},
        {k_load_ps_1_1, std::size(k_load_ps_1_1)}, {k_load_ps_1_2, std::size(k_load_ps_1_2)}
    };
    const unsigned variant = key.back(), slot = variant / 3;
    auto &fragment = r.load_fragment[variant];
    try {
        if (!r.load_vertex)
            r.load_vertex = image_function(m, k_load_vs, std::size(k_load_vs), @"attachment_vertex");
        if (!fragment)
            fragment = image_function(m, variants[variant].data, variants[variant].words, @"attachment_fragment");
    } catch (const std::exception &e) {
        port_write_error(e.what());
        port_write_error("\n");
        return nil;
    }
    if (!r.load_vertex || !fragment) return nil;
    auto desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = r.load_vertex;
    desc.fragmentFunction = fragment;
    for (unsigned i = 0; i < GPU_MAX_COLOR_ATTACHMENTS; ++i) {
        if (!key[i]) continue;
        auto a = desc.colorAttachments[i];
        a.pixelFormat = MTLPixelFormat(key[i]);
        a.writeMask = i == slot ? MTLColorWriteMaskAll : MTLColorWriteMaskNone;
    }
    desc.depthAttachmentPixelFormat = desc.stencilAttachmentPixelFormat = MTLPixelFormat(key[GPU_MAX_COLOR_ATTACHMENTS]);
    NSError *error = nil;
    it->second = [m.device newRenderPipelineStateWithDescriptor:desc error:&error];
    if (!it->second) report(error);
    return it->second;
}

uint32_t prepare_color_load(s_gpu_backend *gpu, s_gpu_image *const *colors, uint32_t count, s_gpu_image *depth,
                            uint32_t slot, s_gpu_image *source, uint32_t mode, s_gpu_fp_color_load *load)
{
    Metal &m = state(gpu);
    if (!m.commands || !m.render || m.render->active || !load || !source || source == depth || !colors ||
        count > GPU_MAX_COLOR_ATTACHMENTS || slot >= count || slot >= 2 || !colors[slot])
        return 0;

    s_gpu_image_desc src, dst;
    gpu_image_get_desc(gpu, source, &src);
    gpu_image_get_desc(gpu, colors[slot], &dst);
    if (!(src.usage & k_gpu_image_sampled) || src.swizzle || src.view_type != k_gpu_view_2d ||
        src.mip_levels != 1 || src.array_layers != 1 || src.width != dst.width || src.height != dst.height)
        return 0;
    const uint32_t linear = gpu->caps.pwl_float16 ? k_gpu_format_r16g16b16a16_sfloat : k_gpu_format_r16g16b16a16_unorm;
    const uint32_t codes = k_gpu_format_b8g8r8a8_unorm;
    switch (mode) {
    case k_gpu_color_load_copy:
        if (src.format != dst.format ||
            (src.format != linear && src.format != codes && src.format != k_gpu_format_r16g16b16a16_sfloat &&
             src.format != k_gpu_format_a2b10g10r10_unorm && src.format != k_gpu_format_r8g8b8a8_unorm))
            return 0;
        break;
    case k_gpu_color_load_pwl_decode:
        if (src.format != codes || dst.format != linear) return 0;
        break;
    case k_gpu_color_load_pwl_encode:
        if (src.format != linear || dst.format != codes) return 0;
        break;
    default: return 0;
    }

    // A smaller sibling attachment would clip the load and leave undefined
    // pixels outside the render area. Fall back before changing any GPU state.
    LoadKey key = {};
    auto attachment = [&](s_gpu_image *p, uint32_t usage, unsigned index) {
        if (!p) return true;
        if (p == source) return false;
        s_gpu_image_desc d;
        gpu_image_get_desc(gpu, p, &d);
        if (!(d.usage & usage) || (d.format == k_gpu_format_d32_sfloat_s8_uint) !=
                                 (usage == k_gpu_image_depth_stencil_attachment) ||
            d.width < dst.width || d.height < dst.height ||
            d.view_type != k_gpu_view_2d || d.array_layers != 1 || d.mip_levels != 1 || d.swizzle)
            return false;
        key[index] = pixel_format(d.format);
        return key[index] != MTLPixelFormatInvalid;
    };
    for (unsigned i = 0; i < count; ++i) {
        if (!attachment(colors[i], k_gpu_image_color_attachment, i)) return 0;
        if (colors[i] && std::find(colors, colors + i, colors[i]) != colors + i) return 0;
    }
    if (!attachment(depth, k_gpu_image_depth_stencil_attachment, GPU_MAX_COLOR_ATTACHMENTS)) return 0;
    key.back() = 3 * slot + mode;
    // A conversion is optional. Fall back to the normal transfer for rare
    // attachment layouts instead of compiling a pipeline on the render thread.
    const auto it = m.render->loads.find(key);
    if (it == m.render->loads.end() || !it->second || !m.render->clear_depth[0]) return 0;
    *load = {source, (__bridge void *)it->second, GPU_NULL_HANDLE, slot};
    return 1;
}

void clear_attachments(s_gpu_backend *gpu, const s_gpu_clear *c, const int32_t *rects, uint32_t count)
{
    Metal &m = state(gpu);
    if (!m.encoder || !c) return;
    auto pass = m.render->pass;
    ClearKey key = {};
    for (unsigned i = 0; i < GPU_MAX_COLOR_ATTACHMENTS; ++i) {
        key[i] = pass.colorAttachments[i].texture.pixelFormat;
        if ((c->flags & k_gpu_clear_color) && (c->color_mask & (1u << i)) && key[i]) key.back() |= 1u << i;
    }
    key[GPU_MAX_COLOR_ATTACHMENTS] = pass.depthAttachment.texture.pixelFormat;
    uint32_t flags = key[GPU_MAX_COLOR_ATTACHMENTS] ? c->flags & (k_gpu_clear_depth | k_gpu_clear_stencil) : 0;
    if (!key.back() && !flags) return;
    auto pipeline = clear_pipeline(m, key);
    if (!pipeline) return;
    if ((flags & k_gpu_clear_depth) && m.pass_coverage) *m.pass_coverage = {};
    auto enc = m.encoder;
    if (m.render->active || m.profile_draws) [enc setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0];
    [enc setRenderPipelineState:pipeline];
    [enc setDepthStencilState:clear_depth(m, flags)];
    [enc setStencilReferenceValue:c->stencil];
    [enc setCullMode:MTLCullModeNone];
    [enc setTriangleFillMode:MTLTriangleFillModeFill];
    [enc setDepthBias:0 slopeScale:0 clamp:0];
    [enc setViewport:MTLViewport{0, 0, double(m.width), double(m.height), 0, 1}];
    [enc setVertexBytes:&c->depth length:sizeof(float) atIndex:0];
    if (c->flags & k_gpu_clear_color) [enc setFragmentBytes:c->color length:sizeof(c->color) atIndex:0];
    for (uint32_t i = 0; i < std::max(1u, count); ++i) {
        const int32_t *r = count ? rects + 4*i : nullptr;
        int x = r ? std::max(0, r[0]) : 0, y = r ? std::max(0, r[1]) : 0;
        int right = r ? std::min(int(m.width), r[2]) : int(m.width);
        int bottom = r ? std::min(int(m.height), r[3]) : int(m.height);
        if (x >= right || y >= bottom) continue;
        [enc setScissorRect:MTLScissorRect{unsigned(x), unsigned(y), unsigned(right-x), unsigned(bottom-y)}];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    }
    restore_draw_view(m);
    resume_query(m);
}
} // namespace

void prewarm_clears(Metal &m)
{
    if (!m.render) m.render = std::make_shared<RenderState>();
    constexpr uint32_t depth = MTLPixelFormatDepth32Float_Stencil8;
    constexpr uint32_t ldr = MTLPixelFormatRGBA16Unorm;
    clear_depth(m, 0);
    clear_depth(m, k_gpu_clear_depth);
    clear_depth(m, k_gpu_clear_stencil);
    clear_depth(m, k_gpu_clear_depth | k_gpu_clear_stencil);
    clear_pipeline(m, {0, 0, 0, 0, depth, 0});
    for (uint32_t color : {MTLPixelFormatBGRA8Unorm, MTLPixelFormatRGBA16Unorm, MTLPixelFormatRGBA16Float}) {
        clear_pipeline(m, {color, 0, 0, 0, 0, 1});
        clear_pipeline(m, {color, 0, 0, 0, depth, 1});
        clear_pipeline(m, {color, 0, 0, 0, depth, 0});
    }
    // The albedo and lighting passes preserve one MRT while clearing the other.
    for (uint32_t second : {MTLPixelFormatBGRA8Unorm, MTLPixelFormatRGBA16Unorm, MTLPixelFormatRGB10A2Unorm})
        for (uint32_t mask = 0; mask <= 3; ++mask)
            clear_pipeline(m, {ldr, second, 0, 0, depth, mask});

    auto warm = [&](LoadKey key, unsigned slot) {
        key.back() = slot * 3 + k_gpu_color_load_copy;
        load_pipeline(m, key);
        if (key[slot] == ldr || key[slot] == MTLPixelFormatBGRA8Unorm) {
            key.back() = slot * 3 + (key[slot] == ldr ? k_gpu_color_load_pwl_decode : k_gpu_color_load_pwl_encode);
            load_pipeline(m, key);
        }
    };
    for (uint32_t color : {MTLPixelFormatBGRA8Unorm, MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA16Unorm,
                           MTLPixelFormatRGBA16Float, MTLPixelFormatRGB10A2Unorm}) {
        warm({color, 0, 0, 0, 0, 0}, 0);
        warm({color, 0, 0, 0, depth, 0}, 0);
    }
    for (uint32_t second : {MTLPixelFormatBGRA8Unorm, MTLPixelFormatRGBA16Unorm, MTLPixelFormatRGB10A2Unorm})
        for (unsigned slot = 0; slot < 2; ++slot)
            warm({ldr, second, 0, 0, depth, 0}, slot);
}

void install_render(s_gpu_backend_ops &ops)
{
    ops.rendering = [](const s_gpu_backend *gpu, uint32_t *w, uint32_t *h) {
        const Metal &m = state(gpu);
        if (w) *w = m.width;
        if (h) *h = m.height;
        return m.encoder ? 1 : 0;
    };
    ops.prepare_color_load = prepare_color_load;
    ops.cmd_begin_rendering_load = begin_pass;
    ops.cmd_begin_rendering = [](s_gpu_backend *gpu, s_gpu_image *const *colors, uint32_t count,
                                 s_gpu_image *depth, const s_gpu_clear *clear) {
        begin_pass(gpu, colors, count, depth, clear, nullptr, nullptr);
    };
    ops.cmd_end_rendering = end_pass;
    ops.cmd_clear_attachments = clear_attachments;
    ops.occlusion_active = [](const s_gpu_backend *g) { return state(g).render && state(g).render->active ? 1 : 0; };
    ops.occlusion_begin = start_query;
    ops.occlusion_end = [](s_gpu_backend *g) {
        Metal &m = state(g);
        if (!m.render || !m.render->active) return;
        m.render->active = false;
        [m.encoder setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0];
    };
    ops.occlusion_result = query_result;
}
}
