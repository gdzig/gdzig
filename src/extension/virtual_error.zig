//! Virtual and ptrcall error reporting across Godot's fixed C ABI.
//!
//! `GDExtensionClassCallVirtual` and `GDExtensionClassMethodPtrCall` have fixed
//! `void` return signatures with no `GDExtensionCallError` out-parameter. This
//! module allows Zig virtual overrides and bound methods to return normal Zig
//! error unions (`!void`, `!Vector2`, `!Array`, etc.) by:
//!
//! 1. Capturing any returned Zig error without heap allocation (safe on OOM).
//! 2. Recording the full error record in a thread-local last-error slot.
//! 3. Forwarding the error to Godot's `print_error_with_message` sink (the
//!    C-level primitive behind `push_error`, logging to Debugger > Errors and
//!    the OS terminal).
//! 4. Synthesizing an ABI-safe default value for the return slot (`safeDefault`).

/// Maximum byte length of formatted error messages stored in the last-error slot.
pub const max_message_len = 256;

/// Policy controlling how exported Zig virtual/method errors are handled when
/// crossing Godot's fixed C ABI.
pub const Policy = enum(u8) {
    /// Default: record in thread-local `lastError()`, push to Godot's error sink,
    /// and return an ABI-safe default value.
    log_and_default = 0,
    /// Record in thread-local `lastError()` and return an ABI-safe default without
    /// emitting engine error messages (useful for expected fallible paths).
    silent_default = 1,
    /// Record in `lastError()`, push to Godot's error sink, and panic immediately
    /// (strict fail-fast mode for development/CI).
    panic = 2,
};

/// Dynamic per-error policy selector callback.
pub const ErrorHandler = *const fn (err: anyerror, context: ErrorContext) Policy;

/// Optional thread-local panic interceptor (primarily for unit/integration tests
/// verifying `.panic` policy without aborting the test runner process).
pub const PanicHook = *const fn (record: ErrorRecord) void;

/// Call-site context attached to a captured virtual/ptrcall error.
pub const ErrorContext = struct {
    class_name: [:0]const u8,
    method_name: [:0]const u8,
    file: [:0]const u8 = "",
    line: i32 = 0,
    editor_notify: bool = true,
    /// Optional per-callsite policy override. When `null`, defers to active
    /// `ErrorHandler` or thread/global `Policy`.
    policy: ?Policy = null,
};

/// Snapshot of the most recent error captured on the current thread.
pub const ErrorRecord = struct {
    err: anyerror,
    error_name: [:0]const u8,
    class_name: [:0]const u8,
    method_name: [:0]const u8,
    file: [:0]const u8,
    line: i32,
    message: [:0]const u8,
    /// Monotonically increasing per-thread counter incremented on every report.
    sequence: u64,
};

/// Callback signature used to forward captured errors to the host engine or a
/// test interceptor.
pub const ErrorSink = *const fn (
    description: [*:0]const u8,
    message: [*:0]const u8,
    function: [*:0]const u8,
    file: [*:0]const u8,
    line: i32,
    editor_notify: bool,
) void;

/// Raw C signature matching `GDExtensionInterfacePrintErrorWithMessage`.
pub const PrintErrorWithMessageFn = *const fn (
    [*c]const u8,
    [*c]const u8,
    [*c]const u8,
    [*c]const u8,
    i32,
    u8,
) callconv(.c) void;

const LastErrorSlot = struct {
    has_error: bool = false,
    err: anyerror = error.Unexpected,
    error_name: [:0]const u8 = "",
    class_name: [:0]const u8 = "",
    method_name: [:0]const u8 = "",
    file: [:0]const u8 = "",
    line: i32 = 0,
    sequence: u64 = 0,
    message_len: usize = 0,
    message_buf: [max_message_len + 1]u8 = @splat(0),

    fn asRecord(self: *const LastErrorSlot) ?ErrorRecord {
        if (!self.has_error) return null;
        return .{
            .err = self.err,
            .error_name = self.error_name,
            .class_name = self.class_name,
            .method_name = self.method_name,
            .file = self.file,
            .line = self.line,
            .message = self.message_buf[0..self.message_len :0],
            .sequence = self.sequence,
        };
    }
};

