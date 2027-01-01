#!/usr/bin/env bash
set -euo pipefail
config=$1 cxx=$2 source=$3 output=$4
# The plugin executes inside the build host's Clang.
# On Darwin resolve LLVM via the loading compiler. Linking LLVM's static
# archives again registers duplicate command-line options inside Clang.
if [[ $(uname -s) == Darwin ]]; then
  "$cxx" -bundle -undefined dynamic_lookup $("$config" --cxxflags) "$source" -o "$output"
else
  "$cxx" -shared -fPIC $("$config" --cxxflags) "$source" -o "$output" \
    $("$config" --ldflags --libs core passes --system-libs)
fi
