pub const VTable = @import("class/vtable.zig").VTable;

// oopz re-exports
const oopz = @import("oopz");
pub const assertIsA = oopz.assertIsA;
pub const assertIsAny = oopz.assertIsAny;
pub const isClass = oopz.isClass;
pub const isOpaqueClass = oopz.isOpaqueClass;
pub const isStructClass = oopz.isStructClass;
pub const isClassPtr = oopz.isClassPtr;
pub const isOpaqueClassPtr = oopz.isOpaqueClassPtr;
pub const isStructClassPtr = oopz.isStructClassPtr;
pub const BaseOf = oopz.BaseOf;
pub const depthOf = oopz.depthOf;
pub const ancestorsOf = oopz.ancestorsOf;
pub const selfAndAncestorsOf = oopz.selfAndAncestorsOf;
pub const isA = oopz.isA;
pub const isAny = oopz.isAny;
pub const upcast = oopz.upcast;

/// Returns true if a type is a reference counted type.
///
/// Expects a class type, e.g. `Node` or `MyClass`, not `*Node` or `*MyClass`.
pub fn isRefCounted(comptime T: type) bool {
    return isA(RefCounted, T);
}

/// Returns true if a type is a pointer to a reference counted type.
///
/// Expects a pointer type, e.g. `*Node` or `*MyClass`, not `Node` or `MyClass`.
pub fn isRefCountedPtr(comptime T: type) bool {
    const Pointer = switch (@typeInfo(T)) {
        .optional => |info| info.child,
        else => T,
    };
    if (@typeInfo(Pointer) != .pointer) return false;
    return isRefCounted(std.meta.Child(Pointer));
}

/// Returns true when `T` is a non-optional Godot class pointer (`*Node`, `*MyResource`),
/// excluding nullable optionals (`?*Node`).
pub fn isRequiredClassPtr(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => |info| info.size == .one and isClass(info.child),
        else => false,
    };
}

/// Returns true when `T` is an optional whose payload is a Godot class
/// pointer, such as `?*Node` or `?*MyResource`.
pub fn isNullableClassPtr(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .optional => |info| isClassPtr(info.child),
        else => false,
    };
}

/// Returns the non-optional class pointer carried by `T`.
pub fn ClassPtrOf(comptime T: type) type {
    if (isNullableClassPtr(T)) return @typeInfo(T).optional.child;
    if (isClassPtr(T)) return T;
    @compileError("expected a Godot class pointer, found '" ++ @typeName(T) ++ "'");
}

/// Returns Godot's immutable ClassDB tag for `T`, caching permanent engine class tags
/// so repeated `downcast` and `instanceFromId` calls avoid per-call ClassDB hashmap lookups.
pub inline fn classTag(comptime T: type) ?*anyopaque {
    if (comptime isOpaqueClass(T)) {
        if (comptime @hasDecl(T, "api_name")) {
            return classTagByApiName(T, T.api_name);
        }
        const Cache = struct {
            const Key = T;
            var tag: std.atomic.Value(?*anyopaque) = .init(null);
        };
        if (Cache.tag.load(.acquire)) |cached| return cached;
        return resolveOpaqueClassTag(T, &Cache.tag);
    }
    if (gdzig.extension.cachedClassTag(T)) |cached| return cached;
    return resolveCustomClassTag(T);
}

noinline fn resolveOpaqueClassTag(comptime T: type, slot: *std.atomic.Value(?*anyopaque)) ?*anyopaque {
    @branchHint(.cold);
    const name: StringName = gdzig.extension.className(T);
    const resolved = raw.classdbGetClassTag(@ptrCast(&name));
    if (resolved != null) slot.store(resolved, .release);
    return resolved;
}

noinline fn resolveCustomClassTag(comptime T: type) ?*anyopaque {
    @branchHint(.cold);
    const name: StringName = gdzig.extension.className(T);
    const resolved = raw.classdbGetClassTag(@ptrCast(&name));
    gdzig.extension.storeClassTag(T, resolved);
    return resolved;
}

