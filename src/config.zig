//! Settings from environment variables. Read from /proc/self/environ because the
//! layer does not link libc (keeps it loadable inside Steam's runtime container).

const std = @import("std");
const linux = std.os.linux;

pub const Config = struct {
    /// Target frame rate; 0 disables pacing. FRAMEPACER_FPS, e.g. 60 or 59.94.
    fps: f64 = 0,
    /// Busy-wait window before each deadline, microseconds. FRAMEPACER_SPIN_US.
    spin_us: u64 = 500,
    /// Print frame statistics to stderr every few seconds. FRAMEPACER_LOG=1.
    log: bool = false,
};

var environ_buf: [256 * 1024]u8 = undefined;

pub fn load() Config {
    const env = readEnviron();
    var cfg: Config = .{};
    if (lookup(env, "FRAMEPACER_FPS")) |v| cfg.fps = std.fmt.parseFloat(f64, v) catch 0;
    if (lookup(env, "FRAMEPACER_SPIN_US")) |v| cfg.spin_us = std.fmt.parseInt(u64, v, 10) catch cfg.spin_us;
    if (lookup(env, "FRAMEPACER_LOG")) |v| cfg.log = !std.mem.eql(u8, v, "0");
    if (!(cfg.fps >= 0 and cfg.fps < 10_000)) cfg.fps = 0;
    return cfg;
}

fn readEnviron() []const u8 {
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

/// Finds NAME in a NUL-separated "NAME=value" list.
pub fn lookup(env: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, env, 0);
    while (it.next()) |entry| {
        if (entry.len > name.len and entry[name.len] == '=' and std.mem.startsWith(u8, entry, name))
            return entry[name.len + 1 ..];
    }
    return null;
}

test lookup {
    const env = "FOO=1\x00FRAMEPACER_FPSX=9\x00FRAMEPACER_FPS=59.94\x00";
    try std.testing.expectEqualStrings("59.94", lookup(env, "FRAMEPACER_FPS").?);
    try std.testing.expectEqual(@as(?[]const u8, null), lookup(env, "BAR"));
}
