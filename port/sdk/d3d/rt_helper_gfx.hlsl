// port/sdk/d3d/rt_helper_gfx.hlsl: Fullscreen graphics equivalents of the color RT helper passes
// (edram_7e3, edram_decode_7e3, pwl_decode, pwl_encode, resolve_scale, fxaa, smaa_edge, smaa_weight, smaa_blend).
//
// Running these as COLOR_ATTACHMENT passes lets every color render target and resolved color texture drop
// VK_IMAGE_USAGE_STORAGE_BIT and avoid VK_IMAGE_LAYOUT_GENERAL transitions, preserving hardware lossless
// framebuffer compression (ARM Mali AFBC, Qualcomm Adreno UBWC, AMD DCC, NVIDIA delta compression)
// and restoring zero-copy AA target exchange.
//
// Built into rt_helper_gfx_spirv.h via dxc + spirv-opt + spirv-val (--target-env vulkan1.1).

[[vk::binding(0, 0)]] Texture2D<float4> source : register(t0);
#ifdef RT_GFX_AA
[[vk::binding(1, 0)]] cbuffer aa_params : register(b0)
{
    int4 rect;
};
[[vk::binding(2, 0)]] Texture2D<float4> source2 : register(t1);
#else
[[vk::binding(1, 0)]] cbuffer scale_params : register(b0)
{
    int4 rect;
    float4 scale;
};
#endif

#include "pwl_curve.hlsli"

float4 vs_main(uint vid : SV_VertexID) : SV_Position
{
    float2 uv = float2((vid << 1) & 2, vid & 2);
    return float4(uv * 2.0f - 1.0f, 0.0f, 1.0f);
}

#ifndef RT_GFX_AA
uint float_to_7e3(float value)
{
    const float clamped = min(max(value, 0.0f), 31.875f);
    uint bits = asuint(clamped);
    if (bits < 0x3e800000u)
    {
        const uint shift = min(125u - (bits >> 23), 24u);
        bits = ((bits & 0x7fffffu) | 0x800000u) >> shift;
    }
    else
    {
        bits -= 124u << 23;
    }
    return ((bits + 0x7fffu + ((bits >> 16) & 1u)) >> 16) & 0x3ffu;
}

float decode_7e3(uint code)
{
    const uint exp = (code >> 7) & 7u;
    const uint mant = code & 0x7fu;
    if (exp == 0u)
        return float(mant) * (1.0f / 512.0f);
    return asfloat(((exp + 124u) << 23) | (mant << 16));
}

float4 ps_7e3(float4 pos : SV_Position) : SV_Target0
{
    const float4 color = source.Load(int3(int2(pos.xy), 0));
    const uint3 encoded = uint3(float_to_7e3(color.r), float_to_7e3(color.g), float_to_7e3(color.b));
    return float4(float3(encoded) / 1023.0f, saturate(color.a));
}

float4 ps_decode_7e3(float4 pos : SV_Position) : SV_Target0
{
    const float4 color = source.Load(int3(int2(pos.xy), 0));
    const uint3 codes = uint3(round(saturate(color.rgb) * 1023.0f)) & 0x3ffu;
    return float4(decode_7e3(codes.r), decode_7e3(codes.g), decode_7e3(codes.b), color.a);
}

float4 ps_pwl_decode(float4 pos : SV_Position) : SV_Target0
{
    float4 color = source.Load(int3(int2(pos.xy), 0));
    color.rgb = float3(pwl_to_linear(color.r), pwl_to_linear(color.g), pwl_to_linear(color.b));
    return color;
}

float4 ps_pwl_encode(float4 pos : SV_Position) : SV_Target0
{
    float4 color = source.Load(int3(int2(pos.xy), 0));
    color.rgb = float3(linear_to_pwl(color.r), linear_to_pwl(color.g), linear_to_pwl(color.b));
    return color;
}

float4 ps_resolve_scale(float4 pos : SV_Position) : SV_Target0
{
    float4 v = source.Load(int3(int2(pos.xy), 0)) * scale.x;
    return scale.y != 0.0f ? clamp(v, scale.z, scale.w) : v;
}
#else

