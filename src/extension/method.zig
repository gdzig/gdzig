pub const ClassNameResolver = *const fn () StringName;

/// Literals are boxed after the engine finishes initializing. The caller owns the returned value; temporary text is released here.
fn boxedDefault(comptime value: default_arguments.Value) Variant {
    return switch (value) {
        .nil => .nil,
        .boolean => |v| .init(bool, v),
        .int => |v| .init(i64, v),
        .float => |v| .init(f64, v),
        .string_name => |s| blk: {
            var name = StringName.fromUtf8(s);
            defer name.deinit();
            break :blk .init(StringName, name);
        },
        .string, .node_path => |s| blk: {
            const String = gdzig.builtin.String;
            var text = String.fromUtf8(s) catch @panic("Failed to construct default argument text");
            defer text.deinit();
            if (comptime value == .string) break :blk .init(String, text);
            var path = gdzig.builtin.NodePath.fromString(text);
            defer path.deinit();
            break :blk .init(gdzig.builtin.NodePath, path);
        },
    };
}

/// Infers GDExtension method argument or return metadata from a Zig type.
///
/// Non-optional Godot class pointers (`*Node`, `*Resource`, `*MyClass`) emit
/// `.object_is_required` (Godot 4.6+), while nullable pointers (`?*Node`) and
/// `gdzig.Ref(T)` stay `.none`. Integer and floating-point scalars report their
/// exact width.
pub fn argumentMetadataForType(comptime T: type) classdb.MethodArgumentMetadata {
    const kind = comptime type_map.describe(T).metadata;
    return @field(classdb.MethodArgumentMetadata, @tagName(kind));
}

/// Downgrades `.object_is_required` to `.none` when running on Godot < 4.6.
pub inline fn sanitizeMetadataForApi(
    metadata: classdb.MethodArgumentMetadata,
    supports_object_is_required: bool,
) classdb.MethodArgumentMetadata {
    if (!supports_object_is_required and metadata == .object_is_required) return .none;
    return metadata;
}

fn resolveClassName(comptime T: type) ?ClassNameResolver {
    if (comptime class.isClassPtr(T) or class.isNullableClassPtr(T)) {
        const Child = std.meta.Child(class.ClassPtrOf(T));
        return &struct {
            fn resolve() StringName {
                return gdzig.extension.className(Child);
            }
        }.resolve;
    }
    if (comptime owned.isRef(T)) {
        const Child = T.Target;
        return &struct {
            fn resolve() StringName {
                return gdzig.extension.className(Child);
            }
        }.resolve;
    }
    return null;
}

/// Registers a method on a class.
///
/// Example:
/// ```
/// godot.registerMethod(MyClass, .decl(.myMethod));
/// ```
pub fn registerMethod(comptime Class: type, comptime config: MethodConfig(Class)) void {
    var class_name: StringName = gdzig.extension.className(Class);
    var method_name: StringName = .fromComptimeLatin1(config.name);

    // PropertyInfo stores only a name pointer. The engine copies it during registration, so the name only needs to live until this call returns.
    var arg_names: [config.arg_names.len]StringName = undefined;
    var arg_class_names: [config.argument_info.len]StringName = undefined;
    var argument_info: [config.argument_info.len]classdb.PropertyInfo = config.argument_info[0..config.argument_info.len].*;
    inline for (config.arg_names, 0..) |arg_name, i| {
        arg_names[i] = .fromComptimeLatin1(arg_name);
        argument_info[i].name = &arg_names[i];
    }
    inline for (0..config.argument_info.len) |i| {
        if (i < config.arg_class_names.len and config.arg_class_names[i] != null) {
            arg_class_names[i] = .fromComptimeLatin1(config.arg_class_names[i].?);
            argument_info[i].class_name = &arg_class_names[i];
        } else if (i < config.arg_class_resolvers.len and config.arg_class_resolvers[i] != null) {
            arg_class_names[i] = config.arg_class_resolvers[i].?();
            argument_info[i].class_name = &arg_class_names[i];
        }
    }

    var ret_info_storage: classdb.PropertyInfo = undefined;
    var ret_class_name: StringName = .empty;
    const ret_info_ptr: ?*classdb.PropertyInfo = if (config.return_value_info) |info| blk: {
        ret_info_storage = info.*;
        if (config.return_class_name) |cname| {
            ret_class_name = .fromComptimeLatin1(cname);
            ret_info_storage.class_name = &ret_class_name;
        } else if (config.return_class_resolver) |resolver| {
            ret_class_name = resolver();
            ret_info_storage.class_name = &ret_class_name;
        }
        break :blk &ret_info_storage;
    } else null;

    const supports_required = gdzig.apiAvailability(.@"4.6") != .unavailable;
    var argument_metadata: [config.argument_metadata.len]classdb.MethodArgumentMetadata = undefined;
    inline for (config.argument_metadata, 0..) |meta, i| {
        argument_metadata[i] = sanitizeMetadataForApi(meta, supports_required);
    }
    const return_value_metadata = sanitizeMetadataForApi(config.return_value_metadata, supports_required);

    // ClassDB copies default values during registration. Pointers only borrow storage on this stack; values are boxed again on reload.
    var values: [config.defaults.len]Variant = undefined;
    var pointers: [config.defaults.len]*const Variant = undefined;
    inline for (config.defaults, 0..) |value, i| {
        values[i] = boxedDefault(value);
        pointers[i] = &values[i];
    }
    defer for (values) |item| item.deinit();
    classdb.registerMethod(Class, void, &class_name, .{
        .name = &method_name,
        .flags = config.flags,
        .return_value_info = ret_info_ptr,
        .return_value_metadata = return_value_metadata,
        .argument_info = &argument_info,
        .argument_metadata = &argument_metadata,
        .default_arguments = if (config.defaults.len > 0) &pointers else config.default_arguments,
    }, .{
        .call = config.call,
        .ptr_call = config.ptr_call,
    });
}

