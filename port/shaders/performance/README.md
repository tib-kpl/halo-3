# Performance Vulkan Shader Pack

`port/tools/shaderpack --performance` compiles the HLSL in `port/shaders/performance/` into the version 2 Performance Vulkan shader pack (`halo3_shaders_performance.pack`).

The builder reads explicit shader slots, render-method definitions, material option tuples, passes, and vertex formats from retail Halo 3 `.map` files (plus embedded shader headers from `default.pe`), compiles the checked-in HLSL via DXC, validates every SPIR-V module with `spirv-val`, and emits a deterministic pack with reflection tables and register gathers.

## Building the Pack

Requires Odin, DXC (`dxc` on `PATH` or `$DXC`), and SPIRV-Tools (`spirv-val`). Set `DISC` to your retail Halo 3 disc directory, `DLC` to the directory containing the 13 ODST multiplayer DLC maps, and `PE` to your extracted `default.pe`:

```sh
work="$PWD/tmp/work/performance-shaders"
mkdir -p "$work"
odin build port/tools/shaderpack -o:speed -out:"$work/shaderpack"
"$work/shaderpack" --performance --all \
  --maps-dir "$DISC/maps" --dlc-dir "$DLC" --executable "$PE" \
  --work "$work/build" --cache-dir "$work/cache" -j 16 \
  --out "$work/halo3_shaders_performance.pack"
```

Pass `--no-uber` to compile per-template modules instead of ubershaders, or `--allow-incomplete` for diagnostic partial builds.

Beside the `.pack` file, `shaderpack` writes three manifests:
- `.tsv` — compiled shader entries and reflected bindings
- `.cbuffers.tsv` — global register gathers
- `.microcode.tsv` — retail microcode hash to pack shader mapping

Verify pack freshness and Android/desktop pipeline key seeds with:

```sh
bash port/tools/check_shader_pack_freshness.sh
```

## Directory Layout

| Path | Responsibility |
| --- | --- |
| Root, `chud/`, `postfx/`, `shadows_cubemap/`, `decorators_fx/` | Explicit shaders (vertex formats, extra entry points, compute replacements for Xbox memory-export draws, and `//@function` embedded executable shaders). |
| `templates/shader/` | `shader` render method (mesh vertex deformation, surface passes, lighting, shadows). |
| `templates/small/` | Decal, foliage, Cortana, beam, contrail, and light volume. |
| `templates/water_terrain/` | Water (including GPU `fractional_even` tessellation VS/HS/DS) and terrain. |
| `templates/particle_custom/`, `templates/halogram/` | Particle, custom, and halogram render methods. |
| `templates/uber/` | Template pixel ubershaders (`shader`, `halogram`, `terrain`, `particle`, `decal`), enabled by default with `--performance`. |

## Runtime Contract & Baseline Limits

- **Pack format:** H3SP version 2 (`port/shaders/shader_pack.h`). Vertex/compute bindings use descriptor set 0; pixel bindings use descriptor set 1.
- **Vulkan 1.1 mobile baseline:** `shaderpack` enforces SPIR-V `<= 1.3`, forbids optional capabilities (`Float16`, `Int64`, `Int16`, `Geometry`, `RuntimeDescriptorArray`, `PhysicalStorageBufferAddresses`), and enforces per-stage descriptor limits (`<= 16` samplers, `<= 17` sampled images, `<= 12` UBOs, `<= 4` storage buffers/images) so the same pack runs across desktop, integrated, and Android GPUs.
- **Fixed-function emulation:** `alpha_test.odin` injects `SpecId 0` alpha-test discard epilogues; `fetch.odin` supplies per-channel Xenos piecewise-linear gamma decode and exponent scaling via binding 48.
- **Template ubershaders:** Collapses per-permutation modules across the five largest template families using immediate `k_shader_pack_gather_const` option gathers (452 unique validated SPIR-V modules covering all 10,392 retail shader references across 25 base maps + 13 ODST DLC maps + `default.pe`).
