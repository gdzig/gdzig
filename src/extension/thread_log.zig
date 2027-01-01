//! Thread-safe, zero-allocation cross-thread logging bridge for GDExtension.
//!
//! Calling Godot's `print` / `push_warning` / `push_error` directly from worker
//! threads (such as `gdzig.async.Scheduler.spawnBlocking` or `std.Thread`) can
//! race with engine teardown, reorder multi-part output, or allocate Godot
//! `Variant`/`String` objects off the main thread.
//!
//! This module provides:
//! - A bounded, zero-heap-allocation ring queue (`LogQueue`) safe for concurrent
//!   multi-producer logging from any thread (including OOM paths).
//! - Main-thread fast-path dispatch when logging on the marked Godot main thread,
//!   and automatic deferred queuing from background threads.
//! - `flush()` to drain background entries in FIFO order on the main thread into
//!   Godot's native error/warning/print sinks or a custom test sink.
//! - `stdLogFn` compatible with `pub const std_options: std.Options = .{ .logFn = ... };`.

/// Severity level for cross-thread log messages.
pub const Level = enum(u8) {
    debug = 0,
    info = 1,
    warn = 2,
    err = 3,

    pub fn fromStdLog(level: std.log.Level) Level {
        return switch (level) {
            .debug => .debug,
            .info => .info,
            .warn => .warn,
            .err => .err,
        };
    }
};

/// Maximum formatted UTF-8 byte length per queued log entry.
pub const max_message_len: usize = 256;
/// Fixed ring-buffer slot capacity (power of two).
pub const queue_capacity: usize = 256;

/// Read-only view of one log record delivered to a `Sink`.
pub const Entry = struct {
    level: Level,
    message: [:0]const u8,
    file: [:0]const u8,
    line: i32,
    function: [:0]const u8,
    thread_id: u64,
    sequence: u64,
};

/// Main-thread log delivery callback.
pub const Sink = *const fn (entry: Entry) void;

/// Raw C signature matching `GDExtensionInterfacePrintErrorWithMessage` and
/// `GDExtensionInterfacePrintWarningWithMessage`.
pub const GodotPrintDiagnosticFn = *const fn (
    [*c]const u8,
    [*c]const u8,
    [*c]const u8,
    [*c]const u8,
    i32,
    u8,
) callconv(.c) void;

/// Optional plain-message print callback for `.debug` / `.info` levels.
pub const GodotPrintInfoFn = *const fn (level: Level, message: [:0]const u8) void;

const SpinLock = struct {
    locked: std.atomic.Value(bool) = .init(false),

    inline fn lock(self: *SpinLock) void {
        while (self.locked.swap(true, .acquire)) {
            while (self.locked.load(.monotonic)) {
                std.atomic.spinLoopHint();
            }
        }
    }

    inline fn unlock(self: *SpinLock) void {
        self.locked.store(false, .release);
    }
};

const StoredEntry = struct {
    level: Level = .info,
    file: [:0]const u8 = "",
    line: i32 = 0,
    function: [:0]const u8 = "",
    thread_id: u64 = 0,
    sequence: u64 = 0,
    len: usize = 0,
    buf: [max_message_len + 1]u8 = @splat(0),

    fn asEntry(self: *const StoredEntry) Entry {
        return .{
            .level = self.level,
            .message = self.buf[0..self.len :0],
            .file = self.file,
            .line = self.line,
            .function = self.function,
            .thread_id = self.thread_id,
            .sequence = self.sequence,
        };
    }
};

