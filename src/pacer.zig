//! Frame-pacing logic, independent of Vulkan so it can be unit tested.

const std = @import("std");
const clock = @import("clock.zig");
const log = @import("log.zig");

pub const ns_per_s = clock.ns_per_s;
pub const monotonicNs = clock.monotonicNs;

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
        if (deadline > self.spin_ns) clock.sleepUntil(deadline - self.spin_ns);
        while (monotonicNs() < deadline) std.atomic.spinLoopHint();
    }
};

/// Average rate and worst frame interval, logged every few seconds.
pub const FrameStats = struct {
    window_start: u64 = 0,
    last_present: u64 = 0,
    frames: u64 = 0,
    worst_ns: u64 = 0,

    const period_ns = 5 * ns_per_s;

    pub fn record(s: *FrameStats) void {
        const now = monotonicNs();
        if (s.last_present != 0) s.worst_ns = @max(s.worst_ns, now - s.last_present);
        s.last_present = now;
        if (s.window_start == 0) {
            s.window_start = now;
            return;
        }
        s.frames += 1;
        const elapsed = now - s.window_start;
        if (elapsed < period_ns) return;
        const secs = @as(f64, @floatFromInt(elapsed)) / 1e9;
        log.print("{d:.2} fps avg, worst frame {d:.2} ms", .{
            @as(f64, @floatFromInt(s.frames)) / secs,
            @as(f64, @floatFromInt(s.worst_ns)) / 1e6,
        });
        s.* = .{ .window_start = now, .last_present = now };
    }
};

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
