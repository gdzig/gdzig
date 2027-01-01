pub fn register(r: *gdzig.extension.Registry) void {
    r.addClass(NullableResource, {}, .auto);
    r.addClass(DuplicableNode, {}, .auto);
    const class = r.createClass(NullableObjectNode, {}, .auto);
    class.addMethod("accept_node", .auto);
    class.addMethod("echo_peer", .auto);
    class.addMethod("null_node", .auto);
    class.addMethod("accept_resource", .auto);
    class.addMethod("echo_resource", .auto);
    class.addMethod("require_node", .auto);
    class.addMethod("require_resource", .auto);
    class.addMethod("scaled_add", .auto);
}

fn ensureRegistered() void {
    const State = struct {
        var done = false;
    };
    if (!State.done) {
        State.done = true;
        gdzig.testing.loadModule(@This());
    }
}

const NullableObjectNode = struct {
    base: *Node,

    pub fn create() !*NullableObjectNode {
        const self = try allocator.create(NullableObjectNode);
        self.* = .{ .base = .init() };
        self.base.setInstance(NullableObjectNode, self);
        return self;
    }

    pub fn destroy(self: *NullableObjectNode) void {
        allocator.destroy(self);
    }

    pub fn acceptNode(self: *NullableObjectNode, node: ?*Node) bool {
        _ = self;
        return node != null;
    }

    pub fn echoPeer(self: *NullableObjectNode, other: ?*NullableObjectNode) ?*NullableObjectNode {
        _ = self;
        return other;
    }

    pub fn nullNode(self: *NullableObjectNode) ?*Node {
        _ = self;
        return null;
    }

    pub fn acceptResource(self: *NullableObjectNode, resource: ?*NullableResource) bool {
        _ = self;
        return resource != null;
    }

    pub fn echoResource(self: *NullableObjectNode, resource: ?*NullableResource) ?*NullableResource {
        _ = self;
        return resource;
    }

    pub fn requireNode(self: *NullableObjectNode, node: *Node) *Node {
        _ = self;
        return node;
    }

    pub fn requireResource(self: *NullableObjectNode, resource: *NullableResource) *NullableResource {
        _ = self;
        return resource;
    }

    pub fn scaledAdd(self: *NullableObjectNode, a: i64, b: f64) f64 {
        _ = self;
        return @as(f64, @floatFromInt(a)) + b;
    }
};

const NullableResource = struct {
    base: *Resource,
    var destructions: usize = 0;

    pub fn create() !*NullableResource {
        const self = try allocator.create(NullableResource);
        self.* = .{ .base = .init() };
        self.base.setInstance(NullableResource, self);
        return self;
    }

    pub fn destroy(self: *NullableResource) void {
        destructions += 1;
        allocator.destroy(self);
    }
};

const DuplicableNode = struct {
    base: *Node,
    var destructions: usize = 0;

    pub fn create() !*DuplicableNode {
        const self = try allocator.create(DuplicableNode);
        self.* = .{ .base = .init() };
        self.base.setInstance(DuplicableNode, self);
        return self;
    }

    pub fn destroy(self: *DuplicableNode) void {
        destructions += 1;
        allocator.destroy(self);
    }
};

fn releaseCustomResource(res: *Resource) void {
    const owner = Variant.init(*Resource, res);
    _ = res.unreference();
    owner.deinit();
}

test "bound methods accept and return nullable object pointers" {
    ensureRegistered();

    const receiver = try NullableObjectNode.create();
    defer receiver.base.destroy();

    const rejected = Object.call(.upcast(receiver), .fromComptimeLatin1("accept_node"), .{@as(?*Node, null)});
    defer rejected.deinit();
    try testing.expect(!rejected.as(bool).?);

    const node = Node.init();
    defer node.destroy();
    const accepted = Object.call(.upcast(receiver), .fromComptimeLatin1("accept_node"), .{@as(?*Node, node)});
    defer accepted.deinit();
    try testing.expect(accepted.as(bool).?);

    const returned = Object.call(.upcast(receiver), .fromComptimeLatin1("null_node"), .{});
    defer returned.deinit();
    try testing.expectEqual(Variant.Tag.nil, returned.tag);
    const nullable = returned.as(?*Node);
    try testing.expect(nullable != null);
    try testing.expect(nullable.? == null);
}

