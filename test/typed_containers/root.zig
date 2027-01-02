//! Verify container ABI, metadata, copy ownership, and both property call paths through a standalone engine instance.

const Counts = std.AutoHashMap(u32, i16);
const Method = gdzig.extension.testing.MethodConfig(Inventory);
const Numbers = gdzig.TypedArray(i16);
const Table = gdzig.TypedDictionary(u32, i16);

const Inventory = struct {
    base: *Node,
    prices: Numbers,
    stock: Table,
    counts: Counts,
    names: std.StringHashMap(i64),
    calls: usize = 0,

    pub const godot_exports: gdzig.extension.Registry.Exports = .{
        .properties = &.{ .field("prices"), .field("stock"), .field("counts"), .field("names") },
    };

    pub fn create() !*Inventory {
        const self = try allocator.create(Inventory);
        self.* = .{
            .base = Node.init(),
            .prices = .init(),
            .stock = .init(),
            .counts = .init(allocator),
            .names = .init(allocator),
        };
        self.base.setInstance(Inventory, self);
        return self;
    }

    pub fn destroy(self: *Inventory) void {
        self.prices.deinit();
        self.stock.deinit();
        self.counts.deinit();
        self.names.deinit();
        allocator.destroy(self);
    }

    pub fn echoPrices(self: *Inventory, values: Numbers) Numbers {
        self.calls += 1;
        return .copy(values);
    }
};

pub fn register(registry: *gdzig.extension.Registry) void {
    registry.autoRegister(Inventory, {}, .auto);
}

test "arrays check narrowing, out-of-range values with the same external tag, read-only access, and borrowed clones" {
    var values = Numbers.init();
    defer values.deinit();
    try testing.expect(values.raw.isTyped());
    try testing.expect(values.append(12));
    try testing.expect(!values.set(1, 44));
    try testing.expect(values.set(0, 33));
    const boxed = Variant.wrap(Numbers, &values).clone();
    defer boxed.deinit();
    var other = boxed.as(Numbers) orelse return error.NoArray;
    defer other.deinit();
    try testing.expectEqual(@as(i16, 33), other.get(0).?);
    try testing.expect(boxed.as(gdzig.TypedArray(f64)) == null);
    values.raw.set(0, .init(i64, 90000));
    try testing.expect(other.get(0) == null);
    other.raw.makeReadOnly();
    try testing.expect(!values.append(1));
    try testing.expect(!values.set(0, 2));
}

test "dictionaries check both side types, missing keys, and explicit empty objects" {
    const Values = gdzig.TypedDictionary(i64, ?*gdzig.class.Texture2d);
    var values = Values.init();
    defer values.deinit();
    try testing.expect(values.raw.isTypedKey() and values.raw.isTypedValue());
    try testing.expect(values.set(1, null));
    try testing.expect(values.get(1) != null and values.get(1).? == null);
    try testing.expect(values.get(2) == null);
    const boxed = Variant.init(Values, values);
    defer boxed.deinit();
    try testing.expect(boxed.as(gdzig.TypedDictionary(i64, ?*gdzig.class.Resource)) == null);
    try testing.expect(boxed.as(gdzig.TypedDictionary(bool, ?*gdzig.class.Texture2d)) == null);
    var again = boxed.as(Values) orelse return error.NoDictionary;
    defer again.deinit();
    try testing.expect(again.erase(1));
    try testing.expect(!values.has(1));
    again.raw.makeReadOnly();
    try testing.expect(!again.set(2, null));
}

test "object arrays distinguish class names, and the last owner releases element references" {
    const Resource = gdzig.class.Resource;
    const Values = gdzig.TypedArray(*Resource);
    const res = Resource.init();
    {
        var values = Values.init();
        defer values.deinit();
        try testing.expect(values.append(res));
        try testing.expectEqual(res, values.get(0).?);
        try testing.expectEqual(@as(i32, 2), res.getReferenceCount());
        const v = Variant.wrap(Values, &values);
        try testing.expect(v.as(gdzig.TypedArray(*gdzig.class.Texture2d)) == null);
        var other = v.as(Values).?;
        defer other.deinit();
        try testing.expectEqual(@as(i32, 2), res.getReferenceCount());
    }
    try testing.expectEqual(@as(i32, 1), res.getReferenceCount());
    try testing.expect(res.unreference());
    res.destroy();
}

test "native map export produces an independent snapshot, and text and unmanaged maps do not borrow the original bytes" {
    var source: std.StringHashMapUnmanaged(i64) = .empty;
    defer source.deinit(allocator);
    var key = [_]u8{ 't', 'e', 'a' };
    try source.put(allocator, &key, 45);
    var exported = try gdzig.exportHashMap(&source);
    defer exported.deinit();
    source.clearRetainingCapacity();
    key[0] = 'x';
    var tea = gdzig.builtin.String.fromLatin1("tea");
    defer tea.deinit();
    try testing.expectEqual(@as(i64, 45), exported.get(tea).?);
}

