#!/usr/bin/env bash
# Build the two Live HTTPS libraries locally, without installing into macOS.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
if [[ $# != 1 || $(uname -s) != Darwin ]]; then
  echo "Usage on macOS: $0 /path/to/openssl-3.5.10.tar.gz" >&2
  exit 2
fi
digest=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
[[ $(shasum -a 256 < "$1") == "$digest  -" ]] || { echo "Expected the OpenSSL 3.5.10 release archive" >&2; exit 1; }
dest="$root/build-pc/deps/openssl-macos"
mkdir -p "$dest"
work=$(mktemp -d "$dest/build.XXXXXX")
trap 'rm -rf "$work"' EXIT
tar -xzf "$1" -C "$work" --strip-components=1
cd "$work"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export MACOSX_DEPLOYMENT_TARGET=13.0
export CC=/usr/bin/clang
# Use the system CA file. All required providers are built in.
./Configure darwin64-arm64-cc no-shared no-tests no-module no-dso no-engine no-legacy \
  no-autoload-config no-filenames --prefix=/usr --openssldir=/etc/ssl --libdir=lib \
  -mmacosx-version-min=13.0
make -j"$(sysctl -n hw.ncpu)" build_libs
install -m644 libssl.a libcrypto.a "$dest/"
install -m644 LICENSE.txt "$dest/LICENSE.txt"
echo "Built macOS OpenSSL libraries in $dest"