var global_sink: std.atomic.Value(?ErrorSink) = .init(null);
var global_godot_print_fn: std.atomic.Value(?PrintErrorWithMessageFn) = .init(null);
var global_policy: std.atomic.Value(u8) = .init(@backingInt(Policy.log_and_default));
var global_handler: std.atomic.Value(?ErrorHandler) = .init(null);

threadlocal var thread_sink: ?ErrorSink = null;
threadlocal var thread_policy: ?Policy = null;
threadlocal var thread_handler: ?ErrorHandler = null;
threadlocal var thread_panic_hook: ?PanicHook = null;
threadlocal var last_error_slot: LastErrorSlot = .{};

/// Sets the process-wide default export error policy and returns the previous one.
pub fn setGlobalPolicy(policy: Policy) Policy {
    const prev = global_policy.swap(@backingInt(policy), .acq_rel);
    return @fromBackingInt(@intCast(prev));
}

/// Returns the process-wide default export error policy.
pub fn globalPolicy() Policy {
    return @fromBackingInt(@intCast(global_policy.load(.acquire)));
}

/// Overrides the export error policy for the current thread and returns the
/// previous thread-local override. Pass `null` to inherit `globalPolicy()`.
pub fn setThreadPolicy(policy: ?Policy) ?Policy {
    const prev = thread_policy;
    thread_policy = policy;
    return prev;
}

/// Returns the active fallback policy for the current thread (ignoring
/// call-site overrides and dynamic handlers).
pub fn effectivePolicy() Policy {
    return thread_policy orelse globalPolicy();
}

/// Installs a process-wide dynamic error policy selector callback.
pub fn setGlobalHandler(handler: ?ErrorHandler) ?ErrorHandler {
    return global_handler.swap(handler, .acq_rel);
}

/// Overrides the dynamic error policy selector for the current thread.
pub fn setThreadHandler(handler: ?ErrorHandler) ?ErrorHandler {
    const prev = thread_handler;
    thread_handler = handler;
    return prev;
}

/// Installs a thread-local panic hook invoked instead of `std.debug.panic`
/// when `Policy.panic` triggers. Pass `null` to restore normal panicking.
pub fn setThreadPanicHook(hook: ?PanicHook) ?PanicHook {
    const prev = thread_panic_hook;
    thread_panic_hook = hook;
    return prev;
}

/// Resolves the final `Policy` for `(err, context)` using precedence:
/// `context.policy` > `thread_handler` > `global_handler` > `thread_policy` > `global_policy`.
pub fn resolvePolicy(err: anyerror, context: ErrorContext) Policy {
    if (context.policy) |override| return override;
    if (thread_handler orelse global_handler.load(.acquire)) |handler| {
        return handler(err, context);
    }
    return effectivePolicy();
}

/// Installs the process-wide fallback sink (typically bridged to Godot's
/// `print_error_with_message` during extension initialization). Pass `null` to
/// clear on teardown.
pub fn installGlobalSink(sink: ?ErrorSink) void {
    global_sink.store(sink, .release);
}

/// Installs Godot's `raw.printErrorWithMessage` function pointer directly as
/// the process-wide error sink. Pass `null` on teardown to detach.
pub fn installPrintErrorWithMessage(func: ?PrintErrorWithMessageFn) void {
    global_godot_print_fn.store(func, .release);
    if (func != null) {
        global_sink.store(&forwardToGodotPrintError, .release);
    } else {
        global_sink.store(null, .release);
    }
}

fn forwardToGodotPrintError(
    description: [*:0]const u8,
    message: [*:0]const u8,
    function: [*:0]const u8,
    file: [*:0]const u8,
    line: i32,
    editor_notify: bool,
) void {
    if (global_godot_print_fn.load(.acquire)) |print_fn| {
        print_fn(description, message, function, file, line, @intFromBool(editor_notify));
    }
}

/// Overrides the error sink for the current thread and returns the previous
/// thread-local sink. Useful for isolating tests or custom error handlers.
pub fn setThreadSink(sink: ?ErrorSink) ?ErrorSink {
    const prev = thread_sink;
    thread_sink = sink;
    return prev;
}

/// Returns the most recent virtual/ptrcall error recorded on the current thread
/// without clearing it.
pub fn lastError() ?ErrorRecord {
    return last_error_slot.asRecord();
}