test "map properties are replaced atomically through varcall and ptrcall, and bad values are rejected" {
    gdzig.testing.loadModule(@This());
    const probe = try Inventory.create();
    defer probe.base.destroy();
    try probe.counts.put(8, 12);
    try probe.names.put("tea", 9);
    const getter = Method.getter("get_counts", "counts");
    const setter = Method.setter("set_counts", "counts");
    const boxed = try getter.call.?(probe, &.{});
    defer boxed.deinit();
    var snapshot = boxed.as(Table).?;
    defer snapshot.deinit();
    try testing.expect(snapshot.set(8, 19));
    try testing.expectEqual(@as(i16, 12), probe.counts.get(8).?);
    _ = try setter.call.?(probe, &.{&boxed});
    try testing.expectEqual(@as(i16, 19), probe.counts.get(8).?);
    var invalid = Dictionary.init();
    defer invalid.deinit();
    _ = invalid.set(.init(i64, 3), .init(i64, 300));
    _ = invalid.set(.init(i64, 4), .init(i64, 90000));
    const bad = Variant.wrap(Dictionary, &invalid);
    try testing.expectError(error.InvalidArgument, setter.call.?(probe, &.{&bad}));
    setter.ptr_call.?(probe, &.{@ptrCast(&invalid)}, null);
    try testing.expectEqual(@as(usize, 1), probe.counts.count());
    try testing.expectEqual(@as(i16, 19), probe.counts.get(8).?);
    _ = invalid.erase(.init(i64, 4));
    setter.ptr_call.?(probe, &.{@ptrCast(&invalid)}, null);
    try testing.expectEqual(@as(i16, 300), probe.counts.get(3).?);
    getter.ptr_call.?(probe, null, @ptrCast(&invalid));
    try testing.expect(Table.accepts(&invalid));
    const text = probe.base.get(.fromComptimeLatin1("names"));
    defer text.deinit();
    try testing.expectEqual(Variant.Tag.dictionary, text.tag);
}

test "typed fields and methods reject the wrong container without running the callback or overwriting the old slot" {
    gdzig.testing.loadModule(@This());
    const probe = try Inventory.create();
    defer probe.base.destroy();
    const setter = Method.setter("set_prices", "prices");
    const method = Method.fromName("echo_prices", "echoPrices", .{});
    var prices = Numbers.init();
    defer prices.deinit();
    try testing.expect(prices.append(7));
    const boxed = Variant.wrap(Numbers, &prices);
    probe.base.set(.fromComptimeLatin1("prices"), boxed);
    try testing.expectEqual(@as(i16, 7), probe.prices.get(0).?);
    var wrong = gdzig.TypedArray(f64).init();
    defer wrong.deinit();
    const invalid = Variant.wrap(@TypeOf(wrong), &wrong);
    try testing.expectError(error.InvalidArgument, setter.call.?(probe, &.{&invalid}));
    setter.ptr_call.?(probe, &.{@ptrCast(&wrong.raw)}, null);
    try testing.expectEqual(@as(i16, 7), probe.prices.get(0).?);
    var out = Numbers.init();
    defer out.deinit();
    try testing.expectError(error.InvalidArgument, method.call.?(probe, &.{&invalid}));
    method.ptr_call.?(probe, &.{@ptrCast(&wrong.raw)}, @ptrCast(&out));
    try testing.expectEqual(@as(usize, 0), probe.calls);
    method.ptr_call.?(probe, &.{@ptrCast(&prices.raw)}, @ptrCast(&out));
    try testing.expectEqual(@as(i16, 7), out.get(0).?);
    const result = try method.call.?(probe, &.{&boxed});
    defer result.deinit();
    try testing.expectEqual(@as(usize, 2), probe.calls);
    try testing.expectEqual(Variant.Tag.array, result.tag);

    // Godot sees every value as int, but elements wider than the Zig field must still be rejected.
    var wide = gdzig.TypedArray(i64).init();
    defer wide.deinit();
    try testing.expect(wide.append(90000));
    const overflow = Variant.wrap(@TypeOf(wide), &wide);
    try testing.expectError(error.InvalidArgument, setter.call.?(probe, &.{&overflow}));
    setter.ptr_call.?(probe, &.{@ptrCast(&wide.raw)}, null);
    try testing.expectEqual(@as(i16, 7), probe.prices.get(0).?);
    const dict_setter = Method.setter("set_stock", "stock");
    var invalid_stock = gdzig.TypedDictionary(i64, i64).init();
    defer invalid_stock.deinit();
    try testing.expect(invalid_stock.set(-1, 44));
    dict_setter.ptr_call.?(probe, &.{@ptrCast(&invalid_stock.raw)}, null);
    try testing.expectEqual(@as(usize, 0), probe.stock.size());
}

