/// Gets a pointer to a Vector3 in a PackedVector3Array.
///
/// - **index**: The index of the Vector3 to get.
///
/// **Since Godot 4.1**
pub inline fn index(self: *PackedVector3Array, index_: usize) *Vector3 {
    return @ptrCast(@alignCast(raw.packedVector3ArrayOperatorIndex(self.ptr(), @intCast(index_))));
}

/// Gets a const pointer to a Vector3 in a PackedVector3Array.
///
/// - **index**: The index of the Vector3 to get.
///
/// **Since Godot 4.1**
pub inline fn indexConst(self: *const PackedVector3Array, index_: usize) *const Vector3 {
    return @ptrCast(@alignCast(raw.packedVector3ArrayOperatorIndexConst(self.constPtr(), @intCast(index_))));
}

/// Returns a mutable contiguous slice over this array's elements with a single FFI lookup.
///
/// **Since Godot 4.1**
pub inline fn asSlice(self: *PackedVector3Array) []Vector3 {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]Vector3 = @ptrCast(@alignCast(raw.packedVector3ArrayOperatorIndex(self.ptr(), 0)));
    return ptr_[0..@intCast(n)];
}

/// Returns a read-only contiguous slice over this array's elements with a single FFI lookup.
///
/// **Since Godot 4.1**
pub inline fn asConstSlice(self: *const PackedVector3Array) []const Vector3 {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]const Vector3 = @ptrCast(@alignCast(raw.packedVector3ArrayOperatorIndexConst(self.constPtr(), 0)));
    return ptr_[0..@intCast(n)];
}

/// Constructs a PackedVector3Array initialized from a contiguous Zig slice via a single resize + memcpy.
///
/// **Since Godot 4.1**
pub fn fromSlice(items: []const Vector3) PackedVector3Array {
    var arr = PackedVector3Array.init();
    if (items.len == 0) return arr;
    _ = arr.resize(@intCast(items.len));
    const dst = arr.asSlice();
    if (dst.len > 0) @memcpy(dst, items[0..dst.len]);
    return arr;
}

/// Bulk-copies elements into `dst` via a single contiguous slice read, returning the written subslice.
///
/// **Since Godot 4.1**
pub inline fn copyToSlice(self: *const PackedVector3Array, dst: []Vector3) []Vector3 {
    const src = self.asConstSlice();
    const n = @min(src.len, dst.len);
    if (n > 0) @memcpy(dst[0..n], src[0..n]);
    return dst[0..n];
}

// @mixin stop

const Self = gdzig.builtin.PackedVector3Array;

const gdzig = @import("gdzig");
const raw = &gdzig.raw;
const PackedVector3Array = gdzig.builtin.PackedVector3Array;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;
const Vector3 = gdzig.builtin.Vector3;
