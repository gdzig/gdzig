# Unified type mapping

`gdzig.type_map` (`src/type_map.zig`) describes scalars, enums, bit flags, unions, builtin wrappers, and object pointers with one canonical compile-time description.

A follow-up PR wires binding metadata (`src/extension/method.zig`) to this description so a non-null object pointer such as `*Node` is registered with argument metadata `object_is_required` on Godot 4.6 and later, while older engines fall back to `.none` and nullable pointers such as `?*Node` stay nullable.
