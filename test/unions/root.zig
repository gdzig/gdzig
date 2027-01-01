const Choice = union(enum) {
    idle,
    count: i32,
    offset: i32,
    text: String,
    items: gdzig.builtin.Array,
};

const UnionProbe = struct {
    base: *Node,
    choice: Choice = .idle,

    pub fn create() !*UnionProbe {
        const self = try allocator.create(UnionProbe);
        self.* = .{ .base = Node.init() };
        self.base.setInstance(UnionProbe, self);
        return self;
    }

    pub fn destroy(self: *UnionProbe) void {
        Variant.deinitUnion(self.choice);
        allocator.destroy(self);
    }

    pub fn shift(_: *UnionProbe, choice: Choice) Choice {
        // Method arguments are borrowed values. A returned builtin must hold an independent reference.
        return switch (choice) {
            .count => |v| .{ .offset = v + 1 },
            .text => |s| .{ .text = s.copy() },
            else => .idle,
        };
    }
};

pub fn register(r: *gdzig.extension.Registry) void {
    const class = r.createClass(UnionProbe, {}, .auto);
    class.addUnion(Choice);
    class.addProperty("choice", .auto);
    class.addMethod("shift", .auto);
}

test "branches of the same type, empty branches, and non-contiguous tags round-trip" {
    const Kind = enum(i32) { a = -3, b = 41, empty = 71 };
    const Value = union(Kind) { a: i64, b: i64, empty, };
    for ([_]Value{ .{ .a = 9 }, .{ .b = 9 }, .empty }) |v| {
        const boxed = Variant.init(Value, v);
        defer boxed.deinit();
        try testing.expectEqual(Variant.Tag.dictionary, boxed.tag);
        try testing.expectEqualDeep(v, boxed.as(Value).?);
    }
}

test "exchange unions through ClassDB, properties, and methods" {
    gdzig.testing.loadModule(@This());
    const probe = try UnionProbe.create();
    defer probe.base.destroy();
    try testing.expectEqual(@as(i64, 2), gdzig.class.ClassDb.classGetIntegerConstant(.fromComptimeLatin1("UnionProbe"), .fromComptimeLatin1("offset")));
    const arg = Choice{ .count = 41 };
    const result = probe.base.callAlloc(.fromComptimeLatin1("shift"), .{arg});
    defer result.deinit();
    try testing.expectEqual(@as(i32, 42), result.as(Choice).?.offset);

    probe.base.set(.fromComptimeLatin1("choice"), result);
    try testing.expectEqual(@as(i32, 42), probe.choice.offset);
    const current = probe.base.get(.fromComptimeLatin1("choice"));
    defer current.deinit();
    try testing.expectEqual(@as(i32, 42), current.as(Choice).?.offset);
}

test "ptrcall reads and writes the dictionary layout, and string payloads stay valid" {
    gdzig.testing.loadModule(@This());
    const probe = try UnionProbe.create();
    defer probe.base.destroy();
    const config = gdzig.extension.testing.MethodConfig(UnionProbe).fromName("shift", "shift", .{});
    var output = Dictionary.init();
    defer output.deinit();
    // Put a reference in the old dictionary of the return slot, and verify that writing the new result releases the old value.
    const resource = gdzig.class.Resource.init();
    const previous = Variant.init(*gdzig.class.Resource, resource);
    _ = output.set(.init(i64, 1), previous);
    previous.deinit();
    try testing.expectEqual(@as(i32, 2), resource.getReferenceCount());
    {
        const value: Choice = .{ .text = .fromLatin1("payload") };
        defer Variant.deinitUnion(value);
        const boxed = Variant.init(Choice, value);
        defer boxed.deinit();
        var dict = boxed.as(Dictionary).?;
        defer dict.deinit();
        config.ptr_call.?(probe, &.{@ptrCast(&dict)}, &output);
    }
    try testing.expectEqual(@as(i32, 1), resource.getReferenceCount());
    try testing.expect(resource.unreference());
    resource.destroy();
    const result = Variant.init(Dictionary, output);
    defer result.deinit();
    const value = result.as(Choice).?;
    defer Variant.deinitUnion(value);
    var buf: [20]u8 = undefined;
    try testing.expectEqualStrings("payload", value.text.toUtf8Buf(&buf));
}

test "reject unknown tags, missing payloads, type errors, and narrow integer overflow" {
    var dict = Dictionary.init();
    defer dict.deinit();
    const boxed = Variant.init(Dictionary, dict);
    defer boxed.deinit();
    const tag = Variant.wrap(gdzig.builtin.StringName, &.fromComptimeLatin1("tag"));
    const payload = Variant.wrap(gdzig.builtin.StringName, &.fromComptimeLatin1("value"));
    _ = dict.set(tag, .init(i64, 0));
    try testing.expect(boxed.as(Choice) == null);
    _ = dict.set(tag, .init(i64, 88));
    _ = dict.set(payload, .nil);
    try testing.expect(boxed.as(Choice) == null);
    _ = dict.set(tag, .init(i64, 1));
    _ = dict.set(payload, .init(bool, true));
    try testing.expect(boxed.as(Choice) == null);
    _ = dict.set(payload, .init(i64, 1 << 40));
    try testing.expect(boxed.as(Choice) == null);
}

