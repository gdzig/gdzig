//! Root module for GDExtension libraries built with `gdzig.addExtension()`.

pub const std_options: std.Options = if (@hasDecl(extension, "std_options")) extension.std_options else .{};

/// std has no thread-safe page allocator for wasm. Emscripten's libc allocator is thread-safe.
pub const os = if (builtin.target.cpu.arch.isWasm() and !builtin.single_threaded) struct {
    pub const heap = struct {
        pub const page_allocator = std.heap.c_allocator;
    };
} else struct {};

// SAFETY: Every load creates the registry before it registers classes. A reload
// can reuse this library image, so an initializer here would run only once.
var registry: gdzig.extension.Registry = undefined;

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
    // Reset the default async scheduler on every load, so hot reload does not reuse Callables,
    // Futures, or background thread slots from the old DLL.
    if (@hasDecl(gdzig, "async")) gdzig.async.reset();
    registry = .init(gdzig.engine_allocator);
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

    const min_level = @backingInt(options.minimum_initialization_level);
    if (level == min_level) {
        // Stop async callbacks and background workers first, then unregister classes and free the registry, so that
        // no thread or Callable still executes code from this module when the DLL is unloaded.
        if (@hasDecl(gdzig, "async")) gdzig.async.shutdown();
        if (@hasDecl(extension, "unregister")) extension.unregister(&registry);
    }

    registry.exit(@fromBackingInt(@intCast(level)));

    if (level == min_level) {
        if (@hasDecl(gdzig.extension, "virtual_error")) {
            gdzig.extension.virtual_error.installPrintErrorWithMessage(null);
        }
        if (@hasDecl(gdzig.extension, "DestroyInstanceBinding")) gdzig.extension.DestroyInstanceBinding.cleanup();
        registry.deinit();
    }
}

const testing = struct {
    fn load() !gdzig.c.GDExtensionInitialization {
        // SAFETY: The entrypoint writes this storage before it returns success.
        var initialization: gdzig.c.GDExtensionInitialization = undefined;
        try std.testing.expectEqual(
            @as(gdzig.c.GDExtensionBool, 1),
            entrypoint(&FakeEngine.getProcAddress, @ptrFromInt(1), &initialization),
        );
        return initialization;
    }

    fn unload(initialization: gdzig.c.GDExtensionInitialization) void {
        initialization.deinitialize.?(null, initialization.minimum_initialization_level);
    }

    const FakeEngine = @import("fake_engine");
};

test "extension entrypoint consumes the version read during dispatch initialization" {
    testing.FakeEngine.reset();

    const initialization = try testing.load();
    defer testing.unload(initialization);

    try testing.FakeEngine.expectVersion(gdzig.engine_version);
    try std.testing.expectEqual(@as(usize, 1), testing.FakeEngine.get_godot_version_calls);
}

// Some platforms keep the library mapped across a reload, so its globals keep
// whatever the previous exit left in them.
test "extension entrypoint registers classes again after exit" {
    testing.unload(try testing.load());
    testing.unload(try testing.load());
}

test "instance bindings outlive a reload" {
    // DestroyInstanceBinding is a thread-local guard here, not an engine instance binding.
    inline for (.{
        gdzig.extension.PropertyListInstanceBinding,
    }) |Binding| {
        const create = Binding.callbacks.create_callback.?;
        const free = Binding.callbacks.free_callback.?;

        const first = try testing.load();
        const retained = create(null, null).?;
        testing.unload(first);

        const second = try testing.load();
        defer testing.unload(second);
        const fresh = create(null, null).?;
        try std.testing.expect(retained != fresh);
        free(null, null, retained);
        free(null, null, fresh);
    }
}

const std = @import("std");
const builtin = @import("builtin");

const extension = @import("extension");

const gdzig = @import("gdzig");

const options = @import("options");
