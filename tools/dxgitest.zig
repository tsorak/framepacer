//! Windows test program for the dxgi.dll proxy: opens a window, creates a D3D11
//! swap chain and presents uncapped, printing the measured frame rate.
//!   dxgitest.exe          -> CreateDXGIFactory1 + IDXGIFactory::CreateSwapChain
//!   dxgitest.exe combined -> D3D11CreateDeviceAndSwapChain
//!   dxgitest.exe hwnd     -> IDXGIFactory2::CreateSwapChainForHwnd + Present1

const std = @import("std");
const WINAPI: std.builtin.CallingConvention = .winapi;
const HRESULT = i32;

const GUID = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };
const IID_IDXGIFactory1: GUID = .{ .a = 0x770aae78, .b = 0xf26f, .c = 0x4dba, .d = .{ 0xa8, 0x29, 0x25, 0x3c, 0x83, 0xd1, 0xb3, 0x87 } };
const IID_IDXGIFactory2: GUID = .{ .a = 0x50c83a1c, .b = 0xe072, .c = 0x4c48, .d = .{ 0x87, 0xb0, 0x36, 0x30, 0xfa, 0x36, 0xa6, 0xd0 } };
const IID_IDXGISwapChain1: GUID = .{ .a = 0x790a45f7, .b = 0x0d42, .c = 0x4876, .d = .{ 0x98, 0x3a, 0x0a, 0x55, 0xcf, 0xe6, 0xf4, 0xaa } };

const DXGI_SWAP_CHAIN_DESC = extern struct {
    width: u32,
    height: u32,
    refresh_num: u32 = 0,
    refresh_den: u32 = 0,
    format: u32 = 28, // R8G8B8A8_UNORM
    scanline: u32 = 0,
    scaling: u32 = 0,
    sample_count: u32 = 1,
    sample_quality: u32 = 0,
    usage: u32 = 0x20, // RENDER_TARGET_OUTPUT
    buffer_count: u32 = 2,
    window: ?*anyopaque,
    windowed: i32 = 1,
    swap_effect: u32 = 4, // FLIP_DISCARD
    flags: u32 = 0,
};

const DXGI_SWAP_CHAIN_DESC1 = extern struct {
    width: u32,
    height: u32,
    format: u32 = 28,
    stereo: i32 = 0,
    sample_count: u32 = 1,
    sample_quality: u32 = 0,
    usage: u32 = 0x20,
    buffer_count: u32 = 2,
    scaling: u32 = 0,
    swap_effect: u32 = 4,
    alpha_mode: u32 = 0,
    flags: u32 = 0,
};

const WNDCLASSEXW = extern struct {
    cbSize: u32 = @sizeOf(WNDCLASSEXW),
    style: u32 = 0,
    lpfnWndProc: *const anyopaque,
    cbClsExtra: i32 = 0,
    cbWndExtra: i32 = 0,
    hInstance: ?*anyopaque,
    hIcon: ?*anyopaque = null,
    hCursor: ?*anyopaque = null,
    hbrBackground: ?*anyopaque = null,
    lpszMenuName: ?[*:0]const u16 = null,
    lpszClassName: [*:0]const u16,
    hIconSm: ?*anyopaque = null,
};

extern "dxgi" fn CreateDXGIFactory1(*const GUID, *?*anyopaque) callconv(WINAPI) HRESULT;
extern "d3d11" fn D3D11CreateDevice(?*anyopaque, u32, ?*anyopaque, u32, ?*const u32, u32, u32, *?*anyopaque, ?*u32, ?*?*anyopaque) callconv(WINAPI) HRESULT;
extern "d3d11" fn D3D11CreateDeviceAndSwapChain(?*anyopaque, u32, ?*anyopaque, u32, ?*const u32, u32, u32, *const DXGI_SWAP_CHAIN_DESC, *?*anyopaque, *?*anyopaque, ?*u32, ?*?*anyopaque) callconv(WINAPI) HRESULT;
extern "user32" fn RegisterClassExW(*const WNDCLASSEXW) callconv(WINAPI) u16;
extern "user32" fn CreateWindowExW(u32, [*:0]const u16, [*:0]const u16, u32, i32, i32, i32, i32, ?*anyopaque, ?*anyopaque, ?*anyopaque, ?*anyopaque) callconv(WINAPI) ?*anyopaque;
extern "user32" fn DefWindowProcW(?*anyopaque, u32, usize, isize) callconv(WINAPI) isize;
extern "user32" fn PeekMessageW(*[48]u8, ?*anyopaque, u32, u32, u32) callconv(WINAPI) i32;
extern "user32" fn TranslateMessage(*const [48]u8) callconv(WINAPI) i32;
extern "user32" fn DispatchMessageW(*const [48]u8) callconv(WINAPI) isize;
extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(WINAPI) ?*anyopaque;
extern "kernel32" fn GetStdHandle(u32) callconv(WINAPI) ?*anyopaque;
extern "kernel32" fn WriteFile(?*anyopaque, [*]const u8, u32, ?*u32, ?*anyopaque) callconv(WINAPI) i32;
extern "kernel32" fn QueryPerformanceCounter(*i64) callconv(WINAPI) i32;
extern "kernel32" fn QueryPerformanceFrequency(*i64) callconv(WINAPI) i32;
extern "kernel32" fn GetCommandLineA() callconv(WINAPI) [*:0]const u8;
extern "kernel32" fn ExitProcess(u32) callconv(WINAPI) noreturn;