test "the inspector exposes engine element names and the read-only snapshot flag" {
    gdzig.testing.loadModule(@This());
    const Name = gdzig.builtin.StringName;
    const String = gdzig.builtin.String;
    const Hint = gdzig.global.PropertyHint;
    var list = gdzig.class.ClassDb.classGetPropertyList(.fromType(Inventory), .{ .no_inheritance = true });
    defer list.deinit();
    var seen: u8 = 0;
    for (0..@intCast(list.size())) |i| {
        const row = list.indexConst(i);
        if (row.tag != .dictionary) continue;
        const info = &row.data.dictionary;
        const name_key = Variant.wrap(Name, &.fromComptimeLatin1("name"));
        const hint_key = Variant.wrap(Name, &.fromComptimeLatin1("hint"));
        const text_key = Variant.wrap(Name, &.fromComptimeLatin1("hint_string"));
        const usage_key = Variant.wrap(Name, &.fromComptimeLatin1("usage"));
        var name = info.indexConst(&name_key).as(String) orelse continue;
        defer name.deinit();
        var tmp: [64]u8 = undefined;
        const field = name.toUtf8Buf(&tmp);
        const bit: u8 = if (std.mem.eql(u8, field, "prices")) 1 else if (std.mem.eql(u8, field, "stock")) 2 else if (std.mem.eql(u8, field, "counts")) 4 else if (std.mem.eql(u8, field, "names")) 8 else continue;
        const hint = if (bit == 1) Hint.property_hint_array_type else Hint.property_hint_dictionary_type;
        try testing.expectEqual(@as(i64, @backingInt(hint)), info.indexConst(&hint_key).as(i64).?);
        var desc = info.indexConst(&text_key).as(String).?;
        defer desc.deinit();
        const expected = if (bit == 1) "int" else if (bit == 8) "String;int" else "int;int";
        try testing.expectEqualStrings(expected, desc.toUtf8Buf(&tmp));
        if (bit == 8) {
            const usage: gdzig.global.PropertyUsageFlags = @bitCast(@as(u32, @intCast(info.indexConst(&usage_key).as(i64).?)));
            try testing.expect(usage.property_usage_read_only and !usage.property_usage_storage);
        }
        seen |= bit;
    }
    try testing.expectEqual(@as(u8, 15), seen);
}

test "keys and values are validated separately, and wide integer bit patterns and enum tags round-trip safely" {
    const Kind = enum(i16) { rare = -4, common = 7 };
    var table = gdzig.TypedDictionary(u64, Kind).init();
    defer table.deinit();
    const key = std.math.maxInt(u64);
    try testing.expect(table.set(key, .rare));
    try testing.expectEqual(Kind.rare, table.get(key).?);
    _ = table.raw.set(.init(i64, -1), .init(i64, 199));
    try testing.expect(table.get(key) == null);
    var source = Counts.init(allocator);
    defer source.deinit();
    try source.put(5, 10);
    var denied = Dictionary.init();
    defer denied.deinit();
    _ = denied.set(.init(i64, -1), .init(i64, 2));
    try testing.expectError(error.InvalidKey, gdzig.containers.replaceHashMap(&source, denied));
    try testing.expectEqual(@as(i16, 10), source.get(5).?);
}

test "after an object is removed, liveness is checked by instance id and a stale node is not returned" {
    var list = gdzig.TypedArray(*Node).init();
    defer list.deinit();
    const node = Node.init();
    try testing.expect(list.append(node));
    try testing.expectEqual(node, list.get(0).?);
    node.destroy();
    try testing.expect(list.get(0) == null);
}

test "an untyped array returns an independent Variant, and narrow floats reject finite overflow" {
    var entries = gdzig.TypedArray(Variant).init();
    defer entries.deinit();
    try testing.expect(entries.append(.init(i64, -11)));
    const item = entries.get(0) orelse return error.NoItem;
    defer item.deinit();
    try testing.expectEqual(@as(i64, -11), item.as(i64).?);
    var large = gdzig.TypedArray(f64).init();
    defer large.deinit();
    try testing.expect(large.append(std.math.floatMax(f64)));
    try testing.expect(gdzig.TypedArray(f32).fromArray(large.raw) == null);
}


const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const allocator = gdzig.testing.allocator;
const Dictionary = gdzig.builtin.Dictionary;
const Node = gdzig.class.Node;
const Variant = gdzig.builtin.Variant;
