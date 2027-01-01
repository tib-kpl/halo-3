#!/usr/bin/env bash
# port/app/link_windows.sh: cross-link the playable 0-stub Windows PE (x86_64 or i686) halo3_probe.exe
# from a configured build-pc/win64 (or win) tree + port/app/features (and port/tests/sim when present).
#
# Prerequisites:
#   cmake -S port/build -B build-pc/win64 -G Ninja \
#     -DCMAKE_TOOLCHAIN_FILE=port/build/toolchains/x86_64-windows-msvc.cmake
#   ninja -C build-pc/win64
#
# Output: ${WINPROBE_OUT:-build-pc/win64/probe}/halo3_probe.exe
set -euo pipefail
script_dir=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$script_dir/../.." && pwd)
tree=${WINPROBE_TREE:-$repo}
build=${WINPROBE_BUILD:-$repo/build-pc/win64}
src=${WINPROBE_SRC:-$repo/port/app}
tests_sim=$repo/port/tests/sim
here=${WINPROBE_OUT:-$build/probe}
out=$here/stage1
jobs=${WINPROBE_JOBS:-$(nproc 2>/dev/null || echo 8)}
proc=$(sed -n 's/^CMAKE_SYSTEM_PROCESSOR:[A-Z]*=//p' "$build/CMakeCache.txt")
arch=i686
if [ "$proc" = x86_64 ] || grep -q 'x86_64-windows-msvc' "$build/CMakeCache.txt" || \
   grep -q -- '--target=x86_64-' "$build/build.ninja"; then
  arch=x86_64
fi
if [ "$arch" = x86_64 ]; then
  target=x86_64-pc-windows-msvc
else
  target=i686-pc-windows-msvc
fi
mkdir -p "$out" "$here/obj"

# Locate mingw-w64 runtime libs matching the target architecture.
if [ "$arch" = x86_64 ]; then
  mingw=${MINGW64_LIB:-}
  if [ -z "$mingw" ]; then
    for d in \
      /opt/mingw64/lib \
      /usr/x86_64-w64-mingw32/sys-root/mingw/lib \
      /usr/x86_64-w64-mingw32/lib \
      /usr/lib/x86_64-w64-mingw32; do
      if [ -f "$d/libmsvcrt.a" ]; then mingw=$d; break; fi
    done
  fi
  [ -n "$mingw" ] && [ -f "$mingw/libmsvcrt.a" ] || {
    echo "winprobe: 64-bit libmsvcrt.a not found (install mingw64-crt / gcc-mingw-w64-x86-64 or set MINGW64_LIB)" >&2
    exit 1
  }
else
  mingw=${MINGW_LIB:-}
  if [ -z "$mingw" ]; then
    for d in \
      /opt/mingw32/lib \
      /usr/i686-w64-mingw32/sys-root/mingw/lib \
      /usr/i686-w64-mingw32/lib \
      /usr/lib/i686-w64-mingw32; do
      if [ -f "$d/libmsvcrt.a" ]; then mingw=$d; break; fi
    done
  fi
  [ -n "$mingw" ] && [ -f "$mingw/libmsvcrt.a" ] || {
    echo "winprobe: 32-bit libmsvcrt.a not found (install mingw32-crt / gcc-mingw-w64-i686 or set MINGW_LIB)" >&2
    exit 1
  }
fi

cd "$build"

block_of() { awk -v key="build $1:" 'index($0, key) == 1 { on = 1; next } on && /^build / { exit } on { print }' build.ninja; }

# 1. Stage-1 already builds source/ and third_party/ directly; no override recompilation needed.
echo "link_windows: 0 overrides ($arch, source/ and third_party/ built directly by stage-1)"