pub fn MethodConfig(comptime Class: type) type {
    return struct {
        name: [:0]const u8,
        return_type: type = void,
        flags: MethodFlags = .{},
        return_value_info: ?*classdb.PropertyInfo = null,
        return_class_name: ?[:0]const u8 = null,
        return_class_resolver: ?ClassNameResolver = null,
        return_value_metadata: classdb.MethodArgumentMetadata = .none,
        argument_info: []const classdb.PropertyInfo = &.{},
        arg_class_names: []const ?[:0]const u8 = &.{},
        arg_class_resolvers: []const ?ClassNameResolver = &.{},
        argument_metadata: []const classdb.MethodArgumentMetadata = &.{},
        default_arguments: []const *const Variant = &.{},
        defaults: []const default_arguments.Value = &.{},
        arg_names: []const [:0]const u8 = &.{},
        call: ?classdb.Call(Class, void) = null,
        ptr_call: ?classdb.PtrCall(Class, void) = null,

        const Self = @This();

        /// Creates a MethodConfig from a method name and decl name.
        /// The name is what Godot sees (snake_case), decl_name is the Zig decl.
        pub fn fromName(comptime name: [:0]const u8, comptime decl_name: [:0]const u8, comptime options: Registry.Method(Class).CreateOptions) Self {
            return fromFunction(name, decl_name, @field(Class, decl_name), options);
        }

        /// Declared methods and synthesized getters share the same varcall, ptrcall, ownership, and error handling.
        pub fn fromFunction(comptime name: [:0]const u8, comptime decl_name: [:0]const u8, comptime function: anytype, comptime options: Registry.Method(Class).CreateOptions) Self {
            // Large argument lists generate metadata, ownership checks, and both call adapters during declaration.
            @setEvalBranchQuota(20_000);
            const MethodType = @TypeOf(function);
            const Args = @typeInfo(MethodType).@"fn".param_types;
            const ReturnType = @typeInfo(MethodType).@"fn".return_type orelse void;
            const PayloadType = virtual_error.PayloadOf(ReturnType);
            const receiver_kind: ReceiverKind = .fromParams(Class, Args);
            const arg_offset: usize = if (receiver_kind == .instance) 1 else 0;
            const arg_count = Args.len - arg_offset;
            if (options.default_arguments.len != 0 and options.defaults.len != 0)
                @compileError("The same method cannot declare two sets of default arguments");
            if (options.default_arguments.len > arg_count) @compileError("The number of default arguments exceeds the number of method parameters");
            const literals = comptime default_arguments.checked(@typeName(Class) ++ "." ++ decl_name, Args[arg_offset..], options.defaults);
            const required = arg_count - literals.len - options.default_arguments.len;
            var flags = options.flags;
            flags.method_flag_static = receiver_kind == .none;
            if (options.arg_names.len != 0 and options.arg_names.len != arg_count) {
                @compileError(std.fmt.comptimePrint("{s}.{s}: arg_names has {d} entries but the method takes {d} arguments", .{ @typeName(Class), decl_name, options.arg_names.len, arg_count }));
            }

            const return_value: classdb.PropertyInfo = .{
                .type = .forType(PayloadType),
            };

            const arg_infos: [arg_count]classdb.PropertyInfo = comptime blk: {
                var infos: [arg_count]classdb.PropertyInfo = undefined;
                for (0..arg_count) |i| {
                    const ArgType = Args[i + arg_offset].?;
                    infos[i] = .{ .type = .forType(ArgType) };
                }
                break :blk infos;
            };

            const arg_metas: [arg_count]classdb.MethodArgumentMetadata = comptime blk: {
                var metas: [arg_count]classdb.MethodArgumentMetadata = undefined;
                for (0..arg_count) |i| {
                    metas[i] = argumentMetadataForType(Args[i + arg_offset].?);
                }
                break :blk metas;
            };

            const arg_resolvers: [arg_count]?ClassNameResolver = comptime blk: {
                var resolvers: [arg_count]?ClassNameResolver = undefined;
                for (0..arg_count) |i| {
                    resolvers[i] = resolveClassName(Args[i + arg_offset].?);
                }
                break :blk resolvers;
            };

            const ret_meta: classdb.MethodArgumentMetadata = comptime if (PayloadType != void)
                argumentMetadataForType(PayloadType)
            else
                .none;
            const ret_resolver: ?ClassNameResolver = comptime if (PayloadType != void)
                resolveClassName(PayloadType)
            else
                null;

            const any_arg_needs_release: bool = comptime blk: {
                for (arg_offset..Args.len) |i| {
                    if (needsVarRelease(Args[i].?)) break :blk true;
                }
                break :blk false;
            };
            const any_arg_is_union: bool = comptime blk: {
                for (arg_offset..Args.len) |i| {
                    if (@typeInfo(Args[i].?) == .@"union") break :blk true;
                }
                break :blk false;
            };

            const Callbacks = struct {
                const method = function;
                const err_ctx: virtual_error.ErrorContext = .{
                    .class_name = @typeName(Class),
                    .method_name = name,
                };

                fn call(instance: ?*Class, args: []const *const Variant) gdzig.CallError!Variant {
                    if (args.len > arg_count) return error.TooManyArguments;
                    if (args.len < required) return error.TooFewArguments;
                    if (comptime required != arg_count) {
                        if (args.len != arg_count) return withDefaults(instance, args);
                    }
                    return decodeAndCall(instance, args);
                }

                /// Dynamic callers may pass only a prefix of the arguments; missing trailing arguments are filled in by position.
                /// Full calls do not create temporary values, and the engine always provides all argument slots for ptrcall.
                fn withDefaults(instance: ?*Class, args: []const *const Variant) gdzig.CallError!Variant {
                    var all: [arg_count]*const Variant = undefined;
                    @memcpy(all[0..args.len], args);
                    if (comptime literals.len == 0) {
                        @memcpy(all[args.len..], options.default_arguments[args.len - required ..]);
                        return decodeAndCall(instance, &all);
                    }
                    var missing: [literals.len]Variant = undefined;
                    inline for (literals, 0..) |literal, i| {
                        if (required + i >= args.len) {
                            missing[i] = boxedDefault(literal);
                            all[required + i] = &missing[i];
                        }
                    }
                    defer for (missing[args.len - required ..]) |item| item.deinit();
                    return decodeAndCall(instance, &all);
                }

                fn decodeAndCall(instance: ?*Class, args: []const *const Variant) gdzig.CallError!Variant {
                    // Argument type checks and reverse cleanup are unrolled per argument, so the budget should grow with signature length.
                    @setEvalBranchQuota(2_000 + 512 * Args.len);
                    var call_args: std.meta.ArgsTuple(MethodType) = undefined;
                    if (receiver_kind == .instance) call_args[0] = instance orelse return error.InstanceIsNull;

                    if (comptime any_arg_needs_release) {
                        var initialized_arg_count: usize = 0;
                        defer inline for (arg_offset..Args.len) |i| {
                            if (comptime needsVarRelease(Args[i].?)) {
                                if (i - arg_offset < initialized_arg_count) {
                                    releaseVarValue(Args[i].?, call_args[i]);
                                }
                            }
                        };
                        inline for (arg_offset..Args.len) |i| {
                            const ArgType = Args[i].?;
                            call_args[i] = args[i - arg_offset].as(ArgType) orelse return error.InvalidArgument;
                            initialized_arg_count += 1;
                        }
                        return invokeAndBox(call_args);
                    }

                    inline for (arg_offset..Args.len) |i| {
                        const ArgType = Args[i].?;
                        call_args[i] = args[i - arg_offset].as(ArgType) orelse return error.InvalidArgument;
                    }
                    return invokeAndBox(call_args);
                }

                inline fn invokeAndBox(call_args: std.meta.ArgsTuple(MethodType)) Variant {
                    if (PayloadType == void) {
                        if (comptime virtual_error.isErrorUnion(ReturnType)) {
                            virtual_error.unwrapOrDefault(ReturnType, @call(.auto, method, call_args), err_ctx);
                        } else {
                            @call(.auto, method, call_args);
                        }
                        return Variant.nil;
                    } else {
                        const result = virtual_error.unwrapOrDefault(ReturnType, @call(.auto, method, call_args), err_ctx);
                        const variant = Variant.init(PayloadType, result);
                        if (comptime needsVarRelease(PayloadType)) releaseVarValue(PayloadType, result);
                        return variant;
                    }
                }

                fn ptrCall(instance: ?*Class, args: ?[*]const *const anyopaque, ret: ?*anyopaque) void {
                    @setEvalBranchQuota(2_000 + 512 * Args.len);
                    var call_args: std.meta.ArgsTuple(MethodType) = undefined;
                    if (receiver_kind == .instance) call_args[0] = instance.?;
                    // ptrcall carries only raw handles. Check every generic argument before decoding any owned union,
                    // and reject the call on a mismatch while keeping the return slot already initialized by the engine.
                    inline for (arg_offset..Args.len) |i| {
                        const Arg = Args[i].?;
                        if (comptime isTypedContainer(Arg)) {
                            if (!acceptsContainer(Arg, ptrcall.argSlot(args.?, i - arg_offset))) return;
                        }
                    }
                    if (comptime any_arg_is_union) {
                        // Ordinary ptrcall arguments borrow engine slots. A union must be decoded from a Dictionary,
                        // and only those temporaries are owned by the adapter. They must be released even if a later argument is invalid.
                        var decoded: usize = 0;
                        defer inline for (arg_offset..Args.len) |i| {
                            if (@typeInfo(Args[i].?) == .@"union" and i < decoded)
                                Variant.deinitUnion(call_args[i]);
                        };
                        inline for (arg_offset..Args.len) |i| {
                            const ArgType = Args[i].?;
                            const arg = ptrcall.argSlot(args.?, i - arg_offset);
                            if (@typeInfo(ArgType) == .@"union") {
                                call_args[i] = readUnion(ArgType, arg) orelse {
                                    // ptrcall has no error channel. Refuse to run the user method and keep the engine default.
                                    return;
                                };
                                decoded = i + 1;
                            } else {
                                call_args[i] = ptrToArg(ArgType, arg) orelse return;
                            }
                        }
                        invokePtrAndWrite(call_args, ret);
                        return;
                    }
                    inline for (arg_offset..Args.len) |i| {
                        call_args[i] = ptrToArg(Args[i].?, ptrcall.argSlot(args.?, i - arg_offset)) orelse return;
                    }
                    invokePtrAndWrite(call_args, ret);
                }

                inline fn invokePtrAndWrite(call_args: std.meta.ArgsTuple(MethodType), ret: ?*anyopaque) void {
                    if (PayloadType == void) {
                        if (comptime virtual_error.isErrorUnion(ReturnType)) {
                            virtual_error.unwrapOrDefault(ReturnType, @call(.auto, method, call_args), err_ctx);
                        } else {
                            @call(.auto, method, call_args);
                        }
                    } else {
                        const result = virtual_error.unwrapOrDefault(ReturnType, @call(.auto, method, call_args), err_ctx);
                        defer if (@typeInfo(PayloadType) == .@"union") Variant.deinitUnion(result);
                        if (ret) |r| {
                            writePtrReturn(PayloadType, r, result);
                        } else if (comptime owned.isDestructible(PayloadType)) {
                            var discarded = result;
                            owned.deinitValue(PayloadType, &discarded);
                        }
                    }
                }
            };

            return .{
                .name = name,
                .return_type = PayloadType,
                .flags = flags,
                .return_value_info = if (PayloadType != void) @constCast(&return_value) else null,
                .return_class_resolver = ret_resolver,
                .return_value_metadata = ret_meta,
                .argument_info = @constCast(&arg_infos),
                .arg_class_resolvers = &arg_resolvers,
                .argument_metadata = @constCast(&arg_metas),
                .default_arguments = options.default_arguments,
                .defaults = literals,
                .arg_names = options.arg_names,
                .call = Callbacks.call,
                .ptr_call = Callbacks.ptrCall,
            };
        }

        /// Creates a getter method for a class field.
        /// name: the method name Godot sees (e.g., "get_health")
        /// field_name: the Zig field name (e.g., "health")
        pub fn getter(comptime name: [:0]const u8, comptime field_name: [:0]const u8) Self {
            const FieldType = @FieldType(Class, field_name);
            comptime validateExportedFieldWrapper(Class, field_name, FieldType);
            const is_map = comptime property_hint.isHashMap(FieldType);
            const ValueType = if (is_map) gdzig.builtin.Dictionary else owned.Unwrap(FieldType);
            const is_owned_field = comptime owned.isOwned(FieldType);
            const is_ref_field = comptime owned.isRef(FieldType);
            const ret_cname: ?[:0]const u8 = comptime if (is_ref_field) property_hint.typeToGodotClassName(FieldType.Target) else null;
            const ret_resolver: ?ClassNameResolver = comptime if (is_ref_field) null else resolveClassName(ValueType);
            const ret_meta: classdb.MethodArgumentMetadata = comptime argumentMetadataForType(ValueType);

            const return_value: classdb.PropertyInfo = .{ .type = .forType(ValueType) };

            const Callbacks = struct {
                fn call(instance: ?*Class, _: []const *const Variant) gdzig.CallError!Variant {
                    const receiver = instance orelse return error.InstanceIsNull;
                    if (comptime is_map) {
                        const snapshot = gdzig.exportHashMap(&@field(receiver, field_name)) catch return error.InvalidArgument;
                        return .{ .tag = .dictionary, .data = .{ .dictionary = snapshot.raw } };
                    }
                    if (comptime is_ref_field) {
                        return .init(ValueType, @field(receiver, field_name).getOptional());
                    }
                    if (comptime is_owned_field) {
                        if (@field(receiver, field_name).asOptional()) |val| {
                            return .init(ValueType, val);
                        }
                        const default_val = virtual_error.safeDefault(ValueType);
                        const variant = Variant.init(ValueType, default_val);
                        releaseVarValue(ValueType, default_val);
                        return variant;
                    }
                    return .init(FieldType, @field(receiver, field_name));
                }

                fn ptrCall(instance: ?*Class, _: ?[*]const *const anyopaque, ret: ?*anyopaque) void {
                    const receiver = instance.?;
                    if (ret) |r| {
                        if (comptime is_map) {
                            const snapshot = gdzig.exportHashMap(&@field(receiver, field_name)) catch return;
                            writePtrReturn(ValueType, r, snapshot.raw);
                        } else if (comptime is_ref_field) {
                            writePtrReturn(ValueType, r, @field(receiver, field_name).getOptional());
                        } else if (comptime is_owned_field) {
                            const out_val: ValueType = if (@field(receiver, field_name).asOptional()) |val|
                                (if (comptime owned.isCloneable(ValueType)) owned.cloneValue(ValueType, &val) else val)
                            else
                                virtual_error.safeDefault(ValueType);
                            writePtrReturn(ValueType, r, out_val);
                        } else if (comptime owned.isDestructible(FieldType) and owned.isCloneable(FieldType)) {
                            writePtrReturn(FieldType, r, owned.cloneValue(FieldType, &@field(receiver, field_name)));
                        } else {
                            writePtrReturn(FieldType, r, @field(receiver, field_name));
                        }
                    }
                }
            };

            return .{
                .name = name,
                .return_type = ValueType,
                .return_value_info = @constCast(&return_value),
                .return_class_name = ret_cname,
                .return_class_resolver = ret_resolver,
                .return_value_metadata = ret_meta,
                .call = Callbacks.call,
                .ptr_call = Callbacks.ptrCall,
            };
        }

        /// Creates a setter method for a class field.
        /// name: the method name Godot sees (e.g., "set_health")
        /// field_name: the Zig field name (e.g., "health")
        pub fn setter(comptime name: [:0]const u8, comptime field_name: [:0]const u8) Self {
            const FieldType = @FieldType(Class, field_name);
            comptime validateExportedFieldWrapper(Class, field_name, FieldType);
            const is_map = comptime property_hint.isHashMap(FieldType);
            const ValueType = if (is_map) gdzig.builtin.Dictionary else owned.Unwrap(FieldType);
            const is_owned_field = comptime owned.isOwned(FieldType);
            const is_ref_field = comptime owned.isRef(FieldType);
            const arg_cnames: [1]?[:0]const u8 = .{comptime if (is_ref_field) property_hint.typeToGodotClassName(FieldType.Target) else null};
            const arg_resolvers: [1]?ClassNameResolver = .{comptime if (is_ref_field) null else resolveClassName(ValueType)};

            const arg_info: [1]classdb.PropertyInfo = .{.{ .type = .forType(ValueType) }};
            const arg_meta: [1]classdb.MethodArgumentMetadata = .{comptime argumentMetadataForType(ValueType)};

            const Callbacks = struct {
                fn call(instance: ?*Class, args: []const *const Variant) gdzig.CallError!Variant {
                    const receiver = instance orelse return error.InstanceIsNull;
                    if (args.len < 1) return error.TooFewArguments;
                    if (comptime is_map) {
                        if (args[0].tag != .dictionary) return error.InvalidArgument;
                        gdzig.containers.replaceHashMap(&@field(receiver, field_name), args[0].data.dictionary) catch return error.InvalidArgument;
                        return Variant.nil;
                    }
                    if (comptime is_ref_field) {
                        const Target = FieldType.Target;
                        if (args[0].tag == .nil) {
                            @field(receiver, field_name).replaceRetain(null);
                            return Variant.nil;
                        }
                        const raw_obj = args[0].as(*gdzig.class.Object) orelse return error.InvalidArgument;
                        const typed = class.downcast(*Target, raw_obj) orelse return error.InvalidArgument;
                        @field(receiver, field_name).replaceRetain(typed);
                        return Variant.nil;
                    }
                    const value = args[0].as(ValueType) orelse return error.InvalidArgument;
                    if (comptime is_owned_field) {
                        @field(receiver, field_name).replace(value);
                    } else if (@typeInfo(FieldType) == .@"union") {
                        Variant.deinitUnion(@field(receiver, field_name));
                        @field(receiver, field_name) = value;
                    } else if (comptime owned.isDestructible(FieldType)) {
                        owned.deinitValue(FieldType, &@field(receiver, field_name));
                        @field(receiver, field_name) = value;
                    } else {
                        @field(receiver, field_name) = value;
                    }
                    return Variant.nil;
                }

                fn ptrCall(instance: ?*Class, args: ?[*]const *const anyopaque, _: ?*anyopaque) void {
                    const receiver = instance.?;
                    if (comptime is_map) {
                        const slot = ptrcall.argSlot(args.?, 0) orelse return;
                        const incoming = ptrcall.readArg(ValueType, slot);
                        gdzig.containers.replaceHashMap(&@field(receiver, field_name), incoming) catch return;
                        return;
                    }
                    if (comptime isTypedContainer(ValueType)) {
                        if (!acceptsContainer(ValueType, ptrcall.argSlot(args.?, 0))) return;
                    }
                    if (comptime is_ref_field) {
                        const Target = FieldType.Target;
                        const slot: ?*const anyopaque = ptrcall.argSlot(args.?, 0);
                        if (slot == null) {
                            @field(receiver, field_name).replaceRetain(null);
                            return;
                        }
                        const raw_ptr = gdzig.raw.refGetObject(@ptrCast(slot));
                        if (raw_ptr == null) {
                            @field(receiver, field_name).replaceRetain(null);
                            return;
                        }
                        const raw_obj: *gdzig.class.Object = @ptrCast(@alignCast(raw_ptr.?));
                        // A pointer of the wrong class must not pollute a Ref(T) field. ptrcall has no error channel, so reject the write and keep the previous value.
                        const typed = class.downcast(*Target, raw_obj) orelse return;
                        @field(receiver, field_name).replaceRetain(typed);
                        return;
                    }
                    if (comptime is_owned_field) {
                        const incoming = ptrToArg(ValueType, ptrcall.argSlot(args.?, 0)) orelse return;
                        const stored = if (comptime owned.isCloneable(ValueType))
                            owned.cloneValue(ValueType, &incoming)
                        else
                            incoming;
                        @field(receiver, field_name).replace(stored);
                    } else if (@typeInfo(FieldType) == .@"union") {
                        // Decode successfully before replacing the value. A bad dictionary must not damage the existing property or free its active branch.
                        const value = readUnion(FieldType, ptrcall.argSlot(args.?, 0)) orelse return;
                        Variant.deinitUnion(@field(receiver, field_name));
                        @field(receiver, field_name) = value;
                    } else if (comptime owned.isDestructible(FieldType)) {
                        const incoming = ptrToArg(FieldType, ptrcall.argSlot(args.?, 0)) orelse return;
                        const stored = if (comptime owned.isCloneable(FieldType))
                            owned.cloneValue(FieldType, &incoming)
                        else
                            incoming;
                        owned.deinitValue(FieldType, &@field(receiver, field_name));
                        @field(receiver, field_name) = stored;
                    } else {
                        @field(receiver, field_name) = ptrToArg(FieldType, ptrcall.argSlot(args.?, 0)) orelse return;
                    }
                }
            };

            return .{
                .name = name,
                .argument_info = @constCast(&arg_info),
                .arg_class_names = &arg_cnames,
                .arg_class_resolvers = &arg_resolvers,
                .argument_metadata = @constCast(&arg_meta),
                .call = Callbacks.call,
                .ptr_call = Callbacks.ptrCall,
            };
        }
    };
}

