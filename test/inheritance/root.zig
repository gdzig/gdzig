/// Integration test for extending user-defined Zig classes.
///
/// Tests that ClassA extends Object, ClassB extends ClassA, and ClassC extends ClassB.
/// This validates multi-level inheritance of custom extension classes,
/// verifying through Godot's Object.call dispatch.
///
/// Derived user classes embed their parent (e.g. `base: ClassA` not `base: *ClassA`)
/// so that `*ClassB` can be safely cast to `*ClassA` — matching how Godot passes a
/// single extension instance pointer to all method callbacks.
pub fn register(r: *gdzig.extension.Registry) void {
    const class_a = r.createClass(ClassA, {}, .auto);
    class_a.addMethod("get_value_a", .auto);

    const class_b = r.createClass(ClassB, {}, .auto);
    class_b.addMethod("get_value_b", .auto);

    const class_c = r.createClass(ClassC, {}, .auto);
    class_c.addMethod("get_value_c", .auto);

    _ = r.createClass(CastNode, {}, .auto);
    _ = r.createClass(OtherCastNode, {}, .auto);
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

const ClassA = struct {
    base: *Object,
    value_a: i64 = 1,

    pub fn create() !*ClassA {
        const self: *ClassA = allocator.create(ClassA) catch @panic("out of memory");
        self.* = .{ .base = Object.init() };
        self.base.setInstance(ClassA, self);
        return self;
    }

    pub fn destroy(self: *ClassA) void {
        allocator.destroy(self);
    }

    pub fn getValueA(self: *ClassA) i64 {
        return self.value_a;
    }
};

const ClassB = struct {
    base: ClassA,
    value_b: i64 = 2,

    pub fn create() !*ClassB {
        const self: *ClassB = allocator.create(ClassB) catch @panic("out of memory");
        self.* = .{
            .base = .{ .base = Object.init() },
        };
        self.base.base.setInstance(ClassB, self);
        return self;
    }

    pub fn destroy(self: *ClassB) void {
        allocator.destroy(self);
    }

    pub fn getValueB(self: *ClassB) i64 {
        return self.value_b;
    }
};

const ClassC = struct {
    base: ClassB,
    value_c: i64 = 3,

    pub fn create() !*ClassC {
        const self: *ClassC = allocator.create(ClassC) catch @panic("out of memory");
        self.* = .{
            .base = .{ .base = .{ .base = Object.init() } },
        };
        self.base.base.base.setInstance(ClassC, self);
        return self;
    }

    pub fn destroy(self: *ClassC) void {
        allocator.destroy(self);
    }

    pub fn getValueC(self: *ClassC) i64 {
        return self.value_c;
    }
};

const CastNode = struct {
    base: *Control,
    value: i64 = 7,

    /// Allocates and binds a Control-backed test instance, or returns an allocation error.
    pub fn create() !*CastNode {
        const self: *CastNode = try allocator.create(CastNode);
        self.* = .{ .base = .init() };
        self.base.setInstance(CastNode, self);
        return self;
    }

    /// Releases the test instance when Godot destroys its engine object.
    pub fn destroy(self: *CastNode) void {
        allocator.destroy(self);
    }
};

const OtherCastNode = struct {
    base: *Control,

    /// Allocates and binds a sibling test instance, or returns an allocation error.
    pub fn create() !*OtherCastNode {
        const self: *OtherCastNode = try allocator.create(OtherCastNode);
        self.* = .{ .base = .init() };
        self.base.setInstance(OtherCastNode, self);
        return self;
    }

    /// Releases the test instance when Godot destroys its engine object.
    pub fn destroy(self: *OtherCastNode) void {
        allocator.destroy(self);
    }
};

test "ClassA: call method through Godot dispatch" {
    ensureRegistered();

    const a = try ClassA.create();
    defer a.base.destroy();

    const result = Object.call(.upcast(a), .fromComptimeLatin1("get_value_a"), .{});
    try testing.expectEqual(@as(i64, 1), result.as(i64).?);
}

test "ClassB: call own method through Godot dispatch" {
    ensureRegistered();

    const b = try ClassB.create();
    defer Object.upcast(b).destroy();

    const result = Object.call(.upcast(b), .fromComptimeLatin1("get_value_b"), .{});
    try testing.expectEqual(@as(i64, 2), result.as(i64).?);
}

test "ClassB: call inherited ClassA method through Godot dispatch" {
    ensureRegistered();

    const b = try ClassB.create();
    defer Object.upcast(b).destroy();

    const result = Object.call(.upcast(b), .fromComptimeLatin1("get_value_a"), .{});
    try testing.expectEqual(@as(i64, 1), result.as(i64).?);
}

test "ClassC: call own method through Godot dispatch" {
    ensureRegistered();

    const c_ = try ClassC.create();
    defer Object.upcast(c_).destroy();

    const result = Object.call(.upcast(c_), .fromComptimeLatin1("get_value_c"), .{});
    try testing.expectEqual(@as(i64, 3), result.as(i64).?);
}

test "ClassC: call inherited ClassB method through Godot dispatch" {
    ensureRegistered();

    const c_ = try ClassC.create();
    defer Object.upcast(c_).destroy();

    const result = Object.call(.upcast(c_), .fromComptimeLatin1("get_value_b"), .{});
    try testing.expectEqual(@as(i64, 2), result.as(i64).?);
}

test "ClassC: call inherited ClassA method through Godot dispatch" {
    ensureRegistered();

    const c_ = try ClassC.create();
    defer Object.upcast(c_).destroy();

    const result = Object.call(.upcast(c_), .fromComptimeLatin1("get_value_a"), .{});
    try testing.expectEqual(@as(i64, 1), result.as(i64).?);
}

test "downcast: engine match and mismatch" {
    const control: *Control = .init();
    defer control.destroy();
    const node: *Node = .upcast(control);
    try testing.expectEqual(@as(?*Control, control), gdzig.class.downcast(*Control, node));

    const plain: *Node = .init();
    defer plain.destroy();
    try testing.expect(gdzig.class.downcast(*Control, plain) == null);
}

test "downcast: optional engine source" {
    const control: *Control = .init();
    defer control.destroy();
    const present: ?*Node = .upcast(control);
    const absent: ?*Node = null;
    try testing.expectEqual(@as(?*Control, control), gdzig.class.downcast(*Control, present));
    try testing.expect(gdzig.class.downcast(*Control, absent) == null);
}

test "downcast: custom instance identity across engine wrappers" {
    ensureRegistered();
    const parent: *Node = .init();
    defer parent.destroy();
    const first: *CastNode = try .create();
    defer first.base.destroy();
    const second: *CastNode = try .create();
    defer second.base.destroy();
    first.base.setName(.fromComptimeLatin1("CastChild"));
    parent.addChild(Node.upcast(first), .{});
    defer parent.removeChild(Node.upcast(first));
    var child_name: gdzig.builtin.String = .fromLatin1("CastChild");
    defer child_name.deinit();
    var child_path: gdzig.builtin.NodePath = .fromString(child_name);
    defer child_path.deinit();
    const node: *Node = parent.getNode(child_path).?;
    const object: *Object = .upcast(first);

    try testing.expectEqual(@as(?*CastNode, first), first.base.asInstance(CastNode));
    try testing.expectEqual(@as(?*CastNode, first), node.asInstance(CastNode));
    try testing.expectEqual(@as(?*CastNode, first), object.asInstance(CastNode));
    try testing.expectEqual(@as(?*CastNode, first), gdzig.class.downcast(*CastNode, node));
    try testing.expectEqual(@as(?*CastNode, first), gdzig.class.downcast(*CastNode, object));
    try testing.expectEqual(node.asInstance(CastNode), gdzig.class.downcast(*CastNode, node));
    const second_node: *Node = .upcast(second);
    try testing.expectEqual(@as(?*CastNode, second), gdzig.class.downcast(*CastNode, second_node));
    gdzig.class.downcast(*CastNode, node).?.value = 42;
    try testing.expectEqual(@as(i64, 42), first.value);
    try testing.expectEqual(@as(i64, 7), second.value);
}

test "downcast: custom mismatch and plain engine objects" {
    ensureRegistered();
    const other: *OtherCastNode = try .create();
    defer other.base.destroy();
    const other_node: *Node = .upcast(other);
    try testing.expect(gdzig.class.downcast(*CastNode, other_node) == null);

    const plain_control: *Control = .init();
    defer plain_control.destroy();
    const plain_node: *Node = .upcast(plain_control);
    try testing.expect(gdzig.class.downcast(*CastNode, plain_node) == null);
    try testing.expect(plain_node.asInstance(CastNode) == null);

    const plain: *Node = .init();
    defer plain.destroy();
    try testing.expect(gdzig.class.downcast(*CastNode, plain) == null);
}

test "downcast: optional engine source for custom target" {
    ensureRegistered();
    const instance: *CastNode = try .create();
    defer instance.base.destroy();
    const present: ?*Node = .upcast(instance);
    const absent: ?*Node = null;
    try testing.expectEqual(@as(?*CastNode, instance), gdzig.class.downcast(*CastNode, present));
    try testing.expect(gdzig.class.downcast(*CastNode, absent) == null);
}

test "downcast: embedded custom source uses engine object" {
    ensureRegistered();
    const b: *ClassB = try .create();
    defer Object.upcast(b).destroy();
    const a: *ClassA = try .create();
    defer Object.upcast(a).destroy();
    const present: ?*ClassA = &b.base;
    const absent: ?*ClassA = null;
    try testing.expectEqual(@as(?*ClassB, b), gdzig.class.downcast(*ClassB, &b.base));
    try testing.expectEqual(@as(?*ClassB, b), gdzig.class.downcast(*ClassB, present));
    try testing.expect(gdzig.class.downcast(*ClassB, absent) == null);
    try testing.expect(gdzig.class.downcast(*ClassB, a) == null);
}

test "downcast: generated engine entry points" {
    const control: *Control = .init();
    defer control.destroy();
    const node: *Node = .upcast(control);
    const object: *Object = .upcast(control);
    const present: ?*Node = node;
    const absent: ?*Node = null;
    try testing.expectEqual(@as(?*Control, control), Control.downcast(node));
    try testing.expectEqual(@as(?*Control, control), Control.downcast(present));
    try testing.expect(Control.downcast(absent) == null);
    try testing.expectEqual(@as(?*Node, node), Node.downcast(object));
    try testing.expectEqual(@as(?*Object, object), Object.downcast(object));

    const plain: *Node = .init();
    defer plain.destroy();
    try testing.expect(Control.downcast(plain) == null);
}

test "multi-level engine inheritance keeps typed entry points, options, signals, and both variadic call forms" {
    const Sprite = gdzig.class.Sprite2d;
    const StringName = gdzig.builtin.StringName;
    const leaf: *Sprite = .init();
    defer leaf.destroy();
    const count: *const fn (*const Sprite, Sprite.GetChildCountOptions) i32 = &Sprite.getChildCount;
    try testing.expect(Sprite.GetChildCountOptions == Node.GetChildCountOptions);
    try testing.expect(Sprite.TreeEntered == Node.TreeEntered);
    try testing.expectEqual(@as(i32, 0), count(leaf, .{}));
    try testing.expectEqual(Object.upcast(leaf).getInstanceId(), leaf.getInstanceId());
    try testing.expect(!leaf.isInsideTree());
    const method = StringName.fromComptimeLatin1("get_child_count");
    const simple = leaf.call(method, .{});
    defer simple.deinit();
    const allocated = leaf.callAlloc(method, .{true});
    defer allocated.deinit();
    try testing.expectEqual(@as(i64, 0), simple.as(i64).?);
    try testing.expectEqual(simple.as(i64).?, allocated.as(i64).?);
    // A mutable receiver must still change the derived instance, and must not be forwarded to a singleton or a temporary copy.
    leaf.setProcessPriority(17);
    try testing.expectEqual(@as(i32, 17), Node.upcast(leaf).getProcessPriority());
}

test "flag defaults and declared bit widths match within a class and across classes" {
    // Only instantiate the arguments, without writing a resource. Taking the function address directly does not force analysis of field defaults.
    const save: gdzig.class.ResourceSaver.SaveOptions = .{};
    const surface: gdzig.class.ArrayMesh.AddSurfaceFromArraysOptions = .{};
    try testing.expectEqual(@as(u32, 0), @as(u32, @bitCast(save.flags)));
    try testing.expectEqual(@as(u32, 0), @as(u32, @bitCast(surface.flags)));
}

test "instanceFromId retrieves a live object by type, and returns null for a type mismatch, a freed object, or id zero" {
    ensureRegistered();

    const node = try CastNode.create();
    const id = node.base.getInstanceId();

    const typed = gdzig.class.instanceFromId(*CastNode, id) orelse return error.MissingInstance;
    try testing.expectEqual(node, typed);
    try testing.expectEqual(@as(i64, 7), typed.value);
    const control = gdzig.class.instanceFromId(*Control, id) orelse return error.MissingControl;
    try testing.expectEqual(node.base, control);
    try testing.expect(gdzig.class.instanceFromId(*Object, id) != null);
    try testing.expect(gdzig.class.instanceFromId(*OtherCastNode, id) == null);
    try testing.expect(gdzig.class.instanceFromId(*CastNode, 0) == null);

    Object.upcast(node).destroy();
    try testing.expect(gdzig.class.instanceFromId(*CastNode, id) == null);
    try testing.expect(gdzig.class.instanceFromId(*Object, id) == null);
}

test "abbreviated engine class names (GpuParticles3d/MeshInstance3d/MultiMeshInstance3d/HttpRequest) resolve api_name exactly and work with downcast and instanceFromId" {
    const GpuParticles3d = gdzig.class.GpuParticles3d;
    const MeshInstance3d = gdzig.class.MeshInstance3d;
    const MultiMeshInstance3d = gdzig.class.MultiMeshInstance3d;
    const Node3d = gdzig.class.Node3d;
    const HttpRequest = gdzig.class.HttpRequest;

    try testing.expectEqualStrings("GPUParticles3D", GpuParticles3d.api_name);
    try testing.expectEqualStrings("MeshInstance3D", MeshInstance3d.api_name);
    try testing.expectEqualStrings("MultiMeshInstance3D", MultiMeshInstance3d.api_name);
    try testing.expectEqualStrings("Node3D", Node3d.api_name);
    try testing.expectEqualStrings("HTTPRequest", HttpRequest.api_name);
    try testing.expectEqual(
        gdzig.builtin.StringName.fromComptimeLatin1("GPUParticles3D"),
        gdzig.extension.className(GpuParticles3d),
    );

    const gpu: *GpuParticles3d = .init();
    defer gpu.destroy();
    const gpu_obj: *Object = .upcast(gpu);
    const gpu_id = gpu_obj.getInstanceId();

    try testing.expectEqual(@as(?*GpuParticles3d, gpu), gdzig.class.downcast(*GpuParticles3d, gpu_obj));
    try testing.expectEqual(@as(?*GpuParticles3d, gpu), GpuParticles3d.downcast(gpu_obj));
    try testing.expectEqual(@as(?*GpuParticles3d, gpu), gdzig.class.instanceFromId(*GpuParticles3d, gpu_id));
    try testing.expectEqual(@as(?*Node3d, .upcast(gpu)), gdzig.class.instanceFromId(*Node3d, gpu_id));
    try testing.expect(gdzig.class.instanceFromId(*MeshInstance3d, gpu_id) == null);

    const mesh: *MeshInstance3d = .init();
    defer mesh.destroy();
    const mesh_id = Object.upcast(mesh).getInstanceId();
    try testing.expectEqual(@as(?*MeshInstance3d, mesh), gdzig.class.instanceFromId(*MeshInstance3d, mesh_id));
    try testing.expect(gdzig.class.instanceFromId(*GpuParticles3d, mesh_id) == null);

    const mmesh: *MultiMeshInstance3d = .init();
    defer mmesh.destroy();
    const mmesh_id = Object.upcast(mmesh).getInstanceId();
    try testing.expectEqual(@as(?*MultiMeshInstance3d, mmesh), gdzig.class.instanceFromId(*MultiMeshInstance3d, mmesh_id));
    try testing.expectEqual(@as(?*MultiMeshInstance3d, mmesh), gdzig.class.downcast(*MultiMeshInstance3d, Object.upcast(mmesh)));
}

const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const allocator = gdzig.testing.allocator;
const Object = gdzig.class.Object;
const Node = gdzig.class.Node;
const Control = gdzig.class.Control;
