#pragma once

#include <spirv.hpp>
#include <cstddef>
#include <cstdint>
#include <vector>

namespace h3metal {
// Private Metal specialization, following the pack's alpha control at 0x7e36.
// Default to executing the material's own clip, even when D3D alpha testing
// is disabled. Only the matched depth-equal lighting PSO turns it off.
constexpr uint32_t material_clip_spec = 0x7e37;

// Recognize DXC's clip(sample.a - 128/255) in the fragment entry point.
// Keep the sample and its alpha output. Gate only the discard branch, never
// the separate fixed-function alpha helper or any other material logic.
inline bool specialize_material_clip(const uint32_t *code, size_t words, std::vector<uint32_t> &out)
{
    if (!code || words < 5 || code[0] != spv::MagicNumber || code[3] > 0x3ffffdu) return false;
    uint32_t entry = 0, function = 0, fp = 0, zero = 0, threshold = 0;
    const uint32_t *types = nullptr, *functions = nullptr, *test = nullptr, *previous = nullptr;
    auto is = [](const uint32_t *p, spv::Op op, unsigned count) { return p[0] == (count << 16 | op); };
    for (size_t i = 5; i < words;) {
        const uint32_t *w = code + i;
        const uint32_t n = w[0] >> 16;
        if (!n || n > words - i) return false;
        if (is(w, spv::OpDecorate, 4) && w[2] == spv::DecorationSpecId && w[3] == material_clip_spec)
            return false;
        const auto op = spv::Op(w[0] & 65535);
        if (op == spv::OpEntryPoint) {
            if (entry || n < 4 || w[1] != spv::ExecutionModelFragment) return false;
            entry = w[2];
        }
        if (!types && op >= spv::OpTypeVoid && op <= spv::OpTypeForwardPointer) types = w;
        if (is(w, spv::OpTypeFloat, 3) && w[2] == 32) fp = w[1];
        if (is(w, spv::OpConstant, 4) && w[1] == fp) {
            if (w[3] == 0) zero = w[2];
            if (w[3] == 0x3f008081u) threshold = w[2]; // float(128/255)
        }
        if (is(w, spv::OpFunction, 5)) {
            function = w[2];
            if (!functions) functions = w;
        }
        if (is(w, spv::OpFunctionEnd, 1)) function = 0;
        const auto *sample = previous;
        previous = w;
        i += n;
        if (!entry || function != entry || !sample || !is(sample, spv::OpFunctionCall, 6) ||
            !is(w, spv::OpCompositeExtract, 5) || w[1] != fp || w[3] != sample[2] ||
            w[4] != 3 || words - i < 22) continue;
        const auto *sub = w + 5, *cmp = sub + 5, *merge = cmp + 5, *branch = merge + 3;
        const auto *reject = branch + 4;
        if (is(sub, spv::OpFSub, 5) && sub[1] == fp && sub[3] == w[2] && sub[4] == threshold &&
            is(cmp, spv::OpFOrdLessThan, 5) && cmp[3] == sub[2] && cmp[4] == zero &&
            is(merge, spv::OpSelectionMerge, 3) && is(branch, spv::OpBranchConditional, 4) &&
            branch[1] == cmp[2] && branch[3] == merge[1] && is(reject, spv::OpLabel, 2) &&
            reject[1] == branch[2] && is(reject + 2, spv::OpKill, 1) &&
            is(reject + 3, spv::OpLabel, 2) && reject[4] == merge[1]) {
            if (test) return false;
            test = cmp;
        }
    }
    if (!test || !types || !functions || types >= functions || !zero || !threshold) return false;
    const uint32_t enabled = code[3], condition = enabled + 1;
    out.assign(code, types);
    out[3] += 2;
    out.insert(out.end(), {4u << 16 | spv::OpDecorate, enabled, spv::DecorationSpecId, material_clip_spec});
    out.insert(out.end(), types, functions);
    out.insert(out.end(), {3u << 16 | spv::OpSpecConstantTrue, test[1], enabled});
    out.insert(out.end(), functions, test + 5);
    out.insert(out.end(), {5u << 16 | spv::OpLogicalAnd, test[1], condition, enabled, test[2]});
    const auto *branch = test + 5 + 3; // OpFOrdLessThan, OpSelectionMerge
    out.insert(out.end(), test + 5, branch + 1);
    out.push_back(condition);
    out.insert(out.end(), branch + 2, code + words);
    return true;
}
}
