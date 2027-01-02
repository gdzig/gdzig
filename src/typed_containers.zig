//! Generic containers hold a single Godot Array or Dictionary handle directly.
//! Copy a container with copy. Passing it by value only borrows it, and owned builtins read out of it are released by the caller.

/// Coarse engine type of an element. Narrow integers are stored as int64 in the container and range-checked when read.
fn tagOf(comptime T: type) Variant.Tag {
    if (T == Variant) return .nil;
    if (T == void or T == comptime_int or T == comptime_float)
        @compileError("container elements need a storable runtime type");
    if (property_hint.isTypedArray(T) or property_hint.isTypedDictionary(T))
        @compileError("the engine does not support nested type parameters; use Array or Dictionary as the inner element");
    switch (@typeInfo(T)) {
        .int => |info| {
            if (info.bits > 64) @compileError("engine integers are at most 64 bits");
            return .int;
        },
        .float => |info| {
            if (info.bits > 64) @compileError("engine floats are at most 64 bits");
            return .float;
        },
        .pointer => if (!gdzig.class.isClassPtr(T)) @compileError("containers do not borrow ordinary Zig pointers; use String for text"),
        else => {},
    }
    return Variant.Tag.forType(T);
}

fn className(comptime T: type) StringName {
    if (comptime tagOf(T) != .object) return .empty;
    return class.className(std.meta.Child(gdzig.class.ClassPtrOf(T)));
}

/// Objects with the same Variant tag must also match the ClassDB name, so a script-specific array cannot be written as a base-class array.
fn classMatches(comptime T: type, name: StringName, script: Variant) bool {
    var owned_name = name;
    defer owned_name.deinit();
    defer script.deinit();
    // For an unbound script, the engine may return nil or an empty Object whose instance id is zero.
    const no_script = script.tag == .nil or (script.tag == .object and @backingInt(script.getObjectInstanceId()) == 0);
    return no_script and name.rawBits() == className(T).rawBits();
}

fn encode(comptime T: type, value: T) Variant {
    if (T == Variant) return value.clone();
    if (comptime tagOf(T) == .object) return Variant.wrap(T, &value).clone();
    return switch (@typeInfo(T)) {
        .int => .init(i64, if (T == u64) @bitCast(value) else @intCast(value)),
        .float => .init(f64, @floatCast(value)),
        else => .init(T, value),
    };
}

/// Returning null means the lookup failed. When T itself is a nullable class pointer, engine nil is a valid inner null.
fn decode(comptime T: type, value: Variant) ?T {
    if (T == Variant) return value.clone();
    if (comptime tagOf(T) == .object) {
        if (comptime gdzig.class.isNullableClassPtr(T)) {
            if (value.tag == .nil or (value.tag == .object and @backingInt(value.getObjectInstanceId()) == 0))
                return @as(T, null);
        }
        // An ordinary node can be destroyed before the container that holds it. Look up the live object by instance id instead of dereferencing the old pointer.
        if (value.tag != .object) return null;
        const ptr = gdzig.class.instanceFromId(gdzig.class.ClassPtrOf(T), @backingInt(value.getObjectInstanceId())) orelse return null;
        return @as(T, ptr);
    }
    if (value.tag != comptime tagOf(T)) return null;
    switch (@typeInfo(T)) {
        .int => return if (T == u64) @as(u64, @bitCast(value.data.int)) else std.math.cast(T, value.data.int),
        .float => {
            const n = value.data.float;
            if (std.math.isFinite(n) and @abs(n) > std.math.floatMax(T)) return null;
            return @floatCast(n);
        },
        .@"enum" => |e| {
            inline for (e.field_names, e.field_values) |name, n| {
                if (value.data.int == n) return @field(T, name);
            }
            return null;
        },
        .@"struct" => |s| if (s.backing_integer) |I| {
            const bits: I = if (I == u64) @bitCast(value.data.int) else std.math.cast(I, value.data.int) orelse return null;
            return @bitCast(bits);
        },
        else => {},
    }
    return value.as(T);
}

/// Engine tags do not express narrow integers, enum value ranges, or non-null object constraints. Only those types are checked item by item.
/// Ordinary containers compare metadata only at the binding boundary. The types checked here do not own temporary engine references.
fn needsCheck(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int => |i| i.bits < 64,
        .float => |f| f.bits < 64,
        .@"enum", .pointer => true,
        .@"struct" => |s| s.backing_integer != null,
        else => false,
    };
}