fn isTypedContainer(comptime T: type) bool {
    return property_hint.isTypedArray(T) or property_hint.isTypedDictionary(T);
}

/// Probe the type through the borrowed slot without constructing a temporary owner or destroying the caller container.
fn acceptsContainer(comptime T: type, slot: ?*const anyopaque) bool {
    const present = slot orelse return false;
    const raw = ptrcall.readArg(@FieldType(T, "raw"), present);
    return T.accepts(&raw);
}

/// Validate the field wrapper boundary so a manual addProperty cannot bypass auto_register and export an illegal Ref(T) shape.
fn validateExportedFieldWrapper(comptime Class: type, comptime field_name: [:0]const u8, comptime FieldType: type) void {
    const prefix = @typeName(Class) ++ "." ++ field_name ++ ": ";
    if (owned.isRef(FieldType)) {
        if (!class.isRefCounted(FieldType.Target))
            @compileError(prefix ++ "gdzig.Ref(" ++ @typeName(FieldType.Target) ++ ") target must inherit Godot RefCounted");
        return;
    }
    if (owned.isOwned(FieldType) and owned.isRef(FieldType.OwnedPayload))
        @compileError(prefix ++ "Owned(Ref(T)) cannot be exported; use gdzig.Ref(T) directly");
    switch (@typeInfo(FieldType)) {
        .optional => |opt| if (owned.isRef(opt.child)) @compileError(prefix ++ "?Ref(T) cannot be exported; gdzig.Ref(T) is already nullable"),
        .pointer => |ptr| if (ptr.size == .one and owned.isRef(ptr.child)) @compileError(prefix ++ "*Ref(T) cannot be exported; export gdzig.Ref(T) by value"),
        else => {},
    }
}

