//! Configurable runtime safeguard tiers for GDZig (inspired by godot-rust's
//! `safeguards-strict` / `safeguards-balanced` / `safeguards-disengaged`).
//!
//! This module is standalone (depending only on `std` and `builtin`) so any
//! runtime helper (`class`, `owned`, `extension`, `async`) can gate expensive
//! diagnostics behind consistent, zero-overhead tiers:
//!
//! - `.strict` (default in `Debug` / `ReleaseSafe`): enables all balanced AND
//!   strict diagnostics (refcount sanity, stale handle / binding verification,
//!   redundant argument validation, main-thread assertions).
//! - `.balanced` (default in `ReleaseFast` / `ReleaseSmall`): retains critical
//!   safety invariants (non-null required object checks, dead instance guards,
//!   out-of-bounds / invalid discriminant guards) while stripping expensive debug checks.
//! - `.disengaged`: disables all optional runtime safeguard checks for maximum
//!   throughput in audited hot paths.

/// Runtime safeguard level.
pub const Level = enum(u8) {
    /// Disable optional runtime safeguards.
    disengaged = 0,
    /// Retain critical memory/null/thread invariants with low overhead.
    balanced = 1,
    /// Enable all diagnostics including expensive validation checks.
    strict = 2,
};

/// Minimum level required for a check to execute.
pub const Tier = enum(u8) {
    /// Runs under `.balanced` and `.strict`.
    balanced = 1,
    /// Runs only under `.strict`.
    strict = 2,
};

/// Build-mode default safeguard level.
pub const default_level: Level = switch (builtin.mode) {
    .Debug, .ReleaseSafe => .strict,
    .ReleaseFast, .ReleaseSmall => .balanced,
};

/// Diagnostic record passed to a custom violation hook (primarily for tests).
pub const Violation = struct {
    tier: Tier,
    context: [:0]const u8,
    message: [:0]const u8,
};

pub const ViolationHook = *const fn (violation: Violation) void;

var global_level: std.atomic.Value(u8) = .init(@backingInt(default_level));
threadlocal var thread_level: ?Level = null;
threadlocal var thread_violation_hook: ?ViolationHook = null;

/// Sets the process-wide safeguard level and returns the previous level.
pub fn setGlobalLevel(level: Level) Level {
    const prev = global_level.swap(@backingInt(level), .acq_rel);
    return @fromBackingInt(@intCast(prev));
}

/// Returns the process-wide safeguard level.
pub fn globalLevel() Level {
    return @fromBackingInt(@intCast(global_level.load(.acquire)));
}

/// Overrides the safeguard level for the calling thread. Pass `null` to inherit `globalLevel()`.
pub fn setThreadLevel(level: ?Level) ?Level {
    const prev = thread_level;
    thread_level = level;
    return prev;
}

/// Returns the active safeguard level for the calling thread.
pub inline fn activeLevel() Level {
    return thread_level orelse globalLevel();
}

/// Installs a thread-local violation interceptor invoked instead of `@panic`
/// when `assertTier` fails. Pass `null` to restore normal panicking.
pub fn setThreadViolationHook(hook: ?ViolationHook) ?ViolationHook {
    const prev = thread_violation_hook;
    thread_violation_hook = hook;
    return prev;
}

/// Returns true if checks at `tier` are currently enabled on this thread.
pub inline fn isEnabled(comptime tier: Tier) bool {
    return @backingInt(activeLevel()) >= @backingInt(tier);
}

/// Evaluates `condition` when `tier` is enabled; on failure invokes the active
/// violation hook or panics with formatted diagnostics.
pub inline fn assertTier(
    comptime tier: Tier,
    condition: bool,
    comptime context: [:0]const u8,
    comptime fmt: []const u8,
    args: anytype,
) void {
    if (!isEnabled(tier)) return;
    if (condition) return;
    triggerViolation(tier, context, fmt, args);
}

/// Convenience wrapper for `.balanced` critical invariants.
pub inline fn assertBalanced(
    condition: bool,
    comptime context: [:0]const u8,
    comptime fmt: []const u8,
    args: anytype,
) void {
    assertTier(.balanced, condition, context, fmt, args);
}

