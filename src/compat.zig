//! Compatibility shims for Zig APIs that change shape between the pinned
//! stable release and zig master. Build-script shims live in
//! build/compat.zig. See docs/adr/0001-zig-version-compat.md.
//!
//! Gates probe API *shape* (comptime `@hasDecl`/`@hasField`), not version
//! numbers, so they keep working across future releases until the old-shape
//! branch is deleted. When no skew exists this file is empty; add gated
//! helpers here when the next divergence appears. Discover live gates
//! with: git grep -E "comptime !?@has(Decl|Field)"

// TODO(zig-0.18): Use bitpack directly in reflection, bindgen and fixtures.
/// The layout tag also spells the corresponding struct keyword in generated code.
pub const bit_layout = @field(Layout, if (@hasField(Layout, "bitpack")) "bitpack" else "packed");

/// Two independent test flags with zero-filled padding to the requested width.
pub fn TestFlags(comptime Backing: type, comptime names: *const [3][]const u8) type {
    const Padding = @Int(.unsigned, @bitSizeOf(Backing) - 2);
    return @Struct(bit_layout, Backing, names, &.{ bool, bool, Padding }, &.{
        .{ .default_value_ptr = &false },
        .{ .default_value_ptr = &false },
        .{ .default_value_ptr = &@as(Padding, 0) },
    });
}

const std = @import("std");
const Layout = std.builtin.Type.ContainerLayout;
