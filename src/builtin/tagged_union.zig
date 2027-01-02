//! A tagged union uses a Dictionary in Godot. tag is an integer constant registered with ClassDB,
//! and value is the Variant of the active branch. A void branch must also store nil explicitly.
//! Even if several branches have the same type or use non-contiguous enum values, the original branch is restored after a round trip.

const std = @import("std");
const gdzig = @import("gdzig");
const Variant = gdzig.builtin.Variant;
const Dictionary = gdzig.builtin.Dictionary;
const StringName = gdzig.builtin.StringName;

fn key(comptime name: [:0]const u8) Variant {
    return Variant.wrap(StringName, &StringName.fromComptimeLatin1(name));
}

/// Use only in a newly created untyped dictionary, and write each key once. Godot initializes a new slot to nil,
/// and the new Variant is taken over directly. Borrowed strings, containers, or objects must not be written here directly.
inline fn insertOwned(dict: *Dictionary, comptime name: [:0]const u8, value: Variant) void {
    const k = key(name);
    const dest = dict.index(&k);
    std.debug.assert(dest.tag == .nil);
    dest.* = value;
}

/// Borrowed only until this decode finishes. A missing key may return a null pointer or point at nil,
/// so an empty payload still has to confirm that the key exists. A read-only query does not add keys to a dictionary passed from a script.
inline fn lookup(dict: *const Dictionary, comptime name: [:0]const u8) ?*const Variant {
    const k = key(name);
    const ptr = gdzig.raw.dictionaryOperatorIndexConst(dict.constPtr(), k.constPtr()) orelse return null;
    return @ptrCast(@alignCast(ptr));
}

/// Return a dictionary owned by the caller. Scalars and newly created payloads are transferred directly, and borrowed values are still copied by the engine.
pub fn encode(value: anytype) Dictionary {
    var dict = Dictionary.init();
    const tag = Variant.init(i64, @intCast(@backingInt(std.meta.activeTag(value))));
    insertOwned(&dict, "tag", tag);
    switch (value) {
        inline else => |v| {
            const V = @TypeOf(v);
            switch (@typeInfo(V)) {
                .void => insertOwned(&dict, "value", .nil),
                .int => |i| {
                    const wide: i64 = if (i.bits == 64 and i.signedness == .unsigned)
                        @bitCast(v)
                    else
                        @intCast(v);
                    insertOwned(&dict, "value", Variant.init(i64, wide));
                },
                .float => insertOwned(&dict, "value", Variant.init(f64, @floatCast(v))),
                else => {
                    if (comptime Variant.Tag.allocatesForType(V)) {
                        insertOwned(&dict, "value", Variant.init(V, v));
                    } else if (comptime @typeInfo(V) == .pointer and !gdzig.class.isClassPtr(V)) {
                        _ = dict.set(key("value"), Variant.wrap(std.meta.Child(V), v));
                    } else {
                        const local = v;
                        _ = dict.set(key("value"), Variant.wrap(V, &local));
                    }
                },
            }
        },
    }
    return dict;
}

/// The input may come from a script. Validate the tag and payload before constructing the union, avoiding an invalid enum conversion or narrowing overflow.
pub fn decode(comptime T: type, dict: Dictionary) ?T {
    const tag = lookup(&dict, "tag") orelse return null;
    const id = tag.as(i64) orelse return null;

    const info = @typeInfo(T).@"union";
    inline for (info.field_names, info.field_types) |name, F| {
        if (id == @backingInt(@field(std.meta.Tag(T), name))) {
            // Look up the payload only after the branch is confirmed. An unknown tag does not need to touch value, and an ordinary payload is looked up once.
            const payload = lookup(&dict, "value") orelse return null;
            if (payload.tag == .nil and !dict.has(key("value"))) return null;
            if (F == void) return if (payload.tag == .nil) @unionInit(T, name, {}) else null;
            return @unionInit(T, name, decodePayload(F, payload.*) orelse return null);
        }
    }
    return null;
}

fn decodePayload(comptime F: type, payload: Variant) ?F {
    switch (@typeInfo(F)) {
        .int => {
            const n = payload.as(i64) orelse return null;
            if (F == u64) return @bitCast(n);
            return std.math.cast(F, n);
        },
        .float => return @floatCast(payload.as(f64) orelse return null),
        .@"enum" => |e| {
            const n = payload.as(i64) orelse return null;
            inline for (e.field_names, e.field_values) |name, v| {
                if (n == v) return @field(F, name);
            }
            return null;
        },
        .@"struct" => |s| if (s.backing_integer) |I| {
            return @bitCast(std.math.cast(I, payload.as(i64) orelse return null) orelse return null);
        },
        else => {},
    }
    if (comptime gdzig.class.isClassPtr(F) or gdzig.class.isNullableClassPtr(F)) {
        if (payload.tag == .nil) return payload.as(F);
        const obj = payload.as(*gdzig.class.Object) orelse return null;
        const target = gdzig.class.downcast(gdzig.class.ClassPtrOf(F), obj) orelse return null;
        return @as(F, target);
    }
    return payload.as(F);
}

/// Union decoding follows the ownership rules of Variant.as. Release only builtins owned by the current active
/// branch, and do not release borrowed object pointers. Nested unions follow the same rules.
pub fn release(value: anytype) void {
    switch (@typeInfo(@TypeOf(value))) {
        .@"union" => switch (value) {
            inline else => |v| release(v),
        },
        .@"struct" => if (@hasDecl(@TypeOf(value), "deinit")) {
            var owned = value;
            owned.deinit();
        },
        else => {},
    }
}
