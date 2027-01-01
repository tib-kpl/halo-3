#!/usr/bin/env bash
# Local-only preview, Developer ID signing, and explicit submission to Apple.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)

fail() { echo "$*" >&2; exit 1; }
usage() {
  cat <<EOF
Usage: $0 preview|sign|notarize BUILD_DIR [OUTPUT_DIR]
  preview    Create an ad hoc, hardened archive for local testing.
  sign       Set HALO3_MACOS_IDENTITY to a Developer ID Application identity.
  notarize   Submit the signed ZIP to Apple using HALO3_NOTARY_PROFILE,
             then staple the app and produce a new ZIP.
OUTPUT_DIR defaults to BUILD_DIR/dist.
EOF
}
case ${1:-} in
  --help|-h) usage; exit 0 ;;
  preview|sign|notarize) mode=$1 ;;
  *) usage >&2; exit 2 ;;
esac
if (( $# < 2 || $# > 3 )); then usage >&2; exit 2; fi
[[ $(uname -s) == Darwin ]] || fail "Run this script on macOS."
build=$(cd "$2" && pwd)
out=${3:-"$build/dist"}
prefix=Halo3-macOS-arm64
case $mode in
  preview) name=$prefix-preview.zip ;;
  sign)
    [[ -n ${HALO3_MACOS_IDENTITY:-} ]] || fail "Set HALO3_MACOS_IDENTITY to a Developer ID Application identity."
    name=$prefix-signed.zip ;;
  notarize)
    [[ -n ${HALO3_NOTARY_PROFILE:-} ]] || fail "Set HALO3_NOTARY_PROFILE to a notarytool Keychain profile."
    name=$prefix-notarized.zip ;;
esac

# Build into a fresh directory so local settings, maps and old resources from
# a developer's working app cannot end up in the distribution.
mkdir -p "$out"
out=$(cd "$out" && pwd)
stage=$(mktemp -d "$out/.macos.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Halo 3.app"

verify_app() {
  local bundle=$1 item details team='' item_team
  codesign --verify --deep --strict "$bundle"
  for item in LICENSE COPYING.LESSER SPIRV-Cross-LICENSE.txt Recast-LICENSE.txt OpenSSL-LICENSE.txt; do
    [[ -s "$bundle/Contents/Resources/Licenses/$item" ]] || fail "Missing license $item"
  done
  if LC_ALL=C grep -aq HALO3_IPC_SOCK "$bundle/Contents/MacOS/halo3"; then
    fail "Test probe cannot be distributed"
  fi
  for item in "$bundle" "$bundle/Contents/Helpers/xiso" "$bundle/Contents/Helpers/extract-odst-dlc"; do
    details=$(codesign --display --verbose=4 "$item" 2>&1)
    grep -q 'flags=.*runtime' <<< "$details" || fail "Missing hardened runtime for $item"
    if [[ $mode != preview ]]; then
      codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$item"
      grep -q '^Authority=Developer ID Application:' <<< "$details" || fail "Expected Developer ID Application for $item"
      grep -q '^Timestamp=' <<< "$details" || fail "Missing secure timestamp for $item"
      item_team=$(sed -n 's/^TeamIdentifier=//p' <<< "$details")
      [[ -n $item_team && ${team:-$item_team} == "$item_team" ]] || fail "Mismatched signing team for $item"
      team=$item_team
    fi
  done
}

if [[ $mode == notarize ]]; then
  # Do not rebuild or re-sign between reviewing the signed archive and submitting it.
  signed=$prefix-signed.zip
  cp "$out/$signed" "$stage/$signed"
  [[ $(cd "$stage" && shasum -a 256 "$signed") == "$(cat "$out/$signed.sha256")" ]] || fail "Signed archive checksum mismatch."
  ditto -x -k "$stage/$signed" "$stage"
  verify_app "$app"
  pack="$root/tmp/work/performance-shaders/halo3_shaders_performance.pack"
  bash "$root/port/tools/check_shader_pack_freshness.sh" --require-pack --pack "$pack"
  cmp -s "$pack" "$app/Contents/Resources/${pack##*/}" || fail "Re-sign with the current Performance pack."
  result=$prefix-notary.json
  rc=0
  xcrun notarytool submit "$stage/$signed" --keychain-profile "$HALO3_NOTARY_PROFILE" --wait --output-format json > "$stage/$result" || rc=$?
  mv -f "$stage/$result" "$out/$result"
  if (( rc != 0 )) || [[ $(plutil -extract status raw "$out/$result") != Accepted ]]; then
    fail "Notarization failed. See $out/$result and the notarytool log for the submission ID."
  fi
  xcrun stapler staple "$app"
else
  for setting in CMAKE_BUILD_TYPE:STRING=Release HALO3_DEV_MODE:BOOL=OFF HALO3_METAL_STRESS:BOOL=OFF; do
    grep -Fxq "$setting" "$build/CMakeCache.txt" || fail "Distribution build requires $setting"
  done
  minimum=$(plutil -extract LSMinimumSystemVersion raw "$here/Info.plist")
  for tool in halo3 xiso extract-odst-dlc; do
    xcrun lipo -verify_arch arm64 "$build/$tool" || fail "Missing arm64 executable $build/$tool"
    target=$(otool -arch arm64 -l "$build/$tool" | awk '$1 == "minos" {print $2}')
    [[ $target == "$minimum" ]] || fail "Expected $tool to target macOS $minimum, found $target."
    # The bundle does not ship external dylibs. A Homebrew path would work
    # locally and fail on the player's machine.
    otool -arch arm64 -L "$build/$tool" | awk '
      NR > 1 && $1 !~ /^\/(usr\/lib|System\/Library)\// {print; exit 1}
    ' || fail "Unexpected dynamic dependency in $tool."
  done
  if [[ $mode == sign ]]; then
    bash "$here/package.sh" --developer-id "$build" "$app"
  else
    bash "$here/package.sh" --preview "$build" "$app"
  fi
fi

if [[ $mode == preview ]]; then
  mkdir "$stage/preview"
  mv "$app" "$stage/preview/"
  cat > "$stage/preview/Install.txt" <<'EOF'
Halo 3 for Apple silicon

1. Unzip the download, move Halo 3.app to Applications and open it.
2. Choose your Halo 3 ISO or extracted game folder. You can also add
   Halo 3 ODST Disc 2 for the extra multiplayer maps.
3. To reopen setup later, hold Shift while launching Halo 3.

This build is locally signed. If macOS can't verify the developer, proceed
only if you trust the download. After opening the app once, go to System
Settings → Privacy & Security → Open Anyway for a one-time approval.
Never override a warning about damage or malware.

https://support.apple.com/en-us/102445
EOF
  ditto -c -k --sequesterRsrc "$stage/preview" "$stage/$name"
else
  ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$name"
fi
ditto -x -k "$stage/$name" "$stage/check"
verify_app "$stage/check/Halo 3.app"
if [[ $mode == notarize ]]; then
  xcrun stapler validate "$stage/check/Halo 3.app"
  spctl --assess --type execute --verbose "$stage/check/Halo 3.app"
fi
(cd "$stage" && shasum -a 256 "$name" > "$name.sha256")
mv -f "$stage/$name" "$stage/$name.sha256" "$out/"
echo "$out/$name"
