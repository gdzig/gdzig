//! Compatibility shims for zig build-script APIs that change shape between
//! the pinned stable release and zig master. Runtime-code shims live in
//! src/compat.zig. See docs/adr/0001-zig-version-compat.md.
//!
//! Gates probe API *shape* (comptime `@hasDecl`/`@hasField`/return-type
//! probes), not version numbers, so they keep working across future releases
//! until the old-shape branch is deleted. When no skew exists this file is
//! empty; add gated helpers here when the next divergence appears.
//! Discover live gates with: git grep -E "comptime !?@has(Decl|Field)"

// TODO(zig-0.18): Inline package state and root access after dropping 0.17.
const Package = if (@hasField(Build, "package")) Build.Package else Build;

/// Per-package state used to live on the builder itself.
pub fn package(b: *Build) *Package {
    return if (comptime @hasField(Build, "package")) b.package else b;
}

/// Resolve a builder's source directory before creating build steps.
pub fn root(b: *Build) Build.Cache.Path {
    return if (comptime @hasField(Build, "root")) b.root else b.root();
}

/// Resolve an imported package without instantiating it again.
pub fn dependencyRoot(dep: *Build.Dependency) Build.Cache.Path {
    return if (comptime @hasField(Build.Dependency, "builder")) dep.builder.root else dep.package.root;
}

/// Web steps must resolve emsdk relative to gdzig, not the caller's package.
pub fn dependencyBuilder(b: *Build, dep: *Build.Dependency) *Build {
    if (comptime @hasField(Build.Dependency, "builder")) return dep.builder;
    const child = b.allocator.create(Build) catch @panic("OOM");
    child.* = .{ .graph = b.graph, .allocator = b.allocator, .package = dep.package, .namespace = b.namespace };
    return child;
}

// TODO(zig-0.18): Remove after ziglang/zig#37985. In a dependency, master
// returns the asking build file rather than following its dependency table.
/// Resolve a lazy build import relative to its declaring package.
pub inline fn lazyImport(b: *Build, comptime owner: type, comptime name: []const u8) ?type {
    if (comptime !@hasField(Build, "package")) return b.lazyImport(owner, name);
    const runner = @import("root");
    const packages = runner.dependencies.packages;
    const deps = comptime deps: {
        if (owner == runner.root) break :deps runner.dependencies.root_deps;
        for (@typeInfo(packages).@"struct".decl_names) |hash| {
            const pkg = @field(packages, hash);
            if (@hasDecl(pkg, "build_zig") and pkg.build_zig == owner) break :deps pkg.deps;
        }
        @compileError("unknown build package: " ++ @typeName(owner));
    };
    inline for (deps) |dep| {
        if (comptime std.mem.eql(u8, dep[0], name)) {
            const pkg = @field(packages, dep[1]);
            if (@hasDecl(pkg, "available") and !pkg.available) {
                b.declareDependency(name);
                return null;
            }
            return pkg.build_zig;
        }
    }
    @compileError("missing dependency: " ++ name);
}

/// Find the already configured dependency, preserving the consumer's options.
pub fn findDependency(b: *Build, hash: []const u8) ?*Build.Dependency {
    var it = if (comptime @hasField(Build.Graph, "dependency_cache"))
        b.graph.dependency_cache.iterator()
    else
        b.graph.package_instances.iterator();
    while (it.next()) |entry| {
        if (std.mem.eql(u8, entry.key_ptr.pkg_hash, hash)) return entry.value_ptr.*;
    }
    return null;
}

const std = @import("std");
const Build = std.Build;
