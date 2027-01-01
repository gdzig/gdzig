/// Gets a pointer to a color in a PackedColorArray.
///
/// - **index**: The index of the Color to get.
///
/// **Since Godot 4.1**
pub inline fn index(self: *PackedColorArray, index_: usize) *Color {
    return @ptrCast(@alignCast(raw.packedColorArrayOperatorIndex(self.ptr(), @intCast(index_))));
}

/// Gets a const pointer to a color in a PackedColorArray.
///
/// - **index**: The index of the Color to get.
///
/// **Since Godot 4.1**
pub inline fn indexConst(self: *const PackedColorArray, index_: usize) *const Color {
    return @ptrCast(@alignCast(raw.packedColorArrayOperatorIndexConst(self.constPtr(), @intCast(index_))));
}

/// Returns a mutable contiguous slice over this array's elements with a single FFI lookup.
///
/// **Since Godot 4.1**
pub inline fn asSlice(self: *PackedColorArray) []Color {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]Color = @ptrCast(@alignCast(raw.packedColorArrayOperatorIndex(self.ptr(), 0)));
    return ptr_[0..@intCast(n)];
}

/// Returns a read-only contiguous slice over this array's elements with a single FFI lookup.
///
/// **Since Godot 4.1**
pub inline fn asConstSlice(self: *const PackedColorArray) []const Color {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]const Color = @ptrCast(@alignCast(raw.packedColorArrayOperatorIndexConst(self.constPtr(), 0)));
    return ptr_[0..@intCast(n)];
}

/// Constructs a PackedColorArray initialized from a contiguous Zig slice via a single resize + memcpy.
///
/// **Since Godot 4.1**
pub fn fromSlice(items: []const Color) PackedColorArray {
    var arr = PackedColorArray.init();
    if (items.len == 0) return arr;
    _ = arr.resize(@intCast(items.len));
    const dst = arr.asSlice();
    if (dst.len > 0) @memcpy(dst, items[0..dst.len]);
    return arr;
}

/// Bulk-copies elements into `dst` via a single contiguous slice read, returning the written subslice.
///
/// **Since Godot 4.1**
pub inline fn copyToSlice(self: *const PackedColorArray, dst: []Color) []Color {
    const src = self.asConstSlice();
    const n = @min(src.len, dst.len);
    if (n > 0) @memcpy(dst[0..n], src[0..n]);
    return dst[0..n];
}

// @mixin stop

const Self = gdzig.builtin.PackedColorArray;

const gdzig = @import("gdzig");
const raw = &gdzig.raw;
const Color = gdzig.builtin.Color;
const PackedColorArray = gdzig.builtin.PackedColorArray;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;
