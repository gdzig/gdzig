//! Godot 4.8 integration tests for virtual function and ptrcall error reporting
//! within Godot's fixed C ABI.

pub fn register(r: *gdzig.extension.Registry) void {
    const node_cls = r.createClass(FallibleNode, {}, .auto);
    node_cls.addMethod("fallible_void", .auto);
    node_cls.addMethod("fallible_int", .auto);
    node_cls.addMethod("fallible_array", .auto);

    _ = r.createClass(FallibleControl, {}, .auto);
    _ = r.createClass(OnReadyFallibleNode, {}, .auto);
}

fn ensureRegistered() void {
    const S = struct {
        var done: bool = false;
    };
    if (!S.done) {
        S.done = true;
        gdzig.testing.loadModule(@This());
    }
}

const FallibleNode = struct {
    base: *Node,
    fail_enter: bool = false,
    fail_ready: bool = false,
    fail_warnings: bool = false,
    fail_method: bool = false,
    ready_ran: usize = 0,

    pub fn create() !*FallibleNode {
        const self = try allocator.create(FallibleNode);
        self.* = .{ .base = Node.init() };
        self.base.setInstance(FallibleNode, self);
        return self;
    }

    pub fn destroy(self: *FallibleNode) void {
        self.base.destroy();
        allocator.destroy(self);
    }

    pub fn _enterTree(self: *FallibleNode) !void {
        if (self.fail_enter) return error.EnterTreeFailed;
    }

    pub fn _ready(self: *FallibleNode) !void {
        self.ready_ran += 1;
        if (self.fail_ready) return error.ReadyInitFailed;
    }

    pub fn _getConfigurationWarnings(self: *FallibleNode) !PackedStringArray {
        if (self.fail_warnings) return error.WarningScanFailed;
        var list: PackedStringArray = .init();
        var msg: String = .fromLatin1("all good");
        defer msg.deinit();
        _ = list.append(msg);
        return list;
    }

    pub fn fallibleVoid(self: *FallibleNode) !void {
        if (self.fail_method) return error.MethodVoidFailed;
    }

    pub fn fallibleInt(self: *FallibleNode, x: i64) !i64 {
        if (self.fail_method) return error.MethodIntFailed;
        return x + 10;
    }

    pub fn fallibleArray(self: *FallibleNode) !Array {
        if (self.fail_method) return error.MethodArrayFailed;
        var arr: Array = .init();
        arr.append(.init(i64, 99));
        return arr;
    }
};

const FallibleControl = struct {
    base: *Control,
    fail_size: bool = false,
    fail_tooltip: bool = false,

    pub fn create() !*FallibleControl {
        const self = try allocator.create(FallibleControl);
        self.* = .{ .base = Control.init() };
        self.base.setInstance(FallibleControl, self);
        return self;
    }

    pub fn destroy(self: *FallibleControl) void {
        self.base.destroy();
        allocator.destroy(self);
    }

    pub fn _getMinimumSize(self: *FallibleControl) !Vector2 {
        if (self.fail_size) return error.LayoutBroken;
        return .initXY(120.0, 45.0);
    }

    pub fn _getTooltip(self: *FallibleControl, at_position: Vector2) !String {
        if (self.fail_tooltip) return error.TooltipBroken;
        if (at_position.x >= 0.0) return .fromLatin1("ok_tip");
        return .fromLatin1("neg_tip");
    }
};

const OnReadyFallibleNode = struct {
    base: *Node,
    child: gdzig.OnReady(Node) = .init("Child"),
    fail_ready: bool = true,
    saw_child: ?*Node = null,

    pub fn create() !*OnReadyFallibleNode {
        const self = try allocator.create(OnReadyFallibleNode);
        self.* = .{ .base = Node.init() };
        self.base.setInstance(OnReadyFallibleNode, self);
        return self;
    }

    pub fn destroy(self: *OnReadyFallibleNode) void {
        self.base.destroy();
        allocator.destroy(self);
    }

    pub fn _ready(self: *OnReadyFallibleNode) !void {
        self.saw_child = self.child.value;
        if (self.fail_ready) return error.OnReadyPostCheckFailed;
    }
};

const SinkCapture = struct {
    var calls: usize = 0;
    var editor_notify_seen: bool = false;
    var last_desc_buf: [256]u8 = undefined;
    var last_desc_len: usize = 0;

    fn reset() void {
        calls = 0;
        editor_notify_seen = false;
        last_desc_len = 0;
    }

    fn record(
        description: [*:0]const u8,
        _: [*:0]const u8,
        _: [*:0]const u8,
        _: [*:0]const u8,
        _: i32,
        editor_notify: bool,
    ) void {
        calls += 1;
        editor_notify_seen = editor_notify;
        const desc = std.mem.span(description);
        last_desc_len = @min(desc.len, last_desc_buf.len);
        @memcpy(last_desc_buf[0..last_desc_len], desc[0..last_desc_len]);
    }
};

