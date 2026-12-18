# framepacer

A Vulkan layer that holds frames back in `vkQueuePresentKHR` so they reach the
screen at an even rate. Works for native Vulkan games and for DirectX games
under Proton (DXVK / vkd3d-proton translate to Vulkan). Written in Zig 0.17,
no libc dependency.

## Build & install (Linux)

    zig build test
    zig build -Drelease --prefix ~/.local

This installs `~/.local/lib/libframepacer.so` and the implicit-layer manifest
`~/.local/share/vulkan/implicit_layer.d/framepacer.json`. The layer stays
inactive unless `ENABLE_FRAMEPACER=1` is set.

## Use

Steam launch options:

    ENABLE_FRAMEPACER=1 FRAMEPACER_FPS=60 %command%

| Variable | Meaning |
|---|---|
| `ENABLE_FRAMEPACER=1` | load the layer |
| `FRAMEPACER_FPS` | target rate, e.g. `60`, `59.94`; `0`/unset = pass-through |
| `FRAMEPACER_SPIN_US` | busy-wait before each deadline (default 500) |
| `FRAMEPACER_LOG=1` | print avg fps / worst frame time to stderr every 5 s |
| `DISABLE_FRAMEPACER=1` | force the layer off |

Under Proton, add `PROTON_LOG=1` and look for `framepacer` in `~/steam-<appid>.log`.

## Uninstall

    rm ~/.local/lib/libframepacer.so ~/.local/share/vulkan/implicit_layer.d/framepacer.json
