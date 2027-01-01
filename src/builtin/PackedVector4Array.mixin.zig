inline fn opIndex(self: *PackedVector4Array, index_: usize) ?*anyopaque {
    const f = if (@typeInfo(@TypeOf(raw.packedVector4ArrayOperatorIndex)) == .optional)
        raw.packedVector4ArrayOperatorIndex.?
    else
        raw.packedVector4ArrayOperatorIndex;
    return f(self.ptr(), @intCast(index_));
}

inline fn opIndexConst(self: *const PackedVector4Array, index_: usize) ?*const anyopaque {
    const f = if (@typeInfo(@TypeOf(raw.packedVector4ArrayOperatorIndexConst)) == .optional)
        raw.packedVector4ArrayOperatorIndexConst.?
    else
        raw.packedVector4ArrayOperatorIndexConst;
    return f(self.constPtr(), @intCast(index_));
}

/// Gets a pointer to a Vector4 in a PackedVector4Array.
///
/// - **index**: The index of the Vector4 to get.
///
/// **Since Godot 4.3**
pub inline fn index(self: *PackedVector4Array, index_: usize) *Vector4 {
    return @ptrCast(@alignCast(opIndex(self, index_)));
}

/// Gets a const pointer to a Vector4 in a PackedVector4Array.
///
/// - **index**: The index of the Vector4 to get.
///
/// **Since Godot 4.3**
pub inline fn indexConst(self: *const PackedVector4Array, index_: usize) *const Vector4 {
    return @ptrCast(@alignCast(opIndexConst(self, index_)));
}

/// Returns a mutable contiguous slice over this array's elements with a single FFI lookup.
///
/// **Since Godot 4.3**
pub inline fn asSlice(self: *PackedVector4Array) []Vector4 {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]Vector4 = @ptrCast(@alignCast(opIndex(self, 0)));
    return ptr_[0..@intCast(n)];
}

/// Returns a read-only contiguous slice over this array's elements with a single FFI lookup.
///
/// **Since Godot 4.3**
pub inline fn asConstSlice(self: *const PackedVector4Array) []const Vector4 {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]const Vector4 = @ptrCast(@alignCast(opIndexConst(self, 0)));
    return ptr_[0..@intCast(n)];
}

/// Constructs a PackedVector4Array initialized from a contiguous Zig slice via a single resize + memcpy.
///
/// **Since Godot 4.3**
pub fn fromSlice(items: []const Vector4) PackedVector4Array {
    var arr = PackedVector4Array.init();
    if (items.len == 0) return arr;
    _ = arr.resize(@intCast(items.len));
    const dst = arr.asSlice();
    if (dst.len > 0) @memcpy(dst, items[0..dst.len]);
    return arr;
}

/// Bulk-copies elements into `dst` via a single contiguous slice read, returning the written subslice.
///
/// **Since Godot 4.3**
pub inline fn copyToSlice(self: *const PackedVector4Array, dst: []Vector4) []Vector4 {
    const src = self.asConstSlice();
    const n = @min(src.len, dst.len);
    if (n > 0) @memcpy(dst[0..n], src[0..n]);
    return dst[0..n];
}

// @mixin stop

const Self = gdzig.builtin.PackedVector4Array;

const gdzig = @import("gdzig");
const raw = &gdzig.raw;
const PackedVector4Array = gdzig.builtin.PackedVector4Array;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;
const Vector4 = gdzig.builtin.Vector4;
