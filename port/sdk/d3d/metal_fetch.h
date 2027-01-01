#pragma once

#include <spirv.hpp>
#include <GLSL.std.450.h>
#include <cstdint>
#include <cstring>
#include <vector>

namespace h3metal {
// shaderpack/fetch.odin wraps each float4 texture sample in a conversion.
// Its uniform sign mask selects which channels need PWL decoding. On Metal
// a per-component select normally evaluates the entire curve on every tap.
// Branch once on the uniform mask, retaining the original scale and mixed
// channel select. Only transform the pack's straight-line pixel helper.
inline bool guard_fetch_decode(const uint32_t *code, size_t words, std::vector<uint32_t> &out)
{
    if (!code || words < 5 || code[0] != spv::MagicNumber || code[3] > 0x3ffffbu) return false;
    uint32_t fetch = 0, boolean = 0, glsl = 0;
    bool fragment = false;
    const uint32_t *fn = nullptr, *label = nullptr, *ptr = nullptr, *scale = nullptr, *mask = nullptr;
    auto is = [](const uint32_t *w, spv::Op op, unsigned length) { return *w == (length << 16 | op); };
    for (size_t i = 5; i < words;) {
        const uint32_t *w = code + i;
        const uint32_t n = w[0] >> 16;
        if (!n || n > words - i) return false;
        i += n;
        const auto op = spv::Op(w[0] & 0xffff);
        if (op == spv::OpExtInstImport && n == 6 && !memcmp(w + 2, "GLSL.std.450", sizeof("GLSL.std.450")))
            glsl = w[1];
        if (op == spv::OpEntryPoint && n >= 4 && w[1] == spv::ExecutionModelFragment) fragment = true;
        if (op == spv::OpName && n == 7 && !memcmp(w + 2, "PerformanceFetch", sizeof("PerformanceFetch")))
            fetch = w[1];
        if (op == spv::OpTypeBool && n == 2) boolean = w[1];
        if (op == spv::OpFunction) {
            if (!fragment || !boolean || !fetch || !glsl || ptr) return false;
            fn = w;
        }
        if (!ptr && op == spv::OpAccessChain && n == 6 && w[3] == fetch) {
            // float4 fetch(float4 sample, uint slot), with a single entry block.
            if (!fn || w - fn != 13 || !is(fn, spv::OpFunction, 5) ||
                !is(fn + 5, spv::OpFunctionParameter, 3) || !is(fn + 8, spv::OpFunctionParameter, 3) ||
                !is(fn + 11, spv::OpLabel, 2) || w[5] != fn[10]) return false;
            label = fn + 11;
            ptr = w;
            continue;
        }
        if (!ptr) continue;
        if (!scale) {
            if (op != spv::OpLoad || n != 4 || w[3] != ptr[2] || w[1] != fn[6]) return false;
            scale = w;
            continue;
        }
        if (!mask) {
            if (op != spv::OpFOrdLessThan || n != 5 || w[3] != scale[2]) return false;
            mask = w;
            continue;
        }
        // Only the selected result can leave the conditional block. Do
        // not move texture reads, side effects or control flow inside it.
        if (op == spv::OpSelect && n == 6 && w[3] == mask[2] && w[1] == scale[1]) {
            // The false operand must be the original parameter, available
            // on both paths. Only abs(scale), multiply and return may follow.
            const uint32_t *tail = w + n;
            if (w[5] != fn[7] || words - i < 14 || !is(tail, spv::OpExtInst, 6) ||
                tail[3] != glsl || tail[4] != GLSLstd450FAbs || tail[5] != scale[2] ||
                !is(tail + 6, spv::OpFMul, 5) || tail[9] != w[2] || tail[10] != tail[2] ||
                !is(tail + 11, spv::OpReturnValue, 2) || tail[12] != tail[8] ||
                !is(tail + 13, spv::OpFunctionEnd, 1)) return false;
            const uint32_t any = code[3], decode = any + 1, merge = any + 2, selected = any + 3;
            out.assign(code, mask + 5);
            out[3] = selected + 1;
            out.insert(out.end(), {
                4u << 16 | spv::OpAny, boolean, any, mask[2],
                3u << 16 | spv::OpSelectionMerge, merge, spv::SelectionControlMaskNone,
                4u << 16 | spv::OpBranchConditional, any, decode, merge,
                2u << 16 | spv::OpLabel, decode});
            out.insert(out.end(), mask + 5, w);
            out.insert(out.end(), {
                w[0], w[1], selected, w[3], w[4], w[5],
                2u << 16 | spv::OpBranch, merge,
                2u << 16 | spv::OpLabel, merge,
                7u << 16 | spv::OpPhi, w[1], w[2], selected, decode, w[5], label[1]});
            out.insert(out.end(), w + n, code + words);
            return true;
        }
        if (op == spv::OpExtInst && (n < 6 || w[3] != glsl)) return false;
        if (op != spv::OpExtInst && op != spv::OpVectorTimesScalar && op != spv::OpFAdd &&
            op != spv::OpFMul && op != spv::OpFOrdGreaterThanEqual && op != spv::OpSelect)
            return false;
    }
    return false;
}
}