/// Bounded, zero-allocation MPSC/MPMC ring buffer for cross-thread log entries.
pub const LogQueue = struct {
    lock: SpinLock = .{},
    slots: [queue_capacity]StoredEntry = @splat(.{}),
    head: usize = 0,
    count: usize = 0,
    next_seq: u64 = 1,
    dropped: u64 = 0,

    pub fn push(
        self: *LogQueue,
        level: Level,
        message: []const u8,
        file: [:0]const u8,
        line: i32,
        function: [:0]const u8,
        thread_id: u64,
    ) void {
        self.lock.lock();
        defer self.lock.unlock();

        const seq = self.next_seq;
        self.next_seq += 1;

        var idx: usize = undefined;
        if (self.count == queue_capacity) {
            // Drop oldest entry so worker threads never block or lose newer diagnostics.
            idx = self.head;
            self.head = (self.head + 1) & (queue_capacity - 1);
            self.dropped += 1;
        } else {
            idx = (self.head + self.count) & (queue_capacity - 1);
            self.count += 1;
        }

        var slot = &self.slots[idx];
        const copy_len = @min(message.len, max_message_len);
        @memcpy(slot.buf[0..copy_len], message[0..copy_len]);
        slot.buf[copy_len] = 0;
        slot.len = copy_len;
        slot.level = level;
        slot.file = file;
        slot.line = line;
        slot.function = function;
        slot.thread_id = thread_id;
        slot.sequence = seq;
    }

    pub fn pop(self: *LogQueue, out: *StoredEntry) bool {
        self.lock.lock();
        defer self.lock.unlock();
        if (self.count == 0) return false;
        out.* = self.slots[self.head];
        self.head = (self.head + 1) & (queue_capacity - 1);
        self.count -= 1;
        return true;
    }

    pub fn pendingCount(self: *LogQueue) usize {
        self.lock.lock();
        defer self.lock.unlock();
        return self.count;
    }

    pub fn droppedCount(self: *LogQueue) u64 {
        self.lock.lock();
        defer self.lock.unlock();
        return self.dropped;
    }

    pub fn clear(self: *LogQueue) void {
        self.lock.lock();
        defer self.lock.unlock();
        self.head = 0;
        self.count = 0;
        self.dropped = 0;
    }
};

var global_queue: LogQueue = .{};
var main_thread_id: std.atomic.Value(u64) = .init(0);
var min_level: std.atomic.Value(u8) = .init(@backingInt(Level.debug));
var global_sink: std.atomic.Value(?Sink) = .init(null);
var godot_error_fn: std.atomic.Value(?GodotPrintDiagnosticFn) = .init(null);
var godot_warning_fn: std.atomic.Value(?GodotPrintDiagnosticFn) = .init(null);
var godot_info_fn: std.atomic.Value(?GodotPrintInfoFn) = .init(null);

/// Returns the current OS thread id encoded as a non-zero `u64`.
pub inline fn currentThreadId() u64 {
    return @intCast(std.Thread.getCurrentId());
}

/// Marks the calling thread as the Godot main thread.
/// Calls on this thread may dispatch directly to the active sink; calls from
/// other threads are automatically queued until `flush()` runs on the main thread.
pub fn markMainThread() void {
    main_thread_id.store(currentThreadId(), .release);
}

/// Returns true if the calling thread is the marked Godot main thread.
pub inline fn isMainThread() bool {
    const main_id = main_thread_id.load(.acquire);
    return main_id != 0 and main_id == currentThreadId();
}

/// Sets the minimum severity level accepted by `log` / `stdLogFn`.
pub fn setMinLevel(level: Level) Level {
    const prev = min_level.swap(@backingInt(level), .acq_rel);
    return @fromBackingInt(@intCast(prev));
}

/// Returns the current minimum severity level.
pub fn minLevel() Level {
    return @fromBackingInt(@intCast(min_level.load(.acquire)));
}

/// Installs a custom log delivery sink and returns the previous sink.
pub fn setSink(sink: ?Sink) ?Sink {
    return global_sink.swap(sink, .acq_rel);
}

/// Bridges `thread_log` to Godot's native C diagnostic callbacks and an optional
/// info/debug print callback, installing the default Godot forwarding sink.
pub fn installGodotSinks(
    print_error: ?GodotPrintDiagnosticFn,
    print_warning: ?GodotPrintDiagnosticFn,
    print_info: ?GodotPrintInfoFn,
) void {
    godot_error_fn.store(print_error, .release);
    godot_warning_fn.store(print_warning, .release);
    godot_info_fn.store(print_info, .release);
    if (print_error != null or print_warning != null or print_info != null) {
        global_sink.store(&forwardToGodot, .release);
    } else {
        global_sink.store(null, .release);
    }
}

