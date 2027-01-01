//! Declarative, comptime-validated class export metadata and one-line
//! automatic registration engine for GDZig.
//!
//! Classes keep plain, zero-wrapper Zig fields (while seamlessly supporting
//! `Owned(T)` properties and coexisting with `OnReady(T)` fields) and declare
//! their Godot Inspector / ClassDB surface next to the struct definition via
//! `pub const godot_exports`:
//!
//! - Ordered properties interleaved with `group` and `subgroup` headers
//!   (with prefixes, custom names, `PropertyHint`, `UsageFlags`, read-only,
//!   custom getter/setter methods, and computed properties).
//! - Signals, enums (`enum(i32)`), bitflags (`packed struct(u32)`), tagged
//!   unions (`union(enum)`), and standalone integer constants.
//! - Automatically register bindable public methods, skipping lifecycle hooks, underscore callbacks, and generic helpers.
//!   Use include, exclude, and mode to adjust the registration scope explicitly.
//!
//! This module is standalone (depending only on `std` and `property_hint.zig`)
//! so it can be unit-tested directly with `zig test`.

/// Signature of an optional Zig-decl -> Godot-snake_case method name converter.
pub const NameConverter = fn (comptime [:0]const u8) [:0]const u8;

/// Built-in lifecycle and hot-reload hook names excluded from automatic method
/// discovery unless explicitly listed in `methods.include`.
pub const default_excluded_methods = [_][]const u8{
    "create",
    "destroy",
    "recreate",
    "init",
    "deinit",
    "hotReloadSave",
    "hotReloadRestore",
    "register",
    "unregister",
};

/// Accessor specification for an exported property.
pub const AccessorSpec = union(enum) {
    /// Auto-detect matching `getX`/`setX` decl or generate a direct field accessor.
    auto,
    /// Omit this accessor (e.g. read-only or write-only property).
    none,
    /// Bind an explicit Zig method declaration name on `T`.
    decl: [:0]const u8,
};

/// Options for a field-backed exported property.
pub const PropertyOptions = struct {
    /// Custom Godot property name. Defaults to snake_case of the Zig field name.
    name: ?[:0]const u8 = null,
    /// Inspector hint (`Hint.range(...)`, `Hint.resourceType(...)`, etc.).
    hint: Hint = .none,
    /// Automatically infer enum/flags hints from the Zig field type when `hint` is `.none`.
    auto_hint: bool = true,
    /// Godot `PropertyUsageFlags` bitmask.
    usage: UsageFlags = .default,
    /// Optional `PropertyInfo.class_name` override.
    class_name: ?[:0]const u8 = null,
    /// Getter override (`.auto`, `.none`, or `.{ .decl = "myGetter" }`).
    getter: AccessorSpec = .auto,
    /// Setter override (`.auto`, `.none`, or `.{ .decl = "mySetter" }`).
    setter: AccessorSpec = .auto,
    /// Shorthand for `setter = .none` (read-only property).
    read_only: bool = false,
    /// Optional property index for indexed properties (Godot 4.2+).
    index: ?i64 = null,
};

/// Options for a computed (non-field) exported property backed by explicit methods.
pub const ComputedPropertyOptions = struct {
    /// Inspector hint.
    hint: Hint = .none,
    /// Godot `PropertyUsageFlags` bitmask.
    usage: UsageFlags = .default,
    /// Optional `PropertyInfo.class_name` override.
    class_name: ?[:0]const u8 = null,
    /// Explicit getter declaration name on `T`, or `null` for write-only.
    getter: ?[:0]const u8 = null,
    /// Explicit setter declaration name on `T`, or `null` for read-only.
    setter: ?[:0]const u8 = null,
    /// Optional property index for indexed properties (Godot 4.2+).
    index: ?i64 = null,
};

/// Field-backed property descriptor.
pub const FieldPropertySpec = struct {
    field_name: [:0]const u8,
    options: PropertyOptions = .{},
};

/// Computed property descriptor (no backing struct field required).
pub const ComputedPropertySpec = struct {
    name: [:0]const u8,
    options: ComputedPropertyOptions = .{},
};

/// Inspector property group / subgroup header descriptor.
pub const GroupSpec = struct {
    name: [:0]const u8,
    prefix: [:0]const u8 = "",
};

/// A button only needs to declare the instance method to call. If no property name is specified, _button is appended to the final method name.
pub const ToolButtonOptions = struct {
    text: []const u8,
    icon: ?[]const u8 = null,
    name: ?[:0]const u8 = null,
};

/// An ordered entry in `Exports.properties`: a property, computed property,
/// Inspector group header, or Inspector subgroup header.
pub const PropertyEntry = union(enum) {
    field_prop: FieldPropertySpec,
    computed_prop: ComputedPropertySpec,
    tool_button: struct {
        method: [:0]const u8,
        options: ToolButtonOptions,
    },
    group_header: GroupSpec,
    subgroup_header: GroupSpec,

    /// Exports a Zig struct field with default options and auto-inferred hint.
    pub fn field(comptime field_name: [:0]const u8) PropertyEntry {
        return .{ .field_prop = .{ .field_name = field_name } };
    }

    /// Exports a Zig struct field with explicit options (`hint`, `name`, `usage`, etc.).
    pub fn prop(comptime field_name: [:0]const u8, comptime options: PropertyOptions) PropertyEntry {
        return .{ .field_prop = .{ .field_name = field_name, .options = options } };
    }

    /// Exports a computed property backed by explicit getter/setter methods.
    pub fn computed(comptime prop_name: [:0]const u8, comptime options: ComputedPropertyOptions) PropertyEntry {
        return .{ .computed_prop = .{ .name = prop_name, .options = options } };
    }

    /// This corresponds to @export_tool_button and does not require storing a Callable field in the instance.
    pub fn toolButton(comptime method: [:0]const u8, comptime options: ToolButtonOptions) PropertyEntry {
        return .{ .tool_button = .{ .method = method, .options = options } };
    }

    /// Starts an Inspector property group with optional property name `prefix`.
    pub fn group(comptime name: [:0]const u8, comptime prefix: [:0]const u8) PropertyEntry {
        return .{ .group_header = .{ .name = name, .prefix = prefix } };
    }

    /// Starts an Inspector property subgroup with optional property name `prefix`.
    pub fn subgroup(comptime name: [:0]const u8, comptime prefix: [:0]const u8) PropertyEntry {
        return .{ .subgroup_header = .{ .name = name, .prefix = prefix } };
    }

    /// Closes the current Inspector property group (`group("", "")`).
    pub fn endGroup() PropertyEntry {
        return .{ .group_header = .{ .name = "", .prefix = "" } };
    }

    /// Closes the current Inspector property subgroup (`subgroup("", "")`).
    pub fn endSubgroup() PropertyEntry {
        return .{ .subgroup_header = .{ .name = "", .prefix = "" } };
    }
};

/// Standalone integer constant registration entry.
pub const ConstantEntry = union(enum) {
    /// Reads the integer constant from a `pub const` declaration on `T`.
    decl: [:0]const u8,
    /// Registers an explicit `(name, value)` integer constant.
    explicit: struct {
        name: [:0]const u8,
        value: i64,
    },

    pub fn named(comptime decl_name: [:0]const u8) ConstantEntry {
        return .{ .decl = decl_name };
    }

    pub fn withValue(comptime name: [:0]const u8, comptime value: i64) ConstantEntry {
        return .{ .explicit = .{ .name = name, .value = value } };
    }
};

/// Explicit method inclusion descriptor for `MethodPolicy.include`.
pub const MethodInclude = struct {
    /// Zig `pub fn` declaration name on `T`.
    decl_name: [:0]const u8,
    /// Optional custom Godot method name. Defaults to snake_case of `decl_name`.
    name: ?[:0]const u8 = null,
    /// Parameter names reported to Godot, one per argument after the receiver. Empty leaves them unnamed.
    arg_names: []const [:0]const u8 = &.{},
    /// Defaults correspond to the trailing parameters, in the same order as at the call site, excluding the instance receiver.
    defaults: []const DefaultArgument = &.{},

    /// For example, .withDefaults("paint", .{ 2, true, "cyan" }).
    pub fn withDefaults(comptime name: [:0]const u8, comptime values: anytype) MethodInclude {
        return .{ .decl_name = name, .defaults = normalizeDefaults(values) };
    }

    pub fn decl(comptime name: [:0]const u8) MethodInclude {
        return .{ .decl_name = name };
    }

    pub fn renamed(comptime decl_name: [:0]const u8, comptime godot_name: [:0]const u8) MethodInclude {
        return .{ .decl_name = decl_name, .name = godot_name };
    }

    /// Same as `decl`, additionally naming every parameter.
    pub fn withArgs(comptime name: [:0]const u8, comptime arg_names: []const [:0]const u8) MethodInclude {
        return .{ .decl_name = name, .arg_names = arg_names };
    }
};

/// Controls how public methods on `T` are discovered and registered.
pub const MethodDiscoveryMode = enum {
    /// Auto-discover all eligible `pub fn` declarations except lifecycle hooks,
    /// underscore-prefixed virtuals/callbacks, and `exclude` entries.
    auto,
    /// Register only methods explicitly listed in `include` (plus property accessors).
    explicit,
    /// Do not register standalone methods (only property accessors).
    none,
};

/// Method discovery and inclusion/exclusion policy.
pub const MethodPolicy = struct {
    mode: MethodDiscoveryMode = .auto,
    include: []const MethodInclude = &.{},
    exclude: []const [:0]const u8 = &.{},

    pub const auto: MethodPolicy = .{};
    pub const explicit_only: MethodPolicy = .{ .mode = .explicit };
    pub const none: MethodPolicy = .{ .mode = .none };
};

/// Typed declarative export schema for `pub const godot_exports: Exports = .{ ... };`.
///
/// Users may declare either a typed `Exports` constant (enabling decl-literal
/// syntax such as `.prop("speed", .{ .hint = .range(0, 100, .{}) })`) or an
/// untyped anonymous struct literal `pub const godot_exports = .{ ... };`.
pub const Exports = struct {
    properties: []const PropertyEntry = &.{},
    signals: []const type = &.{},
    enums: []const type = &.{},
    flags: []const type = &.{},
    unions: []const type = &.{},
    constants: []const ConstantEntry = &.{},
    methods: MethodPolicy = .{},
};

/// Convenience builder for declaring typed `Exports` without naming the type.
pub fn exports(comptime spec: Exports) Exports {
    return spec;
}

/// Resolved property accessor after comptime validation.
pub const ResolvedAccessor = union(enum) {
    none,
    decl: struct {
        decl_name: [:0]const u8,
        godot_name: [:0]const u8,
        /// The button getter is generated by the binding and refers to the action's final name in the engine.
        button_method: ?[:0]const u8 = null,
    },
    field: struct {
        field_name: [:0]const u8,
        godot_name: [:0]const u8,
    },
};

/// Resolved exported property ready to emit into a registration target.
pub const ResolvedProperty = struct {
    name: [:0]const u8,
    field_name: ?[:0]const u8,
    getter: ResolvedAccessor,
    setter: ResolvedAccessor,
    hint: Hint,
    usage: UsageFlags,
    class_name: ?[:0]const u8,
    index: ?i64,
};

/// Resolved ordered property/group/subgroup stream entry.
pub const ResolvedPropertyItem = union(enum) {
    property: ResolvedProperty,
    group: GroupSpec,
    subgroup: GroupSpec,
};

/// Resolved standalone method ready to emit into a registration target.
pub const ResolvedMethod = struct {
    decl_name: [:0]const u8,
    godot_name: [:0]const u8,
    arg_names: []const [:0]const u8 = &.{},
    defaults: []const DefaultArgument = &.{},
};

/// Resolved standalone integer constant ready to emit into a registration target.
pub const ResolvedConstant = struct {
    name: [:0]const u8,
    decl_name: ?[:0]const u8,
    value: ?i64,
};

/// Complete comptime-validated registration plan for class `T`.
pub const RegistrationPlan = struct {
    property_items: []const ResolvedPropertyItem,
    methods: []const ResolvedMethod,
    signals: []const type,
    enums: []const type,
    flags: []const type,
    unions: []const type,
    constants: []const ResolvedConstant,
};

/// Validates `T` and its optional `godot_exports` metadata at compile time.
pub fn validate(comptime T: type) void {
    _ = comptime buildPlan(T, null);
}

/// Validates and compiles `T`'s declarative metadata into a `RegistrationPlan`.
pub fn buildPlan(comptime T: type, comptime name_converter: ?NameConverter) RegistrationPlan {
    return buildPlanWithConverters(T, name_converter, null);
}

/// Validates and compiles `T`'s declarative metadata with separate method and
/// signal name converters.
pub fn buildPlanWithConverters(
    comptime T: type,
    comptime method_converter: ?NameConverter,
    comptime signal_converter: ?NameConverter,
) RegistrationPlan {
    comptime {
        @setEvalBranchQuota(200_000);

        if (@typeInfo(T) != .@"struct") {
            @compileError("auto_register requires a struct class type, got " ++ @typeName(T));
        }

        const spec = normalizeExports(T);

        // 1. Validate enums, flags, unions, signals, and constants (including final Godot short-name collisions).
        validateEnums(T, spec.enums);
        validateFlags(T, spec.flags);
        validateUnions(T, spec.unions);
        validateSignals(T, spec.signals, signal_converter);
        const resolved_constants = resolveConstants(T, spec.constants);
        if (checkConstantNamespaceCollision(spec.enums, spec.flags, spec.unions, spec.constants)) |dup_name| {
            @compileError("auto_register: duplicate Godot enum/flags/union/constant name '" ++ dup_name ++ "' on " ++ @typeName(T));
        }

        // 2. Validate and resolve ordered properties / groups / subgroups (including getter/setter signatures).
        const resolved_properties = resolveProperties(T, spec.properties, spec.methods, method_converter);

        // 3. Discover and validate methods, deduplicating against property decl accessors.
        const resolved_methods = resolveMethods(T, spec.methods, resolved_properties, method_converter);

        return .{
            .property_items = resolved_properties,
            .methods = resolved_methods,
            .signals = spec.signals,
            .enums = spec.enums,
            .flags = spec.flags,
            .unions = spec.unions,
            .constants = resolved_constants,
        };
    }
}

