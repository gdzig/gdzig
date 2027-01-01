/// Gets a pointer to a 64-bit float in a PackedFloat64Array.
///
/// - **index**: The index of the float to get.
///
/// **Since Godot 4.1**
pub inline fn index(self: *PackedFloat64Array, index_: usize) *f64 {
    return @ptrCast(raw.packedFloat64ArrayOperatorIndex(self.ptr(), @intCast(index_)));
}

/// Gets a const pointer to a 64-bit float in a PackedFloat64Array.
///
/// - **index**: The index of the float to get.
///
/// **Since Godot 4.1**
pub inline fn indexConst(self: *const PackedFloat64Array, index_: usize) *const f64 {
    return @ptrCast(raw.packedFloat64ArrayOperatorIndexConst(self.constPtr(), @intCast(index_)));
}

/// Returns a mutable contiguous slice over this array's elements with a single FFI lookup.
///
/// **Since Godot 4.1**
pub inline fn asSlice(self: *PackedFloat64Array) []f64 {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]f64 = @ptrCast(raw.packedFloat64ArrayOperatorIndex(self.ptr(), 0));
    return ptr_[0..@intCast(n)];
}

/// Returns a read-only contiguous slice over this array's elements with a single FFI lookup.
///
/// **Since Godot 4.1**
pub inline fn asConstSlice(self: *const PackedFloat64Array) []const f64 {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]const f64 = @ptrCast(raw.packedFloat64ArrayOperatorIndexConst(self.constPtr(), 0));
    return ptr_[0..@intCast(n)];
}

/// Constructs a PackedFloat64Array initialized from a contiguous Zig slice via a single resize + memcpy.
///
/// **Since Godot 4.1**
pub fn fromSlice(items: []const f64) PackedFloat64Array {
    var arr = PackedFloat64Array.init();
    if (items.len == 0) return arr;
    _ = arr.resize(@intCast(items.len));
    const dst = arr.asSlice();
    if (dst.len > 0) @memcpy(dst, items[0..dst.len]);
    return arr;
}

/// Bulk-copies elements into `dst` via a single contiguous slice read, returning the written subslice.
///
/// **Since Godot 4.1**
pub inline fn copyToSlice(self: *const PackedFloat64Array, dst: []f64) []f64 {
    const src = self.asConstSlice();
    const n = @min(src.len, dst.len);
    if (n > 0) @memcpy(dst[0..n], src[0..n]);
    return dst[0..n];
}

// @mixin stop

const Self = gdzig.builtin.PackedFloat64Array;

const gdzig = @import("gdzig");
const raw = &gdzig.raw;
const PackedFloat64Array = gdzig.builtin.PackedFloat64Array;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;
