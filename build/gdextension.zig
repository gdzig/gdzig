pub const BuildOptions = struct {
    target: Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode = .Debug,
};

/// The interface is regenerated only when the vendored Godot header changes.
pub fn build(b: *Build, options: BuildOptions) *Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("vendor/gdextension_interface.zig"),
        .target = options.target,
        .optimize = options.optimize,
        .link_libc = true,
    });
}

const std = @import("std");
const Build = std.Build;
