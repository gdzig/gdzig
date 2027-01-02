const NarrowEnum = enum(i32) {
    zero = 0,
    two = 2,
    neg = -1,
};

const NarrowFlags = @import("zig_compat").TestFlags(u32, &.{ "a", "b", "_pad" });

test "basic construction - nil" {
    const nil = Variant.nil;
    try testing.expectEqual(Variant.Tag.nil, nil.tag);
}

test "basic construction - int" {
    const int = Variant.init(i64, 42);
    try testing.expectEqual(Variant.Tag.int, int.tag);
}

test "basic construction - float" {
    const float = Variant.init(f64, 3.14);
    try testing.expectEqual(Variant.Tag.float, float.tag);
}

test "basic construction - bool" {
    const b = Variant.init(bool, true);
    try testing.expectEqual(Variant.Tag.bool, b.tag);
}

test "basic construction - string" {
    var str = String.fromLatin1("hello");
    defer str.deinit();
    const str_var = Variant.init(String, str);
    defer str_var.deinit();
    try testing.expectEqual(Variant.Tag.string, str_var.tag);
}

test "basic construction - string from utf8" {
    const input = "h\u{e9}llo \u{2728} \u{65e5}\u{672c}\u{8a9e}";

    var str = try String.fromUtf8(input);
    defer str.deinit();

    var buf: [128]u8 = undefined;
    const slice = str.toUtf8Buf(&buf);
    try testing.expectEqualStrings(input, slice);
}

test "basic construction - string from utf16" {
    const arr = [_]u16{ 'h', 'i', 0x2728 }; // "hi✨"
    const input: []const u16 = arr[0..];

    var str = try String.fromUtf16(input, true);
    defer str.deinit();

    var buf: [16]u16 = undefined;
    const slice = str.toUtf16Buf(&buf);
    try testing.expectEqualSlices(u16, input, slice);
}

test "clone" {
    const original = Variant.init(i64, 123);
    defer original.deinit();

    const cloned = original.clone();
    defer cloned.deinit();

    try testing.expectEqual(Variant.Tag.int, cloned.tag);
    const cloned_val = cloned.as(i64) orelse return error.CastFailed;
    try testing.expectEqual(@as(i64, 123), cloned_val);
}

test "stringify" {
    const int = Variant.init(i64, 42);
    defer int.deinit();

    var string = int.stringify();
    defer string.deinit();

    var buf: [64]u8 = undefined;
    const slice = string.toUtf8Buf(&buf);
    try testing.expectEqualStrings("42", slice);
}

test "booleanize" {
    const int = Variant.init(i64, 1);
    defer int.deinit();
    try testing.expect(int.booleanize());

    const zero_var = Variant.init(i64, 0);
    defer zero_var.deinit();
    try testing.expect(!zero_var.booleanize());

    try testing.expect(!Variant.nil.booleanize());

    const true_var = Variant.init(bool, true);
    defer true_var.deinit();
    try testing.expect(true_var.booleanize());

    const false_var = Variant.init(bool, false);
    defer false_var.deinit();
    try testing.expect(!false_var.booleanize());
}

test "hash" {
    const var1 = Variant.init(i64, 42);
    defer var1.deinit();

    const var2 = Variant.init(i64, 42);
    defer var2.deinit();

    const var3 = Variant.init(i64, 43);
    defer var3.deinit();

    try testing.expectEqual(var1.hash(), var2.hash());
    try testing.expect(var1.hashCompare(var2));
    try testing.expect(!var1.hashCompare(var3));
}

test "duplicate" {
    const int = Variant.init(i64, 42);
    defer int.deinit();

    const shallow = int.duplicate(false);
    defer shallow.deinit();
    try testing.expectEqual(Variant.Tag.int, shallow.tag);
    const shallow_val = shallow.as(i64) orelse return error.CastFailed;
    try testing.expectEqual(@as(i64, 42), shallow_val);

    const deep = int.duplicate(true);
    defer deep.deinit();
    try testing.expectEqual(Variant.Tag.int, deep.tag);
    const deep_val = deep.as(i64) orelse return error.CastFailed;
    try testing.expectEqual(@as(i64, 42), deep_val);
}

test "tag helpers - getName" {
    var int_name = Variant.Tag.int.getName();
    defer int_name.deinit();
    var buf1: [64]u8 = undefined;
    const int_slice = int_name.toUtf8Buf(&buf1);
    try testing.expectEqualStrings("int", int_slice);

    var string_name = Variant.Tag.string.getName();
    defer string_name.deinit();
    var buf2: [64]u8 = undefined;
    const str_slice = string_name.toUtf8Buf(&buf2);
    try testing.expectEqualStrings("String", str_slice);
}

