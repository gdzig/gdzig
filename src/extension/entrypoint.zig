//! Root module for GDExtension libraries built with `gdzig.addExtension()`.

pub const std_options: std.Options = if (@hasDecl(extension, "std_options")) extension.std_options else .{};

/// std has no thread-safe page allocator for wasm. Emscripten's libc allocator is thread-safe.
pub const os = if (builtin.target.cpu.arch.isWasm() and !builtin.single_threaded) struct {
    pub const heap = struct {
        pub const page_allocator = std.heap.c_allocator;
    };
} else struct {};

var registry: gdzig.extension.Registry = .init(gdzig.engine_allocator);

comptime {
    @export(&entrypoint, .{
        .name = options.entry_symbol,
        .linkage = .strong,
    });
}

fn entrypoint(
    get_proc_address: gdzig.c.GDExtensionInterfaceGetProcAddress,
    library: gdzig.c.GDExtensionClassLibraryPtr,
    r_initialization: *gdzig.c.GDExtensionInitialization,
) callconv(.c) gdzig.c.GDExtensionBool {
    gdzig.init(.{
        .get_proc_address = get_proc_address.?,
        .library = library.?,
    }) catch return 0;
    extension.register(&registry);

    r_initialization.* = .{
        .minimum_initialization_level = @backingInt(options.minimum_initialization_level),
        .initialize = &enter,
        .deinitialize = &exit,
        .userdata = null,
    };
    return 1;
}

fn enter(_: ?*anyopaque, level: gdzig.c.GDExtensionInitializationLevel) callconv(.c) void {
    registry.enter(@fromBackingInt(@intCast(level)));
}

fn exit(_: ?*anyopaque, level: gdzig.c.GDExtensionInitializationLevel) callconv(.c) void {
    if (level < @backingInt(options.minimum_initialization_level)) return;

    registry.exit(@fromBackingInt(@intCast(level)));
    if (level == @backingInt(options.minimum_initialization_level)) {
        if (@hasDecl(extension, "unregister")) extension.unregister(&registry);
        gdzig.extension.PropertyListInstanceBinding.cleanup();
        gdzig.extension.DestroyInstanceBinding.cleanup();
        registry.deinit();
    }
}

test "extension entrypoint consumes the version read during dispatch initialization" {
    const FakeEngine = @import("fake_engine");
    FakeEngine.reset();

    var initialization: gdzig.c.GDExtensionInitialization = undefined;
    try std.testing.expectEqual(
        @as(gdzig.c.GDExtensionBool, 1),
        entrypoint(&FakeEngine.getProcAddress, @ptrFromInt(1), &initialization),
    );

    try FakeEngine.expectVersion(gdzig.engine_version);
    try std.testing.expectEqual(@as(usize, 1), FakeEngine.get_godot_version_calls);
}

const std = @import("std");
const builtin = @import("builtin");

const extension = @import("extension");

const gdzig = @import("gdzig");

const options = @import("options");