/// Whether a method declaration's first parameter carries the receiver.
const ReceiverKind = enum {
    /// Parameter 0 is `*Class` or `*const Class`.
    instance,
    /// No receiver. Dispatched with a null instance.
    none,

    fn fromParams(comptime Class: type, comptime params: []const ?type) ReceiverKind {
        return if (params.len > 0 and (params[0] == *Class or params[0] == *const Class))
            .instance
        else
            .none;
    }
};

/// The ptrcall argument list points at slots. An ordinary object slot stores Object*, and a RefCounted slot stores Ref.
/// Both must read the slot first; the slot address is not the object. The outer optional is the decode result, and an inner null
/// only means a nullable argument is actually empty. A wrong class or a required null is rejected before the user method runs.
inline fn ptrToArg(comptime ArgType: type, p_arg: ?*const anyopaque) ?ArgType {
    if (comptime class.isClassPtr(ArgType) or class.isNullableClassPtr(ArgType)) {
        // A typed GDScript null can pass a null slot pointer, not a slot that stores null.
        // Do not cast that slot address before checking it.
        const slot = p_arg orelse {
            if (comptime class.isNullableClassPtr(ArgType)) return @as(ArgType, null);
            return null;
        };
        const object: ?*gdzig.class.Object = if (comptime class.isRefCountedPtr(ArgType))
            @ptrCast(@alignCast(gdzig.raw.refGetObject(@ptrCast(slot))))
        else
            ptrcall.readArg(?*gdzig.class.Object, slot);
        const ptr = object orelse {
            if (comptime class.isNullableClassPtr(ArgType)) return @as(ArgType, null);
            return null;
        };
        // Engine classes are checked through ClassDB. Custom classes also recover the Zig instance through the registered binding token.
        const typed = class.downcast(class.ClassPtrOf(ArgType), ptr) orelse return null;
        return @as(ArgType, typed);
    }
    const slot = p_arg orelse return null;
    // Use the same narrowing bounds as the Variant path, reject out-of-range values, and preserve the return slot initialized by the engine.
    if (comptime @typeInfo(ArgType) == .int and @bitSizeOf(ArgType) < 64)
        return std.math.cast(ArgType, ptrcall.readArg(i64, slot));
    if (comptime ArgType == f32) {
        const n = ptrcall.readArg(f64, slot);
        if (std.math.isFinite(n) and @abs(n) > std.math.floatMax(f32)) return null;
    }
    return ptrcall.readArg(ArgType, slot);
}

