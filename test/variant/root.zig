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

test "call string methods with and without arguments" {
    var str = String.fromLatin1("abc");
    defer str.deinit();
    var value = Variant.init(String, str);
    defer value.deinit();

    const length = try value.call(.fromComptimeLatin1("length"), &.{});
    defer length.deinit();
    try testing.expectEqual(@as(i64, 3), length.as(i64).?);

    const index = Variant.init(i64, 1);
    defer index.deinit();
    const code = try value.call(.fromComptimeLatin1("unicode_at"), &.{&index});
    defer code.deinit();
    try testing.expectEqual(@as(i64, 'b'), code.as(i64).?);

    try testing.expectError(error.InvalidMethod, value.call(.fromComptimeLatin1("missing"), &.{}));
}

test "callStatic returns a string" {
    const code = Variant.init(i64, 'A');
    defer code.deinit();
    const result = try Variant.callStatic(.string, .fromComptimeLatin1("chr"), &.{&code});
    defer result.deinit();
    var str = result.as(String).?;
    defer str.deinit();
    var buf: [4]u8 = undefined;
    try testing.expectEqualStrings("A", str.toUtf8Buf(&buf));

    try testing.expectError(error.InvalidMethod, Variant.callStatic(.string, .fromComptimeLatin1("missing"), &.{}));
}

test "set and setKeyed update the dictionary" {
    var dict = Dictionary.init();
    defer dict.deinit();
    var value = Variant.init(Dictionary, dict);
    defer value.deinit();
    const key = Variant.init(i64, 1);
    defer key.deinit();
    const entry = Variant.init(i64, 42);
    defer entry.deinit();

    try value.set(key, entry);
    const first = try value.get(key);
    defer first.deinit();
    try testing.expect(first.eql(entry));

    try value.setKeyed(key, .nil);
    const second = try value.get(key);
    defer second.deinit();
    try testing.expectEqual(Variant.Tag.nil, second.tag);
}

test "setNamed and setIndexed update the vector in place" {
    var value = Variant.init(Vector2i, .zero);
    defer value.deinit();
    const component = Variant.init(i64, 7);
    defer component.deinit();

    try value.setNamed(.fromComptimeLatin1("x"), component);
    try value.setIndexed(1, component);
    try testing.expectEqual(Vector2i{ .x = 7, .y = 7 }, value.as(Vector2i).?);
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

const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const Dictionary = gdzig.builtin.Dictionary;
const String = gdzig.builtin.String;
const Variant = gdzig.builtin.Variant;
const Vector2i = gdzig.builtin.Vector2i;
