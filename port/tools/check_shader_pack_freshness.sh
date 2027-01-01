#!/usr/bin/env bash
# Enforce the hard rule: every build, package, and test MUST use the single latest
# Performance shader pack matching the single checked-in v2 pipeline seed pair, and
# MUST NOT be older than any performance shader source.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)

# Apple Silicon is little endian. BSD od and stat lack the GNU options.
if [[ $(uname -s) == Darwin ]]; then
  read_le_words() { od -An "$@"; }
  # Test builds can have GNU coreutils ahead of the BSD tools on PATH.
  mtime() { /usr/bin/stat -f %m "$1"; }
else
  read_le_words() { od -An --endian=little "$@"; }
  mtime() { stat -c %Y "$1"; }
fi

pack=""
allow_missing=0
require_pack=0

while (( $# > 0 )); do
  case "$1" in
    --pack)
      pack=${2:?--pack requires a path}
      shift 2
      ;;
    --allow-missing)
      allow_missing=1
      shift
      ;;
    --require-pack)
      require_pack=1
      shift
      ;;
    *)
      echo "Usage: $0 [--pack PATH] [--allow-missing | --require-pack]" >&2
      exit 2
      ;;
  esac
done

# Resolve default Performance pack: current repo first, else main git worktree's tmp/work/.
if [[ -z $pack ]]; then
  pack="$root/tmp/work/performance-shaders/halo3_shaders_performance.pack"
  if [[ ! -s $pack ]] && command -v git >/dev/null 2>&1; then
    common_dir=$(git -C "$root" rev-parse --git-common-dir 2>/dev/null || true)
    if [[ -n $common_dir ]]; then
      main_root=$(cd "$root" && cd "$common_dir/.." && pwd)
      if [[ -s "$main_root/tmp/work/performance-shaders/halo3_shaders_performance.pack" ]]; then
        pack="$main_root/tmp/work/performance-shaders/halo3_shaders_performance.pack"
      fi
    fi
  fi
fi

assets="$root/port/packaging/android/assets"
macos_assets="$root/port/packaging/macos"
shopt -s nullglob
main_seeds=("$assets"/pipeline_keys.v2.*.bin)
menu_seeds=("$assets"/menu_pipeline_keys.v2.*.bin)
metal_seeds=("$macos_assets"/metal_pipeline_keys.v2.*.bin)
shopt -u nullglob

