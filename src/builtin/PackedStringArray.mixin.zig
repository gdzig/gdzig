/// Gets a pointer to a string in a PackedStringArray.
///
/// - **index**: The index of the String to get.
///
/// **Since Godot 4.1**
pub inline fn index(self: *PackedStringArray, index_: usize) *String {
    return @ptrCast(@alignCast(raw.packedStringArrayOperatorIndex(self.ptr(), @intCast(index_))));
}

/// Gets a const pointer to a string in a PackedStringArray.
///
/// - **index**: The index of the String to get.
///
/// **Since Godot 4.1**
pub inline fn indexConst(self: *const PackedStringArray, index_: usize) *const String {
    return @ptrCast(@alignCast(raw.packedStringArrayOperatorIndexConst(self.constPtr(), @intCast(index_))));
}

/// Returns a mutable contiguous slice over this array's Strings with a single FFI lookup.
/// Elements are borrowed handles owned by the array; do not call `deinit()` on elements.
///
/// **Since Godot 4.1**
pub inline fn asSlice(self: *PackedStringArray) []String {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]String = @ptrCast(@alignCast(raw.packedStringArrayOperatorIndex(self.ptr(), 0)));
    return ptr_[0..@intCast(n)];
}

/// Returns a read-only contiguous slice over this array's Strings with a single FFI lookup.
///
/// **Since Godot 4.1**
pub inline fn asConstSlice(self: *const PackedStringArray) []const String {
    const n = self.size();
    if (n <= 0) return &.{};
    const ptr_: [*]const String = @ptrCast(@alignCast(raw.packedStringArrayOperatorIndexConst(self.constPtr(), 0)));
    return ptr_[0..@intCast(n)];
}

// @mixin stop

const Self = gdzig.builtin.PackedStringArray;

const gdzig = @import("gdzig");
const raw = &gdzig.raw;
const PackedStringArray = gdzig.builtin.PackedStringArray;
const String = gdzig.builtin.String;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;
