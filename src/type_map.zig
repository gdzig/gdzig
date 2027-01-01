//! Unified compile-time type mapping between Zig types and Godot's Variant,
//! MethodArgumentMetadata, and ptrcall ABI conventions.
//!
//! Provides a single canonical source of truth for inspecting how any Zig type
//! maps across GDExtension boundaries without duplicating ad-hoc `@typeInfo`
//! switches across `method`, `property_hint`, `auto_register`, and `ptrcall`.
//!
//! Standalone (depends only on `std` and `slot.zig`) so it can be unit-tested
//! directly via `zig test` and reused across runtime and bindgen tooling.

/// High-level semantic category of a Zig type across the Godot boundary.
pub const Category = enum {
    void,
    bool,
    int,
    float,
    @"enum",
    bitflags,
    tagged_union,
    builtin,
    owned_builtin,
    class_ptr_required,
    class_ptr_nullable,
    ref_counted_handle,
    unsupported,
};

/// Mirrors `GDExtensionClassMethodArgumentMetadata` without requiring C headers.
pub const MetadataKind = enum(u32) {
    none = 0,
    int_is_int8 = 1,
    int_is_int16 = 2,
    int_is_int32 = 3,
    int_is_int64 = 4,
    int_is_uint8 = 5,
    int_is_uint16 = 6,
    int_is_uint32 = 7,
    int_is_uint64 = 8,
    real_is_float = 9,
    real_is_double = 10,
    int_is_char16 = 11,
    int_is_char32 = 12,
    object_is_required = 13,
};

/// Ptrcall ABI marshalling slot representation matching `ptrcall.zig` & `slot.zig`.
pub const AbiSlotKind = enum {
    none,
    u8_bool,
    i64_wide,
    u64_wide,
    f64_wide,
    by_value_struct,
    object_ptr,
    ref_handle,
    dictionary_union,
};

/// Complete canonical type descriptor derived at compile time.
pub const CanonicalInfo = struct {
    category: Category,
    variant_tag_name: []const u8,
    metadata: MetadataKind,
    abi_slot: AbiSlotKind,
    is_nullable: bool,
    needs_var_release: bool,
};

/// Structural check for `gdzig.Owned(Inner)` without importing `owned.zig`.
fn isOwnedStruct(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "OwnedPayload") and @TypeOf(T.OwnedPayload) == type;
}

/// Structural check for `gdzig.Ref(Target)` without importing `owned.zig`.
fn isRefStruct(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "Target") and @TypeOf(T.Target) == type and
        @hasDecl(T, "adopt") and @hasDecl(T, "getOptional");
}

/// Structural check for Godot class types (engine opaque classes or Zig extension structs).
fn isGodotClass(comptime T: type) bool {
    return isGodotClassDepth(T, 0);
}

fn isGodotClassDepth(comptime T: type, comptime depth: usize) bool {
    if (depth >= 16) return false;
    return switch (@typeInfo(T)) {
        .@"opaque" => @hasDecl(T, "Base") or @hasDecl(T, "api_name"),
        .@"struct" => blk: {
            if (!@hasField(T, "base")) break :blk false;
            const B = @FieldType(T, "base");
            break :blk switch (@typeInfo(B)) {
                .pointer => |p| p.size == .one and isGodotClassDepth(p.child, depth + 1),
                .@"struct" => isGodotClassDepth(B, depth + 1),
                else => false,
            };
        },
        else => false,
    };
}

fn isRefCountedClass(comptime T: type) bool {
    return isRefCountedClassDepth(T, 0);
}

fn isRefCountedClassDepth(comptime T: type, comptime depth: usize) bool {
    if (depth >= 16 or !isGodotClass(T)) return false;
    return switch (@typeInfo(T)) {
        .@"opaque" => (@hasDecl(T, "reference") and @hasDecl(T, "unreference")) or
            (@hasDecl(T, "Base") and T.Base != void and isRefCountedClassDepth(T.Base, depth + 1)),
        .@"struct" => blk: {
            const B = @FieldType(T, "base");
            break :blk switch (@typeInfo(B)) {
                .pointer => |p| isRefCountedClassDepth(p.child, depth + 1),
                .@"struct" => isRefCountedClassDepth(B, depth + 1),
                else => false,
            };
        },
        else => false,
    };
}

