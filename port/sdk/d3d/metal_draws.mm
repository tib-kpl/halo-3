// H3SP shifts HLSL registers to sparse bindings (b0 = 0, t0 = 100, u0 = 300). The pipeline's
// reflection maps those registers to compact, stage-local Metal argument indices.
#include "metal_internal.h"
#include "metal_pipeline.h"
#include "xenos_vertex.h"
#include "../runtime/port_runtime.h"
#include <algorithm>
#include <array>
#include <cstring>
#include <deque>
#include <list>
#include <map>

namespace h3metal {
namespace {

// A frame uses the same ring buffers, samplers and views in many groups.
// Retain each on first use, through the frame fence. A hash collision only
// costs another strong reference, never the lifetime of an earlier write.
struct FrameObjects {
    __unsafe_unretained id recent[512] = {};
    std::vector<id> retained;

    void hold(__unsafe_unretained id object)
    {
        const uintptr_t key = reinterpret_cast<uintptr_t>((__bridge void *)object);
        auto &slot = recent[((key >> 4) ^ (key >> 13)) & 511];
        if (slot != object) {
            retained.push_back(object);
            slot = object;
        }
    }

    void reset()
    {
        std::fill_n(recent, 512, nil);
        retained.clear();
    }
};

struct Descriptor {
    uint64_t key;
    __unsafe_unretained id object;
    uint32_t kind, offset, range;
};

struct Group {
    FrameObjects *frame = nullptr;
    uint64_t revision = 0;
    std::vector<Descriptor> items;
    std::vector<id> owned; // cached and persistent groups own each descriptor independently
    // All scalar registers in the Performance pack have distinct low seven
    // bits. Store 1-based indices. Arrays, collisions and large groups still
    // use the full key, without imposing a limit on the descriptor count.
    std::array<uint8_t, 128> slots = {};
    static uint64_t key(uint32_t binding, uint32_t element) { return uint64_t(binding) << 32 | element; }

    size_t find(uint32_t binding, uint32_t element) const
    {
        const uint32_t slot = slots[binding & 127];
        if (!slot) return items.size();
        const uint64_t k = key(binding, element);
        if (items[slot - 1].key == k) return slot - 1;
        for (size_t i = 0; i < items.size(); ++i)
            if (items[i].key == k) return i;
        return items.size();
    }

    void write(uint32_t binding, uint32_t element, __unsafe_unretained id object, uint32_t kind,
               uint32_t offset = 0, uint32_t range = 0)
    {
        ++revision;
        const size_t i = find(binding, element);
        if (frame)
            frame->hold(object);
        else if (i == owned.size())
            owned.push_back(object);
        else
            owned[i] = object;
        const Descriptor value = { key(binding, element), object, kind, offset, range };
        if (i < items.size()) {
            items[i] = value;
            return;
        }
        items.push_back(value);
        slots[binding & 127] = uint8_t(std::min<size_t>(i + 1, UINT8_MAX));
    }
};
Group *group(gpu_bind_group handle) { return reinterpret_cast<Group *>(handle); }

// Handles stay stable as new groups are appended. Reuse the vectors when the
// frame slot is fenced, dropping all strong references to its old descriptors.
struct GroupPool {
    FrameObjects objects;
    std::deque<Group> groups;
    size_t used = 0;

    Group *allocate()
    {
        if (used == groups.size()) {
            groups.emplace_back().frame = &objects;
        } else {
            groups[used].items.clear();
            groups[used].slots.fill(0);
        }
        return &groups[used++];
    }

    void reset()
    {
        used = 0;
        objects.reset();
    }
};

struct BoundGroup {
    const Group *group = nullptr;
    uint64_t applied_revision = 0;
    uint32_t count = 0;
    uint32_t offsets[GPU_MAX_DYNAMIC_OFFSETS] = {};
};

// These are encoder-local identities, not resource owners. The recording
// command buffer retains the resources and a new pass resets every slot.
struct BoundBuffer {
    __unsafe_unretained id<MTLBuffer> buffer;
    NSUInteger offset, length;
};

struct StageBindings {
    BoundBuffer buffers[31];
    __unsafe_unretained id textures[128];
    __unsafe_unretained id samplers[16];
};

// Depth/stencil objects are independent of the render pipeline. Ignore
// disabled tests and keep stencil references out of the object cache.
struct DepthKey {
    uint32_t compare = k_gpu_compare_always, write = 0, stencil = 0;
    s_gpu_stencil_face front = {}, back = {};