fn print(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
    _ = WriteFile(GetStdHandle(@bitCast(@as(i32, -11))), s.ptr, @intCast(s.len), null, null);
}

fn vcall(comptime F: type, obj: *anyopaque, slot: usize) F {
    const vt: *const [*]const usize = @ptrCast(@alignCast(obj));
    return @ptrFromInt(vt.*[slot]);
}

fn check(hr: HRESULT, what: []const u8) void {
    if (hr < 0) {
        print("FAIL: {s} hr=0x{x}", .{ what, @as(u32, @bitCast(hr)) });
        ExitProcess(1);
    }
}

fn now() f64 {
    var c: i64 = 0;
    var f: i64 = 0;
    _ = QueryPerformanceCounter(&c);
    _ = QueryPerformanceFrequency(&f);
    return @as(f64, @floatFromInt(c)) / @as(f64, @floatFromInt(f));
}

const Mode = enum { factory, combined, hwnd };

pub fn main() void {
    const cmdline = std.mem.span(GetCommandLineA());
    const mode: Mode = if (std.mem.indexOf(u8, cmdline, "combined") != null) .combined else if (std.mem.indexOf(u8, cmdline, "hwnd") != null) .hwnd else .factory;

    const hinst = GetModuleHandleW(null);
    const class = std.unicode.utf8ToUtf16LeStringLiteral("dxgitest");
    const wc: WNDCLASSEXW = .{ .lpfnWndProc = @ptrCast(&DefWindowProcW), .hInstance = hinst, .lpszClassName = class };
    _ = RegisterClassExW(&wc);
    const hwnd = CreateWindowExW(0, class, class, 0x10CF0000, 100, 100, 640, 360, null, null, hinst, null) orelse {
        print("FAIL: CreateWindowExW", .{});
        ExitProcess(1);
    };

    var device: ?*anyopaque = null;
    var swapchain: ?*anyopaque = null;
    var use_present1 = false;
    const desc: DXGI_SWAP_CHAIN_DESC = .{ .width = 640, .height = 360, .window = hwnd };

    switch (mode) {
        .combined => check(D3D11CreateDeviceAndSwapChain(null, 1, null, 0, null, 0, 7, &desc, &swapchain, &device, null, null), "D3D11CreateDeviceAndSwapChain"),
        .factory, .hwnd => {
            var factory: ?*anyopaque = null;
            check(CreateDXGIFactory1(&IID_IDXGIFactory1, &factory), "CreateDXGIFactory1");
            check(D3D11CreateDevice(null, 1, null, 0, null, 0, 7, &device, null, null), "D3D11CreateDevice");
            if (mode == .factory) {
                const F = *const fn (*anyopaque, *anyopaque, *const DXGI_SWAP_CHAIN_DESC, *?*anyopaque) callconv(WINAPI) HRESULT;
                check(vcall(F, factory.?, 10)(factory.?, device.?, &desc, &swapchain), "CreateSwapChain");
            } else {
                const QI = *const fn (*anyopaque, *const GUID, *?*anyopaque) callconv(WINAPI) HRESULT;
                var f2: ?*anyopaque = null;
                check(vcall(QI, factory.?, 0)(factory.?, &IID_IDXGIFactory2, &f2), "QI IDXGIFactory2");
                const desc1: DXGI_SWAP_CHAIN_DESC1 = .{ .width = 640, .height = 360 };
                const F = *const fn (*anyopaque, *anyopaque, ?*anyopaque, *const DXGI_SWAP_CHAIN_DESC1, ?*const anyopaque, ?*anyopaque, *?*anyopaque) callconv(WINAPI) HRESULT;
                check(vcall(F, f2.?, 15)(f2.?, device.?, hwnd, &desc1, null, null, &swapchain), "CreateSwapChainForHwnd");
                var sc1: ?*anyopaque = null;
                check(vcall(QI, swapchain.?, 0)(swapchain.?, &IID_IDXGISwapChain1, &sc1), "QI IDXGISwapChain1");
                swapchain = sc1;
                use_present1 = true;
            }
        },
    }

    const Present = *const fn (*anyopaque, u32, u32) callconv(WINAPI) HRESULT;
    const Present1 = *const fn (*anyopaque, u32, u32, *const [4]usize) callconv(WINAPI) HRESULT;
    const params: [4]usize = @splat(0);
    const sc = swapchain.?;

    print("mode: {s}", .{@tagName(mode)});
    var msg: [48]u8 = undefined;
    var t0 = now();
    var frames: u32 = 0;
    var worst: f64 = 0;
    var last = t0;
    var rounds: u32 = 0;
    while (rounds < 3) {
        while (PeekMessageW(&msg, null, 0, 0, 1) != 0) {
            _ = TranslateMessage(&msg);
            _ = DispatchMessageW(&msg);
        }
        const hr = if (use_present1) vcall(Present1, sc, 22)(sc, 0, 0, &params) else vcall(Present, sc, 8)(sc, 0, 0);
        check(hr, "Present");
        const t = now();
        worst = @max(worst, t - last);
        last = t;
        frames += 1;
        if (t - t0 >= 2.0) {
            print("{d:.2} fps, worst frame {d:.2} ms", .{ @as(f64, @floatFromInt(frames)) / (t - t0), worst * 1000 });
            t0 = t;
            frames = 0;
            worst = 0;
            rounds += 1;
        }
    }
    ExitProcess(0);
}