fn hasDeinit(comptime T: type) bool {
    return (@typeInfo(T) == .@"struct" or @typeInfo(T) == .@"union") and @hasDecl(T, "deinit");
}

fn scalarIntMetadata(comptime T: type) MetadataKind {
    return switch (T) {
        i8 => .int_is_int8,
        i16 => .int_is_int16,
        i32 => .int_is_int32,
        i64 => .int_is_int64,
        u8 => .int_is_uint8,
        u16 => .int_is_uint16,
        u32 => .int_is_uint32,
        u64 => .int_is_uint64,
        else => .none,
    };
}

fn scalarFloatMetadata(comptime T: type) MetadataKind {
    return switch (T) {
        f32 => .real_is_float,
        f64 => .real_is_double,
        else => .none,
    };
}

/// Computes the canonical Godot type mapping for any Zig type `T` at compile time.
pub fn describe(comptime T: type) CanonicalInfo {
    if (T == void) {
        return .{
            .category = .void,
            .variant_tag_name = "nil",
            .metadata = .none,
            .abi_slot = .none,
            .is_nullable = false,
            .needs_var_release = false,
        };
    }
    if (T == bool) {
        return .{
            .category = .bool,
            .variant_tag_name = "bool",
            .metadata = .none,
            .abi_slot = .u8_bool,
            .is_nullable = false,
            .needs_var_release = false,
        };
    }

    switch (@typeInfo(T)) {
        .int => |info| {
            if (info.bits > 64) {
                return unsupportedInfo();
            }
            return .{
                .category = .int,
                .variant_tag_name = "int",
                .metadata = scalarIntMetadata(T),
                .abi_slot = if (slot.isU64Like(T)) .u64_wide else .i64_wide,
                .is_nullable = false,
                .needs_var_release = false,
            };
        },
        .float => |info| {
            if (info.bits != 32 and info.bits != 64) {
                return unsupportedInfo();
            }
            return .{
                .category = .float,
                .variant_tag_name = "float",
                .metadata = scalarFloatMetadata(T),
                .abi_slot = .f64_wide,
                .is_nullable = false,
                .needs_var_release = false,
            };
        },
        .@"enum" => |info| {
            if (@typeInfo(info.tag_type).int.bits > 64) return unsupportedInfo();
            return .{
                .category = .@"enum",
                .variant_tag_name = "int",
                .metadata = .none,
                .abi_slot = if (slot.isU64Like(info.tag_type)) .u64_wide else .i64_wide,
                .is_nullable = false,
                .needs_var_release = false,
            };
        },
        .@"union" => |info| {
            if (info.tag_type == null) return unsupportedInfo();
            return .{
                .category = .tagged_union,
                .variant_tag_name = "dictionary",
                .metadata = .none,
                .abi_slot = .dictionary_union,
                .is_nullable = false,
                .needs_var_release = true,
            };
        },
        .pointer => |ptr| {
            if (ptr.size == .one and isGodotClass(ptr.child)) {
                return .{
                    .category = .class_ptr_required,
                    .variant_tag_name = "object",
                    .metadata = .object_is_required,
                    .abi_slot = if (isRefCountedClass(ptr.child)) .ref_handle else .object_ptr,
                    .is_nullable = false,
                    .needs_var_release = false,
                };
            }
            return unsupportedInfo();
        },
        .optional => |opt| {
            if (@typeInfo(opt.child) == .pointer) {
                const ptr = @typeInfo(opt.child).pointer;
                if (ptr.size == .one and isGodotClass(ptr.child)) {
                    return .{
                        .category = .class_ptr_nullable,
                        .variant_tag_name = "object",
                        .metadata = .none,
                        .abi_slot = if (isRefCountedClass(ptr.child)) .ref_handle else .object_ptr,
                        .is_nullable = true,
                        .needs_var_release = false,
                    };
                }
            }
            return unsupportedInfo();
        },
        .@"struct" => |s| {
            if (s.layout == .@"packed") {
                const Backing = s.backing_integer orelse return unsupportedInfo();
                if (@typeInfo(Backing).int.bits > 64) return unsupportedInfo();
                return .{
                    .category = .bitflags,
                    .variant_tag_name = "int",
                    .metadata = .none,
                    .abi_slot = if (slot.isU64Like(Backing)) .u64_wide else .i64_wide,
                    .is_nullable = false,
                    .needs_var_release = false,
                };
            }
            if (comptime isOwnedStruct(T)) {
                const inner = describe(T.OwnedPayload);
                if (inner.category == .unsupported) return unsupportedInfo();
                return .{
                    .category = .owned_builtin,
                    .variant_tag_name = inner.variant_tag_name,
                    .metadata = inner.metadata,
                    .abi_slot = inner.abi_slot,
                    .is_nullable = true,
                    .needs_var_release = inner.needs_var_release,
                };
            }
            if (comptime isRefStruct(T)) {
                return .{
                    .category = .ref_counted_handle,
                    .variant_tag_name = "object",
                    .metadata = .none,
                    .abi_slot = .ref_handle,
                    .is_nullable = true,
                    .needs_var_release = false,
                };
            }
            if (comptime isGodotClass(T)) return unsupportedInfo();
            return .{
                .category = .builtin,
                .variant_tag_name = "builtin",
                .metadata = .none,
                .abi_slot = .by_value_struct,
                .is_nullable = false,
                .needs_var_release = hasDeinit(T),
            };
        },
        else => return unsupportedInfo(),
    }
}