/// Applies `T`'s validated declarative registration plan to `target`.
///
/// `target` must provide:
/// - `addPropertyGroup(name, prefix)`
/// - `addPropertySubgroup(name, prefix)`
/// - `addAutoProperty(comptime ResolvedProperty)`
/// - `addAutoMethod(comptime ResolvedMethod)`
/// - `addSignal(comptime type)`
/// - `addEnum(comptime type)`
/// - `addFlags(comptime type)`
/// - `addUnion(comptime type)`
/// - `addAutoConst(comptime ResolvedConstant)`
///
/// If `@TypeOf(target)` (or its pointee) declares `convertMethodName` or
/// `convertSignalName`, they are used to convert Zig names to Godot names.
pub fn apply(comptime T: type, target: anytype) void {
    const TargetPtr = @TypeOf(target);
    const Target = switch (@typeInfo(TargetPtr)) {
        .pointer => |p| p.child,
        else => TargetPtr,
    };
    const method_converter: ?NameConverter = if (@hasDecl(Target, "convertMethodName"))
        Target.convertMethodName
    else
        null;
    const signal_converter: ?NameConverter = if (@hasDecl(Target, "convertSignalName"))
        Target.convertSignalName
    else
        null;
    const reg_plan = comptime buildPlanWithConverters(T, method_converter, signal_converter);

    inline for (reg_plan.enums) |E| {
        target.addEnum(E);
    }
    inline for (reg_plan.flags) |F| {
        target.addFlags(F);
    }
    inline for (reg_plan.unions) |U| {
        target.addUnion(U);
    }
    inline for (reg_plan.constants) |const_spec| {
        target.addAutoConst(const_spec);
    }
    inline for (reg_plan.signals) |S| {
        target.addSignal(S);
    }
    inline for (reg_plan.property_items) |item| {
        switch (item) {
            .group => |g| target.addPropertyGroup(g.name, g.prefix),
            .subgroup => |sg| target.addPropertySubgroup(sg.name, sg.prefix),
            .property => |prop_spec| target.addAutoProperty(prop_spec),
        }
    }
    inline for (reg_plan.methods) |method_spec| {
        target.addAutoMethod(method_spec);
    }
}

/// Returns true if `decl_name` on `T` is automatically excluded from method
/// discovery (non-function, generic/anytype/varargs, underscore-prefixed
/// virtual/callback hook, or known lifecycle hook).
pub fn isAutoExcludedDecl(comptime T: type, comptime decl_name: []const u8) bool {
    if (decl_name.len == 0 or decl_name[0] == '_') return true;

    for (default_excluded_methods) |excluded| {
        if (std.mem.eql(u8, decl_name, excluded)) return true;
    }

    const decl_val = @field(T, decl_name);
    const decl_info = @typeInfo(@TypeOf(decl_val));
    if (decl_info != .@"fn") return true;

    const fn_info = decl_info.@"fn";
    if (fn_info.is_generic or fn_info.attrs.varargs) return true;
    const ret_type = fn_info.return_type orelse return true;
    if (ret_type == type) return true;

    for (fn_info.param_types) |maybe_param| {
        if (maybe_param == null) return true;
    }

    return false;
}

/// Converts a Zig camelCase/PascalCase identifier to Godot `snake_case`.
pub fn toSnakeCase(comptime input: []const u8) [:0]const u8 {
    return comptime blk: {
        var out: [input.len * 2 + 1]u8 = undefined;
        var len: usize = 0;

        for (input, 0..) |ch, i| {
            if (std.ascii.isUpper(ch)) {
                if (i > 0) {
                    const prev = input[i - 1];
                    const next_is_lower = (i + 1 < input.len) and std.ascii.isLower(input[i + 1]);
                    const need_sep = (prev != '_') and (std.ascii.isLower(prev) or std.ascii.isDigit(prev) or (std.ascii.isUpper(prev) and next_is_lower));
                    if (need_sep) {
                        out[len] = '_';
                        len += 1;
                    }
                }
                out[len] = std.ascii.toLower(ch);
                len += 1;
            } else {
                out[len] = ch;
                len += 1;
            }
        }

        var result: [len:0]u8 = undefined;
        @memcpy(result[0..len], out[0..len]);
        const final = result;
        break :blk &final;
    };
}

/// Builds a GDZig accessor method name (`"getMaxHealth"` / `"setMaxHealth"`)
/// from a prefix (`"get"` / `"set"`) and a property or field name.
pub fn makeAccessorDeclName(comptime prefix: []const u8, comptime base_name: []const u8) [:0]const u8 {
    return comptime blk: {
        var out: [prefix.len + base_name.len + 1]u8 = undefined;
        @memcpy(out[0..prefix.len], prefix);
        var len: usize = prefix.len;
        var capitalize_next = true;

        for (base_name) |ch| {
            if (ch == '_') {
                capitalize_next = true;
                continue;
            }
            out[len] = if (capitalize_next) std.ascii.toUpper(ch) else ch;
            len += 1;
            capitalize_next = false;
        }

        var result: [len:0]u8 = undefined;
        @memcpy(result[0..len], out[0..len]);
        const final = result;
        break :blk &final;
    };
}

//
// Comptime Normalization & Validation
//

fn convertMethod(comptime decl_name: [:0]const u8, comptime converter: ?NameConverter) [:0]const u8 {
    return if (converter) |conv| conv(decl_name) else toSnakeCase(decl_name);
}

fn isOnReadyType(comptime F: type) bool {
    return @typeInfo(F) == .@"struct" and @hasDecl(F, "gdzig_onready");
}

/// Recursively inspects `F` through `Owned(T)`, `Ref(T)`, pointers (`*T`, `*const T`),
/// and optionals (`?T`) and returns a label if `F` contains an unexportable
/// `Allocator`, `OnReady`, illegally wrapped `Ref(T)` (`Owned(Ref)`, `?Ref`, `*Ref`),
/// or non-`RefCounted` `Ref(T)` target.
pub fn forbiddenFieldKind(comptime F: type) ?[]const u8 {
    if (F == std.mem.Allocator) return "Allocator";
    if (isOnReadyType(F)) return "OnReady";
    if (@typeInfo(F) == .@"struct" and @hasDecl(F, "OwnedPayload")) {
        if (property_hint.isRefType(F.OwnedPayload)) return "Owned(Ref)";
        return forbiddenFieldKind(F.OwnedPayload);
    }
    if (property_hint.refTarget(F)) |Target| {
        if (forbiddenFieldKind(Target)) |bad| return bad;
        if (!property_hint.isGodotRefCountedClass(Target)) return "non-RefCounted Ref target";
        return null;
    }
    return switch (@typeInfo(F)) {
        .optional => |opt| if (property_hint.isRefType(opt.child)) "?Ref" else forbiddenFieldKind(opt.child),
        .pointer => |ptr| if (property_hint.isRefType(ptr.child)) "*Ref" else forbiddenFieldKind(ptr.child),
        else => null,
    };
}

/// Returns true if `F` is free of forbidden `Allocator` / `OnReady` types
/// (including wrapped in pointers, optionals, or `Owned`).
pub fn isExportableFieldType(comptime F: type) bool {
    return forbiddenFieldKind(F) == null;
}

/// Computes the exported Godot signal name for signal struct `S`.
pub fn signalGodotName(comptime S: type, comptime converter: ?NameConverter) [:0]const u8 {
    const short = property_hint.typeShortName(S);
    return if (converter) |conv| conv(short) else toSnakeCase(short);
}

/// Returns the first colliding final Godot signal name in `list`, or `null` if unique.
pub fn checkDuplicateSignalNames(comptime list: []const type, comptime converter: ?NameConverter) ?[:0]const u8 {
    return comptime blk: {
        var names: [list.len][:0]const u8 = undefined;
        for (list, 0..) |S, i| {
            const sig_name = signalGodotName(S, converter);
            for (names[0..i]) |prev| {
                if (std.mem.eql(u8, prev, sig_name)) break :blk sig_name;
            }
            names[i] = sig_name;
        }
        break :blk null;
    };
}

/// Checks for final Godot exported short-name collisions across `enums`,
/// `flags`, `unions`, and standalone `constants` (both enum/group short names
/// and flat ClassDB integer constant names). Returns the first colliding name,
/// or `null` if all names are unique.
pub fn checkConstantNamespaceCollision(
    comptime enums: []const type,
    comptime flags: []const type,
    comptime unions: []const type,
    comptime constants: []const ConstantEntry,
) ?[:0]const u8 {
    return comptime blk: {
        // 1. Check duplicate Godot enum / bitfield / union short type names.
        const total_groups = enums.len + flags.len + unions.len;
        var group_names: [total_groups][:0]const u8 = undefined;
        var g_count: usize = 0;

        for (.{ enums, flags, unions }) |type_list| {
            for (type_list) |Ty| {
                const short = property_hint.typeShortName(Ty);
                for (group_names[0..g_count]) |prev| {
                    if (std.mem.eql(u8, prev, short)) break :blk short;
                }
                group_names[g_count] = short;
                g_count += 1;
            }
        }

        // 2. Count total ClassDB integer constants across enums, flags, unions, and standalone constants.
        var total_consts: usize = constants.len;
        for (enums) |E| total_consts += @typeInfo(E).@"enum".field_names.len;
        for (flags) |F| {
            for (@typeInfo(F).@"struct".field_types) |FT| {
                if (FT == bool) total_consts += 1;
            }
        }
        for (unions) |U| total_consts += @typeInfo(std.meta.Tag(U)).@"enum".field_names.len;

        var const_names: [total_consts][:0]const u8 = undefined;
        var c_count: usize = 0;

        for (enums) |E| {
            for (@typeInfo(E).@"enum".field_names) |fname| {
                const cname = toSentinel(fname);
                for (const_names[0..c_count]) |prev| {
                    if (std.mem.eql(u8, prev, cname)) break :blk cname;
                }
                const_names[c_count] = cname;
                c_count += 1;
            }
        }
        for (flags) |F| {
            const info = @typeInfo(F).@"struct";
            for (info.field_names, info.field_types) |fname, FT| {
                if (FT != bool) continue;
                const cname = toSentinel(fname);
                for (const_names[0..c_count]) |prev| {
                    if (std.mem.eql(u8, prev, cname)) break :blk cname;
                }
                const_names[c_count] = cname;
                c_count += 1;
            }
        }
        for (unions) |U| {
            for (@typeInfo(std.meta.Tag(U)).@"enum".field_names) |fname| {
                const cname = toSentinel(fname);
                for (const_names[0..c_count]) |prev| {
                    if (std.mem.eql(u8, prev, cname)) break :blk cname;
                }
                const_names[c_count] = cname;
                c_count += 1;
            }
        }
        for (constants) |entry| {
            const cname: [:0]const u8 = switch (entry) {
                .decl => |d| d,
                .explicit => |e| e.name,
            };
            for (const_names[0..c_count]) |prev| {
                if (std.mem.eql(u8, prev, cname)) break :blk cname;
            }
            const_names[c_count] = cname;
            c_count += 1;
        }

        break :blk null;
    };
}

fn unwrapErrorUnion(comptime R: type) type {
    return switch (@typeInfo(R)) {
        .error_union => |eu| eu.payload,
        else => R,
    };
}

/// Validates a property getter method signature on `T`.
///
/// Returns `null` when valid, or an error description when invalid.
pub fn checkGetterSignature(
    comptime T: type,
    comptime decl_name: []const u8,
    comptime expected_value: ?type,
    comptime is_indexed: bool,
) ?[]const u8 {
    return comptime blk: {
        if (!isCallableConcreteFn(T, decl_name)) {
            break :blk "getter '" ++ decl_name ++ "' on " ++ @typeName(T) ++ " must be a concrete non-generic function";
        }
        const fn_info = @typeInfo(@TypeOf(@field(T, decl_name))).@"fn";
        const expected_params: usize = if (is_indexed) 2 else 1;
        if (fn_info.param_types.len != expected_params) {
            break :blk "getter '" ++ decl_name ++ "' on " ++ @typeName(T) ++ " has wrong parameter count";
        }
        const receiver = fn_info.param_types[0].?;
        if (receiver != *T and receiver != *const T) {
            break :blk "getter '" ++ decl_name ++ "' on " ++ @typeName(T) ++ " must take *" ++ @typeName(T) ++ " or *const " ++ @typeName(T) ++ " as first parameter";
        }
        if (is_indexed and @typeInfo(fn_info.param_types[1].?) != .int) {
            break :blk "indexed getter '" ++ decl_name ++ "' on " ++ @typeName(T) ++ " must take an integer index parameter";
        }
        const ret_payload = unwrapErrorUnion(fn_info.return_type.?);
        if (ret_payload == void) {
            break :blk "getter '" ++ decl_name ++ "' on " ++ @typeName(T) ++ " cannot return void";
        }
        if (expected_value) |Expected| {
            if (ret_payload != Expected) {
                break :blk "getter '" ++ decl_name ++ "' on " ++ @typeName(T) ++ " returns '" ++ @typeName(ret_payload) ++ "', expected '" ++ @typeName(Expected) ++ "'";
            }
        }
        break :blk null;
    };
}

/// Validates a property setter method signature on `T`.
///
/// Returns `null` when valid, or an error description when invalid.
pub fn checkSetterSignature(
    comptime T: type,
    comptime decl_name: []const u8,
    comptime expected_value: ?type,
    comptime is_indexed: bool,
) ?[]const u8 {
    return comptime blk: {
        if (!isCallableConcreteFn(T, decl_name)) {
            break :blk "setter '" ++ decl_name ++ "' on " ++ @typeName(T) ++ " must be a concrete non-generic function";
        }
        const fn_info = @typeInfo(@TypeOf(@field(T, decl_name))).@"fn";
        const expected_params: usize = if (is_indexed) 3 else 2;
        if (fn_info.param_types.len != expected_params) {
            break :blk "setter '" ++ decl_name ++ "' on " ++ @typeName(T) ++ " has wrong parameter count";
        }
        const receiver = fn_info.param_types[0].?;
        if (receiver != *T and receiver != *const T) {
            break :blk "setter '" ++ decl_name ++ "' on " ++ @typeName(T) ++ " must take *" ++ @typeName(T) ++ " or *const " ++ @typeName(T) ++ " as first parameter";
        }
        if (is_indexed and @typeInfo(fn_info.param_types[1].?) != .int) {
            break :blk "indexed setter '" ++ decl_name ++ "' on " ++ @typeName(T) ++ " must take an integer index parameter";
        }
        const ret_payload = unwrapErrorUnion(fn_info.return_type.?);
        if (ret_payload != void) {
            break :blk "setter '" ++ decl_name ++ "' on " ++ @typeName(T) ++ " must return void or !void, got '" ++ @typeName(ret_payload) ++ "'";
        }
        const value_idx: usize = if (is_indexed) 2 else 1;
        const value_param = fn_info.param_types[value_idx].?;
        if (expected_value) |Expected| {
            if (value_param != Expected) {
                break :blk "setter '" ++ decl_name ++ "' on " ++ @typeName(T) ++ " takes '" ++ @typeName(value_param) ++ "', expected '" ++ @typeName(Expected) ++ "'";
            }
        }
        break :blk null;
    };
}