/// Ordinary objects write back the engine base pointer, and refcounted objects are written through the Ref interface. A return value must not
/// store the struct address of a custom Zig object.
inline fn writePtrReturn(comptime ReturnType: type, p_ret: *anyopaque, value: ReturnType) void {
    if (@typeInfo(ReturnType) == .@"union") {
        // Encode first so input and output can share a slot, then destroy the old dictionary and transfer ownership of the new one.
        const result = tagged_union.encode(value);
        const slot: *gdzig.builtin.Dictionary = @ptrCast(@alignCast(p_ret));
        slot.deinit();
        slot.* = result;
        return;
    }
    if (comptime class.isClassPtr(ReturnType) or class.isNullableClassPtr(ReturnType)) {
        const object: ?*gdzig.class.Object = if (comptime class.isNullableClassPtr(ReturnType))
            if (value) |object_value| .upcast(object_value) else null
        else
            .upcast(value);
        if (comptime class.isRefCountedPtr(ReturnType)) {
            gdzig.raw.refSetObject(@ptrCast(p_ret), if (object) |obj| @ptrCast(obj) else null);
        } else {
            ptrcall.writeReturn(?*gdzig.class.Object, p_ret, object);
        }
        return;
    }
    if (comptime owned.isDestructible(ReturnType)) {
        // GDExtensionClassMethodPtrCall r_ret already holds the old value initialized by the engine;
        // destroy that old handle before writing back, so each ptrcall with a return value does not leak Dictionary/String/Array/Packed*Array.
        const slot: *ReturnType = @ptrCast(@alignCast(p_ret));
        owned.deinitValue(ReturnType, slot);
        slot.* = value;
        return;
    }
    ptrcall.writeReturn(ReturnType, p_ret, value);
}

