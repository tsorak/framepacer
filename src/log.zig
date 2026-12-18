//! Diagnostic output. Linux: stderr (captured by PROTON_LOG / Steam's console).
//! Windows: appended to framepacer.log next to the DLL, only when logging is on.

const std = @import("std");
const builtin = @import("builtin");

/// On Windows nothing is written unless this is set (from FRAMEPACER_LOG / log=1),
/// so the game folder is not littered with log files.
pub var file_enabled = false;

pub fn print(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const prefix = std.fmt.bufPrint(&buf, "[framepacer pid {d}] ", .{pid()}) catch return;
    const msg = std.fmt.bufPrint(buf[prefix.len..], fmt ++ "\n", args) catch return;
    write(buf[0 .. prefix.len + msg.len]);
}

fn pid() u32 {
    return switch (builtin.os.tag) {
        .linux => @intCast(std.os.linux.getpid()),
        .windows => @import("w32.zig").GetCurrentProcessId(),
        else => 0,
    };
}

fn write(bytes: []const u8) void {
    switch (builtin.os.tag) {
        .linux => _ = std.os.linux.write(2, bytes.ptr, bytes.len),
        .windows => {
            if (!file_enabled) return;
            const w32 = @import("w32.zig");
            var path_buf: [1024]u16 = undefined;
            const dir = w32.moduleDir(@ptrCast(&write), &path_buf);
            if (dir == 0) return;
            const path = w32.joinPath(&path_buf, dir, "framepacer.log") orelse return;
            const h = w32.CreateFileW(path.ptr, w32.FILE_APPEND_DATA, w32.FILE_SHARE_READ | w32.FILE_SHARE_WRITE, null, w32.OPEN_ALWAYS, w32.FILE_ATTRIBUTE_NORMAL, null);
            if (h == w32.INVALID_HANDLE_VALUE) return;
            const handle: w32.HANDLE = @ptrFromInt(h);
            defer _ = w32.CloseHandle(handle);
            var written: u32 = 0;
            _ = w32.WriteFile(handle, bytes.ptr, @intCast(bytes.len), &written, null);
        },
        else => {},
    }
}