float aa_perceptual_luma(float3 rgb)
{
    float3 c = max(rgb, 0.0f);
    c = c / (1.0f + c * 0.25f);
    float l = dot(c, float3(0.299f, 0.587f, 0.114f));
    return sqrt(max(l, 0.0f));
}

int2 aa_clamp_rect(int2 p, int4 r)
{
    return clamp(p, r.xy, r.xy + r.zw - int2(1, 1));
}

float4 aa_fetch_clamped(int2 p)
{
    return source.Load(int3(aa_clamp_rect(p, rect), 0));
}

float4 aa_sample_bilinear_clamped(float2 p)
{
    float2 f = floor(p);
    float2 w = p - f;
    int2 p0 = int2(f);
    float4 c00 = aa_fetch_clamped(p0);
    float4 c10 = aa_fetch_clamped(p0 + int2(1, 0));
    float4 c01 = aa_fetch_clamped(p0 + int2(0, 1));
    float4 c11 = aa_fetch_clamped(p0 + int2(1, 1));
    return lerp(lerp(c00, c10, w.x), lerp(c01, c11, w.x), w.y);
}

float4 ps_fxaa(float4 pos : SV_Position) : SV_Target0
{
    const int2 at = int2(pos.xy);
    const float4 rgbaM = aa_fetch_clamped(at);
    const float lumaM = aa_perceptual_luma(rgbaM.rgb);
    const float lumaN = aa_perceptual_luma(aa_fetch_clamped(at + int2(0, -1)).rgb);
    const float lumaS = aa_perceptual_luma(aa_fetch_clamped(at + int2(0, 1)).rgb);
    const float lumaW = aa_perceptual_luma(aa_fetch_clamped(at + int2(-1, 0)).rgb);
    const float lumaE = aa_perceptual_luma(aa_fetch_clamped(at + int2(1, 0)).rgb);

    const float rangeMin = min(lumaM, min(min(lumaN, lumaS), min(lumaW, lumaE)));
    const float rangeMax = max(lumaM, max(max(lumaN, lumaS), max(lumaW, lumaE)));
    const float range = rangeMax - rangeMin;

    if (range < max(0.0312f, rangeMax * 0.125f))
        return rgbaM;

    const float lumaNW = aa_perceptual_luma(aa_fetch_clamped(at + int2(-1, -1)).rgb);
    const float lumaNE = aa_perceptual_luma(aa_fetch_clamped(at + int2(1, -1)).rgb);
    const float lumaSW = aa_perceptual_luma(aa_fetch_clamped(at + int2(-1, 1)).rgb);
    const float lumaSE = aa_perceptual_luma(aa_fetch_clamped(at + int2(1, 1)).rgb);

    const float lumaNS = lumaN + lumaS;
    const float lumaWE = lumaW + lumaE;
    const float lumaCornersN = lumaNW + lumaNE;
    const float lumaCornersS = lumaSW + lumaSE;
    const float lumaCornersW = lumaNW + lumaSW;
    const float lumaCornersE = lumaNE + lumaSE;

    const float edgeHorz =
        abs(-2.0f * lumaW + lumaCornersW) +
        abs(-2.0f * lumaM + lumaNS) * 2.0f +
        abs(-2.0f * lumaE + lumaCornersE);
    const float edgeVert =
        abs(-2.0f * lumaN + lumaCornersN) +
        abs(-2.0f * lumaM + lumaWE) * 2.0f +
        abs(-2.0f * lumaS + lumaCornersS);
    const bool isHorz = (edgeHorz >= edgeVert);

    float luma1 = isHorz ? lumaN : lumaW;
    float luma2 = isHorz ? lumaS : lumaE;
    const float grad1 = abs(luma1 - lumaM);
    const float grad2 = abs(luma2 - lumaM);
    const bool is1Steepest = (grad1 >= grad2);
    const float gradScaled = 0.25f * max(grad1, grad2);

    float stepLength = is1Steepest ? -1.0f : 1.0f;
    float lumaLocalAvg = 0.5f * ((is1Steepest ? luma1 : luma2) + lumaM);

    float2 currentPos = float2(at);
    if (isHorz)
        currentPos.y += stepLength * 0.5f;
    else
        currentPos.x += stepLength * 0.5f;

    const float2 offset = isHorz ? float2(1.0f, 0.0f) : float2(0.0f, 1.0f);
    float2 pos1 = currentPos - offset;
    float2 pos2 = currentPos + offset;

    float lumaEnd1 = aa_perceptual_luma(aa_sample_bilinear_clamped(pos1).rgb) - lumaLocalAvg;
    float lumaEnd2 = aa_perceptual_luma(aa_sample_bilinear_clamped(pos2).rgb) - lumaLocalAvg;
    bool reached1 = abs(lumaEnd1) >= gradScaled;
    bool reached2 = abs(lumaEnd2) >= gradScaled;
    bool reachedBoth = reached1 && reached2;

    if (!reached1) pos1 -= offset;
    if (!reached2) pos2 += offset;

    static const float k_steps[10] = { 1.0f, 1.0f, 1.0f, 1.0f, 1.5f, 2.0f, 2.0f, 2.0f, 2.0f, 4.0f };
    if (!reachedBoth)
    {
        [unroll]
        for (int i = 0; i < 10; i++)
        {
            if (!reached1)
                lumaEnd1 = aa_perceptual_luma(aa_sample_bilinear_clamped(pos1).rgb) - lumaLocalAvg;
            if (!reached2)
                lumaEnd2 = aa_perceptual_luma(aa_sample_bilinear_clamped(pos2).rgb) - lumaLocalAvg;
            reached1 = abs(lumaEnd1) >= gradScaled;
            reached2 = abs(lumaEnd2) >= gradScaled;
            reachedBoth = reached1 && reached2;
            if (!reached1) pos1 -= offset * k_steps[i];
            if (!reached2) pos2 += offset * k_steps[i];
            if (reachedBoth) break;
        }
    }

    const float dist1 = isHorz ? (float(at.x) - pos1.x) : (float(at.y) - pos1.y);
    const float dist2 = isHorz ? (pos2.x - float(at.x)) : (pos2.y - float(at.y));
    const bool isDir1 = dist1 < dist2;
    const float distMin = min(dist1, dist2);
    const float edgeThickness = dist1 + dist2;
    const float pixelOffset = -distMin / max(edgeThickness, 1e-4f) + 0.5f;

    const bool isLumaMSmaller = lumaM < lumaLocalAvg;
    const bool correctVariation = ((isDir1 ? lumaEnd1 : lumaEnd2) < 0.0f) != isLumaMSmaller;
    float finalOffset = correctVariation ? pixelOffset : 0.0f;

    const float lumaAvg = (1.0f / 12.0f) * (2.0f * (lumaNS + lumaWE) + lumaCornersW + lumaCornersE);
    const float subpix1 = saturate(abs(lumaAvg - lumaM) / range);
    const float subpix2 = (-2.0f * subpix1 + 3.0f) * subpix1 * subpix1;
    const float subpixOffset = subpix2 * subpix2 * 0.75f;
    finalOffset = max(finalOffset, subpixOffset);

    float2 finalPos = float2(at);
    if (isHorz)
        finalPos.y += finalOffset * stepLength;
    else
        finalPos.x += finalOffset * stepLength;

    float4 result = aa_sample_bilinear_clamped(finalPos);
    return float4(result.rgb, rgbaM.a);
}