/// Convenience wrapper for `.strict` deep diagnostics.
pub inline fn assertStrict(
    condition: bool,
    comptime context: [:0]const u8,
    comptime fmt: []const u8,
    args: anytype,
) void {
    assertTier(.strict, condition, context, fmt, args);
}

noinline fn triggerViolation(
    tier: Tier,
    context: [:0]const u8,
    comptime fmt: []const u8,
    args: anytype,
) void {
    @branchHint(.cold);
    var buf: [257]u8 = undefined;
    const msg = formatTruncatedZ(&buf, fmt, args);
    if (thread_violation_hook) |hook| {
        hook(.{ .tier = tier, .context = context, .message = msg });
        return;
    }
    std.debug.panic("gdzig safety violation [{s}] ({s}): {s}", .{ @tagName(tier), context, msg });
}

fn formatTruncatedZ(buf: *[257]u8, comptime fmt: []const u8, args: anytype) [:0]const u8 {
    const printed = std.fmt.bufPrint(buf[0..256], fmt, args) catch blk: {
        var fixed: std.Io.Writer = .fixed(buf[0..256]);
        fixed.print(fmt, args) catch {};
        break :blk fixed.buffered();
    };
    buf[printed.len] = 0;
    return buf[0..printed.len :0];
}

//
// Unit Tests
//

test "safety check levels accurately control strict / balanced / disengaged and thread-local overrides" {
    const Probe = struct {
        threadlocal var calls: usize = 0;
        threadlocal var last_tier: Tier = .balanced;
        threadlocal var last_ctx: []const u8 = "";
        fn onViolation(v: Violation) void {
            calls += 1;
            last_tier = v.tier;
            last_ctx = v.context;
        }
    };

    Probe.calls = 0;
    const prev_hook = setThreadViolationHook(&Probe.onViolation);
    defer _ = setThreadViolationHook(prev_hook);
    const prev_thread = setThreadLevel(null);
    defer _ = setThreadLevel(prev_thread);
    const prev_global = setGlobalLevel(default_level);
    defer _ = setGlobalLevel(prev_global);

    // strict: both levels fire
    _ = setThreadLevel(.strict);
    try std.testing.expect(isEnabled(.balanced));
    try std.testing.expect(isEnabled(.strict));
    assertBalanced(true, "ok", "should not fire", .{});
    try std.testing.expectEqual(@as(usize, 0), Probe.calls);

    assertStrict(false, "refcount", "bad count={d}", .{0});
    try std.testing.expectEqual(@as(usize, 1), Probe.calls);
    try std.testing.expectEqual(Tier.strict, Probe.last_tier);
    try std.testing.expectEqualStrings("refcount", Probe.last_ctx);

    assertBalanced(false, "non_null", "null object", .{});
    try std.testing.expectEqual(@as(usize, 2), Probe.calls);
    try std.testing.expectEqual(Tier.balanced, Probe.last_tier);

    // balanced: skip strict, keep balanced
    _ = setThreadLevel(.balanced);
    try std.testing.expect(isEnabled(.balanced));
    try std.testing.expect(!isEnabled(.strict));
    assertStrict(false, "strict_skip", "ignored", .{});
    try std.testing.expectEqual(@as(usize, 2), Probe.calls);
    assertBalanced(false, "balanced_hit", "still caught", .{});
    try std.testing.expectEqual(@as(usize, 3), Probe.calls);

    // disengaged: skip all
    _ = setThreadLevel(.disengaged);
    try std.testing.expect(!isEnabled(.balanced));
    try std.testing.expect(!isEnabled(.strict));
    assertBalanced(false, "off", "ignored", .{});
    assertStrict(false, "off", "ignored", .{});
    try std.testing.expectEqual(@as(usize, 3), Probe.calls);

    // Clear the thread override and fall back to the global policy
    _ = setGlobalLevel(.balanced);
    _ = setThreadLevel(null);
    try std.testing.expectEqual(Level.balanced, activeLevel());
}


const std = @import("std");

const builtin = @import("builtin");
