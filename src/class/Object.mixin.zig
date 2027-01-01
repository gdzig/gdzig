// @mixin start

/// Exact Godot ClassDB API name for this engine class (for example `"GPUParticles3D"` for `GpuParticles3d`).
pub const api_name: [:0]const u8 = self_name;

/// Immediately destroys the object. Prefer `queueFree` in most situations.
pub fn destroy(self: *Self) void {
    var guard = hot_reload.DestroyGuard.beginUserDestroy(Object.upcast(self)) orelse return;
    defer guard.end();
    raw.objectDestroy(self.ptr());
}

/// Returns whether this object inherits the named engine class.
/// Singleton classes accept only the class name, matching their other methods.
pub const isClass = if (singleton.owner(Self) != null) isClassForSingleton else isClassRaw;

fn isClassForSingleton(p_class: StringName) bool {
    const Singleton = comptime singleton.owner(Self).?;
    if (comptime Singleton == Self) {
        // Use the API's exact name, not a lossy conversion from the Zig type
        // name (for example, Os must resolve the engine singleton named OS).
        if (Singleton.instance == null) {
            Singleton.instance = @ptrCast(raw.globalGetSingleton(@ptrCast(&StringName.fromComptimeLatin1(self_name))).?);
        }
        return isClassRaw(p_class);
    } else {
        // The owning class initializes its storage with its own exact API name.
        return Singleton.isClass(p_class);
    }
}

// The generated Raw delegate owns version selection for both calling shapes.
const isClass_4_6 = if (singleton.owner(Self) != null)
    isClassLegacySingleton
else
    isClassLegacyInstance;

fn isClassLegacyInstance(self: *const Self, p_class: StringName) bool {
    var name: gdzig.builtin.String = .fromStringName(p_class);
    defer name.deinit();
    return Self.isClass_4_6_legacy(Object.upcast(@constCast(self)), name);
}

fn isClassLegacySingleton(p_class: StringName) bool {
    var name: gdzig.builtin.String = .fromStringName(p_class);
    defer name.deinit();
    return Self.isClass_4_6_legacy(name);
}

/// Upcasts a child type to this type.
pub fn upcast(value: anytype) *Self {
    return class.upcast(*Self, value);
}

/// Downcasts a parent type to this type.
///
/// This operation will fail at compile time if Self does not inherit from `@TypeOf(value)`. However,
/// since there is no guarantee that `value` is this type at runtime, this function has a runtime cost
/// and may return `null`.
/// Null optional sources also return null.
pub fn downcast(value: anytype) ?*Self {
    const T = comptime sw: switch (@typeInfo(@TypeOf(value))) {
        .optional => |info| continue :sw @typeInfo(info.child),
        .pointer => |info| break :sw info.child,
        else => @compileError("downcasted value should be a pointer, found '" ++ @typeName(@TypeOf(value)) ++ "'"),
    };
    comptime class.assertIsA(T, Self);
    const source = if (comptime @typeInfo(@TypeOf(value)) == .optional)
        value orelse return null
    else
        value;
    if (comptime T == Self) return source;
    const source_object: *Object = .upcast(source);
    const tag = class.classTagByApiName(Self, self_name);
    const result = raw.objectCastTo(source_object.ptr(), tag) orelse return null;
    if (comptime class.isOpaqueClass(Self)) {
        return @ptrCast(@alignCast(result));
    } else {
        const cast_object: *Object = @ptrCast(@alignCast(result));
        return cast_object.asInstance(Self);
    }
}

/// Returns an opaque pointer to the object.
pub fn ptr(self: *Self) *anyopaque {
    return @ptrCast(self);
}

/// Returns a constant opaque pointer to the object.
pub fn constPtr(self: *const Self) *const anyopaque {
    return @ptrCast(self);
}

/// Bind an instance of an extension class to this engine class.
pub fn setInstance(self: *Self, comptime T: type, instance_: *T) void {
    comptime std.debug.assert(class.isA(Self, T));
    comptime std.debug.assert(class.isStructClass(T));

    const class_name: StringName = gdzig.extension.className(T);

    raw.objectSetInstance(@ptrCast(self), @ptrCast(&class_name), @ptrCast(instance_));
    self.setInstanceBindingOnly(T, instance_);
    gdzig.extension.onInstanceBound(T);
}

