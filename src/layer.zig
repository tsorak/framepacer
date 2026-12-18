//! Vulkan layer that delays vkQueuePresentKHR so frames leave at an even rate.
//! Works for native Vulkan games and for D3D games under Proton (DXVK / vkd3d-proton).

const std = @import("std");
const vk = @import("vk.zig");
const config = @import("config.zig");
const pacer_mod = @import("pacer.zig");
const Pacer = pacer_mod.Pacer;
const linux = std.os.linux;

comptime {
    _ = @import("pacer.zig");
    _ = @import("config.zig");
}

// ---------------------------------------------------------------- state

const max_objects = 32;

const InstanceEntry = struct {
    key: usize = 0,
    gipa: vk.GetInstanceProcAddr = undefined,
    destroy: ?vk.DestroyInstance = null,
};

const Stats = struct {
    window_start: u64 = 0,
    last_present: u64 = 0,
    frames: u64 = 0,
    worst_ns: u64 = 0,
};

const DeviceEntry = struct {
    key: usize = 0,
    gdpa: vk.GetDeviceProcAddr = undefined,
    destroy: ?vk.DestroyDevice = null,
    present: ?vk.QueuePresentKHR = null,
    pacer: Pacer = undefined,
    stats: Stats = .{},
};

var instances: [max_objects]InstanceEntry = @splat(.{});
var devices: [max_objects]DeviceEntry = @splat(.{});
var lock_flag: std.atomic.Value(bool) = .init(false);
var cfg: config.Config = .{};
var cfg_loaded: bool = false;

