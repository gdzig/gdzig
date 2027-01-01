//! Path utilities for build scripts.

/// Resolves a `LazyPath` to a filesystem path string during the configure
/// phase. Only source paths and dependency paths are supported — generated
/// paths have no configure-time string.
pub fn lazyPathString(b: *Build, lp: Build.LazyPath) []const u8 {
    return switch (lp) {
        .src_path => |sp| compat.root(sp.owner).joinString(b.graph.arena, sp.sub_path) catch @panic("OOM"),
        .dependency => |d| compat.dependencyRoot(d.dependency).joinString(b.graph.arena, d.sub_path) catch @panic("OOM"),
        else => @panic("unsupported lazy path for configure-time resolution"),
    };
}

const std = @import("std");
const Build = std.Build;

const compat = @import("compat.zig");