fn getterPayloadType(comptime T: type, comptime decl_name: []const u8) type {
    const fn_info = @typeInfo(@TypeOf(@field(T, decl_name))).@"fn";
    return unwrapErrorUnion(fn_info.return_type.?);
}

fn setterValueType(comptime T: type, comptime decl_name: []const u8, comptime is_indexed: bool) type {
    const fn_info = @typeInfo(@TypeOf(@field(T, decl_name))).@"fn";
    return fn_info.param_types[if (is_indexed) 2 else 1].?;
}

fn isCallableConcreteFn(comptime T: type, comptime decl_name: []const u8) bool {
    return comptime blk: {
        if (!@hasDecl(T, decl_name)) break :blk false;
        const decl_info = @typeInfo(@TypeOf(@field(T, decl_name)));
        if (decl_info != .@"fn") break :blk false;
        const fn_info = decl_info.@"fn";
        if (fn_info.is_generic or fn_info.attrs.varargs) break :blk false;
        if (fn_info.return_type == null or fn_info.return_type.? == type) break :blk false;
        for (fn_info.param_types) |maybe_param| {
            if (maybe_param == null) break :blk false;
        }
        break :blk true;
    };
}

fn normalizeExports(comptime T: type) Exports {
    if (!@hasDecl(T, "godot_exports")) return .{};

    const raw = T.godot_exports;
    const RawType = @TypeOf(raw);
    if (RawType == Exports) return raw;

    const info = @typeInfo(RawType);
    if (info != .@"struct") {
        @compileError("auto_register: " ++ @typeName(T) ++ ".godot_exports must be Exports or a struct literal");
    }

    const allowed_root_keys = [_][]const u8{
        "properties",
        "signals",
        "enums",
        "flags",
        "unions",
        "constants",
        "methods",
    };
    for (info.@"struct".field_names) |key| {
        if (!containsString(&allowed_root_keys, key)) {
            @compileError("auto_register: unknown key '" ++ key ++ "' in " ++ @typeName(T) ++ ".godot_exports");
        }
    }

    return .{
        .properties = if (@hasField(RawType, "properties")) normalizePropertyEntries(T, raw.properties) else &.{},
        .signals = if (@hasField(RawType, "signals")) normalizeTypeList(T, raw.signals, "signals") else &.{},
        .enums = if (@hasField(RawType, "enums")) normalizeTypeList(T, raw.enums, "enums") else &.{},
        .flags = if (@hasField(RawType, "flags")) normalizeTypeList(T, raw.flags, "flags") else &.{},
        .unions = if (@hasField(RawType, "unions")) normalizeTypeList(T, raw.unions, "unions") else &.{},
        .constants = if (@hasField(RawType, "constants")) normalizeConstantEntries(T, raw.constants) else &.{},
        .methods = if (@hasField(RawType, "methods")) normalizeMethodPolicy(T, raw.methods) else .{},
    };
}

fn normalizePropertyEntries(comptime T: type, comptime raw_list: anytype) []const PropertyEntry {
    const ListType = @TypeOf(raw_list);
    if (ListType == []const PropertyEntry) return raw_list;

    const len = sequenceLen(raw_list, @typeName(T) ++ ".godot_exports.properties");
    var result: [len]PropertyEntry = undefined;
    for (0..len) |i| {
        result[i] = normalizeOnePropertyEntry(T, sequenceElem(raw_list, i));
    }
    const final = result;
    return &final;
}

fn normalizeOnePropertyEntry(comptime T: type, comptime item: anytype) PropertyEntry {
    const ItemType = @TypeOf(item);
    if (ItemType == PropertyEntry) return item;
    if (isStringType(ItemType)) return .field(toSentinel(asStringSlice(item)));

    const info = @typeInfo(ItemType);
    if (info != .@"struct" or info.@"struct".is_tuple) {
        @compileError("auto_register: invalid property entry in " ++ @typeName(T) ++ ".godot_exports.properties");
    }

    if (@hasField(ItemType, "group")) {
        const allowed = [_][]const u8{ "group", "prefix" };
        assertAllowedKeys(ItemType, &allowed, @typeName(T) ++ ".godot_exports.properties group entry");
        return .group(
            toSentinel(asStringSlice(item.group)),
            if (@hasField(ItemType, "prefix")) toSentinel(asStringSlice(item.prefix)) else "",
        );
    }

    if (@hasField(ItemType, "subgroup")) {
        const allowed = [_][]const u8{ "subgroup", "prefix" };
        assertAllowedKeys(ItemType, &allowed, @typeName(T) ++ ".godot_exports.properties subgroup entry");
        return .subgroup(
            toSentinel(asStringSlice(item.subgroup)),
            if (@hasField(ItemType, "prefix")) toSentinel(asStringSlice(item.prefix)) else "",
        );
    }

    if (@hasField(ItemType, "tool_button")) {
        assertAllowedKeys(ItemType, &.{ "tool_button", "name", "text", "icon" }, @typeName(T) ++ ".godot_exports.properties tool_button");
        if (!@hasField(ItemType, "text")) @compileError("Inspector button must declare text");
        return .toolButton(toSentinel(asStringSlice(item.tool_button)), .{
            .name = if (@hasField(ItemType, "name")) normalizeOptionalString(item.name) else null,
            .text = asStringSlice(item.text),
            .icon = if (@hasField(ItemType, "icon")) normalizeOptionalString(item.icon) else null,
        });
    }

    if (@hasField(ItemType, "field")) {
        const allowed = [_][]const u8{
            "field",
            "name",
            "hint",
            "auto_hint",
            "usage",
            "class_name",
            "getter",
            "setter",
            "read_only",
            "index",
        };
        assertAllowedKeys(ItemType, &allowed, @typeName(T) ++ ".godot_exports.properties field entry");

        return .prop(toSentinel(asStringSlice(item.field)), .{
            .name = if (@hasField(ItemType, "name")) normalizeOptionalString(item.name) else null,
            .hint = if (@hasField(ItemType, "hint")) normalizeHint(item.hint) else .none,
            .auto_hint = if (@hasField(ItemType, "auto_hint")) item.auto_hint else true,
            .usage = if (@hasField(ItemType, "usage")) normalizeUsage(item.usage) else .default,
            .class_name = if (@hasField(ItemType, "class_name")) normalizeOptionalString(item.class_name) else null,
            .getter = if (@hasField(ItemType, "getter")) normalizeAccessor(item.getter) else .auto,
            .setter = if (@hasField(ItemType, "setter")) normalizeAccessor(item.setter) else .auto,
            .read_only = if (@hasField(ItemType, "read_only")) item.read_only else false,
            .index = if (@hasField(ItemType, "index")) item.index else null,
        });
    }

    if (@hasField(ItemType, "name")) {
        const allowed = [_][]const u8{
            "name",
            "hint",
            "usage",
            "class_name",
            "getter",
            "setter",
            "index",
        };
        assertAllowedKeys(ItemType, &allowed, @typeName(T) ++ ".godot_exports.properties computed entry");

        return .computed(toSentinel(asStringSlice(item.name)), .{
            .hint = if (@hasField(ItemType, "hint")) normalizeHint(item.hint) else .none,
            .usage = if (@hasField(ItemType, "usage")) normalizeUsage(item.usage) else .default,
            .class_name = if (@hasField(ItemType, "class_name")) normalizeOptionalString(item.class_name) else null,
            .getter = if (@hasField(ItemType, "getter")) normalizeOptionalString(item.getter) else null,
            .setter = if (@hasField(ItemType, "setter")) normalizeOptionalString(item.setter) else null,
            .index = if (@hasField(ItemType, "index")) item.index else null,
        });
    }

    @compileError("auto_register: property entry in " ++ @typeName(T) ++ ".godot_exports.properties must specify .field, .group, .subgroup, or .name");
}

fn normalizeTypeList(comptime T: type, comptime raw_list: anytype, comptime section: []const u8) []const type {
    const ListType = @TypeOf(raw_list);
    if (ListType == []const type) return raw_list;

    const len = sequenceLen(raw_list, @typeName(T) ++ ".godot_exports." ++ section);
    var result: [len]type = undefined;
    for (0..len) |i| {
        const elem = sequenceElem(raw_list, i);
        if (@TypeOf(elem) != type) {
            @compileError("auto_register: " ++ @typeName(T) ++ ".godot_exports." ++ section ++ " entries must be types");
        }
        result[i] = elem;
    }
    const final = result;
    return &final;
}

fn normalizeConstantEntries(comptime T: type, comptime raw_list: anytype) []const ConstantEntry {
    const ListType = @TypeOf(raw_list);
    if (ListType == []const ConstantEntry) return raw_list;

    const len = sequenceLen(raw_list, @typeName(T) ++ ".godot_exports.constants");
    var result: [len]ConstantEntry = undefined;
    for (0..len) |i| {
        const elem = sequenceElem(raw_list, i);
        const ElemType = @TypeOf(elem);
        if (ElemType == ConstantEntry) {
            result[i] = elem;
        } else if (isStringType(ElemType)) {
            result[i] = .named(toSentinel(asStringSlice(elem)));
        } else if (@typeInfo(ElemType) == .@"struct" and !@typeInfo(ElemType).@"struct".is_tuple) {
            const allowed = [_][]const u8{ "name", "value" };
            assertAllowedKeys(ElemType, &allowed, @typeName(T) ++ ".godot_exports.constants entry");
            if (!@hasField(ElemType, "name") or !@hasField(ElemType, "value")) {
                @compileError("auto_register: explicit constant entry requires both .name and .value");
            }
            result[i] = .withValue(toSentinel(asStringSlice(elem.name)), @intCast(elem.value));
        } else {
            @compileError("auto_register: invalid constant entry in " ++ @typeName(T) ++ ".godot_exports.constants");
        }
    }
    const final = result;
    return &final;
}

fn normalizeMethodPolicy(comptime T: type, comptime raw: anytype) MethodPolicy {
    const RawType = @TypeOf(raw);
    if (RawType == MethodPolicy) return raw;
    if (RawType == MethodDiscoveryMode) return .{ .mode = raw };
    if (RawType == @TypeOf(.auto)) {
        if (raw == .auto) return .auto;
        if (raw == .explicit) return .explicit_only;
        if (raw == .none) return .none;
        @compileError("auto_register: unknown method discovery mode '" ++ @tagName(raw) ++ "' on " ++ @typeName(T));
    }

    const info = @typeInfo(RawType);
    if (info != .@"struct" or info.@"struct".is_tuple) {
        @compileError("auto_register: invalid .methods specification on " ++ @typeName(T));
    }

    const allowed = [_][]const u8{ "mode", "include", "exclude" };
    assertAllowedKeys(RawType, &allowed, @typeName(T) ++ ".godot_exports.methods");

    const mode: MethodDiscoveryMode = if (@hasField(RawType, "mode"))
        normalizeDiscoveryMode(T, raw.mode)
    else
        .auto;

    const include_list: []const MethodInclude = if (@hasField(RawType, "include"))
        normalizeMethodIncludes(T, raw.include)
    else
        &.{};

    const exclude_list: []const [:0]const u8 = if (@hasField(RawType, "exclude"))
        normalizeStringList(raw.exclude, @typeName(T) ++ ".godot_exports.methods.exclude")
    else
        &.{};

    return .{
        .mode = mode,
        .include = include_list,
        .exclude = exclude_list,
    };
}

fn normalizeDiscoveryMode(comptime T: type, comptime val: anytype) MethodDiscoveryMode {
    const VT = @TypeOf(val);
    if (VT == MethodDiscoveryMode) return val;
    if (VT == @TypeOf(.auto)) {
        if (val == .auto) return .auto;
        if (val == .explicit) return .explicit;
        if (val == .none) return .none;
        @compileError("auto_register: unknown method discovery mode '" ++ @tagName(val) ++ "' on " ++ @typeName(T));
    }
    @compileError("auto_register: .methods.mode must be .auto, .explicit, or .none on " ++ @typeName(T));
}

/// Convert a heterogeneous tuple of literals into a compile-time description. This can also be used directly with declarations containing name and arg_names.
pub fn normalizeDefaults(comptime values: anytype) []const DefaultArgument {
    return comptime blk: {
        const len = sequenceLen(values, "defaults");
        var defaults: [len]DefaultArgument = undefined;
        for (0..len) |i| defaults[i] = .literal(sequenceElem(values, i));
        const final = defaults;
        break :blk &final;
    };
}

fn normalizeMethodIncludes(comptime T: type, comptime raw_list: anytype) []const MethodInclude {
    const ListType = @TypeOf(raw_list);
    if (ListType == []const MethodInclude) return raw_list;

    const len = sequenceLen(raw_list, @typeName(T) ++ ".godot_exports.methods.include");
    var result: [len]MethodInclude = undefined;
    for (0..len) |i| {
        const elem = sequenceElem(raw_list, i);
        const ElemType = @TypeOf(elem);
        if (ElemType == MethodInclude) {
            result[i] = elem;
        } else if (isStringType(ElemType)) {
            result[i] = .decl(toSentinel(asStringSlice(elem)));
        } else if (@typeInfo(ElemType) == .@"struct" and !@typeInfo(ElemType).@"struct".is_tuple) {
            const allowed = [_][]const u8{ "decl_name", "name", "arg_names", "defaults" };
            assertAllowedKeys(ElemType, &allowed, @typeName(T) ++ ".godot_exports.methods.include entry");
            if (!@hasField(ElemType, "decl_name")) {
                @compileError("auto_register: .methods.include struct entry requires .decl_name");
            }
            result[i] = .{
                .decl_name = toSentinel(asStringSlice(elem.decl_name)),
                .defaults = if (@hasField(ElemType, "defaults")) normalizeDefaults(elem.defaults) else &.{},
                .name = if (@hasField(ElemType, "name")) normalizeOptionalString(elem.name) else null,
                .arg_names = if (@hasField(ElemType, "arg_names"))
                    normalizeStringList(elem.arg_names, @typeName(T) ++ ".godot_exports.methods.include arg_names")
                else
                    &.{},
            };
        } else {
            @compileError("auto_register: invalid entry in " ++ @typeName(T) ++ ".godot_exports.methods.include");
        }
    }
    const final = result;
    return &final;
}

