#!/usr/bin/env bash
# Assemble the Mac app. Only the explicit Developer ID mode uses the signing key.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
signing=(--sign - --timestamp=none)
case ${1:-} in
  --preview) signing+=(--options runtime); shift ;;
  --developer-id)
    identity=${HALO3_MACOS_IDENTITY:-}
    if [[ $identity != "Developer ID Application: "?* && ! $identity =~ ^[[:xdigit:]]{40}$ ]]; then
      echo "Set HALO3_MACOS_IDENTITY to a Developer ID Application identity or its SHA-1 fingerprint." >&2
      exit 2
    fi
    signing=(--sign "$identity" --options runtime --timestamp)
    shift ;;
esac
if (( $# < 1 || $# > 2 )); then
  echo "Usage: $0 [--preview|--developer-id] BUILD_DIR [DEST.app]" >&2
  exit 2
fi
build=$(cd "$1" && pwd)
app=${2:-"$build/Halo 3.app"}
pack="$root/tmp/work/performance-shaders/halo3_shaders_performance.pack"
bash "$root/port/tools/check_shader_pack_freshness.sh" --require-pack --pack "$pack"
helpers=(xiso extract-odst-dlc)
for binary in halo3 "${helpers[@]}"; do
  [[ -s "$build/$binary" ]] || { echo "Missing $build/$binary" >&2; exit 1; }
done

version=${HALO3_VERSION:-}
if [[ -z $version && -s $root/VERSION ]]; then version=$(tr -d '\r\n' < "$root/VERSION"); fi
if [[ -z $version ]]; then
  version=$(awk -F'"' '/^#define PORT_RELEASE_VERSION / {print $2; exit}' "$root/port/sdk/include/port_release_notes.h")
fi
# CFBundleShortVersionString takes three numeric components, even for a prerelease.
if [[ ! $version =~ ^v?([0-9]+\.[0-9]+\.[0-9]+)(\.[0-9]+)?(-[A-Za-z0-9.-]+)?$ ]]; then
  echo "Invalid HALO3_VERSION. Expected vMAJOR.MINOR.PATCH with an optional suffix." >&2
  exit 1
fi
version=${BASH_REMATCH[1]}
number=${HALO3_MACOS_BUILD_NUMBER:-$(git -C "$root" rev-list --count HEAD 2>/dev/null || echo 1)}
[[ $number =~ ^[1-9][0-9]*$ ]] || { echo "Expected a positive HALO3_MACOS_BUILD_NUMBER." >&2; exit 1; }
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
install -m755 "$build/halo3" "$app/Contents/MacOS/halo3"
for helper in "${helpers[@]}"; do
  install -m755 "$build/$helper" "$app/Contents/Helpers/$helper"
done
licenses="$app/Contents/Resources/Licenses"
mkdir -p "$licenses"
install -m644 "$root/LICENSE" "$root/COPYING.LESSER" "$build/SPIRV-Cross-LICENSE.txt" "$licenses/"
install -m644 "$root/third_party/recastnavigation/License.txt" "$licenses/Recast-LICENSE.txt"
install -m644 "$root/build-pc/deps/openssl-macos/LICENSE.txt" "$licenses/OpenSSL-LICENSE.txt"
install -m644 "$pack" "$app/Contents/Resources/halo3_shaders_performance.pack"
# The freshness check requires exactly one matching pair. Keep it beside the
# pack so the shared pipeline loader can find it regardless of the working dir.
assets="$root/port/packaging/android/assets"
rm -f "$app/Contents/Resources/"{metal_,menu_,}pipeline_keys.v2.*.bin
install -m644 "$assets/"{menu_,}pipeline_keys.v2.*.bin "$app/Contents/Resources/"
# A new pack can run before any Metal-specific training. Never use another CRC.
gameplay=("$assets"/pipeline_keys.v2.*.bin)
extra="$here/metal_${gameplay[0]##*/}"
if [[ -s "$extra" ]]; then
  install -m644 "$extra" "$app/Contents/Resources/"
fi
install -m644 "$root/port/sdk/d3d/metal_rect.metal" "$app/Contents/Resources/metal_rect.metal"
sed -e "s/@VERSION@/$version/g" -e "s/@BUILD_NUMBER@/$number/g" "$here/Info.plist" > "$app/Contents/Info.plist"

# Use the same optional artwork directory as the other desktop packages.
# The game reads JPEG and PNG directly. Convert an existing WebP bundle once
# on the build Mac so the player needs no decoder or first-run cache.
icons_src=${HALO3_HD_MAP_ICONS_DIR-"$root/play/userdata/hd_map_icons"}
icons_dst="$app/Contents/Resources/hd_map_icons"
icons_count=0
if [[ -n ${HALO3_HD_MAP_ICONS_DIR:-} && ! -d "$icons_src" ]]; then
  echo "HD map icon directory not found: $icons_src" >&2
  exit 1
fi
if [[ -d "$icons_src" && "$icons_src" -ef "$icons_dst" ]]; then
  echo "Choose an HD map icon source outside the output bundle." >&2
  exit 1
fi
rm -f "$icons_dst"/*.jpg "$icons_dst"/*.png
if [[ -d "$icons_src" ]]; then
  for file in "$icons_src"/*; do
    [[ -f "$file" ]] || continue
    name=$(basename "$file" | LC_ALL=C tr '[:upper:]' '[:lower:]')
    [[ $name =~ ^[a-z0-9_-]{1,114}\.(jpg|jpeg|png|webp)$ ]] || continue
    mkdir -p "$icons_dst"
    dest="$icons_dst/${name%.*}.jpg"
    if [[ $name == *.png ]]; then dest="$icons_dst/$name"; fi
    if [[ -e "$dest" ]]; then
      echo "Duplicate HD map icon: $name" >&2
      exit 1
    fi
    if [[ $name == *.webp ]]; then
      sips -s format jpeg -s formatOptions 94 "$file" --out "$dest" >/dev/null
    else
      install -m644 "$file" "$dest"
    fi
    [[ -s "$dest" ]] || { echo "Empty HD map icon: $file" >&2; exit 1; }
    icons_count=$((icons_count + 1))
  done
fi
if (( icons_count == 0 )) && [[ -n ${HALO3_HD_MAP_ICONS_DIR:-} ]]; then
  echo "No HD map icons found in $icons_src" >&2
  exit 1
fi
echo "Bundled $icons_count HD map icons."

nav_dir=${HALO3_NAVMESH_DIR-"$root/tmp/mp_bots/navmeshes"}
nav_count=0
if [[ -n $nav_dir && -d $nav_dir ]]; then
  mkdir -p "$app/Contents/Resources/navmeshes"
  for nav in "$nav_dir"/*.nav; do
    [[ -f $nav ]] || continue
    install -m644 "$nav" "$app/Contents/Resources/navmeshes/"
    nav_count=$((nav_count + 1))
  done
fi
if (( nav_count == 0 )) && [[ -n ${HALO3_NAVMESH_DIR:-} ]]; then
  echo "Requested bot navmeshes (*.nav) are missing in: $nav_dir" >&2
  exit 1
fi
if [[ $(uname -s) == Darwin ]]; then
  icon="$here/../halo3.svg"
  iconset="$build/Halo3.iconset"
  icns="$app/Contents/Resources/Halo3.icns"
  if [[ ! -s $icns || $icon -nt $icns || $0 -nt $icns ]]; then
    mkdir -p "$iconset"
    for size in 16 32 128 256 512; do
      for scale in 1 2; do
        pixels=$((size * scale))
        suffix=""
        if [[ $scale == 2 ]]; then suffix="@2x"; fi
        sips -s format png -z "$pixels" "$pixels" "$icon" \
          --out "$iconset/icon_${size}x${size}$suffix.png" >/dev/null
      done
    done
    iconutil -c icns "$iconset" -o "$icns"
  fi
  plutil -lint "$app/Contents/Info.plist" >/dev/null
  # Sign nested command-line tools before sealing the outer bundle.
  identifier=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
  for helper in "${helpers[@]}"; do
    codesign --force "${signing[@]}" --identifier "$identifier.$helper" "$app/Contents/Helpers/$helper"
  done
  codesign --force "${signing[@]}" "$app"
  codesign --verify --strict --deep "$app"
fi
echo "$app"