fn needsVarRelease(comptime T: type) bool {
    return @typeInfo(T) == .@"union" or (@typeInfo(T) == .@"struct" and @hasDecl(T, "deinit"));
}

/// Releases varcall-owned builtin temporaries after the callback no longer needs them.
/// Ptrcall arguments borrow Godot-owned slots directly and need no adapter release.
inline fn releaseVarValue(comptime T: type, value: T) void {
    if (@typeInfo(T) == .@"union") return Variant.deinitUnion(value);
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "deinit")) {
        var temp: T = value;
        temp.deinit();
    }
}

/// Godot passes the argument as the registered Dictionary type. Never cast the slot to a Zig union.
fn readUnion(comptime T: type, arg: ?*const anyopaque) ?T {
    const slot = arg orelse return null;
    return tagged_union.decode(T, ptrcall.readArg(gdzig.builtin.Dictionary, slot));
}

test "single-precision and double-precision bindings use the same trailing default rules and complete call slots" {
    const Sample = struct {
        base: *gdzig.class.Node = undefined,
        invocations: u32 = 0,
        pub fn blend(self: *@This(), first: u8, weight: f32, extra: i32) f32 {
            self.invocations += 1;
            return @as(f32, @floatFromInt(@as(i64, first) + extra)) * weight;
        }
    };
    const cfg = comptime MethodConfig(Sample).fromName("blend", "blend", .{
        .defaults = Registry.auto_register.normalizeDefaults(.{ 0.5, 2 }),
    });
    var sample: Sample = .{};
    const first = Variant.init(u8, 8);
    const weight = Variant.init(f32, 2.0);
    const invalid = Variant.init(i64, 256);
    const full = try cfg.call.?(&sample, &.{ &first, &weight, &first });
    const partial = try cfg.call.?(&sample, &.{ &first, &weight });
    const short = try cfg.call.?(&sample, &.{&first});
    try std.testing.expectEqual(32, full.as(f32).?);
    try std.testing.expectEqual(20, partial.as(f32).?);
    try std.testing.expectEqual(5, short.as(f32).?);
    try std.testing.expectError(error.TooFewArguments, cfg.call.?(&sample, &.{}));
    try std.testing.expectError(error.InvalidArgument, cfg.call.?(&sample, &.{&invalid}));
    try std.testing.expectError(error.TooManyArguments, cfg.call.?(&sample, &.{ &first, &weight, &first, &first }));

    // ptrcall has no argument count field. Provide complete wide slots; out-of-range arguments must not write output or execute the method.
    var in: i64 = 8;
    const multiplier: f64 = 3.0;
    const extra: i64 = -1;
    const slots = [_]*const anyopaque{ &in, &multiplier, &extra };
    var out: f64 = -99;
    cfg.ptr_call.?(&sample, &slots, &out);
    try std.testing.expectEqual(21, out);
    in = 256;
    out = -99;
    cfg.ptr_call.?(&sample, &slots, &out);
    try std.testing.expectEqual(-99, out);
    try std.testing.expectEqual(4, sample.invocations);
}

