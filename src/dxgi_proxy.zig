//! Windows: a proxy dxgi.dll. Placed next to a game's .exe, it is loaded instead
//! of the system DXGI, forwards every export to the real one, and patches the
//! swap chain's Present / Present1 so frames leave at an even rate.
//! Covers D3D10, D3D11 and D3D12 games (all present through DXGI).

const std = @import("std");
const w32 = @import("w32.zig");
const config = @import("config.zig");
const pacer = @import("pacer.zig");
const log = @import("log.zig");

comptime {
    _ = @import("pacer.zig");
    _ = @import("config.zig");
}

const HRESULT = w32.HRESULT;
const GUID = w32.GUID;
const WINAPI = w32.WINAPI;

// ---------------------------------------------------------------- real dxgi.dll

/// Exports of the system dxgi.dll that we pass straight through.
const forwarded = [_][:0]const u8{
    "ApplyCompatResolutionQuirking",
    "CompatString",
    "CompatValue",
    "DXGID3D10CreateDevice",
    "DXGID3D10CreateLayeredDevice",
    "DXGID3D10ETWRundown",
    "DXGID3D10GetLayeredDeviceSize",
    "DXGID3D10RegisterLayers",
    "DXGIDeclareAdapterRemovalSupport",
    "DXGIDisableVBlankVirtualization",
    "DXGIDumpJournal",
    "DXGIGetDebugInterface1",
    "DXGIReportAdapterConfiguration",
    "PIXBeginCapture",
    "PIXEndCapture",
    "PIXGetCaptureState",
    "SetAppCompatStringPointer",
    "UpdateHMDEmulationStatus",
};

var real_dxgi: std.atomic.Value(?w32.HMODULE) = .init(null);

fn realModule() ?w32.HMODULE {
    if (real_dxgi.load(.acquire)) |m| return m;
    var buf: [600]u16 = undefined;
    const n = w32.GetSystemDirectoryW(&buf, 512);
    if (n == 0 or n > 512) return null;
    const path = w32.joinPath(&buf, n, "\\dxgi.dll") orelse return null;
    const m = w32.LoadLibraryW(path.ptr) orelse return null;
    real_dxgi.store(m, .release); // a racing second load only bumps the refcount
    return m;
}

fn realProc(name: [*:0]const u8) ?*const anyopaque {
    return w32.GetProcAddress(realModule() orelse return null, name);
}

fn notImplemented() callconv(WINAPI) HRESULT {
    return w32.E_NOTIMPL;
}

/// Called by the forwarding stubs: address of the real export, resolved on first use.
fn resolveForward(index: u32) callconv(WINAPI) usize {
    const S = struct {
        var cache: [forwarded.len]std.atomic.Value(usize) = @splat(.init(0));
    };
    if (S.cache[index].load(.acquire) != 0) return S.cache[index].load(.acquire);
    const addr = @intFromPtr(realProc(forwarded[index].ptr) orelse @as(*const anyopaque, @ptrCast(&notImplemented)));
    S.cache[index].store(addr, .release);
    return addr;
}

/// A stub with an unknown signature: it saves the argument registers, asks
/// resolveForward for the target and tail-jumps to it with the arguments intact.
fn ForwardStub(comptime index: u32) type {
    return struct {
        fn stub() callconv(.naked) noreturn {
            // Entry rsp is 8 mod 16. 4 pushes + 0x68 leaves it 16-aligned with
            // 32 bytes of shadow space below the saved xmm0-3.
            asm volatile (
                \\ pushq %%rcx
                \\ pushq %%rdx
                \\ pushq %%r8
                \\ pushq %%r9
                \\ subq $0x68, %%rsp
                \\ movdqu %%xmm0, 0x20(%%rsp)
                \\ movdqu %%xmm1, 0x30(%%rsp)
                \\ movdqu %%xmm2, 0x40(%%rsp)
                \\ movdqu %%xmm3, 0x50(%%rsp)
                \\ movl %[index], %%ecx
                \\ callq %[resolve:P]
                \\ movdqu 0x20(%%rsp), %%xmm0
                \\ movdqu 0x30(%%rsp), %%xmm1
                \\ movdqu 0x40(%%rsp), %%xmm2
                \\ movdqu 0x50(%%rsp), %%xmm3
                \\ addq $0x68, %%rsp
                \\ popq %%r9
                \\ popq %%r8
                \\ popq %%rdx
                \\ popq %%rcx
                \\ jmpq *%%rax
                :
                : [index] "i" (index),
                  [resolve] "X" (&resolveForward),
            );
        }
    };
}