/// Returns and clears the most recent virtual/ptrcall error on the current thread.
pub fn takeLastError() ?ErrorRecord {
    const record = last_error_slot.asRecord() orelse return null;
    last_error_slot.has_error = false;
    return record;
}

/// Clears the thread-local last-error slot (preserving the monotonic sequence counter).
pub fn clearLastError() void {
    last_error_slot.has_error = false;
}

/// Returns the total number of virtual/ptrcall errors reported on the current thread.
pub fn errorCount() u64 {
    return last_error_slot.sequence;
}

/// Records `err` in the thread-local last-error slot and forwards it to the
/// active error sink without performing any heap allocation.
pub fn report(err: anyerror, context: ErrorContext) void {
    const err_name = @errorName(err);

    var desc_buf: [max_message_len + 1]u8 = undefined;
    const desc = formatTruncatedZ(&desc_buf, "error.{s}", .{err_name});

    var fn_buf: [max_message_len + 1]u8 = undefined;
    const qualified_fn = formatTruncatedZ(&fn_buf, "{s}.{s}", .{ context.class_name, context.method_name });

    const message = formatTruncatedZ(
        &last_error_slot.message_buf,
        "Zig callback {s}.{s} failed with error.{s}",
        .{ context.class_name, context.method_name, err_name },
    );

    last_error_slot.has_error = true;
    last_error_slot.err = err;
    last_error_slot.error_name = err_name;
    last_error_slot.class_name = context.class_name;
    last_error_slot.method_name = context.method_name;
    last_error_slot.file = context.file;
    last_error_slot.line = context.line;
    last_error_slot.sequence += 1;
    last_error_slot.message_len = message.len;

    const policy = resolvePolicy(err, context);
    switch (policy) {
        .log_and_default => {
            if (thread_sink orelse global_sink.load(.acquire)) |sink| {
                sink(desc.ptr, message.ptr, qualified_fn.ptr, context.file.ptr, context.line, context.editor_notify);
            }
        },
        .silent_default => {},
        .panic => {
            if (thread_sink orelse global_sink.load(.acquire)) |sink| {
                sink(desc.ptr, message.ptr, qualified_fn.ptr, context.file.ptr, context.line, context.editor_notify);
            }
            if (thread_panic_hook) |hook| {
                hook(last_error_slot.asRecord().?);
                return;
            }
            std.debug.panic(
                "gdzig exported callback {s}.{s} failed with error.{s}",
                .{ context.class_name, context.method_name, err_name },
            );
        },
    }
}

/// Returns true if `T` is a Zig error union (`E!Payload`).
pub fn isErrorUnion(comptime T: type) bool {
    return @typeInfo(T) == .error_union;
}

/// Extracts the payload type of an error union `E!Payload`, or returns `T`
/// unchanged for non-error-union types.
pub fn PayloadOf(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .error_union => |info| info.payload,
        else => T,
    };
}

/// Produces an ABI-safe default value for `T` when an error-returning virtual
/// or ptrcall method fails.
///
/// Crucially, Godot container builtins (`Array`, `Dictionary`, `Packed*Array`,
/// `NodePath`, `Callable`, `Signal`) must be constructed via their `init()`
/// constructor rather than zero-filled bytes because Godot 4 expects valid
/// internal container state before destruction.
pub fn safeDefault(comptime T: type) T {
    return switch (@typeInfo(T)) {
        .void => {},
        .bool => false,
        .int => 0,
        .float => 0.0,
        .optional => null,
        .@"enum" => |info| blk: {
            if (info.mode == .nonexhaustive) {
                break :blk @fromBackingInt(@as(info.tag_type, 0));
            }
            inline for (info.field_values) |tag_val| {
                if (tag_val == 0) break :blk @fromBackingInt(@as(info.tag_type, 0));
            }
            if (info.field_names.len > 0) {
                break :blk @field(T, info.field_names[0]);
            }
            @compileError("Cannot synthesize safeDefault for empty enum '" ++ @typeName(T) ++ "'");
        },
        .@"struct" => |info| blk: {
            if (info.layout == .@"packed") {
                const Backing = info.backing_integer orelse
                    @compileError("Cannot synthesize safeDefault for packed struct without backing integer: " ++ @typeName(T));
                break :blk @bitCast(@as(Backing, 0));
            }
            if (comptime @hasDecl(T, "nil") and @TypeOf(T.nil) == T) {
                break :blk T.nil;
            }
            if (comptime @hasDecl(T, "empty") and @TypeOf(T.empty) == T) {
                break :blk T.empty;
            }
            if (comptime hasZeroArgInit(T)) {
                break :blk T.init();
            }
            if (comptime @hasDecl(T, "zero") and @TypeOf(T.zero) == T) {
                break :blk T.zero;
            }

            var value: T = undefined;
            inline for (info.field_names, info.field_types, info.field_attrs) |name, FieldType, attrs| {
                if (attrs.@"comptime") continue;
                if (attrs.defaultValue(FieldType)) |default_val| {
                    @field(value, name) = default_val;
                } else {
                    @field(value, name) = safeDefault(FieldType);
                }
            }
            break :blk value;
        },
        .array => |info| blk: {
            var arr: T = undefined;
            for (&arr) |*elem| elem.* = safeDefault(info.child);
            break :blk arr;
        },
        .pointer => @compileError(
            "Error-returning Godot virtual/ptrcall returning non-optional pointer '" ++
                @typeName(T) ++
                "' has no safe default on error; return an optional pointer instead (e.g. !?" ++
                @typeName(T) ++ ")",
        ),
        else => @compileError("Cannot synthesize safeDefault for type '" ++ @typeName(T) ++ "'"),
    };
}