float smaa_luma_at(int2 p)
{
    return aa_perceptual_luma(source.Load(int3(aa_clamp_rect(p, rect), 0)).rgb);
}

float4 ps_smaa_edge(float4 pos : SV_Position) : SV_Target0
{
    const int2 at = int2(pos.xy);
    const float k_threshold = 0.08f;
    const float k_local_contrast_adaptation = 2.0f;

    const float L = smaa_luma_at(at);
    const float Lleft = smaa_luma_at(at + int2(-1, 0));
    const float Ltop = smaa_luma_at(at + int2(0, -1));

    float2 delta;
    delta.x = abs(L - Lleft);
    delta.y = abs(L - Ltop);

    float2 edges = step(float2(k_threshold, k_threshold), delta);
    if (dot(edges, float2(1.0f, 1.0f)) == 0.0f)
        return float4(0.0f, 0.0f, 0.0f, 0.0f);

    const float Lright = smaa_luma_at(at + int2(1, 0));
    const float Lbottom = smaa_luma_at(at + int2(0, 1));
    const float Lleftleft = smaa_luma_at(at + int2(-2, 0));
    const float Ltoptop = smaa_luma_at(at + int2(0, -2));

    float maxDelta = max(delta.x, delta.y);
    maxDelta = max(maxDelta, abs(L - Lright));
    maxDelta = max(maxDelta, abs(L - Lbottom));
    maxDelta = max(maxDelta, abs(Lleft - Lleftleft));
    maxDelta = max(maxDelta, abs(Ltop - Ltoptop));

    edges *= step(maxDelta, k_local_contrast_adaptation * delta);
    return float4(edges.x, edges.y, 0.0f, 0.0f);
}