    bool operator<(const DepthKey &other) const { return std::memcmp(this, &other, sizeof(*this)) < 0; }
};

struct RasterState {
    DepthKey depth;
    uint32_t polygon, front_face, cull;
    uint32_t front_ref, back_ref;
    float bias, slope, blend[4];
};

} // namespace

struct DrawState {
    struct Update { const s_gpu_buffer *buffer; uint64_t begin, end; };
    std::array<Update, 128> updates;
    size_t update_count = 0;
    GroupPool frames[GPU_FRAMES_MAX];
    std::deque<Group> cached;
    std::list<Group> persistent;
    std::array<BoundGroup, 2> sets;
    bool bindings_applied = false;
    StageBindings vertex = {}, fragment = {};
    std::map<DepthKey, id<MTLDepthStencilState>> depth_states;
    RasterState raster = {};
    uint32_t null_binding = UINT32_MAX;
    const Pipeline *current = nullptr;
    bool match_cutout_depth = false;
    bool dynamic_override = false;
    MTLViewport viewport = {};
    MTLScissorRect scissor = {};
    MTLPrimitiveType primitive = MTLPrimitiveTypeTriangle;
    id<MTLBuffer> indices;
    MTLIndexType index_type = MTLIndexTypeUInt16;
    uint32_t index_offset = 0;
    bool reported_missing = false;
};

namespace {

DrawState &draw_state(Metal &m)
{
    if (!m.draws)
        m.draws = std::make_shared<DrawState>();
    return *m.draws;
}

gpu_bind_group allocate(s_gpu_backend *gpu, gpu_bind_layout layout, uint32_t lifetime)
{
    if (!layout)
        return GPU_NULL_HANDLE;
    Metal &m = state(gpu);
    DrawState &d = draw_state(m);
    Group *result;
    switch (lifetime) {
    case k_gpu_bind_persistent: result = &d.persistent.emplace_back(); break;
    case k_gpu_bind_frame:
    case k_gpu_bind_frame_textures: result = d.frames[m.frame].allocate(); break;
    case k_gpu_bind_cached_textures: result = &d.cached.emplace_back(); break;
    default: return GPU_NULL_HANDLE;
    }
    return reinterpret_cast<gpu_bind_group>(result);
}

void free_group(s_gpu_backend *gpu, gpu_bind_group handle)
{
    DrawState &d = draw_state(state(gpu));
    for (BoundGroup &s : d.sets)
        if (s.group == group(handle)) {
            d.bindings_applied = false;
            s = {};
        }
    d.persistent.remove_if([&](const Group &g) { return &g == group(handle); });
}

void bind_group(s_gpu_backend *gpu, const s_gpu_pipeline *, uint32_t set, gpu_bind_group handle,
                uint32_t count, const uint32_t *offsets)
{
    Metal &m = state(gpu);
    DrawState &d = *m.draws;
    if (set >= d.sets.size())
        return;
    d.bindings_applied = false;
    BoundGroup &bound = d.sets[set];
    if (count > GPU_MAX_DYNAMIC_OFFSETS || (count && !offsets)) {
        bound = {};
        return;
    }
    bound.group = group(handle);
    bound.count = count;
    if (count)
        std::copy_n(offsets, count, bound.offsets);
    ++m.stats.sets;
}

// Offset-only updates are common for constant data suballocated from the
// frame ring. Never use an offset update after a pass break or setVertexBytes.
void bind_buffer(__unsafe_unretained id<MTLRenderCommandEncoder> encoder, bool vertex, uint32_t index,
                 BoundBuffer &slot, __unsafe_unretained id<MTLBuffer> buffer, NSUInteger offset, NSUInteger length)
{
    if (slot.buffer == buffer && buffer) {
        if (slot.offset == offset) return;
        if (vertex) [encoder setVertexBufferOffset:offset atIndex:index];
        else [encoder setFragmentBufferOffset:offset atIndex:index];
        slot.offset = offset;
    } else {
        if (vertex) [encoder setVertexBuffer:buffer offset:offset atIndex:index];
        else [encoder setFragmentBuffer:buffer offset:offset atIndex:index];
        slot = {buffer, offset, length};
    }
}

// Compute rebinds every argument per dispatch. Graphics bindings survive
// pipeline changes and are keyed by Metal stage and slot, not HLSL register.
bool apply_bindings(Metal &m, __unsafe_unretained id<MTLComputeCommandEncoder> compute)
{
    DrawState &d = *m.draws;
    // A decorator group can issue hundreds of consecutive draws for different
    // mesh variants. Their vertex and instance ranges change, their arguments
    // do not. Recheck mutable groups even when no new bind was recorded.
    if (!compute && d.bindings_applied) {
        bool unchanged = true;
        for (const auto &set : d.sets)
            if (set.group && set.group->revision != set.applied_revision) unchanged = false;
        if (unchanged) return true;
    }
    d.bindings_applied = false;
    const Pipeline &p = *d.current;
    __unsafe_unretained id<MTLRenderCommandEncoder> encoder = m.encoder;
    uint32_t sizes[2][sizes_slot];
    if (p.size_stages) {
        std::fill_n(sizes[0], sizes_slot, 0);
        std::fill_n(sizes[1], sizes_slot, 0);
    }
    for (const Binding &b : p.bindings) {
        if (b.set >= d.sets.size())
            return false;
        const BoundGroup &bound = d.sets[b.set];
        if (!bound.group)
            return false;
        const auto &items = bound.group->items;
        const bool vertex = b.stage == k_gpu_stage_vertex;
        StageBindings &stage = vertex ? d.vertex : d.fragment;
        for (uint32_t i = 0; i < b.count; ++i) {
            const size_t pos = bound.group->find(b.binding, i);
            if (pos == items.size())
                return false;
            const Descriptor &item = items[pos];
            const bool dynamic = item.kind == k_gpu_binding_uniform_buffer_dynamic;
            if (!item.object || (item.kind != b.kind && !(dynamic && b.kind == k_gpu_binding_uniform_buffer)))
                return false;
            const uint32_t index = b.metal_index + i;
            if (b.kind == k_gpu_binding_sampler) {
                if (compute) [compute setSamplerState:item.object atIndex:index];
                else if (stage.samplers[index] != item.object) {
                    if (vertex) [encoder setVertexSamplerState:item.object atIndex:index];
                    else [encoder setFragmentSamplerState:item.object atIndex:index];
                    stage.samplers[index] = item.object;
                }
            } else if (b.kind == k_gpu_binding_sampled_image || b.kind == k_gpu_binding_storage_image) {
                if (compute) [compute setTexture:item.object atIndex:index];
                else if (stage.textures[index] != item.object) {
                    if (vertex) [encoder setVertexTexture:item.object atIndex:index];
                    else [encoder setFragmentTexture:item.object atIndex:index];
                    stage.textures[index] = item.object;
                }
            } else {
                __unsafe_unretained id<MTLBuffer> buffer = item.object;
                NSUInteger offset = item.offset;
                if (dynamic) {
                    // Dynamic offsets follow H3SP binding order, independent of Metal indices.
                    const auto n = std::count_if(items.begin(), items.end(), [&](const Descriptor &other) {
                        return other.kind == k_gpu_binding_uniform_buffer_dynamic && other.key < item.key;
                    });
                    if (n >= bound.count)
                        return false;
                    offset += bound.offsets[n];
                }
                if (index >= sizes_slot) return false;
                BoundBuffer &slot = stage.buffers[index];
                const NSUInteger length = !compute && slot.buffer == buffer ? slot.length : buffer.length;
                if (offset >= length || item.range > length - offset)
                    return false;
                if (p.size_stages & b.stage)
                    sizes[b.stage == k_gpu_stage_fragment][index] = item.range ? item.range : uint32_t(length - offset);
                if (compute) [compute setBuffer:buffer offset:offset atIndex:index];
                else bind_buffer(encoder, vertex, index, slot, buffer, offset, length);
            }
        }
    }
    // SPIRV-Cross lowers OpArrayLength to a lookup indexed by Metal buffer slot.
    if (p.size_stages & k_gpu_stage_compute)
        [compute setBytes:sizes[0] length:sizeof(sizes[0]) atIndex:sizes_slot];
    if (p.size_stages & k_gpu_stage_vertex)
        [encoder setVertexBytes:sizes[0] length:sizeof(sizes[0]) atIndex:sizes_slot];
    if (p.size_stages & k_gpu_stage_fragment)
        [encoder setFragmentBytes:sizes[1] length:sizeof(sizes[1]) atIndex:sizes_slot];
    if (!compute) {
        for (auto &set : d.sets)
            if (set.group) set.applied_revision = set.group->revision;
        d.bindings_applied = true;
    }
    return true;
}

bool ready(Metal &m, __unsafe_unretained id<MTLComputeCommandEncoder> compute = nil, uint64_t vertices = 0)
{
    DrawState &d = *m.draws;
    if (!d.current || (!compute && (!d.current->render || !m.encoder || !d.scissor.width || !d.scissor.height)))
        return false;
    if (apply_bindings(m, compute)) {
        if (d.current->cutout_albedo && m.pass_coverage && d.raster.depth.write &&
            d.raster.depth.compare == k_gpu_compare_greater_equal && !d.raster.bias && !d.raster.slope)
            (*m.pass_coverage)[d.current->cutout] = m.frame_serial;
        if ((m.profile_first_draw || m.profile_draws) && !compute)
            profile_draw(m, d.current->shader_name.c_str(), d.current->shader_module, vertices);
        return true;
    }
    if (!d.reported_missing) {
        port_write_error("Metal: skipped a draw or dispatch with a missing or invalid shader argument.\n");
        d.reported_missing = true;
    }
    return false;
}

MTLStencilDescriptor *stencil(const s_gpu_stencil_face &face)
{
    auto *s = [MTLStencilDescriptor new];
    s.stencilCompareFunction = MTLCompareFunction(face.compare_op);
    s.stencilFailureOperation = MTLStencilOperation(face.fail_op);
    s.depthFailureOperation = MTLStencilOperation(face.depth_fail_op);
    s.depthStencilPassOperation = MTLStencilOperation(face.pass_op);
    s.readMask = face.compare_mask;
    s.writeMask = face.write_mask;
    return s;
}

bool set_raster_state(Metal &m, const Pipeline &p, const s_gpu_graphics_state &s, bool first)
{
    DrawState &d = *m.draws;
    RasterState next = {};
    next.polygon = p.state.polygon_mode;
    next.front_face = s.front_face;
    next.cull = s.cull_mode;
    if (s.depth_bias_enable) {
        next.bias = s.depth_bias_constant;
        next.slope = s.depth_bias_slope;
    }
    if (p.state.depth_format && s.depth_test) {
        next.depth.compare = d.match_cutout_depth ? k_gpu_compare_equal : s.depth_compare;
        next.depth.write = s.depth_write;
    }
    if (p.state.stencil_format && s.stencil_test) {
        next.depth.stencil = 1;
        next.depth.front = s.stencil_front;
        next.depth.back = s.stencil_back;
        next.depth.front.reference = next.depth.back.reference = 0;
        next.front_ref = s.stencil_front.reference;
        next.back_ref = s.stencil_back.reference;
    }
    std::memcpy(next.blend, s.blend_constants, sizeof(next.blend));
    const RasterState &prev = d.raster;
    if (!first && !std::memcmp(&next, &prev, sizeof(next))) return true;

    __unsafe_unretained id<MTLRenderCommandEncoder> enc = m.encoder;
    if (first || std::memcmp(&next.depth, &prev.depth, sizeof(next.depth))) {
        // Only the recording thread touches this cache. Prewarming a PSO
        // never needs to allocate or lock a depth/stencil object.
        auto &depth = d.depth_states[next.depth];
        if (!depth) {
            auto *desc = [MTLDepthStencilDescriptor new];
            desc.depthCompareFunction = MTLCompareFunction(next.depth.compare);
            desc.depthWriteEnabled = next.depth.write;
            if (next.depth.stencil) {
                desc.frontFaceStencil = stencil(next.depth.front);
                desc.backFaceStencil = stencil(next.depth.back);
            }
            depth = [m.device newDepthStencilStateWithDescriptor:desc];
            if (!depth) {
                port_write_error("Metal: failed to create depth/stencil state.\n");
                return false;
            }
        }
        [enc setDepthStencilState:depth];
    }
    if (first || next.polygon != prev.polygon)
        [enc setTriangleFillMode:next.polygon == k_gpu_polygon_line ? MTLTriangleFillModeLines : MTLTriangleFillModeFill];
    if (first || next.front_face != prev.front_face)
        [enc setFrontFacingWinding:next.front_face == k_gpu_front_face_clockwise ? MTLWindingClockwise : MTLWindingCounterClockwise];
    if (first || next.cull != prev.cull)
        [enc setCullMode:next.cull == k_gpu_cull_front ? MTLCullModeFront :
                         next.cull == k_gpu_cull_back ? MTLCullModeBack : MTLCullModeNone];
    if (first || next.bias != prev.bias || next.slope != prev.slope)
        [enc setDepthBias:next.bias slopeScale:next.slope clamp:0.0f];
    if (next.depth.stencil && (first || !prev.depth.stencil ||
            next.front_ref != prev.front_ref || next.back_ref != prev.back_ref))
        [enc setStencilFrontReferenceValue:next.front_ref backReferenceValue:next.back_ref];
    if (first || std::memcmp(next.blend, prev.blend, sizeof(next.blend)))
        [enc setBlendColorRed:next.blend[0] green:next.blend[1] blue:next.blend[2] alpha:next.blend[3]];
    d.raster = next;
    ++m.stats.dynamic_states;
    return true;
}

void bind_pipeline(s_gpu_backend *gpu, const s_gpu_pipeline *handle, const s_gpu_graphics_state *dynamic)
{
    Metal &m = state(gpu);
    DrawState &d = *m.draws;
    const Pipeline &p = pipeline(handle);
    const bool first = !d.current;
    const auto &s = dynamic ? *dynamic : p.state;
    // The depth may have passed through a full-size snapshot since albedo.
    // Only use coverage written this frame, on a read-only lighting draw.
    const bool match = p.cutout_lighting && m.pass_coverage &&
                       (*m.pass_coverage)[p.cutout] == m.frame_serial &&
                       s.depth_test && !s.depth_write && s.depth_compare == k_gpu_compare_greater_equal &&
                       !s.depth_bias_enable;
    const bool change = d.current != &p || d.match_cutout_depth != match;
    if (change) {
        ++m.stats.pipelines;
        d.sets = {};
        d.bindings_applied = false;
        d.current = &p;
        d.match_cutout_depth = match;
    } else {
        ++m.stats.pipelines_skipped;
        if (!dynamic && !d.dynamic_override) return;
    }
    d.dynamic_override = dynamic != nullptr;
    if (p.compute)
        return;

    if (change) {
        switch (p.state.topology) {
        case k_gpu_topology_point_list: d.primitive = MTLPrimitiveTypePoint; break;
        case k_gpu_topology_line_list: d.primitive = MTLPrimitiveTypeLine; break;
        case k_gpu_topology_line_strip: d.primitive = MTLPrimitiveTypeLineStrip; break;
        case k_gpu_topology_triangle_list: d.primitive = MTLPrimitiveTypeTriangle; break;
        case k_gpu_topology_triangle_strip: d.primitive = MTLPrimitiveTypeTriangleStrip; break;
        default: d.current = nullptr; return;
        }
        if (p.state.polygon_mode == k_gpu_polygon_point)
            d.primitive = MTLPrimitiveTypePoint;
        [m.encoder setRenderPipelineState:(match ? p.cutout_lighting : p.render)];
        if (p.null_binding != UINT32_MAX && (first || d.null_binding != p.null_binding)) {
            d.vertex.buffers[vertex_base + p.null_binding] = {};
            [m.encoder setVertexBytes:k_xenos_vertex_null_buffer_data length:XENOS_VERTEX_NULL_BUFFER_SIZE
                              atIndex:vertex_base + p.null_binding];
        }
        d.null_binding = p.null_binding;
    }
    if (!set_raster_state(m, p, s, first))
        d.current = nullptr;
}

void set_viewport(s_gpu_backend *gpu, float x, float y, float width, float height, float min_depth, float max_depth)
{
    Metal &m = state(gpu);
    m.draws->viewport = { x, y, width, height, min_depth, max_depth };
    [m.encoder setViewport:m.draws->viewport];
}

void set_scissor(s_gpu_backend *gpu, int32_t x, int32_t y, uint32_t width, uint32_t height)
{
    Metal &m = state(gpu);
    const NSUInteger left = std::clamp<int64_t>(x, 0, m.width), top = std::clamp<int64_t>(y, 0, m.height);
    const NSUInteger right = std::clamp<int64_t>(int64_t(x) + width, left, m.width);
    const NSUInteger bottom = std::clamp<int64_t>(int64_t(y) + height, top, m.height);
    m.draws->scissor = { left, top, right - left, bottom - top };
    if (right > left && bottom > top)
        [m.encoder setScissorRect:m.draws->scissor];
}

void bind_indices(s_gpu_backend *gpu, const s_gpu_buffer *buffer, uint32_t offset, uint32_t type)
{
    Metal &m = state(gpu);
    DrawState &d = *m.draws;
    const MTLIndexType format = type == k_gpu_index_uint16 ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32;
    id<MTLBuffer> indices = resource(buffer);
    if (d.indices == indices && d.index_type == format && d.index_offset == offset) {
        ++m.stats.index_buffers_skipped;
        return;
    }
    d.indices = indices;
    d.index_offset = offset;
    d.index_type = format;
    ++m.stats.index_buffers;
}

void draw_indexed(s_gpu_backend *gpu, uint32_t count, uint32_t instances, uint32_t first, int32_t base, uint32_t start)
{
    Metal &m = state(gpu);
    const DrawState &d = *m.draws;
    const NSUInteger stride = d.index_type == MTLIndexTypeUInt16 ? 2 : 4;
    const NSUInteger offset = d.index_offset + first * stride;
    if (offset % stride || offset + count * stride > d.indices.length || !ready(m, nil, uint64_t(count) * instances))
        return;
    [m.encoder drawIndexedPrimitives:d.primitive indexCount:count indexType:d.index_type indexBuffer:d.indices
                   indexBufferOffset:offset instanceCount:instances baseVertex:base baseInstance:start];
}

void dispatch(s_gpu_backend *gpu, uint32_t x, uint32_t y, uint32_t z, DrawState::Update update)
{
    Metal &m = state(gpu);
    const Pipeline *p = m.draws->current;
    if (!p || !p->compute || m.encoder || !x || !y || !z)
        return;
    // The Performance kernels update independent rows of the particle
    // and contrail pools. Keep one concurrent encoder, fencing only a
    // dependent row or an operation without a known access range.
    auto &d = *m.draws;
    if (!m.exports) {
        d.update_count = 0;
        m.exports = m.profile ? profile_compute(m, "memexports", 0, 0, MTLDispatchTypeConcurrent)
                              : [m.commands computeCommandEncoderWithDispatchType:MTLDispatchTypeConcurrent];
    }
    auto enc = m.exports;
    if (!enc)
        return;
    bool barrier = d.update_count == d.updates.size();
    for (size_t i = 0; i < d.update_count && !barrier; ++i) {
        const auto &other = d.updates[i];
        barrier = !update.buffer || !other.buffer ||
            (update.buffer == other.buffer && update.begin < other.end && other.begin < update.end);
    }
    if (barrier) {
        [enc memoryBarrierWithScope:MTLBarrierScopeBuffers | MTLBarrierScopeTextures];
        d.update_count = 0;
        ++m.stats.barriers;
    }
    d.updates[d.update_count++] = update;
    [enc setComputePipelineState:p->compute];
    if (ready(m, enc))
        [enc dispatchThreadgroups:MTLSizeMake(x, y, z) threadsPerThreadgroup:p->local_size];
}

} // namespace

void reset_draws(Metal &m)
{
    ++m.frame_serial;
    m.pass_coverage = nullptr;
    DrawState &d = draw_state(m);
    d.current = nullptr;
    d.sets = {};
    d.indices = nil;
    d.frames[m.frame].reset();
}

void restore_draw_view(Metal &m)
{
    DrawState &d = *m.draws;
    d.current = nullptr; // the clear pipeline or a new render pass invalidated the last bind
    d.vertex = {};
    d.fragment = {};
    [m.encoder setViewport:d.viewport];
    if (d.scissor.width && d.scissor.height)
        [m.encoder setScissorRect:d.scissor];
}

void reset_draw_view(Metal &m)
{
    DrawState &d = *m.draws;
    d.viewport = { 0, 0, double(m.width), double(m.height), 0, 1 };
    d.scissor = { 0, 0, m.width, m.height };
    restore_draw_view(m);
}

void install_draws(s_gpu_backend_ops &ops)
{
    ops.bind_group_allocate = allocate;
    ops.bind_group_free = free_group;
    ops.bind_groups_reset_cached = [](s_gpu_backend *gpu) {
        DrawState &d = draw_state(state(gpu));
        d.bindings_applied = false;
        d.sets = {};
        d.cached.clear();
    };
    ops.bind_write_buffer = [](s_gpu_backend *, gpu_bind_group g, uint32_t binding, uint32_t element,
                               uint32_t kind, s_gpu_buffer *b, uint32_t offset, uint32_t range) {
        group(g)->write(binding, element, resource(b), kind, offset, range);
    };
    ops.bind_write_image = [](s_gpu_backend *, gpu_bind_group g, uint32_t binding, uint32_t element,
                              uint32_t kind, gpu_view view) {
        group(g)->write(binding, element, (__bridge id)view, kind);
    };
    ops.bind_write_sampler = [](s_gpu_backend *, gpu_bind_group g, uint32_t binding, uint32_t element, gpu_sampler s) {
        group(g)->write(binding, element, (__bridge id)s, k_gpu_binding_sampler);
    };
    ops.bind_write_textures = [](s_gpu_backend *, gpu_bind_group g, uint32_t count, const uint32_t *bindings,
                                 const uint64_t *handles, uint32_t first_sampler) {
        for (uint32_t i = 0; i < count; ++i)
            group(g)->write(bindings[i], 0, (__bridge id)(void *)handles[i],
                            bindings[i] < first_sampler ? k_gpu_binding_sampled_image : k_gpu_binding_sampler);
    };
    ops.cmd_set_viewport = set_viewport;
    ops.cmd_set_scissor = set_scissor;
    ops.cmd_bind_pipeline = bind_pipeline;
    ops.cmd_bind_group = bind_group;
    ops.cmd_bind_group_pair = [](s_gpu_backend *gpu, const s_gpu_pipeline *p, gpu_bind_group a,
                                 uint32_t count, const uint32_t *offsets, gpu_bind_group b) {
        bind_group(gpu, p, 0, a, count, offsets);
        bind_group(gpu, p, 1, b, 0, nullptr);
    };
    ops.cmd_bind_vertex_buffer = [](s_gpu_backend *gpu, uint32_t stream, const s_gpu_buffer *buffer,
                                    uint32_t offset, uint32_t /*stride baked into the pipeline*/) {
        Metal &m = state(gpu);
        if (stream >= 16) return;
        const uint32_t index = vertex_base + stream;
        bind_buffer(m.encoder, true, index, m.draws->vertex.buffers[index], resource(buffer), offset, 0);
    };
    ops.cmd_bind_index_buffer = bind_indices;
    ops.cmd_xenos_bind_memory = [](s_gpu_backend *gpu, const s_gpu_pipeline *, s_gpu_buffer *const *, s_gpu_buffer *const *) {
        state(gpu).draws->current = nullptr;
        port_write_error("Metal: Xenos memory views require the Original shader ABI.\n");
    };
    ops.cmd_draw = [](s_gpu_backend *gpu, uint32_t count, uint32_t instances, uint32_t first, uint32_t start) {
        Metal &m = state(gpu);
        if (ready(m, nil, uint64_t(count) * instances))
            [m.encoder drawPrimitives:m.draws->primitive vertexStart:first vertexCount:count
                        instanceCount:instances baseInstance:start];
    };
    ops.cmd_draw_indexed = draw_indexed;
    ops.cmd_dispatch = [](s_gpu_backend *gpu, uint32_t x, uint32_t y, uint32_t z) {
        dispatch(gpu, x, y, z, {});
    };
    ops.cmd_dispatch_range = [](s_gpu_backend *gpu, uint32_t x, const s_gpu_buffer *buffer, uint64_t begin, uint64_t end) {
        dispatch(gpu, x, 1, 1, {buffer, begin, end});
    };
}
} // namespace h3metal