/// Attaches the per-type instance binding without calling `object_set_instance`.
///
/// Used by hot-reload `recreate_instance_func`, where Godot assigns the
/// extension instance pointer directly from the callback return value.
///
/// Godot's `object_set_instance_binding` only populates slot 0 when the object
/// has no existing binding array. If a previous binding was freed or another
/// extension already attached a binding, fall back to `object_get_instance_binding`
/// with a thread-local handoff into `create_callback`, which always appends a
/// new binding entry.
pub fn setInstanceBindingOnly(self: *Self, comptime T: type, instance_: *T) void {
    comptime std.debug.assert(class.isA(Self, T));
    comptime std.debug.assert(class.isStructClass(T));

    const token = comptime instance_binding.typeToken(T);
    const Binding = struct {
        threadlocal var pending: ?*anyopaque = null;

        const callbacks = c.GDExtensionInstanceBindingCallbacks{
            .create_callback = create_callback,
            .free_callback = free_callback,
            .reference_callback = reference_callback,
        };

        fn create_callback(_: ?*anyopaque, _: ?*anyopaque) callconv(.c) ?*anyopaque {
            const value = pending;
            pending = null;
            return value;
        }

        fn free_callback(_: ?*anyopaque, _: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {}

        fn reference_callback(_: ?*anyopaque, _: ?*anyopaque, _: c.GDExtensionBool) callconv(.c) c.GDExtensionBool {
            return 1;
        }
    };

    raw.objectSetInstanceBinding(@ptrCast(self), token, @ptrCast(instance_), &Binding.callbacks);
    if (raw.objectGetInstanceBinding(@ptrCast(self), token, null) == null) {
        Binding.pending = @ptrCast(instance_);
        defer Binding.pending = null;
        _ = raw.objectGetInstanceBinding(@ptrCast(self), token, &Binding.callbacks);
    }
}

/// Returns the registered instance of extension class T, or null if no binding exists.
pub inline fn asInstance(self: *Self, comptime T: type) ?*T {
    comptime std.debug.assert(class.isA(Self, T));
    comptime std.debug.assert(class.isStructClass(T));

    const token = comptime instance_binding.typeToken(T);

    const ptr_ = raw.objectGetInstanceBinding(@ptrCast(self), token, null) orelse return null;

    return @ptrCast(@alignCast(ptr_));
}

/// Connects a signal to a callable.
pub fn connect(self: *Self, comptime S: type, callable: Callable) ConnectError!void {
    const signal_name: StringName = .fromSignal(S);
    const result = self.connectRaw(signal_name, callable, .{});
    if (result != .ok) return ConnectError.AlreadyConnected;
}

/// Disconnects a signal from a callable.
pub fn disconnect(self: *Self, comptime S: type, callable: Callable) void {
    const signal_name: StringName = .fromSignal(S);
    self.disconnectRaw(signal_name, callable);
}

/// Emits a signal. Guarantees no allocations when calling across the FFI. Passing a `Packed*Array` or tagged `union` is a compile error; use `emitAlloc` instead.
pub fn emit(self: *Self, comptime SignalType: type, signal: AssertNonAllocating(SignalType)) EmitError!void {
    const signal_name: StringName = .fromSignal(SignalType);
    const fields = meta.structFields(SignalType);
    var args: [fields.len]Variant = undefined;
    inline for (fields, 0..) |field, i| {
        args[i] = wrapSignalField(field.type, &@field(signal, field.name));
    }
    // Wrapped Variants borrow from `signal` for the duration of `emitImpl` —
    // zero FFI constructors/destructors and no Variant heap or refcount leaks.
    return emitImpl(self, signal_name, args);
}

/// Emits a signal, allowing types that require Variant heap allocation (`Packed*Array`, tagged `union`).
pub fn emitAlloc(self: *Self, comptime SignalType: type, signal: SignalType) EmitError!void {
    const signal_name: StringName = .fromSignal(SignalType);
    const fields = meta.structFields(SignalType);
    var args: [fields.len]Variant = undefined;
    inline for (fields, 0..) |field, i| {
        if (comptime allocatesAsVariant(field.type)) {
            args[i] = Variant.init(field.type, @field(signal, field.name));
        } else {
            args[i] = wrapSignalField(field.type, &@field(signal, field.name));
        }
    }
    defer inline for (&args, fields) |*arg, field| {
        if (comptime allocatesAsVariant(field.type)) arg.deinit();
    };
    return emitImpl(self, signal_name, args);
}

inline fn wrapSignalField(comptime T: type, field_ptr: *const T) Variant {
    if (comptime @typeInfo(T) == .pointer and !class.isClassPtr(T)) {
        return Variant.wrap(std.meta.Child(T), field_ptr.*);
    }
    return Variant.wrap(T, field_ptr);
}

inline fn emitImpl(self: *Self, signal_name: StringName, args: anytype) EmitError!void {
    switch (self.emitRaw(signal_name, args)) {
        .ok => {},
        .err_unavailable => {
            // Godot does not distinguish between "not a signal I handle" and "no one is listening to this signal"
            if (self.hasSignal(signal_name)) return;
            return EmitError.InvalidSignal;
        },
        .err_cant_acquire_resource => return EmitError.SignalsBlocked,
        .err_method_not_found => return EmitError.MethodNotFound,
        else => unreachable,
    }
}

/// Returns Signal if no fields allocate, otherwise generates a compile error.
fn AssertNonAllocating(comptime SignalType: type) type {
    const fields = meta.structFields(SignalType);
    inline for (fields) |field| {
        if (allocatesAsVariant(field.type)) {
            @compileError("Signal field '" ++ field.name ++ "' has type " ++ @typeName(field.type) ++
                " which allocates when wrapped in Variant. Use emitAlloc instead.");
        }
    }
    return SignalType;
}

const allocatesAsVariant = Variant.Tag.allocatesForType;

const ConnectError = gdzig.ConnectError;
const EmitError = gdzig.EmitError;
const class = gdzig.class;

const hot_reload = gdzig.extension.hot_reload;
const meta = @import("../meta.zig");

const singleton = @import("../compat/singleton.zig");
const instance_binding = @import("instance_binding.zig");

// @mixin stop

const Self = gdzig.class.Object;
const self_name = "Object";

const std = @import("std");

const c = @import("gdextension");

const gdzig = @import("gdzig");
const raw = &gdzig.raw;
const Callable = gdzig.builtin.Callable;
const Object = gdzig.class.Object;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;