fn hasZeroArgInit(comptime T: type) bool {
    if (!@hasDecl(T, "init")) return false;
    const InitType = @TypeOf(T.init);
    if (@typeInfo(InitType) != .@"fn") return false;
    const fn_info = @typeInfo(InitType).@"fn";
    return fn_info.param_types.len == 0 and fn_info.return_type == T;
}

/// Unwraps `result` for a virtual or ptrcall boundary.
///
/// For non-error-union types, returns `result` directly with zero overhead.
/// For error-union types, reports the error via `report()` and returns
/// `safeDefault(PayloadOf(ReturnType))`.
pub inline fn unwrapOrDefault(
    comptime ReturnType: type,
    result: ReturnType,
    context: ErrorContext,
) PayloadOf(ReturnType) {
    if (comptime !isErrorUnion(ReturnType)) {
        return result;
    }

    const Payload = PayloadOf(ReturnType);
    return result catch |err| {
        report(err, context);
        if (comptime Payload == void) return;
        return safeDefault(Payload);
    };
}

/// Invokes `method` with `args`, captures any returned Zig error via
/// `unwrapOrDefault`, and writes the payload into `p_ret` through `writeReturnFn`
/// when `Payload != void` and `p_ret != null`.
pub inline fn callAndMarshal(
    comptime Owner: type,
    comptime method_name: [:0]const u8,
    comptime method: anytype,
    comptime writeReturnFn: anytype,
    args: anytype,
    p_ret: ?*anyopaque,
) void {
    const FnType = @TypeOf(method);
    const ReturnType = @typeInfo(FnType).@"fn".return_type orelse void;
    const Payload = PayloadOf(ReturnType);
    const context: ErrorContext = .{
        .class_name = @typeName(Owner),
        .method_name = method_name,
    };

    if (comptime Payload == void) {
        if (comptime isErrorUnion(ReturnType)) {
            unwrapOrDefault(ReturnType, @call(.always_inline, method, args), context);
        } else {
            @call(.always_inline, method, args);
        }
        return;
    }

    const value = unwrapOrDefault(ReturnType, @call(.always_inline, method, args), context);
    if (p_ret) |ret_slot| {
        writeReturnFn(Payload, ret_slot, value);
    }
}

fn formatTruncatedZ(buf: *[max_message_len + 1]u8, comptime fmt: []const u8, args: anytype) [:0]const u8 {
    const printed = std.fmt.bufPrint(buf[0..max_message_len], fmt, args) catch blk: {
        // Fallback: truncate cleanly on overflow without failing.
        var fixed: std.Io.Writer = .fixed(buf[0..max_message_len]);
        fixed.print(fmt, args) catch {};
        break :blk fixed.buffered();
    };
    buf[printed.len] = 0;
    return buf[0..printed.len :0];
}