/// Returns Godot's ClassDB tag using an exact compile-time API class name,
/// caching permanent engine class tags across calls.
pub inline fn classTagByApiName(comptime T: type, comptime api_name: [:0]const u8) ?*anyopaque {
    if (comptime isOpaqueClass(T)) {
        const Cache = struct {
            const Key = T;
            const api = api_name;
            var tag: std.atomic.Value(?*anyopaque) = .init(null);
        };
        if (Cache.tag.load(.acquire)) |cached| return cached;
        return resolveApiClassTag(api_name, &Cache.tag);
    }
    return raw.classdbGetClassTag(@ptrCast(&StringName.fromComptimeLatin1(api_name)));
}

noinline fn resolveApiClassTag(comptime api_name: [:0]const u8, slot: *std.atomic.Value(?*anyopaque)) ?*anyopaque {
    @branchHint(.cold);
    const resolved = raw.classdbGetClassTag(@ptrCast(&StringName.fromComptimeLatin1(api_name)));
    if (resolved != null) slot.store(resolved, .release);
    return resolved;
}

/// Downcast a value to a child type in the class hierarchy. Has some compile time checks, but returns null at runtime if the cast fails.
///
/// Expects pointer types, e.g `*Node` or `*MyClass`, not `Node` or `MyClass`.
/// Null optional sources and runtime type mismatches return null.
/// Custom targets recover the registered extension instance directly via the
/// per-type instance binding token in a single FFI lookup.
pub inline fn downcast(comptime T: type, value: anytype) ?*std.meta.Child(T) {
    if (comptime !isClassPtr(T)) {
        @compileError("downcast expects a class pointer type as the target type, found '" ++ @typeName(T) ++ "'");
    }
    const Target = std.meta.Child(T);
    const Source = switch (@typeInfo(@TypeOf(value))) {
        .optional => |info| std.meta.Child(info.child),
        .pointer => |info| info.child,
        else => @compileError("downcast expects a pointer type as the source value, found '" ++ @typeName(@TypeOf(value)) ++ "'"),
    };

    comptime assertIsA(Source, Target);

    const source = if (comptime @typeInfo(@TypeOf(value)) == .optional)
        value orelse return null
    else
        value;
    if (comptime Source == Target) return source;
    const object: *Object = .upcast(source);

    if (comptime !isOpaqueClassPtr(T)) {
        // Every registered Zig extension instance carries a unique per-type binding token
        // detached on teardown/reload, so a single binding lookup both validates type and
        // recovers `*Target` without a redundant ClassDB `objectCastTo` RTTI FFI call.
        return object.asInstance(Target);
    }

    const tag = classTag(Target);
    const result = raw.objectCastTo(object.ptr(), tag) orelse return null;
    return @ptrCast(@alignCast(result));
}

/// Looks up a live object by instance id and checks its type.
///
/// Returns null when the id is zero, the object has been freed, or the object is
/// not a `T`. Expects a pointer type like `downcast`; custom targets recover the
/// registered extension instance. Queued-for-deletion nodes are still alive and
/// are returned.
pub inline fn instanceFromId(comptime T: type, id: u64) ?*std.meta.Child(T) {
    if (id == 0) return null;
    const ptr = raw.objectGetInstanceFromId(id) orelse return null;
    const object: *Object = @ptrCast(ptr);
    return downcast(T, object);
}

fn directBaseOf(comptime T: type) ?type {
    return switch (@typeInfo(T)) {
        .@"opaque" => if (@hasDecl(T, "Base") and T.Base != void) T.Base else null,
        .@"struct" => if (@hasField(T, "base")) blk: {
            const B = @FieldType(T, "base");
            if (@typeInfo(B) == .pointer and @typeInfo(B).pointer.size == .one) {
                break :blk @typeInfo(B).pointer.child;
            }
            break :blk null;
        } else null,
        else => null,
    };
}