test "ptrcall accepts and returns nullable extension RefCounted pointers" {
    ensureRegistered();

    const receiver = try NullableObjectNode.create();
    defer receiver.base.destroy();
    const resource = try NullableResource.create();
    defer resource.base.destroy();

    const accept_config = gdzig.extension.testing.MethodConfig(NullableObjectNode).fromName(
        "accept_resource",
        "acceptResource",
        .{},
    );

    var resource_ref: ?*anyopaque = null;
    gdzig.raw.refSetObject(@ptrCast(&resource_ref), @ptrCast(resource.base));
    defer gdzig.raw.refSetObject(@ptrCast(&resource_ref), null);

    const resource_args = [_]?*const anyopaque{@ptrCast(&resource_ref)};
    var accepted: u8 = 0;
    accept_config.ptr_call.?(receiver, @ptrCast(&resource_args), @ptrCast(&accepted));
    try testing.expectEqual(@as(u8, 1), accepted);

    var null_ref: ?*anyopaque = null;
    const null_args = [_]?*const anyopaque{@ptrCast(&null_ref)};
    accepted = 1;
    accept_config.ptr_call.?(receiver, @ptrCast(&null_args), @ptrCast(&accepted));
    try testing.expectEqual(@as(u8, 0), accepted);

    const echo_config = gdzig.extension.testing.MethodConfig(NullableObjectNode).fromName(
        "echo_resource",
        "echoResource",
        .{},
    );

    var returned_ref: ?*anyopaque = null;
    echo_config.ptr_call.?(receiver, @ptrCast(&resource_args), @ptrCast(&returned_ref));
    defer gdzig.raw.refSetObject(@ptrCast(&returned_ref), null);
    try testing.expectEqual(@as(?*anyopaque, @ptrCast(resource.base)), gdzig.raw.refGetObject(@ptrCast(&returned_ref)));

    gdzig.raw.refSetObject(@ptrCast(&returned_ref), null);
    echo_config.ptr_call.?(receiver, @ptrCast(&null_args), @ptrCast(&returned_ref));
    try testing.expect(gdzig.raw.refGetObject(@ptrCast(&returned_ref)) == null);
}

test "ptrcall accepts and returns nullable non-RefCounted object pointers" {
    ensureRegistered();

    const receiver = try NullableObjectNode.create();
    defer receiver.base.destroy();
    const node = Node.init();
    defer node.destroy();

    const accept_config = gdzig.extension.testing.MethodConfig(NullableObjectNode).fromName(
        "accept_node",
        "acceptNode",
        .{},
    );

    // The engine passes the storage address of the node pointer. A null value still occupies a valid slot.
    const node_args = [_]?*const anyopaque{@ptrCast(&node)};
    var accepted: u8 = 0;
    accept_config.ptr_call.?(receiver, @ptrCast(&node_args), @ptrCast(&accepted));
    try testing.expectEqual(@as(u8, 1), accepted);

    const empty_node: ?*Node = null;
    const null_args = [_]?*const anyopaque{@ptrCast(&empty_node)};
    accepted = 1;
    accept_config.ptr_call.?(receiver, @ptrCast(&null_args), @ptrCast(&accepted));
    try testing.expectEqual(@as(u8, 0), accepted);

    const null_config = gdzig.extension.testing.MethodConfig(NullableObjectNode).fromName(
        "null_node",
        "nullNode",
        .{},
    );

    var returned_ptr: ?*Node = node;
    null_config.ptr_call.?(receiver, @ptrCast(&[_]?*const anyopaque{}), @ptrCast(&returned_ptr));
    try testing.expect(returned_ptr == null);
}


