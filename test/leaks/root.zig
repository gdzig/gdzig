pub fn register(r: *gdzig.extension.Registry) void {
    const class = r.createClass(RefReturnNode, {}, .auto);
    class.addMethod("get_borrowed_resource", .auto);
    class.addMethod("accept_array", .auto);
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

const RefReturnNode = struct {
    base: *Node,
    resource: *Resource,

    pub fn create() !*RefReturnNode {
        const self: *RefReturnNode = allocator.create(RefReturnNode) catch @panic("out of memory");
        self.* = .{
            .base = Node.init(),
            .resource = Resource.init(),
        };
        self.base.setInstance(RefReturnNode, self);
        return self;
    }

    pub fn destroy(self: *RefReturnNode) void {
        if (!self.resource.unreference()) @panic("resource still has external references");
        self.resource.destroy();
        allocator.destroy(self);
    }

    pub fn getBorrowedResource(self: *RefReturnNode) *Resource {
        return self.resource;
    }

    pub fn acceptArray(_: *RefReturnNode, _: Array) void {}
};

test "Variant return from bound method holds a reference to borrowed RefCounted" {
    ensureRegistered();

    const node = try RefReturnNode.create();
    defer node.base.destroy();

    try testing.expectEqual(@as(i32, 1), node.resource.getReferenceCount());

    var result = Object.call(.upcast(node), .fromComptimeLatin1("get_borrowed_resource"), .{});
    try testing.expectEqual(node.resource, result.as(*Resource).?);
    try testing.expectEqual(@as(i32, 2), node.resource.getReferenceCount());

    result.deinit();
    try testing.expectEqual(@as(i32, 1), node.resource.getReferenceCount());
}

test "varcall releases borrowed builtin arguments" {
    // Each case runs in a new Godot process, and the class must be registered before an instance is bound.
    ensureRegistered();

    const node: *RefReturnNode = try .create();
    defer node.base.destroy();

    var array: Array = .init();
    errdefer array.deinit();

    const boxed: Variant = .init(*Resource, node.resource);
    array.append(boxed);
    boxed.deinit();

    try testing.expectEqual(@as(i32, 2), node.resource.getReferenceCount());

    const arg: Variant = .init(Array, array);
    errdefer arg.deinit();

    const config: gdzig.extension.testing.MethodConfig(RefReturnNode) = .fromName(
        "accept_array",
        "acceptArray",
        .{},
    );
    const args: []const *const Variant = &.{&arg};
    const result = try config.call.?(node, args);
    result.deinit();

    try testing.expectEqual(@as(i32, 2), node.resource.getReferenceCount());

    arg.deinit();
    array.deinit();
    try testing.expectEqual(@as(i32, 1), node.resource.getReferenceCount());
}

test "engine object survives a temporary Ref taken by an engine call" {
    const resource = Resource.init();
    try testing.expectEqual(@as(i32, 1), resource.getReferenceCount());

    // ResourceSaver.getRecognizedExtensions takes its `Resource` argument by
    // `const Ref<Resource> &` on the engine side. Godot constructs a temporary
    // Ref<Resource> around our raw pointer for the duration of this call, and
    // releases it before returning. If init() left the object's "pending"
    // ref uninitialized, this temporary Ref is treated as the first-ever
    // wrap, and releasing it drops the refcount to zero and frees the object
    // out from under us.
    var extensions = ResourceSaver.getRecognizedExtensions(resource);
    defer extensions.deinit();

    try testing.expectEqual(@as(i32, 1), resource.getReferenceCount());

    try testing.expect(resource.unreference());
    resource.destroy();
}

test "variant reference counting" {
    const object = RefCounted.init();
    try testing.expectEqual(@as(i32, 1), object.getReferenceCount());

    const variant = Variant.init(*RefCounted, object);
    try testing.expectEqual(@as(i32, 2), object.getReferenceCount());

    for (0..10) |_| {
        general.print(variant, .{ object, variant });
    }

    try testing.expectEqual(@as(i32, 2), object.getReferenceCount());
    variant.deinit();
    try testing.expectEqual(@as(i32, 1), object.getReferenceCount());
    try testing.expect(object.unreference());
    object.destroy();
}

test "varcall adopts a builtin return value" {
    const Returner = struct {
        payload: *RefCounted,

        /// Builds a fresh `Array` holding one reference to `payload` and hands
        /// ownership of it to the caller, the way `ptrcall` already expects.
        pub fn makeArray(self: *@This()) Array {
            var array = Array.init();
            const boxed = Variant.init(*RefCounted, self.payload);
            defer boxed.deinit();
            array.append(boxed);
            return array;
        }
    };

    const object = RefCounted.init();
    try testing.expectEqual(@as(i32, 1), object.getReferenceCount());

    var returner: Returner = .{ .payload = object };
    const config = gdzig.extension.testing.MethodConfig(Returner).fromName("make_array", "makeArray", .{});

    const no_args: []const *const Variant = &.{};
    const variant = try config.call.?(&returner, no_args);

    // The Array now inside the Variant holds the only reference to `object`
    // besides our own.
    try testing.expectEqual(@as(i32, 2), object.getReferenceCount());

    // Destroying the Variant has to destroy that Array, which it can only do if
    // `call` released the callee's own handle after boxing it. `Variant.init`
    // copies rather than moves, so without that release the Array outlives the
    // Variant and keeps `object` referenced forever.
    variant.deinit();
    try testing.expectEqual(@as(i32, 1), object.getReferenceCount());

    try testing.expect(object.unreference());
    object.destroy();
}

test "ptrcall releases previous builtin in return slot and discards null-return builtins" {
    const Returner = struct {
        payload: *RefCounted,

        pub fn makeArray(self: *@This()) Array {
            var array = Array.init();
            const boxed = Variant.init(*RefCounted, self.payload);
            defer boxed.deinit();
            array.append(boxed);
            return array;
        }
    };

    const prev_obj = RefCounted.init();
    const next_obj = RefCounted.init();
    try testing.expectEqual(@as(i32, 1), prev_obj.getReferenceCount());
    try testing.expectEqual(@as(i32, 1), next_obj.getReferenceCount());

    var returner: Returner = .{ .payload = next_obj };
    const config = gdzig.extension.testing.MethodConfig(Returner).fromName("make_array", "makeArray", .{});

    // 1) Pre-initialized return slot holding `prev_obj` must be destroyed when overwritten.
    var slot = Array.init();
    {
        const boxed = Variant.init(*RefCounted, prev_obj);
        defer boxed.deinit();
        slot.append(boxed);
    }
    try testing.expectEqual(@as(i32, 2), prev_obj.getReferenceCount());

    config.ptr_call.?(&returner, null, @ptrCast(&slot));
    try testing.expectEqual(@as(i32, 1), prev_obj.getReferenceCount());
    try testing.expectEqual(@as(i32, 2), next_obj.getReferenceCount());

    slot.deinit();
    try testing.expectEqual(@as(i32, 1), next_obj.getReferenceCount());

    // 2) Discarding return value (ret == null) must destroy the returned builtin.
    config.ptr_call.?(&returner, null, null);
    try testing.expectEqual(@as(i32, 1), next_obj.getReferenceCount());

    try testing.expect(prev_obj.unreference());
    prev_obj.destroy();
    try testing.expect(next_obj.unreference());
    next_obj.destroy();
}

const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const general = gdzig.general;
const allocator = gdzig.testing.allocator;
const Node = gdzig.class.Node;
const Object = gdzig.class.Object;
const Array = gdzig.builtin.Array;
const RefCounted = gdzig.class.RefCounted;
const Resource = gdzig.class.Resource;
const ResourceSaver = gdzig.class.ResourceSaver;
const Variant = gdzig.builtin.Variant;
