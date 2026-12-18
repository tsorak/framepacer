//! Monotonic time and precise absolute sleeps, per OS.

const std = @import("std");
const builtin = @import("builtin");

pub const ns_per_s: u64 = 1_000_000_000;

pub const monotonicNs = impl.nowNs;
/// Sleeps until roughly `t` (monotonic ns). May return early; callers spin the rest.
pub const sleepUntil = impl.sleepTo;

const impl = switch (builtin.os.tag) {
    .linux => linux_impl,
    .windows => windows_impl,
    else => @compileError("unsupported OS"),
};

const linux_impl = struct {
    const linux = std.os.linux;

    fn nowNs() u64 {
        var ts: linux.timespec = undefined;
        _ = linux.clock_gettime(.MONOTONIC, &ts);
        return @as(u64, @intCast(ts.sec)) * ns_per_s + @as(u64, @intCast(ts.nsec));
    }

    fn sleepTo(t: u64) void {
        const ts: linux.timespec = .{ .sec = @intCast(t / ns_per_s), .nsec = @intCast(t % ns_per_s) };
        // Absolute sleep, so an EINTR retry needs no recomputation.
        while (true) {
            const rc = linux.clock_nanosleep(.MONOTONIC, .{ .ABSTIME = true }, &ts, null);
            if (rc == 0 or linux.errno(rc) != .INTR) return;
        }
    }
};

const windows_impl = struct {
    const w32 = @import("w32.zig");

    var qpc_freq: u64 = 0;
    threadlocal var timer: ?w32.HANDLE = null;
    threadlocal var timer_hires = false;

    fn nowNs() u64 {
        if (qpc_freq == 0) {
            var f: i64 = 0;
            _ = w32.QueryPerformanceFrequency(&f);
            qpc_freq = @intCast(f);
        }
        var c: i64 = 0;
        _ = w32.QueryPerformanceCounter(&c);
        return @intCast(@as(u128, @intCast(c)) * ns_per_s / qpc_freq);
    }

    fn sleepTo(t: u64) void {
        if (timer == null) {
            // High-resolution timers (Windows 10 1803+) wake within ~0.5 ms;
            // plain ones follow the ~1-15 ms scheduler tick.
            timer = w32.CreateWaitableTimerExW(null, null, w32.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, w32.TIMER_ALL_ACCESS);
            timer_hires = timer != null;
            if (timer == null) timer = w32.CreateWaitableTimerExW(null, null, 0, w32.TIMER_ALL_ACCESS);
            if (timer == null) return;
        }
        const margin: u64 = if (timer_hires) 0 else 2_000_000;
        const now = nowNs();
        if (t <= now + margin) return;
        // Negative due time = relative, in 100 ns units.
        const due: i64 = -@as(i64, @intCast((t - now - margin) / 100));
        if (w32.SetWaitableTimer(timer.?, &due, 0, null, null, 0) == 0) return;
        _ = w32.WaitForSingleObject(timer.?, w32.INFINITE);
    }
};