/// The engine type is set before the first element is written. Container contents are shared, but the Zig wrapper's stack address is not.
pub fn TypedArray(comptime T: type) type {
    const tag = comptime tagOf(T);
    return extern struct {
        const Self = @This();
        pub const GdzigArrayElement = T;
        raw: Array,

        pub fn init() Self {
            var array = Array.init();
            if (tag != .nil) gdzig.raw.arraySetTyped(array.ptr(), @backingInt(tag), className(T).constPtr(), Variant.nil.constPtr());
            return .{ .raw = array };
        }

        pub fn accepts(array: *const Array) bool {
            if (array.getTypedBuiltin() != @backingInt(tag)) return false;
            if (tag == .object and !classMatches(T, array.getTypedClassName(), array.getTypedScript())) return false;
            if (comptime needsCheck(T)) {
                for (0..@intCast(array.size())) |i| {
                    if (decode(T, array.indexConst(i).*) == null) return false;
                }
            }
            return true;
        }

        /// Share only containers whose metadata matches, and do not implicitly rewrite the type of the incoming array.
        pub fn fromArray(array: Array) ?Self {
            if (!accepts(&array)) return null;
            return .{ .raw = Array.copy(array) };
        }

        pub fn copy(other: Self) Self {
            return .{ .raw = Array.copy(other.raw) };
        }

        pub fn deinit(self: *Self) void {
            self.raw.deinit();
        }

        pub fn size(self: *const Self) usize {
            return @intCast(self.raw.size());
        }

        pub fn get(self: *const Self, index: usize) ?T {
            if (index >= self.size()) return null;
            return decode(T, self.raw.indexConst(index).*);
        }

        pub fn set(self: *Self, index: usize, value: T) bool {
            if (index >= self.size() or self.raw.isReadOnly()) return false;
            const item = encode(T, value);
            defer item.deinit();
            self.raw.set(@intCast(index), item);
            return true;
        }

        pub fn append(self: *Self, value: T) bool {
            if (self.raw.isReadOnly()) return false;
            const item = encode(T, value);
            defer item.deinit();
            self.raw.append(item);
            return true;
        }
    };
}

/// Since 4.4, a native dictionary can constrain keys and values separately. Variant means that side is unconstrained.
pub fn TypedDictionary(comptime K: type, comptime V: type) type {
    const kt = comptime tagOf(K);
    const vt = comptime tagOf(V);
    return extern struct {
        const Self = @This();
        pub const GdzigDictionaryKey = K;
        pub const GdzigDictionaryValue = V;
        raw: Dictionary,

        pub fn init() Self {
            return tryInit() catch @panic("typed dictionaries require Godot 4.4 or newer");
        }

        pub fn tryInit() error{UnsupportedEngine}!Self {
            if (kt == .nil and vt == .nil) return .{ .raw = Dictionary.init() };
            const set_typed = gdzig.raw.dictionarySetTyped orelse return error.UnsupportedEngine;
            var dict = Dictionary.init();
            set_typed(dict.ptr(), @backingInt(kt), className(K).constPtr(), Variant.nil.constPtr(), @backingInt(vt), className(V).constPtr(), Variant.nil.constPtr());
            return .{ .raw = dict };
        }

        fn matchesTypes(dict: *const Dictionary) bool {
            if (gdzig.raw.dictionarySetTyped == null) return kt == .nil and vt == .nil;
            if (dict.getTypedKeyBuiltin() != @backingInt(kt) or dict.getTypedValueBuiltin() != @backingInt(vt)) return false;
            if (kt == .object and !classMatches(K, dict.getTypedKeyClassName(), dict.getTypedKeyScript())) return false;
            if (vt == .object and !classMatches(V, dict.getTypedValueClassName(), dict.getTypedValueScript())) return false;
            return true;
        }

        pub fn accepts(dict: *const Dictionary) bool {
            if (!matchesTypes(dict)) return false;
            if (comptime needsCheck(K) or needsCheck(V)) {
                var keys = dict.keys();
                defer keys.deinit();
                for (0..@intCast(keys.size())) |i| {
                    const k = keys.indexConst(i);
                    if (comptime needsCheck(K)) {
                        if (decode(K, k.*) == null) return false;
                    }
                    if (comptime needsCheck(V)) {
                        if (decode(V, dict.indexConst(k).*) == null) return false;
                    }
                }
            }
            return true;
        }

        pub fn fromDictionary(dict: Dictionary) ?Self {
            if (!accepts(&dict)) return null;
            return .{ .raw = Dictionary.copy(dict) };
        }

        pub fn copy(other: Self) Self {
            return .{ .raw = Dictionary.copy(other.raw) };
        }

        pub fn deinit(self: *Self) void {
            self.raw.deinit();
        }

        pub fn size(self: *const Self) usize {
            return @intCast(self.raw.size());
        }

        pub fn has(self: *const Self, key: K) bool {
            const k = encode(K, key);
            defer k.deinit();
            return self.raw.has(k);
        }

        /// Confirm the key exists first, so a missing key is not decoded as a valid empty object.
        pub fn get(self: *const Self, key: K) ?V {
            const k = encode(K, key);
            defer k.deinit();
            if (!self.raw.has(k)) return null;
            return decode(V, self.raw.indexConst(&k).*);
        }

        pub fn set(self: *Self, key: K, value: V) bool {
            if (self.raw.isReadOnly()) return false;
            const k = encode(K, key);
            defer k.deinit();
            const v = encode(V, value);
            defer v.deinit();
            return self.raw.set(k, v);
        }

        pub fn erase(self: *Self, key: K) bool {
            if (self.raw.isReadOnly()) return false;
            const k = encode(K, key);
            defer k.deinit();
            return self.raw.erase(k);
        }
    };
}

