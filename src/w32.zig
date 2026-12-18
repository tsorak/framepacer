//! The handful of Win32 declarations the proxy needs, declared directly so the
//! code does not depend on std.os.windows, which changes between Zig releases.

pub const HANDLE = *anyopaque;
pub const HMODULE = *anyopaque;
pub const BOOL = i32;
pub const HRESULT = i32;
pub const WINAPI: @import("std").builtin.CallingConvention = .winapi;

pub const INFINITE: u32 = 0xFFFF_FFFF;
pub const CREATE_WAITABLE_TIMER_HIGH_RESOLUTION: u32 = 0x2;
pub const TIMER_ALL_ACCESS: u32 = 0x1F0003;
pub const PAGE_READWRITE: u32 = 0x04;
pub const GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS: u32 = 0x4;
pub const GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT: u32 = 0x2;
pub const GENERIC_READ: u32 = 0x8000_0000;
pub const FILE_APPEND_DATA: u32 = 0x4;
pub const FILE_SHARE_READ: u32 = 0x1;
pub const FILE_SHARE_WRITE: u32 = 0x2;
pub const OPEN_EXISTING: u32 = 3;
pub const OPEN_ALWAYS: u32 = 4;
pub const FILE_ATTRIBUTE_NORMAL: u32 = 0x80;
pub const INVALID_HANDLE_VALUE: usize = ~@as(usize, 0);

pub const E_FAIL: HRESULT = @bitCast(@as(u32, 0x80004005));
pub const E_NOTIMPL: HRESULT = @bitCast(@as(u32, 0x80004001));

pub const GUID = extern struct {
    data1: u32,
    data2: u16,
    data3: u16,
    data4: [8]u8,
};

pub extern "kernel32" fn QueryPerformanceCounter(*i64) callconv(WINAPI) BOOL;
pub extern "kernel32" fn QueryPerformanceFrequency(*i64) callconv(WINAPI) BOOL;
pub extern "kernel32" fn CreateWaitableTimerExW(?*anyopaque, ?[*:0]const u16, u32, u32) callconv(WINAPI) ?HANDLE;
pub extern "kernel32" fn SetWaitableTimer(HANDLE, *const i64, i32, ?*anyopaque, ?*anyopaque, BOOL) callconv(WINAPI) BOOL;
pub extern "kernel32" fn WaitForSingleObject(HANDLE, u32) callconv(WINAPI) u32;
pub extern "kernel32" fn GetCurrentProcessId() callconv(WINAPI) u32;
pub extern "kernel32" fn GetEnvironmentVariableA([*:0]const u8, ?[*]u8, u32) callconv(WINAPI) u32;
pub extern "kernel32" fn GetSystemDirectoryW([*]u16, u32) callconv(WINAPI) u32;
pub extern "kernel32" fn LoadLibraryW([*:0]const u16) callconv(WINAPI) ?HMODULE;
pub extern "kernel32" fn GetProcAddress(HMODULE, [*:0]const u8) callconv(WINAPI) ?*const anyopaque;
pub extern "kernel32" fn GetModuleHandleExW(u32, ?*const anyopaque, *?HMODULE) callconv(WINAPI) BOOL;
pub extern "kernel32" fn GetModuleFileNameW(?HMODULE, [*]u16, u32) callconv(WINAPI) u32;
pub extern "kernel32" fn VirtualProtect(*anyopaque, usize, u32, *u32) callconv(WINAPI) BOOL;
pub extern "kernel32" fn CreateFileW([*:0]const u16, u32, u32, ?*anyopaque, u32, u32, ?HANDLE) callconv(WINAPI) usize;
pub extern "kernel32" fn ReadFile(HANDLE, [*]u8, u32, ?*u32, ?*anyopaque) callconv(WINAPI) BOOL;
pub extern "kernel32" fn WriteFile(HANDLE, [*]const u8, u32, ?*u32, ?*anyopaque) callconv(WINAPI) BOOL;
pub extern "kernel32" fn CloseHandle(HANDLE) callconv(WINAPI) BOOL;

/// Directory of the module containing `addr`, with a trailing backslash.
/// Returns the number of UTF-16 units written to `buf`, or 0 on failure.
pub fn moduleDir(addr: *const anyopaque, buf: []u16) usize {
    var mod: ?HMODULE = null;
    if (GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, addr, &mod) == 0) return 0;
    const n = GetModuleFileNameW(mod, buf.ptr, @intCast(buf.len));
    if (n == 0 or n >= buf.len) return 0;
    var i: usize = n;
    while (i > 0) : (i -= 1) if (buf[i - 1] == '\\' or buf[i - 1] == '/') return i;
    return 0;
}

/// Writes `dir ++ name ++ 0` into `buf`; returns the NUL-terminated path.
pub fn joinPath(buf: []u16, dir_len: usize, comptime name: []const u8) ?[:0]const u16 {
    if (dir_len + name.len + 1 > buf.len) return null;
    for (name, 0..) |c, i| buf[dir_len + i] = c;
    buf[dir_len + name.len] = 0;
    return buf[0 .. dir_len + name.len :0];
}