test "error-returning _enterTree and _ready virtuals capture errors via real SceneTree without crashing Godot" {
    ensureRegistered();

    SinkCapture.reset();
    virtual_error.clearLastError();
    const prev_sink = virtual_error.setThreadSink(&SinkCapture.record);
    defer _ = virtual_error.setThreadSink(prev_sink);

    const node = try FallibleNode.create();
    defer node.destroy();
    node.fail_ready = true;

    const tree = gdzig.class.downcast(*gdzig.class.SceneTree, gdzig.class.Engine.getMainLoop()) orelse return error.NoSceneTree;
    const root = tree.getRoot() orelse return error.NoRoot;
    root.addChild(node.base, .{});
    defer root.removeChild(node.base);

    try testing.expectEqual(@as(usize, 1), node.ready_ran);
    try testing.expectEqual(@as(usize, 1), SinkCapture.calls);
    try testing.expect(SinkCapture.editor_notify_seen);
    try testing.expectEqualStrings("error.ReadyInitFailed", SinkCapture.last_desc_buf[0..SinkCapture.last_desc_len]);

    const rec = virtual_error.takeLastError() orelse return error.MissingErrorRecord;
    try testing.expectEqual(error.ReadyInitFailed, rec.err);
    try testing.expectEqualStrings("_ready", rec.method_name);
    try testing.expect(virtual_error.lastError() == null);

    // Also confirm forwarding directly to Godot's real print_error_with_message sink does not crash.
    _ = virtual_error.setThreadSink(null);
    node.fail_ready = false;
    node.fail_enter = true;
    root.removeChild(node.base);
    root.addChild(node.base, .{});
    const rec2 = virtual_error.takeLastError() orelse return error.MissingErrorRecord;
    try testing.expectEqual(error.EnterTreeFailed, rec2.err);
    try testing.expectEqualStrings("_enterTree", rec2.method_name);
}

test "error-returning Control and container virtuals return ABI-safe defaults on error and values on success" {
    ensureRegistered();

    SinkCapture.reset();
    virtual_error.clearLastError();
    const prev_sink = virtual_error.setThreadSink(&SinkCapture.record);
    defer _ = virtual_error.setThreadSink(prev_sink);

    // Control._getMinimumSize (!Vector2) and Control._hasPoint (!bool)
    const ctrl = try FallibleControl.create();
    defer ctrl.destroy();

    ctrl.fail_size = true;
    const default_size = ctrl.base.getMinimumSize();
    try testing.expectEqual(@as(f32, 0.0), default_size.x);
    try testing.expectEqual(@as(f32, 0.0), default_size.y);
    try testing.expectEqual(error.LayoutBroken, virtual_error.takeLastError().?.err);

    ctrl.fail_size = false;
    const ok_size = ctrl.base.getMinimumSize();
    try testing.expectEqual(@as(f32, 120.0), ok_size.x);
    try testing.expectEqual(@as(f32, 45.0), ok_size.y);
    try testing.expect(virtual_error.lastError() == null);

    ctrl.fail_tooltip = true;
    var fail_tip = ctrl.base.getTooltip(.{ .at_position = .initXY(5.0, 5.0) });
    defer fail_tip.deinit();
    try testing.expectEqual(@as(i64, 0), fail_tip.length());
    try testing.expectEqual(error.TooltipBroken, virtual_error.takeLastError().?.err);

    ctrl.fail_tooltip = false;
    var ok_tip = ctrl.base.getTooltip(.{ .at_position = .initXY(5.0, 5.0) });
    defer ok_tip.deinit();
    var tip_buf: [32]u8 = undefined;
    try testing.expectEqualStrings("ok_tip", ok_tip.toLatin1Buf(&tip_buf));
    try testing.expect(virtual_error.lastError() == null);

    // Node._getConfigurationWarnings (!PackedStringArray): verify VTable safeDefault
    // produces a valid initialized empty PackedStringArray that Godot can safely destroy.
    const node = try FallibleNode.create();
    defer node.destroy();

    const NodeVTable = Node.VTable.extend(FallibleNode, .{"_getConfigurationWarnings"});
    const get_warnings_fn = NodeVTable.get("_get_configuration_warnings") orelse return error.MissingVirtual;
    var no_args: [0]gdzig.c.GDExtensionConstTypePtr = .{};

    node.fail_warnings = true;
    var empty_arr: PackedStringArray = undefined;
    get_warnings_fn(@ptrCast(node), &no_args, @ptrCast(&empty_arr));
    defer empty_arr.deinit();
    try testing.expectEqual(@as(i64, 0), empty_arr.size());
    try testing.expectEqual(error.WarningScanFailed, virtual_error.takeLastError().?.err);

    node.fail_warnings = false;
    var ok_arr: PackedStringArray = undefined;
    get_warnings_fn(@ptrCast(node), &no_args, @ptrCast(&ok_arr));
    defer ok_arr.deinit();
    try testing.expectEqual(@as(i64, 1), ok_arr.size());
    try testing.expect(virtual_error.lastError() == null);
}