/// A Zig text slice is converted into an independent engine String at the dictionary boundary. Other builtins are held normally by Variant.
fn mappedType(comptime T: type) type {
    return if (T == []const u8) gdzig.builtin.String else T;
}

fn mapType(comptime M: type) type {
    const Map = if (@typeInfo(M) == .pointer) std.meta.Child(M) else M;
    if (!property_hint.isHashMap(Map)) @compileError("exportHashMap requires a standard HashMap or HashMapUnmanaged");
    return Map;
}

pub fn ExportedMap(comptime M: type) type {
    const Pair = mapType(M).KV;
    return TypedDictionary(mappedType(@FieldType(Pair, "key")), mappedType(@FieldType(Pair, "value")));
}

fn boxedMapItem(comptime T: type, item: T) !Variant {
    if (T == []const u8) {
        var text = try gdzig.builtin.String.fromUtf8(item);
        defer text.deinit();
        return .init(gdzig.builtin.String, text);
    }
    return encode(T, item);
}

/// Return an independent engine dictionary. If conversion fails midway, release references already inserted, and never take over the source map's allocator.
pub fn exportHashMap(map: anytype) !ExportedMap(@TypeOf(map)) {
    const M = mapType(@TypeOf(map));
    var result = try ExportedMap(M).tryInit();
    errdefer result.deinit();
    var it = map.iterator();
    while (it.next()) |entry| {
        const key = try boxedMapItem(@FieldType(M.KV, "key"), entry.key_ptr.*);
        defer key.deinit();
        const value = try boxedMapItem(@FieldType(M.KV, "value"), entry.value_ptr.*);
        defer value.deinit();
        if (!result.raw.set(key, value)) return error.InvalidEntry;
    }
    if (result.size() != map.count()) return error.KeyCollision;
    return result;
}

/// Build the new map first with the original map's allocator and hash context. A type, range, key conflict, or memory check failure
/// releases only the temporary map. The old map is replaced only after the whole dictionary passes validation.
pub fn replaceHashMap(map: anytype, dict: Dictionary) !void {
    const M = mapType(@TypeOf(map));
    if (comptime !property_hint.writableMap(M)) @compileError("this hash map only supports exported snapshots");
    const K = @FieldType(M.KV, "key");
    const V = @FieldType(M.KV, "value");
    if (gdzig.raw.dictionarySetTyped != null and dict.isTyped() and !ExportedMap(M).matchesTypes(&dict)) return error.InvalidType;
    var next = M.initContext(map.allocator, map.ctx);
    errdefer next.deinit();
    var keys = dict.keys();
    defer keys.deinit();
    const count = std.math.cast(M.Size, keys.size()) orelse return error.TooManyEntries;
    try next.ensureTotalCapacity(count);
    for (0..count) |i| {
        const k = keys.indexConst(i);
        const key = decode(K, k.*) orelse return error.InvalidKey;
        const value = decode(V, dict.indexConst(k).*) orelse return error.InvalidValue;
        try next.put(key, value);
    }
    if (next.count() != count) return error.KeyCollision;
    map.deinit();
    map.* = next;
}


const std = @import("std");

const gdzig = @import("gdzig");
const Array = gdzig.builtin.Array;
const Dictionary = gdzig.builtin.Dictionary;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;

const class = @import("extension/class.zig");

const property_hint = @import("extension/property_hint.zig");
