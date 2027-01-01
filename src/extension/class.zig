/// Per-type ClassDB registration data.
///
/// `Object.setInstance` and `class.downcast` only receive a type, so they
/// cannot look up the Registry entry that owns the registration. Store the
/// resolved name next to the type instead. One name applies per Zig type,
/// matching the one-token-per-type instance binding.
const TypeRegistration = struct {
    class_name: StringName = .empty,
    registered: bool = false,
};

/// Returns the mutable registration data for `T`.
fn registration(comptime T: type) *TypeRegistration {
    return &struct {
        var value: TypeRegistration = .{};
        comptime {
            _ = T;
        }
    }.value;
}

/// Returns the ClassDB name for `T`.
///
/// Falls back to the name derived from the Zig type when `T` was not created
/// through a Registry.
pub fn className(comptime T: type) StringName {
    const reg = registration(T);
    if (reg.registered) return reg.class_name;
    return .fromType(T);
}

/// Sets the ClassDB name for `T`. Called by the Registry before registration.
pub fn setClassName(comptime T: type, name: StringName) void {
    const reg = registration(T);
    reg.class_name = name;
    reg.registered = true;
}

pub fn registerClass(comptime T: type, info: ClassInfo4(ClassUserdataOf(T))) void {
    const class_name: StringName = className(T);
    const base_name: StringName = className(class.BaseOf(T));
    const callbacks = comptime makeClassCallbacks(T);
    const Userdata = ClassUserdataOf(T);

    if (gdzig.apiAvailability(.@"4.7") != .unavailable) {
        classdb.registerClass6(T, Userdata, void, &class_name, &base_name, if (Userdata != void) .{
            .userdata = info.userdata,
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
            .is_exposed = info.is_exposed,
            .is_runtime = info.is_runtime,
            .icon_path = info.icon_path,
        } else .{
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
            .is_exposed = info.is_exposed,
            .is_runtime = info.is_runtime,
            .icon_path = info.icon_path,
        }, callbacks.v6);
    } else if (gdzig.apiAvailability(.@"4.4") != .unavailable) {
        classdb.registerClass4(T, Userdata, void, &class_name, &base_name, if (Userdata != void) .{
            .userdata = info.userdata,
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
            .is_exposed = info.is_exposed,
            .is_runtime = info.is_runtime,
            .icon_path = info.icon_path,
        } else .{
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
            .is_exposed = info.is_exposed,
            .is_runtime = info.is_runtime,
            .icon_path = info.icon_path,
        }, callbacks.v4);
    } else if (gdzig.apiAvailability(.@"4.3") != .unavailable) {
        classdb.registerClass3(T, Userdata, void, &class_name, &base_name, if (Userdata != void) .{
            .userdata = info.userdata,
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
            .is_exposed = info.is_exposed,
            .is_runtime = info.is_runtime,
        } else .{
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
            .is_exposed = info.is_exposed,
            .is_runtime = info.is_runtime,
        }, callbacks.v3);
    } else if (gdzig.apiAvailability(.@"4.2") != .unavailable) {
        classdb.registerClass2(T, Userdata, void, &class_name, &base_name, if (Userdata != void) .{
            .userdata = info.userdata,
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
            .is_exposed = info.is_exposed,
        } else .{
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
            .is_exposed = info.is_exposed,
        }, callbacks.v2);
    } else if (gdzig.apiAvailability(.@"4.1") != .unavailable) {
        classdb.registerClass1(T, Userdata, &class_name, &base_name, if (Userdata != void) .{
            .userdata = info.userdata,
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
        } else .{
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
        }, callbacks.v1);
    } else {
        @panic("Unsupported Godot version");
    }
}

/// Extracts the `ClassUserdata` type from a type `T` by inspecting its `create` function.
pub fn ClassUserdataOf(comptime T: type) type {
    if (!@hasDecl(T, "create")) {
        @compileError("Type '" ++ @typeName(T) ++ "' must have a 'create' function");
    }
    const params = @typeInfo(@TypeOf(T.create)).@"fn".param_types;
    return switch (params.len) {
        0 => void,
        1 => params[0].?,
        inline else => @compileError("Type '" ++ @typeName(T) ++ "'.create must take zero or one parameters"),
    };
}