comptime {
    for (forwarded, 0..) |name, i| @export(&ForwardStub(i).stub, .{ .name = name });
}

// ---------------------------------------------------------------- exported factory creation

const CreateFactoryFn = *const fn (*const GUID, *?*anyopaque) callconv(WINAPI) HRESULT;
const CreateFactory2Fn = *const fn (u32, *const GUID, *?*anyopaque) callconv(WINAPI) HRESULT;

fn CreateDXGIFactory(riid: *const GUID, ppFactory: *?*anyopaque) callconv(WINAPI) HRESULT {
    const f: CreateFactoryFn = @ptrCast(realProc("CreateDXGIFactory") orelse return w32.E_FAIL);
    return afterFactory(f(riid, ppFactory), ppFactory);
}

fn CreateDXGIFactory1(riid: *const GUID, ppFactory: *?*anyopaque) callconv(WINAPI) HRESULT {
    const f: CreateFactoryFn = @ptrCast(realProc("CreateDXGIFactory1") orelse return w32.E_FAIL);
    return afterFactory(f(riid, ppFactory), ppFactory);
}

fn CreateDXGIFactory2(flags: u32, riid: *const GUID, ppFactory: *?*anyopaque) callconv(WINAPI) HRESULT {
    const f: CreateFactory2Fn = @ptrCast(realProc("CreateDXGIFactory2") orelse return w32.E_FAIL);
    return afterFactory(f(flags, riid, ppFactory), ppFactory);
}

comptime {
    @export(&CreateDXGIFactory, .{ .name = "CreateDXGIFactory" });
    @export(&CreateDXGIFactory1, .{ .name = "CreateDXGIFactory1" });
    @export(&CreateDXGIFactory2, .{ .name = "CreateDXGIFactory2" });
}

fn afterFactory(hr: HRESULT, pp: *?*anyopaque) HRESULT {
    if (hr >= 0) if (pp.*) |factory| {
        ensureInit();
        hookFactory(factory);
    };
    return hr;
}

// ---------------------------------------------------------------- COM vtable patching

const IID_IDXGIFactory2: GUID = .{ .data1 = 0x50c83a1c, .data2 = 0xe072, .data3 = 0x4c48, .data4 = .{ 0x87, 0xb0, 0x36, 0x30, 0xfa, 0x36, 0xa6, 0xd0 } };
const IID_IDXGISwapChain1: GUID = .{ .data1 = 0x790a45f7, .data2 = 0x0d42, .data3 = 0x4876, .data4 = .{ 0x98, 0x3a, 0x0a, 0x55, 0xcf, 0xe6, 0xf4, 0xaa } };

// Vtable slots (IUnknown 0-2, IDXGIObject 3-6, then the interface's own methods).
const slot_QueryInterface = 0;
const slot_Release = 2;
const slot_Factory_CreateSwapChain = 10;
const slot_Factory2_CreateSwapChainForHwnd = 15;
const slot_Factory2_CreateSwapChainForCoreWindow = 16;
const slot_Factory2_CreateSwapChainForComposition = 24;
const slot_SwapChain_Present = 8;
const slot_SwapChain1_Present1 = 22;

const DXGI_PRESENT_TEST: u32 = 0x1;

fn vtable(obj: *anyopaque) [*]usize {
    const p: *const [*]usize = @ptrCast(@alignCast(obj));
    return p.*;
}

fn queryInterface(obj: *anyopaque, iid: *const GUID) ?*anyopaque {
    const QI = *const fn (*anyopaque, *const GUID, *?*anyopaque) callconv(WINAPI) HRESULT;
    const qi: QI = @ptrFromInt(vtable(obj)[slot_QueryInterface]);
    var out: ?*anyopaque = null;
    return if (qi(obj, iid, &out) >= 0) out else null;
}

