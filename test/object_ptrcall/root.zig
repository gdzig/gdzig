//! Real object argument slots are produced by a GDScript compiler that has finished initialization.
//! Other object-binding tests still run during extension initialization, so the ClassDB registration level is unchanged.

pub fn register(registry: *gdzig.extension.Registry) void {
    const class = registry.createClass(SlotProbe, {}, .auto);
    class.addMethod("accept_node", .auto);
    class.addMethod("require_node", .auto);
    class.addMethod("null_node", .auto);
    class.addMethod("echo_peer", .auto);
    class.addMethod("note_required", .auto);
    class.addMethod("accept_resource", .auto);
    class.addMethod("note_required_resource", .auto);
}

const SlotProbe = struct {
    base: *Node,
    required_calls: usize = 0,

    pub fn create() !*SlotProbe {
        const self = try allocator.create(SlotProbe);
        self.* = .{ .base = Node.init() };
        self.base.setInstance(SlotProbe, self);
        return self;
    }

    pub fn destroy(self: *SlotProbe) void {
        allocator.destroy(self);
    }

    pub fn acceptNode(_: *SlotProbe, node: ?*Node) bool {
        return node != null;
    }

    pub fn requireNode(_: *SlotProbe, node: *Node) *Node {
        return node;
    }

    pub fn nullNode(_: *SlotProbe) ?*Node {
        return null;
    }

    pub fn echoPeer(_: *SlotProbe, other: ?*SlotProbe) ?*SlotProbe {
        return other;
    }

    pub fn noteRequired(self: *SlotProbe, node: *Node) void {
        _ = node;
        self.required_calls += 1;
    }

    pub fn acceptResource(_: *SlotProbe, resource: ?*Resource) bool {
        return resource != null;
    }

    pub fn noteRequiredResource(self: *SlotProbe, resource: *Resource) void {
        _ = resource;
        self.required_calls += 1;
    }

};

test "A real GDScript static call round-trips nodes and custom instances and preserves nullable arguments" {
    gdzig.testing.loadModule(@This());
    const receiver = try SlotProbe.create();
    defer receiver.base.destroy();
    const peer = try SlotProbe.create();
    defer peer.base.destroy();
    const node = Node.init();
    defer node.destroy();

    // The GDScript compiler builds the real ptrcall argument slots. Do not rely only on addresses constructed by hand on the Zig side.
    var script = gdzig.adoptRef(gdzig.class.GdScript.init());
    defer script.deinit();
    var source = try String.fromUtf8(
        \\extends Node
        \\func check_slots(target: SlotProbe, other: SlotProbe, input: Node) -> bool:
        \\    var empty: Node = null
        \\    var no_peer: SlotProbe = null
        \\    if not target.accept_node(input) or target.accept_node(empty):
        \\        return false
        \\    if target.require_node(input) != input or target.null_node() != null:
        \\        return false
        \\    return target.echo_peer(other) == other and target.echo_peer(no_peer) == null
    );
    defer source.deinit();
    script.get().setSourceCode(source);
    try testing.expectEqual(gdzig.global.Error.ok, script.get().reload(.{}));
    const host = Node.init();
    defer host.destroy();
    const script_var = Variant.init(*gdzig.class.GdScript, script.get());
    defer script_var.deinit();
    Object.upcast(host).setScript(script_var);
    const result = host.call(.fromComptimeLatin1("check_slots"), .{ receiver.base, peer.base, node });
    defer result.deinit();
    try testing.expect(result.as(bool) orelse false);
}


test "typed GDScript null object variables do not crash ptrcall" {
    gdzig.testing.loadModule(@This());
    const receiver = try SlotProbe.create();
    defer receiver.base.destroy();
    const node = Node.init();
    defer node.destroy();
    var resource = gdzig.adoptRef(Resource.init());
    defer resource.deinit();

    var script = gdzig.adoptRef(gdzig.class.GdScript.init());
    defer script.deinit();
    var source = try String.fromUtf8(
        \\extends Node
        \\func check_typed_null(target: SlotProbe, input: Node, res: Resource) -> bool:
        \\    var declared_empty: Node
        \\    var assigned_empty: Node = null
        \\    var declared_empty_res: Resource
        \\    var assigned_empty_res: Resource = null
        \\    if target.accept_node(declared_empty):
        \\        return false
        \\    if target.accept_node(assigned_empty):
        \\        return false
        \\    if target.accept_node(null):
        \\        return false
        \\    if target.accept_resource(declared_empty_res):
        \\        return false
        \\    if target.accept_resource(assigned_empty_res):
        \\        return false
        \\    if target.accept_resource(null):
        \\        return false
        \\    target.note_required(input)
        \\    target.note_required_resource(res)
        \\    return target.accept_node(input) and target.accept_resource(res)
    );
    defer source.deinit();
    script.get().setSourceCode(source);
    try testing.expectEqual(gdzig.global.Error.ok, script.get().reload(.{}));
    const host = Node.init();
    defer host.destroy();
    const script_var = Variant.init(*gdzig.class.GdScript, script.get());
    defer script_var.deinit();
    Object.upcast(host).setScript(script_var);
    const result = host.call(.fromComptimeLatin1("check_typed_null"), .{ receiver.base, node, resource.get() });
    defer result.deinit();
    try testing.expect(result.as(bool) orelse false);
    try testing.expectEqual(@as(usize, 2), receiver.required_calls);
}



test "null ptrcall slot pointers are safe for nullable and required objects" {
    gdzig.testing.loadModule(@This());
    const receiver = try SlotProbe.create();
    defer receiver.base.destroy();

    const Methods = gdzig.extension.testing.MethodConfig(SlotProbe);
    const accept = Methods.fromName("accept_node", "acceptNode", .{});
    const require = Methods.fromName("note_required", "noteRequired", .{});

    // A declared but empty typed GDScript object can make the slot pointer itself null.
    const missing_slot = [_]?*const anyopaque{null};
    var accepted: u8 = 1;
    accept.ptr_call.?(receiver, @ptrCast(&missing_slot), @ptrCast(&accepted));
    try testing.expectEqual(@as(u8, 0), accepted);

    const before = receiver.required_calls;
    require.ptr_call.?(receiver, @ptrCast(&missing_slot), null);
    try testing.expectEqual(before, receiver.required_calls);

    const node = Node.init();
    defer node.destroy();
    const node_slot = [_]?*const anyopaque{@ptrCast(&node)};
    require.ptr_call.?(receiver, @ptrCast(&node_slot), null);
    try testing.expectEqual(before + 1, receiver.required_calls);
}

const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const allocator = gdzig.testing.allocator;
const Node = gdzig.class.Node;
const Object = gdzig.class.Object;
const Resource = gdzig.class.Resource;
const String = gdzig.builtin.String;
const Variant = gdzig.builtin.Variant;