test "tag helpers - canConvert" {
    try testing.expect(Variant.Tag.canConvert(.int, .float));
    try testing.expect(Variant.Tag.canConvert(.int, .string));
    try testing.expect(Variant.Tag.canConvert(.float, .int));
    try testing.expect(Variant.Tag.canConvertStrict(.int, .int));
}

test "operators - arithmetic" {
    const a = Variant.init(i64, 10);
    defer a.deinit();
    const b = Variant.init(i64, 5);
    defer b.deinit();

    const sum = try a.add(b);
    defer sum.deinit();
    const sum_val = sum.as(i64) orelse return error.CastFailed;
    try testing.expectEqual(@as(i64, 15), sum_val);

    const diff = try a.sub(b);
    defer diff.deinit();
    const diff_val = diff.as(i64) orelse return error.CastFailed;
    try testing.expectEqual(@as(i64, 5), diff_val);

    const prod = try a.mul(b);
    defer prod.deinit();
    const prod_val = prod.as(i64) orelse return error.CastFailed;
    try testing.expectEqual(@as(i64, 50), prod_val);

    const quot = try a.div(b);
    defer quot.deinit();
    const quot_val = quot.as(i64) orelse return error.CastFailed;
    try testing.expectEqual(@as(i64, 2), quot_val);
}

test "operators - comparison" {
    const a = Variant.init(i64, 10);
    defer a.deinit();
    const b = Variant.init(i64, 5);
    defer b.deinit();

    try testing.expect(a.eql(a));
    try testing.expect(!a.eql(b));

    try testing.expect(a.notEql(b));
    try testing.expect(!a.notEql(a));

    try testing.expect(b.lessThan(a));
    try testing.expect(!a.lessThan(b));

    try testing.expect(a.greaterThan(b));
    try testing.expect(!b.greaterThan(a));

    try testing.expect(b.lessThanOrEql(a));
    try testing.expect(a.lessThanOrEql(a));

    try testing.expect(a.greaterThanOrEql(b));
    try testing.expect(a.greaterThanOrEql(a));
}

test "operators - modulo and negation" {
    const a = Variant.init(i64, 10);
    defer a.deinit();
    const b = Variant.init(i64, 5);
    defer b.deinit();

    const remainder = try a.mod(b);
    defer remainder.deinit();
    const mod_val = remainder.as(i64) orelse return error.CastFailed;
    try testing.expectEqual(@as(i64, 0), mod_val);

    const negated = try a.neg();
    defer negated.deinit();
    const neg_val = negated.as(i64) orelse return error.CastFailed;
    try testing.expectEqual(@as(i64, -10), neg_val);
}

test "operators - power" {
    const c = Variant.init(i64, 2);
    defer c.deinit();
    const d = Variant.init(i64, 3);
    defer d.deinit();
    const power = try c.pow(d);
    defer power.deinit();
    const pow_val = power.as(i64) orelse return error.CastFailed;
    try testing.expectEqual(@as(i64, 8), pow_val);
}

test "narrow enum init/as roundtrip" {
    const v = Variant.init(NarrowEnum, .two);
    defer v.deinit();
    try testing.expectEqual(Variant.Tag.int, v.tag);
    try testing.expectEqual(@as(i64, 2), v.as(i64).?);
    try testing.expectEqual(NarrowEnum.two, v.as(NarrowEnum).?);
}

test "negative narrow enum preserves sign through the slot" {
    const v = Variant.init(NarrowEnum, .neg);
    defer v.deinit();
    try testing.expectEqual(@as(i64, -1), v.as(i64).?);
    try testing.expectEqual(NarrowEnum.neg, v.as(NarrowEnum).?);
}

test "packed flags init/as roundtrip" {
    const flags = NarrowFlags{ .a = true, .b = true };
    const v = Variant.init(NarrowFlags, flags);
    defer v.deinit();
    try testing.expectEqual(@as(i64, 0b11), v.as(i64).?);
    try testing.expectEqual(@as(u32, 0b11), @as(u32, @bitCast(v.as(NarrowFlags).?)));
}