test "required object metadata, ClassDB class names, and null rejection on non-nullable params" {
    ensureRegistered();

    const Meta = gdzig.class.ClassDb.MethodArgumentMetadata;
    const req_node_cfg = gdzig.extension.testing.MethodConfig(NullableObjectNode).fromName("require_node", "requireNode", .{});
    try testing.expectEqual(Meta.object_is_required, req_node_cfg.argument_metadata[0]);
    try testing.expectEqual(Meta.object_is_required, req_node_cfg.return_value_metadata);

    const opt_node_cfg = gdzig.extension.testing.MethodConfig(NullableObjectNode).fromName("accept_node", "acceptNode", .{});
    try testing.expectEqual(Meta.none, opt_node_cfg.argument_metadata[0]);
    try testing.expectEqual(Meta.none, opt_node_cfg.return_value_metadata);

    const req_res_cfg = gdzig.extension.testing.MethodConfig(NullableObjectNode).fromName("require_resource", "requireResource", .{});
    try testing.expectEqual(Meta.object_is_required, req_res_cfg.argument_metadata[0]);
    try testing.expectEqual(Meta.object_is_required, req_res_cfg.return_value_metadata);

    const scalar_cfg = gdzig.extension.testing.MethodConfig(NullableObjectNode).fromName("scaled_add", "scaledAdd", .{});
    try testing.expectEqual(Meta.int_is_int64, scalar_cfg.argument_metadata[0]);
    try testing.expectEqual(Meta.real_is_double, scalar_cfg.argument_metadata[1]);
    try testing.expectEqual(Meta.real_is_double, scalar_cfg.return_value_metadata);

    // Check the object argument and return class_name reflected by ClassDB, for both engine classes and custom classes.
    var methods = gdzig.class.ClassDb.classGetMethodList(.fromType(NullableObjectNode), .{ .no_inheritance = true });
    defer methods.deinit();

    var saw_require_node = false;
    var saw_require_res = false;
    var key_name: String = .fromLatin1("name");
    defer key_name.deinit();
    var key_args: String = .fromLatin1("args");
    defer key_args.deinit();
    var key_return: String = .fromLatin1("return");
    defer key_return.deinit();
    var key_class_name: String = .fromLatin1("class_name");
    defer key_class_name.deinit();

    for (0..@intCast(methods.size())) |i| {
        const entry_var = methods.get(@intCast(i));
        defer entry_var.deinit();
        var dict = entry_var.as(Dictionary) orelse continue;
        defer dict.deinit();
        const mname_var = dict.get(.wrap(String, &key_name), .{});
        defer mname_var.deinit();
        var mname = mname_var.as(String) orelse continue;
        defer mname.deinit();
        var buf: [64]u8 = undefined;
        const mslice = mname.toLatin1Buf(&buf);

        if (std.mem.eql(u8, mslice, "require_node") or std.mem.eql(u8, mslice, "require_resource")) {
            const expected_cls = if (std.mem.eql(u8, mslice, "require_node")) "Node" else "NullableResource";
            const args_var = dict.get(.wrap(String, &key_args), .{});
            defer args_var.deinit();
            var args_arr = args_var.as(Array) orelse return error.MissingArgs;
            defer args_arr.deinit();
            try testing.expectEqual(@as(i64, 1), args_arr.size());

            const arg0_var = args_arr.get(0);
            defer arg0_var.deinit();
            var arg0_dict = arg0_var.as(Dictionary) orelse return error.MissingArgDict;
            defer arg0_dict.deinit();
            const arg_cls_var = arg0_dict.get(.wrap(String, &key_class_name), .{});
            defer arg_cls_var.deinit();
            var arg_cls = arg_cls_var.as(String) orelse return error.MissingArgClassName;
            defer arg_cls.deinit();
            var cls_buf: [64]u8 = undefined;
            try testing.expectEqualStrings(expected_cls, arg_cls.toLatin1Buf(&cls_buf));

            const ret_var = dict.get(.wrap(String, &key_return), .{});
            defer ret_var.deinit();
            var ret_dict = ret_var.as(Dictionary) orelse return error.MissingReturnDict;
            defer ret_dict.deinit();
            const ret_cls_var = ret_dict.get(.wrap(String, &key_class_name), .{});
            defer ret_cls_var.deinit();
            var ret_cls = ret_cls_var.as(String) orelse return error.MissingReturnClassName;
            defer ret_cls.deinit();
            var ret_buf: [64]u8 = undefined;
            try testing.expectEqualStrings(expected_cls, ret_cls.toLatin1Buf(&ret_buf));

            if (std.mem.eql(u8, mslice, "require_node")) saw_require_node = true else saw_require_res = true;
        }
    }
    try testing.expect(saw_require_node);
    try testing.expect(saw_require_res);

    // Check varcall: a required object argument accepts a valid object and rejects null; a nullable argument allows null.
    const receiver = try NullableObjectNode.create();
    defer gdzig.raw.objectDestroy(receiver.base.ptr());
    const node = Node.init();
    defer node.destroy();

    const ok_res = Object.call(.upcast(receiver), .fromComptimeLatin1("require_node"), .{node});
    defer ok_res.deinit();
    try testing.expectEqual(node, ok_res.as(*Node).?);

    var null_arg = Variant.nil;
    const null_ptr: *const Variant = &null_arg;
    try testing.expectError(
        error.InvalidArgument,
        req_node_cfg.call.?(receiver, &.{null_ptr}),
    );

    const res_obj = try NullableResource.create();
    defer releaseCustomResource(res_obj.base);
    const ok_custom = Object.call(.upcast(receiver), .fromComptimeLatin1("require_resource"), .{res_obj});
    defer ok_custom.deinit();
    try testing.expectEqual(res_obj, ok_custom.as(*NullableResource).?);
    try testing.expectError(
        error.InvalidArgument,
        req_res_cfg.call.?(receiver, &.{null_ptr}),
    );
}

