#pragma once

#import <Metal/Metal.h>
#include "metal_internal.h"
#include <string>
#include <vector>

namespace h3metal {
// Metal has separate per-stage namespaces for buffers, textures and samplers.
// Reserve the high 16 vertex buffer slots for D3D streams.
constexpr uint32_t vertex_base = 15;
constexpr uint32_t sizes_slot = vertex_base - 1; // byte lengths for SPIR-V OpArrayLength

struct Binding {
    uint32_t set, binding; // H3SP descriptor set and register
    uint32_t kind;         // e_gpu_binding_type
    uint32_t metal_index, count;
    uint32_t stage;        // e_gpu_stage
};

struct Pipeline {
    id<MTLRenderPipelineState> render;
    id<MTLRenderPipelineState> cutout_lighting;
    Cutout cutout = Cutout::foliage;
    bool cutout_albedo = false;
    id<MTLComputePipelineState> compute;
    MTLSize local_size = {};
    s_gpu_graphics_state state = {};
    std::vector<Binding> bindings;
    uint32_t streams = 0, null_binding = UINT32_MAX;
    uint32_t size_stages = 0;
    std::string shader_name; // retained only for GPU profiling
    uint32_t shader_module = 0;
};

inline const Pipeline &pipeline(const s_gpu_pipeline *p) { return *reinterpret_cast<const Pipeline *>(p); }
}