float2 smaa_edge_at(int2 p)
{
    if (p.x < rect.x || p.y < rect.y || p.x >= rect.x + rect.z || p.y >= rect.y + rect.w)
        return float2(0.0f, 0.0f);
    return source.Load(int3(p, 0)).rg;
}

float2 smaa_area(float d1, float d2, int e1, int e2)
{
    const float total = d1 + d2 + 1.0f;
    const float s1 = (e1 == 1) ? -0.5f : ((e1 == 2) ? 0.5f : 0.0f);
    const float s2 = (e2 == 1) ? -0.5f : ((e2 == 2) ? 0.5f : 0.0f);

    if (s1 == 0.0f && s2 == 0.0f)
        return float2(0.0f, 0.0f);

    float yA = lerp(s1, s2, d1 / total);
    float yB = lerp(s1, s2, (d1 + 1.0f) / total);

    if (s1 * s2 > 0.0f)
    {
        float dist = min(d1, d2);
        float halfLen = 0.5f * total;
        float h = 0.5f * saturate(1.0f - (dist + 0.5f) / max(halfLen, 1.0f));
        return (s1 < 0.0f) ? float2(h, 0.0f) : float2(0.0f, h);
    }

    if (yA * yB >= 0.0f)
    {
        float area = 0.5f * (abs(yA) + abs(yB));
        return (yA + yB < 0.0f) ? float2(area, 0.0f) : float2(0.0f, area);
    }
    else
    {
        float t = abs(yA) / (abs(yA) + abs(yB));
        float areaA = 0.5f * abs(yA) * t;
        float areaB = 0.5f * abs(yB) * (1.0f - t);
        return (yA < 0.0f) ? float2(areaA, areaB) : float2(areaB, areaA);
    }
}

