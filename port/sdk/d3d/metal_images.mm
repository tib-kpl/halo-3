// Native texture views, format conversions and scanout. The compute passes use the
// same compiled HLSL and binding numbers as the other desktop renderer.
#include "metal_internal.h"
#include "../runtime/port_runtime.h"
#include "aa_spirv.h"
#include "depth_gather_spirv.h"
#include "depth_pack_spirv.h"
#include "display_gamma_spirv.h"
#include "edram_7e3_spirv.h"
#include "edram_decode_7e3_spirv.h"
#include "present_gamma_spirv.h"
#include "pwl_convert_spirv.h"
#include "resolve_downscale_spirv.h"
#include "resolve_scale_any_spirv.h"
#include <dispatch/dispatch.h>
#include <spirv_msl.hpp>
#include <algorithm>
#include <array>
#include <map>

namespace h3metal {

MTLPixelFormat pixel_format(uint32_t format)
{
    switch (format) {
    case k_gpu_format_r8_unorm: return MTLPixelFormatR8Unorm;
    case k_gpu_format_r8_snorm: return MTLPixelFormatR8Snorm;
    case k_gpu_format_r8g8_unorm: return MTLPixelFormatRG8Unorm;
    case k_gpu_format_r8g8_snorm: return MTLPixelFormatRG8Snorm;
    case k_gpu_format_r8g8b8a8_unorm: return MTLPixelFormatRGBA8Unorm;
    case k_gpu_format_r8g8b8a8_snorm: return MTLPixelFormatRGBA8Snorm;
    case k_gpu_format_r8g8b8a8_uint: return MTLPixelFormatRGBA8Uint;
    case k_gpu_format_r8g8b8a8_sint: return MTLPixelFormatRGBA8Sint;
    case k_gpu_format_r8g8b8a8_srgb: return MTLPixelFormatRGBA8Unorm_sRGB;
    case k_gpu_format_b8g8r8a8_unorm: return MTLPixelFormatBGRA8Unorm;
    case k_gpu_format_b8g8r8a8_srgb: return MTLPixelFormatBGRA8Unorm_sRGB;
    case k_gpu_format_a2b10g10r10_unorm: return MTLPixelFormatRGB10A2Unorm;
    case k_gpu_format_a2b10g10r10_uint: return MTLPixelFormatRGB10A2Uint;
    case k_gpu_format_r16_unorm: return MTLPixelFormatR16Unorm;
    case k_gpu_format_r16_snorm: return MTLPixelFormatR16Snorm;
    case k_gpu_format_r16_sfloat: return MTLPixelFormatR16Float;
    case k_gpu_format_r16g16_unorm: return MTLPixelFormatRG16Unorm;
    case k_gpu_format_r16g16_snorm: return MTLPixelFormatRG16Snorm;
    case k_gpu_format_r16g16_uint: return MTLPixelFormatRG16Uint;
    case k_gpu_format_r16g16_sint: return MTLPixelFormatRG16Sint;
    case k_gpu_format_r16g16_sfloat: return MTLPixelFormatRG16Float;
    case k_gpu_format_r16g16b16a16_unorm: return MTLPixelFormatRGBA16Unorm;
    case k_gpu_format_r16g16b16a16_snorm: return MTLPixelFormatRGBA16Snorm;
    case k_gpu_format_r16g16b16a16_uint: return MTLPixelFormatRGBA16Uint;
    case k_gpu_format_r16g16b16a16_sint: return MTLPixelFormatRGBA16Sint;
    case k_gpu_format_r16g16b16a16_sfloat: return MTLPixelFormatRGBA16Float;
    case k_gpu_format_r32_uint: return MTLPixelFormatR32Uint;
    case k_gpu_format_r32_sint: return MTLPixelFormatR32Sint;
    case k_gpu_format_r32_sfloat: return MTLPixelFormatR32Float;
    case k_gpu_format_r32g32_uint: return MTLPixelFormatRG32Uint;
    case k_gpu_format_r32g32_sint: return MTLPixelFormatRG32Sint;
    case k_gpu_format_r32g32_sfloat: return MTLPixelFormatRG32Float;
    case k_gpu_format_r32g32b32a32_uint: return MTLPixelFormatRGBA32Uint;
    case k_gpu_format_r32g32b32a32_sint: return MTLPixelFormatRGBA32Sint;
    case k_gpu_format_r32g32b32a32_sfloat: return MTLPixelFormatRGBA32Float;
    case k_gpu_format_b4g4r4a4_unorm_pack16: return MTLPixelFormatABGR4Unorm;
    case k_gpu_format_b5g6r5_unorm_pack16: return MTLPixelFormatB5G6R5Unorm;
    case k_gpu_format_a1r5g5b5_unorm_pack16: return MTLPixelFormatBGR5A1Unorm;
    case k_gpu_format_bc1_rgba_unorm: return MTLPixelFormatBC1_RGBA;
    case k_gpu_format_bc1_rgba_srgb: return MTLPixelFormatBC1_RGBA_sRGB;
    case k_gpu_format_bc2_unorm: return MTLPixelFormatBC2_RGBA;
    case k_gpu_format_bc2_srgb: return MTLPixelFormatBC2_RGBA_sRGB;
    case k_gpu_format_bc3_unorm: return MTLPixelFormatBC3_RGBA;
    case k_gpu_format_bc3_srgb: return MTLPixelFormatBC3_RGBA_sRGB;
    case k_gpu_format_bc4_unorm: return MTLPixelFormatBC4_RUnorm;
    case k_gpu_format_bc5_unorm: return MTLPixelFormatBC5_RGUnorm;
    case k_gpu_format_bc5_snorm: return MTLPixelFormatBC5_RGSnorm;
    case k_gpu_format_d32_sfloat_s8_uint: return MTLPixelFormatDepth32Float_Stencil8;
    default: return MTLPixelFormatInvalid; // vertex-only formats and unsupported depth formats
    }
}

using DepthColors = std::array<MTLPixelFormat, GPU_MAX_COLOR_ATTACHMENTS>;
struct ImageState {
    std::map<const uint32_t *, id<MTLComputePipelineState>> helpers;
    std::map<MTLPixelFormat, id<MTLRenderPipelineState>> blits;
    id<MTLLibrary> blit_library;
    id<MTLRenderPipelineState> present_pipeline;
    id<MTLSamplerState> point, linear;
    bool tried_present = false;
    id<MTLBuffer> gather_planes;
    id<MTLLibrary> gather_library;
    std::map<DepthColors, id<MTLRenderPipelineState>> gathers;
    id<MTLDepthStencilState> replace;
};

namespace {
struct Image {
    s_gpu_image_desc desc;
    id<MTLTexture> raw, view, sampled, array, first_layer, swizzled, stencil;
    uint32_t swizzle;
    CutoutCoverage coverage;
};
struct Target {
    s_gpu_render_target_info info;
    s_gpu_image *color, *depth;
    id<MTLBuffer> readback;
};

Image *image(s_gpu_image *p) { return reinterpret_cast<Image *>(p); }
const Image *image(const s_gpu_image *p) { return reinterpret_cast<const Image *>(p); }
Target *target(s_gpu_render_target *p) { return reinterpret_cast<Target *>(p); }
gpu_view handle(id<MTLTexture> t) { return static_cast<gpu_view>((__bridge void *)t); }

uint32_t storage(s_gpu_backend *, uint32_t f)
{
    return f < k_gpu_format_b4g4r4a4_unorm_pack16 && pixel_format(f) != MTLPixelFormatInvalid &&
           f != k_gpu_format_r8g8b8a8_srgb && f != k_gpu_format_b8g8r8a8_srgb;
}

uint32_t blendable(s_gpu_backend *gpu, uint32_t f)
{
    switch (f) {
    case k_gpu_format_r32_sfloat:
    case k_gpu_format_r32g32_sfloat:
    case k_gpu_format_r32g32b32a32_sfloat:
        return state(gpu).device.supports32BitFloatFiltering;
    case k_gpu_format_r8_unorm:
    case k_gpu_format_r8g8_unorm:
    case k_gpu_format_r8g8b8a8_unorm:
    case k_gpu_format_r8g8b8a8_srgb:
    case k_gpu_format_b8g8r8a8_unorm:
    case k_gpu_format_b8g8r8a8_srgb:
    case k_gpu_format_a2b10g10r10_unorm:
    case k_gpu_format_r16_unorm:
    case k_gpu_format_r16g16_unorm:
    case k_gpu_format_r16g16b16a16_unorm:
    case k_gpu_format_r16_sfloat:
    case k_gpu_format_r16g16_sfloat:
    case k_gpu_format_r16g16b16a16_sfloat:
        return 1;
    default: return 0;
    }
}

id<MTLTexture> make_view(Image &im, MTLTextureType type, uint32_t swizzle)
{
    // Metal names these two packed formats in the opposite bit order from
    // the frontend. Compose that red/blue swap with the texture header.
    const bool rb = im.desc.format == k_gpu_format_b4g4r4a4_unorm_pack16 ||
                    im.desc.format == k_gpu_format_b5g6r5_unorm_pack16;
    auto channel = [&](uint32_t i) {
        uint32_t c = (swizzle >> (i * 8)) & 0xff;
        if (c == k_gpu_swizzle_identity) c = k_gpu_swizzle_r + i;
        if (rb && c == k_gpu_swizzle_r) return MTLTextureSwizzleBlue;
        if (rb && c == k_gpu_swizzle_b) return MTLTextureSwizzleRed;
        return c <= k_gpu_swizzle_a ? MTLTextureSwizzle(c - 1u) : MTLTextureSwizzleZero;
    };
    auto channels = MTLTextureSwizzleChannelsMake(channel(0), channel(1), channel(2), channel(3));
    if (type == im.raw.textureType && channels.red == MTLTextureSwizzleRed &&
        channels.green == MTLTextureSwizzleGreen && channels.blue == MTLTextureSwizzleBlue &&
        channels.alpha == MTLTextureSwizzleAlpha)
        return im.raw;
    return [im.raw newTextureViewWithPixelFormat:im.raw.pixelFormat textureType:type
            levels:NSMakeRange(0, im.desc.mip_levels)
            slices:NSMakeRange(0, type == MTLTextureType2D ? 1u : im.desc.array_layers) swizzle:channels];
}

constexpr uint32_t depth_swizzle = GPU_SWIZZLE(k_gpu_swizzle_r, k_gpu_swizzle_r, k_gpu_swizzle_r, k_gpu_swizzle_r);

s_gpu_image *create_image(s_gpu_backend *gpu, const s_gpu_image_desc *desc)
{
    Metal &m = state(gpu);
    if (!desc || !desc->width || !desc->height || !pixel_format(desc->format)) return nullptr;
    auto im = std::unique_ptr<Image>(new (std::nothrow) Image{});
    if (!im) return nullptr;
    s_gpu_image_desc &d = im->desc;
    d = *desc;
    if (!d.usage) d.usage = k_gpu_image_sampled | k_gpu_image_transfer_dst;
    if (!d.depth) d.depth = 1;
    if (!d.array_layers) d.array_layers = d.view_type == k_gpu_view_cube ? 6u : 1u;
    if (!d.mip_levels) d.mip_levels = 1;
    const bool depth = d.format == k_gpu_format_d32_sfloat_s8_uint;
    const bool compressed = d.format >= k_gpu_format_bc1_rgba_unorm && d.format <= k_gpu_format_bc5_snorm;
    if (d.width > 16384 || d.height > 16384 || d.depth > 2048 || d.array_layers > 2048 ||
        d.mip_levels > 32u - __builtin_clz(std::max({d.width, d.height, d.depth})) ||
        ((d.usage & k_gpu_image_storage) && !storage(gpu, d.format)) ||
        (compressed && !m.device.supportsBCTextureCompression))
        return nullptr;
    MTLTextureDescriptor *t = [MTLTextureDescriptor new];
    switch (d.view_type) {
    case k_gpu_view_2d: t.textureType = MTLTextureType2D; break;
    case k_gpu_view_3d:
        if (d.width > 2048 || d.height > 2048) return nullptr;
        t.textureType = MTLTextureType3D;
        t.depth = d.depth;
        break;
    case k_gpu_view_cube:
        if (d.width != d.height || d.array_layers != 6) return nullptr;
        t.textureType = MTLTextureTypeCube;
        break;
    case k_gpu_view_2d_array:
        t.textureType = MTLTextureType2DArray;
        t.arrayLength = d.array_layers;
        break;
    default: return nullptr;
    }
    if ((d.view_type != k_gpu_view_cube && t.arrayLength != d.array_layers) || t.depth != d.depth)
        return nullptr;
    t.pixelFormat = pixel_format(d.format);
    t.width = d.width;
    t.height = d.height;
    t.mipmapLevelCount = d.mip_levels;
    // Keep shader inputs CPU-writable for replaceRegion. Render targets and
    // compute outputs stay GPU-private, including exchanged resolve backings.
    const bool gpuOnly = depth || (d.usage & (k_gpu_image_color_attachment | k_gpu_image_storage));
    t.storageMode = gpuOnly ? MTLStorageModePrivate : MTLStorageModeShared;
    t.usage = MTLTextureUsageShaderRead;
    if (depth) t.usage |= MTLTextureUsagePixelFormatView;
    if (d.usage & k_gpu_image_storage) t.usage |= MTLTextureUsageShaderWrite;
    if ((d.usage & (k_gpu_image_color_attachment | k_gpu_image_depth_stencil_attachment)) ||
        ((d.usage & k_gpu_image_transfer_dst) && (d.usage & k_gpu_image_transfer_src) && !compressed && !depth))
        t.usage |= MTLTextureUsageRenderTarget;
    im->raw = [m.device newTextureWithDescriptor:t];
    if (!im->raw) return nullptr;
    im->view = make_view(*im, t.textureType, d.swizzle);
    im->sampled = depth && (d.usage & k_gpu_image_sampled)
        ? make_view(*im, t.textureType, depth_swizzle) : im->view;
    if (!im->view || !im->sampled) return nullptr;
    ++m.stats.memory_allocations;
    return reinterpret_cast<s_gpu_image *>(im.release());
}

void destroy_image(s_gpu_backend *gpu, s_gpu_image *p)
{
    if (!p) return;
    if (state(gpu).pass_coverage == &image(p)->coverage) state(gpu).pass_coverage = nullptr;
    if (image(p)->desc.usage & k_gpu_image_sampled) ++state(gpu).view_epoch;
    delete image(p);
}

gpu_view array_view(s_gpu_backend *, s_gpu_image *p)
{
    if (!p) return nullptr;
    Image &im = *image(p);
    if (im.desc.view_type == k_gpu_view_2d_array) return handle(im.sampled);
    if (im.desc.view_type != k_gpu_view_2d) return nullptr;
    if (!im.array)
        im.array = make_view(im, MTLTextureType2DArray, im.desc.format == k_gpu_format_d32_sfloat_s8_uint
                                                        ? depth_swizzle : im.desc.swizzle);
    return handle(im.array);
}

gpu_view swizzled_view(s_gpu_backend *, s_gpu_image *p, uint32_t swizzle)
{
    if (!p) return nullptr;
    Image &im = *image(p);
    if (swizzle == im.desc.swizzle) return handle(im.view);
    if (im.swizzled && im.swizzle != swizzle) return nullptr;
    if (!im.swizzled) {
        im.swizzled = make_view(im, im.raw.textureType, swizzle);
        im.swizzle = swizzle;
    }
    return handle(im.swizzled);
}

id<MTLCommandBuffer> outside_render(Metal &m);

gpu_result upload_image(s_gpu_backend *gpu, s_gpu_image *p, const s_gpu_image_region *regions,
                        uint32_t count, const void *data, uint32_t size)
{
    if (!p || !regions || !data) return k_gpu_error;
    const Image &im = *image(p);
    // For a private color target stage the requested subresources and order
    // their blits with any earlier work recorded in this frame.
    if (im.raw.storageMode == MTLStorageModePrivate) {
        if (im.desc.format == k_gpu_format_d32_sfloat_s8_uint) return k_gpu_unsupported;
        s_gpu_image_desc d = im.desc;
        d.usage = k_gpu_image_transfer_dst;
        s_gpu_image *stage = create_image(gpu, &d);
        if (!stage) return k_gpu_out_of_memory;
        gpu_result result = upload_image(gpu, stage, regions, count, data, size);
        if (result == k_gpu_ok) {
            Metal &m = state(gpu);
            auto commands = m.commands ? outside_render(m) : [m.queue commandBuffer];
            auto blit = m.profile && m.commands ? profile_blit(m, "stage-upload", d.width, d.height)
                                                : [commands blitCommandEncoder];
            if (!blit) result = k_gpu_error;
            for (uint32_t i = 0; i < count; ++i) {
                const auto &r = regions[i];
                for (uint32_t l = r.base_layer; l < r.base_layer + r.layer_count; ++l)
                    [blit copyFromTexture:image(stage)->raw sourceSlice:l sourceLevel:r.mip_level
                             sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(r.width, r.height, r.depth)
                               toTexture:im.raw destinationSlice:l destinationLevel:r.mip_level
                       destinationOrigin:MTLOriginMake(0, 0, 0)];
            }
            [blit endEncoding];
            if (!m.commands) [commands commit];
        }
        destroy_image(gpu, stage);
        return result;
    }
    uint32_t bw, bh, bytes;
    if (!gpu_format_block_info(im.desc.format, &bw, &bh, &bytes)) return k_gpu_unsupported;
    Metal &m = state(gpu);
    constexpr size_t capacity = 16u << 20;
    const size_t offset = (m.texture_offset + 255) & ~size_t(255);
    bool stage = m.commands && count && size >= 512 * 1024 && size <= capacity - offset &&
                 im.desc.view_type == k_gpu_view_2d &&
                 im.desc.usage == (k_gpu_image_sampled | k_gpu_image_transfer_dst);
    for (uint32_t i = 0; i < count; ++i) {
        const auto &r = regions[i];
        if (!r.width || !r.height || !r.depth || !r.layer_count || r.mip_level >= im.desc.mip_levels ||
            r.base_layer >= im.desc.array_layers || r.layer_count > im.desc.array_layers - r.base_layer ||
            r.width > std::max(1u, im.desc.width >> r.mip_level) ||
            r.height > std::max(1u, im.desc.height >> r.mip_level) ||
            r.depth > std::max(1u, im.desc.depth >> r.mip_level))
            return k_gpu_error;
        const size_t stride = (r.width + bw - 1) / bw * bytes;
        const size_t rows = (r.height + bh - 1) / bh;
        const size_t row = r.row_pitch ? r.row_pitch : stride;
        const size_t slice = r.slice_pitch ? r.slice_pitch : row * rows;
        const size_t plane = row * (rows - 1) + stride;
        if (row < stride || slice < plane || r.offset + plane + slice * (r.layer_count * r.depth - 1) > size)
            return k_gpu_error;
        if (r.offset % bytes || row % bytes) stage = false;
    }
    // The frontend uploads new sampled images before first use. Let the
    // GPU tile large textures while the CPU finishes encoding the frame.
    // The same queue executes the upload before the pending draw buffer,
    // so the frame slot fence covers both the upload and its consumers.
    if (stage) {
        auto &buffer = m.texture_uploads[m.frame];
        if (!buffer) {
            buffer = [m.device newBufferWithLength:capacity options:MTLResourceStorageModeShared];
            if (buffer) ++m.stats.memory_allocations;
        }
        auto upload = buffer ? [m.queue commandBuffer] : nil;
        auto copy = [upload blitCommandEncoder];
        if (copy) {
            memcpy(static_cast<char *>(buffer.contents) + offset, data, size);
            m.texture_offset = offset + size;
            for (uint32_t i = 0; i < count; ++i) {
                const auto &r = regions[i];
                const size_t row = r.row_pitch ? r.row_pitch : (r.width + bw - 1) / bw * bytes;
                [copy copyFromBuffer:buffer sourceOffset:offset + r.offset sourceBytesPerRow:row sourceBytesPerImage:0
                          sourceSize:MTLSizeMake(r.width, r.height, 1) toTexture:im.raw destinationSlice:0
                    destinationLevel:r.mip_level destinationOrigin:MTLOriginMake(0, 0, 0)];
            }
            [copy endEncoding];
            [upload addCompletedHandler:^(id<MTLCommandBuffer> commands) {
                if (commands.error) {
                    port_write_error("Metal: texture upload command buffer error\n");
                    report(commands.error);
                }
            }];
            [upload commit];
            if (m.profile) profile_upload(m, size);
            return k_gpu_ok;
        }
    }
    for (uint32_t i = 0; i < count; ++i) {
        const auto &r = regions[i];
        const size_t row = r.row_pitch ? r.row_pitch : (r.width + bw - 1) / bw * bytes;
        const size_t slice = r.slice_pitch ? r.slice_pitch : row * ((r.height + bh - 1) / bh);
        for (uint32_t l = 0; l < r.layer_count; ++l) {
            const auto *src = static_cast<const uint8_t *>(data) + r.offset + l * slice;
            [im.raw replaceRegion:MTLRegionMake3D(0, 0, 0, r.width, r.height, r.depth)
                      mipmapLevel:r.mip_level slice:r.base_layer + l withBytes:src
                      bytesPerRow:row bytesPerImage:r.depth > 1 ? slice : 0];
        }
    }
    return k_gpu_ok;
}

gpu_sampler create_sampler(s_gpu_backend *gpu, const s_gpu_sampler_desc *desc)
{
    static constexpr MTLSamplerAddressMode modes[] = {
        MTLSamplerAddressModeRepeat, MTLSamplerAddressModeMirrorRepeat, MTLSamplerAddressModeClampToEdge,
        MTLSamplerAddressModeClampToBorderColor, MTLSamplerAddressModeMirrorClampToEdge
    };
    if (desc->address_u >= std::size(modes) || desc->address_v >= std::size(modes) ||
        desc->address_w >= std::size(modes)) return nullptr;
    MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
    d.sAddressMode = modes[desc->address_u];
    d.tAddressMode = modes[desc->address_v];
    d.rAddressMode = modes[desc->address_w];
    d.minFilter = desc->min_filter ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
    d.magFilter = desc->mag_filter ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
    d.mipFilter = desc->mipmap_mode ? MTLSamplerMipFilterLinear : MTLSamplerMipFilterNearest;
    d.maxAnisotropy = NSUInteger(std::clamp(desc->max_anisotropy, 1.f, 16.f));
    d.lodMinClamp = std::max(0.f, desc->min_lod);
    d.lodMaxClamp = std::max(d.lodMinClamp, desc->max_lod);
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *)) d.lodBias = std::clamp(desc->mip_lod_bias, -16.f, 15.984375f);
#endif
    d.borderColor = MTLSamplerBorderColor(desc->border_color);
    if (desc->compare_enable) d.compareFunction = MTLCompareFunction(desc->compare_op);
    id<MTLSamplerState> s = [state(gpu).device newSamplerStateWithDescriptor:d];
    return static_cast<gpu_sampler>((__bridge_retained void *)s);
}