test "a property holds an array payload, an invalid assignment leaves the original unchanged, and overwrite releases the reference" {
    gdzig.testing.loadModule(@This());
    const probe = try UnionProbe.create();
    defer probe.base.destroy();
    const resource = gdzig.class.Resource.init();
    {
        var items = gdzig.builtin.Array.init();
        defer items.deinit();
        const item = Variant.init(*gdzig.class.Resource, resource);
        defer item.deinit();
        items.append(item);
        const arg = Variant.init(Choice, .{ .items = items });
        defer arg.deinit();
        probe.base.set(.fromComptimeLatin1("choice"), arg);
    }
    try testing.expectEqual(@as(i32, 2), resource.getReferenceCount());
    const setter = gdzig.extension.testing.MethodConfig(UnionProbe).setter("set_choice", "choice");
    var invalid = Dictionary.init();
    defer invalid.deinit();
    const boxed = Variant.init(Dictionary, invalid);
    defer boxed.deinit();
    try testing.expectError(error.InvalidArgument, setter.call.?(probe, &.{&boxed}));
    setter.ptr_call.?(probe, &.{@ptrCast(&invalid)}, null);
    try testing.expectEqual(@as(i64, 1), probe.choice.items.size());
    const idle = Variant.init(Choice, .idle);
    defer idle.deinit();
    probe.base.set(.fromComptimeLatin1("choice"), idle);
    try testing.expect(probe.choice == .idle);
    try testing.expectEqual(@as(i32, 1), resource.getReferenceCount());
    try testing.expect(resource.unreference());
    resource.destroy();
}

test "script string keys and nested unions decode, and node payloads check the type" {
    const Nested = union(enum) { choice: Choice, node: ?*gdzig.class.Node2d, };
    const nested = Variant.init(Nested, .{ .choice = .{ .offset = -7 } });
    defer nested.deinit();
    try testing.expectEqual(@as(i32, -7), nested.as(Nested).?.choice.offset);
    var dict = Dictionary.init();
    defer dict.deinit();
    var tag = String.fromLatin1("tag");
    defer tag.deinit();
    var value = String.fromLatin1("value");
    defer value.deinit();
    _ = dict.set(.wrap(String, &tag), .init(i64, 1));
    _ = dict.set(.wrap(String, &value), .nil);
    const input = Variant.init(Dictionary, dict);
    defer input.deinit();
    try testing.expect(input.as(Nested).?.node == null);
    const plain = Node.init();
    defer plain.destroy();
    _ = dict.set(.wrap(String, &value), .init(*Node, plain));
    try testing.expect(input.as(Nested) == null);
}

test "read-only dictionary decoding distinguishes a missing key from an explicit null, and failure adds no key" {
    const Optional = union(enum) { idle, entity: ?*Node, };
    const tag = Variant.wrap(gdzig.builtin.StringName, &.fromComptimeLatin1("tag"));
    const payload = Variant.wrap(gdzig.builtin.StringName, &.fromComptimeLatin1("value"));
    for (0..2) |i| {
        var missing = Dictionary.init();
        defer missing.deinit();
        const input = Variant.wrap(Dictionary, &missing);
        try testing.expect(input.as(Optional) == null);
        try testing.expectEqual(@as(i64, 0), missing.size());
        _ = missing.set(tag, .init(i64, @intCast(i)));
        missing.makeReadOnly();
        try testing.expect(input.as(Optional) == null);
        try testing.expectEqual(@as(i64, 1), missing.size());

        var full = Dictionary.init();
        defer full.deinit();
        _ = full.set(tag, .init(i64, @intCast(i)));
        _ = full.set(payload, .nil);
        full.makeReadOnly();
        const decoded = Variant.wrap(Dictionary, &full).as(Optional) orelse return error.NilRejected;
        if (i == 0) try testing.expect(decoded == .idle) else try testing.expect(decoded.entity == null);
    }
}

test "nested union decoding keeps resources inside the dictionary, and the reference count is restored after the last payload is released" {
    const Inner = union(enum) { bag: Dictionary, idle, };
    const Outer = union(enum) { inner: Inner, none, };
    const resource = gdzig.class.Resource.init();
    const key = Variant.init(i64, 9);
    {
        const decoded = blk: {
            var dict = Dictionary.init();
            defer dict.deinit();
            const item = Variant.init(*gdzig.class.Resource, resource);
            defer item.deinit();
            _ = dict.set(key, item);
            const arg = Variant.init(Outer, .{ .inner = .{ .bag = dict } });
            defer arg.deinit();
            break :blk arg.as(Outer) orelse return error.MissingPayload;
        };
        defer Variant.deinitUnion(decoded);
        // At this point the input dictionary and both encoded dictionaries have been released, and only the decoded result holds the inner resource.
        try testing.expectEqual(@as(i32, 2), resource.getReferenceCount());
        try testing.expectEqual(resource, decoded.inner.bag.indexConst(&key).as(*gdzig.class.Resource).?);
    }
    try testing.expectEqual(@as(i32, 1), resource.getReferenceCount());
    try testing.expect(resource.unreference());
    resource.destroy();
}

test "a compressed byte array holds an independent reference after decoding, and writing separates it from the source array" {
    const Packet = union(enum) { bytes: gdzig.builtin.PackedByteArray, empty, };
    var bytes = gdzig.builtin.PackedByteArray.fromSlice(&.{ 8, 21 });
    defer bytes.deinit();
    const decoded = blk: {
        const boxed = Variant.init(Packet, .{ .bytes = bytes });
        defer boxed.deinit();
        break :blk boxed.as(Packet) orelse return error.MissingPacket;
    };
    defer Variant.deinitUnion(decoded);
    bytes.index(0).* = 55;
    try testing.expectEqual(@as(u8, 8), decoded.bytes.indexConst(0).*);
    try testing.expectEqual(@as(u8, 55), bytes.indexConst(0).*);
}


const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const allocator = gdzig.testing.allocator;
const Dictionary = gdzig.builtin.Dictionary;
const Node = gdzig.class.Node;
const String = gdzig.builtin.String;
const Variant = gdzig.builtin.Variant;