fn forwardToGodot(entry: Entry) void {
    switch (entry.level) {
        .err => {
            if (godot_error_fn.load(.acquire)) |f| {
                f("gdzig.thread_log", entry.message.ptr, entry.function.ptr, entry.file.ptr, entry.line, 1);
            }
        },
        .warn => {
            if (godot_warning_fn.load(.acquire)) |f| {
                f("gdzig.thread_log", entry.message.ptr, entry.function.ptr, entry.file.ptr, entry.line, 1);
            }
        },
        .info, .debug => {
            if (godot_info_fn.load(.acquire)) |f| {
                f(entry.level, entry.message);
            }
        },
    }
}

/// Logs a formatted message at `level`. Safe to call from any thread.
pub fn log(level: Level, comptime fmt: []const u8, args: anytype) void {
    logRaw(level, "", 0, "", fmt, args);
}

/// Logs a formatted message at `level` with explicit `std.builtin.SourceLocation`.
pub fn logAt(level: Level, comptime src: std.builtin.SourceLocation, comptime fmt: []const u8, args: anytype) void {
    logRaw(level, src.file, @intCast(src.line), src.fn_name, fmt, args);
}

pub fn debug(comptime fmt: []const u8, args: anytype) void {
    log(.debug, fmt, args);
}

pub fn info(comptime fmt: []const u8, args: anytype) void {
    log(.info, fmt, args);
}

pub fn warn(comptime fmt: []const u8, args: anytype) void {
    log(.warn, fmt, args);
}

pub fn err(comptime fmt: []const u8, args: anytype) void {
    log(.err, fmt, args);
}

fn logRaw(
    level: Level,
    file: [:0]const u8,
    line: i32,
    function: [:0]const u8,
    comptime fmt: []const u8,
    args: anytype,
) void {
    if (@backingInt(level) < min_level.load(.acquire)) return;

    var buf: [max_message_len + 1]u8 = undefined;
    const msg = formatTruncatedZ(&buf, fmt, args);
    const tid = currentThreadId();

    if (isMainThread()) {
        if (global_sink.load(.acquire)) |sink| {
            // Drain earlier background messages first so main-thread output preserves causality.
            _ = flush();
            const seq = nextDirectSequence();
            sink(.{
                .level = level,
                .message = msg,
                .file = file,
                .line = line,
                .function = function,
                .thread_id = tid,
                .sequence = seq,
            });
            return;
        }
    }

    global_queue.push(level, msg, file, line, function, tid);
}

fn nextDirectSequence() u64 {
    global_queue.lock.lock();
    defer global_queue.lock.unlock();
    const seq = global_queue.next_seq;
    global_queue.next_seq += 1;
    return seq;
}

/// Drains all queued log entries in FIFO order on the calling thread and delivers
/// them to the active sink. Returns the number of drained entries.
pub fn flush() usize {
    const sink = global_sink.load(.acquire) orelse return 0;
    var drained: usize = 0;
    var stored: StoredEntry = undefined;
    // Cap per-flush drain to avoid livelock under continuous background logging.
    while (drained < queue_capacity and global_queue.pop(&stored)) {
        sink(stored.asEntry());
        drained += 1;
    }
    return drained;
}

/// Returns the number of log records currently waiting in the cross-thread queue.
pub fn pendingCount() usize {
    return global_queue.pendingCount();
}

/// Returns how many oldest records were dropped due to queue saturation.
pub fn droppedCount() u64 {
    return global_queue.droppedCount();
}

/// Clears all pending queued records and resets the drop counter (useful in tests).
pub fn clear() void {
    global_queue.clear();
}

