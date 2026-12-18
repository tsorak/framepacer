//! Frame-pacing logic, independent of Vulkan so it can be unit tested.

const std = @import("std");
const linux = std.os.linux;

pub const ns_per_s: u64 = 1_000_000_000;

pub const Pacer = struct {
    interval_ns: u64,
    /// Final stretch before a deadline that is busy-waited instead of slept,
    /// because kernel sleeps overshoot by tens to hundreds of microseconds.
    spin_ns: u64,
    next_ns: u64 = 0,

    pub fn init(fps: f64, spin_ns: u64) Pacer {
        const interval: u64 = if (fps > 0) @intFromFloat(@as(f64, @floatFromInt(ns_per_s)) / fps) else 0;
        return .{ .interval_ns = interval, .spin_ns = spin_ns };
    }

    pub fn enabled(self: *const Pacer) bool {
        return self.interval_ns != 0;
    }

    /// Advances the schedule by one frame and returns the time to wait until,
    /// or null if the frame is already due. Deadlines step by exactly one
    /// interval so small lateness is absorbed instead of shifting the cadence;
    /// if we fall more than a full frame behind, the schedule restarts from now.
    pub fn nextDeadline(self: *Pacer, now: u64) ?u64 {
        if (self.next_ns == 0 or now > self.next_ns + self.interval_ns) {
            self.next_ns = now + self.interval_ns;
            return null;
        }
        const deadline = self.next_ns;
        self.next_ns += self.interval_ns;
        return if (now >= deadline) null else deadline;
    }

    /// Blocks until the next frame is due.
    pub fn wait(self: *Pacer) void {
        if (!self.enabled()) return;
        const deadline = self.nextDeadline(monotonicNs()) orelse return;
        if (deadline > self.spin_ns) sleepUntil(deadline - self.spin_ns);
        while (monotonicNs() < deadline) std.atomic.spinLoopHint();
    }
};

pub fn monotonicNs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * ns_per_s + @as(u64, @intCast(ts.nsec));
}

fn sleepUntil(t: u64) void {
    const ts: linux.timespec = .{
        .sec = @intCast(t / ns_per_s),
        .nsec = @intCast(t % ns_per_s),
    };
    // Absolute sleep, so an EINTR retry needs no recomputation.
    while (true) {
        const rc = linux.clock_nanosleep(.MONOTONIC, .{ .ABSTIME = true }, &ts, null);
        if (rc == 0) return;
        if (linux.errno(rc) != .INTR) return;
    }
}

test "first frame is not delayed and starts the schedule" {
    var p = Pacer.init(100, 0); // 10 ms
    try std.testing.expectEqual(@as(?u64, null), p.nextDeadline(1_000_000));
    try std.testing.expectEqual(@as(u64, 11_000_000), p.next_ns);
}

test "early frame waits for its slot; cadence is kept" {
    var p = Pacer.init(100, 0);
    _ = p.nextDeadline(0 + 1); // schedule: 10_000_001
    try std.testing.expectEqual(@as(?u64, 10_000_001), p.nextDeadline(3_000_000));
    try std.testing.expectEqual(@as(?u64, 20_000_001), p.nextDeadline(12_000_000));
}

test "slightly late frame does not shift the cadence" {
    var p = Pacer.init(100, 0);
    _ = p.nextDeadline(1); // next 10_000_001
    try std.testing.expectEqual(@as(?u64, null), p.nextDeadline(14_000_000));
    try std.testing.expectEqual(@as(u64, 20_000_001), p.next_ns);
}

test "falling a whole frame behind restarts the schedule" {
    var p = Pacer.init(100, 0);
    _ = p.nextDeadline(1);
    try std.testing.expectEqual(@as(?u64, null), p.nextDeadline(50_000_000));
    try std.testing.expectEqual(@as(u64, 60_000_000), p.next_ns);
}

test "fps 0 disables pacing" {
    const p = Pacer.init(0, 0);
    try std.testing.expect(!p.enabled());
}