test "duplicateTyped and duplicateAs preserve concrete engine and custom types with zero leaks" {
    ensureRegistered();

    // 1) Engine Resource subclass (StyleBoxFlat): shallow clone, Ref(T) clone, deep clone, and zero leak on a wrong class
    var style = gdzig.adoptRef(StyleBoxFlat.init());
    defer style.deinit();
    style.get().setBgColor(.{ .r = 0.8, .g = 0.3, .b = 0.2, .a = 1.0 });

    var cloned_from_ptr = gdzig.class.duplicateTyped(style.get(), .{}) orelse return error.DuplicateStyleFailed;
    defer cloned_from_ptr.deinit();
    try testing.expect(cloned_from_ptr.get() != style.get());
    try testing.expectEqual(@as(i32, 1), cloned_from_ptr.get().getReferenceCount());
    try testing.expectApproxEqAbs(@as(f32, 0.8), cloned_from_ptr.get().getBgColor().r, 1e-5);
    cloned_from_ptr.get().setBgColor(.{ .r = 0.1, .g = 0.2, .b = 0.3, .a = 1.0 });
    try testing.expectApproxEqAbs(@as(f32, 0.8), style.get().getBgColor().r, 1e-5);

    var cloned_from_ref = gdzig.class.duplicateTyped(style, .{ .deep = true }) orelse return error.DuplicateRefFailed;
    defer cloned_from_ref.deinit();
    try testing.expect(cloned_from_ref.get() != style.get());
    try testing.expectEqual(@as(i32, 1), cloned_from_ref.get().getReferenceCount());

    const base_res: *Resource = .upcast(style.get());
    var cloned_as = gdzig.class.duplicateAs(StyleBoxFlat, base_res, .{}) orelse return error.DuplicateAsStyleFailed;
    defer cloned_as.deinit();
    try testing.expectApproxEqAbs(@as(f32, 0.8), cloned_as.get().getBgColor().r, 1e-5);

    // A wrong-class cast returns null and releases the temporary clone, with no leak.
    try testing.expect(gdzig.class.duplicateAs(PackedScene, base_res, .{}) == null);

    // Godot 4.5+ Resource.duplicateDeep wrapper
    if (gdzig.engine_version.gte(.@"4.5")) {
        var deep_cloned = gdzig.class.duplicateDeepTyped(style, .{}) orelse return error.DuplicateDeepFailed;
        defer deep_cloned.deinit();
        try testing.expect(deep_cloned.get() != style.get());
        try testing.expectEqual(@as(i32, 1), deep_cloned.get().getReferenceCount());
        try testing.expect(gdzig.class.duplicateDeepAs(PackedScene, base_res, .{}) == null);
    }

    // A null pointer or empty Ref safely returns null
    const empty_ref: gdzig.Ref(StyleBoxFlat) = .empty;
    try testing.expect(gdzig.class.duplicateTyped(empty_ref, .{}) == null);
    const null_style: ?*StyleBoxFlat = null;
    try testing.expect(gdzig.class.duplicateTyped(null_style, .{}) == null);

    // 2) Engine Node subclass (Node3d): clone, base-class downcast clone, and automatic destroy on a wrong class
    const node3d = Node3d.init();
    defer node3d.destroy();
    var node_name: StringName = .fromLatin1("dup_origin", false);
    defer node_name.deinit();
    node3d.setName(node_name);

    const cloned_n3d = gdzig.class.duplicateTyped(node3d, .{}) orelse return error.DuplicateNode3dFailed;
    defer cloned_n3d.destroy();
    try testing.expect(cloned_n3d != node3d);

    const base_node: *Node = .upcast(node3d);
    const cloned_as_n3d = gdzig.class.duplicateAs(Node3d, base_node, .{}) orelse return error.DuplicateAsNode3dFailed;
    defer cloned_as_n3d.destroy();
    try testing.expect(cloned_as_n3d != node3d);
    try testing.expect(gdzig.class.duplicateAs(Node2d, base_node, .{}) == null);

    // 3) Custom Zig Node subclass clone, with destroy called automatically on a wrong class and zero leak
    const custom_node = try DuplicableNode.create();
    defer gdzig.raw.objectDestroy(custom_node.base.ptr());
    const custom_node_before = DuplicableNode.destructions;
    const cloned_custom_node = gdzig.class.duplicateTyped(custom_node, .{}) orelse return error.DuplicateCustomNodeFailed;
    try testing.expect(cloned_custom_node != custom_node);
    gdzig.raw.objectDestroy(cloned_custom_node.base.ptr());
    try testing.expectEqual(custom_node_before + 1, DuplicableNode.destructions);

    const mismatch_node_before = DuplicableNode.destructions;
    try testing.expect(gdzig.class.duplicateAs(Node3d, Node.upcast(custom_node), .{}) == null);
    try testing.expectEqual(mismatch_node_before + 1, DuplicableNode.destructions);

    // 4) Custom Zig Resource subclass clone, destroyed automatically on a wrong class with zero leak
    if (gdzig.engine_version.gte(.@"4.7")) {
        const custom_res = try NullableResource.create();
        defer releaseCustomResource(custom_res.base);
        const res_before = NullableResource.destructions;
        const cloned_custom_res = gdzig.class.duplicateTyped(custom_res, .{}) orelse return error.DuplicateCustomResFailed;
        try testing.expect(cloned_custom_res != custom_res);
        try testing.expectEqual(@as(i32, 1), cloned_custom_res.base.getReferenceCount());
        releaseCustomResource(cloned_custom_res.base);
        try testing.expectEqual(res_before + 1, NullableResource.destructions);

        const mismatch_res_before = NullableResource.destructions;
        try testing.expect(gdzig.class.duplicateAs(StyleBoxFlat, Resource.upcast(custom_res), .{}) == null);
        try testing.expectEqual(mismatch_res_before + 1, NullableResource.destructions);
    }
}