/// Drop-in `std.options.logFn` forwarding `std.log` from any thread through
/// `gdzig.extension.thread_log`.
pub fn stdLogFn(
    comptime message_level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    const lvl = comptime Level.fromStdLog(message_level);
    const scope_name: [:0]const u8 = @tagName(scope);
    logRaw(lvl, "", 0, scope_name, "[" ++ @tagName(scope) ++ "] " ++ format, args);
}

/// Trims trailing incomplete UTF-8 multi-byte sequence when truncated at a fixed byte limit.
fn clampUtf8Boundary(bytes: []const u8) usize {
    var len = bytes.len;
    if (len == 0) return 0;
    // Walk back over at most 3 trailing continuation bytes (0x80..0xBF).
    var cont: usize = 0;
    while (len > 0 and cont < 3 and (bytes[len - 1] & 0xC0) == 0x80) : (cont += 1) {
        len -= 1;
    }
    if (len == 0) return 0;
    const lead = bytes[len - 1];
    const expected: usize = if (lead < 0x80)
        1
    else if ((lead & 0xE0) == 0xC0)
        2
    else if ((lead & 0xF0) == 0xE0)
        3
    else if ((lead & 0xF8) == 0xF0)
        4
    else
        return len - 1;
    // Keep the final codepoint if all of its bytes fit inside `bytes.len`; otherwise drop its lead byte.
    return if (len - 1 + expected <= bytes.len) bytes.len else len - 1;
}

fn formatTruncatedZ(buf: *[max_message_len + 1]u8, comptime fmt: []const u8, args: anytype) [:0]const u8 {
    var overflowed = false;
    const printed = std.fmt.bufPrint(buf[0..max_message_len], fmt, args) catch blk: {
        overflowed = true;
        var fixed: std.Io.Writer = .fixed(buf[0..max_message_len]);
        fixed.print(fmt, args) catch {};
        break :blk fixed.buffered();
    };
    const final_len = if (overflowed) clampUtf8Boundary(printed) else printed.len;
    buf[final_len] = 0;
    return buf[0..final_len :0];
}

//
// Unit Tests
//

test "the cross-thread log queue supports concurrent writes from multiple producers, FIFO flush on the main thread, and overflow counting" {
    const Collector = struct {
        var lock: SpinLock = .{};
        var count: usize = 0;
        var sum_ids: u64 = 0;
        var last_level: Level = .debug;
        var prev_seq: u64 = 0;
        var monotonic: bool = true;

        fn reset() void {
            lock.lock();
            defer lock.unlock();
            count = 0;
            sum_ids = 0;
            last_level = .debug;
            prev_seq = 0;
            monotonic = true;
        }

        fn sink(entry: Entry) void {
            lock.lock();
            defer lock.unlock();
            if (entry.sequence <= prev_seq) monotonic = false;
            prev_seq = entry.sequence;
            count += 1;
            last_level = entry.level;
            sum_ids += entry.thread_id;
        }
    };

    clear();
    Collector.reset();
    markMainThread();
    const prev_sink = setSink(&Collector.sink);
    defer _ = setSink(prev_sink);
    const prev_lvl = setMinLevel(.debug);
    defer _ = setMinLevel(prev_lvl);

    // Start 4 background threads that each write 32 log lines (128 total < 256 queue capacity, no drops)
    const Worker = struct {
        fn run(worker_idx: usize) void {
            for (0..32) |i| {
                logAt(.info, @src(), "worker={d} step={d}", .{ worker_idx, i });
            }
        }
    };
    var threads: [4]std.Thread = undefined;
    for (&threads, 0..) |*t, idx| {
        t.* = try std.Thread.spawn(.{}, Worker.run, .{idx});
    }
    for (&threads) |*t| t.join();

    // Background threads must not trigger the main-thread sink directly; all records should be queued safely
    try std.testing.expectEqual(@as(usize, 0), Collector.count);
    try std.testing.expectEqual(@as(usize, 128), pendingCount());
    try std.testing.expectEqual(@as(u64, 0), droppedCount());

    // A direct main-thread log first flushes queued background records and then delivers this one, preserving causal order
    warn("main-thread checkpoint", .{});
    try std.testing.expectEqual(@as(usize, 129), Collector.count);
    try std.testing.expectEqual(@as(usize, 0), pendingCount());
    try std.testing.expect(Collector.monotonic);
    try std.testing.expectEqual(Level.warn, Collector.last_level);

    // Overflow drops the oldest record and never blocks
    var q: LogQueue = .{};
    for (0..(queue_capacity + 10)) |i| {
        var msg_buf: [32]u8 = undefined;
        const text = std.fmt.bufPrint(&msg_buf, "m{d}", .{i}) catch unreachable;
        q.push(.info, text, "", 0, "", 1);
    }
    try std.testing.expectEqual(@as(usize, queue_capacity), q.pendingCount());
    try std.testing.expectEqual(@as(u64, 10), q.droppedCount());
    var popped: StoredEntry = undefined;
    try std.testing.expect(q.pop(&popped));
    try std.testing.expectEqualStrings("m10", popped.asEntry().message);
}

