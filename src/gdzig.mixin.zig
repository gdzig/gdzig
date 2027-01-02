//! Higher level bindings generated from the Godot Engine's extension API:
//!
//! - `builtin` - Core Godot value types: String, Vector2/3/4, Array, Dictionary, Color
//! - `class` - Godot class hierarchy and OOP utilities for working with classes
//! - `global` - Global scope enumerations, flag structs, and constants
//! - `general` - General-purpose utility functions like logging
//! - `math` - Mathematical utilities and constants
//! - `random` - Random number generation utilities
//!
//! Lower level access to the GDExtension APIs:
//!
//! - `raw` - Runtime function pointers loaded from Godot
//! - `c` - C type definitions from `gdextension_interface.h`
//!

pub const c = @import("gdextension");
pub const builtin = @import("builtin.zig");
pub const class = @import("class.zig");
pub const heap = @import("heap.zig");
pub const engine_allocator = heap.engine_allocator;
pub const GeneralPurposeAllocator = heap.GeneralPurposeAllocator;
pub const general = @import("general.zig");
pub const global = @import("global.zig");
pub const math = @import("math.zig");
pub const random = @import("random.zig");
pub const simd = @import("simd.zig");
/// Compile-time description of how a Zig type crosses the Godot boundary.
pub const type_map = @import("type_map.zig");
/// Containers that share the engine's native type constraints and keep the reference semantics of Array and Dictionary.
const typed_containers = @import("typed_containers.zig");
pub const containers = typed_containers;
pub const TypedArray = typed_containers.TypedArray;
pub const TypedDictionary = typed_containers.TypedDictionary;
pub const exportHashMap = typed_containers.exportHashMap;
pub const extension = @import("extension.zig");
/// Access async tasks, waits, and the scheduler directly from the top level.
pub const async = extension.async;
pub const Scheduler = async.Scheduler;
pub const TaskHandle = async.TaskHandle;
pub const AsyncTaskContext = async.TaskContext;
pub const AsyncTaskResult = async.TaskResult;
pub const Future = async.Future;
pub const FutureStatus = async.FutureStatus;
pub const CancelToken = async.CancelToken;
pub const Coroutine = async.Coroutine;
pub const Fiber = async.Fiber;
pub const SpawnOptions = async.SpawnOptions;
pub const LoadThreadedError = async.LoadThreadedError;
pub const LoadThreadedOptions = async.LoadThreadedOptions;
pub const LoadThreadedProgressFn = async.LoadThreadedProgressFn;
pub const spawn = async.spawn;
pub const spawnWithOptions = async.spawnWithOptions;
pub const waitFuture = async.waitFuture;
pub const spawnBlockingWithCleanup = async.spawnBlockingWithCleanup;
pub const OnReady = @import("extension/onready.zig").OnReady;
pub const owned = @import("owned.zig");
pub const Owned = owned.Owned;
pub const AutoDeinit = owned.AutoDeinit;
pub const own = owned.own;
pub const ownCopy = owned.ownCopy;
pub const Ref = owned.Ref;
pub const adoptRef = owned.adoptRef;
pub const Scope = owned.Scope;
pub const FixedScope = owned.FixedScope;
pub const StackScope = owned.StackScope;
pub const ptrcall = @import("class/ptrcall.zig");
pub const testing = @import("testing.zig");

const DispatchTable = @import("DispatchTable.zig");

/// Godot function pointers, populated at load time.
pub var raw: DispatchTable = undefined;

const godot_compatibility_minimum: ?Version = if (@import("build_options").godot_compatibility_minimum) |parts|
    .{ .major = parts[0], .minor = parts[1], .patch = parts[2] }
else
    null;

/// Whether the build minimum or the running engine satisfies an API requirement.
pub const ApiAvailability = enum {
    /// Every engine accepted by this build meets the requirement.
    guaranteed,
    /// The running engine meets the requirement, but the build does not require it.
    available,
    /// The running engine is too old.
    unavailable,
};

/// Requirements guaranteed by the build minimum need no runtime version read.
pub inline fn apiAvailability(comptime required: Version) ApiAvailability {
    if (godot_compatibility_minimum) |floor| {
        if (comptime floor.gte(required)) return .guaranteed;
    }
    return if (api_version.gte(required)) .available else .unavailable;
}

/// API available on the running engine. Use `apiAvailability` for foldable feature checks.
pub const api_version: *const Version = &engine_version;

