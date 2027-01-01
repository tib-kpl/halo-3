// H3SP Performance modules are DXC SPIR-V. Cross-compile the pack's exact
// modules on this device and keep the resulting Metal libraries until pack release.
#include "metal_internal.h"
#include "metal_pipeline.h"
#include "vulkan_backend.h" // shared SPIR-V fragment patch and specialization IDs
#include "../../shaders/shader_pack.h"
#include <spirv_msl.hpp>
#include "metal_cutout.h"
#include "metal_fetch.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <map>
#include <mutex>

namespace h3metal {
using Varyings = std::array<uint8_t, 32>;

struct Module {
    std::once_flag once;
    id<MTLLibrary> library;
    NSString *entry;
    uint32_t stage = 0, outputs = 0;
    bool needs_sizes = false;
    bool material_clip = false;
    MTLSize local_size = {};
    std::vector<Binding> bindings;
    Varyings widths = {};
};

struct PipelineCache {
    std::mutex lock;
    std::map<std::pair<uint64_t, Varyings>, Module> modules;
};

namespace {
// Metal requires identical types for each vertex/fragment varying. Some
// Performance permutations share a vertex shader but declare float3 vs
// float4 inputs (for example, TEXCOORD0 and COLOR1 on static SH). Match the
// fragment interface to its producer and restore the declared width on load.
// DXC emits direct OpLoads for these varyings. Extra components read zero.
bool match_varyings(const uint32_t *code, size_t words, const Varyings &widths, std::vector<uint32_t> &out)
{
    struct Input {
        uint32_t type, pointer, zero, original, desired;
    };
    spirv_cross::Compiler reflection(code, words);
    std::map<uint32_t, Input> inputs;
    for (const auto &r : reflection.get_shader_resources().stage_inputs) {
        uint32_t location = reflection.get_decoration(r.id, spv::DecorationLocation);
        if (location < widths.size() && widths[location])
            inputs[r.id] = {0, 0, 0, reflection.get_type(r.type_id).vecsize, widths[location]};
    }
    out.assign(code, code + 5);
    uint32_t next = code[3], scalar = 0, vector[5] = {}, pointer[5] = {};
    for (size_t i = 5; i < words;) {
        const auto *w = code + i;
        const uint32_t count = w[0] >> 16, op = w[0] & 0xffff;
        if (!count || count > words - i) return false;
        i += count;
        if (op == spv::OpTypeFloat && count == 3 && w[2] == 32) scalar = w[1];
        if (op == spv::OpTypeVector && count == 4 && w[2] == scalar && w[3] <= 4) vector[w[3]] = w[1];
        if (op == spv::OpTypePointer && count == 4 && w[2] == spv::StorageClassInput)
            for (unsigned n = 2; n <= 4; ++n)
                if (vector[n] == w[3]) pointer[n] = w[1];
        if (op == spv::OpVariable && count == 4 && inputs.count(w[2])) {
            auto &input = inputs.at(w[2]);
            input.type = vector[input.desired];
            input.pointer = pointer[input.desired];
            if (!input.type || !input.pointer) return false;
            input.zero = next++;
            out.insert(out.end(), {3u << 16 | spv::OpConstantNull, input.type, input.zero,
                                   w[0], input.pointer, w[2], w[3]});
        } else if (op == spv::OpLoad && count == 4 && inputs.count(w[3])) {
            const auto &input = inputs.at(w[3]);
            uint32_t value = next++;
            out.insert(out.end(), {w[0], input.type, value, w[3], (5u + input.original) << 16 | spv::OpVectorShuffle,
                                   w[1], w[2], value, input.zero});
            for (unsigned c = 0; c < input.original; ++c) out.push_back(c);
        } else {
            out.insert(out.end(), w, w + count);
        }
    }
    out[3] = next;
    return true;
}

bool translate(id<MTLDevice> device, Module &module, const uint32_t *code, size_t bytes, const Varyings &widths)
{
    // Apply the same ColorExpBias and tile-origin transformations as the
    // other Performance renderer before compiling. Non-fragment stages pass through.
    size_t patched_size = 0;
    std::unique_ptr<uint32_t, decltype(&free)> patched(vulkan_spirv_patch_fragment(code, bytes, &patched_size), free);
    if (patched) {
        bytes = patched_size;
        code = patched.get();
    }
    std::vector<uint32_t> linked;
    if (widths != Varyings{}) {
        if (!match_varyings(code, bytes / sizeof(*code), widths, linked)) return false;
        code = linked.data();
        bytes = linked.size() * sizeof(*code);
    }
    std::vector<uint32_t> optimized;
    if (guard_fetch_decode(code, bytes / sizeof(*code), optimized)) {
        code = optimized.data();
        bytes = optimized.size() * sizeof(*code);
    }
    std::vector<uint32_t> cutout;
    if (specialize_material_clip(code, bytes / sizeof(*code), cutout)) {
        module.material_clip = true;
        code = cutout.data();
        bytes = cutout.size() * sizeof(*code);
    }
    spirv_cross::CompilerMSL compiler(code, bytes / sizeof(*code));
    auto entries = compiler.get_entry_points_and_stages();
    if (entries.size() != 1) return false;
    auto &entry = entries.front();
    switch (entry.execution_model) {
    case spv::ExecutionModelVertex: module.stage = k_gpu_stage_vertex; break;
    case spv::ExecutionModelFragment:
        module.stage = k_gpu_stage_fragment;
        module.outputs = vulkan_spirv_output_mask(code, bytes);
        break;
    case spv::ExecutionModelGLCompute:
        module.stage = k_gpu_stage_compute;
        module.local_size = MTLSizeMake(compiler.get_execution_mode_argument(spv::ExecutionModeLocalSize, 0),
                                        compiler.get_execution_mode_argument(spv::ExecutionModeLocalSize, 1),
                                        compiler.get_execution_mode_argument(spv::ExecutionModeLocalSize, 2));
        break;
    default: return false; // the water hull/domain pair uses the frontend's CPU fallback
    }
    auto options = compiler.get_msl_options();
    options.set_msl_version(3, 0);
    options.buffer_size_buffer_index = sizes_slot;
    options.enable_clip_distance_user_varying = false;
    compiler.set_msl_options(options);

    const auto resources = compiler.get_shader_resources();
    const auto &varyings = module.stage == k_gpu_stage_vertex ? resources.stage_outputs : resources.stage_inputs;
    for (const auto &r : varyings) {
        const auto &type = compiler.get_type(r.type_id);
        uint32_t location = compiler.get_decoration(r.id, spv::DecorationLocation);
        if (location < module.widths.size() && type.basetype == spirv_cross::SPIRType::Float &&
            type.columns == 1 && type.array.empty() && type.vecsize >= 2 && type.vecsize <= 4)
            module.widths[location] = type.vecsize;
    }
    const auto source = compiler.compile();
    // SPIRV-Cross assigns dense, per-stage indices. Preserve the original
    // (set, binding) so draws can use the existing H3SP reflection unchanged.
    auto reflect = [&](const auto &list, uint32_t kind, uint32_t limit) {
        for (const auto &resource : list) {
            const uint32_t index = compiler.get_automatic_msl_resource_binding(resource.id);
            if (index == UINT32_MAX) continue; // optimized away
            const auto &type = compiler.get_type(resource.type_id);
            uint32_t count = 1;
            for (uint32_t dimension : type.array) {
                if (!dimension || dimension > limit / count) return false;
                count *= dimension;
            }
            if (index > limit - count) return false;
            module.bindings.push_back({ compiler.get_decoration(resource.id, spv::DecorationDescriptorSet),
                                        compiler.get_decoration(resource.id, spv::DecorationBinding), kind, index,
                                        count, module.stage });
        }
        return true;
    };
    if (!reflect(resources.uniform_buffers, k_gpu_binding_uniform_buffer, sizes_slot) ||
        !reflect(resources.storage_buffers, k_gpu_binding_storage_buffer, sizes_slot) ||
        !reflect(resources.separate_images, k_gpu_binding_sampled_image, 128) ||
        !reflect(resources.storage_images, k_gpu_binding_storage_image, 128) ||
        !reflect(resources.separate_samplers, k_gpu_binding_sampler, 16)) return false;
    module.needs_sizes = compiler.needs_buffer_size_buffer();
    auto &name = compiler.get_cleansed_entry_point_name(entry.name, entry.execution_model);
    module.entry = [NSString stringWithUTF8String:name.c_str()];
    auto *opts = [MTLCompileOptions new];
    opts.languageVersion = MTLLanguageVersion3_0;
    // Relax pixel arithmetic while preserving NaN and infinity tests in
    // the cubemap shaders. Keep position and export calculations precise.
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 150000
    if (@available(macOS 15.0, *))
        opts.mathMode = module.stage == k_gpu_stage_fragment ? MTLMathModeRelaxed : MTLMathModeSafe;
    else
#endif
        opts.fastMathEnabled = NO;
    NSError *error = nil;
    module.library = [device newLibraryWithSource:[NSString stringWithUTF8String:source.c_str()] options:opts error:&error];
    if (!module.library) report(error);
    return module.library != nil;
}

Module *load(Metal &m, s_shader_pack *pack, uint32_t index, const Varyings &widths = {})
{
    if (!pack || shader_pack_version(pack) != SHADER_PACK_VERSION || index >= shader_pack_module_count(pack))
        return nullptr;
    auto cache = std::atomic_load(&m.pipelines);
    if (!cache) {
        auto fresh = std::make_shared<PipelineCache>();
        if (std::atomic_compare_exchange_strong(&m.pipelines, &cache, fresh)) cache = fresh;
    }
    Module *module;
    {
        std::lock_guard<std::mutex> guard(cache->lock);
        module = &cache->modules[{shader_pack_module_hash(pack, index), widths}];
    }
    std::call_once(module->once, [&] {
        @autoreleasepool {
            size_t bytes = 0;
            const uint32_t *code = shader_pack_module_code(pack, index, &bytes);
            try {
                if (code && translate(m.device, *module, code, bytes, widths)) return;
                fprintf(stderr, "Metal: could not compile shader pack module %u\n", index);
            } catch (const std::exception &e) {
                fprintf(stderr, "Metal: shader pack module %u: %s\n", index, e.what());
            }
        }
    });
    return module->library ? module : nullptr;
}

id<MTLFunction> specialize(const Module &module, const s_gpu_graphics_state &state, bool material_clip = true)
{
    if (module.stage != k_gpu_stage_fragment)
        return [module.library newFunctionWithName:module.entry];
    // The upper 16 bits of the packed X origin carry alpha enable,
    // comparison function and reference (shaderpack/alpha_test.odin).
    auto *values = [MTLFunctionConstantValues new];
    const uint32_t control = uint32_t(state.fragcoord_offset[0]) >> 16;
    const bool enabled = (control & 0x80u) != 0;
    const uint32_t alpha = control & 0xff07u;
    [values setConstantValue:&enabled type:MTLDataTypeBool atIndex:0];
    [values setConstantValue:&alpha type:MTLDataTypeUInt atIndex:0x7e36];
    if (module.material_clip)
        [values setConstantValue:&material_clip type:MTLDataTypeBool atIndex:material_clip_spec];
    for (uint32_t i = 0; i < GPU_MAX_COLOR_ATTACHMENTS; ++i) {
        const float scale = std::ldexp(1.0f, std::clamp(state.color_exp_bias[i], -32, 31));
        [values setConstantValue:&scale type:MTLDataTypeFloat atIndex:VULKAN_SPEC_COLOR_EXP_SCALE + i];
    }
    const float offset[] = {float(int16_t(state.fragcoord_offset[0])), float(state.fragcoord_offset[1])};
    [values setConstantValues:offset type:MTLDataTypeFloat withRange:NSMakeRange(VULKAN_SPEC_FRAGCOORD_OFFSET, 2)];
    NSError *error = nil;
    auto fn = [module.library newFunctionWithName:module.entry constantValues:values error:&error];
    if (!fn) report(error);
    return fn;
}

MTLVertexFormat vertex_format(uint32_t format)
{
    switch (format) {
    case k_gpu_format_b8g8r8a8_unorm: return MTLVertexFormatUChar4Normalized_BGRA;
    case k_gpu_format_r8g8b8a8_unorm: return MTLVertexFormatUChar4Normalized;
    case k_gpu_format_r8g8b8a8_snorm: return MTLVertexFormatChar4Normalized;
    case k_gpu_format_r8g8b8a8_uscaled:
    case k_gpu_format_r8g8b8a8_uint: return MTLVertexFormatUChar4;
    case k_gpu_format_r8g8b8a8_sscaled:
    case k_gpu_format_r8g8b8a8_sint: return MTLVertexFormatChar4;
    case k_gpu_format_a2b10g10r10_unorm: return MTLVertexFormatUInt1010102Normalized;
    case k_gpu_format_a2b10g10r10_snorm: return MTLVertexFormatInt1010102Normalized;
    case k_gpu_format_r16g16_unorm: return MTLVertexFormatUShort2Normalized;
    case k_gpu_format_r16g16_snorm: return MTLVertexFormatShort2Normalized;
    case k_gpu_format_r16g16_uscaled:
    case k_gpu_format_r16g16_uint: return MTLVertexFormatUShort2;
    case k_gpu_format_r16g16_sscaled:
    case k_gpu_format_r16g16_sint: return MTLVertexFormatShort2;
    case k_gpu_format_r16g16_sfloat: return MTLVertexFormatHalf2;
    case k_gpu_format_r16g16b16a16_unorm: return MTLVertexFormatUShort4Normalized;
    case k_gpu_format_r16g16b16a16_snorm: return MTLVertexFormatShort4Normalized;
    case k_gpu_format_r16g16b16a16_uscaled:
    case k_gpu_format_r16g16b16a16_uint: return MTLVertexFormatUShort4;
    case k_gpu_format_r16g16b16a16_sscaled:
    case k_gpu_format_r16g16b16a16_sint: return MTLVertexFormatShort4;
    case k_gpu_format_r16g16b16a16_sfloat: return MTLVertexFormatHalf4;
    case k_gpu_format_r32_uint: return MTLVertexFormatUInt;
    case k_gpu_format_r32g32_uint: return MTLVertexFormatUInt2;
    case k_gpu_format_r32g32b32a32_uint: return MTLVertexFormatUInt4;
    case k_gpu_format_r32_sint: return MTLVertexFormatInt;
    case k_gpu_format_r32g32_sint: return MTLVertexFormatInt2;
    case k_gpu_format_r32g32b32a32_sint: return MTLVertexFormatInt4;
    case k_gpu_format_r32_sfloat: return MTLVertexFormatFloat;
    case k_gpu_format_r32g32_sfloat: return MTLVertexFormatFloat2;
    case k_gpu_format_r32g32b32_sfloat: return MTLVertexFormatFloat3;
    case k_gpu_format_r32g32b32a32_sfloat: return MTLVertexFormatFloat4;
    default: return MTLVertexFormatInvalid;
    }
}

bool vertex_layout(Pipeline &p, MTLRenderPipelineDescriptor *desc, s_shader_pack *pack, uint32_t shader,
                   const s_shader_pack_shader_info &vs, const s_xenos_vertex_declaration *declaration)
{
    if (!vs.input_count) return true;
    s_xenos_vertex_declaration derived;
    if (!declaration) {
        uint32_t transfer = 0;
        if (vs.entry_point >= k_shader_pack_entry_static_prt_ambient &&
            vs.entry_point <= k_shader_pack_entry_static_prt_quadratic)
            transfer = vs.entry_point - k_shader_pack_entry_static_prt_ambient + 1;
        if (!xenos_vertex_declaration_for_entry_point(vs.vertex_type, vs.entry_point, transfer, &derived)) return false;
        declaration = &derived;
    }
    if (vs.input_count > XENOS_VERTEX_MAX_ATTRIBUTES) return false;
    s_shader_pack_input inputs[XENOS_VERTEX_MAX_ATTRIBUTES];
    for (uint32_t i = 0; i < vs.input_count; ++i)
        if (!shader_pack_get_input(pack, shader, i, &inputs[i])) return false;
    s_xenos_vertex_input layout;
    if (xenos_vertex_input_build(declaration, inputs, vs.input_count, &layout, nullptr) != k_xenos_vertex_input_ok)
        return false;
    auto *vd = [MTLVertexDescriptor vertexDescriptor];
    p.null_binding = layout.null_binding;
    for (uint32_t i = 0; i < layout.binding_count; ++i) {
        auto &b = layout.bindings[i];
        auto *stream = vd.layouts[vertex_base + b.binding];
        if (b.binding != p.null_binding) p.streams |= 1u << b.binding;
        if (!b.stride) {
            stream.stepFunction = MTLVertexStepFunctionConstant;
            stream.stepRate = 0;
            stream.stride = XENOS_VERTEX_NULL_BUFFER_SIZE;
        } else {
            stream.stepFunction = b.input_rate == k_xenos_vertex_rate_instance ? MTLVertexStepFunctionPerInstance
                                                                                : MTLVertexStepFunctionPerVertex;
            stream.stepRate = 1;
            stream.stride = b.stride;
        }
    }
    for (uint32_t i = 0; i < layout.attribute_count; ++i) {
        auto &a = layout.attributes[i];
        MTLVertexFormat format = vertex_format(a.format);
        if (format == MTLVertexFormatInvalid || a.location >= 31) return false;
        auto *attribute = vd.attributes[a.location];
        attribute.format = format;
        attribute.offset = a.offset;
        attribute.bufferIndex = vertex_base + a.binding;
    }
    desc.vertexDescriptor = vd;
    return true;
}

MTLBlendFactor blend_factor(uint32_t factor)
{
    static constexpr MTLBlendFactor factors[] = {
        MTLBlendFactorZero, MTLBlendFactorOne,
        MTLBlendFactorSourceColor, MTLBlendFactorOneMinusSourceColor,
        MTLBlendFactorDestinationColor, MTLBlendFactorOneMinusDestinationColor,
        MTLBlendFactorSourceAlpha, MTLBlendFactorOneMinusSourceAlpha,
        MTLBlendFactorDestinationAlpha, MTLBlendFactorOneMinusDestinationAlpha,
        MTLBlendFactorBlendColor, MTLBlendFactorOneMinusBlendColor,
        MTLBlendFactorBlendAlpha, MTLBlendFactorOneMinusBlendAlpha,
        MTLBlendFactorSourceAlphaSaturated
    };
    return factor < std::size(factors) ? factors[factor] : MTLBlendFactorZero;
}

void apply_blend(MTLRenderPipelineColorAttachmentDescriptor *target, const s_gpu_blend_attachment &blend)
{
    // D3D stores R at bit zero. Metal stores A there.
    MTLColorWriteMask mask = MTLColorWriteMaskNone;
    if (blend.write_mask & GPU_COLOR_WRITE_R) mask |= MTLColorWriteMaskRed;
    if (blend.write_mask & GPU_COLOR_WRITE_G) mask |= MTLColorWriteMaskGreen;
    if (blend.write_mask & GPU_COLOR_WRITE_B) mask |= MTLColorWriteMaskBlue;
    if (blend.write_mask & GPU_COLOR_WRITE_A) mask |= MTLColorWriteMaskAlpha;
    target.writeMask = mask;
    if (!blend.enable || !mask) return;
    target.blendingEnabled = YES;
    target.sourceRGBBlendFactor = blend_factor(blend.src_color);
    target.destinationRGBBlendFactor = blend_factor(blend.dst_color);
    target.sourceAlphaBlendFactor = blend_factor(blend.src_alpha);
    target.destinationAlphaBlendFactor = blend_factor(blend.dst_alpha);
    // The blend operations, comparison functions and stencil operations
    // in gpu_backend.h are in Metal order.
    target.rgbBlendOperation = MTLBlendOperation(blend.color_op);
    target.alphaBlendOperation = MTLBlendOperation(blend.alpha_op);
}

void add_bindings(Pipeline &p, const Module &module)
{
    p.bindings.insert(p.bindings.end(), module.bindings.begin(), module.bindings.end());
    if (module.needs_sizes) p.size_stages |= module.stage;
}

// Both passes draw the same cutout geometry. Sampling the cutout
// twice can disagree at leaf edges and leave raw albedo in the lit scene.
// Warm a second lighting PSO that accepts only the first pass's depth.
// Depth state is dynamic, so keep the original PSO for unmatched draws.
id<MTLFunction> prepare_cutout(Pipeline &p, const s_shader_pack_shader_info &ps, const Module &fragment)
{
    const auto &s = p.state;
    constexpr char foliage[] = "shaders\\foliage_templates\\";
    constexpr char material[] = "shaders\\shader_templates\\";
    constexpr uint32_t alpha_ge_half = (128u << 8) | 0x80u | k_gpu_compare_greater_equal;
    if (ps.kind != k_shader_pack_kind_template ||
        (uint32_t(s.fragcoord_offset[0]) >> 16) != alpha_ge_half || s.alpha_to_coverage || s.sample_count > 1 ||
        !s.depth_format || s.color_attachment_count != 2) return nil;
    if (strncmp(ps.name, foliage, sizeof(foliage) - 1) == 0)
        p.cutout = Cutout::foliage;
    else if (fragment.material_clip && strncmp(ps.name, material, sizeof(material) - 1) == 0)
        p.cutout = Cutout::material;
    else return nil;
    if (ps.entry_point == k_shader_pack_entry_albedo) {
        p.cutout_albedo = true;
    } else if ((ps.entry_point >= k_shader_pack_entry_static_per_pixel &&
                ps.entry_point <= k_shader_pack_entry_static_prt_quadratic) ||
               ps.entry_point == k_shader_pack_entry_static_per_vertex_color) {
        auto coverage = s;
        coverage.fragcoord_offset[0] &= 0xffff; // disable the duplicate alpha test, retain signed tile origin
        return specialize(fragment, coverage, false);
    }
    return nil;
}

s_gpu_pipeline *graphics(s_gpu_backend *gpu, s_shader_pack *pack, uint32_t vertex, uint32_t fragment,
                         const s_xenos_vertex_declaration *decl, const s_gpu_graphics_state *s)
{
    @autoreleasepool {
        s_shader_pack_shader_info vs, ps;
        auto &m = state(gpu);
        if (!s || s->topology == k_gpu_topology_patch_list || s->color_attachment_count > GPU_MAX_COLOR_ATTACHMENTS ||
            !shader_pack_get_shader(pack, vertex, &vs) || vs.stage != k_shader_pack_stage_vertex)
            return nullptr;
        auto p = std::make_unique<Pipeline>();
        auto *desc = [MTLRenderPipelineDescriptor new];
        p->state = *s;
        auto *v = load(m, pack, vs.module_index);
        if (!v || v->stage != k_gpu_stage_vertex) return nullptr;
        if (!vertex_layout(*p, desc, pack, vertex, vs, decl)) {
            fprintf(stderr, "Metal: unsupported vertex layout for %s\n", vs.name);
            return nullptr;
        }
        desc.vertexFunction = specialize(*v, *s);
        if (!desc.vertexFunction) return nullptr;
        add_bindings(*p, *v);
        uint32_t outputs = 0;
        id<MTLFunction> coverage_function = nil;
        if (fragment != SHADER_PACK_NOT_FOUND) {
            if (!shader_pack_get_shader(pack, fragment, &ps) || ps.stage != k_shader_pack_stage_pixel) return nullptr;
            auto *f = load(m, pack, ps.module_index);
            if (!f || f->stage != k_gpu_stage_fragment) return nullptr;
            Varyings adjust = {};
            for (size_t i = 0; i < adjust.size(); ++i)
                if (f->widths[i] && f->widths[i] != v->widths[i]) adjust[i] = v->widths[i];
            if (adjust != Varyings{}) {
                f = load(m, pack, ps.module_index, adjust);
                if (!f) return nullptr;
            }
            desc.fragmentFunction = specialize(*f, *s);
            if (!desc.fragmentFunction) return nullptr;
            coverage_function = prepare_cutout(*p, ps, *f);
            add_bindings(*p, *f);
            outputs = f->outputs;
        }
        if (m.profile) {
            const auto &shader = fragment == SHADER_PACK_NOT_FOUND ? vs : ps;
            p->shader_name = shader.name;
            p->shader_module = shader.module_index;
        }
        desc.rasterSampleCount = std::max(1u, s->sample_count);
        desc.alphaToCoverageEnabled = s->alpha_to_coverage;
        for (uint32_t i = 0; i < s->color_attachment_count; ++i) {
            if (!s->color_formats[i]) continue;
            auto *target = desc.colorAttachments[i];
            target.pixelFormat = pixel_format(s->color_formats[i]);
            if (target.pixelFormat == MTLPixelFormatInvalid) return nullptr;
            if (outputs & (1u << i)) apply_blend(target, s->blend[i]);
            else target.writeMask = MTLColorWriteMaskNone;
        }
        desc.depthAttachmentPixelFormat = pixel_format(s->depth_format);
        desc.stencilAttachmentPixelFormat = pixel_format(s->stencil_format);
        NSError *error = nil;
        p->render = [m.device newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!p->render) {
            fprintf(stderr, "Metal: graphics pipeline %u/%u\n", vertex, fragment);
            report(error);
            return nullptr;
        }
        if (coverage_function) {
            desc.fragmentFunction = coverage_function;
            p->cutout_lighting = [m.device newRenderPipelineStateWithDescriptor:desc error:&error];
            if (p->cutout_lighting) ++m.pipelines_created;
            else report(error);
        }
        ++m.pipelines_created;
        return reinterpret_cast<s_gpu_pipeline *>(p.release());
    }
}

s_gpu_pipeline *compute(s_gpu_backend *gpu, s_shader_pack *pack, uint32_t shader)
{
    @autoreleasepool {
        s_shader_pack_shader_info cs;
        if (!shader_pack_get_shader(pack, shader, &cs) || cs.stage != k_shader_pack_stage_compute) return nullptr;
        auto &m = state(gpu);
        auto *module = load(m, pack, cs.module_index);
        if (!module || module->stage != k_gpu_stage_compute) return nullptr;
        auto p = std::make_unique<Pipeline>();
        auto function = specialize(*module, p->state);
        if (!function) return nullptr;
        NSError *error = nil;
        p->compute = [m.device newComputePipelineStateWithFunction:function error:&error];
        if (!p->compute) {
            report(error);
            return nullptr;
        }
        p->local_size = module->local_size;
        if (m.profile) p->shader_name = cs.name;
        add_bindings(*p, *module);
        ++m.pipelines_created;
        return reinterpret_cast<s_gpu_pipeline *>(p.release());
    }
}
} // namespace

void install_pipelines(s_gpu_backend_ops &ops)
{
    ops.pack_shader_module = [](s_gpu_backend *gpu, s_shader_pack *pack, uint32_t index, const char **entry) {
        auto *module = load(state(gpu), pack, index);
        if (entry) *entry = module ? module->entry.UTF8String : nullptr;
        return reinterpret_cast<gpu_shader>(module);
    };
    ops.pack_release = [](s_gpu_backend *gpu) { state(gpu).pipelines.reset(); };
    ops.pack_graphics_pipeline = graphics;
    ops.pack_compute_pipeline = compute;
    ops.pipeline_destroy = [](s_gpu_backend *, s_gpu_pipeline *p) { delete reinterpret_cast<Pipeline *>(p); };
    ops.pipeline_bind_layout = [](const s_gpu_backend *, const s_gpu_pipeline *p, uint32_t set) -> gpu_bind_layout {
        // Each stage owns its own set, identified by the first entry in
        // its immutable reflection. A shader without resources needs no set.
        for (auto &binding : pipeline(p).bindings)
            if (binding.set == set) return reinterpret_cast<gpu_bind_layout>(const_cast<Binding *>(&binding));
        return nullptr;
    };
    ops.pipeline_vertex_streams = [](const s_gpu_backend *, const s_gpu_pipeline *p) { return pipeline(p).streams; };
    ops.graphics_state_static_key = [](const s_gpu_backend *, const s_gpu_graphics_state *s, s_gpu_graphics_state *out) {
        // Metal sets raster, depth/stencil and blend constants on the encoder.
        // Attachment formats, blend equations and vertex strides stay in the PSO.
        *out = *s;
        constexpr size_t first = offsetof(s_gpu_graphics_state, cull_mode);
        constexpr size_t end = offsetof(s_gpu_graphics_state, sample_count);
        std::memset(reinterpret_cast<uint8_t *>(out) + first, 0, end - first);
        std::memset(out->blend_constants, 0, sizeof(out->blend_constants));
    };
    // Original (ABI 5/6) and Vulkan pipeline libraries are not advertised.
    ops.xenos_layout = [](s_gpu_backend *, s_shader_pack *, s_gpu_xenos_layout *) { return 0; };
}
} // namespace h3metal