fn unsupportedInfo() CanonicalInfo {
    return .{
        .category = .unsupported,
        .variant_tag_name = "unsupported",
        .metadata = .none,
        .abi_slot = .none,
        .is_nullable = false,
        .needs_var_release = false,
    };
}

/// Returns true if `T` is a valid bindable method parameter type.
pub fn isBindableParam(comptime T: type) bool {
    return switch (describe(T).category) {
        .bool, .int, .float, .@"enum", .bitflags, .tagged_union, .builtin, .class_ptr_required, .class_ptr_nullable => true,
        else => false,
    };
}

/// Returns true if `T` is a valid bindable method return type (including `void`).
pub fn isBindableReturn(comptime T: type) bool {
    return T == void or isBindableParam(T);
}

/// Returns true if `T` is supported for exported class properties (including `Owned(T)` and `Ref(T)`).
pub fn isExportableProperty(comptime T: type) bool {
    return switch (describe(T).category) {
        .bool, .int, .float, .@"enum", .bitflags, .tagged_union, .builtin, .owned_builtin, .class_ptr_required, .class_ptr_nullable, .ref_counted_handle => true,
        else => false,
    };
}

//
// Unit Tests
//

test "the unified type map covers scalars, enums, bit flags, unions, builtin wrappers, and non-null and nullable object pointers" {
    const MockObject = opaque {
        pub const Base = void;
        pub const api_name: [:0]const u8 = "Object";
    };
    const MockNode = opaque {
        pub const Base = MockObject;
        pub const api_name: [:0]const u8 = "Node";
    };
    const MockResource = opaque {
        pub const Base = MockObject;
        pub const api_name: [:0]const u8 = "Resource";
        pub fn reference(_: *@This()) bool {
            return true;
        }
        pub fn unreference(_: *@This()) bool {
            return false;
        }
    };
    const CustomNode = struct {
        base: *MockNode,
    };
    const CustomRes = struct {
        base: *MockResource,
    };
    const MockString = struct {
        raw: usize = 0,
        pub fn deinit(_: *@This()) void {}
    };
    const MockOwnedString = struct {
        pub const OwnedPayload = MockString;
        inner: ?MockString = null,
    };
    const MockRefRes = struct {
        pub const Target = MockResource;
        ptr: ?*MockResource = null,
        pub fn adopt(p: *MockResource) @This() {
            return .{ .ptr = p };
        }
        pub fn getOptional(self: *const @This()) ?*MockResource {
            return self.ptr;
        }
    };
    const Mode = enum(i32) { idle = 0, walk = 1 };
    const Flags = packed struct(u32) {
        a: bool = false,
        _pad: u31 = 0,
    };
    const Payload = union(enum) {
        none,
        count: i64,
    };

    try std.testing.expectEqual(Category.void, describe(void).category);
    try std.testing.expectEqual(AbiSlotKind.u8_bool, describe(bool).abi_slot);
    try std.testing.expectEqual(MetadataKind.int_is_int32, describe(i32).metadata);
    try std.testing.expectEqual(AbiSlotKind.i64_wide, describe(i32).abi_slot);
    try std.testing.expectEqual(MetadataKind.int_is_uint64, describe(u64).metadata);
    try std.testing.expectEqual(AbiSlotKind.u64_wide, describe(u64).abi_slot);
    try std.testing.expectEqual(MetadataKind.real_is_float, describe(f32).metadata);
    try std.testing.expectEqual(AbiSlotKind.f64_wide, describe(f32).abi_slot);
    try std.testing.expectEqual(Category.@"enum", describe(Mode).category);
    try std.testing.expectEqual(Category.bitflags, describe(Flags).category);

    const u_info = describe(Payload);
    try std.testing.expectEqual(Category.tagged_union, u_info.category);
    try std.testing.expectEqual(AbiSlotKind.dictionary_union, u_info.abi_slot);
    try std.testing.expect(u_info.needs_var_release);

    const req_node = describe(*MockNode);
    try std.testing.expectEqual(Category.class_ptr_required, req_node.category);
    try std.testing.expectEqual(MetadataKind.object_is_required, req_node.metadata);
    try std.testing.expectEqual(AbiSlotKind.object_ptr, req_node.abi_slot);
    try std.testing.expect(!req_node.is_nullable);

    const opt_node = describe(?*CustomNode);
    try std.testing.expectEqual(Category.class_ptr_nullable, opt_node.category);
    try std.testing.expectEqual(MetadataKind.none, opt_node.metadata);
    try std.testing.expectEqual(AbiSlotKind.object_ptr, opt_node.abi_slot);
    try std.testing.expect(opt_node.is_nullable);

    const req_res = describe(*CustomRes);
    try std.testing.expectEqual(Category.class_ptr_required, req_res.category);
    try std.testing.expectEqual(AbiSlotKind.ref_handle, req_res.abi_slot);

    const ref_handle = describe(MockRefRes);
    try std.testing.expectEqual(Category.ref_counted_handle, ref_handle.category);
    try std.testing.expectEqual(MetadataKind.none, ref_handle.metadata);
    try std.testing.expect(isExportableProperty(MockRefRes));
    try std.testing.expect(!isBindableParam(MockRefRes));

    const owned_s = describe(MockOwnedString);
    try std.testing.expectEqual(Category.owned_builtin, owned_s.category);
    try std.testing.expect(owned_s.needs_var_release);
    try std.testing.expect(isExportableProperty(MockOwnedString));

    const MockOwnedBad = struct {
        pub const OwnedPayload = []const u8;
        inner: ?[]const u8 = null,
    };
    try std.testing.expectEqual(Category.unsupported, describe(MockOwnedBad).category);
    try std.testing.expect(!isExportableProperty(MockOwnedBad));
    try std.testing.expectEqual(Category.unsupported, describe([]const u8).category);
    try std.testing.expectEqual(Category.unsupported, describe(CustomNode).category);
    try std.testing.expect(!isBindableParam([]const u8));
    try std.testing.expect(isBindableReturn(void));
}

const std = @import("std");

const slot = @import("slot.zig");