/// This instance binding is only used in Godot 4.1 through 4.3; versions 4.4+
/// properly store and pass around the list lengths. Godot owns each binding and
/// releases it through `free_callback`, which can happen after a reload.
pub const PropertyListInstanceBinding = struct {
    len: usize = 0,

    pub const callbacks: c.GDExtensionInstanceBindingCallbacks = .{
        .create_callback = &create,
        .free_callback = &free,
    };

    fn create(_: ?*anyopaque, _: ?*anyopaque) callconv(.c) ?*anyopaque {
        const binding = engine_allocator.create(PropertyListInstanceBinding) catch return null;
        binding.* = .{};
        return @ptrCast(binding);
    }

    fn free(_: ?*anyopaque, _: ?*anyopaque, binding: ?*anyopaque) callconv(.c) void {
        const self: *PropertyListInstanceBinding = @ptrCast(@alignCast(binding orelse return));
        engine_allocator.destroy(self);
    }
};

/// Tracks destruction state to prevent double-free.
///
/// Godot owns each binding and releases it through `free_callback`, which can
/// happen after a reload.
pub const DestroyInstanceBinding = struct {
    user_destroying: bool = false,
    engine_destroying: bool = false,

    pub const callbacks: c.GDExtensionInstanceBindingCallbacks = .{
        .create_callback = &create,
        .free_callback = &free,
    };

    fn create(_: ?*anyopaque, _: ?*anyopaque) callconv(.c) ?*anyopaque {
        const binding = engine_allocator.create(DestroyInstanceBinding) catch return null;
        binding.* = .{};
        return @ptrCast(binding);
    }

    fn free(_: ?*anyopaque, _: ?*anyopaque, binding: ?*anyopaque) callconv(.c) void {
        const self: *DestroyInstanceBinding = @ptrCast(@alignCast(binding orelse return));
        engine_allocator.destroy(self);
    }

    pub fn get(obj: *Object) ?*DestroyInstanceBinding {
        const raw_ptr = gdzig.raw.objectGetInstanceBinding(obj, @ptrCast(@constCast(&callbacks)), &callbacks);
        return @ptrCast(@alignCast(raw_ptr));
    }

    /// Frees the binding of `obj` now. Before Godot 4.6 it stays until `obj` is freed.
    fn release(obj: *Object) void {
        const free_binding = gdzig.raw.objectFreeInstanceBinding orelse return;
        free_binding(obj, @ptrCast(@constCast(&callbacks)));
    }
};

