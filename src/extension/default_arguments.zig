//! Portable description of default arguments. Declarations only hold compile-time literals and cannot store engine handles from a previous load.
//! The trailing method parameters determine the engine type and integer range for the values.
pub const Value = union(enum) {
    nil,
    boolean: bool,
    int: i64,
    float: f64,
    string: []const u8,
    string_name: []const u8,
    node_path: []const u8,

    /// String literals map to String by default; resolve matches StringName and NodePath to the parameter types.
    pub fn literal(comptime item: anytype) Value {
        const T = @TypeOf(item);
        if (T == Value) return item;
        return switch (@typeInfo(T)) {
            .null => .nil,
            .bool => .{ .boolean = item },
            .int, .comptime_int => .{ .int = std.math.cast(i64, item) orelse @compileError("Default integer is outside the range of Godot int") },
            .float, .comptime_float => .{ .float = @floatCast(item) },
            .@"enum" => literal(@backingInt(item)),
            .pointer => |p| {
                if (p.size == .slice and p.child == u8) return .{ .string = item };
                if (p.size == .one and @typeInfo(p.child) == .array and @typeInfo(p.child).array.child == u8) {
                    return .{ .string = item[0..] };
                }
                @compileError("Default arguments do not accept pointers or engine object instances");
            },
            else => @compileError("Cannot use " ++ @typeName(T) ++ " as a default argument"),
        };
    }
};

/// Narrow representable values to the native parameter precision first, ensuring that the value published in ClassDB matches the actual call.
pub fn resolve(comptime T: type, comptime value: Value) ?Value {
    return switch (value) {
        .nil => if (@typeInfo(T) == .optional and property_hint.isObjectPointer(@typeInfo(T).optional.child)) .nil else null,
        .boolean => if (T == bool) value else null,
        .int => |n| switch (@typeInfo(T)) {
            .int => if (std.math.cast(T, n) != null) value else null,
            .float => resolve(T, .{ .float = @floatFromInt(n) }),
            .@"enum" => |e| blk: {
                inline for (e.field_values) |tag| if (n == tag) break :blk value;
                break :blk null;
            },
            else => null,
        },
        .float => |n| if ((T == f32 or T == f64) and std.math.isFinite(n) and @abs(n) <= std.math.floatMax(T))
            .{ .float = @floatCast(@as(T, @floatCast(n))) }
        else
            null,
        .string, .string_name, .node_path => |s| blk: {
            if (!std.unicode.utf8ValidateSlice(s) or std.mem.indexOfScalar(u8, s, 0) != null) break :blk null;
            if (value == .string and property_hint.isGodotString(T)) break :blk value;
            if (value != .node_path and property_hint.isGodotStringName(T)) break :blk .{ .string_name = s };
            if (value != .string_name and property_hint.isGodotNodePath(T)) break :blk .{ .node_path = s };
            break :blk null;
        },
    };
}

/// params contains only parameters that scripts can pass. An empty value list allocates no storage and does not trigger item-by-item reflection.
pub fn checked(comptime label: []const u8, comptime params: []const ?type, comptime values: []const Value) []const Value {
    return comptime blk: {
        if (values.len == 0) break :blk &.{};
        if (values.len > params.len) @compileError(label ++ " has more default arguments than the number of available parameters");
        var normalized: [values.len]Value = undefined;
        for (values, params.len - values.len.., 0..) |value, index, i| {
            const T = params[index].?;
            normalized[i] = resolve(T, value) orelse @compileError(std.fmt.comptimePrint(
                "{s} default value for argument {d} is not valid for {s}",
                .{ label, index + 1, @typeName(T) },
            ));
        }
        const final = normalized;
        break :blk &final;
    };
}

test "trailing arguments are checked against their actual types, rejecting out-of-range values, invalid enum values, and incompatible nulls" {
    const State = enum(i32) { ready = 1, done = 4 };
    const Object = opaque {};
    const defaults = comptime checked("example", &.{ i64, u8, State, bool, f32, ?*Object }, &.{
        Value.literal(255), Value.literal(State.done), Value.literal(true), Value.literal(0.25), Value.literal(null),
    });
    try std.testing.expectEqual(@as(usize, 5), defaults.len);
    try std.testing.expectEqual(@as(i64, 4), defaults[1].int);
    try std.testing.expectEqual(@as(f64, 0.25), defaults[3].float);
    try std.testing.expect(defaults[4] == .nil);
    try std.testing.expect(resolve(u8, .{ .int = -1 }) == null);
    try std.testing.expect(resolve(u8, .{ .int = 256 }) == null);
    try std.testing.expect(resolve(State, .{ .int = 3 }) == null);
    try std.testing.expect(resolve(bool, .{ .int = 1 }) == null);
    try std.testing.expect(resolve(f32, .{ .float = 1.0e100 }) == null);
    try std.testing.expect(resolve(*Object, .nil) == null);
    try std.testing.expect(resolve(?*i32, .nil) == null);
}

const std = @import("std");

const property_hint = @import("property_hint.zig");