const testing = struct {
    const Captured = struct {
        calls: usize = 0,
        last_desc: [max_message_len]u8 = undefined,
        last_desc_len: usize = 0,
        last_msg: [max_message_len]u8 = undefined,
        last_msg_len: usize = 0,
        last_fn: [max_message_len]u8 = undefined,
        last_fn_len: usize = 0,
        last_notify: bool = false,

        fn reset(self: *Captured) void {
            self.calls = 0;
            self.last_desc_len = 0;
            self.last_msg_len = 0;
            self.last_fn_len = 0;
            self.last_notify = false;
        }
    };

    threadlocal var captured: Captured = .{};

    fn testSink(
        description: [*:0]const u8,
        message: [*:0]const u8,
        function: [*:0]const u8,
        _: [*:0]const u8,
        _: i32,
        editor_notify: bool,
    ) void {
        const desc = std.mem.span(description);
        const msg = std.mem.span(message);
        const fn_name = std.mem.span(function);

        captured.calls += 1;
        captured.last_desc_len = @min(desc.len, captured.last_desc.len);
        @memcpy(captured.last_desc[0..captured.last_desc_len], desc[0..captured.last_desc_len]);
        captured.last_msg_len = @min(msg.len, captured.last_msg.len);
        @memcpy(captured.last_msg[0..captured.last_msg_len], msg[0..captured.last_msg_len]);
        captured.last_fn_len = @min(fn_name.len, captured.last_fn.len);
        @memcpy(captured.last_fn[0..captured.last_fn_len], fn_name[0..captured.last_fn_len]);
        captured.last_notify = editor_notify;
    }

    var godot_print_calls: usize = 0;
    var godot_print_notify: u8 = 0;

    fn mockGodotPrint(
        _: [*c]const u8,
        _: [*c]const u8,
        _: [*c]const u8,
        _: [*c]const u8,
        _: i32,
        editor_notify: u8,
    ) callconv(.c) void {
        godot_print_calls += 1;
        godot_print_notify = editor_notify;
    }

    const MockArray = struct {
        initialized: bool = false,
        ptr_tag: usize = 0,

        pub fn init() MockArray {
            return .{ .initialized = true, .ptr_tag = 0xCAFE };
        }
    };

    const MockVariant = struct {
        tag: u32,
        pub const nil: MockVariant = .{ .tag = 0 };
    };

    const MockString = struct {
        raw: usize,
        pub const empty: MockString = .{ .raw = 0 };
    };

    const NonZeroEnum = enum(i32) {
        first = 10,
        second = 20,
    };

    const ZeroEnum = enum(i32) {
        neg = -1,
        ok = 0,
        err = 1,
    };

    const Flags = packed struct(u32) {
        a: bool = true,
        b: bool = true,
        _pad: u30 = 0,
    };

    const MockNode = struct {
        should_fail: bool = false,

        pub fn _ready(self: *MockNode) !void {
            if (self.should_fail) return error.LoadFailed;
        }

        pub fn _compute(self: *MockNode, x: i64) !i64 {
            if (self.should_fail) return error.OutOfMemory;
            return x * 2;
        }

        pub fn _getItems(self: *MockNode) !MockArray {
            if (self.should_fail) return error.EmptySource;
            return .{ .initialized = true, .ptr_tag = 0x1234 };
        }

        pub fn _plain(_: *MockNode, x: i64) i64 {
            return x + 1;
        }
    };

    fn writeSimple(comptime T: type, p_ret: *anyopaque, val: T) void {
        @as(*T, @ptrCast(@alignCast(p_ret))).* = val;
    }
};

test "safeDefault initializes Godot container builtins via init/nil/empty and handles scalars" {
    try std.testing.expectEqual(false, safeDefault(bool));
    try std.testing.expectEqual(@as(i32, 0), safeDefault(i32));
    try std.testing.expectEqual(@as(f64, 0.0), safeDefault(f64));
    try std.testing.expectEqual(@as(?*u8, null), safeDefault(?*u8));
    try std.testing.expectEqual(testing.ZeroEnum.ok, safeDefault(testing.ZeroEnum));
    try std.testing.expectEqual(testing.NonZeroEnum.first, safeDefault(testing.NonZeroEnum));

    const flags = safeDefault(testing.Flags);
    try std.testing.expect(!flags.a and !flags.b);

    const arr = safeDefault(testing.MockArray);
    try std.testing.expect(arr.initialized);
    try std.testing.expectEqual(@as(usize, 0xCAFE), arr.ptr_tag);

    try std.testing.expectEqual(@as(u32, 0), safeDefault(testing.MockVariant).tag);
    try std.testing.expectEqual(@as(usize, 0), safeDefault(testing.MockString).raw);
}