fn normalizeHint(comptime val: anytype) Hint {
    const VT = @TypeOf(val);
    if (VT == Hint) return val;
    if (VT == @TypeOf(.none)) {
        if (val == .none) return .none;
        @compileError("auto_register: unknown hint enum literal '." ++ @tagName(val) ++ "'; use Hint.<builder>(...)");
    }
    @compileError("auto_register: .hint must be a property_hint.Hint value, got " ++ @typeName(VT));
}

fn normalizeUsage(comptime val: anytype) UsageFlags {
    const VT = @TypeOf(val);
    if (VT == @TypeOf(.default)) {
        if (val == .default) return .default;
        if (val == .none) return .none;
        if (val == .no_editor) return .no_editor;
        if (val == .editor_only) return .editor_only;
        if (val == .read_only_default) return .read_only_default;
        @compileError("auto_register: unknown usage preset '." ++ @tagName(val) ++ "'");
    }
    return UsageFlags.fromGodot(val);
}

fn normalizeAccessor(comptime val: anytype) AccessorSpec {
    const VT = @TypeOf(val);
    if (VT == AccessorSpec) return val;
    if (VT == @TypeOf(null)) return .none;
    if (isStringType(VT)) return .{ .decl = toSentinel(asStringSlice(val)) };
    if (VT == @TypeOf(.auto)) {
        if (val == .auto) return .auto;
        if (val == .none) return .none;
        @compileError("auto_register: accessor literal must be .auto or .none, got '." ++ @tagName(val) ++ "'");
    }
    @compileError("auto_register: invalid accessor specification of type " ++ @typeName(VT));
}

fn normalizeOptionalString(comptime val: anytype) ?[:0]const u8 {
    const VT = @TypeOf(val);
    if (VT == @TypeOf(null)) return null;
    if (@typeInfo(VT) == .optional) {
        if (val) |inner| return toSentinel(asStringSlice(inner));
        return null;
    }
    return toSentinel(asStringSlice(val));
}

fn validateEnums(comptime T: type, comptime list: []const type) void {
    for (list, 0..) |E, i| {
        const info = @typeInfo(E);
        if (info != .@"enum") {
            @compileError("auto_register: " ++ @typeName(T) ++ ".godot_exports.enums entry '" ++ @typeName(E) ++ "' must be an enum(i32)");
        }
        if (info.@"enum".tag_type != i32) {
            @compileError("auto_register: " ++ @typeName(T) ++ ".godot_exports.enums entry '" ++ @typeName(E) ++ "' must be enum(i32)");
        }
        for (list[0..i]) |prev| {
            if (prev == E) {
                @compileError("auto_register: duplicate enum '" ++ @typeName(E) ++ "' in " ++ @typeName(T) ++ ".godot_exports.enums");
            }
        }
    }
}

fn validateFlags(comptime T: type, comptime list: []const type) void {
    for (list, 0..) |F, i| {
        const info = @typeInfo(F);
        if (info != .@"struct" or info.@"struct".layout != .@"packed" or info.@"struct".backing_integer != u32) {
            @compileError("auto_register: " ++ @typeName(T) ++ ".godot_exports.flags entry '" ++ @typeName(F) ++ "' must be packed struct(u32)");
        }
        for (list[0..i]) |prev| {
            if (prev == F) {
                @compileError("auto_register: duplicate flags type '" ++ @typeName(F) ++ "' in " ++ @typeName(T) ++ ".godot_exports.flags");
            }
        }
    }
}

fn validateUnions(comptime T: type, comptime list: []const type) void {
    for (list, 0..) |U, i| {
        const info = @typeInfo(U);
        if (info != .@"union" or info.@"union".tag_type == null) {
            @compileError("auto_register: " ++ @typeName(T) ++ ".godot_exports.unions entry '" ++ @typeName(U) ++ "' must be a tagged union");
        }
        for (list[0..i]) |prev| {
            if (prev == U) {
                @compileError("auto_register: duplicate union '" ++ @typeName(U) ++ "' in " ++ @typeName(T) ++ ".godot_exports.unions");
            }
        }
    }
}

fn validateSignals(comptime T: type, comptime list: []const type, comptime signal_converter: ?NameConverter) void {
    for (list) |S| {
        const info = @typeInfo(S);
        if (info != .@"struct" or info.@"struct".is_tuple) {
            @compileError("auto_register: " ++ @typeName(T) ++ ".godot_exports.signals entry '" ++ @typeName(S) ++ "' must be a non-tuple struct");
        }
    }
    if (checkDuplicateSignalNames(list, signal_converter)) |dup_sig| {
        @compileError("auto_register: duplicate Godot signal name '" ++ dup_sig ++ "' in " ++ @typeName(T) ++ ".godot_exports.signals");
    }
}

fn resolveConstants(comptime T: type, comptime list: []const ConstantEntry) []const ResolvedConstant {
    var result: [list.len]ResolvedConstant = undefined;
    for (list, 0..) |entry, i| {
        const resolved: ResolvedConstant = switch (entry) {
            .decl => |decl_name| blk: {
                if (!@hasDecl(T, decl_name)) {
                    @compileError("auto_register: constant declaration '" ++ decl_name ++ "' does not exist on " ++ @typeName(T));
                }
                const decl_val = @field(T, decl_name);
                switch (@typeInfo(@TypeOf(decl_val))) {
                    .int, .comptime_int => {},
                    else => @compileError("auto_register: constant '" ++ decl_name ++ "' on " ++ @typeName(T) ++ " must be an integer"),
                }
                break :blk .{
                    .name = decl_name,
                    .decl_name = decl_name,
                    .value = @intCast(decl_val),
                };
            },
            .explicit => |e| .{
                .name = e.name,
                .decl_name = null,
                .value = e.value,
            },
        };
        for (result[0..i]) |prev| {
            if (std.mem.eql(u8, prev.name, resolved.name)) {
                @compileError("auto_register: duplicate constant '" ++ resolved.name ++ "' on " ++ @typeName(T));
            }
        }
        result[i] = resolved;
    }
    const final = result;
    return &final;
}

fn resolveProperties(
    comptime T: type,
    comptime entries: []const PropertyEntry,
    comptime policy: MethodPolicy,
    comptime name_converter: ?NameConverter,
) []const ResolvedPropertyItem {
    var result: [entries.len]ResolvedPropertyItem = undefined;
    var seen_names: [entries.len][:0]const u8 = undefined;
    var seen_count: usize = 0;

    for (entries, 0..) |entry, i| {
        switch (entry) {
            .group_header => |g| result[i] = .{ .group = g },
            .subgroup_header => |sg| result[i] = .{ .subgroup = sg },
            .field_prop => |prop_spec| {
                const field_name = prop_spec.field_name;
                if (!@hasField(T, field_name)) {
                    @compileError("auto_register: exported field '" ++ field_name ++ "' does not exist on " ++ @typeName(T));
                }
                if (std.mem.eql(u8, field_name, "base")) {
                    @compileError("auto_register: cannot export inheritance field 'base' on " ++ @typeName(T));
                }

                const FieldType = @FieldType(T, field_name);
                if (forbiddenFieldKind(FieldType)) |forbidden| {
                    @compileError("auto_register: cannot export " ++ forbidden ++ " field '" ++ field_name ++ "' (type '" ++ @typeName(FieldType) ++ "') on " ++ @typeName(T));
                }

                const opts = prop_spec.options;
                const prop_name = opts.name orelse toSnakeCase(field_name);
                if (prop_name.len == 0) {
                    @compileError("auto_register: exported property name for field '" ++ field_name ++ "' must not be empty");
                }
                for (seen_names[0..seen_count]) |prev| {
                    if (std.mem.eql(u8, prev, prop_name)) {
                        @compileError("auto_register: duplicate exported property name '" ++ prop_name ++ "' on " ++ @typeName(T));
                    }
                }
                seen_names[seen_count] = prop_name;
                seen_count += 1;

                const is_indexed = opts.index != null;
                const ElemFieldType = if (is_indexed and @typeInfo(FieldType) == .array)
                    @typeInfo(FieldType).array.child
                else
                    FieldType;
                const ExpectedValueType = property_hint.unwrapFieldValue(ElemFieldType);

                // Resolve hint: explicit hint wins; otherwise infer for Ref(Resource), enums, and packed flags.
                const resolved_hint: Hint = if (opts.hint.kind == .none and opts.hint.hint_string.len == 0 and opts.auto_hint)
                    Hint.inferForType(ElemFieldType)
                else
                    opts.hint;
                resolved_hint.validateForType(ExpectedValueType);

                const resolved_class_name: ?[:0]const u8 = opts.class_name orelse property_hint.inferClassNameForType(ElemFieldType);

                // Maps without an allocator, and maps with external ownership such as borrowed text, export a snapshot only.
                // Do not write engine-staged keys and values directly into the original map, and do not write a read-only snapshot into the scene save.
                const snapshot_only = property_hint.isHashMap(ElemFieldType) and !property_hint.writableMap(ElemFieldType);
                const effective_setter_spec: AccessorSpec = if (opts.read_only or (snapshot_only and opts.setter == .auto)) .none else opts.setter;
                var usage = opts.usage;
                if (snapshot_only and effective_setter_spec == .none) {
                    usage.storage = false;
                    usage.read_only = true;
                }

                if (is_indexed and (opts.getter == .auto or effective_setter_spec == .auto)) {
                    @compileError("auto_register: indexed property '" ++ prop_name ++ "' on " ++ @typeName(T) ++ " requires explicit getter/setter method decls");
                }

                const getter = resolveFieldAccessor(T, prop_name, field_name, true, opts.getter, name_converter);
                const setter = resolveFieldAccessor(T, prop_name, field_name, false, effective_setter_spec, name_converter);
                if (getter == .none and setter == .none) {
                    @compileError("auto_register: property '" ++ prop_name ++ "' on " ++ @typeName(T) ++ " cannot disable both getter and setter");
                }
                if (getter == .decl) {
                    if (checkGetterSignature(T, getter.decl.decl_name, ExpectedValueType, is_indexed)) |err_msg| {
                        @compileError("auto_register: property '" ++ prop_name ++ "': " ++ err_msg);
                    }
                }
                if (setter == .decl) {
                    if (checkSetterSignature(T, setter.decl.decl_name, ExpectedValueType, is_indexed)) |err_msg| {
                        @compileError("auto_register: property '" ++ prop_name ++ "': " ++ err_msg);
                    }
                }

                result[i] = .{
                    .property = .{
                        .name = prop_name,
                        .field_name = field_name,
                        .getter = getter,
                        .setter = setter,
                        .hint = resolved_hint,
                        .usage = usage,
                        .class_name = resolved_class_name,
                        .index = opts.index,
                    },
                };
            },
            .tool_button => |button| {
                if (checkButtonSignature(T, button.method)) |reason| @compileError(@typeName(T) ++ "." ++ button.method ++ " " ++ reason);
                if (policy.mode == .none or containsSentinelString(policy.exclude, button.method))
                    @compileError("Inspector button target method cannot be exported: " ++ button.method);
                const action = for (policy.include) |inc| {
                    if (std.mem.eql(u8, inc.decl_name, button.method) and inc.name != null) break inc.name.?;
                } else convertMethod(button.method, name_converter);
                const name = button.options.name orelse toSentinel(action ++ "_button");
                if (action.len == 0 or name.len == 0 or std.mem.eql(u8, name, action))
                    @compileError("Inspector button property and target method must have different names");
                if (containsSentinelString(seen_names[0..seen_count], name)) @compileError("Duplicate inspector button property: " ++ name);
                seen_names[seen_count] = name;
                seen_count += 1;
                result[i] = .{
                    .property = .{
                        .name = name,
                        .field_name = null,
                        .getter = .{
                            .decl = .{
                                .decl_name = button.method,
                                .godot_name = toSentinel("_get_" ++ name),
                                .button_method = action,
                            },
                        },
                        .setter = .none,
                        .hint = .toolButton(button.options.text, button.options.icon),
                        .usage = .editor_only,
                        .class_name = null,
                        .index = null,
                    },
                };
            },
            .computed_prop => |comp_spec| {
                const prop_name = comp_spec.name;
                if (prop_name.len == 0) {
                    @compileError("auto_register: computed property name on " ++ @typeName(T) ++ " must not be empty");
                }
                for (seen_names[0..seen_count]) |prev| {
                    if (std.mem.eql(u8, prev, prop_name)) {
                        @compileError("auto_register: duplicate exported property name '" ++ prop_name ++ "' on " ++ @typeName(T));
                    }
                }
                seen_names[seen_count] = prop_name;
                seen_count += 1;

                const opts = comp_spec.options;
                const is_indexed = opts.index != null;
                const getter: ResolvedAccessor = if (opts.getter) |decl_name|
                    resolveExplicitDeclAccessor(T, prop_name, decl_name, name_converter)
                else
                    .none;
                const setter: ResolvedAccessor = if (opts.setter) |decl_name|
                    resolveExplicitDeclAccessor(T, prop_name, decl_name, name_converter)
                else
                    .none;

                if (getter == .none and setter == .none) {
                    @compileError("auto_register: computed property '" ++ prop_name ++ "' on " ++ @typeName(T) ++ " requires at least .getter or .setter");
                }

                if (getter == .decl) {
                    if (checkGetterSignature(T, getter.decl.decl_name, null, is_indexed)) |err_msg| {
                        @compileError("auto_register: computed property '" ++ prop_name ++ "': " ++ err_msg);
                    }
                }
                const getter_value_type: ?type = if (getter == .decl) getterPayloadType(T, getter.decl.decl_name) else null;
                if (setter == .decl) {
                    if (checkSetterSignature(T, setter.decl.decl_name, getter_value_type, is_indexed)) |err_msg| {
                        @compileError("auto_register: computed property '" ++ prop_name ++ "': " ++ err_msg);
                    }
                }
                const ComputedValueType = getter_value_type orelse setterValueType(T, setter.decl.decl_name, is_indexed);
                opts.hint.validateForType(ComputedValueType);

                result[i] = .{
                    .property = .{
                        .name = prop_name,
                        .field_name = null,
                        .getter = getter,
                        .setter = setter,
                        .hint = opts.hint,
                        .usage = opts.usage,
                        .class_name = opts.class_name,
                        .index = opts.index,
                    },
                };
            },
        }
    }

    const final = result;
    return &final;
}