test "Variant defaults supplied through manual registration remain borrowed" {
    const Sample = struct {
        pub fn scale(x: i64, factor: i64) i64 {
            return x * factor;
        }
    };
    const raw = comptime Variant.init(i64, 7);
    const cfg = comptime MethodConfig(Sample).fromName("scale", "scale", .{ .default_arguments = &.{&raw} });
    const x: Variant = .init(i64, 6);
    const result = try cfg.call.?(null, &.{&x});
    try std.testing.expectEqual(42, result.as(i64).?);
}

test "type_map classifies generated engine types the same way as the class and owned predicates" {
    const Node = gdzig.class.Node;
    const Resource = gdzig.class.Resource;
    const CustomNode = struct {
        base: *Node,
    };
    const DerivedCustomNode = struct {
        base: *CustomNode,
    };
    const CustomResource = struct {
        base: *Resource,
    };

    inline for (.{
        *Node,       ?*Node,              *Resource,       ?*Resource,
        *CustomNode, ?*DerivedCustomNode, *CustomResource, *gdzig.class.StyleBoxFlat,
        *const Node,
    }) |T| {
        const info = type_map.describe(T);
        try std.testing.expectEqual(comptime class.isRequiredClassPtr(T), info.category == .class_ptr_required);
        try std.testing.expectEqual(comptime class.isNullableClassPtr(T), info.category == .class_ptr_nullable);
        try std.testing.expectEqual(comptime class.isRefCountedPtr(T), info.abi_slot == .ref_handle);
    }

    const handle = type_map.describe(gdzig.Ref(Resource));
    try std.testing.expectEqual(type_map.Category.ref_counted_handle, handle.category);
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, argumentMetadataForType(gdzig.Ref(Resource)));

    // Types without width metadata must keep reporting none.
    inline for (.{ void, bool, usize, isize, c_int, []const u8, anyerror!i32, gdzig.builtin.String, gdzig.builtin.Vector3 }) |T| {
        try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, argumentMetadataForType(T));
    }
}