test "callAndMarshal captures virtual errors, pushes to sink, updates lastError, and writes safe defaults" {
    testing.captured.reset();
    clearLastError();
    const prev_sink = setThreadSink(&testing.testSink);
    defer _ = setThreadSink(prev_sink);

    var node: testing.MockNode = .{ .should_fail = true };
    const start_count = errorCount();

    // Error-returning !void virtual.
    callAndMarshal(testing.MockNode, "_ready", testing.MockNode._ready, testing.writeSimple, .{&node}, null);
    try std.testing.expectEqual(start_count + 1, errorCount());
    try std.testing.expectEqual(@as(usize, 1), testing.captured.calls);
    try std.testing.expectEqualStrings("error.LoadFailed", testing.captured.last_desc[0..testing.captured.last_desc_len]);
    try std.testing.expect(testing.captured.last_notify);

    const first = takeLastError().?;
    try std.testing.expectEqual(error.LoadFailed, first.err);
    try std.testing.expectEqualStrings("LoadFailed", first.error_name);
    try std.testing.expectEqualStrings("_ready", first.method_name);
    try std.testing.expect(lastError() == null);

    // Error-returning !i64 writes 0 to return slot.
    var int_ret: i64 = 999;
    callAndMarshal(testing.MockNode, "_compute", testing.MockNode._compute, testing.writeSimple, .{ &node, @as(i64, 21) }, @ptrCast(&int_ret));
    try std.testing.expectEqual(@as(i64, 0), int_ret);
    try std.testing.expectEqual(error.OutOfMemory, takeLastError().?.err);

    // Error-returning !MockArray calls MockArray.init() instead of zero-filling.
    var arr_ret: testing.MockArray = .{ .initialized = false, .ptr_tag = 0 };
    callAndMarshal(testing.MockNode, "_getItems", testing.MockNode._getItems, testing.writeSimple, .{&node}, @ptrCast(&arr_ret));
    try std.testing.expect(arr_ret.initialized);
    try std.testing.expectEqual(@as(usize, 0xCAFE), arr_ret.ptr_tag);
    try std.testing.expectEqual(error.EmptySource, takeLastError().?.err);

    // Success path leaves lastError empty and writes actual values.
    node.should_fail = false;
    callAndMarshal(testing.MockNode, "_compute", testing.MockNode._compute, testing.writeSimple, .{ &node, @as(i64, 21) }, @ptrCast(&int_ret));
    try std.testing.expectEqual(@as(i64, 42), int_ret);
    try std.testing.expect(lastError() == null);

    // Non-error-union method passes through with zero error reporting.
    callAndMarshal(testing.MockNode, "_plain", testing.MockNode._plain, testing.writeSimple, .{ &node, @as(i64, 41) }, @ptrCast(&int_ret));
    try std.testing.expectEqual(@as(i64, 42), int_ret);
    try std.testing.expect(lastError() == null);
}

test "installPrintErrorWithMessage bridges to Godot C print callback" {
    testing.godot_print_calls = 0;
    testing.godot_print_notify = 0;
    clearLastError();

    const prev_thread = setThreadSink(null);
    defer _ = setThreadSink(prev_thread);

    installPrintErrorWithMessage(&testing.mockGodotPrint);
    defer installPrintErrorWithMessage(null);

    report(error.InvalidState, .{
        .class_name = "Player",
        .method_name = "_process",
        .file = "player.zig",
        .line = 42,
        .editor_notify = true,
    });

    try std.testing.expectEqual(@as(usize, 1), testing.godot_print_calls);
    try std.testing.expectEqual(@as(u8, 1), testing.godot_print_notify);

    const rec = takeLastError().?;
    try std.testing.expectEqual(error.InvalidState, rec.err);
    try std.testing.expectEqualStrings("player.zig", rec.file);
    try std.testing.expectEqual(@as(i32, 42), rec.line);
}

