// Opt-in stage timestamps. A slot's counters belong to its command buffer
// until wait_slot retires that buffer, just like the visibility results.
#include "metal_internal.h"
#include "../runtime/port_runtime.h"
#include <algorithm>
#include <cstdlib>
#include <map>
#include <string>
#include <tuple>
#include <vector>

namespace h3metal {
namespace {
constexpr unsigned sample_limit = 4096, report_frames = 240;
enum Kind { render, compute, blit };
constexpr const char *kind_names[] = {"render", "compute", "blit"};
using Key = std::tuple<Kind, std::string, uint32_t, uint32_t>;
// These operations are outside the main command buffer's timestamp range.
struct External {
    unsigned uploads = 0, acquisitions = 0;
    uint64_t staged_bytes = 0, drawable_ns = 0;
};
struct Draw {
    size_t pass;
    std::string shader;
    uint64_t vertices;
    uint32_t module, counter;
};
struct Frame {
    id<MTLCounterSampleBuffer> buffer;
    std::vector<Key> passes;
    unsigned samples = 0;
    MTLTimestamp cpu_start = 0, gpu_start = 0;
    External external;
    uint32_t *cursor = nullptr;
    id<MTLBuffer> visibility;
    std::vector<Draw> draws;
    unsigned sequence = 0;
};
struct Total {
    double ms = 0, vertex = 0;
    unsigned count = 0;
};
}

struct Profile {
    Frame slots[GPU_FRAMES_MAX];
    std::map<Key, Total> totals;
    unsigned frames = 0, invalid = 0, dropped = 0;
    double command_ms = 0, stage_ms[3] = {};
    External external;
    unsigned sequence = 0;
    bool coverage = false;

