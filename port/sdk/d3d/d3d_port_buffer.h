#ifndef PORT_SDK_D3D_D3D_PORT_BUFFER_H
#define PORT_SDK_D3D_D3D_PORT_BUFFER_H

/*
 * Vertex and index buffer layout and byte order between the D3D layer (port/sdk/d3d/xgraphics.cpp,
 * null_device.cpp) and the PC renderer (port/sdk/d3d/vulkan_*).
 *
 * Buffers the game creates with D3DDevice_CreateVertexBuffer / CreateIndexBuffer and fills through Lock are written by
 * the CPU: host order. Headers the game builds itself with XGSetVertexBufferHeader / XGSetIndexBufferHeader point at
 * memory D3D never wrote; in Halo 3 that is paged render geometry (tag_d3d_vertex_buffer_fixup /
 * tag_d3d_index_buffer_fixup), in Xenos byte order as read from the map, plus a few GPU effect buffers. Those headers
 * carry PORT_D3D_BUFFER_ID_XENOS_ORDER in D3DResource::Identifier (byte offset 0x10; the game never sets it on buffers).
 *
 * Once the paged-resource hook runs (port_resource_swap_page converts every page as it is
 * loaded, port/data/resource_swap.h), that memory is host order too and the marker is ignored
 * (port_resource_paged_data_is_host_order). Until then the renderer swaps marked buffers per element on upload
 * (port/data/geometry_swap.h), as the Xenos vertex fetch would.
 */

#if __has_include(<stdint.h>)
#include <stdint.h>
#else
/* Game-side SDK builds use the compiler's exact-width types. */
typedef __UINT32_TYPE__ uint32_t;
#endif

#define PORT_D3D_BUFFER_ID_KIND_MASK   0xf0000000u
#define PORT_D3D_BUFFER_ID_XENOS_ORDER 0x60000000u /* header over memory D3D did not write: Xenos byte order */

#ifdef __cplusplus
extern "C" {
#endif

struct s_port_vk_stream {
    const void *key;                /* the D3DVertexBuffer, or NULL for user-pointer data */
    const void *data;               /* the buffer's data (offset 0) */
    uint32_t size;                  /* bytes of data */
    uint32_t offset;                /* SetStreamSource offset */
    uint32_t stride;
    uint32_t big_endian;            /* 1: Xenos byte order (d3d_port_buffer.h), swapped per element of the declaration */
};

struct s_port_vk_indices {
    const void *key;                /* the D3DIndexBuffer, or NULL for user-pointer data */
    const void *data;
    uint32_t size;
    uint32_t index_size;            /* 2 or 4 */
    uint32_t big_endian;
    uint32_t reserved;              /* keeps sizeof a multiple of 8 across -fmax-type-align=4 and LP64 */
};

/* Borrowed for one call. Stream 0 and the stream mask replace the packet's geometry.
 * A NULL index or declaration pointer inherits that part of the packet. */
struct s_port_vk_geometry {
    struct s_port_vk_stream stream0;
    const struct s_port_vk_indices *indices;
    const void *declaration;
    uint32_t stream_mask;
    uint32_t reserved;
};

/* port/data/resource_swap.h (declared here too: that header needs <stdint.h>, which the XDK-built units lack). */
int port_resource_paged_data_is_host_order(void);

#ifdef __cplusplus
}
#endif

#endif /* PORT_SDK_D3D_D3D_PORT_BUFFER_H */