test "inline POD Variant ABI parity across Godot 4 engine operations" {
    const Vector2 = gdzig.builtin.Vector2;
    const Vector2i = gdzig.builtin.Vector2i;
    const Rect2 = gdzig.builtin.Rect2;
    const Rect2i = gdzig.builtin.Rect2i;
    const Vector3 = gdzig.builtin.Vector3;
    const Vector3i = gdzig.builtin.Vector3i;
    const Vector4 = gdzig.builtin.Vector4;
    const Vector4i = gdzig.builtin.Vector4i;
    const Plane = gdzig.builtin.Plane;
    const Quaternion = gdzig.builtin.Quaternion;
    const Color = gdzig.builtin.Color;
    const Dictionary = gdzig.builtin.Dictionary;

    const vf = Variant.init(f64, 3.141592653589793);
    defer vf.deinit();
    var sf = vf.stringify();
    defer sf.deinit();
    var sbuf: [64]u8 = undefined;
    try testing.expect(std.mem.startsWith(u8, sf.toUtf8Buf(&sbuf), "3.14159265"));
    const wrapped_f = Variant.wrap(f64, &@as(f64, 3.141592653589793));
    try testing.expect(vf.eql(wrapped_f));
    try testing.expect(vf.hashCompare(wrapped_f));

    const v2 = Variant.init(Vector2, .{ .x = 1.5, .y = -2.25 });
    const v2i = Variant.init(Vector2i, .{ .x = 7, .y = -9 });
    const r2 = Variant.init(Rect2, .{ .position = .{ .x = 1, .y = 2 }, .size = .{ .x = 3, .y = 4 } });
    const r2i = Variant.init(Rect2i, .{ .position = .{ .x = 5, .y = 6 }, .size = .{ .x = 7, .y = 8 } });
    const v3 = Variant.init(Vector3, .{ .x = 1.25, .y = -2.5, .z = 3.75 });
    const v3i = Variant.init(Vector3i, .{ .x = -1, .y = 2, .z = -3 });
    const v4 = Variant.init(Vector4, .{ .x = 1, .y = 2, .z = 3, .w = 4 });
    const v4i = Variant.init(Vector4i, .{ .x = 10, .y = 20, .z = 30, .w = 40 });
    const pl = Variant.init(Plane, .{ .normal = .{ .x = 0, .y = 1, .z = 0 }, .d = 2.5 });
    const q = Variant.init(Quaternion, .{ .x = 0, .y = 0, .z = 0, .w = 1 });
    const col = Variant.init(Color, .{ .r = 0.25, .g = 0.5, .b = 0.75, .a = 1.0 });

    // Roundtrip through real Godot Dictionary verifies Godot reads our exact inline POD ABI.
    var d = Dictionary.init();
    defer d.deinit();
    inline for (.{
        .{ "f", vf, f64 },
        .{ "v2", v2, Vector2 },
        .{ "v2i", v2i, Vector2i },
        .{ "r2", r2, Rect2 },
        .{ "r2i", r2i, Rect2i },
        .{ "v3", v3, Vector3 },
        .{ "v3i", v3i, Vector3i },
        .{ "v4", v4, Vector4 },
        .{ "v4i", v4i, Vector4i },
        .{ "pl", pl, Plane },
        .{ "q", q, Quaternion },
        .{ "col", col, Color },
    }) |entry| {
        var ks = String.fromLatin1(entry[0]);
        defer ks.deinit();
        _ = d.set(ks.asVariant(), entry[1]);
        const fetched = d.get(ks.asVariant(), .{});
        defer fetched.deinit();
        try testing.expect(fetched.eql(entry[1]));
        try testing.expectEqual(entry[1].as(entry[2]).?, fetched.as(entry[2]).?);
    }
}