fn inheritsClass(comptime Base: type, comptime T: type) bool {
    comptime var Cur = T;
    inline while (true) {
        if (Cur == Base) return true;
        Cur = directBaseOf(Cur) orelse return false;
    }
}

/// Extracts the Godot `Node` or `Resource` subclass carried by `ValueType`
/// (`*T`, `*const T`, `?*T`, `?*const T`, `gdzig.Ref(T)`, `*Ref(T)`, or `*const Ref(T)`).
pub fn DuplicateTargetOf(comptime ValueType: type) type {
    const Unwrapped = switch (@typeInfo(ValueType)) {
        .optional => |opt| opt.child,
        else => ValueType,
    };
    const Candidate = if (gdzig.owned.isRef(Unwrapped))
        Unwrapped.Target
    else switch (@typeInfo(Unwrapped)) {
        .pointer => |ptr| blk: {
            if (ptr.size != .one) {
                @compileError("duplicateTyped expects a single-item Node/Resource pointer or Ref(T), found '" ++ @typeName(ValueType) ++ "'");
            }
            if (gdzig.owned.isRef(ptr.child)) break :blk ptr.child.Target;
            break :blk ptr.child;
        },
        else => @compileError("duplicateTyped expects a Node/Resource pointer or Ref(T), found '" ++ @typeName(ValueType) ++ "'"),
    };
    if (!inheritsClass(Node, Candidate) and !inheritsClass(Resource, Candidate)) {
        @compileError("duplicateTyped requires a Godot Node or Resource subclass, found '" ++ @typeName(Candidate) ++ "'");
    }
    return Candidate;
}

/// Options struct corresponding to `ValueType`: `Resource.DuplicateOptions` for
/// resources and `Node.DuplicateOptions` for nodes.
pub fn DuplicateOptionsOf(comptime ValueType: type) type {
    const Source = DuplicateTargetOf(ValueType);
    return if (inheritsClass(Resource, Source)) Resource.DuplicateOptions else Node.DuplicateOptions;
}

/// Typed return wrapper for duplicating into `Target`:
/// - `Resource` subclasses supporting `gdzig.Ref(Target)` return `?gdzig.Ref(Target)` (RAII, zero-leak).
/// - Custom `Resource` subclasses without direct `reference`/`unreference` methods return `?*Target`.
/// - `Node` subclasses return `?*Target`.
pub fn DuplicateReturnOf(comptime Target: type) type {
    if (!inheritsClass(Node, Target) and !inheritsClass(Resource, Target)) {
        @compileError("duplicateAs target must be a Godot Node or Resource class type (not a pointer), found '" ++ @typeName(Target) ++ "'");
    }
    if (inheritsClass(Resource, Target)) {
        return if (gdzig.owned.isRefCounted(Target)) ?gdzig.Ref(Target) else ?*Target;
    }
    return ?*Target;
}

fn unwrapDuplicateSource(value: anytype) ?*DuplicateTargetOf(@TypeOf(value)) {
    const ValueType = @TypeOf(value);
    const non_opt = switch (@typeInfo(ValueType)) {
        .optional => value orelse return null,
        else => value,
    };
    const NonOptType = @TypeOf(non_opt);
    if (comptime gdzig.owned.isRef(NonOptType)) {
        return non_opt.getOptional();
    }
    if (comptime @typeInfo(NonOptType) == .pointer and gdzig.owned.isRef(@typeInfo(NonOptType).pointer.child)) {
        return non_opt.getOptional();
    }
    return @constCast(non_opt);
}

fn releaseDuplicatedResource(res: *Resource) void {
    // Drop through a Variant so custom Zig Resource subclasses run their full
    // Godot destructor path (`free_instance_func`) instead of being skipped by
    // `Object.destroy`'s user-destroy guard.
    const owner = gdzig.builtin.Variant.init(*Resource, res);
    _ = res.unreference();
    owner.deinit();
}