# 2. Title feature hooks (port/app/features/*.cpp) + dev test scenarios (port/tests/sim/*.cpp), compiled like particle_system.cpp.
block=$(block_of "CMakeFiles/halo3_game.dir$tree/source/effects/particle_system.cpp.obj")
get() { printf '%s\n' "$block" | sed -n "s/^  $1 = //p"; }
extra_defines=$(get DEFINES)
extra_includes=$(get INCLUDES)
extra_flags=$(get FLAGS)
extra_defs=
is_release=0
has_dev=0
if grep -qE '^(CMAKE_BUILD_TYPE:STRING=Release|HALO3_RELEASE_BUILD:BOOL=ON)$' "$build/CMakeCache.txt" 2>/dev/null; then
  is_release=1
  extra_defs="-DHALO3_RELEASE_BUILD=1"
elif [ "$arch" = x86_64 ] && grep -q '^HALO3_DEV_MODE:BOOL=ON$' "$build/CMakeCache.txt" 2>/dev/null &&
     [ -d "$repo/port/dev" ] && [ -d "$repo/third_party/imgui" ]; then
  has_dev=1
  extra_defs="-DHALO3_DEV_MODE=1"
fi
deps_stale() {
  local obj=$1 dep=$2 f
  [ ! -f "$obj" ] || [ ! -f "$dep" ] && return 0
  while IFS= read -r f; do
    [ -n "$f" ] && { [ ! -f "$f" ] || [ "$f" -nt "$obj" ]; } && return 0
  done < <(awk '{ sub(/^[^:]*:[ \t]*/, ""); gsub(/\\$/, ""); for (i = 1; i <= NF; i++) print $i }' "$dep")
  return 1
}
logo_png=$here/h3_hd_logo.png
bungie_png=$here/bungie_hd_logo.png
bash "$script_dir/render-menu-logos.sh" "$here" "$src/assets"
compile_extra_one() {
  local unit=$1
  local name obj
  name=$(basename "$unit")
  obj=$here/obj/extra_$name.obj
  if [ ! "$obj" -nt "$unit" ] || deps_stale "$obj" "$obj.d" ||
     [ "$(cat "$obj.defs" 2>/dev/null)" != "$extra_defs $extra_flags" ] ||
     { [ "$name" = "h3_hd_logo.cpp" ] && { { [ -f "$logo_png" ] && [ "$logo_png" -nt "$obj" ]; } || { [ -f "$bungie_png" ] && [ "$bungie_png" -nt "$obj" ]; }; }; }; then
    echo "link_windows: compile feature $name"
    eval "CCACHE_DISABLE=1 clang++ --target=$target $extra_defines $extra_defs $extra_includes $extra_flags -include '$repo/port/sdk/runtime/port_abi.h' -iquote '$repo/port/sdk' --embed-dir='$here' -MMD -MF '$obj.d' -c '$unit' -o '$obj'"
    printf '%s\n' "$extra_defs $extra_flags" > "$obj.defs"
  fi
}
pids=()
: > "$out/extra.txt"
ms_extra_srcs=("$src"/features/*.cpp)
if [ "$is_release" = 0 ]; then
  ms_extra_srcs+=("$tests_sim"/*.cpp)
fi
if [ "$has_dev" = 1 ]; then
  ms_extra_srcs+=("$repo"/port/dev/game/*.cpp)
fi
for unit in "${ms_extra_srcs[@]}"; do
  [ -e "$unit" ] || continue
  if [ "$is_release" = 0 ] && [ "$(basename "$unit")" = "test_hooks_noop.cpp" ] && [ -f "$tests_sim/sim_scenario.cpp" ] && [ -f "$tests_sim/h3_test_ipc.cpp" ]; then
    continue
  fi
  compile_extra_one "$unit" &
  pids+=($!)
  if [ "${#pids[@]}" -ge "$jobs" ]; then
    wait "${pids[0]}"
    pids=("${pids[@]:1}")
  fi
  echo "$here/obj/extra_$(basename "$unit").obj" >> "$out/extra.txt"
done
for pid in "${pids[@]}"; do
  wait "$pid"
done

# Dev-only Host-ABI ImGui studio overlay (excluded from Release builds).
if [ "$has_dev" = 1 ]; then
  mingw_inc="$(dirname "$mingw")/include"
  [ -d "$mingw_inc" ] || mingw_inc=/usr/x86_64-w64-mingw32/include
  dev_host_flags="-std=c++17 -O2 -mno-stack-arg-probe -fno-exceptions -fno-rtti -fno-threadsafe-statics -DHALO3_DEV_MODE=1 -DHALO3_64BIT=1 -DIMGUI_DISABLE_TIME_FUNCTIONS -DIMGUI_DISABLE_WIN32_FUNCTIONS -D__USE_MINGW_ANSI_STDIO=0 -D_CRT_SECURE_NO_WARNINGS -isystem '$mingw_inc' -include '$repo/port/sdk/runtime/port_abi.h' -I'$repo/third_party/imgui'"
  dev_pids=()
  for unit in "$repo"/port/dev/ui/*.cpp "$repo"/third_party/imgui/*.cpp; do
    [ -e "$unit" ] || continue
    dname=$(basename "$unit")
    dobj=$here/obj/dev_host_$dname.obj
    if [ ! "$dobj" -nt "$unit" ] || deps_stale "$dobj" "$dobj.d" ||
       [ "$(cat "$dobj.defs" 2>/dev/null)" != "$dev_host_flags" ]; then
      (
        echo "link_windows: compile dev-host $dname"
        eval "CCACHE_DISABLE=1 clang++ --target=x86_64-w64-windows-gnu $dev_host_flags -MMD -MF '$dobj.d' -c '$unit' -o '$dobj'"
        printf '%s\n' "$dev_host_flags" > "$dobj.defs"
      ) &
      dev_pids+=($!)
      if [ "${#dev_pids[@]}" -ge "$jobs" ]; then
        wait "${dev_pids[0]}"
        dev_pids=("${dev_pids[@]:1}")
      fi
    fi
    echo "$dobj" >> "$out/extra.txt"
  done
  for pid in "${dev_pids[@]}"; do
    wait "$pid"
  done
fi

# 3. Direct 0-filler, 0-stub final link with empty poison-table metadata for stub_report.c.
cat "$out/extra.txt" "$build/stage1/objects.txt" > "$out/objects.txt"
objects=$out/objects.txt
cat > "$out/no_stubs.c" <<'EOF'
#include "runtime/port_runtime.h"
const port_poisoned_datum port_poison_table[1] = { { 0, 0, 0 } };
const __SIZE_TYPE__ port_poison_count = 0;
EOF
clang --target=$target -c "$out/no_stubs.c" -I"$repo/port/sdk" -o "$out/stubs.obj"
printf 'kind\tname\n' > "$out/stubs.tsv"

opt_level=2
if grep -q '^CMAKE_BUILD_TYPE:STRING=Release$' "$build/CMakeCache.txt" 2>/dev/null; then
  opt_level=3
fi
dbg_flags=(/debug)
if [ "${WINPROBE_DEBUG:-1}" = 0 ] || [ "$opt_level" = 3 ]; then
  if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
    dbg_flags=(/timestamp:"$SOURCE_DATE_EPOCH" /release /opt:ref /opt:icf /cetcompat)
  else
    dbg_flags=(/release /opt:ref /opt:icf /cetcompat)
  fi
fi
lto_flags=()
if [ -s "$build/stage1/objects.txt" ] && grep -q 'LLVM.*bitcode' < <(file -f "$build/stage1/objects.txt" 2>/dev/null); then
  lto_flags=(/opt:lldlto="$opt_level" /opt:lldltojobs="$jobs" /lldltocache:"$build/stage1/lto-cache")
fi
res_args=()
nav_lib=()
if [[ $arch == x86_64 ]]; then
  "$script_dir/build-bot-nav.sh" windows "$here"
  nav_lib=("$here/h3botnav.lib")
fi

pkg_res=$(sed -n 's/^HALO3_WINDOWS_RESOURCE:FILEPATH=//p' "$build/CMakeCache.txt" 2>/dev/null || true)
embed_tools=$(sed -n 's/^HALO3_WINDOWS_EMBED_TOOLS:FILEPATH=//p' "$build/CMakeCache.txt" 2>/dev/null || true)
subsystem=console
out_exe=$here/halo3_probe.exe
extra_libs=()

if [ "$arch" = x86_64 ] && [ -n "$pkg_res" ]; then
  [ -s "$pkg_res" ] || { echo "link_windows: missing HALO3_WINDOWS_RESOURCE: $pkg_res" >&2; exit 1; }
  [ -s "$build/launcher-objects.txt" ] || { echo "link_windows: missing $build/launcher-objects.txt" >&2; exit 1; }
  subsystem=windows
  out_exe=$here/Halo3.exe
  res_args=("$pkg_res")
  win_libs=(msvcrt mingwex kernel32 user32 shell32 winhttp msi bcrypt gdi32 comdlg32 ole32 advapi32)

  # Snapshot all game/runtime/feature symbols before appending launcher & embedded tool objects.
  { while IFS= read -r obj; do printf '%s\0' "$obj"; done < "$objects"; } |
    xargs -0 llvm-nm --defined-only --extern-only --format=just-symbols 2>/dev/null |
    LC_ALL=C sort -u > "$out/defined-game.txt"

  cat "$build/launcher-objects.txt" >> "$objects"

  # Verify launcher/updater/extract-odst-dlc objects never accidentally bind to Xbox shims.
  { while IFS= read -r obj; do printf '%s\0' "$obj"; done < "$build/launcher-objects.txt"; } |
    xargs -0 llvm-nm --undefined-only --format=just-symbols 2>/dev/null |
    awk 'NF == 1 && !/:$/ && !/^(updater_win_.*|port_unpack_hd_map_icons_dir_w|_Z17port_image_encode.*|___chkstk_ms|__chkstk|_fltused|z_(in|de)flate(Init2_|End)?|halo3_win_tool_main|halo3_extract_odst_dlc_main)$/' |
    LC_ALL=C sort -u > "$out/launcher-imports.txt"
  LC_ALL=C comm -12 "$out/defined-game.txt" "$out/launcher-imports.txt" > "$out/launcher-collisions.txt"
  if [ -s "$out/launcher-collisions.txt" ]; then
    echo "link_windows: unexpected launcher references to game symbols:" >&2
    cat "$out/launcher-collisions.txt" >&2
    exit 1
  fi

  if [ -n "$embed_tools" ]; then
    [ -s "$embed_tools" ] || { echo "link_windows: missing HALO3_WINDOWS_EMBED_TOOLS: $embed_tools" >&2; exit 1; }
    win_libs+=(ntdll synchronization)
    # Route every kernel32/ntdll/synchronization call from Odin directly through __imp_*
    # so it never resolves to Xbox kernel shims in halo3_runtime.
    awk '
      NR == FNR { if ($2 == "T" || $2 == "I" || $2 == "D") { if (sub(/^__imp_/, "", $3)) winapi[$3] = 1 } next }
      $1 == "U" && ($2 in winapi) { seen[$2] = 1 }
      END { for (s in seen) print s }
    ' <(llvm-nm --defined-only --extern-only "$mingw/libkernel32.a" "$mingw/libntdll.a" "$mingw/libsynchronization.a" 2>/dev/null) \
      <(llvm-nm --undefined-only "$embed_tools") | LC_ALL=C sort > "$out/odin_winapi.txt"
    : > "$out/odin_redefine.txt"
    printf '.text\n' > "$out/odin_trampolines.s"
    while IFS= read -r sym; do
      [ -n "$sym" ] || continue
      printf '%s __halo3_odin_%s\n' "$sym" "$sym" >> "$out/odin_redefine.txt"
      printf '.globl __halo3_odin_%s\n__halo3_odin_%s:\n\tjmp *__imp_%s(%%rip)\n' "$sym" "$sym" "$sym" >> "$out/odin_trampolines.s"
    done < "$out/odin_winapi.txt"
    if [ -s "$out/odin_redefine.txt" ]; then
      llvm-objcopy --redefine-syms="$out/odin_redefine.txt" "$embed_tools" "$out/shaderpack_embed.obj"
    else
      cp "$embed_tools" "$out/shaderpack_embed.obj"
    fi
    clang --target=x86_64-pc-windows-msvc -c "$out/odin_trampolines.s" -o "$out/odin_trampolines.obj"
    printf '%s\n%s\n' "$out/shaderpack_embed.obj" "$out/odin_trampolines.obj" >> "$objects"

    llvm-nm --undefined-only --format=just-symbols "$out/shaderpack_embed.obj" |
      awk 'NF == 1 && !/:$/ && !/^(__halo3_odin_.*|__chkstk|_fltused|_tls_index|port_tool_zlib_compress)$/' |
      LC_ALL=C sort -u > "$out/odin-imports.txt"
    LC_ALL=C comm -12 "$out/defined-game.txt" "$out/odin-imports.txt" > "$out/odin-collisions.txt"
    if [ -s "$out/odin-collisions.txt" ]; then
      echo "link_windows: unexpected embedded-tool references to game symbols:" >&2
      cat "$out/odin-collisions.txt" >&2
      exit 1
    fi
  fi

  # Strip DWARF debug sections from MinGW import libraries and static libwebp so the final PE
  # contains zero .debug_* sections.
  mkdir -p "$out/imports"
  for lib in "${win_libs[@]}"; do
    llvm-objcopy --strip-debug "$mingw/lib$lib.a" "$out/imports/lib$lib.a"
    extra_libs+=("$out/imports/lib$lib.a")
  done
  webp_lib=${HALO3_STATIC_WEBP_WIN64:-/opt/static-webp/win64/libwebpdecoder.a}
  if [ -f "$webp_lib" ]; then
    llvm-objcopy --strip-debug "$webp_lib" "$out/imports/libwebpdecoder.a"
    extra_libs+=("$out/imports/libwebpdecoder.a")
  fi
else
  if [ -n "${WINPROBE_RES:-}" ] && [ -f "$WINPROBE_RES" ]; then
    res_args=("$WINPROBE_RES")
  elif [ "$arch" = x86_64 ]; then
    res_args=(/manifest:embed /manifestinput:"$repo/port/packaging/halo3.manifest")
  fi
  extra_libs=("$mingw/libmsvcrt.a" "$mingw/libmingwex.a" "$mingw/libkernel32.a")
fi

# /force:multiple allows win32_windows.c / time_windows.c to override libkernel32.a import thunks.
if [ "$arch" = x86_64 ]; then
  lld-link /nologo /machine:x64 /subsystem:"$subsystem" /entry:port_entry /nodefaultlib /demangle:no \
    /force:multiple "${dbg_flags[@]}" "${lto_flags[@]}" \
    /out:"$out_exe" @"$objects" "$out/stubs.obj" "${res_args[@]}" "${nav_lib[@]}" /map:"$out/halo3.map" \
    "${extra_libs[@]}" > "$out/link.log" 2>&1 \
    || { tail -40 "$out/link.log"; exit 1; }
else
  lld-link /nologo /machine:x86 /subsystem:console /entry:port_entry /nodefaultlib /safeseh:no /demangle:no \
    /force:multiple /largeaddressaware "${dbg_flags[@]}" "${lto_flags[@]}" /out:"$out_exe" \
    @"$objects" "$out/stubs.obj" "${res_args[@]}" "${nav_lib[@]}" /map:"$out/halo3.map" \
    "${extra_libs[@]}" > "$out/link.log" 2>&1 \
    || { tail -40 "$out/link.log"; exit 1; }
fi
echo "link_windows: $out_exe ($arch, 0 fillers, 0 stubs)"
