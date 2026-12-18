//! Settings.
//! Linux: environment variables, read from /proc/self/environ (no libc).
//! Windows: framepacer.ini next to the DLL, then environment variables override it.

const std = @import("std");
const builtin = @import("builtin");

pub const Config = struct {
    /// Target frame rate; 0 disables pacing. FRAMEPACER_FPS / fps, e.g. 60 or 59.94.
    fps: f64 = 0,
    /// Busy-wait window before each deadline, microseconds. FRAMEPACER_SPIN_US / spin_us.
    spin_us: u64 = 500,
    /// Log frame statistics every few seconds. FRAMEPACER_LOG / log.
    log: bool = false,

    fn set(self: *Config, key: []const u8, value: []const u8) void {
        const v = std.mem.trim(u8, value, " \t\r");
        if (std.ascii.eqlIgnoreCase(key, "fps")) {
            self.fps = std.fmt.parseFloat(f64, v) catch 0;
        } else if (std.ascii.eqlIgnoreCase(key, "spin_us")) {
            self.spin_us = std.fmt.parseInt(u64, v, 10) catch self.spin_us;
        } else if (std.ascii.eqlIgnoreCase(key, "log")) {
            self.log = v.len > 0 and !std.mem.eql(u8, v, "0");
        }
    }

    fn sanitize(self: *Config) void {
        if (!(self.fps >= 0 and self.fps < 10_000)) self.fps = 0;
    }
};

const keys = [_][]const u8{ "fps", "spin_us", "log" };

pub fn load() Config {
    var cfg: Config = .{};
    switch (builtin.os.tag) {
        .linux => {
            const env = readProcEnviron();
            inline for (keys) |k| if (envLookup(env, k)) |v| cfg.set(k, v);
        },
        .windows => {
            var file_buf: [16 * 1024]u8 = undefined;
            parseIni(&cfg, readIniFile(&file_buf));
            inline for (keys) |k| {
                var val: [64]u8 = undefined;
                if (windowsEnv(k, &val)) |v| cfg.set(k, v);
            }
        },
        else => {},
    }
    cfg.sanitize();
    return cfg;
}

/// "key = value" lines; '#' and ';' start comments; [sections] are ignored.
pub fn parseIni(cfg: *Config, text: []const u8) void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == ';' or line[0] == '[') continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        cfg.set(std.mem.trim(u8, line[0..eq], " \t"), line[eq + 1 ..]);
    }
}

fn envName(comptime key: []const u8) []const u8 {
    return comptime blk: {
        var name: [key.len]u8 = undefined;
        for (key, 0..) |c, i| name[i] = std.ascii.toUpper(c);
        const final = name;
        break :blk "FRAMEPACER_" ++ &final;
    };
}

// ---------------------------------------------------------------- Linux

var environ_buf: [256 * 1024]u8 = undefined;

fn readProcEnviron() []const u8 {
    const linux = std.os.linux;
    const rc = linux.open("/proc/self/environ", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return "";
    const fd: linux.fd_t = @intCast(rc);
    defer _ = linux.close(fd);
    var len: usize = 0;
    while (len < environ_buf.len) {
        const n = linux.read(fd, environ_buf[len..].ptr, environ_buf.len - len);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        len += n;
    }
    return environ_buf[0..len];
}

fn envLookup(env: []const u8, comptime key: []const u8) ?[]const u8 {
    return lookup(env, comptime envName(key));
}

/// Finds NAME in a NUL-separated "NAME=value" list.
pub fn lookup(env: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, env, 0);
    while (it.next()) |entry| {
        if (entry.len > name.len and entry[name.len] == '=' and std.mem.startsWith(u8, entry, name))
            return entry[name.len + 1 ..];
    }
    return null;
}

// ---------------------------------------------------------------- Windows

fn windowsEnv(comptime key: []const u8, buf: []u8) ?[]const u8 {
    const w32 = @import("w32.zig");
    const name = comptime envName(key) ++ "\x00";
    const n = w32.GetEnvironmentVariableA(name[0 .. name.len - 1 :0], buf.ptr, @intCast(buf.len));
    if (n == 0 or n >= buf.len) return null;
    return buf[0..n];
}

fn readIniFile(buf: []u8) []const u8 {
    const w32 = @import("w32.zig");
    var path_buf: [1024]u16 = undefined;
    const dir = w32.moduleDir(@ptrCast(&load), &path_buf);
    if (dir == 0) return "";
    const path = w32.joinPath(&path_buf, dir, "framepacer.ini") orelse return "";
    const h = w32.CreateFileW(path.ptr, w32.GENERIC_READ, w32.FILE_SHARE_READ, null, w32.OPEN_EXISTING, w32.FILE_ATTRIBUTE_NORMAL, null);
    if (h == w32.INVALID_HANDLE_VALUE) return "";
    const handle: w32.HANDLE = @ptrFromInt(h);
    defer _ = w32.CloseHandle(handle);
    var n: u32 = 0;
    if (w32.ReadFile(handle, buf.ptr, @intCast(buf.len), &n, null) == 0) return "";
    return buf[0..n];
}

// ---------------------------------------------------------------- tests

test lookup {
    const env = "FOO=1\x00FRAMEPACER_FPSX=9\x00FRAMEPACER_FPS=59.94\x00";
    try std.testing.expectEqualStrings("59.94", lookup(env, "FRAMEPACER_FPS").?);
    try std.testing.expectEqual(@as(?[]const u8, null), lookup(env, "BAR"));
}

test envName {
    try std.testing.expectEqualStrings("FRAMEPACER_SPIN_US", envName("spin_us"));
}

test parseIni {
    var cfg: Config = .{};
    parseIni(&cfg, "[framepacer]\r\n# comment\r\nfps = 59.94\r\nSpin_US=800\r\nlog=1\r\nbogus\r\n");
    try std.testing.expectEqual(@as(f64, 59.94), cfg.fps);
    try std.testing.expectEqual(@as(u64, 800), cfg.spin_us);
    try std.testing.expect(cfg.log);
}