/// Actual running engine version, populated during initialization in every build.
pub var engine_version: Version = undefined;

pub const InitParams = struct {
    get_proc_address: Child(c.GDExtensionInterfaceGetProcAddress),
    library: Child(c.GDExtensionClassLibraryPtr),
};

pub const InitError = error{
    IncompatibleVersion,
};

/// Publish the discovered version and reject an unmet floor.
pub fn applyVersion(actual: Version) InitError!void {
    engine_version = actual;
    if (!compatibility_minimum.accepts(actual, godot_compatibility_minimum)) {
        const minimum = godot_compatibility_minimum.?;
        std.log.err("gdzig requires Godot {d}.{d}.{d} or newer; running {d}.{d}.{d}", .{
            minimum.major,
            minimum.minor,
            minimum.patch,
            actual.major,
            actual.minor,
            actual.patch,
        });
        return error.IncompatibleVersion;
    }
}

/// Probe the running version, apply the floor, then create dispatch.
pub fn init(params: InitParams) InitError!void {
    const probe = DispatchTable.probeVersion(params.get_proc_address);
    try applyVersion(probe.version);
    raw = .create(params.get_proc_address, params.library, probe);
    extension.virtual_error.installPrintErrorWithMessage(raw.printErrorWithMessage);
}

pub const CallError = error{
    InvalidMethod,
    InvalidArgument,
    TooManyArguments,
    TooFewArguments,
    InstanceIsNull,
    MethodNotConst,
};

pub const ConnectError = error{
    AlreadyConnected,
};

pub const EmitError = error{
    InvalidSignal,
    SignalsBlocked,
    MethodNotFound,
};

pub const PropertyError = error{
    InvalidOperation,
    InvalidKey,
    IndexOutOfBounds,
};

pub const Version = @import("common").Version;

test {
    std.testing.refAllDecls(@This());
    // The method adapter is inside a generic registration path; load it explicitly so its pure tests run with bindings of both precisions.
    _ = @import("extension/method.zig");
}

const std = @import("std");
const Child = std.meta.Child;

const compatibility_minimum = @import("common").compatibility_minimum;

// The generated root exports `pub const testing`, so a file-scope `testing`
// here would shadow the public test harness for the whole file. This namespace
// holds the fake engine used by the dispatch-table test: it records which
// interface names init requests for a given running version.
const dispatch_testing = struct {
    /// Fake engine for the measured interface gate test. Every interface resolves
    /// to an inert stub, and only the version probe is ever called.
    const FakeEngine = struct {
        var version: Version = .{ .major = 4, .minor = 7, .patch = 2 };
        var requests: std.StringHashMapUnmanaged(void) = .empty;
        var count: usize = 0;

        fn reset(requested: Version) void {
            version = requested;
            count = 0;
            freeKeys();
            requests.clearRetainingCapacity();
        }

        fn deinit() void {
            freeKeys();
            requests.deinit(std.testing.allocator);
        }

        fn freeKeys() void {
            var iterator = requests.iterator();
            while (iterator.next()) |entry| std.testing.allocator.free(entry.key_ptr.*);
        }

        fn getProcAddress(name: [*c]const u8) callconv(.c) c.GDExtensionInterfaceFunctionPtr {
            const text = std.mem.sliceTo(name, 0);
            count += 1;
            const entry = requests.getOrPut(std.testing.allocator, text) catch @panic("OOM");
            if (!entry.found_existing) {
                entry.key_ptr.* = std.testing.allocator.dupe(u8, text) catch @panic("OOM");
            }
            if (std.mem.eql(u8, text, "get_godot_version")) return @ptrCast(&writeVersion);
            return &inert;
        }

        fn writeVersion(out: [*c]c.GDExtensionGodotVersion) callconv(.c) void {
            out[0].major = version.major;
            out[0].minor = version.minor;
            out[0].patch = version.patch;
            out[0].string = "";
        }

        // The C interface type is an unspecified-argument function pointer.
        fn inert(...) callconv(.c) void {}
    };
};