test "Variant pointer-receiver mutators and Dictionary.setTyped work safely" {
    const Array = gdzig.builtin.Array;
    const Dictionary = gdzig.builtin.Dictionary;
    const StringName = gdzig.builtin.StringName;

    var arr = Array.init();
    defer arr.deinit();
    arr.setTyped(i64, null);
    try testing.expect(arr.isTyped());
    arr.pushBack(Variant.init(i64, 10));
    arr.pushBack(Variant.init(i64, 20));
    // Exercises Array.index / Array.indexConst (@alignCast).
    try testing.expectEqual(@as(i64, 20), arr.indexConst(1).as(i64).?);
    arr.index(0).* = Variant.init(i64, 15);
    try testing.expectEqual(@as(i64, 15), arr.indexConst(0).as(i64).?);
    var va = Variant.init(Array, arr);
    defer va.deinit();

    // Exercises Variant.setIndexed (@ptrCast(self)) and Variant.call (@ptrCast(self)).
    try va.setIndexed(1, Variant.init(i64, 99));
    const got_idx = try va.getIndexed(1);
    defer got_idx.deinit();
    try testing.expectEqual(@as(i64, 99), got_idx.as(i64).?);

    const sz = try va.call(StringName.fromComptimeLatin1("size"), &.{});
    defer sz.deinit();
    try testing.expectEqual(@as(i64, 2), sz.as(i64).?);

    // Exercises Variant.set / setKeyed / setNamed and Dictionary.setTyped(*Dictionary).
    var dict = Dictionary.init();
    defer dict.deinit();
    dict.setTyped(String, i64, null, null);
    try testing.expect(dict.isTyped());

    // Exercises Dictionary.index / Dictionary.indexConst (@alignCast + borrowed key).
    var k0 = String.fromLatin1("zero");
    defer k0.deinit();
    const kv0 = k0.asVariant();
    dict.index(&kv0).* = Variant.init(i64, 123);
    try testing.expectEqual(@as(i64, 123), dict.indexConst(&kv0).as(i64).?);

    var vd = Variant.init(Dictionary, dict);
    defer vd.deinit();
    var k1 = String.fromLatin1("alpha");
    defer k1.deinit();
    try vd.set(k1.asVariant(), Variant.init(i64, 7));
    try vd.setKeyed(k1.asVariant(), Variant.init(i64, 11));
    const v1 = vd.getKeyed(k1.asVariant()) orelse return error.MissingKey;
    defer v1.deinit();
    try testing.expectEqual(@as(i64, 11), v1.as(i64).?);

    var vv3 = Variant.init(gdzig.builtin.Vector3, .{ .x = 1.0, .y = 2.0, .z = 3.0 });
    try vv3.setNamed(StringName.fromComptimeLatin1("y"), Variant.init(f64, 42.5));
    try testing.expectApproxEqAbs(@as(f32, 42.5), vv3.as(gdzig.builtin.Vector3).?.y, 1e-5);
}

test "String UTF-8/Latin1 exact-fit buffers, tryToUtf8Buf, utf8Len, and toUtf8Alloc" {
    const zh = "\u{6D4B}\u{8BD5}\u{6587}\u{00B7}\u{5B57}\u{7B26}"; // 17 UTF-8 bytes
    var s = try String.fromUtf8(zh);
    defer s.deinit();

    try testing.expectEqual(zh.len, s.utf8Len());

    // Exact-fit buffer (no trailing NUL room!): must NOT over-read or corrupt slice length.
    var exact_buf: [zh.len]u8 = undefined;
    try testing.expectEqualStrings(zh, s.toUtf8Buf(&exact_buf));
    try testing.expectEqualStrings(zh, s.tryToUtf8Buf(&exact_buf).?);

    // Undersized buffer: tryToUtf8Buf returns null cleanly; toUtf8Buf stops on codepoint boundary.
    var small_buf: [zh.len - 1]u8 = undefined;
    try testing.expect(s.tryToUtf8Buf(&small_buf) == null);
    const trunc = s.toUtf8Buf(&small_buf);
    try testing.expect(trunc.len <= small_buf.len and std.unicode.utf8ValidateSlice(trunc));

    // 4-byte emoji UTF-8 roundtrip + exact byte match against Godot's C API.
    const emoji = "hi\u{2728}\u{1F40E}";
    var se = try String.fromUtf8(emoji);
    defer se.deinit();
    var ebuf: [32]u8 = undefined;
    try testing.expectEqualStrings(emoji, se.tryToUtf8Buf(&ebuf).?);
    try testing.expectEqual(emoji.len, se.utf8Len());

    // Exact allocation helper.
    const owned = try s.toUtf8Alloc(gdzig.testing.allocator);
    defer gdzig.testing.allocator.free(owned);
    try testing.expectEqualStrings(zh, owned);

    // Empty string and zero-length buffer safety.
    var empty_s = String.fromLatin1("");
    defer empty_s.deinit();
    var zero_buf: [0]u8 = .{};
    try testing.expectEqual(@as(usize, 0), empty_s.utf8Len());
    try testing.expectEqualStrings("", empty_s.tryToUtf8Buf(&zero_buf).?);
    try testing.expect(s.tryToUtf8Buf(&zero_buf) == null);

    // Latin-1 parity: non-Latin-1 codepoints (> 0xFF) map to '?' matching Godot String::latin1().
    var mixed = try String.fromUtf8("A\u{00E9}\u{6D6E}Z");
    defer mixed.deinit();
    var lbuf: [8]u8 = undefined;
    try testing.expectEqualSlices(u8, &.{ 'A', 0xE9, '?', 'Z' }, mixed.toLatin1Buf(&lbuf));
}