test "A wrong class or an empty required-argument slot does not call the extension method or overwrite the return slot" {
    ensureRegistered();
    const receiver = try NullableObjectNode.create();
    defer receiver.base.destroy();
    const plain = Node.init();
    defer plain.destroy();
    const Methods = gdzig.extension.testing.MethodConfig(NullableObjectNode);
    const require = Methods.fromName("require_node", "requireNode", .{});
    const echo = Methods.fromName("echo_peer", "echoPeer", .{});
    const empty: ?*Node = null;
    var result: ?*Node = receiver.base;
    require.ptr_call.?(receiver, &.{@ptrCast(&empty)}, @ptrCast(&result));
    try testing.expectEqual(@as(?*Node, receiver.base), result);
    echo.ptr_call.?(receiver, &.{@ptrCast(&plain)}, @ptrCast(&result));
    try testing.expectEqual(@as(?*Node, receiver.base), result);
    const other = try NullableObjectNode.create();
    defer other.base.destroy();
    echo.ptr_call.?(receiver, &.{@ptrCast(&other.base)}, @ptrCast(&result));
    try testing.expectEqual(@as(?*Node, other.base), result);
    echo.ptr_call.?(receiver, &.{@ptrCast(&empty)}, @ptrCast(&result));
    try testing.expect(result == null);
}


const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const allocator = gdzig.testing.allocator;
const Array = gdzig.builtin.Array;
const Dictionary = gdzig.builtin.Dictionary;
const Node = gdzig.class.Node;
const Node2d = gdzig.class.Node2d;
const Node3d = gdzig.class.Node3d;
const Object = gdzig.class.Object;
const PackedScene = gdzig.class.PackedScene;
const Resource = gdzig.class.Resource;
const String = gdzig.builtin.String;
const StringName = gdzig.builtin.StringName;
const StyleBoxFlat = gdzig.class.StyleBoxFlat;
const Variant = gdzig.builtin.Variant;