fn finalizeDuplicatedResource(comptime Target: type, raw_dup: *Resource) DuplicateReturnOf(Target) {
    if (comptime Target == Resource) {
        return gdzig.Ref(Resource).adopt(raw_dup);
    }
    const typed = downcast(*Target, raw_dup) orelse {
        releaseDuplicatedResource(raw_dup);
        return null;
    };
    if (comptime gdzig.owned.isRefCounted(Target)) {
        return gdzig.Ref(Target).adopt(typed);
    }
    return typed;
}

/// Duplicates a `Node` or `Resource` (engine or custom Zig subclass) and safely
/// casts the clone to `Target`.
///
/// - For `Resource` subclasses supporting `Ref(Target)`, returns `?gdzig.Ref(Target)`
///   owning the duplicate's reference.
/// - For `Node` subclasses (or custom `Resource` subclasses without `reference`/`unreference`),
///   returns `?*Target`.
/// - Returns `null` without leaking if the source is null, duplication fails, or
///   the runtime class is not a `Target`.
pub fn duplicateAs(
    comptime Target: type,
    value: anytype,
    opt: DuplicateOptionsOf(@TypeOf(value)),
) DuplicateReturnOf(Target) {
    const Source = DuplicateTargetOf(@TypeOf(value));
    comptime {
        if (!inheritsClass(Node, Target) and !inheritsClass(Resource, Target)) {
            @compileError("duplicateAs expects a Node/Resource class type (e.g. StyleBoxFlat or Node3d), not '" ++ @typeName(Target) ++ "'");
        }
        if (inheritsClass(Resource, Source) != inheritsClass(Resource, Target)) {
            @compileError("duplicateAs cannot duplicate '" ++ @typeName(Source) ++ "' as unrelated type '" ++ @typeName(Target) ++ "'");
        }
        if (!inheritsClass(Source, Target) and !inheritsClass(Target, Source)) {
            @compileError("duplicateAs target '" ++ @typeName(Target) ++ "' is not related to source '" ++ @typeName(Source) ++ "'");
        }
    }

    const src = unwrapDuplicateSource(value) orelse return null;
    if (comptime inheritsClass(Resource, Source)) {
        const raw_dup = Resource.upcast(src).duplicate(opt) orelse return null;
        return finalizeDuplicatedResource(Target, raw_dup);
    }

    const raw_node = Node.upcast(src).duplicate(opt) orelse return null;
    if (comptime Target == Node) return raw_node;
    return downcast(*Target, raw_node) orelse {
        // Destroy via raw GDExtension destroy so custom Zig Node subclasses run
        // their `free_instance_func` / `destroy` callback cleanly with zero leak.
        raw.objectDestroy(raw_node.ptr());
        return null;
    };
}

/// Duplicates a `Node` or `Resource` (including `gdzig.Ref(T)` and optional pointers)
/// while preserving its static Zig type.
pub fn duplicateTyped(
    value: anytype,
    opt: DuplicateOptionsOf(@TypeOf(value)),
) DuplicateReturnOf(DuplicateTargetOf(@TypeOf(value))) {
    return duplicateAs(DuplicateTargetOf(@TypeOf(value)), value, opt);
}

/// Deep-duplicates a `Resource` via `Resource.duplicateDeep` (Godot 4.5+) and
/// safely casts the clone to `Target` with zero refcount leaks on failure.
pub fn duplicateDeepAs(
    comptime Target: type,
    value: anytype,
    opt: Resource.DuplicateDeepOptions,
) DuplicateReturnOf(Target) {
    const Source = DuplicateTargetOf(@TypeOf(value));
    comptime {
        if (!inheritsClass(Resource, Source) or !inheritsClass(Resource, Target)) {
            @compileError("duplicateDeepAs requires Godot Resource subclasses, found source '" ++ @typeName(Source) ++ "' and target '" ++ @typeName(Target) ++ "'");
        }
        if (!inheritsClass(Source, Target) and !inheritsClass(Target, Source)) {
            @compileError("duplicateDeepAs target '" ++ @typeName(Target) ++ "' is not related to source '" ++ @typeName(Source) ++ "'");
        }
    }

    const src = unwrapDuplicateSource(value) orelse return null;
    const raw_dup = Resource.upcast(src).duplicateDeep(opt) orelse return null;
    return finalizeDuplicatedResource(Target, raw_dup);
}

