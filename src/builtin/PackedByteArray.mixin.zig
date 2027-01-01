/// Gets a pointer to a byte in a PackedByteArray.
///
/// - **index**: The index of the byte to get.
///
/// **Since Godot 4.1**
pub inline fn index(self: *PackedByteArray, index_: usize) *u8 {
    return @ptrCast(raw.packedByteArrayOperatorIndex(self.ptr(), @intCast(index_)));
}

/// Gets a const pointer to a byte in a PackedByteArray.
///
/// - **index**: The index of the byte to get.
///
/// **Since Godot 4.1**
pub inline fn indexConst(self: *const PackedByteArray, index_: usize) *const u8 {
    return @ptrCast(raw.packedByteArrayOperatorIndexConst(self.constPtr(), @intCast(index_)));
}

/// Returns a mutable contiguous slice over this array's elements with a single FFI lookup.
/// Triggers copy-on-write if shared. Invalidated by any subsequent resize or mutation.
///
/// **Since Godot 4.1**
pub inline fn asSlice(self: *PackedByteArray) []u8 {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]u8 = @ptrCast(raw.packedByteArrayOperatorIndex(self.ptr(), 0));
    return ptr_[0..@intCast(n)];
}

/// Returns a read-only contiguous slice over this array's elements with a single FFI lookup.
/// Invalidated by any subsequent resize or mutation.
///
/// **Since Godot 4.1**
pub inline fn asConstSlice(self: *const PackedByteArray) []const u8 {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]const u8 = @ptrCast(raw.packedByteArrayOperatorIndexConst(self.constPtr(), 0));
    return ptr_[0..@intCast(n)];
}

/// Constructs a PackedByteArray initialized from a contiguous Zig slice via a single resize + memcpy.
///
/// **Since Godot 4.1**
pub fn fromSlice(items: []const u8) PackedByteArray {
    var arr = PackedByteArray.init();
    if (items.len == 0) return arr;
    _ = arr.resize(@intCast(items.len));
    const dst = arr.asSlice();
    if (dst.len > 0) @memcpy(dst, items[0..dst.len]);
    return arr;
}

/// Bulk-copies elements into `dst` via a single contiguous slice read, returning the written subslice.
///
/// **Since Godot 4.1**
pub inline fn copyToSlice(self: *const PackedByteArray, dst: []u8) []u8 {
    const src = self.asConstSlice();
    const n = @min(src.len, dst.len);
    if (n > 0) @memcpy(dst[0..n], src[0..n]);
    return dst[0..n];
}

// @mixin stop

const Self = gdzig.builtin.PackedByteArray;

const gdzig = @import("gdzig");
const raw = &gdzig.raw;
const PackedByteArray = gdzig.builtin.PackedByteArray;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;