void destroy_target(s_gpu_backend *gpu, s_gpu_render_target *p)
{
    if (!p) return;
    Target *t = target(p);
    destroy_image(gpu, t->color);
    destroy_image(gpu, t->depth);
    delete t;
}

s_gpu_render_target *create_target(s_gpu_backend *gpu, uint32_t w, uint32_t h, uint32_t format, uint32_t flags)
{
    uint32_t bw, bh, bytes;
    if (!gpu_format_block_info(format, &bw, &bh, &bytes) || bw != 1 || bh != 1) return nullptr;
    Target *t = new (std::nothrow) Target{};
    if (!t) return nullptr;
    auto *p = reinterpret_cast<s_gpu_render_target *>(t);
    t->info = {w, h, format, k_gpu_format_undefined, w * bytes};
    s_gpu_image_desc d = {k_gpu_view_2d, format, w, h, 1, 1, 1,
                          k_gpu_image_color_attachment | k_gpu_image_transfer_src | k_gpu_image_transfer_dst |
                          k_gpu_image_sampled, 0};
    if (flags & k_gpu_render_target_storage) d.usage |= k_gpu_image_storage;
    t->color = create_image(gpu, &d);
    if (flags & k_gpu_render_target_depth) {
        t->info.depth_format = d.format = gpu->caps.depth_stencil_format;
        d.usage = k_gpu_image_depth_stencil_attachment;
        t->depth = create_image(gpu, &d);
    }
    if (!t->color || ((flags & k_gpu_render_target_depth) && !t->depth)) {
        destroy_target(gpu, p);
        return nullptr;
    }
    return p;
}