float4 ps_smaa_weight(float4 pos : SV_Position) : SV_Target0
{
    const int2 at = int2(pos.xy);
    const float2 e = smaa_edge_at(at);
    float4 weights = float4(0.0f, 0.0f, 0.0f, 0.0f);
    const int k_max_steps = 16;

    if (e.y > 0.5f)
    {
        int dLeft = 0;
        for (int i = 1; i <= k_max_steps; i++)
        {
            if (smaa_edge_at(at + int2(-i, 0)).y < 0.5f)
                break;
            dLeft = i;
        }
        int dRight = 0;
        for (int i = 1; i <= k_max_steps; i++)
        {
            if (smaa_edge_at(at + int2(i, 0)).y < 0.5f)
                break;
            dRight = i;
        }
        int eLeft = (smaa_edge_at(at + int2(-dLeft, -1)).x > 0.5f ? 1 : 0) |
                    (smaa_edge_at(at + int2(-dLeft,  0)).x > 0.5f ? 2 : 0);
        int eRight = (smaa_edge_at(at + int2(dRight + 1, -1)).x > 0.5f ? 1 : 0) |
                     (smaa_edge_at(at + int2(dRight + 1,  0)).x > 0.5f ? 2 : 0);

        float2 a = smaa_area((float)dLeft, (float)dRight, eLeft, eRight);
        if (dLeft == 0 && (eLeft & 1) != 0 && smaa_edge_at(at + int2(-1, -1)).y > 0.5f) a.x *= 0.25f;
        if (dLeft == 0 && (eLeft & 2) != 0 && smaa_edge_at(at + int2(-1,  1)).y > 0.5f) a.y *= 0.25f;
        if (dRight == 0 && (eRight & 1) != 0 && smaa_edge_at(at + int2(1, -1)).y > 0.5f) a.x *= 0.25f;
        if (dRight == 0 && (eRight & 2) != 0 && smaa_edge_at(at + int2(1,  1)).y > 0.5f) a.y *= 0.25f;
        weights.rg = a;
    }

    if (e.x > 0.5f)
    {
        int dUp = 0;
        for (int i = 1; i <= k_max_steps; i++)
        {
            if (smaa_edge_at(at + int2(0, -i)).x < 0.5f)
                break;
            dUp = i;
        }
        int dDown = 0;
        for (int i = 1; i <= k_max_steps; i++)
        {
            if (smaa_edge_at(at + int2(0, i)).x < 0.5f)
                break;
            dDown = i;
        }
        int eUp = (smaa_edge_at(at + int2(-1, -dUp)).y > 0.5f ? 1 : 0) |
                  (smaa_edge_at(at + int2( 0, -dUp)).y > 0.5f ? 2 : 0);
        int eDown = (smaa_edge_at(at + int2(-1, dDown + 1)).y > 0.5f ? 1 : 0) |
                    (smaa_edge_at(at + int2( 0, dDown + 1)).y > 0.5f ? 2 : 0);

        float2 a = smaa_area((float)dUp, (float)dDown, eUp, eDown);
        if (dUp == 0 && (eUp & 1) != 0 && smaa_edge_at(at + int2(-1, -1)).x > 0.5f) a.x *= 0.25f;
        if (dUp == 0 && (eUp & 2) != 0 && smaa_edge_at(at + int2( 1, -1)).x > 0.5f) a.y *= 0.25f;
        if (dDown == 0 && (eDown & 1) != 0 && smaa_edge_at(at + int2(-1, 1)).x > 0.5f) a.x *= 0.25f;
        if (dDown == 0 && (eDown & 2) != 0 && smaa_edge_at(at + int2( 1, 1)).x > 0.5f) a.y *= 0.25f;
        weights.ba = a;
    }

    return weights;
}

float4 smaa_weight_at(int2 p)
{
    if (p.x < rect.x || p.y < rect.y || p.x >= rect.x + rect.z || p.y >= rect.y + rect.w)
        return float4(0.0f, 0.0f, 0.0f, 0.0f);
    return source2.Load(int3(p, 0));
}

float4 ps_smaa_blend(float4 pos : SV_Position) : SV_Target0
{
    const int2 at = int2(pos.xy);
    const float4 center = aa_fetch_clamped(at);

    const float4 wHere = smaa_weight_at(at);
    const float4 wRight = smaa_weight_at(at + int2(1, 0));
    const float4 wBottom = smaa_weight_at(at + int2(0, 1));

    float4 a;
    a.x = wRight.b;
    a.y = wBottom.r;
    a.z = wHere.g;
    a.w = wHere.a;

    if (dot(a, float4(1.0f, 1.0f, 1.0f, 1.0f)) < 1e-5f)
        return center;

    const bool horiz = max(a.x, a.w) > max(a.y, a.z);
    float2 blendWeights = horiz ? float2(a.x, a.w) : float2(a.y, a.z);
    blendWeights /= max(blendWeights.x + blendWeights.y, 1e-5f);

    float4 c1 = horiz ? lerp(center, aa_fetch_clamped(at + int2(1, 0)), a.x)
                      : lerp(center, aa_fetch_clamped(at + int2(0, 1)), a.y);
    float4 c2 = horiz ? lerp(center, aa_fetch_clamped(at + int2(-1, 0)), a.w)
                      : lerp(center, aa_fetch_clamped(at + int2(0, -1)), a.z);

    float4 blended = c1 * blendWeights.x + c2 * blendWeights.y;
    return float4(blended.rgb, center.a);
}

#endif // RT_GFX_AA
