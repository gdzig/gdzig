/// Makes a Dictionary into a typed Dictionary.
///
/// - **K**: The type for Dictionary keys.
/// - **V**: The type for Dictionary values.
/// - **key_script**: An optional pointer to a Script object (if K is an object, and the base class is extended by a script).
/// - **value_script**: An optional pointer to a Script object (if V is an object, and the base class is extended by a script).
///
/// _Since Godot 4.4_
pub inline fn setTyped(
    self: *Dictionary,
    comptime K: type,
    comptime V: type,
    key_script: ?*const Variant,
    value_script: ?*const Variant,
) void {
    const key_tag = Variant.Tag.forType(K);
    const value_tag = Variant.Tag.forType(V);
    const key_class_name: StringName = if (key_tag == .object) .fromType(K) else .empty;
    const value_class_name: StringName = if (value_tag == .object) .fromType(V) else .empty;
    const nil_script: Variant = .nil;

    if (raw.dictionarySetTyped) |func| {
        func(
            self.ptr(),
            @backingInt(key_tag),
            key_class_name.constPtr(),
            if (key_script) |s| s.constPtr() else nil_script.constPtr(),
            @backingInt(value_tag),
            value_class_name.constPtr(),
            if (value_script) |s| s.constPtr() else nil_script.constPtr(),
        );
    }
}

/// Gets a pointer to a Variant in a Dictionary with the given key.
///
/// - **key**: A pointer to a Variant representing the key.
///
/// _Since Godot 4.1_
pub inline fn index(self: *Dictionary, key: *const Variant) *Variant {
    return @ptrCast(@alignCast(raw.dictionaryOperatorIndex(self.ptr(), key.constPtr())));
}

/// Gets a const pointer to a Variant in a Dictionary with the given key.
///
/// - **key**: A pointer to a Variant representing the key.
///
/// _Since Godot 4.1_
pub inline fn indexConst(self: *const Dictionary, key: *const Variant) *const Variant {
    return @ptrCast(@alignCast(raw.dictionaryOperatorIndexConst(self.constPtr(), key.constPtr())));
}

// @mixin stop

const Self = gdzig.builtin.Dictionary;

const gdzig = @import("gdzig");
const raw = &gdzig.raw;
const Array = gdzig.builtin.Array;
const Dictionary = gdzig.builtin.Dictionary;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;
