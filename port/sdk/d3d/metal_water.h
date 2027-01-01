#pragma once
#include "d3d_port_buffer.h"
#include "gpu_backend.h"
#include <cstdlib>
#include <cstring>

namespace h3metal {
// The CPU tessellator emits 240 bytes per grid point. Keep an immutable
// copy on Metal only for repeated grids. Positions, UVs and every other
// corner attribute are covered by the frontend's static patch cache.
struct WaterGrid {
    uint16_t *segments;
    uint32_t repeats;
    uint32_t last_use;
    s_gpu_buffer *buffer;
    s_port_vk_indices indices;
    s_port_vk_geometry geometry;

    void release_mesh(s_gpu_backend *gpu, uint32_t &used)
    {
        if (buffer) {
            used -= geometry.stream0.size + indices.size;
            gpu_buffer_retire(gpu, buffer);
        }
        buffer = nullptr;
        geometry = {};
        indices = {};
        repeats = 0;
    }

    void reset(s_gpu_backend *gpu, uint32_t &used)
    {
        release_mesh(gpu, used);
        free(segments);
        *this = {};
    }

    // The parent resets this entry whenever the patch count or source changes.
    // Store all three rounded edge counts, not just their maximum. Each count
    // is in [1,16] and can independently change the barycentrics on that edge.
    template<class Segments>
    bool stable(s_gpu_backend *gpu, uint32_t &used, uint32_t patches, Segments level)
    {
        bool same = segments != nullptr;
        if (!segments) {
            segments = static_cast<uint16_t *>(malloc(patches * sizeof(*segments)));
            if (!segments) return false;
        }
        for (uint32_t p = 0; p < patches; ++p) {
            uint16_t key = 0;
            for (uint32_t e = 0; e < 3; ++e)
                key |= (level(3u * p + e) - 1u) << (4u * e);
            if (!same || segments[p] != key) {
                same = false;
                segments[p] = key;
            }
        }
        if (!same) {
            release_mesh(gpu, used);
            return false;
        }
        // Require three consecutive uses before allocating an immutable buffer.
        return buffer || ++repeats == 2;
    }

    static constexpr uint32_t budget = 16u << 20;

    void save(s_gpu_backend *gpu, uint32_t &used, const s_port_vk_geometry &source)
    {
        const uint32_t vb = source.stream0.size, ib = source.indices->size;
        if (vb < 65536 || vb > budget - used || ib > budget - used - vb) return;
        buffer = gpu_buffer_create(gpu, vb + ib, k_gpu_buffer_vertex | k_gpu_buffer_index, k_gpu_memory_upload);
        if (!buffer) return;
        auto *p = static_cast<uint8_t *>(gpu_buffer_mapped(gpu, buffer));
        if (!p) {
            gpu_buffer_destroy(gpu, buffer);
            buffer = nullptr;
            return;
        }
        memcpy(p, source.stream0.data, vb);
        memcpy(p + vb, source.indices->data, ib);
        indices = *source.indices;
        indices.data = p + vb;
        geometry = source;
        geometry.indices = &indices;
        geometry.stream0.data = p;
        used += vb + ib;
    }
};
}