test "report truncates oversized messages cleanly without allocation" {
    clearLastError();
    const prev_sink = setThreadSink(null);
    defer _ = setThreadSink(prev_sink);

    const long_name_buf: [300:0]u8 = @splat('A');
    const long_name: [:0]const u8 = &long_name_buf;
    report(error.BufferTooLong, .{
        .class_name = long_name,
        .method_name = "_veryLongMethodName",
    });

    const rec = takeLastError().?;
    try std.testing.expectEqual(error.BufferTooLong, rec.err);
    try std.testing.expectEqual(@as(usize, max_message_len), rec.message.len);
    try std.testing.expectEqual(@as(u8, 0), rec.message.ptr[rec.message.len]);
}

test "configurable export error policy supports silent_default, panic, dynamic handlers, and priority overrides" {
    const HookState = struct {
        threadlocal var panic_calls: usize = 0;
        threadlocal var last_panic_err: ?anyerror = null;
        fn onPanic(rec: ErrorRecord) void {
            panic_calls += 1;
            last_panic_err = rec.err;
        }
        fn classify(err: anyerror, _: ErrorContext) Policy {
            return if (err == error.OutOfMemory) .panic else .silent_default;
        }
    };

    testing.captured.reset();
    clearLastError();
    HookState.panic_calls = 0;
    HookState.last_panic_err = null;

    const prev_sink = setThreadSink(&testing.testSink);
    defer _ = setThreadSink(prev_sink);
    const prev_pol = setThreadPolicy(null);
    defer _ = setThreadPolicy(prev_pol);
    const prev_handler = setThreadHandler(null);
    defer _ = setThreadHandler(prev_handler);
    const prev_panic = setThreadPanicHook(&HookState.onPanic);
    defer _ = setThreadPanicHook(prev_panic);

    // 1) silent_default: record lastError but do not trigger the sink
    _ = setThreadPolicy(.silent_default);
    report(error.ExpectedMiss, .{ .class_name = "Loader", .method_name = "try_read" });
    try std.testing.expectEqual(@as(usize, 0), testing.captured.calls);
    try std.testing.expectEqual(error.ExpectedMiss, takeLastError().?.err);

    // 2) panic: push to the sink first, then trigger the panic hook
    _ = setThreadPolicy(.panic);
    report(error.FatalInvariant, .{ .class_name = "World", .method_name = "step" });
    try std.testing.expectEqual(@as(usize, 1), testing.captured.calls);
    try std.testing.expectEqual(@as(usize, 1), HookState.panic_calls);
    try std.testing.expectEqual(@as(?anyerror, error.FatalInvariant), HookState.last_panic_err);
    try std.testing.expectEqual(error.FatalInvariant, takeLastError().?.err);

    // 3) The dynamic handler routes by error type, and the call-site policy overrides the handler
    _ = setThreadPolicy(.log_and_default);
    _ = setThreadHandler(&HookState.classify);
    report(error.NotFound, .{ .class_name = "Cache", .method_name = "fetch" });
    try std.testing.expectEqual(@as(usize, 1), testing.captured.calls);
    try std.testing.expectEqual(@as(usize, 1), HookState.panic_calls);

    report(error.OutOfMemory, .{ .class_name = "Cache", .method_name = "alloc" });
    try std.testing.expectEqual(@as(usize, 2), testing.captured.calls);
    try std.testing.expectEqual(@as(usize, 2), HookState.panic_calls);
    try std.testing.expectEqual(@as(?anyerror, error.OutOfMemory), HookState.last_panic_err);

    // context.policy has higher priority than the handler
    report(error.OutOfMemory, .{
        .class_name = "Cache",
        .method_name = "try_alloc",
        .policy = .silent_default,
    });
    try std.testing.expectEqual(@as(usize, 2), testing.captured.calls);
    try std.testing.expectEqual(@as(usize, 2), HookState.panic_calls);
    try std.testing.expectEqual(error.OutOfMemory, takeLastError().?.err);

    // 4) Global policy read/write round trip
    const prev_global = setGlobalPolicy(.silent_default);
    defer _ = setGlobalPolicy(prev_global);
    try std.testing.expectEqual(Policy.silent_default, globalPolicy());
    _ = setThreadPolicy(null);
    try std.testing.expectEqual(Policy.silent_default, effectivePolicy());
}

const std = @import("std");