test "installGodotSinks and stdLogFn route levels correctly and truncate oversized messages" {
    const MockGodot = struct {
        var err_calls: usize = 0;
        var warn_calls: usize = 0;
        var info_calls: usize = 0;
        var last_info_len: usize = 0;
        var last_info_valid_utf8: bool = false;

        fn onErr(_: [*c]const u8, _: [*c]const u8, _: [*c]const u8, _: [*c]const u8, _: i32, _: u8) callconv(.c) void {
            err_calls += 1;
        }
        fn onWarn(_: [*c]const u8, _: [*c]const u8, _: [*c]const u8, _: [*c]const u8, _: i32, _: u8) callconv(.c) void {
            warn_calls += 1;
        }
        fn onInfo(_: Level, msg: [:0]const u8) void {
            info_calls += 1;
            last_info_len = msg.len;
            last_info_valid_utf8 = std.unicode.utf8ValidateSlice(msg);
        }
    };

    clear();
    markMainThread();
    MockGodot.err_calls = 0;
    MockGodot.warn_calls = 0;
    MockGodot.info_calls = 0;
    MockGodot.last_info_len = 0;

    const prev_sink = setSink(null);
    defer _ = setSink(prev_sink);
    const prev_lvl = setMinLevel(.info);
    defer _ = setMinLevel(prev_lvl);

    installGodotSinks(&MockGodot.onErr, &MockGodot.onWarn, &MockGodot.onInfo);
    defer installGodotSinks(null, null, null);

    // debug is filtered by minLevel(.info)
    debug("filtered debug", .{});
    try std.testing.expectEqual(@as(usize, 0), MockGodot.info_calls);

    stdLogFn(.info, .gdzig_test, "hello {s}", .{"world"});
    stdLogFn(.warn, .gdzig_test, "caution {d}", .{7});
    stdLogFn(.err, .gdzig_test, "boom {d}", .{42});
    try std.testing.expectEqual(@as(usize, 1), MockGodot.info_calls);
    try std.testing.expectEqual(@as(usize, 1), MockGodot.warn_calls);
    try std.testing.expectEqual(@as(usize, 1), MockGodot.err_calls);

    // An oversized message is truncated to the max_message_len limit
    const long_text: [320]u8 = @splat('X');
    info("{s}", .{&long_text});
    try std.testing.expectEqual(max_message_len, MockGodot.last_info_len);

    // An oversized CJK UTF-8 message (3 bytes per character, 256 % 3 == 1) falls back to a complete character boundary of 255 bytes after truncation
    var cjk_buf: [300]u8 = undefined;
    var pos: usize = 0;
    while (pos + 3 <= cjk_buf.len) : (pos += 3) {
        cjk_buf[pos] = 0xE9;
        cjk_buf[pos + 1] = 0x95;
        cjk_buf[pos + 2] = 0xBF;
    }
    info("{s}", .{cjk_buf[0..pos]});
    try std.testing.expectEqual(@as(usize, 255), MockGodot.last_info_len);
    try std.testing.expect(MockGodot.last_info_valid_utf8);
}


const std = @import("std");