test "interface requests follow the build floor and running engine version" {
    defer dispatch_testing.FakeEngine.deinit();
    const library: Child(c.GDExtensionClassLibraryPtr) = @ptrFromInt(0x1000);
    const late_interfaces = [_][]const u8{
        "classdb_construct_object3",
        "classdb_register_extension_class6",
        "variant_get_type_by_name",
    };

    // Direct DispatchTable.init bypasses the entrypoint's rejection check.
    const older_has_late = if (godot_compatibility_minimum) |floor| floor.gte(.@"4.7") else false;
    const check_request_counts = if (godot_compatibility_minimum) |floor|
        floor.gte(.{ .major = 4, .minor = 6, .patch = 0 })
    else
        true;

    dispatch_testing.FakeEngine.reset(.{ .major = 4, .minor = 6, .patch = 3 });
    const older = DispatchTable.init(&dispatch_testing.FakeEngine.getProcAddress, library);
    try std.testing.expect(older.version.eql(.{ .major = 4, .minor = 6, .patch = 3 }));
    if (check_request_counts) {
        try std.testing.expectEqual(@as(usize, if (older_has_late) 179 else 176), dispatch_testing.FakeEngine.count);
    }
    for (late_interfaces) |name| {
        try std.testing.expectEqual(older_has_late, dispatch_testing.FakeEngine.requests.contains(name));
    }
    try std.testing.expectEqual(older_has_late, older.classdbConstructObject3 != null);
    try std.testing.expectEqual(older_has_late, older.classdbRegisterExtensionClass6 != null);
    try std.testing.expectEqual(older_has_late, older.variantGetTypeByName != null);

    dispatch_testing.FakeEngine.reset(.{ .major = 4, .minor = 7, .patch = 2 });
    const newer = DispatchTable.init(&dispatch_testing.FakeEngine.getProcAddress, library);
    if (check_request_counts) {
        try std.testing.expectEqual(@as(usize, 179), dispatch_testing.FakeEngine.count);
    }

    for (late_interfaces) |name| {
        try std.testing.expect(dispatch_testing.FakeEngine.requests.contains(name));
    }
    try std.testing.expect(newer.classdbConstructObject3 != null);
    try std.testing.expect(newer.classdbRegisterExtensionClass6 != null);
    try std.testing.expect(newer.variantGetTypeByName != null);
}

