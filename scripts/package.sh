#!/usr/bin/env bash
# Builds release packages for Linux and Windows into dist/.
# Usage: scripts/package.sh <version>    e.g. scripts/package.sh 0.2.0
set -euo pipefail

version="${1:?usage: scripts/package.sh <version>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

out=dist
build=zig-out/package
rm -rf "$out" "$build"
mkdir -p "$out"

# Explicit targets: baseline CPU features, not the build machine's.
zig build -Drelease -Dtarget=x86_64-linux --prefix "$build/linux"
zig build -Drelease -Dtarget=x86_64-windows-gnu --prefix "$build/windows"

# Linux: same layout as an install prefix, so it can be unpacked into ~/.local.
linux="framepacer-$version-linux-x86_64"
mkdir -p "$out/$linux/lib" "$out/$linux/share/vulkan/implicit_layer.d"
cp "$build/linux/lib/libframepacer.so" "$out/$linux/lib/"
cp "$build/linux/share/vulkan/implicit_layer.d/framepacer.json" "$out/$linux/share/vulkan/implicit_layer.d/"
cp README.md "$out/$linux/"
tar -C "$out" -czf "$out/$linux.tar.gz" "$linux"

# Windows: the files that go next to the game's .exe.
windows="framepacer-$version-windows-x86_64"
mkdir -p "$out/$windows"
cp "$build/windows/bin/dxgi.dll" "$build/windows/bin/framepacer.ini" README.md "$out/$windows/"
(cd "$out" && zip -qr "$windows.zip" "$windows")

rm -rf "${out:?}/${linux:?}" "${out:?}/${windows:?}" "${build:?}"
(cd "$out" && sha256sum -- *.tar.gz *.zip > SHA256SUMS)
ls -l "$out"
