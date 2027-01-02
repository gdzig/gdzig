//! Godot 4.8 integration tests for ergonomic memory ownership helpers
//! (`Owned`/`AutoDeinit`, `Ref`, `Scope`, `FixedScope`/`StackScope`) and
//! ownership-safe property getters/setters.

pub fn register(r: *gdzig.extension.Registry) void {
    const class = r.createClass(OwnedPropNode, {}, .auto);
    class.addProperty("title", .auto);
    class.addProperty("items", .auto);
    class.addProperty("raw_label", .auto);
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

const OwnedPropNode = struct {
    base: *Node,
    title: gdzig.Owned(String) = .empty,
    items: gdzig.Owned(Array) = .empty,
    raw_label: String = .empty,

    pub fn create() !*OwnedPropNode {
        const self = try allocator.create(OwnedPropNode);
        self.* = .{
            .base = Node.init(),
            .title = .from(.fromLatin1("initial")),
            .items = .init(),
            .raw_label = .fromLatin1("raw_init"),
        };
        self.base.setInstance(OwnedPropNode, self);
        return self;
    }

    pub fn destroy(self: *OwnedPropNode) void {
        self.title.deinit();
        self.items.deinit();
        self.raw_label.deinit();
        self.base.destroy();
        allocator.destroy(self);
    }
};

test "Owned and AutoDeinit manage String, Array, Dictionary, PackedByteArray, and Variant with zero leaks" {
    const res = Resource.init();
    try testing.expectEqual(@as(i32, 1), res.getReferenceCount());

    {
        // String with replace, clone, and move-out take.
        var str_guard = gdzig.own(String.fromLatin1("hello"));
        defer str_guard.deinit();

        var buf: [32]u8 = undefined;
        try testing.expectEqualStrings("hello", str_guard.get().toLatin1Buf(&buf));

        str_guard.replace(String.fromLatin1("world"));
        try testing.expectEqualStrings("world", str_guard.get().toLatin1Buf(&buf));

        var cloned = str_guard.clone();
        defer cloned.deinit();
        try testing.expectEqualStrings("world", cloned.get().toLatin1Buf(&buf));

        var moved = str_guard.take();
        try testing.expect(!str_guard.isAlive());
        try testing.expectEqualStrings("world", moved.toLatin1Buf(&buf));
        moved.deinit();

        // Array holding a Resource reference.
        var arr_guard: gdzig.AutoDeinit(Array) = .init();
        defer arr_guard.deinit();
        {
            var boxed = gdzig.own(Variant.init(*Resource, res));
            defer boxed.deinit();
            arr_guard.getMut().append(boxed.value());
        }
        try testing.expectEqual(@as(i32, 2), res.getReferenceCount());

        // Dictionary holding a Resource reference.
        var dict_guard: gdzig.Owned(Dictionary) = .init();
        defer dict_guard.deinit();
        {
            var key = gdzig.own(String.fromLatin1("res"));
            defer key.deinit();
            var val = gdzig.own(Variant.init(*Resource, res));
            defer val.deinit();
            _ = dict_guard.getMut().set(.wrap(String, key.get()), val.value());
        }
        try testing.expectEqual(@as(i32, 3), res.getReferenceCount());

        // PackedByteArray
        var bytes_guard: gdzig.Owned(PackedByteArray) = .init();
        defer bytes_guard.deinit();
        _ = bytes_guard.getMut().append(0x5A);
        _ = bytes_guard.getMut().append(0xA5);
        try testing.expectEqual(@as(i64, 2), bytes_guard.get().size());
        try testing.expectEqual(@as(u8, 0x5A), bytes_guard.get().indexConst(0).*);

        // Variant holding a Resource reference.
        var var_guard = gdzig.own(Variant.init(*Resource, res));
        defer var_guard.deinit();
        try testing.expectEqual(@as(i32, 4), res.getReferenceCount());
    }

    // Every Owned/AutoDeinit guard dropped its references cleanly.
    try testing.expectEqual(@as(i32, 1), res.getReferenceCount());
    try testing.expect(res.unreference());
    res.destroy();
}

test "Ref and adoptRef manage Godot RefCounted lifecycles cleanly" {
    const raw_res = Resource.init();
    try testing.expectEqual(@as(i32, 1), raw_res.getReferenceCount());

    var extra_ref: gdzig.Ref(Resource) = .retain(raw_res);
    try testing.expectEqual(@as(i32, 2), raw_res.getReferenceCount());

    {
        var adopted = gdzig.adoptRef(raw_res);
        defer adopted.deinit();
        try testing.expectEqual(@as(i32, 2), adopted.get().getReferenceCount());

        var cloned = adopted.clone();
        defer cloned.deinit();
        try testing.expectEqual(@as(i32, 3), raw_res.getReferenceCount());

        const moved = cloned.take();
        try testing.expect(!cloned.isAlive());
        try testing.expectEqual(raw_res, moved);
        try testing.expect(!moved.unreference());
        try testing.expectEqual(@as(i32, 2), raw_res.getReferenceCount());
    }

    // adopted.deinit() dropped refcount back to 1 (held by extra_ref).
    try testing.expectEqual(@as(i32, 1), extra_ref.get().getReferenceCount());
    extra_ref.deinit();
    extra_ref.deinit(); // idempotent
    try testing.expect(!extra_ref.isAlive());
}

test "Scope and StackScope release heterogeneous Godot builtins and RefCounted objects in LIFO order" {
    const res = Resource.init();
    try testing.expectEqual(@as(i32, 1), res.getReferenceCount());

    {
        var scope: gdzig.Scope = .init(allocator);
        defer scope.deinit();

        const title = try scope.own(String.fromLatin1("scoped_title"));
        const arr = try scope.own(Array.init());
        const dict = try scope.own(Dictionary.init());
        const boxed = try scope.own(Variant.init(*Resource, res));
        const copied_str = try scope.ownCopy(title.*);
        _ = try scope.ownRef(Resource.init());

        arr.append(boxed.*);
        _ = dict.set(.wrap(String, copied_str), boxed.*);
        try testing.expectEqual(@as(i32, 4), res.getReferenceCount());

        // Take `arr` out before reset; all other entries are released.
        var kept_arr = scope.take(arr);
        scope.reset();
        try testing.expectEqual(@as(i32, 2), res.getReferenceCount());

        kept_arr.deinit();
        try testing.expectEqual(@as(i32, 1), res.getReferenceCount());
    }

    // Zero-allocation StackScope on hot path.
    {
        var stack: gdzig.StackScope = .empty;
        defer stack.deinit();

        const s = try stack.own(String.fromLatin1("frame_text"));
        const v = try stack.own(Variant.init(*Resource, res));
        const bytes = try stack.own(PackedByteArray.init());
        _ = bytes.append(42);
        var buf: [32]u8 = undefined;
        try testing.expectEqualStrings("frame_text", s.toLatin1Buf(&buf));
        try testing.expectEqual(res, v.as(*Resource).?);
        try testing.expectEqual(@as(i32, 2), res.getReferenceCount());
    }

    try testing.expectEqual(@as(i32, 1), res.getReferenceCount());
    try testing.expect(res.unreference());
    res.destroy();
}

test "Owned(T) and destructor-backed properties roundtrip via varcall and ptrcall without leaks" {
    ensureRegistered();

    const node = try OwnedPropNode.create();
    defer node.destroy();

    const obj: *Object = .upcast(node);
    const res = Resource.init();
    try testing.expectEqual(@as(i32, 1), res.getReferenceCount());

    // Varcall get/set on Owned(String) and raw String properties.
    {
        var got_title = obj.get(.fromComptimeLatin1("title"));
        defer got_title.deinit();
        var got_str = got_title.as(String).?;
        defer got_str.deinit();
        var buf: [32]u8 = undefined;
        try testing.expectEqualStrings("initial", got_str.toLatin1Buf(&buf));

        var new_str: String = .fromLatin1("updated");
        defer new_str.deinit();
        const new_var: Variant = .init(String, new_str);
        defer new_var.deinit();
        obj.set(.fromComptimeLatin1("title"), new_var);
        obj.set(.fromComptimeLatin1("raw_label"), new_var);

        try testing.expectEqualStrings("updated", node.title.get().toLatin1Buf(&buf));
        try testing.expectEqualStrings("updated", node.raw_label.toLatin1Buf(&buf));
    }

    // Varcall and ptrcall get/set on Owned(Array) holding a RefCounted resource.
    {
        var arr: Array = .init();
        defer arr.deinit();
        const boxed: Variant = .init(*Resource, res);
        arr.append(boxed);
        boxed.deinit();
        try testing.expectEqual(@as(i32, 2), res.getReferenceCount());

        const setter = gdzig.extension.testing.MethodConfig(OwnedPropNode).setter("set_items", "items");
        const getter = gdzig.extension.testing.MethodConfig(OwnedPropNode).getter("get_items", "items");

        // ptrcall setter clones incoming borrowed Array and releases previous Array.
        setter.ptr_call.?(node, &.{@ptrCast(&arr)}, null);
        try testing.expectEqual(@as(i32, 2), res.getReferenceCount());

        // ptrcall getter overwrites an initialized return slot (releasing its previous value)
        // and returns an independent clone so caller destroying it keeps the field alive.
        var returned_arr: Array = .init();
        {
            const prev_boxed: Variant = .init(*Resource, res);
            defer prev_boxed.deinit();
            returned_arr.append(prev_boxed);
        }
        try testing.expectEqual(@as(i32, 3), res.getReferenceCount());
        getter.ptr_call.?(node, null, @ptrCast(&returned_arr));
        try testing.expectEqual(@as(i32, 2), res.getReferenceCount());
        try testing.expectEqual(@as(i64, 1), returned_arr.size());
        returned_arr.deinit();
        try testing.expectEqual(@as(i64, 1), node.items.get().size());

        // Overwrite with an empty Array via varcall -> previous Array ref drops cleanly.
        var empty_arr: Array = .init();
        defer empty_arr.deinit();
        const empty_var: Variant = .init(Array, empty_arr);
        defer empty_var.deinit();
        obj.set(.fromComptimeLatin1("items"), empty_var);
    }

    try testing.expectEqual(@as(i32, 1), res.getReferenceCount());
    try testing.expect(res.unreference());
    res.destroy();
}

const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const allocator = gdzig.testing.allocator;
const Array = gdzig.builtin.Array;
const Dictionary = gdzig.builtin.Dictionary;
const Node = gdzig.class.Node;
const Object = gdzig.class.Object;
const PackedByteArray = gdzig.builtin.PackedByteArray;
const Resource = gdzig.class.Resource;
const String = gdzig.builtin.String;
const Variant = gdzig.builtin.Variant;