if (( ${#main_seeds[@]} != 1 )); then
  echo "ERROR: Expected EXACTLY ONE pipeline_keys.v2.<CRC>.bin in $assets, found ${#main_seeds[@]}:" >&2
  printf '  %s\n' "${main_seeds[@]}" >&2
  echo "Delete stale historical seeds so only the latest active seed remains." >&2
  exit 1
fi
if (( ${#menu_seeds[@]} != 1 )); then
  echo "ERROR: Expected EXACTLY ONE menu_pipeline_keys.v2.<CRC>.bin in $assets, found ${#menu_seeds[@]}:" >&2
  printf '  %s\n' "${menu_seeds[@]}" >&2
  echo "Delete stale historical menu seeds so only the latest active seed remains." >&2
  exit 1
fi
if (( ${#metal_seeds[@]} != 1 )); then
  echo "ERROR: Expected EXACTLY ONE metal_pipeline_keys.v2.<CRC>.bin in $macos_assets, found ${#metal_seeds[@]}:" >&2
  printf '  %s\n' "${metal_seeds[@]}" >&2
  echo "Delete stale historical Metal seeds so only the latest active seed remains." >&2
  exit 1
fi

main_seed="${main_seeds[0]}"
menu_seed="${menu_seeds[0]}"
metal_seed="${metal_seeds[0]}"
[[ -s $main_seed ]] || { echo "ERROR: Empty pipeline seed: $main_seed" >&2; exit 1; }
[[ -s $menu_seed ]] || { echo "ERROR: Empty menu pipeline seed: $menu_seed" >&2; exit 1; }
[[ -s $metal_seed ]] || { echo "ERROR: Empty Metal pipeline seed: $metal_seed" >&2; exit 1; }

main_crc=$(basename "$main_seed" | sed -E 's/^pipeline_keys\.v2\.([0-9a-fA-F]{8})\.bin$/\1/' | tr '[:upper:]' '[:lower:]')
menu_crc=$(basename "$menu_seed" | sed -E 's/^menu_pipeline_keys\.v2\.([0-9a-fA-F]{8})\.bin$/\1/' | tr '[:upper:]' '[:lower:]')
metal_crc=$(basename "$metal_seed" | sed -E 's/^metal_pipeline_keys\.v2\.([0-9a-fA-F]{8})\.bin$/\1/' | tr '[:upper:]' '[:lower:]')
if [[ ! $main_crc =~ ^[0-9a-f]{8}$ || $main_crc != "$menu_crc" ]]; then
  echo "ERROR: Seed CRC mismatch: $main_seed ($main_crc) vs $menu_seed ($menu_crc)" >&2
  exit 1
fi
if [[ $metal_crc != "$main_crc" ]]; then
  echo "ERROR: Metal seed CRC mismatch: $metal_seed ($metal_crc) vs $main_seed ($main_crc)" >&2
  exit 1
fi

# Verify internal s_xe_key_file_header.pack CRC (offset 12, 4-byte LE) matches filename CRC.
for sf in "$main_seed" "$menu_seed" "$metal_seed"; do
  hdr_crc=$(read_le_words -tx4 -j12 -N4 "$sf" | tr -d ' \n')
  if [[ $hdr_crc != "$main_crc" ]]; then
    echo "ERROR: Seed internal header CRC ($hdr_crc) does not match filename CRC ($main_crc): $sf" >&2
    exit 1
  fi
done

if [[ ! -s $pack ]]; then
  if (( allow_missing && ! require_pack )); then
    echo "shader-pack-freshness: seed=$main_crc OK (pack absent, --allow-missing)"
    exit 0
  fi
  echo "ERROR: Performance shader pack missing or empty: $pack" >&2
  exit 1
fi

# Validate v2 pack header + exact CRC match against the single active seed.
read -r magic format header_size file_size < <(read_le_words -tu4 -N16 "$pack")
pack_crc=$(read_le_words -tx4 -j60 -N4 "$pack" | tr -d ' \n')
actual_size=$(wc -c < "$pack" | tr -d ' ')
if [[ $magic != $((0x50533348)) || $format != 2 || $header_size != 96 || $file_size != "$actual_size" ]]; then
  echo "ERROR: Invalid v2 Performance shader pack: $pack (magic=$magic fmt=$format hdr=$header_size size=$file_size/$actual_size)" >&2
  exit 1
fi
if [[ $pack_crc != "$main_crc" ]]; then
  echo "ERROR: STALE OR MISMATCHED PERFORMANCE SHADER PACK!" >&2
  echo "  Pack : $pack (CRC $pack_crc, $actual_size bytes)" >&2
  echo "  Seed : $main_seed (expected CRC $main_crc)" >&2
  echo "Refusing to proceed. Always use the latest built tmp/work/performance-shaders/halo3_shaders_performance.pack." >&2
  exit 1
fi

# Verify the pack is not older than performance shader sources (committed OR dirty local edits).
pack_mtime=$(mtime "$pack")
if command -v git >/dev/null 2>&1 && git -C "$root" rev-parse --git-dir >/dev/null 2>&1; then
  last_shader_commit_ts=$(git -C "$root" log -1 --format=%ct -- 'port/shaders/performance/' ':!port/shaders/performance/*.md' 2>/dev/null || echo 0)
  if [[ -n $last_shader_commit_ts && $last_shader_commit_ts =~ ^[0-9]+$ ]] && (( pack_mtime < last_shader_commit_ts )); then
    echo "ERROR: STALE PERFORMANCE SHADER PACK (older than latest commit touching port/shaders/performance/)!" >&2
    echo "  Pack mtime   : $pack_mtime ($pack)" >&2
    echo "  Shader commit: $last_shader_commit_ts" >&2
    echo "Rebuild tmp/work/performance-shaders/halo3_shaders_performance.pack and regenerate its v2 pipeline seeds." >&2
    exit 1
  fi
  while IFS= read -r dirty; do
    [[ -n $dirty && -f "$root/$dirty" ]] || continue
    [[ $dirty == *.md ]] && continue
    f_mtime=$(mtime "$root/$dirty")
    if (( pack_mtime < f_mtime )); then
      echo "ERROR: STALE PERFORMANCE SHADER PACK (unrebuilt local shader edit: $dirty)!" >&2
      echo "  Pack mtime: $pack_mtime ($pack)" >&2
      echo "  File mtime: $f_mtime ($root/$dirty)" >&2
      echo "Rebuild tmp/work/performance-shaders/halo3_shaders_performance.pack and regenerate its v2 pipeline seeds." >&2
      exit 1
    fi
  done < <(git -C "$root" status --porcelain -- port/shaders/performance/ | awk '{print $NF}')
fi

echo "shader-pack-freshness: OK (pack=$pack crc=$pack_crc size=$actual_size)"