test "argumentMetadataForType and sanitizeMetadataForApi distinguish required objects, nullable objects, and scalar widths" {
    const Node = gdzig.class.Node;
    const Resource = gdzig.class.Resource;
    const StyleBoxFlat = gdzig.class.StyleBoxFlat;
    const CustomNode = struct {
        base: *Node,
    };
    const TestEnum = enum(i32) { a = 0, b = 1 };

    try std.testing.expectEqual(classdb.MethodArgumentMetadata.object_is_required, argumentMetadataForType(*Node));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.object_is_required, argumentMetadataForType(*Resource));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.object_is_required, argumentMetadataForType(*StyleBoxFlat));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.object_is_required, argumentMetadataForType(*CustomNode));

    try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, argumentMetadataForType(?*Node));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, argumentMetadataForType(?*Resource));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, argumentMetadataForType(?*CustomNode));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, argumentMetadataForType(owned.Ref(Resource)));

    try std.testing.expectEqual(classdb.MethodArgumentMetadata.int_is_int8, argumentMetadataForType(i8));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.int_is_int16, argumentMetadataForType(i16));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.int_is_int32, argumentMetadataForType(i32));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.int_is_int64, argumentMetadataForType(i64));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.int_is_uint8, argumentMetadataForType(u8));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.int_is_uint16, argumentMetadataForType(u16));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.int_is_uint32, argumentMetadataForType(u32));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.int_is_uint64, argumentMetadataForType(u64));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.real_is_float, argumentMetadataForType(f32));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.real_is_double, argumentMetadataForType(f64));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, argumentMetadataForType(bool));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, argumentMetadataForType(gdzig.builtin.String));
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, argumentMetadataForType(TestEnum));

    // Godot 4.6+ keeps object_is_required. Older versions safely downgrade it to .none, and other scalar metadata is unchanged.
    try std.testing.expectEqual(
        classdb.MethodArgumentMetadata.object_is_required,
        sanitizeMetadataForApi(.object_is_required, true),
    );
    try std.testing.expectEqual(
        classdb.MethodArgumentMetadata.none,
        sanitizeMetadataForApi(.object_is_required, false),
    );
    try std.testing.expectEqual(
        classdb.MethodArgumentMetadata.int_is_int32,
        sanitizeMetadataForApi(.int_is_int32, false),
    );
}

test "MethodConfig.fromName / getter / setter infer required-object metadata and the class-name resolver" {
    const Node = gdzig.class.Node;
    const Resource = gdzig.class.Resource;
    const Sample = struct {
        base: *Node,
        required_node: *Node = undefined,
        optional_node: ?*Node = null,
        resource_ref: owned.Ref(Resource) = .empty,

        pub fn processPair(self: *@This(), req: *Node, opt: ?*Resource, count: i64) *Resource {
            _ = self;
            _ = req;
            _ = count;
            return opt.?;
        }

        pub fn maybeNode(self: *@This(), weight: f64) ?*Node {
            _ = self;
            _ = weight;
            return null;
        }
    };

    const pair_cfg = MethodConfig(Sample).fromName("process_pair", "processPair", .{});
    try std.testing.expectEqual(@as(usize, 3), pair_cfg.argument_metadata.len);
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.object_is_required, pair_cfg.argument_metadata[0]);
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, pair_cfg.argument_metadata[1]);
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.int_is_int64, pair_cfg.argument_metadata[2]);
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.object_is_required, pair_cfg.return_value_metadata);
    try std.testing.expect(pair_cfg.arg_class_resolvers[0] != null);
    try std.testing.expect(pair_cfg.arg_class_resolvers[1] != null);
    try std.testing.expect(pair_cfg.arg_class_resolvers[2] == null);
    try std.testing.expect(pair_cfg.return_class_resolver != null);

    const opt_cfg = MethodConfig(Sample).fromName("maybe_node", "maybeNode", .{});
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.real_is_double, opt_cfg.argument_metadata[0]);
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, opt_cfg.return_value_metadata);
    try std.testing.expect(opt_cfg.return_class_resolver != null);

    const req_get = MethodConfig(Sample).getter("get_required_node", "required_node");
    const req_set = MethodConfig(Sample).setter("set_required_node", "required_node");
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.object_is_required, req_get.return_value_metadata);
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.object_is_required, req_set.argument_metadata[0]);
    try std.testing.expect(req_get.return_class_resolver != null);
    try std.testing.expect(req_set.arg_class_resolvers[0] != null);

    const opt_get = MethodConfig(Sample).getter("get_optional_node", "optional_node");
    const opt_set = MethodConfig(Sample).setter("set_optional_node", "optional_node");
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, opt_get.return_value_metadata);
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, opt_set.argument_metadata[0]);

    const ref_get = MethodConfig(Sample).getter("get_resource_ref", "resource_ref");
    const ref_set = MethodConfig(Sample).setter("set_resource_ref", "resource_ref");
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, ref_get.return_value_metadata);
    try std.testing.expectEqual(classdb.MethodArgumentMetadata.none, ref_set.argument_metadata[0]);
}

const std = @import("std");
const DeclEnum = std.meta.DeclEnum;

const casez = @import("casez");

const common = @import("common");
const godot_case = common.godot_case;

const gdzig = @import("gdzig");
const class = gdzig.class;
const classdb = gdzig.class.ClassDb;
const MethodFlags = gdzig.global.MethodFlags;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;

const tagged_union = @import("../builtin/tagged_union.zig");

const ptrcall = @import("../class/ptrcall.zig");

const default_arguments = @import("default_arguments.zig");

const owned = @import("../owned.zig");

const property_hint = @import("property_hint.zig");

const Registry = @import("Registry.zig");

const type_map = @import("../type_map.zig");

const virtual_error = @import("virtual_error.zig");