/// Deep-duplicates a `Resource` (or `gdzig.Ref(T)`) via `Resource.duplicateDeep`
/// while preserving its static Zig type.
pub fn duplicateDeepTyped(
    value: anytype,
    opt: Resource.DuplicateDeepOptions,
) DuplicateReturnOf(DuplicateTargetOf(@TypeOf(value))) {
    return duplicateDeepAs(DuplicateTargetOf(@TypeOf(value)), value, opt);
}

test "duplicateTyped compile-time target type, options, and return wrapper inference" {
    const CustomNode = struct {
        base: *Node,
    };
    const CustomRes = struct {
        base: *Resource,
    };

    try std.testing.expectEqual(Node, DuplicateTargetOf(*Node));
    try std.testing.expectEqual(Node, DuplicateTargetOf(*const Node));
    try std.testing.expectEqual(Node, DuplicateTargetOf(?*Node));
    try std.testing.expectEqual(Node3d, DuplicateTargetOf(*Node3d));
    try std.testing.expectEqual(CustomNode, DuplicateTargetOf(*CustomNode));

    try std.testing.expectEqual(Resource, DuplicateTargetOf(*Resource));
    try std.testing.expectEqual(StyleBoxFlat, DuplicateTargetOf(*const StyleBoxFlat));
    try std.testing.expectEqual(StyleBoxFlat, DuplicateTargetOf(?*StyleBoxFlat));
    try std.testing.expectEqual(StyleBoxFlat, DuplicateTargetOf(gdzig.Ref(StyleBoxFlat)));
    try std.testing.expectEqual(StyleBoxFlat, DuplicateTargetOf(*const gdzig.Ref(StyleBoxFlat)));
    try std.testing.expectEqual(CustomRes, DuplicateTargetOf(*CustomRes));

    try std.testing.expectEqual(Node.DuplicateOptions, DuplicateOptionsOf(*Node3d));
    try std.testing.expectEqual(Node.DuplicateOptions, DuplicateOptionsOf(*CustomNode));
    try std.testing.expectEqual(Resource.DuplicateOptions, DuplicateOptionsOf(*StyleBoxFlat));
    try std.testing.expectEqual(Resource.DuplicateOptions, DuplicateOptionsOf(gdzig.Ref(StyleBoxFlat)));
    try std.testing.expectEqual(Resource.DuplicateOptions, DuplicateOptionsOf(*CustomRes));

    try std.testing.expectEqual(?*Node3d, DuplicateReturnOf(Node3d));
    try std.testing.expectEqual(?*CustomNode, DuplicateReturnOf(CustomNode));
    try std.testing.expectEqual(?gdzig.Ref(Resource), DuplicateReturnOf(Resource));
    try std.testing.expectEqual(?gdzig.Ref(StyleBoxFlat), DuplicateReturnOf(StyleBoxFlat));
    try std.testing.expectEqual(?*CustomRes, DuplicateReturnOf(CustomRes));
}


const std = @import("std");

const gdzig = @import("gdzig");
const raw = &gdzig.raw;
const StringName = gdzig.builtin.StringName;

// @mixin stop

const Node = gdzig.class.Node;
const Node3d = gdzig.class.Node3d;
const Object = gdzig.class.Object;
const RefCounted = gdzig.class.RefCounted;
const Resource = gdzig.class.Resource;
const StyleBoxFlat = gdzig.class.StyleBoxFlat;