fn makeClassCallbacks(comptime T: type) struct {
    v1: classdb.ClassCallbacks1(T, ClassUserdataOf(T)),
    v2: classdb.ClassCallbacks2(T, ClassUserdataOf(T), void),
    v3: classdb.ClassCallbacks3(T, ClassUserdataOf(T), void),
    v4: classdb.ClassCallbacks4(T, ClassUserdataOf(T), void),
    v6: classdb.ClassCallbacks6(T, ClassUserdataOf(T), void),
} {
    comptime {
        if (!@hasDecl(T, "create")) {
            @compileError("Type '" ++ @typeName(T) ++ "' must have a 'create' function");
        }
        if (!@hasDecl(T, "destroy")) {
            @compileError("Type '" ++ @typeName(T) ++ "' must have a 'destroy' function");
        }
    }

    const Userdata = ClassUserdataOf(T);

    const Callbacks = struct {
        /// Wraps `create` to bind the instance.
        ///
        /// @since 4.1
        /// @until 4.4
        fn create1(userdata: Userdata) anyerror!*T {
            return create2Impl(userdata, false);
        }

        /// Wraps `create` to bind the instance (no userdata version).
        ///
        /// @since 4.1
        /// @until 4.4
        fn create1NoUserdata() anyerror!*T {
            return create2Impl({}, false);
        }

        /// Wraps `create` to bind the instance and send the POSTINITIALIZE notification.
        ///
        /// @since 4.4
        fn create2(userdata: Userdata, notify: bool) anyerror!*T {
            return create2Impl(userdata, notify);
        }

        /// Wraps `create` to bind the instance and send the POSTINITIALIZE notification (no userdata version).
        ///
        /// @since 4.4
        fn create2NoUserdata(notify: bool) anyerror!*T {
            return create2Impl({}, notify);
        }

        fn create2Impl(userdata: Userdata, notify: bool) anyerror!*T {
            const self = if (Userdata == void)
                try T.create()
            else
                try T.create(userdata);

            const obj = Object.upcast(self);

            if (notify) {
                obj.notification(Object.NOTIFICATION_POSTINITIALIZE, .{
                    .reversed = false,
                });
            }

            return self;
        }

        /// Wraps `destroy` to set `base` to `undefined`.
        ///
        /// Godot's ownership rules of the base object are broken; they expect you
        /// to create the Base type `create()`, but not to destroy it in `destroy()`.
        ///
        /// Setting it to `undefined` will make it extremely obvious to the user that
        /// they made a mistake in Debug/ReleaseSafe builds.
        ///
        /// @since 4.1
        fn destroy(self: *T, userdata: Userdata) void {
            destroyImpl(self, userdata);
        }

        /// Wraps `destroy` (no userdata version).
        ///
        /// @since 4.1
        fn destroyNoUserdata(self: *T) void {
            destroyImpl(self, {});
        }

        fn destroyImpl(self: *T, userdata: Userdata) void {
            const obj = Object.upcast(self);
            if (DestroyInstanceBinding.get(obj)) |destroy_meta| {
                if (destroy_meta.user_destroying) return;
                destroy_meta.engine_destroying = true;
            }

            // A reload destroys the instance but keeps the Godot object. Its binding
            // must not carry the flag or the callback into the next load.
            defer DestroyInstanceBinding.release(obj);

            if (Userdata == void) {
                T.destroy(self);
            } else {
                T.destroy(self, userdata);
            }
        }

        /// Wraps `_notification` to best-effort synthesize a "reversed" parameter.
        ///
        /// @since 4.1
        /// @until 4.2
        fn notification1(instance: *T, what: i32) void {
            // This is a best-effort synthesization of "reversed" for Godot v4.1 and v4.2;
            // it does not cover the unlikely edge case where users are sending notifications
            // that are reversed unexpectedly.
            const reversed = switch (what) {
                gdzig.class.Object.NOTIFICATION_PREDELETE,
                gdzig.class.Node.NOTIFICATION_EXIT_TREE,
                gdzig.class.CanvasItem.NOTIFICATION_EXIT_CANVAS,
                gdzig.class.Node3d.NOTIFICATION_EXIT_WORLD,
                gdzig.class.Control.NOTIFICATION_FOCUS_EXIT,
                => true,
                else => false,
            };
            T._notification(instance, what, reversed);
        }

        fn getVirtual(userdata: Userdata, name: *const StringName) ?*const classdb.CallVirtual(T) {
            _ = userdata;
            return getVirtualImpl(name);
        }

        fn getVirtualNoUserdata(name: *const StringName) ?*const classdb.CallVirtual(T) {
            return getVirtualImpl(name);
        }

        fn getVirtualImpl(name: *const StringName) ?*const classdb.CallVirtual(T) {
            const UserVTable = comptime UserClassVTable(T);
            var buf: [256]u8 = undefined;
            const name_str = String.fromStringName(name.*).toLatin1Buf(buf[0..]);
            const result = UserVTable.get(name_str);
            return @ptrCast(result);
        }

        fn getVirtual2(userdata: Userdata, name: *const StringName, hash: u32) ?*const classdb.CallVirtual(T) {
            _ = hash;
            _ = userdata;
            return getVirtualImpl(name);
        }

        fn getVirtual2NoUserdata(name: *const StringName, hash: u32) ?*const classdb.CallVirtual(T) {
            _ = hash;
            return getVirtualImpl(name);
        }

        /// Wraps `_getPropertyList` to store the returned list length in a `PropertyListMeta` instance binding.
        ///
        /// @since 4.1
        /// @until 4.3
        fn getPropertyList1(self: *T) std.mem.Allocator.Error![]const classdb.PropertyInfo {
            const list = try T._getPropertyList(self);
            errdefer destroyPropertyList1(self, list.ptr);

            const obj = Object.upcast(self);
            const raw_ptr = gdzig.raw.objectGetInstanceBinding(obj, @ptrCast(@constCast(&PropertyListInstanceBinding.callbacks)), &PropertyListInstanceBinding.callbacks);
            const ptr: *PropertyListInstanceBinding = @ptrCast(@alignCast(raw_ptr orelse return error.OutOfMemory));
            ptr.len = list.len;

            return list;
        }

        /// Wraps `_destroyPropertyList` to fetch the list length from a `PropertyListMeta` instance binding.
        ///
        /// @since 4.1
        /// @until 4.3
        fn destroyPropertyList1(self: *T, list: [*]const classdb.PropertyInfo) void {
            const obj = Object.upcast(self);
            const raw_ptr = gdzig.raw.objectGetInstanceBinding(obj, @ptrCast(@constCast(&PropertyListInstanceBinding.callbacks)), &PropertyListInstanceBinding.callbacks);
            const ptr: *PropertyListInstanceBinding = @ptrCast(@alignCast(raw_ptr orelse @panic("Failed to get property list metadata")));
            T._destroyPropertyList(self, list[0..ptr.len]);
        }
    };

    return .{
        .v1 = .{
            .create = if (Userdata != void) Callbacks.create1 else Callbacks.create1NoUserdata,
            .destroy = if (Userdata != void) Callbacks.destroy else Callbacks.destroyNoUserdata,

            .get_virtual = if (Userdata != void) Callbacks.getVirtual else Callbacks.getVirtualNoUserdata,

            .set = if (@hasDecl(T, "_set")) T._set else null,
            .get = if (@hasDecl(T, "_get")) T._get else null,
            .get_property_list = if (@hasDecl(T, "_getPropertyList")) Callbacks.getPropertyList1 else null,
            .destroy_property_list = if (@hasDecl(T, "_destroyPropertyList")) Callbacks.destroyPropertyList1 else null,
            .property_can_revert = if (@hasDecl(T, "_propertyCanRevert")) T._propertyCanRevert else null,
            .property_get_revert = if (@hasDecl(T, "_propertyGetRevert")) T._propertyGetRevert else null,
            .notification = if (@hasDecl(T, "_notification")) Callbacks.notification1 else null,
            .to_string = if (@hasDecl(T, "_toString")) T._toString else null,
            .reference = if (@hasDecl(T, "_reference")) T._reference else null,
            .unreference = if (@hasDecl(T, "_unreference")) T._unreference else null,
            .get_rid = if (@hasDecl(T, "_getRid")) T._getRid else null,
        },
        .v2 = .{
            .create = if (Userdata != void) Callbacks.create1 else Callbacks.create1NoUserdata,
            .destroy = if (Userdata != void) Callbacks.destroy else Callbacks.destroyNoUserdata,
            .recreate = if (@hasDecl(T, "recreate")) T.recreate else null,

            .get_virtual = if (Userdata != void) Callbacks.getVirtual else Callbacks.getVirtualNoUserdata,
            // .get_virtual_call_data - not yet supported
            // .call_virtual_with_data - not yet supported

            .set = if (@hasDecl(T, "_set")) T._set else null,
            .get = if (@hasDecl(T, "_get")) T._get else null,
            .get_property_list = if (@hasDecl(T, "_getPropertyList")) Callbacks.getPropertyList1 else null,
            .destroy_property_list = if (@hasDecl(T, "_destroyPropertyList")) Callbacks.destroyPropertyList1 else null,
            .property_can_revert = if (@hasDecl(T, "_propertyCanRevert")) T._propertyCanRevert else null,
            .property_get_revert = if (@hasDecl(T, "_propertyGetRevert")) T._propertyGetRevert else null,
            .validate_property = if (@hasDecl(T, "_validateProperty")) T._validateProperty else null,
            .notification = if (@hasDecl(T, "_notification")) T._notification else null,
            .to_string = if (@hasDecl(T, "_toString")) T._toString else null,
            .reference = if (@hasDecl(T, "_reference")) T._reference else null,
            .unreference = if (@hasDecl(T, "_unreference")) T._unreference else null,
            .get_rid = if (@hasDecl(T, "_getRid")) T._getRid else null,
        },
        .v3 = .{
            .create = if (Userdata != void) Callbacks.create1 else Callbacks.create1NoUserdata,
            .destroy = if (Userdata != void) Callbacks.destroy else Callbacks.destroyNoUserdata,
            .recreate = if (@hasDecl(T, "recreate")) T.recreate else null,

            .get_virtual = if (Userdata != void) Callbacks.getVirtual else Callbacks.getVirtualNoUserdata,
            // .get_virtual_call_data - not yet supported
            // .call_virtual_with_data - not yet supported

            .set = if (@hasDecl(T, "_set")) T._set else null,
            .get = if (@hasDecl(T, "_get")) T._get else null,
            .get_property_list = if (@hasDecl(T, "_getPropertyList")) T._getPropertyList else null,
            .destroy_property_list = if (@hasDecl(T, "_destroyPropertyList")) T._destroyPropertyList else null,
            .property_can_revert = if (@hasDecl(T, "_propertyCanRevert")) T._propertyCanRevert else null,
            .property_get_revert = if (@hasDecl(T, "_propertyGetRevert")) T._propertyGetRevert else null,
            .validate_property = if (@hasDecl(T, "_validateProperty")) T._validateProperty else null,
            .notification = if (@hasDecl(T, "_notification")) T._notification else null,
            .to_string = if (@hasDecl(T, "_toString")) T._toString else null,
            .reference = if (@hasDecl(T, "_reference")) T._reference else null,
            .unreference = if (@hasDecl(T, "_unreference")) T._unreference else null,
            .get_rid = if (@hasDecl(T, "_getRid")) T._getRid else null,
        },
        .v4 = .{
            .create = if (Userdata != void) Callbacks.create2 else Callbacks.create2NoUserdata,
            .destroy = if (Userdata != void) Callbacks.destroy else Callbacks.destroyNoUserdata,
            .recreate = if (@hasDecl(T, "recreate")) T.recreate else null,

            .get_virtual = if (Userdata != void) Callbacks.getVirtual2 else Callbacks.getVirtual2NoUserdata,
            // .get_virtual_call_data - not yet supported
            // .call_virtual_with_data - not yet supported

            .set = if (@hasDecl(T, "_set")) T._set else null,
            .get = if (@hasDecl(T, "_get")) T._get else null,
            .get_property_list = if (@hasDecl(T, "_getPropertyList")) T._getPropertyList else null,
            .destroy_property_list = if (@hasDecl(T, "_destroyPropertyList")) T._destroyPropertyList else null,
            .property_can_revert = if (@hasDecl(T, "_propertyCanRevert")) T._propertyCanRevert else null,
            .property_get_revert = if (@hasDecl(T, "_propertyGetRevert")) T._propertyGetRevert else null,
            .validate_property = if (@hasDecl(T, "_validateProperty")) T._validateProperty else null,
            .notification = if (@hasDecl(T, "_notification")) T._notification else null,
            .to_string = if (@hasDecl(T, "_toString")) T._toString else null,
            .reference = if (@hasDecl(T, "_reference")) T._reference else null,
            .unreference = if (@hasDecl(T, "_unreference")) T._unreference else null,
        },
        .v6 = .{
            .create = if (Userdata != void) Callbacks.create2 else Callbacks.create2NoUserdata,
            .destroy = if (Userdata != void) Callbacks.destroy else Callbacks.destroyNoUserdata,
            .recreate = if (@hasDecl(T, "recreate")) T.recreate else null,

            .get_virtual = if (Userdata != void) Callbacks.getVirtual2 else Callbacks.getVirtual2NoUserdata,
            // .get_virtual_call_data - not yet supported
            // .call_virtual_with_data - not yet supported

            .set = if (@hasDecl(T, "_set")) T._set else null,
            .get = if (@hasDecl(T, "_get")) T._get else null,
            .get_property_list = if (@hasDecl(T, "_getPropertyList")) T._getPropertyList else null,
            .destroy_property_list = if (@hasDecl(T, "_destroyPropertyList")) T._destroyPropertyList else null,
            .property_can_revert = if (@hasDecl(T, "_propertyCanRevert")) T._propertyCanRevert else null,
            .property_get_revert = if (@hasDecl(T, "_propertyGetRevert")) T._propertyGetRevert else null,
            .validate_property = if (@hasDecl(T, "_validateProperty")) T._validateProperty else null,
            .notification = if (@hasDecl(T, "_notification")) T._notification else null,
            .to_string = if (@hasDecl(T, "_toString")) T._toString else null,
            .reference = if (@hasDecl(T, "_reference")) T._reference else null,
            .unreference = if (@hasDecl(T, "_unreference")) T._unreference else null,
        },
    };
}