fn resolveExplicitDeclAccessor(
    comptime T: type,
    comptime prop_name: [:0]const u8,
    comptime decl_name: [:0]const u8,
    comptime name_converter: ?NameConverter,
) ResolvedAccessor {
    if (!@hasDecl(T, decl_name)) {
        @compileError("auto_register: accessor method '" ++ decl_name ++ "' for property '" ++ prop_name ++ "' does not exist on " ++ @typeName(T));
    }
    if (!isCallableConcreteFn(T, decl_name)) {
        @compileError("auto_register: accessor '" ++ decl_name ++ "' for property '" ++ prop_name ++ "' on " ++ @typeName(T) ++ " must be a non-generic function");
    }
    return .{
        .decl = .{
            .decl_name = decl_name,
            .godot_name = convertMethod(decl_name, name_converter),
        },
    };
}

fn resolveFieldAccessor(
    comptime T: type,
    comptime prop_name: [:0]const u8,
    comptime field_name: [:0]const u8,
    comptime is_getter: bool,
    comptime spec: AccessorSpec,
    comptime name_converter: ?NameConverter,
) ResolvedAccessor {
    return switch (spec) {
        .none => .none,
        .decl => |decl_name| resolveExplicitDeclAccessor(T, prop_name, decl_name, name_converter),
        .auto => blk: {
            const prefix = if (is_getter) "get" else "set";
            const prop_decl = makeAccessorDeclName(prefix, prop_name);
            if (isCallableConcreteFn(T, prop_decl)) {
                break :blk .{
                    .decl = .{
                        .decl_name = prop_decl,
                        .godot_name = convertMethod(prop_decl, name_converter),
                    },
                };
            }
            const field_decl = makeAccessorDeclName(prefix, field_name);
            if (isCallableConcreteFn(T, field_decl)) {
                break :blk .{
                    .decl = .{
                        .decl_name = field_decl,
                        .godot_name = convertMethod(field_decl, name_converter),
                    },
                };
            }
            const synth_name = toSentinel((if (is_getter) "get_" else "set_") ++ prop_name);
            break :blk .{
                .field = .{
                    .field_name = field_name,
                    .godot_name = synth_name,
                },
            };
        },
    };
}

/// A button must bind to an action on the object that takes no arguments. Error unions use the common error handling policy for exported methods.
pub fn checkButtonSignature(comptime T: type, comptime name: []const u8) ?[]const u8 {
    return comptime blk: {
        if (!isCallableConcreteFn(T, name)) break :blk "Must be a concrete public method";
        const info = @typeInfo(@TypeOf(@field(T, name))).@"fn";
        if (info.param_types.len != 1 or (info.param_types[0].? != *T and info.param_types[0].? != *const T))
            break :blk "Only the current instance can be accepted";
        if (unwrapErrorUnion(info.return_type.?) != void) break :blk "Button action must not return a value";
        break :blk null;
    };
}

fn resolveMethods(
    comptime T: type,
    comptime policy: MethodPolicy,
    comptime prop_items: []const ResolvedPropertyItem,
    comptime name_converter: ?NameConverter,
) []const ResolvedMethod {
    // exclude is meaningful only for automatic discovery; writing it in other modes has no effect.
    if (policy.mode != .auto and policy.exclude.len > 0) {
        @compileError("auto_register: " ++ @typeName(T) ++ ".godot_exports.methods.exclude requires .mode = .auto");
    }

    // Validate exclude names exist on T.
    for (policy.exclude, 0..) |excl, i| {
        if (!@hasDecl(T, excl)) {
            @compileError("auto_register: excluded method '" ++ excl ++ "' does not exist on " ++ @typeName(T));
        }
        for (policy.exclude[0..i]) |prev| {
            if (std.mem.eql(u8, prev, excl)) {
                @compileError("auto_register: duplicate excluded method '" ++ excl ++ "' on " ++ @typeName(T));
            }
        }
    }

    // Validate include entries exist, are concrete functions, and do not conflict with exclude.
    for (policy.include, 0..) |inc, i| {
        if (!@hasDecl(T, inc.decl_name)) {
            @compileError("auto_register: included method '" ++ inc.decl_name ++ "' does not exist on " ++ @typeName(T));
        }
        if (!isCallableConcreteFn(T, inc.decl_name)) {
            @compileError("auto_register: included method '" ++ inc.decl_name ++ "' on " ++ @typeName(T) ++ " must be a non-generic function");
        }
        for (policy.exclude) |excl| {
            if (std.mem.eql(u8, excl, inc.decl_name)) {
                @compileError("auto_register: method '" ++ inc.decl_name ++ "' on " ++ @typeName(T) ++ " cannot be in both include and exclude");
            }
        }
        for (policy.include[0..i]) |prev| {
            if (std.mem.eql(u8, prev.decl_name, inc.decl_name)) {
                @compileError("auto_register: duplicate included method '" ++ inc.decl_name ++ "' on " ++ @typeName(T));
            }
        }
    }

    if (policy.mode == .none) {
        if (policy.include.len > 0) {
            @compileError("auto_register: " ++ @typeName(T) ++ ".godot_exports.methods cannot specify .include when .mode is .none");
        }
        return &.{};
    }

    // Collect method names already bound by property accessors so we never emit duplicates.
    const AccessorClaim = struct {
        godot_name: [:0]const u8,
        decl_name: ?[:0]const u8,
    };
    var claims: [prop_items.len * 2]AccessorClaim = undefined;
    var claim_count: usize = 0;
    for (prop_items) |item| {
        if (item == .property) {
            const p = item.property;
            switch (p.getter) {
                .none => {},
                .decl => |d| {
                    claims[claim_count] = .{ .godot_name = d.godot_name, .decl_name = if (d.button_method == null) d.decl_name else null };
                    claim_count += 1;
                },
                .field => |f| {
                    claims[claim_count] = .{ .godot_name = f.godot_name, .decl_name = null };
                    claim_count += 1;
                },
            }
            switch (p.setter) {
                .none => {},
                .decl => |d| {
                    claims[claim_count] = .{ .godot_name = d.godot_name, .decl_name = d.decl_name };
                    claim_count += 1;
                },
                .field => |f| {
                    claims[claim_count] = .{ .godot_name = f.godot_name, .decl_name = null };
                    claim_count += 1;
                },
            }
        }
    }

    const decls = std.meta.declarations(T);
    var out: [decls.len + policy.include.len]ResolvedMethod = undefined;
    var out_count: usize = 0;

    // 1. Add explicitly included methods first.
    for (policy.include) |inc| {
        const godot_name = inc.name orelse convertMethod(inc.decl_name, name_converter);
        if (matchesAccessorClaim(claims[0..claim_count], inc.decl_name, godot_name)) |same_decl| {
            // A custom accessor is registered by its property, so names given here would be dropped.
            if (same_decl and (inc.arg_names.len != 0 or inc.defaults.len != 0)) {
                @compileError("auto_register: arg_names/defaults has no effect on property accessor '" ++ inc.decl_name ++ "' of " ++ @typeName(T));
            }
            if (same_decl) continue;
            @compileError("auto_register: included method '" ++ inc.decl_name ++ "' collides with generated property accessor '" ++ godot_name ++ "' on " ++ @typeName(T));
        }
        for (out[0..out_count]) |prev| {
            if (std.mem.eql(u8, prev.godot_name, godot_name)) {
                @compileError("auto_register: duplicate Godot method name '" ++ godot_name ++ "' on " ++ @typeName(T));
            }
        }
        const params = @typeInfo(@TypeOf(@field(T, inc.decl_name))).@"fn".param_types;
        const skip = @intFromBool(params.len != 0 and (params[0].? == *T or params[0].? == *const T));
        out[out_count] = .{
            .decl_name = inc.decl_name,
            .godot_name = godot_name,
            .arg_names = inc.arg_names,
            .defaults = default_arguments.checked(@typeName(T) ++ "." ++ inc.decl_name, params[skip..], inc.defaults),
        };
        out_count += 1;
    }

    // 2. Auto-discover remaining eligible public methods in `.auto` mode.
    if (policy.mode == .auto) {
        for (decls) |decl_name| {
            if (containsSentinelString(policy.exclude, decl_name)) continue;
            if (isIncludedDecl(policy.include, decl_name)) continue;
            if (isAutoExcludedDecl(T, decl_name)) continue;

            const decl_z = toSentinel(decl_name);
            const godot_name = convertMethod(decl_z, name_converter);

            if (matchesAccessorClaim(claims[0..claim_count], decl_z, godot_name)) |same_decl| {
                if (same_decl) continue;
                @compileError("auto_register: auto-discovered method '" ++ decl_name ++ "' collides with generated property accessor '" ++ godot_name ++ "' on " ++ @typeName(T));
            }
            for (out[0..out_count]) |prev| {
                if (std.mem.eql(u8, prev.godot_name, godot_name)) {
                    @compileError("auto_register: duplicate Godot method name '" ++ godot_name ++ "' on " ++ @typeName(T));
                }
            }
            out[out_count] = .{ .decl_name = decl_z, .godot_name = godot_name };
            out_count += 1;
        }
    }

    // Methods are not automatically discovered in explicit mode, and neither are methods starting with an underscore. Multiple buttons may share an action, but must not take the name of another method.
    for (prop_items) |item| {
        if (item != .property or item.property.getter != .decl) continue;
        const getter = item.property.getter.decl;
        const action = getter.button_method orelse continue;
        // Explicit computed properties can also use method names starting with an underscore; a button must not replace a regular getter.
        var matching_getters: usize = 0;
        for (claims[0..claim_count]) |claim| {
            if (std.mem.eql(u8, claim.godot_name, getter.godot_name)) matching_getters += 1;
        }
        if (matching_getters != 1) @compileError("Button getter conflicts with another property accessor: " ++ getter.godot_name);
        if (matchesAccessorClaim(claims[0..claim_count], getter.decl_name, action) != null)
            @compileError("Button action conflicts with a property accessor: " ++ action);
        for (out[0..out_count]) |prev| {
            if (std.mem.eql(u8, prev.godot_name, action)) {
                if (!std.mem.eql(u8, prev.decl_name, getter.decl_name)) @compileError("Button action conflicts with another method: " ++ action);
                break;
            }
        } else {
            out[out_count] = .{ .decl_name = getter.decl_name, .godot_name = action };
            out_count += 1;
        }
    }
    var trimmed: [out_count]ResolvedMethod = undefined;
    @memcpy(&trimmed, out[0..out_count]);
    const final = trimmed;
    return &final;
}

fn matchesAccessorClaim(
    comptime claims: anytype,
    comptime decl_name: [:0]const u8,
    comptime godot_name: [:0]const u8,
) ?bool {
    for (claims) |claim| {
        if (std.mem.eql(u8, claim.godot_name, godot_name)) {
            if (claim.decl_name) |claimed_decl| {
                return std.mem.eql(u8, claimed_decl, decl_name);
            }
            return false;
        }
    }
    return null;
}

//
// Small Comptime Utilities
//

fn containsString(comptime haystack: []const []const u8, comptime needle: []const u8) bool {
    for (haystack) |item| {
        if (std.mem.eql(u8, item, needle)) return true;
    }
    return false;
}

fn containsSentinelString(comptime haystack: []const [:0]const u8, comptime needle: []const u8) bool {
    for (haystack) |item| {
        if (std.mem.eql(u8, item, needle)) return true;
    }
    return false;
}

fn isIncludedDecl(comptime includes: []const MethodInclude, comptime decl_name: []const u8) bool {
    for (includes) |inc| {
        if (std.mem.eql(u8, inc.decl_name, decl_name)) return true;
    }
    return false;
}

fn assertAllowedKeys(comptime StructType: type, comptime allowed: []const []const u8, comptime context: []const u8) void {
    for (@typeInfo(StructType).@"struct".field_names) |key| {
        if (!containsString(allowed, key)) {
            @compileError("auto_register: unknown key '" ++ key ++ "' in " ++ context);
        }
    }
}

fn isStringType(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => |ptr| switch (ptr.size) {
            .slice => ptr.child == u8,
            .one => switch (@typeInfo(ptr.child)) {
                .array => |arr| arr.child == u8,
                else => false,
            },
            else => false,
        },
        else => false,
    };
}

fn asStringSlice(comptime value: anytype) []const u8 {
    const T = @TypeOf(value);
    if (comptime !isStringType(T)) {
        @compileError("auto_register: expected string literal or []const u8, got " ++ @typeName(T));
    }
    return value[0..];
}

fn toSentinel(comptime text: []const u8) [:0]const u8 {
    var buf: [text.len:0]u8 = undefined;
    @memcpy(buf[0..text.len], text);
    const final = buf;
    return &final;
}

fn sequenceLen(comptime seq: anytype, comptime context: []const u8) usize {
    const T = @TypeOf(seq);
    return switch (@typeInfo(T)) {
        .@"struct" => |s| if (s.is_tuple) s.field_names.len else @compileError("auto_register: " ++ context ++ " must be a tuple, array, or slice"),
        .array => |a| a.len,
        .pointer => |ptr| switch (ptr.size) {
            .slice => seq.len,
            .one => switch (@typeInfo(ptr.child)) {
                .array => |a| a.len,
                .@"struct" => |s| if (s.is_tuple) s.field_names.len else @compileError("auto_register: " ++ context ++ " must be a tuple, array, or slice"),
                else => @compileError("auto_register: " ++ context ++ " must be a tuple, array, or slice"),
            },
            else => @compileError("auto_register: " ++ context ++ " must be a tuple, array, or slice"),
        },
        else => @compileError("auto_register: " ++ context ++ " must be a tuple, array, or slice"),
    };
}