test "Packed*Array zero-loop asSlice, asConstSlice, fromSlice, copyToSlice, and @alignCast index" {
    const Vector2 = gdzig.builtin.Vector2;
    const Vector3 = gdzig.builtin.Vector3;
    const Vector4 = gdzig.builtin.Vector4;
    const Color = gdzig.builtin.Color;

    // PackedByteArray
    var pba = gdzig.builtin.PackedByteArray.fromSlice(&.{ 1, 2, 3, 255 });
    defer pba.deinit();
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3, 255 }, pba.asConstSlice());
    pba.asSlice()[1] = 42;
    try testing.expectEqual(@as(u8, 42), pba.indexConst(1).*);
    var out_u8: [2]u8 = undefined;
    try testing.expectEqualSlices(u8, &.{ 1, 42 }, pba.copyToSlice(&out_u8));

    // Empty safety across asSlice/asConstSlice/fromSlice
    var empty_pba = gdzig.builtin.PackedByteArray.fromSlice(&.{});
    defer empty_pba.deinit();
    try testing.expectEqual(@as(usize, 0), empty_pba.asSlice().len);
    try testing.expectEqual(@as(usize, 0), empty_pba.asConstSlice().len);

    // PackedInt32Array & PackedInt64Array
    var pi32 = gdzig.builtin.PackedInt32Array.fromSlice(&.{ -7, 0, 99 });
    defer pi32.deinit();
    try testing.expectEqualSlices(i32, &.{ -7, 0, 99 }, pi32.asConstSlice());
    pi32.asSlice()[0] = 11;
    try testing.expectEqual(@as(i32, 11), pi32.indexConst(0).*);

    var pi64 = gdzig.builtin.PackedInt64Array.fromSlice(&.{ -1_000_000_000_000, 42 });
    defer pi64.deinit();
    try testing.expectEqualSlices(i64, &.{ -1_000_000_000_000, 42 }, pi64.asConstSlice());

    // PackedFloat32Array & PackedFloat64Array
    var pf32 = gdzig.builtin.PackedFloat32Array.fromSlice(&.{ 1.5, -2.25, 3.75 });
    defer pf32.deinit();
    try testing.expectEqualSlices(f32, &.{ 1.5, -2.25, 3.75 }, pf32.asConstSlice());

    var pf64 = gdzig.builtin.PackedFloat64Array.fromSlice(&.{ 3.141592653589793, -0.5 });
    defer pf64.deinit();
    try testing.expectEqualSlices(f64, &.{ 3.141592653589793, -0.5 }, pf64.asConstSlice());

    // PackedVector2Array, PackedVector3Array, PackedVector4Array, PackedColorArray (@alignCast + bulk copy)
    const v2s = [_]Vector2{ .{ .x = 1, .y = 2 }, .{ .x = -3, .y = 4 } };
    var pv2 = gdzig.builtin.PackedVector2Array.fromSlice(&v2s);
    defer pv2.deinit();
    try testing.expectEqualSlices(Vector2, &v2s, pv2.asConstSlice());
    pv2.index(1).x = 9;
    try testing.expectEqual(@as(f32, 9), pv2.indexConst(1).x);

    const v3s = [_]Vector3{ .{ .x = 1, .y = 2, .z = 3 }, .{ .x = 4, .y = 5, .z = 6 } };
    var pv3 = gdzig.builtin.PackedVector3Array.fromSlice(&v3s);
    defer pv3.deinit();
    try testing.expectEqualSlices(Vector3, &v3s, pv3.asConstSlice());
    pv3.index(0).y = -8;
    try testing.expectEqual(@as(f32, -8), pv3.asConstSlice()[0].y);
    var out_v3: [2]Vector3 = undefined;
    try testing.expectEqual(@as(usize, 2), pv3.copyToSlice(&out_v3).len);
    try testing.expectEqual(@as(f32, -8), out_v3[0].y);

    const v4s = [_]Vector4{.{ .x = 1, .y = 2, .z = 3, .w = 4 }};
    var pv4 = gdzig.builtin.PackedVector4Array.fromSlice(&v4s);
    defer pv4.deinit();
    try testing.expectEqualSlices(Vector4, &v4s, pv4.asConstSlice());
    pv4.index(0).w = 9;
    try testing.expectEqual(@as(f32, 9), pv4.indexConst(0).w);

    const cols = [_]Color{.{ .r = 0.25, .g = 0.5, .b = 0.75, .a = 1.0 }};
    var pcol = gdzig.builtin.PackedColorArray.fromSlice(&cols);
    defer pcol.deinit();
    try testing.expectEqualSlices(Color, &cols, pcol.asConstSlice());
    pcol.index(0).r = 0.9;
    try testing.expectApproxEqAbs(@as(f32, 0.9), pcol.indexConst(0).r, 1e-6);

    // PackedStringArray asSlice / asConstSlice / @alignCast index
    var psa = gdzig.builtin.PackedStringArray.init();
    defer psa.deinit();
    try testing.expectEqual(@as(usize, 0), psa.asConstSlice().len);
    var s0 = String.fromLatin1("alpha");
    defer s0.deinit();
    var s1 = String.fromLatin1("beta");
    defer s1.deinit();
    _ = psa.append(s0);
    _ = psa.append(s1);
    const ss = psa.asConstSlice();
    try testing.expectEqual(@as(usize, 2), ss.len);
    var sb: [16]u8 = undefined;
    try testing.expectEqualStrings("alpha", ss[0].toUtf8Buf(&sb));
    try testing.expectEqualStrings("beta", psa.indexConst(1).toUtf8Buf(&sb));
}