ImageState &images(Metal &m)
{
    if (!m.images) m.images = std::make_shared<ImageState>();
    return *m.images;
}

// Image operations may be requested by the frontend while preparing a draw
// in an open pass. End that pass first so ensure_pass can reload it later.
id<MTLCommandBuffer> outside_render(Metal &m)
{
    end_exports(m);
    if (m.encoder) gpu_cmd_end_rendering(&m.api);
    return m.commands;
}

id<MTLBlitCommandEncoder> begin_blit(Metal &m, const char *name, uint32_t w, uint32_t h)
{
    auto commands = outside_render(m);
    return m.profile && commands ? profile_blit(m, name, w, h) : [commands blitCommandEncoder];
}

id<MTLLibrary> library(Metal &m, NSString *source)
{
    MTLCompileOptions *options = [MTLCompileOptions new];
    options.languageVersion = MTLLanguageVersion3_0;
    // Preserve rounding in 7e3, 20e4 and the two PWL transfer functions.
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 150000
    if (@available(macOS 15.0, *)) options.mathMode = MTLMathModeSafe;
    else
#endif
        options.fastMathEnabled = NO;
    NSError *error = nil;
    auto lib = [m.device newLibraryWithSource:source options:options error:&error];
    if (!lib) report(error);
    return lib;
}

} // namespace