fn release(obj: *anyopaque) void {
    const Rel = *const fn (*anyopaque) callconv(WINAPI) u32;
    const rel: Rel = @ptrFromInt(vtable(obj)[slot_Release]);
    _ = rel(obj);
}

const Hook = struct { vtbl: usize, slot: u32, orig: usize };
var hooks: [64]Hook = undefined;
var hook_count: usize = 0;
var hook_lock: std.atomic.Value(bool) = .init(false);

fn lock() void {
    while (hook_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn unlock() void {
    hook_lock.store(false, .release);
}

/// Replaces `slot` in obj's vtable with `hook`, remembering the original.
/// Vtables are shared by every object of a class, so this happens once per class.
fn patch(obj: *anyopaque, slot: u32, hook: *const anyopaque) void {
    const vt = vtable(obj);
    lock();
    defer unlock();
    if (vt[slot] == @intFromPtr(hook)) return;
    for (hooks[0..hook_count]) |h| if (h.vtbl == @intFromPtr(vt) and h.slot == slot) return;
    if (hook_count == hooks.len) return;

    var old: u32 = 0;
    if (w32.VirtualProtect(@ptrCast(&vt[slot]), @sizeOf(usize), w32.PAGE_READWRITE, &old) == 0) {
        log.print("could not unprotect vtable slot {d}", .{slot});
        return;
    }
    hooks[hook_count] = .{ .vtbl = @intFromPtr(vt), .slot = slot, .orig = vt[slot] };
    hook_count += 1;
    @atomicStore(usize, &vt[slot], @intFromPtr(hook), .seq_cst);
    _ = w32.VirtualProtect(@ptrCast(&vt[slot]), @sizeOf(usize), old, &old);
}

fn original(comptime F: type, obj: *anyopaque, slot: u32) ?F {
    const vt = @intFromPtr(vtable(obj));
    lock();
    defer unlock();
    for (hooks[0..hook_count]) |h| if (h.vtbl == vt and h.slot == slot) return @ptrFromInt(h.orig);
    return null;
}

fn hookFactory(factory: *anyopaque) void {
    patch(factory, slot_Factory_CreateSwapChain, &createSwapChain);
    if (queryInterface(factory, &IID_IDXGIFactory2)) |f2| {
        patch(f2, slot_Factory2_CreateSwapChainForHwnd, &createSwapChainForHwnd);
        patch(f2, slot_Factory2_CreateSwapChainForCoreWindow, &createSwapChainForCoreWindow);
        patch(f2, slot_Factory2_CreateSwapChainForComposition, &createSwapChainForComposition);
        release(f2);
    }
}

fn hookSwapChain(hr: HRESULT, pp: *?*anyopaque) HRESULT {
    if (hr >= 0) if (pp.*) |sc| {
        patch(sc, slot_SwapChain_Present, &present);
        if (queryInterface(sc, &IID_IDXGISwapChain1)) |sc1| {
            patch(sc1, slot_SwapChain1_Present1, &present1);
            release(sc1);
        }
    };
    return hr;
}

// ---------------------------------------------------------------- factory hooks

const CreateSwapChainFn = *const fn (*anyopaque, *anyopaque, *const anyopaque, *?*anyopaque) callconv(WINAPI) HRESULT;
const CreateForHwndFn = *const fn (*anyopaque, *anyopaque, ?*anyopaque, *const anyopaque, ?*const anyopaque, ?*anyopaque, *?*anyopaque) callconv(WINAPI) HRESULT;
const CreateForCoreWindowFn = *const fn (*anyopaque, *anyopaque, *anyopaque, *const anyopaque, ?*anyopaque, *?*anyopaque) callconv(WINAPI) HRESULT;
const CreateForCompositionFn = *const fn (*anyopaque, *anyopaque, *const anyopaque, ?*anyopaque, *?*anyopaque) callconv(WINAPI) HRESULT;

fn createSwapChain(this: *anyopaque, device: *anyopaque, desc: *const anyopaque, pp: *?*anyopaque) callconv(WINAPI) HRESULT {
    const orig = original(CreateSwapChainFn, this, slot_Factory_CreateSwapChain) orelse return w32.E_FAIL;
    return hookSwapChain(orig(this, device, desc, pp), pp);
}

fn createSwapChainForHwnd(this: *anyopaque, device: *anyopaque, hwnd: ?*anyopaque, desc: *const anyopaque, fs: ?*const anyopaque, output: ?*anyopaque, pp: *?*anyopaque) callconv(WINAPI) HRESULT {
    const orig = original(CreateForHwndFn, this, slot_Factory2_CreateSwapChainForHwnd) orelse return w32.E_FAIL;
    return hookSwapChain(orig(this, device, hwnd, desc, fs, output, pp), pp);
}

fn createSwapChainForCoreWindow(this: *anyopaque, device: *anyopaque, window: *anyopaque, desc: *const anyopaque, output: ?*anyopaque, pp: *?*anyopaque) callconv(WINAPI) HRESULT {
    const orig = original(CreateForCoreWindowFn, this, slot_Factory2_CreateSwapChainForCoreWindow) orelse return w32.E_FAIL;
    return hookSwapChain(orig(this, device, window, desc, output, pp), pp);
}

fn createSwapChainForComposition(this: *anyopaque, device: *anyopaque, desc: *const anyopaque, output: ?*anyopaque, pp: *?*anyopaque) callconv(WINAPI) HRESULT {
    const orig = original(CreateForCompositionFn, this, slot_Factory2_CreateSwapChainForComposition) orelse return w32.E_FAIL;
    return hookSwapChain(orig(this, device, desc, output, pp), pp);
}

// ---------------------------------------------------------------- present hooks

const PresentFn = *const fn (*anyopaque, u32, u32) callconv(WINAPI) HRESULT;
const Present1Fn = *const fn (*anyopaque, u32, u32, ?*const anyopaque) callconv(WINAPI) HRESULT;

var cfg: config.Config = .{};
var init_done: std.atomic.Value(bool) = .init(false);
var frame_pacer: pacer.Pacer = pacer.Pacer.init(0, 0);
var stats: pacer.FrameStats = .{};

/// Some DXGI implementations (e.g. DXVK) implement Present by calling Present1
/// through the vtable; this keeps such a frame from being paced twice.
threadlocal var in_present = false;

fn ensureInit() void {
    if (init_done.load(.acquire)) return;
    lock();
    defer unlock();
    if (init_done.load(.monotonic)) return;
    cfg = config.load();
    log.file_enabled = cfg.log;
    frame_pacer = pacer.Pacer.init(cfg.fps, cfg.spin_us * 1000);
    if (cfg.fps > 0)
        log.print("active: target {d:.3} fps, spin {d} us", .{ cfg.fps, cfg.spin_us })
    else
        log.print("loaded, but fps is unset or 0: passing frames through", .{});
    init_done.store(true, .release);
}

fn onFrame(flags: u32) void {
    if (flags & DXGI_PRESENT_TEST != 0) return;
    frame_pacer.wait();
    if (cfg.log) stats.record();
}

fn present(this: *anyopaque, sync_interval: u32, flags: u32) callconv(WINAPI) HRESULT {
    const orig = original(PresentFn, this, slot_SwapChain_Present) orelse return w32.E_FAIL;
    if (in_present) return orig(this, sync_interval, flags);
    onFrame(flags);
    in_present = true;
    defer in_present = false;
    return orig(this, sync_interval, flags);
}

fn present1(this: *anyopaque, sync_interval: u32, flags: u32, params: ?*const anyopaque) callconv(WINAPI) HRESULT {
    const orig = original(Present1Fn, this, slot_SwapChain1_Present1) orelse return w32.E_FAIL;
    if (in_present) return orig(this, sync_interval, flags, params);
    onFrame(flags);
    in_present = true;
    defer in_present = false;
    return orig(this, sync_interval, flags, params);
}