test "cached classTag downcast and instanceFromId preserve exact engine type semantics" {
    const Node = gdzig.class.Node;
    const Node3d = gdzig.class.Node3d;
    const Node2d = gdzig.class.Node2d;
    const Object = gdzig.class.Object;

    const n3 = Node3d.init();
    defer Object.upcast(n3).destroy();
    const id = Object.upcast(n3).getInstanceId();

    // Self-cast short-circuit & upcast->downcast cached tag roundtrip
    try testing.expectEqual(n3, gdzig.class.downcast(*Node3d, n3).?);
    try testing.expectEqual(n3, Node3d.downcast(n3).?);
    const as_node: *Node = .upcast(n3);
    try testing.expectEqual(n3, gdzig.class.downcast(*Node3d, as_node).?);
    try testing.expectEqual(n3, Node3d.downcast(as_node).?);
    try testing.expect(gdzig.class.downcast(*Node2d, as_node) == null);
    try testing.expect(Node2d.downcast(as_node) == null);

    // instanceFromId with self-Object fast path and cached Node3d tag
    try testing.expectEqual(Object.upcast(n3), gdzig.class.instanceFromId(*Object, id).?);
    try testing.expectEqual(n3, gdzig.class.instanceFromId(*Node3d, id).?);
    try testing.expect(gdzig.class.instanceFromId(*Node2d, id) == null);
    try testing.expect(gdzig.class.instanceFromId(*Node3d, 0) == null);
}

test "borrowed arrays and dictionaries match the engine layout, and clones stay valid after the source container is destroyed" {
    const Array = gdzig.builtin.Array;
    const Dictionary = gdzig.builtin.Dictionary;
    const key = Variant.init(i64, 3);
    inline for (.{ Array, Dictionary }) |T| {
        const saved = blk: {
            var source = T.init();
            defer source.deinit();
            const item = Variant.init(i64, 73);
            if (T == Array) source.append(item) else _ = source.set(key, item);

            // Compare only the handle width of the active payload. Alignment padding and inactive parts of the outer union are uninitialized.
            const official = Variant.init(T, source);
            defer official.deinit();
            const borrowed = Variant.wrap(T, &source);
            try testing.expectEqual(official.tag, borrowed.tag);
            try testing.expectEqualSlices(u8, std.mem.asBytes(&official.data)[0..@sizeOf(T)], std.mem.asBytes(&borrowed.data)[0..@sizeOf(T)]);
            break :blk borrowed.clone();
        };
        defer saved.deinit();
        var decoded = saved.as(T) orelse return error.MissingContainer;
        defer decoded.deinit();
        const element = if (T == Array) decoded.indexConst(0) else decoded.indexConst(&key);
        try testing.expectEqual(@as(i64, 73), element.as(i64).?);
    }
}

const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const String = gdzig.builtin.String;
const Variant = gdzig.builtin.Variant;