// All of these HLSL helpers use set 0, with no overlapping registers.
// Using the SPIR-V decorations directly keeps the helper ABI in one place.
id<MTLFunction> image_function(Metal &m, const uint32_t *code, size_t words, NSString *entry)
{
    spirv_cross::CompilerMSL compiler(code, words);
    auto options = compiler.get_msl_options();
    options.set_msl_version(3, 0);
    options.enable_decoration_binding = true;
    compiler.set_msl_options(options);
    const auto stages = compiler.get_entry_points_and_stages();
    if (stages.size() != 1) return nil;
    if (stages[0].name != entry.UTF8String)
        compiler.rename_entry_point(stages[0].name, entry.UTF8String, stages[0].execution_model);
    if (stages[0].execution_model == spv::ExecutionModelVertex) {
        auto common = compiler.get_common_options();
        common.vertex.flip_vert_y = true; // Vulkan fullscreen triangle, top-left UV origin.
        compiler.set_common_options(common);
    }
    auto source = compiler.compile();
    auto lib = library(m, [NSString stringWithUTF8String:source.c_str()]);
    return [lib newFunctionWithName:entry];
}

namespace {
id<MTLComputePipelineState> helper(Metal &m, const uint32_t *code, size_t words)
{
    auto &cache = images(m).helpers;
    auto it = cache.find(code);
    if (it != cache.end()) return it->second;
    if (m.profile && m.commands) port_write_error("Metal helper miss: compute pipeline\n");
    id<MTLComputePipelineState> pso = nil;
    try {
        auto function = image_function(m, code, words, @"resolve_image");
        if (function) {
            NSError *error = nil;
            pso = [m.device newComputePipelineStateWithFunction:function error:&error];
            if (!pso) report(error);
        }
    } catch (const std::exception &e) {
        port_write_error(e.what());
        port_write_error("\n");
    }
    cache.emplace(code, pso);
    return pso;
}

id<MTLTexture> stencil_view(Image &im)
{
    if (im.desc.format != k_gpu_format_d32_sfloat_s8_uint) return nil;
    if (!im.stencil) im.stencil = [im.raw newTextureViewWithPixelFormat:MTLPixelFormatX32_Stencil8];
    return im.stencil;
}

const char *image_pass_name(const uint32_t *code)
{
    if (code == k_edram_7e3_spirv) return "encode-7e3";
    if (code == k_edram_decode_7e3_spirv) return "decode-7e3";
    if (code == k_pwl_encode_spirv) return "encode-PWL";
    if (code == k_pwl_decode_spirv) return "decode-PWL";
    if (code == k_resolve_downscale_spirv) return "downscale";
    if (code == k_resolve_scale_any_spirv) return "resolve-scale";
    if (code == k_depth_pack_20e4_spirv) return "pack-depth-20e4";
    if (code == k_depth_pack_unorm24_spirv) return "pack-depth-unorm24";
    if (code == k_display_gamma_spirv) return "display-gamma";
    if (code == k_aa_fxaa_f16_spirv || code == k_aa_fxaa_u8_spirv) return "FXAA";
    if (code == k_aa_smaa_edge_spirv) return "SMAA-edge";
    if (code == k_aa_smaa_weight_spirv) return "SMAA-weight";
    if (code == k_aa_smaa_blend_f16_spirv || code == k_aa_smaa_blend_u8_spirv) return "SMAA-blend";
    return "image";
}

template<size_t N>
uint32_t image_pass(s_gpu_backend *gpu, const uint32_t (&code)[N], s_gpu_image *src, s_gpu_image *dst,
                    s_gpu_buffer *params = nullptr, uint32_t offset = 0, uint32_t width = 0, uint32_t height = 0,
                    s_gpu_image *weights = nullptr)
{
    if (!src || !dst || src == dst || !(image(dst)->desc.usage & k_gpu_image_storage)) return 0;
    Metal &m = state(gpu);
    auto pso = helper(m, code, N);
    if (!pso) return 0;
    id<MTLTexture> input = texture(src), output = texture(dst);
    const bool depth = input.pixelFormat == MTLPixelFormatDepth32Float_Stencil8;
    if (depth && !stencil_view(*image(src))) return 0;
    if (!width) width = output.width;
    if (!height) height = output.height;
    if (width > output.width || height > output.height) return 0;
    auto commands = outside_render(m);
    auto encoder = m.profile && commands ? profile_compute(m, image_pass_name(code), width, height)
                                         : [commands computeCommandEncoder];
    if (!encoder) return 0;
    [encoder setComputePipelineState:pso];
    [encoder setTexture:input atIndex:0];
    // The final SMAA pass has a second input before the output and constants.
    if (weights) [encoder setTexture:texture(weights) atIndex:1];
    [encoder setTexture:output atIndex:weights ? 2 : 1];
    if (depth) [encoder setTexture:image(src)->stencil atIndex:2];
    if (params) [encoder setBuffer:resource(params) offset:offset atIndex:weights ? 3 : 2];
    // display_gamma.hlsl handles two horizontally adjacent texels per lane.
    if (code == k_display_gamma_spirv) width = (width + 1u) / 2u;
    [encoder dispatchThreads:MTLSizeMake(width, height, 1) threadsPerThreadgroup:MTLSizeMake(16, 8, 1)];
    [encoder endEncoding];
    return 1;
}

// Nearest conversion handles out-of-bounds and scaled resolve rectangles.
// Scanout uses the same triangle with linear filtering and black side bars.
id<MTLRenderPipelineState> blit_pipeline(Metal &m, MTLPixelFormat format)
{
    ImageState &s = images(m);
    auto &pso = s.blits[format];
    if (pso) return pso;
    if (m.profile && m.commands) NSLog(@"Metal helper miss: blit %lu", (unsigned long)format);
    if (!s.blit_library) {
        s.blit_library = library(m, @R"(
            #include <metal_stdlib>
            using namespace metal;
            struct Vertex { float4 position [[position]]; float2 uv; };
            vertex Vertex blit_vertex(uint i [[vertex_id]], constant float4 &rect [[buffer(0)]]) {
                float2 p = float2((i << 1) & 2u, i & 2u);
                return { float4(p.x * 2 - 1, 1 - p.y * 2, 0, 1), rect.xy + p * rect.zw };
            }
            fragment float4 blit_fragment(Vertex v [[stage_in]], texture2d<float> source [[texture(0)]],
                                          constant uint &linear [[buffer(0)]]) {
                constexpr sampler bilinear(filter::linear, address::clamp_to_edge);
                constexpr sampler point(filter::nearest, address::clamp_to_edge);
                if (linear) return source.sample(bilinear, v.uv, level(0));
                return source.sample(point, v.uv, level(0));
            }
        )");
    }
    if (!s.blit_library) return nil;
    auto d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [s.blit_library newFunctionWithName:@"blit_vertex"];
    d.fragmentFunction = [s.blit_library newFunctionWithName:@"blit_fragment"];
    d.colorAttachments[0].pixelFormat = format;
    NSError *error = nil;
    pso = [m.device newRenderPipelineStateWithDescriptor:d error:&error];
    if (!pso) report(error);
    return pso;
}

id<MTLRenderPipelineState> present_pipeline(Metal &m)
{
    auto &s = images(m);
    if (s.tried_present) return s.present_pipeline;
    s.tried_present = true;
    try {
        auto d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = image_function(m, k_present_gamma_vs_spirv, std::size(k_present_gamma_vs_spirv), @"vs_main");
        d.fragmentFunction = image_function(m, k_present_gamma_ps_spirv, std::size(k_present_gamma_ps_spirv), @"ps_main");
        if (!d.vertexFunction || !d.fragmentFunction) return nil;
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        auto sampler = [MTLSamplerDescriptor new];
        s.point = [m.device newSamplerStateWithDescriptor:sampler];
        sampler.minFilter = sampler.magFilter = MTLSamplerMinMagFilterLinear;
        s.linear = [m.device newSamplerStateWithDescriptor:sampler];
        if (!s.point || !s.linear) return nil;
        NSError *error = nil;
        s.present_pipeline = [m.device newRenderPipelineStateWithDescriptor:d error:&error];
        if (!s.present_pipeline) report(error);
    } catch (const std::exception &e) {
        port_write_error(e.what());
        port_write_error("\n");
    }
    return s.present_pipeline;
}

bool draw_blit(Metal &m, id<MTLTexture> src, int32_t sx, int32_t sy, uint32_t w, uint32_t h,
               id<MTLTexture> dst, uint32_t level, uint32_t slice, int32_t dx, int32_t dy,
               uint32_t dw, uint32_t dh, uint32_t present, id<MTLBuffer> ramp = nil, uint32_t offset = 0)
{
    if (!src || !dst || !dw || !dh || (!present && !(dst.usage & MTLTextureUsageRenderTarget))) return false;
    auto pipeline = ramp ? present_pipeline(m) : blit_pipeline(m, dst.pixelFormat);
    if (!pipeline) return false;
    if (src.textureType != MTLTextureType2D) {
        src = [src newTextureViewWithPixelFormat:src.pixelFormat textureType:MTLTextureType2D
                   levels:NSMakeRange(0, 1) slices:NSMakeRange(0, 1)];
        if (!src) return false;
    }
    auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
    auto color = pass.colorAttachments[0];
    color.texture = dst;
    color.slice = slice;
    color.level = level;
    bool full = !dx && !dy && dw == std::max<NSUInteger>(1, dst.width >> level) &&
                dh == std::max<NSUInteger>(1, dst.height >> level);
    color.loadAction = full ? MTLLoadActionDontCare : present ? MTLLoadActionClear : MTLLoadActionLoad;
    color.clearColor = MTLClearColorMake(0, 0, 0, 1);
    color.storeAction = MTLStoreActionStore;
    auto commands = outside_render(m);
    if (m.profile && commands)
        profile_render(m, pass, ramp ? "present-gamma" : present ? "present-blit" : "resolve-blit", dw, dh);
    auto enc = [commands renderCommandEncoderWithDescriptor:pass];
    if (!enc) return false;
    [enc setRenderPipelineState:pipeline];
    [enc setViewport:MTLViewport{double(dx), double(dy), double(dw), double(dh), 0, 1}];
    [enc setFragmentTexture:src atIndex:0];
    if (ramp) {
        // present_gamma.hlsl's push constants use buffer 0. A 1:1 point sample
        // decodes even packed 7e3 exactly without the four-tap interpolation path.
        const uint32_t push[] = {0, w, h, 0};
        auto &s = images(m);
        [enc setVertexBytes:push length:sizeof(push) atIndex:0];
        [enc setFragmentBytes:push length:sizeof(push) atIndex:0];
        [enc setFragmentBuffer:ramp offset:offset atIndex:2];
        [enc setFragmentSamplerState:(w == dw && h == dh ? s.point : s.linear) atIndex:1];
    } else {
        const float rect[] = {float(sx) / src.width, float(sy) / src.height, float(w) / src.width, float(h) / src.height};
        [enc setVertexBytes:rect length:sizeof(rect) atIndex:0];
        [enc setFragmentBytes:&present length:sizeof(present) atIndex:0];
    }
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
    return true;
}

bool scanout(Metal &m, id<MTLTexture> src, id<MTLTexture> dst, id<MTLBuffer> ramp, uint32_t offset, bool passthrough)
{
    if (!src || !dst) return false;
    uint32_t w = src.width, h = src.height, dw = dst.width, dh = dst.height;
    // The retail 1152 x 640 image is anamorphic 16:9, except for a 1:1 window.
    if (dw != w || dh != h) {
        const bool anamorphic = w * 5 == h * 9;
        const uint32_t num = anamorphic ? 16 : w, den = anamorphic ? 9 : h;
        if (dw * den > dh * num) dw = std::max(1u, (dh * num + den / 2) / den);
        else dh = std::max(1u, (dw * den + num / 2) / num);
    }
    // Scaling must filter *after* gamma and RGBA8 quantization. Only unmodified
    // 8-bit inputs can be filtered in the direct pass without changing pixels.
    if (ramp && (w != dw || h != dh) &&
        (!passthrough || (src.pixelFormat != MTLPixelFormatRGBA8Unorm && src.pixelFormat != MTLPixelFormatBGRA8Unorm)))
        return false;
    return draw_blit(m, src, 0, 0, w, h, dst, 0, 0, (dst.width - dw) / 2, (dst.height - dh) / 2, dw, dh, 1,
                     ramp, offset);
}

bool fits(id<MTLTexture> t, uint32_t level, int32_t x, int32_t y, uint32_t w, uint32_t h)
{
    return level < t.mipmapLevelCount && x >= 0 && y >= 0 && w && h &&
           uint64_t(x) + w <= std::max<NSUInteger>(1, t.width >> level) &&
           uint64_t(y) + h <= std::max<NSUInteger>(1, t.height >> level);
}

uint32_t antialias(s_gpu_backend *gpu, s_gpu_image *src, s_gpu_image *dst, s_gpu_image *edges, s_gpu_image *weights,
                   s_gpu_buffer *params, uint32_t offset, int32_t x, int32_t y, uint32_t w, uint32_t h)
{
    if (!params || size_t(offset) + 16 > resource(params).length ||
        !fits(texture(src), 0, x, y, w, h) || !fits(texture(dst), 0, x, y, w, h)) return 0;
    const bool hdr = image(dst)->desc.format == k_gpu_format_r16g16b16a16_sfloat;
    if (!hdr && image(dst)->desc.format != k_gpu_format_r8g8b8a8_unorm) return 0;
    if (!edges && !weights) {
        const bool ok = hdr ? image_pass(gpu, k_aa_fxaa_f16_spirv, src, dst, params, offset, w, h)
                            : image_pass(gpu, k_aa_fxaa_u8_spirv, src, dst, params, offset, w, h);
        if (ok) state(gpu).frame_aa = 1;
        return ok;
    }
    if (!fits(texture(edges), 0, x, y, w, h) || !fits(texture(weights), 0, x, y, w, h) ||
        !image_pass(gpu, k_aa_smaa_edge_spirv, src, edges, params, offset, w, h) ||
        !image_pass(gpu, k_aa_smaa_weight_spirv, edges, weights, params, offset, w, h)) return 0;
    const bool ok = hdr ? image_pass(gpu, k_aa_smaa_blend_f16_spirv, src, dst, params, offset, w, h, weights)
                        : image_pass(gpu, k_aa_smaa_blend_u8_spirv, src, dst, params, offset, w, h, weights);
    if (ok) state(gpu).frame_aa = 2;
    return ok;
}

void copy_image(s_gpu_backend *gpu, s_gpu_image *src, int32_t sx, int32_t sy, uint32_t w, uint32_t h,
                s_gpu_image *dst, uint32_t level, uint32_t layer, int32_t dx, int32_t dy, uint32_t dw, uint32_t dh)
{
    if (!src || !dst || !w || !h || level >= image(dst)->desc.mip_levels || layer >= image(dst)->desc.array_layers)
        return;
    if (!dw) dw = w;
    if (!dh) dh = h;
    auto a = texture(src), b = texture(dst);
    if (a.pixelFormat == b.pixelFormat && dw == w && dh == h &&
        fits(a, 0, sx, sy, w, h) && fits(b, level, dx, dy, dw, dh)) {
        auto blit = begin_blit(state(gpu), "copy-color", w, h);
        [blit copyFromTexture:a sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(sx, sy, 0)
                   sourceSize:MTLSizeMake(w, h, 1) toTexture:b destinationSlice:layer destinationLevel:level
            destinationOrigin:MTLOriginMake(dx, dy, 0)];
        [blit endEncoding];
    } else {
        draw_blit(state(gpu), a, sx, sy, w, h, b, level, layer, dx, dy, dw, dh, 0);
    }
}

void copy_rects(s_gpu_backend *gpu, s_gpu_image *src, s_gpu_image *dst, const s_gpu_copy_rect *rects, uint32_t count)
{
    if (!src || !dst || !rects || !count) return;
    auto a = texture(src), b = texture(dst);
    if (a.pixelFormat != b.pixelFormat) return;
    const bool depth = image(src)->desc.format == k_gpu_format_d32_sfloat_s8_uint;
    auto blit = begin_blit(state(gpu), depth ? "copy-depth" : "copy-rects", rects[0].width, rects[0].height);
    if (!blit) return;
    for (uint32_t i = 0; i < count; i++) {
        const auto &r = rects[i];
        if (!fits(a, 0, r.source_x, r.source_y, r.width, r.height) ||
            !fits(b, 0, r.destination_x, r.destination_y, r.width, r.height)) continue;
        if (depth) {
            // fits() implies zero origins when the rectangle fills both images.
            const bool full = r.width == a.width && r.width == b.width && r.height == a.height && r.height == b.height;
            image(dst)->coverage = full ? image(src)->coverage : CutoutCoverage{};
        }
        [blit copyFromTexture:a sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(r.source_x, r.source_y, 0)
                   sourceSize:MTLSizeMake(r.width, r.height, 1) toTexture:b destinationSlice:0 destinationLevel:0
            destinationOrigin:MTLOriginMake(r.destination_x, r.destination_y, 0)];
    }
    [blit endEncoding];
}

void copy_to_image(s_gpu_backend *gpu, s_gpu_buffer *src, uint32_t offset, uint32_t row_length, s_gpu_image *dst,
                   uint32_t w, uint32_t h)
{
    uint32_t bw, bh, bytes;
    if (!dst || !src || !fits(texture(dst), 0, 0, 0, w, h) ||
        !gpu_format_block_info(image(dst)->desc.format, &bw, &bh, &bytes)) return;
    size_t row = ((row_length ? row_length : w) + bw - 1) / bw * bytes;
    size_t rows = (h + bh - 1) / bh;
    if (row < (w + bw - 1) / bw * bytes || offset + (rows - 1) * row + (w + bw - 1) / bw * bytes > resource(src).length)
        return;
    auto blit = begin_blit(state(gpu), "buffer-to-image", w, h);
    [blit copyFromBuffer:resource(src) sourceOffset:offset sourceBytesPerRow:row sourceBytesPerImage:0
              sourceSize:MTLSizeMake(w, h, 1) toTexture:texture(dst) destinationSlice:0 destinationLevel:0
       destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
}

void copy_to_buffer(s_gpu_backend *gpu, s_gpu_image *src, uint32_t level, uint32_t layer, int32_t x, int32_t y,
                    uint32_t w, uint32_t h, id<MTLBuffer> dst, uint32_t offset)
{
    uint32_t bw, bh, bytes;
    if (!src || !dst || !fits(texture(src), level, x, y, w, h) || layer >= image(src)->desc.array_layers ||
        !gpu_format_block_info(image(src)->desc.format, &bw, &bh, &bytes)) return;
    size_t row = (w + bw - 1) / bw * bytes;
    if (offset + row * ((h + bh - 1) / bh) > dst.length) return;
    auto blit = begin_blit(state(gpu), "image-to-buffer", w, h);
    [blit copyFromTexture:texture(src) sourceSlice:layer sourceLevel:level sourceOrigin:MTLOriginMake(x, y, 0)
               sourceSize:MTLSizeMake(w, h, 1) toBuffer:dst destinationOffset:offset
   destinationBytesPerRow:row destinationBytesPerImage:0];
    [blit endEncoding];
}

void readback(s_gpu_backend *gpu, s_gpu_render_target *p)
{
    if (!p) return;
    Target &t = *target(p);
    if (!t.readback) {
        const size_t size = size_t(t.info.readback_row_pitch) * t.info.height;
        t.readback = [state(gpu).device newBufferWithLength:size options:MTLResourceStorageModeShared];
        if (!t.readback) return;
        ++state(gpu).stats.memory_allocations;
    }
    copy_to_buffer(gpu, t.color, 0, 0, 0, 0, t.info.width, t.info.height, t.readback, 0);
}
} // namespace

id<MTLTexture> texture(const s_gpu_image *p) { return p ? image(p)->raw : nil; }
CutoutCoverage &cutout_coverage(s_gpu_image *depth) { return image(depth)->coverage; }

// Gather the same sample-zero coordinates as depth_gather.hlsl. Metal can
// write both aspects in one fragment, avoiding a temporary buffer, a plane
// packing step and two blits back to the attachment.
static id<MTLRenderPipelineState> gather_pipeline(Metal &m, const DepthColors &colors = {})
{
    auto &s = images(m);
    auto [it, added] = s.gathers.try_emplace(colors);
    if (!added) return it->second;
    auto &lib = s.gather_library;
    if (!lib) lib = library(m, @R"(
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 gather_vertex(uint i [[vertex_id]]) {
            return float4(i == 1 ? 3.0f : -1.0f, i == 2 ? 3.0f : -1.0f, 0, 1);
        }
        struct Sample { float z [[depth(any)]]; uint s [[stencil]]; };
        fragment Sample gather_sample(float4 pos [[position]], depth2d<float, access::read> z [[texture(0)]],
                                      texture2d<uint, access::read> s [[texture(1)]],
                                      constant uint4 &params [[buffer(0)]]) {
            uint2 xy = uint2(pos.xy);
            uint span = 2 * params.z;
            if (span) xy += (xy / span) * span * uint2(1, params.w);
            return { z.read(xy), s.read(xy).r };
        }
    )");
    if (!lib) return nil;
    auto pipeline = [MTLRenderPipelineDescriptor new];
    for (unsigned i = 0; i < colors.size(); ++i) {
        if (colors[i] == MTLPixelFormatInvalid) continue;
        pipeline.colorAttachments[i].pixelFormat = colors[i];
        pipeline.colorAttachments[i].writeMask = MTLColorWriteMaskNone;
    }
    pipeline.vertexFunction = [lib newFunctionWithName:@"gather_vertex"];
    pipeline.fragmentFunction = [lib newFunctionWithName:@"gather_sample"];
    pipeline.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8;
    pipeline.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8;
    NSError *error = nil;
    auto result = [m.device newRenderPipelineStateWithDescriptor:pipeline error:&error];
    if (!result) { report(error); return nil; }
    if (s.replace) return it->second = result;
    auto ds = [MTLDepthStencilDescriptor new];
    ds.depthCompareFunction = MTLCompareFunctionAlways;
    ds.depthWriteEnabled = YES;
    auto stencil = [MTLStencilDescriptor new];
    stencil.depthStencilPassOperation = MTLStencilOperationReplace;
    ds.frontFaceStencil = ds.backFaceStencil = stencil;
    s.replace = [m.device newDepthStencilStateWithDescriptor:ds];
    if (!s.replace) return nil;
    return it->second = result;
}

// Only use prewarmed variants. Smaller siblings clip the pass and cannot
// initialize an entire depth surface. Partial regions use the transfer path.
static uint32_t prepare_depth_load(s_gpu_backend *gpu, s_gpu_image *const *colors, uint32_t count,
                                   s_gpu_image *depth, s_gpu_image *src, uint32_t scale, uint32_t rows,
                                   s_gpu_depth_load *out)
{
    Metal &m = state(gpu);
    if (!out || !depth || !src || depth == src || (count && !colors) || count > GPU_MAX_COLOR_ATTACHMENTS ||
        rows > 1 || (!scale && rows) || !m.commands) return 0;
    auto dst = texture(depth), input = texture(src);
    if (dst.pixelFormat != MTLPixelFormatDepth32Float_Stencil8 || input.pixelFormat != dst.pixelFormat ||
        !(dst.usage & MTLTextureUsageRenderTarget) || !(input.usage & MTLTextureUsageShaderRead) ||
        input.textureType != MTLTextureType2D || dst.textureType != MTLTextureType2D ||
        input.width != dst.width * (scale ? 2 : 1) || input.height != dst.height * (rows ? 2 : 1)) return 0;
    DepthColors formats = {};
    for (uint32_t i = 0; i < count; ++i) {
        if (!colors[i]) continue;
        auto t = texture(colors[i]);
        if (t.width < dst.width || t.height < dst.height || t == input || t == dst ||
            !(t.usage & MTLTextureUsageRenderTarget) ||
            std::find(colors, colors + i, colors[i]) != colors + i) return 0;
        formats[i] = t.pixelFormat;
    }
    auto &cache = images(m).gathers;
    auto it = cache.find(formats);
    if (it == cache.end() || !it->second) return 0;
    auto stencil = stencil_view(*image(src));
    if (!stencil) return 0;
    *out = {src, (__bridge void *)stencil, (__bridge void *)it->second, scale, rows};
    return 1;
}

// depth_gather.hlsl emits four depth floats and four stencil bytes per
// word. Blit each plane back to its own aspect of the depth/stencil surface.
static uint32_t gather_depth(s_gpu_backend *gpu, s_gpu_image *src, s_gpu_image *dst,
                             s_gpu_buffer *params, uint32_t offset, uint32_t w, uint32_t h)
{
    if (!src || !dst || !params || !fits(texture(dst), 0, 0, 0, w, h) ||
        texture(dst).pixelFormat != MTLPixelFormatDepth32Float_Stencil8) return 0;
    Metal &m = state(gpu);
    auto stencil = stencil_view(*image(src));
    if (!stencil) return 0;
    image(dst)->coverage = {}; // sample-zero gathers change pixel coordinates
    auto pipeline = src != dst && (texture(dst).usage & MTLTextureUsageRenderTarget) ? gather_pipeline(m) : nil;
    if (pipeline) {
        auto commands = outside_render(m);
        if (!commands) return 0;
        auto pass = [MTLRenderPassDescriptor new];
        auto t = texture(dst);
        auto load = w == t.width && h == t.height ? MTLLoadActionDontCare : MTLLoadActionLoad;
        pass.depthAttachment.texture = pass.stencilAttachment.texture = t;
        pass.depthAttachment.loadAction = pass.stencilAttachment.loadAction = load;
        pass.depthAttachment.storeAction = pass.stencilAttachment.storeAction = MTLStoreActionStore;
        if (m.profile) profile_render(m, pass, "gather-depth", w, h);
        auto enc = [commands renderCommandEncoderWithDescriptor:pass];
        if (!enc) return 0;
        [enc setViewport:MTLViewport{0, 0, double(w), double(h), 0, 1}];
        [enc setRenderPipelineState:pipeline];
        [enc setDepthStencilState:images(m).replace];
        [enc setFragmentTexture:texture(src) atIndex:0];
        [enc setFragmentTexture:stencil atIndex:1];
        [enc setFragmentBuffer:resource(params) offset:offset atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
        return 1;
    }
    auto pso = helper(m, k_depth_gather_spirv, std::size(k_depth_gather_spirv));
    if (!pso) return 0;
    const size_t pitch = (w + 3u) & ~3u;
    const size_t plane = pitch * h * sizeof(float);
    const size_t size = plane + pitch * h;
    auto &scratch = images(m).gather_planes;
    if (scratch.length < size)
        scratch = [m.device newBufferWithLength:size options:MTLResourceStorageModePrivate];
    if (!scratch) return 0;
    auto commands = outside_render(m);
    auto enc = m.profile && commands ? profile_compute(m, "gather-depth", w, h) : [commands computeCommandEncoder];
    if (!enc) return 0;
    [enc setComputePipelineState:pso];
    [enc setTexture:texture(src) atIndex:0];
    [enc setTexture:stencil atIndex:1];
    [enc setBuffer:scratch offset:0 atIndex:2];
    [enc setBuffer:scratch offset:plane atIndex:3];
    [enc setBuffer:resource(params) offset:offset atIndex:4];
    [enc dispatchThreads:MTLSizeMake(pitch / 4, (h + 1) / 2, 1) threadsPerThreadgroup:MTLSizeMake(32, 2, 1)];
    [enc endEncoding];
    auto blit = begin_blit(m, "gather-planes", w, h);
    for (unsigned i = 0; i < 2; ++i) {
        [blit copyFromBuffer:scratch sourceOffset:i ? plane : 0 sourceBytesPerRow:i ? pitch : pitch * sizeof(float)
              sourceBytesPerImage:0 sourceSize:MTLSizeMake(w, h, 1) toTexture:texture(dst)
              destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)
              options:i ? MTLBlitOptionStencilFromDepthStencil : MTLBlitOptionDepthFromDepthStencil];
    }
    [blit endEncoding];
    return 1;
}

// These built-ins have no entries in the game's pipeline key files. Warm
// independent caches in parallel and join before exposing the device.
void prewarm_helpers(Metal &m)
{
    images(m);
    dispatch_apply(3, DISPATCH_APPLY_AUTO, ^(size_t group) {
        @autoreleasepool {
            if (group == 0) {
                prewarm_clears(m);
            } else if (group == 1) {
                present_pipeline(m);
                for (auto format : {MTLPixelFormatBGRA8Unorm, MTLPixelFormatRGBA8Unorm,
                                    MTLPixelFormatRGBA16Float, MTLPixelFormatRGBA16Unorm, MTLPixelFormatRGB10A2Unorm})
                    blit_pipeline(m, format);
            } else {
                auto warm = [&](const auto &code) { helper(m, code, std::size(code)); };
                warm(k_display_gamma_spirv);
                warm(k_edram_7e3_spirv);
                warm(k_edram_decode_7e3_spirv);
                warm(k_pwl_encode_spirv);
                warm(k_pwl_decode_spirv);
                warm(k_depth_pack_20e4_spirv);
                warm(k_depth_pack_unorm24_spirv);
                if (!gather_pipeline(m)) warm(k_depth_gather_spirv);
                gather_pipeline(m, {MTLPixelFormatRG32Float});
                gather_pipeline(m, {MTLPixelFormatRGBA16Unorm, MTLPixelFormatBGRA8Unorm});
                gather_pipeline(m, {MTLPixelFormatRGBA16Unorm, MTLPixelFormatRGBA16Unorm});
                warm(k_resolve_scale_any_spirv);
                warm(k_resolve_downscale_spirv);
                // AA can change from the Guide while a level is running.
                warm(k_aa_fxaa_f16_spirv);
                warm(k_aa_fxaa_u8_spirv);
                warm(k_aa_smaa_edge_spirv);
                warm(k_aa_smaa_weight_spirv);
                warm(k_aa_smaa_blend_f16_spirv);
                warm(k_aa_smaa_blend_u8_spirv);
            }
        }
    });
}

void install_images(s_gpu_backend_ops &o)
{
    o.format_storage = storage;
    o.format_blendable_filterable = blendable;
    o.image_create = create_image;
    o.image_destroy = destroy_image;
    o.image_retire = destroy_image; // default command buffers retain all encoded textures and views
    o.image_get_desc = [](const s_gpu_backend *, const s_gpu_image *p, s_gpu_image_desc *out) { *out = image(p)->desc; };
    o.image_view = [](const s_gpu_backend *, const s_gpu_image *p) { return p ? handle(image(p)->view) : nullptr; };
    o.image_sampled_view = [](const s_gpu_backend *, const s_gpu_image *p) {
        return p ? handle(image(p)->sampled) : nullptr;
    };
    o.image_array_view = array_view;
    o.image_first_layer_view = [](s_gpu_backend *, s_gpu_image *p) -> gpu_view {
        if (!p) return nullptr;
        Image &im = *image(p);
        if (im.desc.view_type != k_gpu_view_cube && im.desc.view_type != k_gpu_view_2d_array) return nullptr;
        if (!im.first_layer) im.first_layer = make_view(im, MTLTextureType2D, im.desc.swizzle);
        return handle(im.first_layer);
    };
    o.image_swizzled_view = swizzled_view;
    o.image_upload = upload_image;
    o.prepare_depth_load = prepare_depth_load;
    o.sampler_create = create_sampler;
    o.sampler_destroy = [](s_gpu_backend *, gpu_sampler sampler) {
        (void)(__bridge_transfer id<MTLSamplerState>)(void *)sampler;
    };
    o.render_target_create = create_target;
    o.render_target_destroy = destroy_target;
    o.render_target_get_info = [](const s_gpu_backend *, const s_gpu_render_target *p, s_gpu_render_target_info *out) {
        *out = reinterpret_cast<const Target *>(p)->info;
    };
    o.render_target_color_image = [](s_gpu_backend *, s_gpu_render_target *p) { return p ? target(p)->color : nullptr; };
    o.render_target_read = [](s_gpu_backend *, s_gpu_render_target *p) -> const void * {
        return p ? target(p)->readback.contents : nullptr;
    };
    o.cmd_copy_image = copy_image;
    o.cmd_copy_depth = [](s_gpu_backend *gpu, s_gpu_image *src, int32_t x, int32_t y, uint32_t w, uint32_t h,
                          s_gpu_image *dst, int32_t dx, int32_t dy) {
        s_gpu_copy_rect rect = {x, y, dx, dy, w, h};
        copy_rects(gpu, src, dst, &rect, 1);
    };
    o.cmd_copy_rects = copy_rects;
    o.cmd_copy_buffer = [](s_gpu_backend *gpu, s_gpu_buffer *src, uint32_t off, s_gpu_buffer *dst, uint32_t dest,
                           uint32_t size) {
        if (!src || !dst || !size || size_t(off) + size > resource(src).length ||
            size_t(dest) + size > resource(dst).length) return;
        auto blit = begin_blit(state(gpu), "copy-buffer", size, 1);
        [blit copyFromBuffer:resource(src) sourceOffset:off toBuffer:resource(dst) destinationOffset:dest size:size];
        [blit endEncoding];
    };
    o.cmd_copy_buffer_to_image = copy_to_image;
    o.cmd_copy_image_to_buffer = [](s_gpu_backend *gpu, s_gpu_image *src, uint32_t level, uint32_t layer,
                                    int32_t x, int32_t y, uint32_t w, uint32_t h, s_gpu_buffer *dst, uint32_t offset) {
        if (dst) copy_to_buffer(gpu, src, level, layer, x, y, w, h, resource(dst), offset);
    };
    o.cmd_readback = readback;
    o.cmd_reinterpret_7e3 = [](s_gpu_backend *gpu, s_gpu_image *src, s_gpu_image *dst) {
        image_pass(gpu, k_edram_7e3_spirv, src, dst);
    };
    o.cmd_decode_7e3 = [](s_gpu_backend *gpu, s_gpu_image *src, s_gpu_image *dst) {
        return image_pass(gpu, k_edram_decode_7e3_spirv, src, dst);
    };
    o.cmd_gather_depth = gather_depth;
    o.cmd_antialias = antialias;
    o.cmd_convert_pwl = [](s_gpu_backend *gpu, s_gpu_image *src, s_gpu_image *dst, uint32_t encode) {
        return encode ? image_pass(gpu, k_pwl_encode_spirv, src, dst)
                      : image_pass(gpu, k_pwl_decode_spirv, src, dst);
    };
    o.cmd_downscale_image = [](s_gpu_backend *gpu, s_gpu_image *src, s_gpu_image *dst) {
        return image_pass(gpu, k_resolve_downscale_spirv, src, dst);
    };
    o.cmd_pack_depth_stencil = [](s_gpu_backend *gpu, s_gpu_image *src, s_gpu_image *dst, uint32_t floating) {
        return floating ? image_pass(gpu, k_depth_pack_20e4_spirv, src, dst)
                        : image_pass(gpu, k_depth_pack_unorm24_spirv, src, dst);
    };
    o.cmd_apply_display_gamma = [](s_gpu_backend *gpu, s_gpu_image *src, s_gpu_image *dst,
                                   s_gpu_buffer *ramp, uint32_t offset) {
        image_pass(gpu, k_display_gamma_spirv, src, dst, ramp, offset);
    };
    o.cmd_scale_image_rect = [](s_gpu_backend *gpu, s_gpu_image *src, s_gpu_image *dst, s_gpu_buffer *params,
                                uint32_t offset, uint32_t width, uint32_t height) {
        return image_pass(gpu, k_resolve_scale_any_spirv, src, dst, params, offset, width, height);
    };
    o.cmd_blit_to_swapchain = [](s_gpu_backend *gpu, s_gpu_render_target *p) {
        auto &m = state(gpu);
        if (p) scanout(m, texture(target(p)->color), m.drawable.texture, nil, 0, true);
    };
    o.cmd_present_gamma = [](s_gpu_backend *gpu, s_gpu_image *src, s_gpu_buffer *params,
                             uint32_t offset, uint32_t passthrough) -> uint32_t {
        auto &m = state(gpu);
        auto ramp = resource(params);
        if (size_t(offset) + GPU_DISPLAY_GAMMA_RAMP_SIZE > ramp.length) return 0;
        return scanout(m, texture(src), m.drawable.texture, ramp, offset, passthrough);
    };
}
} // namespace h3metal
