# Halo 3 multiplayer navigation sidecars

Build from the repository root with CMake, a C++17 compiler, zlib development headers, and Odin.

```sh
cmake -S port/tools/navmesh -B tmp/navmesh/build -DCMAKE_BUILD_TYPE=Release
cmake --build tmp/navmesh/build --parallel
ctest --test-dir tmp/navmesh/build --output-on-failure
odin build port/tools/navmesh/odin -out:tmp/navmesh/build/navmesh
tmp/navmesh/build/navmesh generate --all-paths
tmp/navmesh/build/navmesh audit
tmp/navmesh/build/navmesh render
```

The generator opens v11 Xbox 360 caches read-only, discovers multiplayer by the header's scenario type, and traverses the disc and DLC directories recursively. Defaults are `~/.local/share/halo3/disc/maps` and `~/.local/share/halo3/dlc`. Use `--disc`, `--dlc`, `--output`, `--build`, or one or more cache basenames to override the defaults. A single-map bake is also useful during Forge development.

```sh
tmp/navmesh/build/navmesh generate guardian
tmp/navmesh/build/navmesh_validate --all-paths tmp/navmesh/out/*.nav
```

`navmesh_validate` reports JSON Lines. Its ordered-pair counts include unsnapped endpoints in the denominator and exclude self-pairs. A directed flood from each distinct start polygon determines reachability. The default also constructs an A* and funnel route to a distant target for each distinct source. `--all-paths` constructs every reachable route. `--strict` exits unsuccessfully on any unreachable pair or unsnapped marker. Individual map builds retain their marker names, coordinates, misses and launcher diagnostics under `work/`. The render input comes from reloading the published file format.

## World and movement model

The extractor follows half-edge rings in the resource-backed structure BSPs and composes each collidable instance's scale, basis and position. It includes solid placed collision models, node and permutation transforms, initial animated machine positions, and vehicle decks carrying multiplayer markers. It removes sky, invalid, breakable and nonphysical geometry. Invisible collision proxies can form floors. Model shaders alone cannot distinguish stairs from boundary walls. Biped soft boundaries, oriented kill triggers, the union of authored safe volumes and armed perimeter turret zones constrain movement.

Stock geometry uses the multiplayer Spartan's standing capsule. Height, radius, crouch height, slope, jump speed, air acceleration and forward movement speed come from the cache tags. The gravity reset in the game code supplies world gravity. Recast's 0.12 WU climb allowance and the four-jump-apex limit for optional drop links are builder choices. The stock grid and per-map profiles are in `odin/main.odin`. Use `--cell-size` and `--cell-height` to test another resolution.

Launcher candidates integrate the authored phantom forces at 30 Hz and trace the capsule through uneroded collision to a mesh landing. Steering and static initial poses approximate the live simulation. Ledge links require a clear ballistic path. A teleporter connects compatible sender and receiver types on the same channel. A pad suspended above a missing Forge platform can have zero accepted links.

## Runtime

Link the `h3nav` CMake target and include `navmesh.h`. All public positions and link endpoints are in Halo XYZ world units, Z up. The loader handles the internal Detour axis conversion. Keep the mesh alive for the lifetime of its query.

```cpp
auto mesh = h3nav::load("guardian.nav");
h3nav::Query query(mesh);
auto from = query.snap(playerPosition, 1.5f);
auto to = query.snap(goalPosition, 1.5f);
auto route = query.path(from, to);
for (const auto& waypoint : route) {
    // Follow the ground corridor up to waypoint.position. When link >= 0,
    // mesh.links[waypoint.link] gives the action to reach the next waypoint.
}
```

The versioned little-endian sidecar contains individually zlib-compressed Detour 1.6 tiles, directed traversal links, and named scenario markers. The grid is anchored at the world origin. Long links refer to both endpoint polygons explicitly, including teleporters spanning non-neighbor tiles. The query uses Detour walking portals and these directed links for A*, then string-pulls each walking segment with Detour. Recreate the query after replacing a mesh. Live Forge placement updates, moving vehicles, changing door states and bot movement execution are consumers of this stock snapshot.

The two upstream libraries and their zlib license are vendored under `third_party/recastnavigation/`. The tag reader follows the repository's cache readers and the retail layouts in TagTool. [Recast Navigation 1.6.0](https://github.com/recastnavigation/recastnavigation/tree/v1.6.0) · [TagTool definitions](https://github.com/TheGuardians/TagTool/tree/master/TagTool/Tags/Definitions)