fn sequenceElem(comptime seq: anytype, comptime idx: usize) SequenceElemType(@TypeOf(seq), idx) {
    const T = @TypeOf(seq);
    return switch (@typeInfo(T)) {
        .@"struct" => seq[idx],
        .array => seq[idx],
        .pointer => |ptr| switch (ptr.size) {
            .slice => seq[idx],
            .one => seq.*[idx],
            else => unreachable,
        },
        else => unreachable,
    };
}

fn SequenceElemType(comptime T: type, comptime idx: usize) type {
    return switch (@typeInfo(T)) {
        .@"struct" => |s| s.field_types[idx],
        .array => |a| a.child,
        .pointer => |ptr| switch (ptr.size) {
            .slice => ptr.child,
            .one => SequenceElemType(ptr.child, idx),
            else => unreachable,
        },
        else => unreachable,
    };
}

fn normalizeStringList(comptime raw_list: anytype, comptime context: []const u8) []const [:0]const u8 {
    const ListType = @TypeOf(raw_list);
    if (ListType == []const [:0]const u8) return raw_list;

    const len = sequenceLen(raw_list, context);
    var result: [len][:0]const u8 = undefined;
    for (0..len) |i| {
        result[i] = toSentinel(asStringSlice(sequenceElem(raw_list, i)));
    }
    const final = result;
    return &final;
}

//
// Compile-time rules for declarative properties and methods
//

const test_helpers = struct {
    const String = extern struct {
        raw: usize = 0,
        pub fn fromUtf8(_: []const u8) @This() {
            return .{};
        }
    };
    const Color = extern struct {
        r: f32 = 0,
        g: f32 = 0,
        b: f32 = 0,
        a: f32 = 1,
    };
    const Node = opaque {};
    const MockOwnedString = struct {
        pub const OwnedPayload = String;
        inner: ?String = null,
    };
    const MockOnReady = struct {
        pub const gdzig_onready = struct {};
        path: []const u8,
        value: ?*Node = null,
    };

    const EventRecord = union(enum) {
        group: struct {
            name: []const u8,
            prefix: []const u8,
        },
        subgroup: struct {
            name: []const u8,
            prefix: []const u8,
        },
        property: struct {
            name: []const u8,
            field_name: ?[]const u8,
            getter_name: ?[]const u8,
            setter_name: ?[]const u8,
            hint_kind: HintKind,
            hint_string: []const u8,
            class_name: ?[]const u8,
            usage_bits: u32,
        },
        method: struct {
            decl: []const u8,
            godot: []const u8,
        },
        signal: []const u8,
        enum_type: []const u8,
        flags_type: []const u8,
        union_type: []const u8,
        constant: struct {
            name: []const u8,
            value: ?i64,
        },
    };

    const MockTarget = struct {
        events: [64]EventRecord = undefined,
        len: usize = 0,

        fn push(self: *MockTarget, ev: EventRecord) void {
            self.events[self.len] = ev;
            self.len += 1;
        }

        pub fn addPropertyGroup(self: *MockTarget, name: [:0]const u8, prefix: [:0]const u8) void {
            self.push(.{ .group = .{ .name = name, .prefix = prefix } });
        }

        pub fn addPropertySubgroup(self: *MockTarget, name: [:0]const u8, prefix: [:0]const u8) void {
            self.push(.{ .subgroup = .{ .name = name, .prefix = prefix } });
        }

        pub fn addAutoProperty(self: *MockTarget, comptime prop: ResolvedProperty) void {
            const g_name: ?[]const u8 = switch (prop.getter) {
                .none => null,
                .decl => |d| d.godot_name,
                .field => |f| f.godot_name,
            };
            const s_name: ?[]const u8 = switch (prop.setter) {
                .none => null,
                .decl => |d| d.godot_name,
                .field => |f| f.godot_name,
            };
            self.push(.{
                .property = .{
                    .name = prop.name,
                    .field_name = prop.field_name,
                    .getter_name = g_name,
                    .setter_name = s_name,
                    .hint_kind = prop.hint.kind,
                    .hint_string = prop.hint.hint_string,
                    .class_name = prop.class_name,
                    .usage_bits = @bitCast(prop.usage),
                },
            });
        }

        pub fn addAutoMethod(self: *MockTarget, comptime m: ResolvedMethod) void {
            self.push(.{ .method = .{ .decl = m.decl_name, .godot = m.godot_name } });
        }

        pub fn addSignal(self: *MockTarget, comptime S: type) void {
            self.push(.{ .signal = @typeName(S) });
        }

        pub fn addEnum(self: *MockTarget, comptime E: type) void {
            self.push(.{ .enum_type = @typeName(E) });
        }

        pub fn addFlags(self: *MockTarget, comptime F: type) void {
            self.push(.{ .flags_type = @typeName(F) });
        }

        pub fn addUnion(self: *MockTarget, comptime U: type) void {
            self.push(.{ .union_type = @typeName(U) });
        }

        pub fn addAutoConst(self: *MockTarget, comptime c_spec: ResolvedConstant) void {
            self.push(.{ .constant = .{ .name = c_spec.name, .value = c_spec.value } });
        }

        fn slice(self: *const MockTarget) []const EventRecord {
            return self.events[0..self.len];
        }
    };
};

test "toSnakeCase and makeAccessorDeclName handle camelCase, acronyms, and snake_case" {
    try std.testing.expectEqualStrings("take_damage", toSnakeCase("takeDamage"));
    try std.testing.expectEqualStrings("get_http_response", toSnakeCase("getHTTPResponse"));
    try std.testing.expectEqualStrings("already_snake", toSnakeCase("already_snake"));
    try std.testing.expectEqualStrings("move_speed", toSnakeCase("moveSpeed"));
    try std.testing.expectEqualStrings("x", toSnakeCase("x"));

    try std.testing.expectEqualStrings("getMaxHealth", makeAccessorDeclName("get", "max_health"));
    try std.testing.expectEqualStrings("setMaxHealth", makeAccessorDeclName("set", "max_health"));
    try std.testing.expectEqualStrings("getMoveSpeed", makeAccessorDeclName("get", "moveSpeed"));
    try std.testing.expectEqualStrings("getHp", makeAccessorDeclName("get", "hp"));
}

test "typed Exports registers ordered properties, groups, hints, signals, enums, flags, unions, and auto-discovered methods" {
    const Mode = enum(i32) { idle = 0, run = 1, dash = 4 };
    const Mask = packed struct(u32) {
        solid: bool = false,
        trigger: bool = false,
        _pad: u30 = 0,
    };
    const Action = union(enum) {
        none,
        strike: i64,
    };
    const HealthChanged = struct {
        current: i64,
        max: i64,
    };

    const Hero = struct {
        base: *test_helpers.Node,
        allocator: std.mem.Allocator,
        move_speed: f64 = 10.0,
        health: i64 = 100,
        title: test_helpers.MockOwnedString = .{},
        tint: test_helpers.Color = .{},
        camera: test_helpers.MockOnReady = .{ .path = "Camera" },
        mode: Mode = .idle,
        mask: Mask = .{},
        action: Action = .none,

        pub const MAX_LEVEL: i64 = 99;

        pub const godot_exports: Exports = .{
            .properties = &.{
                .group("Movement", "move_"),
                .prop("move_speed", .{ .hint = .range(0, 100, .{ .step = 0.5, .suffix = "m/s" }) }),
                .group("Combat", ""),
                .prop("health", .{ .hint = .range(0, 999, .{ .step = 1 }) }),
                .subgroup("Status", ""),
                .field("mode"),
                .field("mask"),
                .field("action"),
                .endGroup(),
                .prop("title", .{ .name = "display_title", .hint = .placeholderText("Hero") }),
                .prop("tint", .{ .hint = .colorNoAlpha(), .read_only = true, .usage = .read_only_default }),
                .computed("summary_len", .{ .getter = "getSummaryLen" }),
            },
            .signals = &.{HealthChanged},
            .enums = &.{Mode},
            .flags = &.{Mask},
            .unions = &.{Action},
            .constants = &.{ .named("MAX_LEVEL"), .withValue("EXTRA_CONST", 7) },
            .methods = .{
                .exclude = &.{"internalHelper"},
                .include = &.{.renamed("_customBind", "custom_bind")},
            },
        };

        // Lifecycle / virtual / hot-reload hooks — must be auto-excluded.
        pub fn create() !*@This() {
            unreachable;
        }
        pub fn destroy(_: *@This()) void {}
        pub fn init() void {}
        pub fn deinit(_: *@This()) void {}
        pub fn _enterTree(_: *@This()) void {}
        pub fn _exitTree(_: *@This()) void {}
        pub fn _ready(_: *@This()) void {}
        pub fn _process(_: *@This(), _: f64) void {}
        pub fn _physicsProcess(_: *@This(), _: f64) void {}
        pub fn _input(_: *@This(), _: i64) void {}
        pub fn _notification(_: *@This(), _: i32, _: bool) void {}
        pub fn hotReloadSave(_: *const @This(), _: anytype) void {}
        pub fn hotReloadRestore(_: *@This(), _: anytype) void {}
        pub fn genericHelper(comptime U: type, x: U) U {
            return x;
        }

        // Explicitly excluded helper.
        pub fn internalHelper(_: *@This()) void {}

        // Explicitly included underscore helper with custom Godot name.
        pub fn _customBind(_: *@This()) i64 {
            return 1;
        }

        // Property custom getter/setter (must NOT duplicate in methods!).
        pub fn getHealth(self: *const @This()) i64 {
            return self.health;
        }
        pub fn setHealth(self: *@This(), v: i64) void {
            self.health = v;
        }
        pub fn getSummaryLen(_: *const @This()) i64 {
            return 5;
        }

        // Auto-discovered public methods (instance + static).
        pub fn takeDamage(self: *@This(), amount: i64) i64 {
            self.health -= amount;
            return self.health;
        }
        pub fn maxAllowedLevel() i64 {
            return MAX_LEVEL;
        }
    };

    var target: test_helpers.MockTarget = .{};
    apply(Hero, &target);

    const plan = comptime buildPlan(Hero, null);
    try std.testing.expectEqual(@as(usize, 1), plan.enums.len);
    try std.testing.expectEqual(@as(usize, 1), plan.flags.len);
    try std.testing.expectEqual(@as(usize, 1), plan.unions.len);
    try std.testing.expectEqual(@as(usize, 1), plan.signals.len);
    try std.testing.expectEqual(@as(usize, 2), plan.constants.len);
    try std.testing.expectEqual(@as(usize, 12), plan.property_items.len);

    // Check exact property & group ordering.
    try std.testing.expectEqualStrings("Movement", plan.property_items[0].group.name);
    try std.testing.expectEqualStrings("move_", plan.property_items[0].group.prefix);
    try std.testing.expectEqualStrings("move_speed", plan.property_items[1].property.name);
    try std.testing.expectEqualStrings("0,100,0.5,suffix:m/s", plan.property_items[1].property.hint.hint_string);
    try std.testing.expectEqualStrings("Combat", plan.property_items[2].group.name);

    // Health detected custom getHealth / setHealth decls.
    try std.testing.expectEqualStrings("get_health", plan.property_items[3].property.getter.decl.godot_name);
    try std.testing.expectEqualStrings("set_health", plan.property_items[3].property.setter.decl.godot_name);

    // Subgroup + auto-inferred enum & flags hints.
    try std.testing.expectEqualStrings("Status", plan.property_items[4].subgroup.name);
    try std.testing.expectEqual(HintKind.@"enum", plan.property_items[5].property.hint.kind);
    try std.testing.expectEqualStrings("idle,run,dash:4", plan.property_items[5].property.hint.hint_string);
    try std.testing.expectEqual(HintKind.flags, plan.property_items[6].property.hint.kind);
    try std.testing.expectEqualStrings("solid,trigger", plan.property_items[6].property.hint.hint_string);

    // Custom Godot name on Owned(String) field.
    try std.testing.expectEqualStrings("display_title", plan.property_items[9].property.name);
    try std.testing.expectEqualStrings("title", plan.property_items[9].property.field_name.?);
    try std.testing.expectEqualStrings("get_display_title", plan.property_items[9].property.getter.field.godot_name);

    // Read-only Color with colorNoAlpha.
    try std.testing.expectEqual(HintKind.color_no_alpha, plan.property_items[10].property.hint.kind);
    try std.testing.expect(plan.property_items[10].property.setter == .none);

    // Computed property.
    try std.testing.expectEqualStrings("summary_len", plan.property_items[11].property.name);
    try std.testing.expect(plan.property_items[11].property.field_name == null);
    try std.testing.expectEqualStrings("get_summary_len", plan.property_items[11].property.getter.decl.godot_name);

    // Methods: only `_customBind` (renamed), `takeDamage`, and `maxAllowedLevel`!
    // `getHealth`, `setHealth`, `getSummaryLen` are deduplicated because properties bound them.
    // All lifecycle/virtual/excluded/generic hooks are absent.
    try std.testing.expectEqual(@as(usize, 3), plan.methods.len);
    try std.testing.expectEqualStrings("custom_bind", plan.methods[0].godot_name);
    try std.testing.expectEqualStrings("take_damage", plan.methods[1].godot_name);
    try std.testing.expectEqualStrings("max_allowed_level", plan.methods[2].godot_name);
    try std.testing.expect(target.slice().len > 15);
}