fn virtualMethodNames(comptime T: type) []const []const u8 {
    const callbacks = [_][]const u8{
        "_destroyPropertyList",
        "_get",
        "_getPropertyList",
        "_getRid",
        "_notification",
        "_propertyCanRevert",
        "_propertyGetRevert",
        "_reference",
        "_set",
        "_toString",
        "_unreference",
        "_validateProperty",
    };

    const decls = std.meta.declarations(T);
    var names: [decls.len][]const u8 = undefined;
    var count: usize = 0;

    for (decls) |decl| {
        // Must start with _
        if (decl.len == 0 or decl[0] != '_') continue;

        // Must be a function
        const field = @field(T, decl);
        const field_type_info = @typeInfo(@TypeOf(field));
        if (field_type_info != .@"fn") continue;

        // Must have at least one parameter (self) to be a virtual method
        if (@typeInfo(@TypeOf(field)).@"fn".param_types.len == 0) continue;

        // Must not be a callback
        const is_callback = for (callbacks) |cb| {
            if (std.mem.eql(u8, decl, cb)) break true;
        } else false;
        if (is_callback) continue;

        names[count] = decl;
        count += 1;
    }

    return names[0..count];
}

/// Build a VTable for a user-defined class by chaining `.extend()` calls
/// from the nearest Godot (opaque) ancestor through each intermediate user
/// struct class. For example, given ClassC -> ClassB -> ClassA -> Object:
///
///   Object.VTable.extend(ClassA, ...).extend(ClassB, ...).extend(ClassC, ...)
///
/// This ensures that each level's virtual methods are accumulated and any
/// class can override methods defined by any ancestor.
fn UserClassVTable(comptime T: type) type {
    comptime {
        const ancestors = class.selfAndAncestorsOf(T);

        // Find the nearest opaque (Godot) ancestor — it has the root VTable.
        var godot_idx: usize = 0;
        for (ancestors, 0..) |Ancestor, i| {
            if (class.isOpaqueClass(Ancestor)) {
                godot_idx = i;
                break;
            }
        } else {
            @compileError("Type '" ++ @typeName(T) ++ "' has no Godot (opaque) class in its ancestry");
        }

        // Chain .extend() calls from the Godot class back down to T.
        // ancestors is [T, ..., GodotClass, ...] so we iterate from
        // godot_idx-1 down to 0 (inclusive).
        var Result = ancestors[godot_idx].VTable;
        var i: usize = godot_idx;
        while (i > 0) {
            i -= 1;
            Result = Result.extend(ancestors[i], virtualMethodNames(ancestors[i]));
        }
        return Result;
    }
}

const std = @import("std");
const Allocator = std.mem.Allocator;

const common = @import("common");

const c = @import("gdextension");

const gdzig = @import("gdzig");
const class = gdzig.class;
const classdb = gdzig.class.ClassDb;
const ClassInfo4 = gdzig.class.ClassDb.ClassInfo4;
const String = gdzig.builtin.String;
const StringName = gdzig.builtin.StringName;
const Object = gdzig.class.Object;
const engine_allocator = gdzig.engine_allocator;