test "error-returning bound methods work across varcall and ptrcall with safe defaults" {
    ensureRegistered();

    SinkCapture.reset();
    virtual_error.clearLastError();
    const prev_sink = virtual_error.setThreadSink(&SinkCapture.record);
    defer _ = virtual_error.setThreadSink(prev_sink);

    const node = try FallibleNode.create();
    defer node.destroy();

    // Error paths via Godot varcall.
    node.fail_method = true;
    const void_res = Object.call(.upcast(node), .fromComptimeLatin1("fallible_void"), .{});
    defer void_res.deinit();
    try testing.expectEqual(error.MethodVoidFailed, virtual_error.takeLastError().?.err);

    const int_res = Object.call(.upcast(node), .fromComptimeLatin1("fallible_int"), .{@as(i64, 5)});
    defer int_res.deinit();
    try testing.expectEqual(@as(i64, 0), int_res.as(i64).?);
    try testing.expectEqual(error.MethodIntFailed, virtual_error.takeLastError().?.err);

    const arr_res = Object.call(.upcast(node), .fromComptimeLatin1("fallible_array"), .{});
    defer arr_res.deinit();
    var safe_arr = arr_res.as(Array).?;
    defer safe_arr.deinit();
    try testing.expectEqual(@as(i64, 0), safe_arr.size());
    try testing.expectEqual(error.MethodArrayFailed, virtual_error.takeLastError().?.err);

    // Ptrcall error & success paths.
    const cfg = gdzig.extension.testing.MethodConfig(FallibleNode).fromName("fallible_int", "fallibleInt", .{});
    const arg: i64 = 32;
    var out_slot: i64 = 999;
    cfg.ptr_call.?(node, &.{@ptrCast(&arg)}, @ptrCast(&out_slot));
    try testing.expectEqual(@as(i64, 0), out_slot);
    try testing.expectEqual(error.MethodIntFailed, virtual_error.takeLastError().?.err);

    node.fail_method = false;
    cfg.ptr_call.?(node, &.{@ptrCast(&arg)}, @ptrCast(&out_slot));
    try testing.expectEqual(@as(i64, 42), out_slot);
    try testing.expect(virtual_error.lastError() == null);
}

test "OnReady fields compose cleanly with error-returning _ready virtual" {
    ensureRegistered();

    SinkCapture.reset();
    virtual_error.clearLastError();
    const prev_sink = virtual_error.setThreadSink(&SinkCapture.record);
    defer _ = virtual_error.setThreadSink(prev_sink);

    const node = try OnReadyFallibleNode.create();
    defer node.destroy();

    const child = Node.init();
    child.setName(.fromComptimeLatin1("Child"));
    node.base.addChild(child, .{});

    node.base.notification(Node.NOTIFICATION_READY, .{});
    try testing.expectEqual(@as(?*Node, child), node.saw_child);
    try testing.expectEqual(error.OnReadyPostCheckFailed, virtual_error.takeLastError().?.err);
}