test "zero-FFI inline POD math builtins, StringName equality, copy ctors, and scalar math utilities" {
    // Runs with `gdzig.raw` intentionally uninitialized: any accidental FFI fallback
    // would immediately trap, proving 100% zero-FFI execution for all covered paths.

    // 1) POD copy & conversion constructors
    const v3_a: builtin.Vector3 = .{ .x = 1.5, .y = -2.0, .z = 4.25 };
    try std.testing.expect(builtin.Vector3.copy(v3_a).eql(v3_a));
    try std.testing.expect(builtin.Vector3.fromVector3i(.{ .x = 2, .y = -3, .z = 5 }).eql(.{ .x = 2, .y = -3, .z = 5 }));
    try std.testing.expect(builtin.Vector3i.fromVector3(.{ .x = 2.9, .y = -3.7, .z = 5.1 }).eql(.{ .x = 2, .y = -3, .z = 5 }));
    const v2_a: builtin.Vector2 = .{ .x = 3.0, .y = -4.0 };
    try std.testing.expect(builtin.Vector2.copy(v2_a).eql(v2_a));
    const v4_a: builtin.Vector4 = .{ .x = 1, .y = 2, .z = 3, .w = 4 };
    try std.testing.expect(builtin.Vector4.copy(v4_a).eql(v4_a));
    try std.testing.expect(builtin.Color.initRGB(0.2, 0.4, 0.6).isEqualApprox(.{ .r = 0.2, .g = 0.4, .b = 0.6, .a = 1.0 }));
    try std.testing.expect(builtin.Color.fromColorAlpha(.{ .r = 0.2, .g = 0.4, .b = 0.6, .a = 1.0 }, 0.3).isEqualApprox(.{ .r = 0.2, .g = 0.4, .b = 0.6, .a = 0.3 }));
    try std.testing.expect(builtin.Rect2.fromRect2i(.{ .position = .{ .x = 1, .y = 2 }, .size = .{ .x = 3, .y = 4 } }).eql(.{ .position = .{ .x = 1, .y = 2 }, .size = .{ .x = 3, .y = 4 } }));
    try std.testing.expect(builtin.Rect2i.fromRect2(.{ .position = .{ .x = 1.9, .y = -2.7 }, .size = .{ .x = 3.2, .y = 4.8 } }).eql(.{ .position = .{ .x = 1, .y = -2 }, .size = .{ .x = 3, .y = 4 } }));
    try std.testing.expect(builtin.Plane.initNormalPoint(.{ .x = 0, .y = 1, .z = 0 }, .{ .x = 9, .y = 3, .z = -4 }).isEqualApprox(.{ .normal = .{ .x = 0, .y = 1, .z = 0 }, .d = 3 }));
    const xf3_a: builtin.Transform3d = .{
        .basis = .{
            .x = .{ .x = 0, .y = 0, .z = 1 },
            .y = .{ .x = 0, .y = 1, .z = 0 },
            .z = .{ .x = -1, .y = 0, .z = 0 },
        },
        .origin = .{ .x = 5, .y = -2, .z = 7 },
    };
    try std.testing.expect(builtin.Transform3d.copy(xf3_a).eql(xf3_a));
    try std.testing.expect(builtin.Basis.copy(xf3_a.basis).eql(xf3_a.basis));
    const q90_y: builtin.Quaternion = .{ .x = 0, .y = @sin(std.math.pi * 0.25), .z = 0, .w = @cos(std.math.pi * 0.25) };
    try std.testing.expect(builtin.Basis.fromQuaternion(q90_y).isEqualApprox(xf3_a.basis));

    // 2) Vector2/3/4 & Vector2i/3i/4i operators and methods
    const v2_b: builtin.Vector2 = .{ .x = -1.0, .y = 2.0 };
    try std.testing.expectApproxEqAbs(@as(f64, 5.0), v2_a.length(), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, -11.0), v2_a.dot(v2_b), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), v2_a.cross(v2_b), 1e-6);
    try std.testing.expect(v2_a.orthogonal().eql(.{ .x = -4.0, .y = -3.0 }));
    try std.testing.expect(v2_a.normalized().isNormalized());
    try std.testing.expect((builtin.Vector2{ .x = 0, .y = 0 }).normalized().eql(.{ .x = 0, .y = 0 }));
    try std.testing.expect(v2_a.rotated(std.math.pi * 0.5).isEqualApprox(.{ .x = 4.0, .y = 3.0 }));
    try std.testing.expect(v2_a.moveToward(.{ .x = 3.0, .y = 6.0 }, 2.5).isEqualApprox(.{ .x = 3.0, .y = -1.5 }));

    const v3_b: builtin.Vector3 = .{ .x = -0.5, .y = 4.0, .z = 1.5 };
    const v3_cross = v3_a.cross(v3_b);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), v3_cross.dot(v3_a), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), v3_cross.dot(v3_b), 1e-5);
    try std.testing.expect(v3_cross.normalized().isNormalized());
    try std.testing.expect(v3_a.add(v3_b).sub(v3_b).isEqualApprox(v3_a));
    try std.testing.expect(v3_a.mulFloat(2.0).divInt(2).isEqualApprox(v3_a));
    try std.testing.expect(v3_a.lerp(v3_b, 0.5).isEqualApprox(.{ .x = 0.5, .y = 1.0, .z = 2.875 }));
    try std.testing.expect((builtin.Vector3{ .x = 1, .y = 2, .z = 3 }).lt(.{ .x = 1, .y = 2, .z = 4 }));
    try std.testing.expect((builtin.Vector3{ .x = 2, .y = 0, .z = 0 }).gt(.{ .x = 1, .y = 9, .z = 9 }));

    const vi3: builtin.Vector3i = .{ .x = -3, .y = 4, .z = 0 };
    try std.testing.expectEqual(@as(i64, 25), vi3.lengthSquared());
    try std.testing.expectApproxEqAbs(@as(f64, 5.0), vi3.length(), 1e-6);
    try std.testing.expect(vi3.abs().eql(.{ .x = 3, .y = 4, .z = 0 }));
    try std.testing.expect(vi3.sign().eql(.{ .x = -1, .y = 1, .z = 0 }));
    try std.testing.expect(vi3.mulInt(3).eql(.{ .x = -9, .y = 12, .z = 0 }));

    // 3) Color negate (inverts RGBA) vs inverted (preserves alpha)
    const col: builtin.Color = .{ .r = 0.25, .g = 0.5, .b = 0.75, .a = 0.4 };
    const col_neg = col.negate();
    try std.testing.expect(col_neg.isEqualApprox(.{ .r = 0.75, .g = 0.5, .b = 0.25, .a = 0.6 }));
    const col_inv = col.inverted();
    try std.testing.expect(col_inv.isEqualApprox(.{ .r = 0.75, .g = 0.5, .b = 0.25, .a = 0.4 }));
    try std.testing.expect(col.darkened(0.5).isEqualApprox(.{ .r = 0.125, .g = 0.25, .b = 0.375, .a = 0.4 }));
    try std.testing.expect(col.lightened(0.5).isEqualApprox(.{ .r = 0.625, .g = 0.75, .b = 0.875, .a = 0.4 }));
    try std.testing.expectApproxEqAbs(@as(f64, 0.2126 * 0.25 + 0.7152 * 0.5 + 0.0722 * 0.75), col.getLuminance(), 1e-5);

    // 4) Quaternion multiplication & vector rotation (90 deg around +Y maps +Z -> +X)
    const half_pi_y: builtin.Quaternion = .{ .x = 0, .y = @sin(std.math.pi * 0.25), .z = 0, .w = @cos(std.math.pi * 0.25) };
    try std.testing.expect(half_pi_y.isNormalized());
    const rotated_z = half_pi_y.mulVector3(.{ .x = 0, .y = 0, .z = 1 });
    try std.testing.expect(rotated_z.isEqualApprox(.{ .x = 1, .y = 0, .z = 0 }));
    try std.testing.expect(half_pi_y.mul(half_pi_y.inverse()).isEqualApprox(.{ .x = 0, .y = 0, .z = 0, .w = 1 }));

    // 5) Basis (row-major!) & Transform3d
    // Rows of xf3_a.basis: row0=(0,0,1), row1=(0,1,0), row2=(-1,0,0) => maps (x,y,z) -> (z, y, -x)
    try std.testing.expect(xf3_a.basis.mulVector3(.{ .x = 2, .y = 3, .z = 4 }).isEqualApprox(.{ .x = 4, .y = 3, .z = -2 }));
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), xf3_a.basis.determinant(), 1e-6);
    try std.testing.expect(xf3_a.basis.mul(xf3_a.basis.transposed()).isEqualApprox(.identity));
    const scaled_b = builtin.Basis.fromScale(.{ .x = 2, .y = 3, .z = 4 });
    try std.testing.expectApproxEqAbs(@as(f64, 24.0), scaled_b.determinant(), 1e-6);
    try std.testing.expect(scaled_b.mul(scaled_b.inverse()).isEqualApprox(.identity));
    // scaled (row scaling) vs scaledLocal (column scaling) differ on rotated basis!
    const b_row_scaled = xf3_a.basis.scaled(.{ .x = 2, .y = 1, .z = 1 });
    try std.testing.expect(b_row_scaled.mulVector3(.{ .x = 1, .y = 1, .z = 1 }).isEqualApprox(.{ .x = 2, .y = 1, .z = -1 }));
    const b_col_scaled = xf3_a.basis.scaledLocal(.{ .x = 2, .y = 1, .z = 1 });
    try std.testing.expect(b_col_scaled.mulVector3(.{ .x = 1, .y = 1, .z = 1 }).isEqualApprox(.{ .x = 1, .y = 1, .z = -2 }));
    const p_world = xf3_a.mulVector3(.{ .x = 1, .y = 2, .z = 3 });
    try std.testing.expect(p_world.isEqualApprox(.{ .x = 8, .y = 0, .z = 6 }));
    try std.testing.expect(xf3_a.inverse().mulVector3(p_world).isEqualApprox(.{ .x = 1, .y = 2, .z = 3 }));
    const xf_scaled = xf3_a.scaledLocal(.{ .x = 2, .y = 3, .z = 0.5 });
    try std.testing.expect(xf_scaled.affineInverse().mulVector3(xf_scaled.mulVector3(.{ .x = 1, .y = -2, .z = 4 })).isEqualApprox(.{ .x = 1, .y = -2, .z = 4 }));

    // 6) Transform2d (column-major!)
    const xf2: builtin.Transform2d = .{
        .x = .{ .x = 0, .y = 2 }, // col 0
        .y = .{ .x = -3, .y = 0 }, // col 1
        .origin = .{ .x = 10, .y = 20 },
    };
    const p2_w = xf2.mulVector2(.{ .x = 1, .y = 4 });
    try std.testing.expect(p2_w.isEqualApprox(.{ .x = -2, .y = 22 }));
    try std.testing.expectApproxEqAbs(@as(f64, 6.0), xf2.determinant(), 1e-6);
    try std.testing.expect(xf2.affineInverse().mulVector2(p2_w).isEqualApprox(.{ .x = 1, .y = 4 }));

    // 7) Rect2 (half-open upper), Rect2i, Aabb (closed upper), Plane
    const r2: builtin.Rect2 = .{ .position = .{ .x = 1, .y = 2 }, .size = .{ .x = 4, .y = 6 } };
    try std.testing.expect(r2.getCenter().eql(.{ .x = 3, .y = 5 }));
    try std.testing.expectApproxEqAbs(@as(f64, 24.0), r2.getArea(), 1e-6);
    try std.testing.expect(r2.hasPoint(.{ .x = 1, .y = 2 }));
    try std.testing.expect(!r2.hasPoint(.{ .x = 5, .y = 2 })); // half-open
    const r2i: builtin.Rect2i = .{ .position = .{ .x = 2, .y = 4 }, .size = .{ .x = -4, .y = -6 } };
    try std.testing.expect(r2i.abs().eql(.{ .position = .{ .x = -2, .y = -2 }, .size = .{ .x = 4, .y = 6 } }));
    try std.testing.expect(r2i.abs().getCenter().eql(.{ .x = 0, .y = 1 }));

    const box: builtin.Aabb = .{ .position = .{ .x = 0, .y = 0, .z = 0 }, .size = .{ .x = 2, .y = 3, .z = 4 } };
    try std.testing.expectApproxEqAbs(@as(f64, 24.0), box.getVolume(), 1e-6);
    try std.testing.expect(box.hasPoint(.{ .x = 2, .y = 3, .z = 4 })); // closed

    const pl = (builtin.Plane{ .normal = .{ .x = 0, .y = 2, .z = 0 }, .d = 6 }).normalized();
    try std.testing.expect(pl.normal.isEqualApprox(.{ .x = 0, .y = 1, .z = 0 }));
    try std.testing.expectApproxEqAbs(@as(f64, 3.0), pl.d, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), pl.distanceTo(.{ .x = 7, .y = 5, .z = -1 }), 1e-6);
    try std.testing.expect(pl.isPointOver(.{ .x = 0, .y = 4, .z = 0 }));
    try std.testing.expect(pl.project(.{ .x = 7, .y = 5, .z = -1 }).isEqualApprox(.{ .x = 7, .y = 3, .z = -1 }));

    // 8) StringName inline equality
    const sn_a: builtin.StringName = .{ ._ = std.mem.toBytes(@as(usize, 0x1234)) };
    const sn_b: builtin.StringName = .{ ._ = std.mem.toBytes(@as(usize, 0x1234)) };
    const sn_c: builtin.StringName = .{ ._ = std.mem.toBytes(@as(usize, 0x5678)) };
    try std.testing.expect(sn_a.eql(sn_b));
    try std.testing.expect(!sn_a.notEql(sn_b));
    try std.testing.expect(sn_a.notEql(sn_c));
    try std.testing.expect(builtin.StringName.empty.eql(.empty));

    // 9) gdzig.math.* scalar utilities (f32/f64 & i32/i64 & edge cases)
    try std.testing.expectApproxEqAbs(@as(f32, 3.25), math.lerpf(f32, @as(f32, 1.0), @as(f32, 10.0), @as(f32, 0.25)), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f64, 5.0), math.clampf(f64, 9.0, 1.0, 5.0), 1e-9);
    try std.testing.expectEqual(@as(i32, -2), math.clampi(i32, @as(i32, -10), @as(i32, -2), @as(i32, 4)));
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), math.smoothstep(f64, 0.0, 2.0, 1.0), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), math.smoothstep(f64, 2.0, 2.0, 1.5), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), math.smoothstep(f64, 2.0, 2.0, 2.0), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 2.5), math.fposmod(f64, -0.5, 3.0), 1e-9);
    try std.testing.expectEqual(@as(i64, 2), math.posmod(i64, @as(i64, -1), @as(i64, 3)));
    try std.testing.expectEqual(@as(i64, 0), math.posmod(i64, std.math.minInt(i64), @as(i64, -1)));
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), math.wrapf(f64, 5.0, 1.0, 5.0), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 4.5), math.wrapf(f64, 0.5, 1.0, 5.0), 1e-6);
    try std.testing.expectEqual(@as(i64, 4), math.wrapi(i64, @as(i64, 0), @as(i64, 1), @as(i64, 5)));
    try std.testing.expectEqual(@as(i64, 1), math.wrapi(i64, @as(i64, 5), @as(i64, 1), @as(i64, 5)));
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), math.pingpong(f64, 3.0, 2.0), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), math.pingpong(f64, 4.0, 2.0), 1e-9);
    try std.testing.expectEqual(@as(i64, 0), math.nearestPo2(i64, @as(i64, 0)));
    try std.testing.expectEqual(@as(i64, 1), math.nearestPo2(i64, @as(i64, 1)));
    try std.testing.expectEqual(@as(i64, 8), math.nearestPo2(i64, @as(i64, 5)));
    try std.testing.expectEqual(@as(i64, 16), math.nearestPo2(i64, @as(i64, 16)));
    try std.testing.expectApproxEqAbs(@as(f64, std.math.pi), math.degToRad(f64, 180.0), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 180.0), math.radToDeg(f64, std.math.pi), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, -0.2), math.angleDifference(f64, 0.1, std.math.tau - 0.1), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), math.lerpAngle(f64, 0.1, std.math.tau - 0.1, 0.5), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), math.dbToLinear(f64, math.linearToDb(f64, 1.0)), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 50.0), math.remap(f64, 0.5, 0.0, 1.0, 0.0, 100.0), 1e-9);
    try std.testing.expect(math.isZeroApprox(1e-7));
    try std.testing.expect(!math.isZeroApprox(1e-3));
    try std.testing.expect(math.isEqualApprox(100.0, 100.0 + 1e-4));
    try std.testing.expect(math.isFinite(1.0));
    try std.testing.expect(math.isNan(std.math.nan(f64)));
    try std.testing.expect(math.isInf(std.math.inf(f64)));

    // 10) Assert-free Godot CLAMP semantics (min > max, NaN propagation) & moveToward(a == b, delta < 0)
    try std.testing.expect((builtin.Vector2{ .x = 5, .y = 1 }).clamp(.{ .x = 10, .y = 10 }, .{ .x = 2, .y = 2 }).eql(.{ .x = 10, .y = 10 }));
    try std.testing.expect((builtin.Vector2{ .x = 15, .y = 15 }).clampf(10.0, 2.0).eql(.{ .x = 2, .y = 2 }));
    try std.testing.expect((builtin.Vector3{ .x = 5, .y = 15, .z = 1 }).clamp(.{ .x = 10, .y = 10, .z = 10 }, .{ .x = 2, .y = 2, .z = 2 }).eql(.{ .x = 10, .y = 2, .z = 10 }));
    try std.testing.expect((builtin.Vector3{ .x = 5, .y = 15, .z = 1 }).clampf(10.0, 2.0).eql(.{ .x = 10, .y = 2, .z = 10 }));
    try std.testing.expect((builtin.Vector4{ .x = 5, .y = 15, .z = 1, .w = 20 }).clamp(.{ .x = 10, .y = 10, .z = 10, .w = 10 }, .{ .x = 2, .y = 2, .z = 2, .w = 2 }).eql(.{ .x = 10, .y = 2, .z = 10, .w = 2 }));
    try std.testing.expect((builtin.Vector2i{ .x = 5, .y = 15 }).clamp(.{ .x = 10, .y = 10 }, .{ .x = 2, .y = 2 }).eql(.{ .x = 10, .y = 2 }));
    try std.testing.expect((builtin.Vector3i{ .x = 5, .y = 15, .z = 1 }).clamp(.{ .x = 10, .y = 10, .z = 10 }, .{ .x = 2, .y = 2, .z = 2 }).eql(.{ .x = 10, .y = 2, .z = 10 }));
    try std.testing.expect((builtin.Vector4i{ .x = 5, .y = 15, .z = 1, .w = 20 }).clamp(.{ .x = 10, .y = 10, .z = 10, .w = 10 }, .{ .x = 2, .y = 2, .z = 2, .w = 2 }).eql(.{ .x = 10, .y = 2, .z = 10, .w = 2 }));
    try std.testing.expect(std.math.isNan(math.smoothstep(f64, 0.0, 1.0, std.math.nan(f64))));
    try std.testing.expect(std.math.isNan(math.rotateToward(f64, std.math.nan(f64), 1.0, 0.5)));
    try std.testing.expect(std.math.isPositiveInf(math.rotateToward(f64, std.math.inf(f64), 1.0, 0.5)));
    try std.testing.expectApproxEqAbs(@as(f64, -0.5), math.rotateToward(f64, 0.0, std.math.inf(f64), 0.5), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 5.0), math.moveToward(f64, 5.0, 5.0, -1.0), 1e-9);

    // 11) 4-channel explicit @Vector(4) SIMD (Vector4/4i, Color, Quaternion, Projection)
    const R = simd.Real;
    const nan_r = std.math.nan(R);
    const v4_nan_clamped = (builtin.Vector4{ .x = nan_r, .y = 5, .z = 15, .w = -3 }).clamp(.{ .x = 0, .y = 10, .z = 10, .w = 0 }, .{ .x = 1, .y = 2, .z = 2, .w = 1 });
    try std.testing.expect(std.math.isNan(v4_nan_clamped.x));
    try std.testing.expectApproxEqAbs(@as(f64, 10.0), v4_nan_clamped.y, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), v4_nan_clamped.z, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), v4_nan_clamped.w, 1e-6);
    try std.testing.expect((builtin.Vector4{ .x = 1, .y = 2, .z = 3, .w = 4 }).isEqualApprox(.{ .x = 1.000001, .y = 2, .z = 3, .w = 4 }));
    try std.testing.expect(!(builtin.Vector4{ .x = nan_r, .y = 2, .z = 3, .w = 4 }).isEqualApprox(.{ .x = nan_r, .y = 2, .z = 3, .w = 4 }));
    try std.testing.expect((builtin.Vector4{ .x = std.math.inf(R), .y = 2, .z = 3, .w = 4 }).isEqualApprox(.{ .x = std.math.inf(R), .y = 2, .z = 3, .w = 4 }));

    const vi4 = builtin.Vector4i{ .x = -5, .y = 0, .z = 7, .w = -1 };
    try std.testing.expect(vi4.abs().eql(.{ .x = 5, .y = 0, .z = 7, .w = 1 }));
    try std.testing.expect(vi4.sign().eql(.{ .x = -1, .y = 0, .z = 1, .w = -1 }));
    try std.testing.expectEqual(@as(i64, 75), vi4.lengthSquared());

    // Quaternion SIMD Hamilton multiplication parity against scalar formula
    const qa: builtin.Quaternion = .{ .x = 0.2, .y = -0.3, .z = 0.4, .w = 0.8 };
    const qb: builtin.Quaternion = .{ .x = -0.1, .y = 0.5, .z = -0.2, .w = 0.7 };
    const qprod = qa.mul(qb);
    try std.testing.expect(qprod.isEqualApprox(.{
        .x = qa.w * qb.x + qa.x * qb.w + qa.y * qb.z - qa.z * qb.y,
        .y = qa.w * qb.y + qa.y * qb.w + qa.z * qb.x - qa.x * qb.z,
        .z = qa.w * qb.z + qa.z * qb.w + qa.x * qb.y - qa.y * qb.x,
        .w = qa.w * qb.w - qa.x * qb.x - qa.y * qb.y - qa.z * qb.z,
    }));

    // Projection (column-major 4x4) fromTransform3d, mulVector4, mul, flippedY, jitterOffseted, isOrthogonal, determinant
    const proj_xf = builtin.Projection.fromTransform3d(xf3_a);
    try std.testing.expect(proj_xf.isOrthogonal());
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), proj_xf.determinant(), 1e-5);
    const p4_out = proj_xf.mulVector4(.{ .x = 1, .y = 2, .z = 3, .w = 1 });
    try std.testing.expect(p4_out.isEqualApprox(.{ .x = p_world.x, .y = p_world.y, .z = p_world.z, .w = 1 }));
    const proj_inv = builtin.Projection.fromTransform3d(xf3_a.inverse());
    const proj_id = proj_xf.mul(proj_inv);
    try std.testing.expect(proj_id.x.isEqualApprox(builtin.Projection.identity.x));
    try std.testing.expect(proj_id.y.isEqualApprox(builtin.Projection.identity.y));
    try std.testing.expect(proj_id.z.isEqualApprox(builtin.Projection.identity.z));
    try std.testing.expect(proj_id.w.isEqualApprox(builtin.Projection.identity.w));
    try std.testing.expect(builtin.Projection.identity.flippedY().y.eql(.{ .x = 0, .y = -1, .z = 0, .w = 0 }));
    try std.testing.expect(builtin.Projection.identity.jitterOffseted(.{ .x = 0.25, .y = -0.5 }).w.isEqualApprox(.{ .x = 0.25, .y = -0.5, .z = 0, .w = 1 }));
}
