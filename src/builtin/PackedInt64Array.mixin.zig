/// Gets a pointer to a 64-bit integer in a PackedInt64Array.
///
/// - **index**: The index of the integer to get.
///
/// **Since Godot 4.1**
pub inline fn index(self: *PackedInt64Array, index_: usize) *i64 {
    return @ptrCast(raw.packedInt64ArrayOperatorIndex(self.ptr(), @intCast(index_)));
}

/// Gets a const pointer to a 64-bit integer in a PackedInt64Array.
///
/// - **index**: The index of the integer to get.
///
/// **Since Godot 4.1**
pub inline fn indexConst(self: *const PackedInt64Array, index_: usize) *const i64 {
    return @ptrCast(raw.packedInt64ArrayOperatorIndexConst(self.constPtr(), @intCast(index_)));
}

/// Returns a mutable contiguous slice over this array's elements with a single FFI lookup.
///
/// **Since Godot 4.1**
pub inline fn asSlice(self: *PackedInt64Array) []i64 {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]i64 = @ptrCast(raw.packedInt64ArrayOperatorIndex(self.ptr(), 0));
    return ptr_[0..@intCast(n)];
}

/// Returns a read-only contiguous slice over this array's elements with a single FFI lookup.
///
/// **Since Godot 4.1**
pub inline fn asConstSlice(self: *const PackedInt64Array) []const i64 {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]const i64 = @ptrCast(raw.packedInt64ArrayOperatorIndexConst(self.constPtr(), 0));
    return ptr_[0..@intCast(n)];
}

/// Constructs a PackedInt64Array initialized from a contiguous Zig slice via a single resize + memcpy.
///
/// **Since Godot 4.1**
pub fn fromSlice(items: []const i64) PackedInt64Array {
    var arr = PackedInt64Array.init();
    if (items.len == 0) return arr;
    _ = arr.resize(@intCast(items.len));
    const dst = arr.asSlice();
    if (dst.len > 0) @memcpy(dst, items[0..dst.len]);
    return arr;
}

/// Bulk-copies elements into `dst` via a single contiguous slice read, returning the written subslice.
///
/// **Since Godot 4.1**
pub inline fn copyToSlice(self: *const PackedInt64Array, dst: []i64) []i64 {
    const src = self.asConstSlice();
    const n = @min(src.len, dst.len);
    if (n > 0) @memcpy(dst[0..n], src[0..n]);
    return dst[0..n];
}

// @mixin stop

const Self = gdzig.builtin.PackedInt64Array;

const gdzig = @import("gdzig");
const raw = &gdzig.raw;
const PackedInt64Array = gdzig.builtin.PackedInt64Array;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;
