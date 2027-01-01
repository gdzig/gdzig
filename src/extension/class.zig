/// Per-type ClassDB registration data.
///
/// `Object.setInstance` and `class.downcast` only receive a type, so they
/// cannot look up the Registry entry that owns the registration. Store the
/// resolved name and active refcounted metadata next to the type instead.
/// One name applies per Zig type, matching the one-token-per-type instance binding.
const TypeRegistration = struct {
    class_name: StringName = .empty,
    registered: bool = false,
    active_meta: ?*anyopaque = null,
    class_tag: std.atomic.Value(?*anyopaque) = .init(null),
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
/// Uses the exact Godot API name for generated engine classes and falls back
/// to the name derived from the Zig type when `T` was not registered through a Registry.
pub inline fn className(comptime T: type) StringName {
    const reg = registration(T);
    if (reg.registered) return reg.class_name;
    if (comptime class.isOpaqueClass(T) and @hasDecl(T, "api_name")) {
        return .fromComptimeLatin1(T.api_name);
    }
    return .fromType(T);
}

/// Sets the ClassDB name for `T`. Called by the Registry before registration.
pub fn setClassName(comptime T: type, name: StringName) void {
    const reg = registration(T);
    reg.class_name = name;
    reg.registered = true;
    reg.class_tag.store(null, .release);
}

/// Clears cached ClassDB registration state for `T` on unregistration.
pub fn clearClassName(comptime T: type) void {
    const reg = registration(T);
    reg.class_name = .empty;
    reg.registered = false;
    reg.active_meta = null;
    reg.class_tag.store(null, .release);
}

/// Returns the cached ClassDB tag for custom extension class `T`, if populated.
/// Automatically cleared whenever `T` is registered or unregistered (hot-reload safe).
pub inline fn cachedClassTag(comptime T: type) ?*anyopaque {
    return registration(T).class_tag.load(.acquire);
}

/// Stores the resolved ClassDB tag for custom extension class `T` while registered.
pub fn storeClassTag(comptime T: type, tag: ?*anyopaque) void {
    const reg = registration(T);
    if (tag != null and reg.registered) {
        reg.class_tag.store(tag, .release);
    }
}

/// The value type stored inline inside `ClassMetadata` for `T`.
///
/// When `ClassUserdataOf(T)` is a pointer (for example `*Allocator`), storing
/// the pointee by value inside refcounted `ClassMetadata` eliminates any
/// pointer into `Registry.arena` after teardown (#257).
pub fn ClassUserdataValue(comptime T: type) type {
    const Userdata = ClassUserdataOf(T);
    return switch (@typeInfo(Userdata)) {
        .pointer => |p| p.child,
        else => Userdata,
    };
}

/// Refcounted metadata type backing ClassDB `class_userdata` for `T`.
pub fn MetaOf(comptime T: type) type {
    return hot_reload.ClassMetadata(ClassUserdataValue(T));
}

fn userdataArg(comptime T: type, meta: *MetaOf(T)) ClassUserdataOf(T) {
    const Userdata = ClassUserdataOf(T);
    return switch (@typeInfo(Userdata)) {
        .pointer => &meta.userdata,
        else => meta.userdata,
    };
}

/// Retains one instance reference on the active `ClassMetadata` for `T` when
/// `Object.setInstance` binds an instance.
pub fn onInstanceBound(comptime T: type) void {
    if (comptime !@hasDecl(T, "create")) return;
    const reg = registration(T);
    if (reg.active_meta) |raw_meta| {
        const meta: *MetaOf(T) = @ptrCast(@alignCast(raw_meta));
        meta.retainInstance();
    }
}

/// Registers `T` in Godot's ClassDB using refcounted `ClassMetadata` allocated
/// on `allocator` (independent of `Registry.arena`).
pub fn registerClass(
    comptime T: type,
    allocator: Allocator,
    info: ClassInfo4(ClassUserdataValue(T)),
) *MetaOf(T) {
    const class_name: StringName = className(T);
    const base_name: StringName = className(class.BaseOf(T));
    const callbacks = comptime makeClassCallbacks(T);
    const UserdataVal = ClassUserdataValue(T);
    const MetaPtr = *MetaOf(T);

    const meta = MetaOf(T).create(
        allocator,
        if (UserdataVal != void) info.userdata else {},
    ) catch @panic("OOM");
    registration(T).active_meta = @ptrCast(meta);

    if (gdzig.apiAvailability(.@"4.7") != .unavailable) {
        classdb.registerClass6(T, MetaPtr, void, &class_name, &base_name, .{
            .userdata = meta,
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
            .is_exposed = info.is_exposed,
            .is_runtime = info.is_runtime,
            .icon_path = info.icon_path,
        }, callbacks.v6);
    } else if (gdzig.apiAvailability(.@"4.4") != .unavailable) {
        classdb.registerClass4(T, MetaPtr, void, &class_name, &base_name, .{
            .userdata = meta,
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
            .is_exposed = info.is_exposed,
            .is_runtime = info.is_runtime,
            .icon_path = info.icon_path,
        }, callbacks.v4);
    } else if (gdzig.apiAvailability(.@"4.3") != .unavailable) {
        classdb.registerClass3(T, MetaPtr, void, &class_name, &base_name, .{
            .userdata = meta,
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
            .is_exposed = info.is_exposed,
            .is_runtime = info.is_runtime,
        }, callbacks.v3);
    } else if (gdzig.apiAvailability(.@"4.2") != .unavailable) {
        classdb.registerClass2(T, MetaPtr, void, &class_name, &base_name, .{
            .userdata = meta,
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
            .is_exposed = info.is_exposed,
        }, callbacks.v2);
    } else if (gdzig.apiAvailability(.@"4.1") != .unavailable) {
        classdb.registerClass1(T, MetaPtr, &class_name, &base_name, .{
            .userdata = meta,
            .is_virtual = info.is_virtual,
            .is_abstract = info.is_abstract,
        }, callbacks.v1);
    } else {
        @panic("Unsupported Godot version");
    }

    return meta;
}

/// Unregisters `T` from Godot's ClassDB, clears its cached registration name,
/// and releases the registration reference on `meta`.
///
/// If live instances of `T` still exist during late teardown (#257), `meta`
/// remains allocated until the final `free_instance_func` releases its ref.
pub fn unregisterClass(comptime T: type, meta: *MetaOf(T)) void {
    const class_name: StringName = className(T);
    classdb.unregisterClass(&class_name);
    clearClassName(T);
    _ = meta.unregister();
}

/// Unregisters `T` when no explicit `ClassMetadata` handle is held by the caller.
pub fn unregisterClassByName(comptime T: type) void {
    const reg = registration(T);
    const class_name: StringName = className(T);
    classdb.unregisterClass(&class_name);
    const maybe_meta = reg.active_meta;
    clearClassName(T);
    if (maybe_meta) |raw_meta| {
        const meta: *MetaOf(T) = @ptrCast(@alignCast(raw_meta));
        _ = meta.unregister();
    }
}

/// Registers an Inspector property group header for `T` in Godot's ClassDB.
///
/// When `prefix` is non-empty, Godot groups subsequent properties whose names
/// start with `prefix` and strips the prefix from Inspector labels. Pass
/// `("", "")` to close an active group.
pub fn addPropertyGroup(comptime T: type, name: []const u8, prefix: []const u8) void {
    const class_name: StringName = className(T);
    var group_string: String = if (name.len == 0) .empty else String.fromUtf8(name) catch String.fromLatin1(name);
    defer if (name.len != 0) group_string.deinit();
    var prefix_string: String = if (prefix.len == 0) .empty else String.fromUtf8(prefix) catch String.fromLatin1(prefix);
    defer if (prefix.len != 0) prefix_string.deinit();

    classdb.registerPropertyGroup(&class_name, &group_string, &prefix_string);
}

/// Registers an Inspector property subgroup header for `T` in Godot's ClassDB.
///
/// When `prefix` is non-empty, Godot groups subsequent properties whose names
/// start with `prefix` and strips the prefix from Inspector labels. Pass
/// `("", "")` to close an active subgroup.
pub fn addPropertySubgroup(comptime T: type, name: []const u8, prefix: []const u8) void {
    const class_name: StringName = className(T);
    var subgroup_string: String = if (name.len == 0) .empty else String.fromUtf8(name) catch String.fromLatin1(name);
    defer if (name.len != 0) subgroup_string.deinit();
    var prefix_string: String = if (prefix.len == 0) .empty else String.fromUtf8(prefix) catch String.fromLatin1(prefix);
    defer if (prefix.len != 0) prefix_string.deinit();

    classdb.registerPropertySubgroup(&class_name, &subgroup_string, &prefix_string);
}

/// Applies declarative `godot_exports` metadata and automatic public method
/// discovery for `T` to a class builder (such as `Registry.Class(T)`).
pub fn autoRegister(comptime T: type, class_builder: anytype) void {
    auto_register.apply(T, class_builder);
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

/// Compatibility wrapper over `hot_reload.DestroyGuard`.
///
/// Destruction re-entrancy is tracked via a zero-allocation thread-local stack
/// rather than a Godot instance binding, eliminating stale DLL callbacks on
/// surviving objects during hot reload (#302) and teardown UAF (#257).
pub const DestroyInstanceBinding = struct {
    pub fn cleanup() void {
        hot_reload.DestroyGuard.reset();
        hot_reload.PredeleteTracker.reset();
    }
};

/// Godot `Dictionary`-backed state store used by `hot_reload.saveState` and
/// `hot_reload.restoreState` to persist fields across DLL unload/reload inside
/// engine-owned `Object` metadata.
pub const GodotDictionaryStore = struct {
    dict: Dictionary,

    pub fn init() GodotDictionaryStore {
        return .{ .dict = .init() };
    }

    pub fn deinit(self: *GodotDictionaryStore) void {
        self.dict.deinit();
    }

    pub fn putNull(self: *GodotDictionaryStore, key: []const u8) !void {
        var k_str: String = .fromLatin1(key);
        defer k_str.deinit();
        _ = self.dict.set(.wrap(String, &k_str), .nil);
    }

    pub fn isNull(self: *const GodotDictionaryStore, key: []const u8) bool {
        var k_str: String = .fromLatin1(key);
        defer k_str.deinit();
        const k_var: Variant = .wrap(String, &k_str);
        if (!self.dict.has(k_var)) return false;
        const val = self.dict.get(k_var, .{});
        defer val.deinit();
        return val.tag == .nil;
    }

    pub fn putBool(self: *GodotDictionaryStore, key: []const u8, val: bool) !void {
        try self.putTyped(bool, key, val);
    }

    pub fn getBool(self: *const GodotDictionaryStore, key: []const u8) ?bool {
        return self.getTyped(bool, key);
    }

    pub fn putInt(self: *GodotDictionaryStore, key: []const u8, val: i64) !void {
        try self.putTyped(i64, key, val);
    }

    pub fn getInt(self: *const GodotDictionaryStore, key: []const u8) ?i64 {
        return self.getTyped(i64, key);
    }

    pub fn putUint(self: *GodotDictionaryStore, key: []const u8, val: u64) !void {
        try self.putTyped(i64, key, @bitCast(val));
    }

    pub fn getUint(self: *const GodotDictionaryStore, key: []const u8) ?u64 {
        const raw_val = self.getTyped(i64, key) orelse return null;
        return @bitCast(raw_val);
    }

    pub fn putFloat(self: *GodotDictionaryStore, key: []const u8, val: f64) !void {
        try self.putTyped(f64, key, val);
    }

    pub fn getFloat(self: *const GodotDictionaryStore, key: []const u8) ?f64 {
        return self.getTyped(f64, key);
    }

    pub fn putVariant(self: *GodotDictionaryStore, key: []const u8, val: Variant) !void {
        var k_str: String = .fromLatin1(key);
        defer k_str.deinit();
        _ = self.dict.set(.wrap(String, &k_str), val);
    }

    pub fn getVariant(self: *const GodotDictionaryStore, key: []const u8) ?Variant {
        var k_str: String = .fromLatin1(key);
        defer k_str.deinit();
        const k_var: Variant = .wrap(String, &k_str);
        if (!self.dict.has(k_var)) return null;
        return self.dict.get(k_var, .{});
    }

    /// Returns true for Godot Variant-compatible builtins, `Variant`,
    /// `owned.Owned(Inner)` wrapping any supported builtin, and `owned.Ref(Target)`
    /// wrapping a Godot `RefCounted` class.
    pub fn supportsCustomType(comptime FieldType: type) bool {
        if (owned.isOwned(FieldType)) {
            return supportsCustomType(owned.Unwrap(FieldType));
        }
        if (owned.isRef(FieldType)) {
            return class.isRefCounted(FieldType.Target);
        }
        return switch (FieldType) {
            Variant,
            String,
            StringName,
            gdzig.builtin.NodePath,
            gdzig.builtin.Array,
            Dictionary,
            gdzig.builtin.Callable,
            gdzig.builtin.Signal,
            gdzig.builtin.Rid,
            gdzig.builtin.Vector2,
            gdzig.builtin.Vector2i,
            gdzig.builtin.Vector3,
            gdzig.builtin.Vector3i,
            gdzig.builtin.Vector4,
            gdzig.builtin.Vector4i,
            gdzig.builtin.Rect2,
            gdzig.builtin.Rect2i,
            gdzig.builtin.Plane,
            gdzig.builtin.Quaternion,
            gdzig.builtin.Aabb,
            gdzig.builtin.Basis,
            gdzig.builtin.Transform2d,
            gdzig.builtin.Transform3d,
            gdzig.builtin.Projection,
            gdzig.builtin.Color,
            gdzig.builtin.PackedByteArray,
            gdzig.builtin.PackedInt32Array,
            gdzig.builtin.PackedInt64Array,
            gdzig.builtin.PackedFloat32Array,
            gdzig.builtin.PackedFloat64Array,
            gdzig.builtin.PackedStringArray,
            gdzig.builtin.PackedVector2Array,
            gdzig.builtin.PackedVector3Array,
            gdzig.builtin.PackedColorArray,
            => true,
            else => @hasDecl(gdzig.builtin, "PackedVector4Array") and FieldType == gdzig.builtin.PackedVector4Array,
        };
    }

    pub fn putCustom(self: *GodotDictionaryStore, comptime FieldType: type, key: []const u8, value: *const FieldType) !void {
        if (comptime owned.isOwned(FieldType)) {
            const Inner = owned.Unwrap(FieldType);
            if (value.asOptional()) |inner| {
                try self.putCustom(Inner, key, &inner);
            } else {
                try self.putNull(key);
            }
            return;
        }
        if (comptime owned.isRef(FieldType)) {
            if (value.getOptional()) |ptr| {
                try self.putTyped(*FieldType.Target, key, ptr);
            } else {
                try self.putNull(key);
            }
            return;
        }
        if (comptime FieldType == Variant) {
            try self.putVariant(key, value.*);
            return;
        }
        if (comptime FieldType == Callable) {
            try self.putCallable(key, value);
            return;
        }
        try self.putTyped(FieldType, key, value.*);
    }

    pub fn getCustom(self: *const GodotDictionaryStore, comptime FieldType: type, key: []const u8) !?FieldType {
        if (comptime owned.isOwned(FieldType)) {
            const Inner = owned.Unwrap(FieldType);
            if (self.isNull(key)) return FieldType.empty;
            const inner = (try self.getCustom(Inner, key)) orelse return null;
            return FieldType.from(inner);
        }
        if (comptime owned.isRef(FieldType)) {
            if (self.isNull(key)) return FieldType.empty;
            const Target = FieldType.Target;
            var k_str: String = .fromLatin1(key);
            defer k_str.deinit();
            const k_var: Variant = .wrap(String, &k_str);
            if (!self.dict.has(k_var)) return null;
            const boxed = self.dict.get(k_var, .{});
            defer boxed.deinit();
            const raw_obj = boxed.as(*Object) orelse return null;
            const typed = class.downcast(*Target, raw_obj) orelse return null;
            return FieldType.retain(typed);
        }
        if (comptime FieldType == Variant) {
            return self.getVariant(key);
        }
        if (comptime FieldType == Callable) {
            return self.getCallable(key);
        }
        return self.getTyped(FieldType, key);
    }

    fn putCallable(self: *GodotDictionaryStore, key: []const u8, cb: *const Callable) !void {
        const obj_id = cb.getObjectId();
        var method_name = cb.getMethod();
        defer method_name.deinit();

        if (hot_reload.shouldSnapshotCallable(obj_id, method_name.isEmpty())) {
            var desc: Dictionary = .init();
            defer desc.deinit();
            putDictKey(&desc, hot_reload.callable_descriptor_tag, Variant.init(bool, true));
            putDictKey(&desc, "object_id", Variant.init(i64, obj_id));
            putDictKey(&desc, "method", Variant.init(StringName, method_name));
            if (cb.getBoundArgumentsCount() > 0) {
                var bound_args = cb.getBoundArguments();
                defer bound_args.deinit();
                putDictKey(&desc, "bound_args", Variant.init(Array, bound_args));
            }
            const unbind_count = cb.getUnboundArgumentsCount();
            if (unbind_count > 0) {
                putDictKey(&desc, "unbind_count", Variant.init(i64, unbind_count));
            }
            try self.putTyped(Dictionary, key, desc);
            return;
        }
        try self.putTyped(Callable, key, cb.*);
    }

    fn getCallable(self: *const GodotDictionaryStore, key: []const u8) ?Callable {
        const boxed = self.getVariant(key) orelse return null;
        defer boxed.deinit();
        if (boxed.as(Dictionary)) |desc_val| {
            var desc = desc_val;
            defer desc.deinit();
            var tag_k: String = .fromLatin1(hot_reload.callable_descriptor_tag);
            defer tag_k.deinit();
            if (desc.has(.wrap(String, &tag_k))) {
                return reconstructCallableFromDesc(&desc);
            }
        }
        return boxed.as(Callable);
    }

    fn putTyped(self: *GodotDictionaryStore, comptime V: type, key: []const u8, val: V) !void {
        var k_str: String = .fromLatin1(key);
        defer k_str.deinit();
        const boxed: Variant = .init(V, val);
        defer boxed.deinit();
        _ = self.dict.set(.wrap(String, &k_str), boxed);
    }

    fn getTyped(self: *const GodotDictionaryStore, comptime V: type, key: []const u8) ?V {
        var k_str: String = .fromLatin1(key);
        defer k_str.deinit();
        const k_var: Variant = .wrap(String, &k_str);
        if (!self.dict.has(k_var)) return null;
        const boxed = self.dict.get(k_var, .{});
        defer boxed.deinit();
        return boxed.as(V);
    }
};

fn detachAllInstanceBindings(comptime T: type, obj: *Object) void {
    const freeBinding = gdzig.raw.objectFreeInstanceBinding orelse return;
    inline for (comptime class.selfAndAncestorsOf(T)) |Ancestor| {
        if (comptime class.isStructClass(Ancestor)) {
            freeBinding(@ptrCast(obj), instance_binding.typeToken(Ancestor));
        }
    }
    if (gdzig.api_version.lt(.@"4.4")) {
        freeBinding(@ptrCast(obj), @ptrCast(@constCast(&PropertyListInstanceBinding.callbacks)));
    }
}

fn putDictKey(dict: *Dictionary, key: []const u8, val: Variant) void {
    var owned_val = val;
    defer owned_val.deinit();
    var k_str: String = .fromLatin1(key);
    defer k_str.deinit();
    _ = dict.set(.wrap(String, &k_str), owned_val);
}

fn getDictKey(dict: *const Dictionary, key: []const u8) ?Variant {
    var k_str: String = .fromLatin1(key);
    defer k_str.deinit();
    const k_var: Variant = .wrap(String, &k_str);
    if (!dict.has(k_var)) return null;
    return dict.get(k_var, .{});
}

fn objectIdToU64(raw_id: i64) u64 {
    return @bitCast(raw_id);
}

fn objectIdToI64(raw_id: u64) i64 {
    return @bitCast(raw_id);
}

fn reconstructCallableFromDesc(desc: *const Dictionary) Callable {
    const id_var = getDictKey(desc, "object_id") orelse return .init();
    defer id_var.deinit();
    const obj_id = id_var.as(i64) orelse return .init();
    if (obj_id == 0) return .init();

    const method_var = getDictKey(desc, "method") orelse return .init();
    defer method_var.deinit();
    var method_name = method_var.as(StringName) orelse return .init();
    defer method_name.deinit();
    if (method_name.isEmpty()) return .init();

    const live_obj = class.instanceFromId(*Object, objectIdToU64(obj_id)) orelse return .init();
    var rebuilt = Callable.initObjectMethod(live_obj, method_name);
    if (getDictKey(desc, "bound_args")) |args_var| {
        defer args_var.deinit();
        if (args_var.as(Array)) |bound_val| {
            var bound_args = bound_val;
            defer bound_args.deinit();
            if (bound_args.size() > 0) {
                const with_args = rebuilt.bindv(bound_args);
                rebuilt.deinit();
                rebuilt = with_args;
            }
        }
    }
    if (getDictKey(desc, "unbind_count")) |ub_var| {
        defer ub_var.deinit();
        if (ub_var.as(i64)) |ub_count| {
            if (ub_count > 0) {
                const unbound = rebuilt.unbind(ub_count);
                rebuilt.deinit();
                rebuilt = unbound;
            }
        }
    }
    return rebuilt;
}

fn appendConnectionSnapshot(
    saved_list: *Array,
    source_id: i64,
    signal_name: StringName,
    cb: *const Callable,
    flags: i64,
) void {
    const target_id = cb.getObjectId();
    var method_name = cb.getMethod();
    defer method_name.deinit();
    if (source_id == 0 or signal_name.isEmpty() or !hot_reload.shouldSnapshotCallable(target_id, method_name.isEmpty())) {
        return;
    }

    var entry: Dictionary = .init();
    defer entry.deinit();
    putDictKey(&entry, "source_id", Variant.init(i64, source_id));
    putDictKey(&entry, "signal", Variant.init(StringName, signal_name));
    putDictKey(&entry, "target_id", Variant.init(i64, target_id));
    putDictKey(&entry, "method", Variant.init(StringName, method_name));
    putDictKey(&entry, "flags", Variant.init(i64, flags));
    if (cb.getBoundArgumentsCount() > 0) {
        var bound_args = cb.getBoundArguments();
        defer bound_args.deinit();
        putDictKey(&entry, "bound_args", Variant.init(Array, bound_args));
    }
    const unbind_count = cb.getUnboundArgumentsCount();
    if (unbind_count > 0) {
        putDictKey(&entry, "unbind_count", Variant.init(i64, unbind_count));
    }

    const boxed = Variant.init(Dictionary, entry);
    defer boxed.deinit();
    saved_list.append(boxed);
}

fn saveHotReloadConnections(obj: *Object) void {
    const obj_id = objectIdToI64(obj.getInstanceId());
    if (obj_id == 0) return;

    var saved_list: Array = .init();
    defer saved_list.deinit();

    // 1. Outgoing connections emitted by `obj`.
    var sig_list = obj.getSignalList();
    defer sig_list.deinit();
    for (0..@intCast(sig_list.size())) |i| {
        const sig_var = sig_list.get(@intCast(i));
        defer sig_var.deinit();
        var sig_dict = sig_var.as(Dictionary) orelse continue;
        defer sig_dict.deinit();
        const name_var = getDictKey(&sig_dict, "name") orelse continue;
        defer name_var.deinit();
        var sig_name: StringName = if (name_var.as(StringName)) |sn| sn else blk: {
            var s = name_var.as(String) orelse continue;
            defer s.deinit();
            break :blk StringName.fromString(s);
        };
        defer sig_name.deinit();
        if (sig_name.isEmpty()) continue;

        var conns = obj.getSignalConnectionList(sig_name);
        defer conns.deinit();
        for (0..@intCast(conns.size())) |j| {
            const conn_var = conns.get(@intCast(j));
            defer conn_var.deinit();
            var conn_dict = conn_var.as(Dictionary) orelse continue;
            defer conn_dict.deinit();
            const cb_var = getDictKey(&conn_dict, "callable") orelse continue;
            defer cb_var.deinit();
            var cb = cb_var.as(Callable) orelse continue;
            defer cb.deinit();
            const flags: i64 = if (getDictKey(&conn_dict, "flags")) |fv| blk: {
                defer fv.deinit();
                break :blk fv.as(i64) orelse 0;
            } else 0;
            appendConnectionSnapshot(&saved_list, obj_id, sig_name, &cb, flags);
        }
    }

    // 2. Incoming connections targeting methods on `obj` (skip self-connections already saved above).
    var incoming = obj.getIncomingConnections();
    defer incoming.deinit();
    for (0..@intCast(incoming.size())) |i| {
        const conn_var = incoming.get(@intCast(i));
        defer conn_var.deinit();
        var conn_dict = conn_var.as(Dictionary) orelse continue;
        defer conn_dict.deinit();
        const sig_var = getDictKey(&conn_dict, "signal") orelse continue;
        defer sig_var.deinit();
        var sig = sig_var.as(Signal) orelse continue;
        defer sig.deinit();
        const source_id = sig.getObjectId();
        if (source_id == obj_id) continue;
        var sig_name = sig.getName();
        defer sig_name.deinit();
        const cb_var = getDictKey(&conn_dict, "callable") orelse continue;
        defer cb_var.deinit();
        var cb = cb_var.as(Callable) orelse continue;
        defer cb.deinit();
        const flags: i64 = if (getDictKey(&conn_dict, "flags")) |fv| blk: {
            defer fv.deinit();
            break :blk fv.as(i64) orelse 0;
        } else 0;
        appendConnectionSnapshot(&saved_list, source_id, sig_name, &cb, flags);
    }

    if (saved_list.size() == 0) return;
    const meta_key: StringName = .fromComptimeLatin1(hot_reload.connections_meta_key);
    const boxed: Variant = .init(Array, saved_list);
    defer boxed.deinit();
    obj.setMeta(meta_key, boxed);
}

fn restoreHotReloadConnections(obj: *Object) void {
    const meta_key: StringName = .fromComptimeLatin1(hot_reload.connections_meta_key);
    if (!obj.hasMeta(meta_key)) return;

    const boxed = obj.getMeta(meta_key, .{});
    defer boxed.deinit();
    obj.removeMeta(meta_key);

    var saved_list = boxed.as(Array) orelse return;
    defer saved_list.deinit();

    for (0..@intCast(saved_list.size())) |i| {
        const entry_var = saved_list.get(@intCast(i));
        defer entry_var.deinit();
        var entry = entry_var.as(Dictionary) orelse continue;
        defer entry.deinit();

        const src_id_var = getDictKey(&entry, "source_id") orelse continue;
        defer src_id_var.deinit();
        const src_id = src_id_var.as(i64) orelse continue;

        const tgt_id_var = getDictKey(&entry, "target_id") orelse continue;
        defer tgt_id_var.deinit();
        const tgt_id = tgt_id_var.as(i64) orelse continue;

        const sig_var = getDictKey(&entry, "signal") orelse continue;
        defer sig_var.deinit();
        var sig_name = sig_var.as(StringName) orelse continue;
        defer sig_name.deinit();

        const method_var = getDictKey(&entry, "method") orelse continue;
        defer method_var.deinit();
        var method_name = method_var.as(StringName) orelse continue;
        defer method_name.deinit();

        const flags: i64 = if (getDictKey(&entry, "flags")) |fv| blk: {
            defer fv.deinit();
            break :blk fv.as(i64) orelse 0;
        } else 0;

        const src_obj = if (src_id != 0) class.instanceFromId(*Object, objectIdToU64(src_id)) else null;
        const tgt_obj = if (tgt_id != 0) class.instanceFromId(*Object, objectIdToU64(tgt_id)) else null;

        const has_sig = if (src_obj) |s| s.hasSignal(sig_name) else false;
        const has_method = if (tgt_obj) |t| t.hasMethod(method_name) else false;
        if (hot_reload.evaluateConnectionRestore(src_obj != null, tgt_obj != null, has_sig, has_method, false) != .reconnect) {
            continue;
        }

        var cb = Callable.initObjectMethod(tgt_obj.?, method_name);
        if (getDictKey(&entry, "bound_args")) |args_var| {
            defer args_var.deinit();
            if (args_var.as(Array)) |bound_val| {
                var bound_args = bound_val;
                defer bound_args.deinit();
                if (bound_args.size() > 0) {
                    const bound_cb = cb.bindv(bound_args);
                    cb.deinit();
                    cb = bound_cb;
                }
            }
        }
        if (getDictKey(&entry, "unbind_count")) |ub_var| {
            defer ub_var.deinit();
            if (ub_var.as(i64)) |ub_count| {
                if (ub_count > 0) {
                    const unbound_cb = cb.unbind(ub_count);
                    cb.deinit();
                    cb = unbound_cb;
                }
            }
        }
        defer cb.deinit();

        const already = src_obj.?.isConnected(sig_name, cb);
        if (hot_reload.evaluateConnectionRestore(true, true, true, true, already) == .reconnect) {
            const connect_flags: u32 = if (flags >= 0 and flags <= std.math.maxInt(u32)) @intCast(flags) else 0;
            _ = src_obj.?.connectRaw(sig_name, cb, .{ .flags = connect_flags });
        }
    }
}

fn disconnectAllPortableConnections(obj: *Object) void {
    var sig_list = obj.getSignalList();
    defer sig_list.deinit();
    for (0..@intCast(sig_list.size())) |i| {
        const sig_var = sig_list.get(@intCast(i));
        defer sig_var.deinit();
        var sig_dict = sig_var.as(Dictionary) orelse continue;
        defer sig_dict.deinit();
        const name_var = getDictKey(&sig_dict, "name") orelse continue;
        defer name_var.deinit();
        var sig_name: StringName = if (name_var.as(StringName)) |sn| sn else blk: {
            var s = name_var.as(String) orelse continue;
            defer s.deinit();
            break :blk StringName.fromString(s);
        };
        defer sig_name.deinit();
        var conns = obj.getSignalConnectionList(sig_name);
        defer conns.deinit();
        for (0..@intCast(conns.size())) |j| {
            const conn_var = conns.get(@intCast(j));
            defer conn_var.deinit();
            var conn_dict = conn_var.as(Dictionary) orelse continue;
            defer conn_dict.deinit();
            const cb_var = getDictKey(&conn_dict, "callable") orelse continue;
            defer cb_var.deinit();
            var cb = cb_var.as(Callable) orelse continue;
            defer cb.deinit();
            obj.disconnectRaw(sig_name, cb);
        }
    }

    var incoming = obj.getIncomingConnections();
    defer incoming.deinit();
    for (0..@intCast(incoming.size())) |i| {
        const conn_var = incoming.get(@intCast(i));
        defer conn_var.deinit();
        var conn_dict = conn_var.as(Dictionary) orelse continue;
        defer conn_dict.deinit();
        const sig_var = getDictKey(&conn_dict, "signal") orelse continue;
        defer sig_var.deinit();
        var sig = sig_var.as(Signal) orelse continue;
        defer sig.deinit();
        const src_id = sig.getObjectId();
        var sig_name = sig.getName();
        defer sig_name.deinit();
        const cb_var = getDictKey(&conn_dict, "callable") orelse continue;
        defer cb_var.deinit();
        var cb = cb_var.as(Callable) orelse continue;
        defer cb.deinit();
        if (src_id != 0) {
            if (class.instanceFromId(*Object, objectIdToU64(src_id))) |src_obj| {
                src_obj.disconnectRaw(sig_name, cb);
            }
        }
    }
}

fn saveHotReloadState(comptime T: type, instance: *const T, obj: *Object) void {
    if (comptime !hot_reload.shouldPreserveFields(T) and !@hasDecl(T, "hotReloadSave")) return;

    var store: GodotDictionaryStore = .init();
    defer store.deinit();
    hot_reload.saveState(T, instance, &store) catch return;
    if (store.dict.isEmpty()) return;

    const meta_key: StringName = .fromComptimeLatin1(hot_reload.state_meta_key);
    const boxed: Variant = .init(Dictionary, store.dict);
    defer boxed.deinit();
    obj.setMeta(meta_key, boxed);
}

fn restoreHotReloadState(comptime T: type, instance: *T, obj: *Object) void {
    const meta_key: StringName = .fromComptimeLatin1(hot_reload.state_meta_key);
    if (!obj.hasMeta(meta_key)) return;

    const boxed = obj.getMeta(meta_key, .{});
    defer boxed.deinit();
    obj.removeMeta(meta_key);

    if (boxed.as(Dictionary)) |saved_dict| {
        var store: GodotDictionaryStore = .{ .dict = saved_dict };
        defer store.deinit();
        hot_reload.restoreState(T, instance, &store) catch {};
    }
}

/// Simulates a full Godot hot-reload cycle (`free_instance_func` without
/// `NOTIFICATION_PREDELETE`, followed by `recreate_instance_func` +
/// `NOTIFICATION_EXTENSION_RELOADED`) on a live registered instance for
/// integration testing.
pub fn simulateHotReload(comptime T: type, instance: *T) anyerror!*T {
    const reg = registration(T);
    const raw_meta = reg.active_meta orelse return error.ClassNotRegistered;
    const meta: *MetaOf(T) = @ptrCast(@alignCast(raw_meta));
    const callbacks = comptime makeClassCallbacks(T);
    const obj: *Object = Object.upcast(instance);

    // 1. Simulate GDExtension::prepare_reload: destroy old Zig instance without PREDELETE.
    callbacks.v6.destroy(instance, meta);
    if (obj.asInstance(T) != null) return error.StaleInstanceBindingAfterReloadTeardown;

    // 2. Simulate GDExtension::finish_reload: recreate on the surviving Object.
    const recreated = try callbacks.v6.recreate.?(meta, obj);
    const class_name: StringName = className(T);
    gdzig.raw.objectSetInstance(@ptrCast(obj), @ptrCast(&class_name), @ptrCast(recreated));
    obj.notification(Object.NOTIFICATION_EXTENSION_RELOADED, .{ .reversed = false });
    return recreated;
}

/// Simulates a full Godot hot-reload cycle including signal teardown between
/// `prepare_reload` and `finish_reload` (matching class unregister/reregister).
pub fn simulateHotReloadDisconnectingSignals(comptime T: type, instance: *T) anyerror!*T {
    const reg = registration(T);
    const raw_meta = reg.active_meta orelse return error.ClassNotRegistered;
    const meta: *MetaOf(T) = @ptrCast(@alignCast(raw_meta));
    const callbacks = comptime makeClassCallbacks(T);
    const obj: *Object = Object.upcast(instance);

    callbacks.v6.destroy(instance, meta);
    if (obj.asInstance(T) != null) return error.StaleInstanceBindingAfterReloadTeardown;

    disconnectAllPortableConnections(obj);

    const recreated = try callbacks.v6.recreate.?(meta, obj);
    const class_name: StringName = className(T);
    gdzig.raw.objectSetInstance(@ptrCast(obj), @ptrCast(&class_name), @ptrCast(recreated));
    obj.notification(Object.NOTIFICATION_EXTENSION_RELOADED, .{ .reversed = false });
    return recreated;
}

/// Returns the live instance count on `T`'s active `ClassMetadata`, or `null`
/// if `T` has no active registration.
pub fn activeMetadataLiveInstances(comptime T: type) ?usize {
    const raw_meta = registration(T).active_meta orelse return null;
    const meta: *const MetaOf(T) = @ptrCast(@alignCast(raw_meta));
    return meta.liveInstances();
}

/// Returns whether `T`'s active `ClassMetadata` is currently marked registered.
pub fn activeMetadataIsRegistered(comptime T: type) bool {
    const raw_meta = registration(T).active_meta orelse return false;
    const meta: *const MetaOf(T) = @ptrCast(@alignCast(raw_meta));
    return meta.isRegistered();
}

fn makeClassCallbacks(comptime T: type) struct {
    v1: classdb.ClassCallbacks1(T, *MetaOf(T)),
    v2: classdb.ClassCallbacks2(T, *MetaOf(T), void),
    v3: classdb.ClassCallbacks3(T, *MetaOf(T), void),
    v4: classdb.ClassCallbacks4(T, *MetaOf(T), void),
    v6: classdb.ClassCallbacks6(T, *MetaOf(T), void),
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
    const MetaPtr = *MetaOf(T);

    const Callbacks = struct {
        /// Wraps `create` to bind the instance.
        ///
        /// @since 4.1
        /// @until 4.4
        fn create1(meta: MetaPtr) anyerror!*T {
            return create2Impl(meta, false);
        }

        /// Wraps `create` to bind the instance and send the POSTINITIALIZE notification.
        ///
        /// @since 4.4
        fn create2(meta: MetaPtr, notify: bool) anyerror!*T {
            return create2Impl(meta, notify);
        }

        fn create2Impl(meta: MetaPtr, notify: bool) anyerror!*T {
            const self = if (Userdata == void)
                try T.create()
            else
                try T.create(userdataArg(T, meta));

            const obj = Object.upcast(self);

            if (notify) {
                obj.notification(Object.NOTIFICATION_POSTINITIALIZE, .{
                    .reversed = false,
                });
            }

            return self;
        }

        /// Wraps `destroy` with synchronous re-entrancy protection, hot-reload
        /// state snapshotting, instance-binding detachment (#302), and
        /// refcounted metadata release (#257).
        ///
        /// @since 4.1
        fn destroy(self: *T, meta: MetaPtr) void {
            const obj = Object.upcast(self);
            var guard = hot_reload.DestroyGuard.beginEngineDestroy(obj) orelse {
                // User code called `Object.destroy()`, which is unwinding `~Object()`.
                // Release the metadata reference held for this bound instance.
                meta.releaseInstance();
                return;
            };
            defer guard.end();

            // Godot sends NOTIFICATION_PREDELETE before permanent destruction,
            // but skips it during hot-reload prepare_reload.
            const is_permanent_delete = hot_reload.PredeleteTracker.consume(obj);
            if (!is_permanent_delete) {
                saveHotReloadState(T, self, obj);
                saveHotReloadConnections(obj);
            }

            if (Userdata == void) {
                T.destroy(self);
            } else {
                T.destroy(self, userdataArg(T, meta));
            }

            // Detach extension bindings before returning so surviving objects
            // during hot reload never hold pointers into an unloaded DLL (#302).
            detachAllInstanceBindings(T, obj);
            meta.releaseInstance();
        }

        /// Default hot-reload `recreate_instance_func` with 3-tier construction
        /// and schema-safe state restoration.
        ///
        /// @since 4.2
        fn recreate(meta: MetaPtr, obj: *Object) anyerror!*T {
            const strategy = comptime hot_reload.recreateStrategy(T, Userdata);
            const self: *T = switch (strategy) {
                .custom => blk: {
                    const RecreateFn = @TypeOf(T.recreate);
                    const RetType = @typeInfo(RecreateFn).@"fn".return_type orelse @compileError("recreate must return *T or !*T");
                    const params = @typeInfo(RecreateFn).@"fn".param_types;
                    const created: *T = if (params.len == 2) inner: {
                        const ud = userdataArg(T, meta);
                        break :inner if (@typeInfo(RetType) == .error_union)
                            try T.recreate(ud, obj)
                        else
                            T.recreate(ud, obj);
                    } else if (params.len == 1) inner: {
                        break :inner if (@typeInfo(RetType) == .error_union)
                            try T.recreate(obj)
                        else
                            T.recreate(obj);
                    } else @compileError("Type '" ++ @typeName(T) ++ "'.recreate must take 1 or 2 parameters");

                    if (obj.asInstance(T) == null) {
                        obj.setInstanceBindingOnly(T, created);
                        meta.retainInstance();
                    }
                    break :blk created;
                },
                .direct => blk: {
                    const ud = userdataArg(T, meta);
                    const created = try hot_reload.initDefaultInstance(T, Userdata, ud, @ptrCast(obj));
                    obj.setInstanceBindingOnly(T, created);
                    meta.retainInstance();
                    break :blk created;
                },
                .create_and_rebind => blk: {
                    const created = if (Userdata == void)
                        try T.create()
                    else
                        try T.create(userdataArg(T, meta));
                    const temp_obj: *Object = Object.upcast(created);
                    // Destroy the throwaway engine object FIRST while `created`'s
                    // base pointer still points to `temp_obj`, so `destroyImpl`
                    // sees `user_destroying` for `temp_obj` and skips `T.destroy`.
                    if (hot_reload.DestroyGuard.beginUserDestroy(temp_obj)) |guard_val| {
                        var guard = guard_val;
                        defer guard.end();
                        detachAllInstanceBindings(T, temp_obj);
                        if (comptime class.isRefCounted(T)) {
                            const temp_rc: *gdzig.class.RefCounted = @ptrCast(@alignCast(temp_obj));
                            if (temp_rc.unreference()) gdzig.raw.objectDestroy(temp_obj.ptr());
                        } else {
                            gdzig.raw.objectDestroy(temp_obj.ptr());
                        }
                    }
                    hot_reload.setRootBase(T, created, @ptrCast(obj));
                    obj.setInstanceBindingOnly(T, created);
                    meta.retainInstance();
                    break :blk created;
                },
            };

            restoreHotReloadState(T, self, obj);
            restoreHotReloadConnections(obj);
            return self;
        }

        /// Wraps `_notification` to record `NOTIFICATION_PREDELETE` and
        /// best-effort synthesize `reversed` for Godot 4.1.
        ///
        /// @since 4.1
        /// @until 4.2
        fn notification1(instance: *T, what: i32) void {
            const reversed = switch (what) {
                gdzig.class.Object.NOTIFICATION_PREDELETE,
                gdzig.class.Node.NOTIFICATION_EXIT_TREE,
                gdzig.class.CanvasItem.NOTIFICATION_EXIT_CANVAS,
                gdzig.class.Node3d.NOTIFICATION_EXIT_WORLD,
                gdzig.class.Control.NOTIFICATION_FOCUS_EXIT,
                => true,
                else => false,
            };
            notification2(instance, what, reversed);
        }

        /// Records `NOTIFICATION_PREDELETE` so `destroy` skips hot-reload
        /// snapshotting on permanent deletion, then forwards to `T._notification`.
        ///
        /// @since 4.2
        fn notification2(instance: *T, what: i32, reversed: bool) void {
            if (what == Object.NOTIFICATION_PREDELETE) {
                hot_reload.PredeleteTracker.mark(Object.upcast(instance));
            }
            if (@hasDecl(T, "_notification")) {
                const RetType = @typeInfo(@TypeOf(T._notification)).@"fn".return_type orelse void;
                if (comptime virtual_error.isErrorUnion(RetType)) {
                    virtual_error.unwrapOrDefault(RetType, T._notification(instance, what, reversed), .{
                        .class_name = @typeName(T),
                        .method_name = "_notification",
                    });
                } else {
                    T._notification(instance, what, reversed);
                }
            }
        }

        fn getVirtual(meta: MetaPtr, name: *const StringName) ?*const classdb.CallVirtual(T) {
            _ = meta;
            return getVirtualImpl(name);
        }

        fn getVirtualImpl(name: *const StringName) ?*const classdb.CallVirtual(T) {
            const UserVTable = comptime UserClassVTable(T);
            // Node may call _ready during native notification handling, so waiting for the extension's _notification
            // to assign it would be too late. Provide this entry even if the user does not implement _ready.
            if (comptime onready.hasFields(T)) {
                const ready_sn: StringName = .fromComptimeLatin1("_ready");
                if (name.rawBits() == ready_sn.rawBits()) {
                    return @ptrCast(&ready);
                }
            }
            return @ptrCast(UserVTable.getByStringName(name));
        }

        fn ready(instance: c.GDExtensionClassInstancePtr, args: [*c]const c.GDExtensionConstTypePtr, ret: c.GDExtensionTypePtr) callconv(.c) void {
            if (!onready.resolve(T, @ptrCast(@alignCast(instance)))) return;
            const UserVTable = comptime UserClassVTable(T);
            if (UserVTable.get("_ready")) |user_ready| user_ready(instance, args, ret);
        }

        fn getVirtual2(meta: MetaPtr, name: *const StringName, hash: u32) ?*const classdb.CallVirtual(T) {
            _ = hash;
            _ = meta;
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
            const list_len = ptr.len;
            T._destroyPropertyList(self, list[0..list_len]);
            if (gdzig.raw.objectFreeInstanceBinding) |freeBinding| {
                freeBinding(@ptrCast(obj), @ptrCast(@constCast(&PropertyListInstanceBinding.callbacks)));
            }
        }
    };

    return .{
        .v1 = .{
            .create = Callbacks.create1,
            .destroy = Callbacks.destroy,

            .get_virtual = Callbacks.getVirtual,

            .set = if (@hasDecl(T, "_set")) T._set else null,
            .get = if (@hasDecl(T, "_get")) T._get else null,
            .get_property_list = if (@hasDecl(T, "_getPropertyList")) Callbacks.getPropertyList1 else null,
            .destroy_property_list = if (@hasDecl(T, "_destroyPropertyList")) Callbacks.destroyPropertyList1 else null,
            .property_can_revert = if (@hasDecl(T, "_propertyCanRevert")) T._propertyCanRevert else null,
            .property_get_revert = if (@hasDecl(T, "_propertyGetRevert")) T._propertyGetRevert else null,
            .notification = Callbacks.notification1,
            .to_string = if (@hasDecl(T, "_toString")) T._toString else null,
            .reference = if (@hasDecl(T, "_reference")) T._reference else null,
            .unreference = if (@hasDecl(T, "_unreference")) T._unreference else null,
            .get_rid = if (@hasDecl(T, "_getRid")) T._getRid else null,
        },
        .v2 = .{
            .create = Callbacks.create1,
            .destroy = Callbacks.destroy,
            .recreate = Callbacks.recreate,

            .get_virtual = Callbacks.getVirtual,
            // .get_virtual_call_data - not yet supported
            // .call_virtual_with_data - not yet supported

            .set = if (@hasDecl(T, "_set")) T._set else null,
            .get = if (@hasDecl(T, "_get")) T._get else null,
            .get_property_list = if (@hasDecl(T, "_getPropertyList")) Callbacks.getPropertyList1 else null,
            .destroy_property_list = if (@hasDecl(T, "_destroyPropertyList")) Callbacks.destroyPropertyList1 else null,
            .property_can_revert = if (@hasDecl(T, "_propertyCanRevert")) T._propertyCanRevert else null,
            .property_get_revert = if (@hasDecl(T, "_propertyGetRevert")) T._propertyGetRevert else null,
            .validate_property = if (@hasDecl(T, "_validateProperty")) T._validateProperty else null,
            .notification = Callbacks.notification2,
            .to_string = if (@hasDecl(T, "_toString")) T._toString else null,
            .reference = if (@hasDecl(T, "_reference")) T._reference else null,
            .unreference = if (@hasDecl(T, "_unreference")) T._unreference else null,
            .get_rid = if (@hasDecl(T, "_getRid")) T._getRid else null,
        },
        .v3 = .{
            .create = Callbacks.create1,
            .destroy = Callbacks.destroy,
            .recreate = Callbacks.recreate,

            .get_virtual = Callbacks.getVirtual,
            // .get_virtual_call_data - not yet supported
            // .call_virtual_with_data - not yet supported

            .set = if (@hasDecl(T, "_set")) T._set else null,
            .get = if (@hasDecl(T, "_get")) T._get else null,
            .get_property_list = if (@hasDecl(T, "_getPropertyList")) T._getPropertyList else null,
            .destroy_property_list = if (@hasDecl(T, "_destroyPropertyList")) T._destroyPropertyList else null,
            .property_can_revert = if (@hasDecl(T, "_propertyCanRevert")) T._propertyCanRevert else null,
            .property_get_revert = if (@hasDecl(T, "_propertyGetRevert")) T._propertyGetRevert else null,
            .validate_property = if (@hasDecl(T, "_validateProperty")) T._validateProperty else null,
            .notification = Callbacks.notification2,
            .to_string = if (@hasDecl(T, "_toString")) T._toString else null,
            .reference = if (@hasDecl(T, "_reference")) T._reference else null,
            .unreference = if (@hasDecl(T, "_unreference")) T._unreference else null,
            .get_rid = if (@hasDecl(T, "_getRid")) T._getRid else null,
        },
        .v4 = .{
            .create = Callbacks.create2,
            .destroy = Callbacks.destroy,
            .recreate = Callbacks.recreate,

            .get_virtual = Callbacks.getVirtual2,
            // .get_virtual_call_data - not yet supported
            // .call_virtual_with_data - not yet supported

            .set = if (@hasDecl(T, "_set")) T._set else null,
            .get = if (@hasDecl(T, "_get")) T._get else null,
            .get_property_list = if (@hasDecl(T, "_getPropertyList")) T._getPropertyList else null,
            .destroy_property_list = if (@hasDecl(T, "_destroyPropertyList")) T._destroyPropertyList else null,
            .property_can_revert = if (@hasDecl(T, "_propertyCanRevert")) T._propertyCanRevert else null,
            .property_get_revert = if (@hasDecl(T, "_propertyGetRevert")) T._propertyGetRevert else null,
            .validate_property = if (@hasDecl(T, "_validateProperty")) T._validateProperty else null,
            .notification = Callbacks.notification2,
            .to_string = if (@hasDecl(T, "_toString")) T._toString else null,
            .reference = if (@hasDecl(T, "_reference")) T._reference else null,
            .unreference = if (@hasDecl(T, "_unreference")) T._unreference else null,
        },
        .v6 = .{
            .create = Callbacks.create2,
            .destroy = Callbacks.destroy,
            .recreate = Callbacks.recreate,

            .get_virtual = Callbacks.getVirtual2,
            // .get_virtual_call_data - not yet supported
            // .call_virtual_with_data - not yet supported

            .set = if (@hasDecl(T, "_set")) T._set else null,
            .get = if (@hasDecl(T, "_get")) T._get else null,
            .get_property_list = if (@hasDecl(T, "_getPropertyList")) T._getPropertyList else null,
            .destroy_property_list = if (@hasDecl(T, "_destroyPropertyList")) T._destroyPropertyList else null,
            .property_can_revert = if (@hasDecl(T, "_propertyCanRevert")) T._propertyCanRevert else null,
            .property_get_revert = if (@hasDecl(T, "_propertyGetRevert")) T._propertyGetRevert else null,
            .validate_property = if (@hasDecl(T, "_validateProperty")) T._validateProperty else null,
            .notification = Callbacks.notification2,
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
const Array = gdzig.builtin.Array;
const Callable = gdzig.builtin.Callable;
const ClassInfo4 = gdzig.class.ClassDb.ClassInfo4;
const Dictionary = gdzig.builtin.Dictionary;
const Object = gdzig.class.Object;
const class = gdzig.class;
const classdb = gdzig.class.ClassDb;
const engine_allocator = gdzig.engine_allocator;
const Signal = gdzig.builtin.Signal;
const String = gdzig.builtin.String;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;

pub const auto_register = @import("auto_register.zig");

const instance_binding = @import("../class/instance_binding.zig");

const hot_reload = @import("hot_reload.zig");

const onready = @import("onready.zig");

const owned = @import("../owned.zig");

pub const property_hint = @import("property_hint.zig");

const virtual_error = @import("virtual_error.zig");