    void print()
    {
        char line[512];
        snprintf(line, sizeof(line),
                 "Metal GPU profile (%u frames) command %.3f ms/frame, overlapping stage sums "
                 "render %.3f compute %.3f blit %.3f ms/frame, %u invalid, %u dropped\n",
                 frames, command_ms / frames, stage_ms[render] / frames, stage_ms[compute] / frames,
                 stage_ms[blit] / frames, invalid, dropped);
        port_write_error(line);
        // Stable order for equal times. Each render label names its first
        // draw, even when later draws in the same pass use other shaders.
        std::vector<const decltype(totals)::value_type *> ranked;
        unsigned counts[3] = {};
        for (const auto &entry : totals) {
            counts[std::get<0>(entry.first)] += entry.second.count;
            ranked.push_back(&entry);
        }
        snprintf(line, sizeof(line), "Metal GPU encoders/frame render %.2f compute %.2f blit %.2f\n",
                 double(counts[render]) / frames, double(counts[compute]) / frames, double(counts[blit]) / frames);
        port_write_error(line);
        snprintf(line, sizeof(line), "Metal GPU separate uploads %u (%.2f MiB), nextDrawable %u calls (%.3f ms/frame)\n",
                 external.uploads, external.staged_bytes / 1048576., external.acquisitions,
                 external.drawable_ns * 1e-6 / frames);
        port_write_error(line);
        external = {};
        std::stable_sort(ranked.begin(), ranked.end(), [](auto a, auto b) { return a->second.ms > b->second.ms; });
        if (ranked.size() > 20) ranked.resize(20);
        for (auto *entry : ranked) {
            const auto &[kind, label, w, h] = entry->first;
            const auto &t = entry->second;
            char stages[96] = {};
            if (kind == render)
                snprintf(stages, sizeof(stages), " (vertex %.3f fragment %.3f) first",
                         t.vertex / frames, (t.ms - t.vertex) / frames);
            char size[32] = "batch";
            if (w || h) snprintf(size, sizeof(size), "%ux%u", w, h);
            snprintf(line, sizeof(line), "Metal GPU   %-7s %s %.2f passes/frame %.3f ms/frame%s %.300s\n",
                     kind_names[kind], size, double(t.count) / frames, t.ms / frames, stages, label.c_str());
            port_write_error(line);
        }
        totals.clear();
        frames = invalid = dropped = 0;
        command_ms = stage_ms[render] = stage_ms[compute] = stage_ms[blit] = 0;
    }
};

void init_profile(Metal &m)
{
    const char *value = getenv("HALO3_METAL_PROFILE");
    if (!value || (strcmp(value, "1") && strcmp(value, "draws"))) return;
    auto desc = [MTLCounterSampleBufferDescriptor new];
    if ([m.device supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary]) {
        for (id<MTLCounterSet> set in m.device.counterSets) {
            if ([set.name isEqualToString:MTLCommonCounterSetTimestamp]) {
                desc.counterSet = set;
                break;
            }
        }
    }
    if (!desc.counterSet) {
        port_write_error("Metal GPU profile unavailable. Stage timestamps are unsupported.\n");
        return;
    }
    desc.storageMode = MTLStorageModeShared;
    desc.sampleCount = sample_limit;
    auto profile = std::make_shared<Profile>();
    profile->coverage = !strcmp(value, "draws");
    for (unsigned i = 0; i < m.api.caps.frames_in_flight; ++i) {
        NSError *error = nil;
        auto &f = profile->slots[i];
        f.buffer = [m.device newCounterSampleBufferWithDescriptor:desc error:&error];
        if (!f.buffer) {
            port_write_error("Metal GPU profile unavailable. Could not allocate timestamp buffers.\n");
            report(error);
            return;
        }
        f.passes.reserve(256);
    }
    m.profile = std::move(profile);
    port_write_error("Metal GPU profile enabled. Reporting stage timestamps every 240 frames.\n");
}

void begin_profile(Metal &m)
{
    auto &f = m.profile->slots[m.frame];
    f.samples = 0;
    f.passes.clear();
    f.external = {};
    f.cursor = nullptr;
    f.draws.clear();
    f.sequence = ++m.profile->sequence;
    m.profile_draws = m.profile->coverage && f.sequence % report_frames == 0;
    [m.device sampleTimestamps:&f.cpu_start gpuTimestamp:&f.gpu_start];
}

void finish_profile(Metal &m, unsigned slot)
{
    // Called outside the frame autorelease pool and only after GPU completion.
    @autoreleasepool {
        auto &p = *m.profile;
        auto &f = p.slots[slot];
        // Consume results after normal slot retirement. Counting samples can
        // affect early depth rejection, so take one diagnostic frame per block.
        if (!f.draws.empty()) {
            const auto *samples = static_cast<const uint64_t *>(f.visibility.contents);
            char line[768];
            for (size_t i = 0; i < f.draws.size(); ++i) {
                const auto &d = f.draws[i];
                const auto &[kind, label, w, h] = f.passes[d.pass];
                long long covered = d.counter == UINT32_MAX ? -1 : samples[d.counter];
                snprintf(line, sizeof(line), "Metal draw %u %zu %zu %ux%u %u %llu %lld %.300s\n",
                         f.sequence, d.pass, i, w, h, d.module, d.vertices, covered, d.shader.c_str());
                port_write_error(line);
            }
        }
        MTLTimestamp cpu_end, gpu_end;
        [m.device sampleTimestamps:&cpu_end gpuTimestamp:&gpu_end];
        NSData *data = f.samples ? [f.buffer resolveCounterRange:NSMakeRange(0, f.samples)] : nil;
        // The paired CPU readings are nanoseconds. GPU clock units can differ.
        if (gpu_end > f.gpu_start && cpu_end > f.cpu_start &&
            data.length == sizeof(MTLCounterResultTimestamp) * f.samples) {
            const double ms_per_tick = 1e-6 * double(cpu_end - f.cpu_start) / double(gpu_end - f.gpu_start);
            const auto *times = static_cast<const MTLCounterResultTimestamp *>(data.bytes);
            auto interval = [&](unsigned i) -> double {
                const auto start = times[i].timestamp, end = times[i + 1].timestamp;
                // Also reject untouched samples from an earlier use of this slot.
                if (start < f.gpu_start || end > gpu_end || end < start || end == MTLCounterErrorValue) {
                    ++p.invalid;
                    return 0;
                }
                return (end - start) * ms_per_tick;
            };
            unsigned i = 0;
            for (const auto &key : f.passes) {
                auto kind = std::get<0>(key);
                auto &total = p.totals[key];
                ++total.count;
                const double vertex = kind == render ? interval(i) : 0;
                if (kind == render) i += 2;
                const double duration = vertex + interval(i);
                i += 2;
                total.vertex += vertex;
                total.ms += duration;
                p.stage_ms[kind] += duration;
            }
        } else {
            p.invalid += f.samples / 2;
        }
        p.command_ms += m.stats.gpu_frame_ms;
        p.external.uploads += f.external.uploads;
        p.external.staged_bytes += f.external.staged_bytes;
        p.external.acquisitions += f.external.acquisitions;
        p.external.drawable_ns += f.external.drawable_ns;
        if (++p.frames == report_frames) p.print();
    }
}

void profile_upload(Metal &m, size_t bytes)
{
    auto &x = m.profile->slots[m.frame].external;
    ++x.uploads;
    x.staged_bytes += bytes;
}

void profile_drawable(Metal &m, uint64_t nanoseconds)
{
    auto &x = m.profile->slots[m.frame].external;
    ++x.acquisitions;
    x.drawable_ns += nanoseconds;
}

static bool reserve_pass(Metal &m, Kind kind, const char *label, uint32_t w, uint32_t h)
{
    auto &f = m.profile->slots[m.frame];
    const unsigned count = kind == render ? 4 : 2;
    if (f.samples + count > sample_limit) {
        ++m.profile->dropped;
        return false;
    }
    f.passes.emplace_back(kind, label, w, h);
    f.samples += count;
    return true;
}

bool profile_render(Metal &m, MTLRenderPassDescriptor *pass, const char *label, uint32_t w, uint32_t h,
                    uint32_t *visibility_cursor)
{
    auto &f = m.profile->slots[m.frame];
    f.cursor = nullptr;
    if (!reserve_pass(m, render, label, w, h)) return false;
    if (m.profile_draws && visibility_cursor) {
        f.cursor = visibility_cursor;
        f.visibility = pass.visibilityResultBuffer;
    }
    auto a = pass.sampleBufferAttachments[0];
    a.sampleBuffer = f.buffer;
    a.startOfVertexSampleIndex = f.samples - 4;
    a.endOfVertexSampleIndex = f.samples - 3;
    a.startOfFragmentSampleIndex = f.samples - 2;
    a.endOfFragmentSampleIndex = f.samples - 1;
    return true;
}

void profile_draw(Metal &m, const char *shader, uint32_t module, uint64_t vertices)
{
    auto &f = m.profile->slots[m.frame];
    if (m.profile_first_draw) {
        std::get<1>(f.passes.back()) = shader;
        m.profile_first_draw = false;
    }
    if (!m.profile_draws || !f.cursor) return;
    // Never change the counter within a game occlusion query. Leave at
    // least half of the visibility buffer for queries and mark gaps as -1.
    uint32_t index = UINT32_MAX;
    if (!m.api.ops->occlusion_active(&m.api)) {
        if (*f.cursor < f.visibility.length / (2 * sizeof(uint64_t))) {
            index = (*f.cursor)++;
            [m.encoder setVisibilityResultMode:MTLVisibilityResultModeCounting offset:index * sizeof(uint64_t)];
        } else {
            [m.encoder setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0];
        }
    }
    f.draws.push_back({f.passes.size() - 1, shader, vertices, module, index});
}

template<typename Descriptor>
static void attach(Metal &m, Descriptor *pass)
{
    auto &f = m.profile->slots[m.frame];
    auto a = pass.sampleBufferAttachments[0];
    a.sampleBuffer = f.buffer;
    a.startOfEncoderSampleIndex = f.samples - 2;
    a.endOfEncoderSampleIndex = f.samples - 1;
}

id<MTLComputeCommandEncoder> profile_compute(Metal &m, const char *label, uint32_t w, uint32_t h, MTLDispatchType type)
{
    if (!reserve_pass(m, compute, label, w, h)) return [m.commands computeCommandEncoderWithDispatchType:type];
    auto pass = [MTLComputePassDescriptor computePassDescriptor];
    pass.dispatchType = type;
    attach(m, pass);
    return [m.commands computeCommandEncoderWithDescriptor:pass];
}

id<MTLBlitCommandEncoder> profile_blit(Metal &m, const char *label, uint32_t w, uint32_t h)
{
    if (!reserve_pass(m, blit, label, w, h)) return [m.commands blitCommandEncoder];
    auto pass = [MTLBlitPassDescriptor blitPassDescriptor];
    attach(m, pass);
    return [m.commands blitCommandEncoderWithDescriptor:pass];
}
} // namespace h3metal
