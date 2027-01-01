//! Run zig build bench-async-wait -Doptimize=ReleaseFast.
//! Each group uses the real Scheduler.start and a manual clock, and includes callbacks, re-suspension, and due dispatch.
//! The initial suspension, per-slot correctness checks, sorting, and printing are outside the timed region. Godot does not need to start.

const Work = enum {
    single,
    sparse_frames,
    sparse_seconds,
    staggered,
    dense,
    sleeping,
    process_timeout,
};

// 1/64 second is exactly representable in binary, so second waits and frame waits have the same expected wake count.
const dt: f64 = 1.0 / 64.0;

const Actor = struct {
    work: Work,
    period: u32,
    calls: u64 = 0,

    fn step(ctx: *tasks.TaskContext) tasks.TaskResult {
        const self: *Actor = @ptrCast(@alignCast(ctx.userData().?));
        self.calls += 1;
        return .{ .wait = switch (self.work) {
            .sparse_seconds => tasks.waitSeconds(@as(f64, @floatFromInt(self.period)) * dt, .process),
            .process_timeout => tasks.waitTimeout(tasks.waitFrames(self.period, .process), 3600.0),
            else => tasks.waitFrames(self.period, .process),
        }, };
    }
};

fn measure(io: std.Io, work: Work, ticks: u32) !u64 {
    var scheduler = tasks.Scheduler.init(null);
    defer scheduler.shutdown();
    var storage: [tasks.default_max_tasks]Actor = undefined;
    const actors = storage[0..if (work == .single) @as(usize, 1) else storage.len];
    for (actors, 0..) |*actor, index| {
        const n: u32 = @intCast(index);
        actor.* = .{ .work = work, .period = switch (work) {
            .single, .dense => 1,
            .sparse_frames, .sparse_seconds => if (n == 0) 1 else 4096 + n,
            .staggered => 1 + n,
            .sleeping, .process_timeout => 1_000_000,
        }, };
        _ = try scheduler.start(null, Actor.step, actor);
    }
    scheduler.tickProcess(0);
    const start = std.Io.Timestamp.now(io, .awake);
    if (work == .process_timeout) {
        // A logic frame follows every physics frame. The denominator includes both clocks and counts the real countdown decrement.
        for (0..ticks / 2) |_| {
            scheduler.tickPhysics(dt);
            scheduler.tickProcess(dt);
        }
    } else {
        for (0..ticks) |_| scheduler.tickProcess(dt);
    }
    const end = std.Io.Timestamp.now(io, .awake);
    const process_ticks = if (work == .process_timeout) ticks / 2 else ticks;
    for (actors) |actor| {
        if (actor.calls != 1 + process_ticks / actor.period) return error.WrongResumeCount;
    }
    if (scheduler.activeTaskCount() != actors.len) return error.LostTask;
    std.mem.doNotOptimizeAway(&scheduler);
    return @intCast(end.nanoseconds - start.nanoseconds);
}

pub fn main(init: std.process.Init) !void {
    std.debug.print("mode {s}, one warmup per item, median of seven runs, unit ns/tick.\n", .{@tagName(builtin.mode)});
    for (std.enums.values(Work)) |work| {
        const ticks: u32 = switch (work) {
            .dense => 8_192,
            .staggered, .process_timeout => 65_536,
            .sleeping => 524_288,
            else => 262_144,
        };
        _ = try measure(init.io, work, ticks);
        var ns: [7]u64 = undefined;
        for (&ns) |*value| value.* = try measure(init.io, work, ticks);
        std.mem.sort(u64, &ns, {}, std.sort.asc(u64));
        const median = @as(f64, @floatFromInt(ns[ns.len / 2])) / @as(f64, @floatFromInt(ticks));
        std.debug.print("{s} {d:.2} ns/tick\n", .{ @tagName(work), median });
    }
}


const std = @import("std");

const builtin = @import("builtin");

const tasks = @import("gdzig").async;
