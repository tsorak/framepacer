# framepacer

Holds frames back at the present call so they reach the screen at an even rate.
Written in Zig 0.17, no libc dependency.

| Platform | How it hooks in | Covers |
|---|---|---|
| Linux | Vulkan implicit layer (`vkQueuePresentKHR`) | native Vulkan games, and D3D games under Proton (DXVK / vkd3d-proton) |
| Windows | proxy `dxgi.dll` next to the game's .exe (`IDXGISwapChain::Present` / `Present1`) | D3D10, D3D11 and D3D12 games, x86_64 |

Not covered yet: OpenGL, D3D9, native Vulkan on Windows, 32-bit Windows games.

## Linux

    zig build test
    zig build -Drelease --prefix ~/.local

This installs `~/.local/lib/libframepacer.so` and the manifest
`~/.local/share/vulkan/implicit_layer.d/framepacer.json`. The layer stays
inactive unless `ENABLE_FRAMEPACER=1` is set. Steam launch options:

    ENABLE_FRAMEPACER=1 FRAMEPACER_FPS=60 %command%

Under Proton, add `PROTON_LOG=1` and look for `framepacer` in `~/steam-<appid>.log`.

Uninstall:

    rm ~/.local/lib/libframepacer.so ~/.local/share/vulkan/implicit_layer.d/framepacer.json

## Windows

Cross-compile from Linux (or build on Windows the same way):

    zig build -Drelease -Dtarget=x86_64-windows-gnu

Copy `zig-out/bin/dxgi.dll` and `zig-out/bin/framepacer.ini` into the folder
that holds the game's .exe, and set `fps` in the ini. Delete `dxgi.dll` to
uninstall.

Steam's `VAR=1 %command%` syntax is Linux-only, so on Windows settings come
from `framepacer.ini`; `FRAMEPACER_*` environment variables override it.

Caveats: games with kernel anti-cheat may refuse to start or flag a foreign
`dxgi.dll`. It cannot be combined with another tool that also ships a
`dxgi.dll` (e.g. ReShade in DXGI mode).

`zig build dxgitest -Drelease -Dtarget=x86_64-windows-gnu` builds a small D3D11
program that presents uncapped and prints the frame rate, for checking the proxy.

## Prebuilt packages

GitHub releases carry `framepacer-<version>-linux-x86_64.tar.gz` and
`framepacer-<version>-windows-x86_64.zip`. Install the Linux package into `~/.local`:

    tar -xzf framepacer-*-linux-x86_64.tar.gz -C ~/.local --strip-components=1 --wildcards '*/lib/*' '*/share/*'

For Windows, unzip and copy `dxgi.dll` and `framepacer.ini` next to the game's .exe.

## CI and releases

`.github/workflows/build.yml` runs the tests on Linux and Windows for every push
and pull request, then builds both packages with `scripts/package.sh` and uploads
them as workflow artifacts. Pushing a `vX.Y.Z` tag that matches `.version` in
`build.zig.zon` also publishes them as a GitHub release; tags with a suffix
(`v1.2.0-rc.1`) become pre-releases. In Claude Code, `/release [patch|minor|major|X.Y.Z]`
walks through bumping, tagging and pushing.

## Settings

| Environment variable | ini key | Meaning |
|---|---|---|
| `ENABLE_FRAMEPACER=1` | – | load the Linux layer |
| `DISABLE_FRAMEPACER=1` | – | force the Linux layer off |
| `FRAMEPACER_FPS` | `fps` | target rate, e.g. `60`, `59.94`; `0`/unset = pass-through |
| `FRAMEPACER_SPIN_US` | `spin_us` | busy-wait before each deadline (default 500) |
| `FRAMEPACER_LOG` | `log` | log avg fps / worst frame every 5 s: stderr on Linux, `framepacer.log` next to the DLL on Windows |