test "configurable virtual_error policies control Godot sink logging and panic hook" {
    ensureRegistered();

    const PanicCapture = struct {
        var calls: usize = 0;
        var last_err: ?anyerror = null;
        fn onPanic(rec: virtual_error.ErrorRecord) void {
            calls += 1;
            last_err = rec.err;
        }
        fn route(err: anyerror, _: virtual_error.ErrorContext) virtual_error.Policy {
            return if (err == error.MethodIntFailed) .panic else .silent_default;
        }
    };

    SinkCapture.reset();
    virtual_error.clearLastError();
    PanicCapture.calls = 0;
    PanicCapture.last_err = null;

    const prev_sink = virtual_error.setThreadSink(&SinkCapture.record);
    defer _ = virtual_error.setThreadSink(prev_sink);
    const prev_pol = virtual_error.setThreadPolicy(null);
    defer _ = virtual_error.setThreadPolicy(prev_pol);
    const prev_handler = virtual_error.setThreadHandler(null);
    defer _ = virtual_error.setThreadHandler(prev_handler);
    const prev_panic = virtual_error.setThreadPanicHook(&PanicCapture.onPanic);
    defer _ = virtual_error.setThreadPanicHook(prev_panic);

    const node = try FallibleNode.create();
    defer node.destroy();
    node.fail_method = true;

    // silent_default: still returns the safe default and records lastError, but does not send the error to the Godot sink
    _ = virtual_error.setThreadPolicy(.silent_default);
    const silent_ret = Object.call(.upcast(node), .fromComptimeLatin1("fallible_int"), .{@as(i64, 1)});
    defer silent_ret.deinit();
    try testing.expectEqual(@as(i64, 0), silent_ret.as(i64).?);
    try testing.expectEqual(@as(usize, 0), SinkCapture.calls);
    try testing.expectEqual(error.MethodIntFailed, virtual_error.takeLastError().?.err);

    // The dynamic handler silences MethodVoidFailed and upgrades MethodIntFailed to panic
    _ = virtual_error.setThreadPolicy(.log_and_default);
    _ = virtual_error.setThreadHandler(&PanicCapture.route);
    const void_ret = Object.call(.upcast(node), .fromComptimeLatin1("fallible_void"), .{});
    defer void_ret.deinit();
    try testing.expectEqual(@as(usize, 0), SinkCapture.calls);
    try testing.expectEqual(@as(usize, 0), PanicCapture.calls);

    const panic_ret = Object.call(.upcast(node), .fromComptimeLatin1("fallible_int"), .{@as(i64, 2)});
    defer panic_ret.deinit();
    try testing.expectEqual(@as(usize, 1), SinkCapture.calls);
    try testing.expectEqual(@as(usize, 1), PanicCapture.calls);
    try testing.expectEqual(@as(?anyerror, error.MethodIntFailed), PanicCapture.last_err);
}

test "Godot String direct UTF-8 comparison, ordering, prefix/suffix, and ASCII ignore-case" {
    var ascii: String = .fromLatin1("res://scenes/changan/market_gate.tscn");
    defer ascii.deinit();
    try testing.expect(ascii.eqlUtf8("res://scenes/changan/market_gate.tscn"));
    try testing.expect(!ascii.eqlUtf8("res://scenes/changan/market_gate.tres"));
    try testing.expect(ascii.eqlAsciiIgnoreCase("RES://Scenes/ChangAn/MARKET_GATE.TSCN"));
    try testing.expect(ascii.startsWithUtf8("res://scenes/changan/"));
    try testing.expect(ascii.endsWithUtf8(".tscn"));
    try testing.expect(!ascii.endsWithUtf8(".glb"));
    try testing.expectEqual(std.math.Order.eq, ascii.orderUtf8("res://scenes/changan/market_gate.tscn"));
    try testing.expectEqual(std.math.Order.lt, ascii.orderUtf8("res://scenes/changan/market_gate.tscz"));
    try testing.expectEqual(std.math.Order.gt, ascii.orderUtf8("res://scenes/changan/market_gate.tsc"));

    var cjk = try String.fromUtf8("\u{957F}\u{5B89}\u{897F}\u{5E02}-\u{8336}\u{697C}-\u{1F3EE}");
    defer cjk.deinit();
    try testing.expect(cjk.eqlUtf8("\u{957F}\u{5B89}\u{897F}\u{5E02}-\u{8336}\u{697C}-\u{1F3EE}"));
    try testing.expect(!cjk.eqlUtf8("\u{957F}\u{5B89}\u{4E1C}\u{5E02}-\u{8336}\u{697C}-\u{1F3EE}"));
    try testing.expect(cjk.startsWithUtf8("\u{957F}\u{5B89}\u{897F}\u{5E02}-"));
    try testing.expect(cjk.endsWithUtf8("\u{8336}\u{697C}-\u{1F3EE}"));
    try testing.expectEqual(std.math.Order.eq, cjk.orderUtf8("\u{957F}\u{5B89}\u{897F}\u{5E02}-\u{8336}\u{697C}-\u{1F3EE}"));
    try testing.expect(!cjk.eqlUtf8(&[_]u8{ 0xE9, 0x95 }));

    var empty_s: String = .fromLatin1("");
    defer empty_s.deinit();
    try testing.expect(empty_s.eqlUtf8(""));
    try testing.expect(empty_s.startsWithUtf8(""));
    try testing.expect(empty_s.endsWithUtf8(""));
    try testing.expect(!empty_s.eqlUtf8("x"));
}

const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const allocator = gdzig.testing.allocator;
const virtual_error = gdzig.extension.virtual_error;
const Array = gdzig.builtin.Array;
const Control = gdzig.class.Control;
const Node = gdzig.class.Node;
const Object = gdzig.class.Object;
const PackedStringArray = gdzig.builtin.PackedStringArray;
const String = gdzig.builtin.String;
const Vector2 = gdzig.builtin.Vector2;
