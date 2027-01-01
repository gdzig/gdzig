/// Gets a pointer to a 32-bit float in a PackedFloat32Array.
///
/// - **index**: The index of the float to get.
///
/// **Since Godot 4.1**
pub inline fn index(self: *PackedFloat32Array, index_: usize) *f32 {
    return @ptrCast(raw.packedFloat32ArrayOperatorIndex(self.ptr(), @intCast(index_)));
}

/// Gets a const pointer to a 32-bit float in a PackedFloat32Array.
///
/// - **index**: The index of the float to get.
///
/// **Since Godot 4.1**
pub inline fn indexConst(self: *const PackedFloat32Array, index_: usize) *const f32 {
    return @ptrCast(raw.packedFloat32ArrayOperatorIndexConst(self.constPtr(), @intCast(index_)));
}

/// Returns a mutable contiguous slice over this array's elements with a single FFI lookup.
///
/// **Since Godot 4.1**
pub inline fn asSlice(self: *PackedFloat32Array) []f32 {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]f32 = @ptrCast(raw.packedFloat32ArrayOperatorIndex(self.ptr(), 0));
    return ptr_[0..@intCast(n)];
}

/// Returns a read-only contiguous slice over this array's elements with a single FFI lookup.
///
/// **Since Godot 4.1**
pub inline fn asConstSlice(self: *const PackedFloat32Array) []const f32 {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]const f32 = @ptrCast(raw.packedFloat32ArrayOperatorIndexConst(self.constPtr(), 0));
    return ptr_[0..@intCast(n)];
}

/// Constructs a PackedFloat32Array initialized from a contiguous Zig slice via a single resize + memcpy.
///
/// **Since Godot 4.1**
pub fn fromSlice(items: []const f32) PackedFloat32Array {
    var arr = PackedFloat32Array.init();
    if (items.len == 0) return arr;
    _ = arr.resize(@intCast(items.len));
    const dst = arr.asSlice();
    if (dst.len > 0) @memcpy(dst, items[0..dst.len]);
    return arr;
}

/// Bulk-copies elements into `dst` via a single contiguous slice read, returning the written subslice.
///
/// **Since Godot 4.1**
pub inline fn copyToSlice(self: *const PackedFloat32Array, dst: []f32) []f32 {
    const src = self.asConstSlice();
    const n = @min(src.len, dst.len);
    if (n > 0) @memcpy(dst[0..n], src[0..n]);
    return dst[0..n];
}

// @mixin stop

const Self = gdzig.builtin.PackedFloat32Array;

const gdzig = @import("gdzig");
const raw = &gdzig.raw;
const PackedFloat32Array = gdzig.builtin.PackedFloat32Array;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;