test "anonymous godot_exports literal and zero-metadata class work seamlessly" {
    const Kind = enum(i32) { a = 0, b = 1 };
    const PingSignal = struct {
        value: i64,
    };

    const AnonClass = struct {
        base: *test_helpers.Node,
        hp: i64 = 10,
        kind: Kind = .a,

        pub const LIMIT: i64 = 50;

        pub const godot_exports = .{
            .properties = .{
                .{ .group = "Stats" },
                .{ .field = "hp", .hint = Hint.range(0, 50, .{ .step = 1 }), .usage = .default },
                "kind",
            },
            .signals = .{PingSignal},
            .enums = .{Kind},
            .constants = .{"LIMIT"},
            .methods = .{
                .mode = .explicit,
                .include = .{"ping"},
            },
        };

        pub fn create() !*@This() {
            unreachable;
        }
        pub fn destroy(_: *@This()) void {}
        pub fn ping(_: *@This()) i64 {
            return 1;
        }
        pub fn skippedBecauseExplicit(_: *@This()) void {}
    };

    const plan = comptime buildPlan(AnonClass, null);
    try std.testing.expectEqual(@as(usize, 3), plan.property_items.len);
    try std.testing.expectEqualStrings("Stats", plan.property_items[0].group.name);
    try std.testing.expectEqualStrings("", plan.property_items[0].group.prefix);
    try std.testing.expectEqualStrings("hp", plan.property_items[1].property.name);
    try std.testing.expectEqualStrings("kind", plan.property_items[2].property.name);
    try std.testing.expectEqual(HintKind.@"enum", plan.property_items[2].property.hint.kind);
    try std.testing.expectEqual(@as(usize, 1), plan.methods.len);
    try std.testing.expectEqualStrings("ping", plan.methods[0].godot_name);

    // Class without godot_exports still auto-discovers public methods cleanly.
    const PlainClass = struct {
        base: *test_helpers.Node,

        pub fn create() !*@This() {
            unreachable;
        }
        pub fn destroy(_: *@This()) void {}
        pub fn _ready(_: *@This()) void {}
        pub fn computeScore(_: *@This(), x: i64) i64 {
            return x * 2;
        }
    };

    const plain_plan = comptime buildPlan(PlainClass, null);
    try std.testing.expectEqual(@as(usize, 0), plain_plan.property_items.len);
    try std.testing.expectEqual(@as(usize, 1), plain_plan.methods.len);
    try std.testing.expectEqualStrings("compute_score", plain_plan.methods[0].godot_name);
}

test "auto_register handles camelCase fields, auto_hint opt-out, indexed properties, explicit accessors, custom converter, and .none methods" {
    const Mode = enum(i32) { a = 0, b = 1 };
    const MockGodotUsage = packed struct(u32) {
        @"0": bool = false,
        storage: bool = true,
        editor: bool = false,
        _rest: u29 = 0,
    };

    const CustomConverter = struct {
        fn convert(comptime decl_name: [:0]const u8) [:0]const u8 {
            if (std.mem.eql(u8, decl_name, "getNode2d")) return "get_node_2d";
            return toSnakeCase(decl_name);
        }
    };

    const EdgeClass = struct {
        base: *test_helpers.Node,
        moveSpeed: f64 = 1.0,
        rawMode: Mode = .a,
        slots: [2]i64 = .{ 10, 20 },

        pub const godot_exports = .{
            .properties = .{
                "moveSpeed",
                .{ .field = "rawMode", .auto_hint = false, .usage = MockGodotUsage{ .storage = true, .editor = false } },
                .{ .subgroup = "Slots", .prefix = "slot_" },
                .{ .name = "slot_0", .getter = "getSlot", .setter = "setSlot", .index = 0 },
                .{ .subgroup = "", .prefix = "" },
            },
            .methods = .{
                .mode = .auto,
                .include = .{.{ .decl_name = "getNode2d" }},
            },
        };

        pub fn create() !*@This() {
            unreachable;
        }
        pub fn destroy(_: *@This()) void {}
        pub fn getSlot(self: *const @This(), idx: i64) i64 {
            return self.slots[@intCast(idx)];
        }
        pub fn setSlot(self: *@This(), idx: i64, val: i64) void {
            self.slots[@intCast(idx)] = val;
        }
        pub fn getNode2d(_: *const @This()) i64 {
            return 2;
        }
    };

    validate(EdgeClass);
    const plan = comptime buildPlan(EdgeClass, CustomConverter.convert);
    try std.testing.expectEqual(@as(usize, 5), plan.property_items.len);

    // camelCase field auto-converts to snake_case property name.
    try std.testing.expectEqualStrings("move_speed", plan.property_items[0].property.name);
    try std.testing.expectEqualStrings("moveSpeed", plan.property_items[0].property.field_name.?);
    try std.testing.expectEqualStrings("get_move_speed", plan.property_items[0].property.getter.field.godot_name);

    // auto_hint = false disables enum inference and honors packed(u32) usage.
    try std.testing.expectEqual(HintKind.none, plan.property_items[1].property.hint.kind);
    try std.testing.expectEqual(@as(u32, 2), @as(u32, @bitCast(plan.property_items[1].property.usage)));

    // Indexed computed property + subgroup close.
    try std.testing.expectEqualStrings("Slots", plan.property_items[2].subgroup.name);
    try std.testing.expectEqualStrings("slot_", plan.property_items[2].subgroup.prefix);
    try std.testing.expectEqual(@as(?i64, 0), plan.property_items[3].property.index);
    try std.testing.expectEqualStrings("get_slot", plan.property_items[3].property.getter.decl.godot_name);
    try std.testing.expectEqualStrings("set_slot", plan.property_items[3].property.setter.decl.godot_name);
    try std.testing.expectEqualStrings("", plan.property_items[4].subgroup.name);

    // Custom converter applied; getSlot/setSlot deduplicated because slot_0 claimed them.
    try std.testing.expectEqual(@as(usize, 1), plan.methods.len);
    try std.testing.expectEqualStrings("get_node_2d", plan.methods[0].godot_name);

    // .methods = .none disables standalone method registration.
    const NoMethods = struct {
        base: *test_helpers.Node,
        pub const godot_exports: Exports = .{ .methods = .none };
        pub fn create() !*@This() {
            unreachable;
        }
        pub fn destroy(_: *@This()) void {}
        pub fn ignoredPublic(_: *@This()) void {}
    };
    const none_plan = comptime buildPlan(NoMethods, null);
    try std.testing.expectEqual(@as(usize, 0), none_plan.methods.len);
}

test "short-name duplicate detection catches cross-module signal, enum, flags, union, and constant collisions" {
    const ModA = struct {
        pub const HealthChanged = struct {
            v: i64,
        };
        pub const Mode = enum(i32) { idle = 0, run = 1 };
        pub const MaskA = packed struct(u32) {
            shared_bit: bool = false,
            _pad: u31 = 0,
        };
        pub const ActionA = union(enum) {
            idle,
            strike: i32,
        };
    };
    const ModB = struct {
        pub const HealthChanged = struct {
            x: i64,
        };
        pub const Mode = enum(i32) { walk = 0, swim = 1 };
        pub const OtherEnum = enum(i32) { run = 0, jump = 1 };
        pub const MaskB = packed struct(u32) {
            shared_bit: bool = false,
            _pad: u31 = 0,
        };
        pub const UniqueEnum = enum(i32) { alpha = 0, beta = 1 };
        pub const UniqueUnion = union(enum) {
            point_scored: f64,
            rally,
        };
    };
    const PointScored = struct {
        to_player: bool,
    };

    // Cross-module signals with identical short names collide on final Godot name.
    try std.testing.expectEqualStrings(
        "health_changed",
        checkDuplicateSignalNames(&.{ ModA.HealthChanged, ModB.HealthChanged }, null).?,
    );
    try std.testing.expect(checkDuplicateSignalNames(&.{ ModA.HealthChanged, PointScored }, null) == null);

    // Cross-module enums with identical short type names collide.
    try std.testing.expectEqualStrings(
        "Mode",
        checkConstantNamespaceCollision(&.{ ModA.Mode, ModB.Mode }, &.{}, &.{}, &.{}).?,
    );
    // Distinct enum types with overlapping member constant names collide in ClassDB.
    try std.testing.expectEqualStrings(
        "run",
        checkConstantNamespaceCollision(&.{ ModA.Mode, ModB.OtherEnum }, &.{}, &.{}, &.{}).?,
    );
    // Flags bit name collision across two packed structs.
    try std.testing.expectEqualStrings(
        "shared_bit",
        checkConstantNamespaceCollision(&.{}, &.{ ModA.MaskA, ModB.MaskB }, &.{}, &.{}).?,
    );
    // Union tag colliding with enum member name.
    try std.testing.expectEqualStrings(
        "idle",
        checkConstantNamespaceCollision(&.{ModA.Mode}, &.{}, &.{ModA.ActionA}, &.{}).?,
    );
    // Standalone constant colliding with enum member name.
    try std.testing.expectEqualStrings(
        "idle",
        checkConstantNamespaceCollision(&.{ModA.Mode}, &.{}, &.{}, &.{.withValue("idle", 9)}).?,
    );
    // Unique enums/unions/constants pass, and union tag matching signal name (e.g. point_scored) is allowed for post-rename compatibility.
    try std.testing.expect(checkConstantNamespaceCollision(&.{ModB.UniqueEnum}, &.{ModA.MaskA}, &.{ModB.UniqueUnion}, &.{.withValue("LIMIT", 7)}) == null);
}

test "recursive Allocator and OnReady rejection catches pointers, optionals, and Owned wrappers" {
    const OwnedAlloc = struct {
        pub const OwnedPayload = std.mem.Allocator;
    };
    const OwnedPtrAlloc = struct {
        pub const OwnedPayload = ?*const std.mem.Allocator;
    };
    const OwnedOnReady = struct {
        pub const OwnedPayload = test_helpers.MockOnReady;
    };

    try std.testing.expect(!isExportableFieldType(std.mem.Allocator));
    try std.testing.expect(!isExportableFieldType(*std.mem.Allocator));
    try std.testing.expect(!isExportableFieldType(*const std.mem.Allocator));
    try std.testing.expect(!isExportableFieldType(?std.mem.Allocator));
    try std.testing.expect(!isExportableFieldType(?*std.mem.Allocator));
    try std.testing.expect(!isExportableFieldType(?*const std.mem.Allocator));
    try std.testing.expect(!isExportableFieldType(OwnedAlloc));
    try std.testing.expect(!isExportableFieldType(OwnedPtrAlloc));

    try std.testing.expect(!isExportableFieldType(test_helpers.MockOnReady));
    try std.testing.expect(!isExportableFieldType(?test_helpers.MockOnReady));
    try std.testing.expect(!isExportableFieldType(*test_helpers.MockOnReady));
    try std.testing.expect(!isExportableFieldType(OwnedOnReady));

    try std.testing.expect(isExportableFieldType(i64));
    try std.testing.expect(isExportableFieldType(test_helpers.MockOwnedString));
    try std.testing.expect(isExportableFieldType(?*test_helpers.Node));
}

test "compile-time getter and setter signature validator accepts valid accessors and flags mismatches" {
    const Other = struct {
        x: i64 = 0,
    };
    const Probe = struct {
        pub fn getOk(_: *const @This()) i64 {
            return 1;
        }
        pub fn getErrUnion(_: *const @This()) !i64 {
            return 1;
        }
        pub fn setOk(_: *@This(), _: i64) void {}
        pub fn setErrUnion(_: *@This(), _: i64) !void {}
        pub fn getIdx(_: *const @This(), _: i64) f64 {
            return 0.0;
        }
        pub fn setIdx(_: *@This(), _: i64, _: f64) void {}

        // Invalid signatures:
        pub fn getVoid(_: *const @This()) void {}
        pub fn getStatic() i64 {
            return 0;
        }
        pub fn getWrongReceiver(_: *const Other) i64 {
            return 0;
        }
        pub fn getWrongType(_: *const @This()) f64 {
            return 0.0;
        }
        pub fn getExtraParam(_: *const @This(), _: i64) i64 {
            return 0;
        }
        pub fn setNonVoid(_: *@This(), _: i64) i64 {
            return 0;
        }
        pub fn setWrongParamType(_: *@This(), _: f64) void {}
        pub fn setMissingValue(_: *@This()) void {}
        pub fn setIdxNonInt(_: *@This(), _: f64, _: i64) void {}
    };

    try std.testing.expect(checkGetterSignature(Probe, "getOk", i64, false) == null);
    try std.testing.expect(checkGetterSignature(Probe, "getErrUnion", i64, false) == null);
    try std.testing.expect(checkSetterSignature(Probe, "setOk", i64, false) == null);
    try std.testing.expect(checkSetterSignature(Probe, "setErrUnion", i64, false) == null);
    try std.testing.expect(checkGetterSignature(Probe, "getIdx", f64, true) == null);
    try std.testing.expect(checkSetterSignature(Probe, "setIdx", f64, true) == null);

    try std.testing.expect(checkGetterSignature(Probe, "getVoid", i64, false) != null);
    try std.testing.expect(checkGetterSignature(Probe, "getStatic", i64, false) != null);
    try std.testing.expect(checkGetterSignature(Probe, "getWrongReceiver", i64, false) != null);
    try std.testing.expect(checkGetterSignature(Probe, "getWrongType", i64, false) != null);
    try std.testing.expect(checkGetterSignature(Probe, "getExtraParam", i64, false) != null);
    try std.testing.expect(checkSetterSignature(Probe, "setNonVoid", i64, false) != null);
    try std.testing.expect(checkSetterSignature(Probe, "setWrongParamType", i64, false) != null);
    try std.testing.expect(checkSetterSignature(Probe, "setMissingValue", i64, false) != null);
    try std.testing.expect(checkSetterSignature(Probe, "setIdxNonInt", i64, true) != null);
}