fn lock() void {
    while (lock_flag.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}
fn unlock() void {
    lock_flag.store(false, .release);
}

fn findInstance(key: usize) ?*InstanceEntry {
    for (&instances) |*e| if (e.key == key) return e;
    return null;
}
fn findDevice(key: usize) ?*DeviceEntry {
    for (&devices) |*e| if (e.key == key) return e;
    return null;
}

// ---------------------------------------------------------------- logging

fn log(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const prefix = std.fmt.bufPrint(&buf, "[framepacer pid {d}] ", .{linux.getpid()}) catch return;
    const msg = std.fmt.bufPrint(buf[prefix.len..], fmt ++ "\n", args) catch return;
    _ = linux.write(2, &buf, prefix.len + msg.len);
}

// ---------------------------------------------------------------- helpers

fn eql(a: [*:0]const u8, b: []const u8) bool {
    return std.mem.eql(u8, std.mem.span(a), b);
}

fn asVoidFn(f: anytype) vk.VoidFunction {
    return @ptrCast(f);
}

fn findLinkInfo(comptime T: type, header: *const vk.CreateInfoHeader, stype: i32) ?*T {
    var p = header.pNext;
    while (p) |s| : (p = s.pNext) {
        if (s.sType == stype) {
            const info: *T = @ptrCast(@alignCast(@constCast(s)));
            if (info.function == vk.LAYER_LINK_INFO) return info;
        }
    }
    return null;
}

// ---------------------------------------------------------------- instance

fn createInstance(pCreateInfo: *const anyopaque, pAllocator: ?*const anyopaque, pInstance: *vk.Handle) callconv(.c) vk.Result {
    const header: *const vk.CreateInfoHeader = @ptrCast(@alignCast(pCreateInfo));
    const info = findLinkInfo(vk.LayerInstanceCreateInfo, header, vk.STRUCTURE_TYPE_LOADER_INSTANCE_CREATE_INFO) orelse
        return vk.ERROR_INITIALIZATION_FAILED;
    const link = info.pLayerInfo orelse return vk.ERROR_INITIALIZATION_FAILED;
    const next_gipa = link.pfnNextGetInstanceProcAddr;
    info.pLayerInfo = link.pNext; // hand the chain to the next layer

    const next_create: vk.CreateInstance = @ptrCast(next_gipa(null, "vkCreateInstance") orelse
        return vk.ERROR_INITIALIZATION_FAILED);
    const res = next_create(pCreateInfo, pAllocator, pInstance);
    if (res != vk.SUCCESS) return res;

    lock();
    defer unlock();
    if (!cfg_loaded) {
        cfg = config.load();
        cfg_loaded = true;
        if (cfg.fps > 0)
            log("active: target {d:.3} fps, spin {d} us", .{ cfg.fps, cfg.spin_us })
        else
            log("loaded, but FRAMEPACER_FPS is unset or 0: passing frames through", .{});
    }
    if (findInstance(0)) |e| {
        e.* = .{
            .key = vk.dispatchKey(pInstance.*),
            .gipa = next_gipa,
            .destroy = @ptrCast(next_gipa(pInstance.*, "vkDestroyInstance")),
        };
    } else log("too many instances; this one is not tracked", .{});
    return res;
}

fn destroyInstance(instance: vk.Handle, pAllocator: ?*const anyopaque) callconv(.c) void {
    if (instance == null) return;
    const key = vk.dispatchKey(instance);
    lock();
    const e = findInstance(key);
    const destroy = if (e) |x| x.destroy else null;
    if (e) |x| x.key = 0;
    unlock();
    if (destroy) |f| f(instance, pAllocator);
}

fn getInstanceProcAddr(instance: vk.Handle, pName: [*:0]const u8) callconv(.c) vk.VoidFunction {
    if (ownFunction(pName)) |f| return f;
    if (eql(pName, "vkCreateInstance")) return asVoidFn(&createInstance);
    if (eql(pName, "vkDestroyInstance")) return asVoidFn(&destroyInstance);
    if (eql(pName, "vkCreateDevice")) return asVoidFn(&createDevice);
    if (instance == null) return null;

    lock();
    const e = findInstance(vk.dispatchKey(instance));
    const gipa = if (e) |x| x.gipa else null;
    unlock();
    return if (gipa) |f| f(instance, pName) else null;
}

// ---------------------------------------------------------------- device

fn createDevice(physicalDevice: vk.Handle, pCreateInfo: *const anyopaque, pAllocator: ?*const anyopaque, pDevice: *vk.Handle) callconv(.c) vk.Result {
    const header: *const vk.CreateInfoHeader = @ptrCast(@alignCast(pCreateInfo));
    const info = findLinkInfo(vk.LayerDeviceCreateInfo, header, vk.STRUCTURE_TYPE_LOADER_DEVICE_CREATE_INFO) orelse
        return vk.ERROR_INITIALIZATION_FAILED;
    const link = info.pLayerInfo orelse return vk.ERROR_INITIALIZATION_FAILED;
    const next_gipa = link.pfnNextGetInstanceProcAddr;
    const next_gdpa = link.pfnNextGetDeviceProcAddr;
    info.pLayerInfo = link.pNext;

    const next_create: vk.CreateDevice = @ptrCast(next_gipa(null, "vkCreateDevice") orelse
        return vk.ERROR_INITIALIZATION_FAILED);
    const res = next_create(physicalDevice, pCreateInfo, pAllocator, pDevice);
    if (res != vk.SUCCESS) return res;

    const dev = pDevice.*;
    lock();
    defer unlock();
    if (findDevice(0)) |e| {
        e.* = .{
            .key = vk.dispatchKey(dev),
            .gdpa = next_gdpa,
            .destroy = @ptrCast(next_gdpa(dev, "vkDestroyDevice")),
            .present = @ptrCast(next_gdpa(dev, "vkQueuePresentKHR")),
            .pacer = Pacer.init(cfg.fps, cfg.spin_us * 1000),
        };
    } else log("too many devices; this one is not paced", .{});
    return res;
}

fn destroyDevice(device: vk.Handle, pAllocator: ?*const anyopaque) callconv(.c) void {
    if (device == null) return;
    lock();
    const e = findDevice(vk.dispatchKey(device));
    const destroy = if (e) |x| x.destroy else null;
    if (e) |x| x.key = 0;
    unlock();
    if (destroy) |f| f(device, pAllocator);
}

fn getDeviceProcAddr(device: vk.Handle, pName: [*:0]const u8) callconv(.c) vk.VoidFunction {
    if (ownFunction(pName)) |f| return f;
    if (device == null) return null;
    lock();
    const e = findDevice(vk.dispatchKey(device));
    const gdpa = if (e) |x| x.gdpa else null;
    unlock();
    return if (gdpa) |f| f(device, pName) else null;
}

/// Functions intercepted at both instance and device level.
fn ownFunction(pName: [*:0]const u8) vk.VoidFunction {
    if (eql(pName, "vkGetInstanceProcAddr")) return asVoidFn(&getInstanceProcAddr);
    if (eql(pName, "vkGetDeviceProcAddr")) return asVoidFn(&getDeviceProcAddr);
    if (eql(pName, "vkDestroyDevice")) return asVoidFn(&destroyDevice);
    if (eql(pName, "vkQueuePresentKHR")) return asVoidFn(&queuePresent);
    return null;
}

// ---------------------------------------------------------------- present

const stats_period_ns = 5 * pacer_mod.ns_per_s;

fn queuePresent(queue: vk.Handle, pPresentInfo: *const anyopaque) callconv(.c) vk.Result {
    // A queue shares its device's dispatch key. Entries live in a static array,
    // so the pointer stays valid; only the presenting thread touches pacer/stats.
    lock();
    const e = findDevice(vk.dispatchKey(queue));
    unlock();
    const entry = e orelse return vk.ERROR_INITIALIZATION_FAILED;
    const present = entry.present orelse return vk.ERROR_INITIALIZATION_FAILED;

    entry.pacer.wait();
    if (cfg.log) recordFrame(&entry.stats);
    return present(queue, pPresentInfo);
}

fn recordFrame(s: *Stats) void {
    const now = pacer_mod.monotonicNs();
    if (s.last_present != 0) s.worst_ns = @max(s.worst_ns, now - s.last_present);
    s.last_present = now;
    if (s.window_start == 0) {
        s.window_start = now;
        return;
    }
    s.frames += 1;
    const elapsed = now - s.window_start;
    if (elapsed < stats_period_ns) return;
    const secs = @as(f64, @floatFromInt(elapsed)) / 1e9;
    log("{d:.2} fps avg, worst frame {d:.2} ms", .{
        @as(f64, @floatFromInt(s.frames)) / secs,
        @as(f64, @floatFromInt(s.worst_ns)) / 1e6,
    });
    s.* = .{ .window_start = now, .last_present = now };
}

// ---------------------------------------------------------------- loader entry point

fn negotiate(pVersionStruct: *vk.NegotiateLayerInterface) callconv(.c) vk.Result {
    if (pVersionStruct.loaderLayerInterfaceVersion < 2) return vk.ERROR_INITIALIZATION_FAILED;
    pVersionStruct.loaderLayerInterfaceVersion = 2;
    pVersionStruct.pfnGetInstanceProcAddr = &getInstanceProcAddr;
    pVersionStruct.pfnGetDeviceProcAddr = &getDeviceProcAddr;
    pVersionStruct.pfnGetPhysicalDeviceProcAddr = null;
    return vk.SUCCESS;
}

comptime {
    @export(&negotiate, .{ .name = "vkNegotiateLoaderLayerInterfaceVersion" });
}