test "Ref(T) declarative field exports infer resource hints, class names, reject illegal forms, and preserve refcount semantics" {
    const Object = opaque {};
    const RefCounted = opaque {
        pub const Base = Object;
    };
    const Resource = opaque {
        pub const Base = RefCounted;
    };
    const Texture2d = opaque {
        pub const Base = Resource;
        pub const api_name: [:0]const u8 = "Texture2D";
    };
    const GltfDocument = opaque {
        pub const Base = Resource;
        pub const api_name: [:0]const u8 = "GLTFDocument";
    };
    const Node = opaque {
        pub const Base = Object;
    };
    const CustomResource = struct {
        base: *Resource,
        refs: i32 = 1,
        destroyed: bool = false,
        pub fn reference(self: *@This()) bool {
            self.refs += 1;
            return true;
        }
        pub fn unreference(self: *@This()) bool {
            self.refs -= 1;
            return self.refs == 0;
        }
        pub fn destroy(self: *@This()) void {
            self.destroyed = true;
        }
    };
    const NonGodotRef = struct {
        refs: i32 = 1,
        pub fn reference(self: *@This()) bool {
            self.refs += 1;
            return true;
        }
        pub fn unreference(self: *@This()) bool {
            self.refs -= 1;
            return self.refs == 0;
        }
        pub fn destroy(_: *@This()) void {}
    };

    const MockRef = struct {
        fn Type(comptime T: type) type {
            return struct {
                pub const Target = T;
                ptr: ?*T = null,
                pub const empty: @This() = .{ .ptr = null };
                pub fn getOptional(self: *const @This()) ?*T {
                    return self.ptr;
                }
                pub fn replaceRetain(self: *@This(), new_ptr: ?*T) void {
                    if (self.ptr == new_ptr) return;
                    if (new_ptr) |p| _ = p.reference();
                    const old = self.ptr;
                    self.ptr = new_ptr;
                    if (old) |p| {
                        if (p.unreference()) p.destroy();
                    }
                }
            };
        }
    }.Type;

    const OwnedRef = struct {
        pub const OwnedPayload = MockRef(Texture2d);
    };

    // 1. Compile-time boundary checks for invalid wrappers and non-RefCounted targets
    try std.testing.expectEqualStrings("Owned(Ref)", forbiddenFieldKind(OwnedRef).?);
    try std.testing.expectEqualStrings("?Ref", forbiddenFieldKind(?MockRef(Texture2d)).?);
    try std.testing.expectEqualStrings("*Ref", forbiddenFieldKind(*MockRef(Texture2d)).?);
    try std.testing.expectEqualStrings("*Ref", forbiddenFieldKind(*const MockRef(Texture2d)).?);
    try std.testing.expectEqualStrings("non-RefCounted Ref target", forbiddenFieldKind(MockRef(NonGodotRef)).?);
    try std.testing.expectEqualStrings("non-RefCounted Ref target", forbiddenFieldKind(MockRef(Node)).?);
    try std.testing.expect(!isExportableFieldType(OwnedRef));
    try std.testing.expect(!isExportableFieldType(?MockRef(Resource)));
    try std.testing.expect(!isExportableFieldType(*MockRef(Resource)));
    try std.testing.expect(!isExportableFieldType(MockRef(NonGodotRef)));
    try std.testing.expect(isExportableFieldType(MockRef(Resource)));
    try std.testing.expect(isExportableFieldType(MockRef(Texture2d)));
    try std.testing.expect(isExportableFieldType(MockRef(CustomResource)));
    try std.testing.expect(isExportableFieldType(MockRef(RefCounted)));

    // 2. Declarative export plan and automatic metadata inference
    const AssetHolder = struct {
        base: *Node,
        icon: MockRef(Texture2d) = .empty,
        gltf_doc: MockRef(GltfDocument) = .empty,
        custom_res: MockRef(CustomResource) = .empty,
        raw_rc: MockRef(RefCounted) = .empty,
        narrowed: MockRef(Resource) = .empty,
        no_hint_tex: MockRef(Texture2d) = .empty,
        ro_tex: MockRef(Texture2d) = .empty,
        custom_accessor_tex: MockRef(Texture2d) = .empty,

        pub const godot_exports: Exports = .{
            .properties = &.{
                .field("icon"),
                .field("gltf_doc"),
                .field("custom_res"),
                .field("raw_rc"),
                .prop("narrowed", .{ .hint = .resourceType("ImageTexture"), .class_name = "ImageTexture" }),
                .prop("no_hint_tex", .{ .auto_hint = false }),
                .prop("ro_tex", .{ .read_only = true, .usage = .read_only_default }),
                .field("custom_accessor_tex"),
            },
        };

        pub fn create() !*@This() {
            unreachable;
        }
        pub fn destroy(_: *@This()) void {}

        // A custom accessor automatically matches the unwrapped ?*Texture2d, not MockRef(Texture2d)
        pub fn getCustomAccessorTex(self: *const @This()) ?*Texture2d {
            return self.custom_accessor_tex.getOptional();
        }
        pub fn setCustomAccessorTex(self: *@This(), v: ?*Texture2d) void {
            self.custom_accessor_tex.ptr = v;
        }
        // A wrong return-type signature (returning the Ref wrapper directly) is rejected by signature validation
        pub fn badGetRef(self: *const @This()) MockRef(Texture2d) {
            return self.icon;
        }
        pub fn badSetRef(self: *@This(), v: MockRef(Texture2d)) void {
            self.icon = v;
        }
    };

    var target: test_helpers.MockTarget = .{};
    apply(AssetHolder, &target);
    const plan = comptime buildPlan(AssetHolder, null);
    try std.testing.expectEqual(@as(usize, 8), plan.property_items.len);

    // icon: Ref(Texture2d) -> resource_type("Texture2D") + class_name("Texture2D") + field accessor
    const p_icon = plan.property_items[0].property;
    try std.testing.expectEqual(HintKind.resource_type, p_icon.hint.kind);
    try std.testing.expectEqualStrings("Texture2D", p_icon.hint.hint_string);
    try std.testing.expectEqualStrings("Texture2D", p_icon.class_name.?);
    try std.testing.expectEqualStrings("get_icon", p_icon.getter.field.godot_name);
    try std.testing.expectEqualStrings("set_icon", p_icon.setter.field.godot_name);

    // gltf_doc: Ref(GltfDocument) -> api_name "GLTFDocument"
    const p_gltf = plan.property_items[1].property;
    try std.testing.expectEqual(HintKind.resource_type, p_gltf.hint.kind);
    try std.testing.expectEqualStrings("GLTFDocument", p_gltf.hint.hint_string);
    try std.testing.expectEqualStrings("GLTFDocument", p_gltf.class_name.?);

    // custom_res: Ref(CustomResource) -> resource_type("CustomResource") + class_name("CustomResource")
    const p_custom = plan.property_items[2].property;
    try std.testing.expectEqual(HintKind.resource_type, p_custom.hint.kind);
    try std.testing.expectEqualStrings("CustomResource", p_custom.hint.hint_string);
    try std.testing.expectEqualStrings("CustomResource", p_custom.class_name.?);

    // raw_rc: Ref(RefCounted) that is not a Resource -> hint=.none + class_name="RefCounted"
    const p_rc = plan.property_items[3].property;
    try std.testing.expectEqual(HintKind.none, p_rc.hint.kind);
    try std.testing.expectEqualStrings("", p_rc.hint.hint_string);
    try std.testing.expectEqualStrings("RefCounted", p_rc.class_name.?);

    // narrowed: explicit hint and class_name overrides take precedence
    const p_narrow = plan.property_items[4].property;
    try std.testing.expectEqual(HintKind.resource_type, p_narrow.hint.kind);
    try std.testing.expectEqualStrings("ImageTexture", p_narrow.hint.hint_string);
    try std.testing.expectEqualStrings("ImageTexture", p_narrow.class_name.?);

    // no_hint_tex: auto_hint=false disables hint inference but keeps class_name
    const p_nohint = plan.property_items[5].property;
    try std.testing.expectEqual(HintKind.none, p_nohint.hint.kind);
    try std.testing.expectEqualStrings("Texture2D", p_nohint.class_name.?);

    // ro_tex: read_only=true registers only the getter
    const p_ro = plan.property_items[6].property;
    try std.testing.expect(p_ro.setter == .none);
    try std.testing.expectEqualStrings("Texture2D", p_ro.class_name.?);

    // custom_accessor_tex: custom accessors are deduplicated and do not appear in the standalone method list
    const p_acc = plan.property_items[7].property;
    try std.testing.expectEqualStrings("get_custom_accessor_tex", p_acc.getter.decl.godot_name);
    try std.testing.expectEqualStrings("set_custom_accessor_tex", p_acc.setter.decl.godot_name);
    try std.testing.expect(checkGetterSignature(AssetHolder, "badGetRef", ?*Texture2d, false) != null);
    try std.testing.expect(checkSetterSignature(AssetHolder, "badSetRef", ?*Texture2d, false) != null);

    // Check the real metadata events that apply emits to the target registrar
    try std.testing.expectEqualStrings("Texture2D", target.slice()[0].property.class_name.?);
    try std.testing.expectEqualStrings("GLTFDocument", target.slice()[1].property.class_name.?);
    try std.testing.expectEqualStrings("RefCounted", target.slice()[3].property.class_name.?);

    // 3. Observe reference-count behavior: simulate field getter/setter (retain a borrowed argument, keep self-assignment alive, increment before decrement on replacement, destroy on clear)
    var res_a: CustomResource = .{ .base = undefined };
    var res_b: CustomResource = .{ .base = undefined };
    var holder: AssetHolder = .{ .base = undefined };
    try std.testing.expectEqual(@as(?*CustomResource, null), holder.custom_res.getOptional());

    // Simulate the setter receiving a borrowed external res_a (refs: 1 -> 2); after the external borrow is released, the field owns it exclusively (refs: 1)
    holder.custom_res.replaceRetain(&res_a);
    try std.testing.expectEqual(@as(i32, 2), res_a.refs);
    try std.testing.expect(!res_a.unreference());
    try std.testing.expectEqual(@as(i32, 1), res_a.refs);

    // Simulate the getter returning an owned copy (refs: 1 -> 2); after the caller destroys the returned Variant, it returns to 1
    const got_a = holder.custom_res.getOptional().?;
    _ = got_a.reference();
    try std.testing.expectEqual(@as(i32, 2), res_a.refs);
    try std.testing.expect(!got_a.unreference());
    try std.testing.expectEqual(@as(i32, 1), res_a.refs);

    // Self-assignment and replacement with res_b (res_a drops to zero and is destroyed, and res_b takes over the reference)
    holder.custom_res.replaceRetain(&res_a);
    try std.testing.expectEqual(@as(i32, 1), res_a.refs);
    try std.testing.expect(!res_a.destroyed);
    holder.custom_res.replaceRetain(&res_b);
    try std.testing.expect(res_a.destroyed);
    try std.testing.expectEqual(@as(i32, 2), res_b.refs);
    try std.testing.expect(!res_b.unreference());
    holder.custom_res.replaceRetain(null);
    try std.testing.expect(res_b.destroyed);
    try std.testing.expectEqual(@as(?*CustomResource, null), holder.custom_res.getOptional());
}

test "aliased methods preserve parameter names, trailing defaults, and button order" {
    const Actions = struct {
        const Self = @This();
        pub const godot_exports: Exports = .{
            .properties = &.{
                .group("Panel", ""),
                .toolButton("resetAll", .{ .text = "Reset", .icon = "Reload" }),
                .toolButton("resetAll", .{ .name = "again", .text = "Retry" }),
            },
            .methods = .{
                .mode = .explicit,
                .include = &.{
                    .renamed("resetAll", "do_reset"),
                    .{ .decl_name = "add", .name = "plus", .arg_names = &.{ "base", "step" }, .defaults = normalizeDefaults(.{3}) },
                    .withDefaults("scale", .{ 1.25, true }),
                },
            },
        };
        pub fn resetAll(_: *Self) void {}
        pub fn add(_: *const Self, n: i64, delta: u8) i64 {
            return n + delta;
        }
        pub fn scale(x: f32, enabled: bool) f32 {
            return if (enabled) x else 0;
        }
    };
    const plan = comptime buildPlan(Actions, null);
    try std.testing.expectEqual(3, plan.methods.len);
    try std.testing.expectEqualStrings("step", plan.methods[1].arg_names[1]);
    try std.testing.expectEqualStrings("plus", plan.methods[1].godot_name);
    try std.testing.expectEqual(3, plan.methods[1].defaults[0].int);
    try std.testing.expectEqual(1.25, plan.methods[2].defaults[0].float);
    try std.testing.expect(plan.methods[2].defaults[1].boolean);
    const button = plan.property_items[1].property;
    try std.testing.expectEqualStrings("do_reset_button", button.name);
    try std.testing.expectEqualStrings("do_reset", button.getter.decl.button_method.?);
    try std.testing.expectEqualStrings("_get_do_reset_button", button.getter.decl.godot_name);
    try std.testing.expect(button.setter == .none and !button.usage.storage and button.usage.editor);
    try std.testing.expect(button.hint.kind == .tool_button);
    try std.testing.expectEqualStrings("Reset,Reload", button.hint.hint_string);
    try std.testing.expectEqualStrings("Retry", plan.property_items[2].property.hint.hint_string);
}

test "anonymous declarations add actions not otherwise listed in explicit mode and leave regular methods unchanged" {
    const Actions = struct {
        pub const godot_exports = .{
            .properties = .{.{ .tool_button = "rebuild", .name = "bake", .text = "Rebuild" }},
            .methods = .{
                .mode = .explicit,
                .include = .{.{ .decl_name = "run", .defaults = .{ -2, false } }},
            },
        };
        pub fn rebuild(_: *@This()) !void {}
        pub fn run(_: *@This(), _: i16, _: bool) void {}
        pub fn ignored(_: *@This()) void {}
    };
    const plan = comptime buildPlan(Actions, null);
    try std.testing.expectEqual(2, plan.methods.len);
    try std.testing.expectEqual(-2, plan.methods[0].defaults[0].int);
    try std.testing.expect(!plan.methods[0].defaults[1].boolean);
    try std.testing.expectEqualStrings("rebuild", plan.methods[1].decl_name);
    try std.testing.expectEqualStrings("bake", plan.property_items[0].property.name);
}

test "buttons reject undefined, static, parameterized, value-returning, and generic methods" {
    const Actions = struct {
        pub fn valid(_: *const @This()) void {}
        pub fn static() void {}
        pub fn argument(_: *@This(), _: bool) void {}
        pub fn result(_: *@This()) i32 {
            return 1;
        }
        pub fn generic(_: *@This(), _: anytype) void {}
    };
    try std.testing.expect(checkButtonSignature(Actions, "valid") == null);
    inline for (.{ "missing", "static", "argument", "result", "generic" }) |name| {
        try std.testing.expect(checkButtonSignature(Actions, name) != null);
    }
}

const std = @import("std");

const default_arguments = @import("default_arguments.zig");
pub const DefaultArgument = default_arguments.Value;

pub const property_hint = @import("property_hint.zig");
pub const Hint = property_hint.Hint;
pub const HintKind = property_hint.HintKind;
pub const UsageFlags = property_hint.UsageFlags;
