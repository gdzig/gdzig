//! Type-safe, comptime-evaluable `PropertyHint` and `PropertyUsageFlags`
//! convenience builders for Godot's Inspector.
//!
//! This module is standalone (depending only on `std`) so it can be unit-tested
//! directly with `zig test` and evaluated at comptime inside declarative
//! `godot_exports` metadata without runtime `String` allocations.
//!
//! All `HintKind` integer discriminants and `UsageFlags` bit positions match
//! Godot 4's `PropertyHint` / `PropertyUsageFlags` ABI verbatim, and convert
//! cleanly to `gdzig.global.PropertyHint`, `gdzig.global.PropertyUsageFlags`,
//! and `gdzig.class.ClassDb.PropertyInfo`.

/// Godot 4 `PropertyHint` discriminant values (`enum(i32)`).
///
/// Non-exhaustive to allow forward compatibility with custom or future Godot
/// hint codes via `Hint.fromRaw`.
pub const HintKind = enum(i32) {
    none = 0,
    range = 1,
    @"enum" = 2,
    enum_suggestion = 3,
    exp_easing = 4,
    link = 5,
    flags = 6,
    layers_2d_render = 7,
    layers_2d_physics = 8,
    layers_2d_navigation = 9,
    layers_3d_render = 10,
    layers_3d_physics = 11,
    layers_3d_navigation = 12,
    file = 13,
    dir = 14,
    global_file = 15,
    global_dir = 16,
    resource_type = 17,
    multiline_text = 18,
    expression = 19,
    placeholder_text = 20,
    color_no_alpha = 21,
    object_id = 22,
    type_string = 23,
    node_path_to_edited_node = 24,
    object_too_big = 25,
    node_path_valid_types = 26,
    save_file = 27,
    global_save_file = 28,
    int_is_objectid = 29,
    int_is_pointer = 30,
    array_type = 31,
    locale_id = 32,
    localizable_string = 33,
    node_type = 34,
    hide_quaternion_edit = 35,
    password = 36,
    layers_avoidance = 37,
    dictionary_type = 38,
    tool_button = 39,
    oneshot = 40,
    group_enable = 42,
    input_name = 43,
    file_path = 44,
    _,
};

/// Godot 4 `PropertyUsageFlags` bitmask with exact 32-bit ABI layout.
pub const UsageFlags = packed struct(u32) {
    _bit0: bool = false,
    storage: bool = true,
    editor: bool = true,
    internal: bool = false,
    checkable: bool = false,
    checked: bool = false,
    group: bool = false,
    category: bool = false,
    subgroup: bool = false,
    class_is_bitfield: bool = false,
    no_instance_state: bool = false,
    restart_if_changed: bool = false,
    script_variable: bool = false,
    store_if_null: bool = false,
    update_all_if_modified: bool = false,
    script_default_value: bool = false,
    class_is_enum: bool = false,
    nil_is_variant: bool = false,
    array: bool = false,
    always_duplicate: bool = false,
    never_duplicate: bool = false,
    high_end_gfx: bool = false,
    node_path_from_scene_root: bool = false,
    resource_not_persistent: bool = false,
    keying_increments: bool = false,
    deferred_set_resource: bool = false,
    editor_instantiate_object: bool = false,
    editor_basic_setting: bool = false,
    read_only: bool = false,
    secret: bool = false,
    _pad: u2 = 0,

    /// Neither stored nor displayed in the Inspector.
    pub const none: UsageFlags = @bitCast(@as(u32, 0));
    /// Stored in scenes/resources and shown in the Inspector (`storage | editor`).
    pub const default: UsageFlags = .{};
    /// Stored in scenes/resources without showing in the Inspector (`storage`).
    pub const no_editor: UsageFlags = .{ .storage = true, .editor = false };
    /// Shown in the Inspector without serializing to disk (`editor`).
    pub const editor_only: UsageFlags = .{ .storage = false, .editor = true };
    /// Stored and shown in the Inspector as read-only (`storage | editor | read_only`).
    pub const read_only_default: UsageFlags = .{ .storage = true, .editor = true, .read_only = true };

    /// Converts to any 32-bit packed struct (such as `gdzig.global.PropertyUsageFlags`).
    pub fn toGodot(self: UsageFlags, comptime GodotUsageFlags: type) GodotUsageFlags {
        const raw_bits: u32 = @bitCast(self);
        return @bitCast(raw_bits);
    }

    /// Converts from `UsageFlags`, `gdzig.global.PropertyUsageFlags`, or a raw `u32`.
    pub fn fromGodot(raw_flags: anytype) UsageFlags {
        const T = @TypeOf(raw_flags);
        if (T == UsageFlags) return raw_flags;
        if (T == u32 or T == comptime_int) return @bitCast(@as(u32, raw_flags));
        if (@typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".backing_integer == u32) {
            const raw_bits: u32 = @bitCast(raw_flags);
            return @bitCast(raw_bits);
        }
        @compileError("UsageFlags.fromGodot expects UsageFlags, PropertyUsageFlags (packed struct(u32)), or u32, got " ++ @typeName(T));
    }
};

/// Options for `Hint.range` and `Hint.expRange`.
pub const RangeOptions = struct {
    /// Increment step for the Inspector spinbox/slider. Must be `> 0` when set.
    step: ?comptime_float = null,
    /// Allow manual input greater than `max`.
    or_greater: bool = false,
    /// Allow manual input less than `min`.
    or_less: bool = false,
    /// Use exponential slider scaling (`exp` keyword).
    exp: bool = false,
    /// Edit radian values as degrees in the Inspector.
    radians_as_degrees: bool = false,
    /// Hint that the value represents degrees.
    degrees: bool = false,
    /// Prefer showing a slider for integer properties.
    prefer_slider: bool = false,
    /// Hide slider and up/down spinbox arrows.
    hide_control: bool = false,
    /// Unit suffix displayed next to the value (e.g. `"px/s"`, `"m"`, `"%"`).
    suffix: ?[]const u8 = null,
};

/// Options for `Hint.expEasing`.
pub const ExpEasingOptions = struct {
    /// Flip the easing curve horizontally.
    attenuation: bool = false,
    /// Restrict easing to positive values only.
    positive_only: bool = false,
};

/// Options for `Hint.multilineTextWith`.
pub const MultilineTextOptions = struct {
    /// Use a monospaced font in the Inspector text box.
    monospace: bool = false,
    /// Disable line wrapping and scroll horizontally instead.
    no_wrap: bool = false,
};

/// Options for `Hint.groupEnable`.
pub const GroupEnableOptions = struct {
    /// Keep sibling group properties visible when the checkbox is unchecked.
    checkbox_only: bool = false,
};

/// Options for `Hint.inputName`.
pub const InputNameOptions = struct {
    /// Include built-in Godot input actions in the selector.
    show_builtin: bool = false,
    /// Allow typing arbitrary action names not present in the Input Map.
    loose_mode: bool = false,
};

/// Comptime-friendly Inspector property hint specification.
///
/// Combines a Godot `PropertyHint` enum value with its formatted `hint_string`
/// without heap allocation, and converts seamlessly to `gdzig.global.PropertyHint`
/// and `gdzig.class.ClassDb.PropertyInfo`.
pub const Hint = struct {
    kind: HintKind = .none,
    hint_string: [:0]const u8 = "",
    /// Set by `custom` / `fromRaw` to bypass static field-type compatibility checks.
    skip_type_check: bool = false,

    /// No Inspector hint.
    pub const none: Hint = .{};

    /// Numeric slider/spinbox range hint (`PROPERTY_HINT_RANGE`).
    ///
    /// Validates at compile time that `min`, `max` and `step` are finite,
    /// `min <= max`, `step > 0`, and that the suffix contains no `,`.
    pub fn range(comptime min: anytype, comptime max: anytype, comptime opts: RangeOptions) Hint {
        return comptime blk: {
            @setEvalBranchQuota(50_000);
            assertNumeric(@TypeOf(min), "Hint.range min");
            assertNumeric(@TypeOf(max), "Hint.range max");
            const step_f: ?f64 = if (opts.step) |step| @as(f64, step) else null;
            if (rangeProblem(toComptimeF64(min), toComptimeF64(max), step_f)) |problem| {
                @compileError("Hint.range " ++ problem);
            }
            if (opts.suffix) |unit| {
                if (listItemProblem(unit, true)) |problem| {
                    @compileError("Hint.range suffix " ++ problem);
                }
            }

            var text: []const u8 = formatNumber(min) ++ "," ++ formatNumber(max);
            if (opts.step) |step| {
                text = text ++ "," ++ formatNumber(step);
            }
            if (opts.or_greater) text = text ++ ",or_greater";
            if (opts.or_less) text = text ++ ",or_less";
            if (opts.exp) text = text ++ ",exp";
            if (opts.radians_as_degrees) text = text ++ ",radians_as_degrees";
            if (opts.degrees) text = text ++ ",degrees";
            if (opts.prefer_slider) text = text ++ ",prefer_slider";
            if (opts.hide_control) text = text ++ ",hide_control";
            if (opts.suffix) |unit| text = text ++ ",suffix:" ++ unit;

            break :blk .{
                .kind = .range,
                .hint_string = toSentinel(text),
            };
        };
    }

    /// Exponential range slider hint (`PROPERTY_HINT_RANGE` with `"exp"` flag).
    pub fn expRange(comptime min: anytype, comptime max: anytype, comptime opts: RangeOptions) Hint {
        comptime var exp_opts = opts;
        exp_opts.exp = true;
        return Hint.range(min, max, exp_opts);
    }

    /// Exponential easing curve editor hint (`PROPERTY_HINT_EXP_EASING`).
    pub fn expEasing(comptime opts: ExpEasingOptions) Hint {
        return comptime blk: {
            var text: []const u8 = "";
            if (opts.attenuation) text = appendCsv(text, "attenuation");
            if (opts.positive_only) text = appendCsv(text, "positive_only");
            break :blk .{
                .kind = .exp_easing,
                .hint_string = toSentinel(text),
            };
        };
    }

    /// Vector component linking hint (`PROPERTY_HINT_LINK`), with optional unit suffix.
    pub fn link(comptime unit_suffix: ?[]const u8) Hint {
        return comptime blk: {
            if (unit_suffix) |unit| {
                if (unit.len == 0) @compileError("Hint.link suffix must not be empty");
                break :blk .{
                    .kind = .link,
                    .hint_string = toSentinel("suffix:" ++ unit),
                };
            }
            break :blk .{ .kind = .link, .hint_string = "" };
        };
    }

    /// Display-only unit suffix without range limits (`PROPERTY_HINT_NONE` with `"suffix:<unit>"`).
    pub fn suffix(comptime unit: []const u8) Hint {
        return comptime blk: {
            if (unit.len == 0) @compileError("Hint.suffix unit must not be empty");
            break :blk .{
                .kind = .none,
                .hint_string = toSentinel("suffix:" ++ unit),
            };
        };
    }

    /// Resource type filter hint (`PROPERTY_HINT_RESOURCE_TYPE`).
    ///
    /// Accepts a type name string (`"Texture2D"` or `"Texture2D,Image"`),
    /// a list/tuple of type names (`&.{ "Texture2D", "AtlasTexture" }`), or a
    /// Zig class type (`gdzig.class.Texture2d`).
    pub fn resourceType(comptime spec: anytype) Hint {
        return .{
            .kind = .resource_type,
            .hint_string = comptime joinTypeOrCsv(spec),
        };
    }

    /// Scene node type filter hint (`PROPERTY_HINT_NODE_TYPE`).
    ///
    /// Accepts a type name string, a list/tuple of names, or a Zig node type.
    pub fn nodeType(comptime spec: anytype) Hint {
        return .{
            .kind = .node_type,
            .hint_string = comptime joinTypeOrCsv(spec),
        };
    }

    /// Valid node types for a `NodePath` property (`PROPERTY_HINT_NODE_PATH_VALID_TYPES`).
    ///
    /// Accepts a type name string, a list/tuple of names, or Zig node types.
    pub fn nodePathValidTypes(comptime spec: anytype) Hint {
        return .{
            .kind = .node_path_valid_types,
            .hint_string = comptime joinTypeOrCsv(spec),
        };
    }

    /// Project-relative file picker hint (`PROPERTY_HINT_FILE`, stores UID when available).
    ///
    /// Accepts wildcard filters as a string (`"*.png,*.jpg"`) or slice/tuple (`&.{ "*.png", "*.jpg" }`).
    pub fn file(comptime filters: anytype) Hint {
        return .{
            .kind = .file,
            .hint_string = comptime joinCsv(filters),
        };
    }

    /// Project-relative raw file path picker hint (`PROPERTY_HINT_FILE_PATH`, Godot 4.4+).
    pub fn filePath(comptime filters: anytype) Hint {
        return .{
            .kind = .file_path,
            .hint_string = comptime joinCsv(filters),
        };
    }

    /// Filesystem-global file picker hint (`PROPERTY_HINT_GLOBAL_FILE`).
    pub fn globalFile(comptime filters: anytype) Hint {
        return .{
            .kind = .global_file,
            .hint_string = comptime joinCsv(filters),
        };
    }

    /// Project-relative save-file dialog hint (`PROPERTY_HINT_SAVE_FILE`).
    pub fn saveFile(comptime filters: anytype) Hint {
        return .{
            .kind = .save_file,
            .hint_string = comptime joinCsv(filters),
        };
    }

    /// Filesystem-global save-file dialog hint (`PROPERTY_HINT_GLOBAL_SAVE_FILE`).
    pub fn globalSaveFile(comptime filters: anytype) Hint {
        return .{
            .kind = .global_save_file,
            .hint_string = comptime joinCsv(filters),
        };
    }

    /// Project-relative directory picker hint (`PROPERTY_HINT_DIR`).
    pub fn dir() Hint {
        return .{ .kind = .dir, .hint_string = "" };
    }

    /// Filesystem-global directory picker hint (`PROPERTY_HINT_GLOBAL_DIR`).
    pub fn globalDir() Hint {
        return .{ .kind = .global_dir, .hint_string = "" };
    }

    /// Enum selector hint (`PROPERTY_HINT_ENUM`).
    ///
    /// Accepts a Zig `enum` type (auto-generating `"Name:value"` items), a
    /// comma-separated string (`"Idle,Run,Jump"`), or a slice/tuple of names.
    /// List items must be non-empty and must not contain `,`, otherwise the
    /// option indices would silently shift.
    pub fn enumHint(comptime spec: anytype) Hint {
        if (@TypeOf(spec) == type) return Hint.enumFrom(spec);
        return .{
            .kind = .@"enum",
            .hint_string = comptime joinOptions(spec),
        };
    }

    /// Generates a `PROPERTY_HINT_ENUM` hint directly from a Zig `enum` type,
    /// preserving explicit and non-contiguous integer discriminants.
    pub fn enumFrom(comptime E: type) Hint {
        return comptime blk: {
            @setEvalBranchQuota(20_000);
            const info = @typeInfo(E);
            if (info != .@"enum") {
                @compileError("Hint.enumFrom requires an enum type, got " ++ @typeName(E));
            }
            if (info.@"enum".field_names.len == 0) {
                @compileError("Hint.enumFrom requires a non-empty enum type, got " ++ @typeName(E));
            }

            var text: []const u8 = "";
            var expected_next: comptime_int = 0;
            for (info.@"enum".field_names, info.@"enum".field_values) |name, value| {
                const entry = if (value == expected_next)
                    name
                else
                    name ++ ":" ++ std.fmt.comptimePrint("{d}", .{value});
                text = appendCsv(text, entry);
                expected_next = value + 1;
            }
            break :blk .{
                .kind = .@"enum",
                .hint_string = toSentinel(text),
            };
        };
    }

    /// String/StringName suggestion dropdown hint (`PROPERTY_HINT_ENUM_SUGGESTION`).
    pub fn enumSuggestion(comptime spec: anytype) Hint {
        if (@TypeOf(spec) == type) {
            const base = Hint.enumFrom(spec);
            return .{ .kind = .enum_suggestion, .hint_string = base.hint_string };
        }
        return .{
            .kind = .enum_suggestion,
            .hint_string = comptime joinOptions(spec),
        };
    }

    /// Bitflags selector hint (`PROPERTY_HINT_FLAGS`).
    ///
    /// Accepts a Zig `packed struct` flag type, a comma-separated string, or a
    /// slice/tuple of flag names. List items follow the `enumHint` rules.
    pub fn flags(comptime spec: anytype) Hint {
        if (@TypeOf(spec) == type) return Hint.flagsFrom(spec);
        return .{
            .kind = .flags,
            .hint_string = comptime joinOptions(spec),
        };
    }

    /// Generates a `PROPERTY_HINT_FLAGS` hint directly from a Zig `packed struct`
    /// of `bool` flags, skipping non-bool padding fields and preserving exact
    /// bit offsets via `@bitOffsetOf`.
    pub fn flagsFrom(comptime F: type) Hint {
        return comptime blk: {
            @setEvalBranchQuota(20_000);
            const info = @typeInfo(F);
            if (info != .@"struct" or info.@"struct".layout != .@"packed" or info.@"struct".backing_integer == null) {
                @compileError("Hint.flagsFrom requires a packed struct with a backing integer, got " ++ @typeName(F));
            }
            const backing_bits = @typeInfo(info.@"struct".backing_integer.?).int.bits;
            if (backing_bits > 32) {
                @compileError("Hint.flagsFrom requires a packed struct of at most 32 bits, got " ++ @typeName(F));
            }

            var text: []const u8 = "";
            var item_idx: usize = 0;
            for (info.@"struct".field_names, info.@"struct".field_types) |name, FieldType| {
                if (FieldType != bool) continue;
                const bit_offset: usize = @bitOffsetOf(F, name);
                if (bit_offset >= 32) {
                    @compileError("Hint.flagsFrom bit offset exceeds 32-bit Godot flag range for field '" ++ name ++ "'");
                }
                const entry = if (bit_offset == item_idx)
                    name
                else
                    name ++ ":" ++ std.fmt.comptimePrint("{d}", .{@as(u64, 1) << @intCast(bit_offset)});
                text = appendCsv(text, entry);
                item_idx += 1;
            }
            if (item_idx == 0) {
                @compileError("Hint.flagsFrom requires at least one bool flag field on " ++ @typeName(F));
            }
            break :blk .{
                .kind = .flags,
                .hint_string = toSentinel(text),
            };
        };
    }

    /// 2D render layers bitmask selector (`PROPERTY_HINT_LAYERS_2D_RENDER`).
    pub fn layers2dRender() Hint {
        return .{ .kind = .layers_2d_render, .hint_string = "" };
    }

    /// 2D physics layers bitmask selector (`PROPERTY_HINT_LAYERS_2D_PHYSICS`).
    pub fn layers2dPhysics() Hint {
        return .{ .kind = .layers_2d_physics, .hint_string = "" };
    }

    /// 2D navigation layers bitmask selector (`PROPERTY_HINT_LAYERS_2D_NAVIGATION`).
    pub fn layers2dNavigation() Hint {
        return .{ .kind = .layers_2d_navigation, .hint_string = "" };
    }

    /// 3D render layers bitmask selector (`PROPERTY_HINT_LAYERS_3D_RENDER`).
    pub fn layers3dRender() Hint {
        return .{ .kind = .layers_3d_render, .hint_string = "" };
    }

    /// 3D physics layers bitmask selector (`PROPERTY_HINT_LAYERS_3D_PHYSICS`).
    pub fn layers3dPhysics() Hint {
        return .{ .kind = .layers_3d_physics, .hint_string = "" };
    }

    /// 3D navigation layers bitmask selector (`PROPERTY_HINT_LAYERS_3D_NAVIGATION`).
    pub fn layers3dNavigation() Hint {
        return .{ .kind = .layers_3d_navigation, .hint_string = "" };
    }

    /// Avoidance layers bitmask selector (`PROPERTY_HINT_LAYERS_AVOIDANCE`).
    pub fn layersAvoidance() Hint {
        return .{ .kind = .layers_avoidance, .hint_string = "" };
    }

    /// Multiline text box hint (`PROPERTY_HINT_MULTILINE_TEXT`).
    pub fn multilineText() Hint {
        return .{ .kind = .multiline_text, .hint_string = "" };
    }

    /// Multiline text box hint with `monospace` / `no_wrap` options.
    pub fn multilineTextWith(comptime opts: MultilineTextOptions) Hint {
        return comptime blk: {
            var text: []const u8 = "";
            if (opts.monospace) text = appendCsv(text, "monospace");
            if (opts.no_wrap) text = appendCsv(text, "no_wrap");
            break :blk .{
                .kind = .multiline_text,
                .hint_string = toSentinel(text),
            };
        };
    }

    /// Placeholder text displayed when a string property is empty (`PROPERTY_HINT_PLACEHOLDER_TEXT`).
    pub fn placeholderText(comptime text: []const u8) Hint {
        return .{
            .kind = .placeholder_text,
            .hint_string = comptime toSentinel(text),
        };
    }

    /// Color picker without alpha channel editing (`PROPERTY_HINT_COLOR_NO_ALPHA`).
    pub fn colorNoAlpha() Hint {
        return .{ .kind = .color_no_alpha, .hint_string = "" };
    }

    /// Password text input hint (`PROPERTY_HINT_PASSWORD`).
    pub fn password() Hint {
        return .{ .kind = .password, .hint_string = "" };
    }

    /// Godot expression text input hint (`PROPERTY_HINT_EXPRESSION`).
    pub fn expression() Hint {
        return .{ .kind = .expression, .hint_string = "" };
    }

    /// Locale selector dialog hint (`PROPERTY_HINT_LOCALE_ID`).
    pub fn localeId() Hint {
        return .{ .kind = .locale_id, .hint_string = "" };
    }

    /// Hide temporary Euler angle controls on `Quaternion` (`PROPERTY_HINT_HIDE_QUATERNION_EDIT`).
    pub fn hideQuaternionEdit() Hint {
        return .{ .kind = .hide_quaternion_edit, .hint_string = "" };
    }

    /// Self-resetting boolean trigger hint (`PROPERTY_HINT_ONESHOT`).
    pub fn oneshot() Hint {
        return .{ .kind = .oneshot, .hint_string = "" };
    }

    /// Group-header enable checkbox hint (`PROPERTY_HINT_GROUP_ENABLE`).
    pub fn groupEnable(comptime opts: GroupEnableOptions) Hint {
        return .{
            .kind = .group_enable,
            .hint_string = if (opts.checkbox_only) "checkbox_only" else "",
        };
    }

    /// Input Map action selector hint (`PROPERTY_HINT_INPUT_NAME`).
    pub fn inputName(comptime opts: InputNameOptions) Hint {
        return comptime blk: {
            var text: []const u8 = "";
            if (opts.show_builtin) text = appendCsv(text, "show_builtin");
            if (opts.loose_mode) text = appendCsv(text, "loose_mode");
            break :blk .{
                .kind = .input_name,
                .hint_string = toSentinel(text),
            };
        };
    }

    /// Clickable Inspector button backed by a `Callable` property (`PROPERTY_HINT_TOOL_BUTTON`).
    pub fn toolButton(comptime text: []const u8, comptime icon: ?[]const u8) Hint {
        return comptime blk: {
            // The engine reserves the first comma as the icon separator, so neither the label nor the icon may contain one.
            if (!validButtonPart(text) or (icon != null and icon.?.len > 0 and !validButtonPart(icon.?)))
                @compileError("Inspector button text or icon is empty, contains a separator, or is not valid UTF-8");
            const full = if (icon) |icon_name|
                if (icon_name.len > 0) text ++ "," ++ icon_name else text
            else
                text;
            break :blk .{
                .kind = .tool_button,
                .hint_string = toSentinel(full),
            };
        };
    }

    /// Typed `Array` element hint (`PROPERTY_HINT_ARRAY_TYPE`).
    pub fn arrayType(comptime elem_type: anytype) Hint {
        return .{
            .kind = .array_type,
            .hint_string = comptime joinTypeOrCsv(elem_type),
        };
    }

    /// Typed `Dictionary` key/value hint (`PROPERTY_HINT_DICTIONARY_TYPE`).
    pub fn dictionaryType(comptime key_type: anytype, comptime value_type: anytype) Hint {
        return comptime blk: {
            const k = joinTypeOrCsv(key_type);
            const v = joinTypeOrCsv(value_type);
            break :blk .{
                .kind = .dictionary_type,
                .hint_string = toSentinel(k ++ ";" ++ v),
            };
        };
    }

    /// Custom hint from a `HintKind` and raw `hint_string`. Bypasses static type checks.
    pub fn custom(kind: HintKind, hint_string: [:0]const u8) Hint {
        return .{
            .kind = kind,
            .hint_string = hint_string,
            .skip_type_check = true,
        };
    }

    /// Custom hint from an existing Godot `PropertyHint` enum (e.g.
    /// `gdzig.global.PropertyHint`), `HintKind`, or raw `i32`.
    pub fn fromRaw(raw_hint: anytype, hint_string: [:0]const u8) Hint {
        const T = @TypeOf(raw_hint);
        const code: i32 = switch (@typeInfo(T)) {
            .@"enum" => @intCast(@backingInt(raw_hint)),
            .int, .comptime_int => @intCast(raw_hint),
            else => @compileError("Hint.fromRaw expects an enum or integer hint code, got " ++ @typeName(T)),
        };
        return .{
            .kind = @fromBackingInt(code),
            .hint_string = hint_string,
            .skip_type_check = true,
        };
    }

    /// Converts `self.kind` to any Godot `PropertyHint` `enum(i32)` type.
    pub fn toGodotHint(self: Hint, comptime GodotPropertyHint: type) GodotPropertyHint {
        return @fromBackingInt(@backingInt(self.kind));
    }

    /// Applies this hint to a `PropertyInfo`-compatible struct given a Godot
    /// `String` pointer already constructed from `self.hint_string`.
    pub fn applyToPropertyInfo(
        self: Hint,
        comptime PropertyInfoType: type,
        info: *PropertyInfoType,
        hint_string_ptr: @FieldType(PropertyInfoType, "hint_string"),
    ) void {
        const HintEnum = @FieldType(PropertyInfoType, "hint");
        info.hint = self.toGodotHint(HintEnum);
        info.hint_string = hint_string_ptr;
    }

    /// Infers a default Inspector hint from `FieldType` (unwrapping `Owned(T)` / `Ref(T)`):
    /// - `Ref(Target)` where `Target` inherits `Resource` -> `Hint.resourceType(Target)`
    /// - `Ref(Target)` for non-`Resource` `RefCounted` -> `.none`
    /// - Zig `enum` -> `Hint.enumFrom(Inner)`
    /// - Zig `packed struct` (<= 32 bits, with bool fields) -> `Hint.flagsFrom(Inner)`
    /// - Otherwise `.none`.
    pub fn inferForType(comptime FieldType: type) Hint {
        return comptime blk: {
            if (refTarget(FieldType)) |Target| {
                break :blk if (classInherits(Target, "Resource")) Hint.resourceType(Target) else .none;
            }
            const ValueType = unwrapOwned(FieldType);
            if (isTypedArray(ValueType)) break :blk Hint.arrayType(containerTypeName(ValueType.GdzigArrayElement));
            if (isTypedDictionary(ValueType)) break :blk Hint.dictionaryType(containerTypeName(ValueType.GdzigDictionaryKey), containerTypeName(ValueType.GdzigDictionaryValue));
            if (isHashMap(ValueType)) break :blk Hint.dictionaryType(containerTypeName(@FieldType(ValueType.KV, "key")), containerTypeName(@FieldType(ValueType.KV, "value")));
            break :blk switch (@typeInfo(ValueType)) {
                .@"enum" => |info| if (info.field_names.len > 0) Hint.enumFrom(ValueType) else .none,
                .@"struct" => |info| inner: {
                    if (info.layout != .@"packed") break :inner .none;
                    const Backing = info.backing_integer orelse break :inner .none;
                    if (@typeInfo(Backing).int.bits > 32) break :inner .none;
                    for (info.field_types) |FT| {
                        if (FT == bool) break :inner Hint.flagsFrom(ValueType);
                    }
                    break :inner .none;
                },
                else => .none,
            };
        };
    }

    /// Returns true if this hint is compatible with `FieldType` (unwrapping `Owned(T)` and `Ref(T)`).
    ///
    /// Uses strict structural whitelists matching Godot's generated builtins and
    /// `oopz`-style class hierarchies so mismatched pointers (`*u8`, `*Node` for
    /// `resourceType`) and unrelated structs are rejected at compile time.
    /// `Hint.custom` and `Hint.fromRaw` bypass this check explicitly.
    pub fn isCompatibleWithType(self: Hint, comptime FieldType: type) bool {
        if (self.skip_type_check or self.kind == .none) return true;
        const ValueType = unwrapFieldValue(FieldType);
        const info = @typeInfo(ValueType);

        return switch (self.kind) {
            .range => info == .int or info == .float or isGodotArray(ValueType) or isGodotPackedNumericArray(ValueType),
            .exp_easing => info == .float,
            .@"enum", .enum_suggestion => info == .int or info == .@"enum" or isGodotString(ValueType) or isGodotStringName(ValueType),
            .flags,
            .layers_2d_render,
            .layers_2d_physics,
            .layers_2d_navigation,
            .layers_3d_render,
            .layers_3d_physics,
            .layers_3d_navigation,
            .layers_avoidance,
            => switch (info) {
                .int => true,
                .@"struct" => |s| s.layout == .@"packed" and s.backing_integer != null,
                else => false,
            },
            .color_no_alpha => isGodotColor(ValueType),
            .file,
            .file_path,
            .dir,
            .global_file,
            .global_dir,
            .save_file,
            .global_save_file,
            .multiline_text,
            .expression,
            .placeholder_text,
            .password,
            .locale_id,
            => isGodotString(ValueType),
            .input_name => isGodotString(ValueType) or isGodotStringName(ValueType),
            .node_path_valid_types => isGodotNodePath(ValueType),
            .link => isGodotVector(ValueType),
            .hide_quaternion_edit => isGodotQuaternion(ValueType),
            .tool_button => isGodotCallable(ValueType),
            .array_type => isGodotArray(ValueType),
            .dictionary_type => isGodotDictionary(ValueType),
            .resource_type => isGodotClassPtrInheriting(ValueType, "Resource") or isExactGodotClassPtr(ValueType, "Object"),
            .node_type => isGodotClassPtrInheriting(ValueType, "Node") or isExactGodotClassPtr(ValueType, "Object"),
            .group_enable, .oneshot => info == .bool,
            else => true,
        };
    }

    /// Triggers a descriptive `@compileError` if this hint is incompatible with `FieldType`.
    pub fn validateForType(comptime self: Hint, comptime FieldType: type) void {
        if (!self.isCompatibleWithType(FieldType)) {
            @compileError("PropertyHint '" ++ @tagName(self.kind) ++ "' is not compatible with field type '" ++ @typeName(FieldType) ++ "'");
        }
    }
};

// Top-level convenience aliases matching `Hint.*` constructors.
pub const none = Hint.none;
pub const range = Hint.range;
pub const expRange = Hint.expRange;
pub const expEasing = Hint.expEasing;
pub const link = Hint.link;
pub const suffix = Hint.suffix;
pub const resourceType = Hint.resourceType;
pub const nodeType = Hint.nodeType;
pub const nodePathValidTypes = Hint.nodePathValidTypes;
pub const file = Hint.file;
pub const filePath = Hint.filePath;
pub const globalFile = Hint.globalFile;
pub const saveFile = Hint.saveFile;
pub const globalSaveFile = Hint.globalSaveFile;
pub const dir = Hint.dir;
pub const globalDir = Hint.globalDir;
pub const enumHint = Hint.enumHint;
pub const enumFrom = Hint.enumFrom;
pub const enumSuggestion = Hint.enumSuggestion;
pub const flags = Hint.flags;
pub const flagsFrom = Hint.flagsFrom;
pub const layers2dRender = Hint.layers2dRender;
pub const layers2dPhysics = Hint.layers2dPhysics;
pub const layers2dNavigation = Hint.layers2dNavigation;
pub const layers3dRender = Hint.layers3dRender;
pub const layers3dPhysics = Hint.layers3dPhysics;
pub const layers3dNavigation = Hint.layers3dNavigation;
pub const layersAvoidance = Hint.layersAvoidance;
pub const multilineText = Hint.multilineText;
pub const multilineTextWith = Hint.multilineTextWith;
pub const placeholderText = Hint.placeholderText;
pub const colorNoAlpha = Hint.colorNoAlpha;
pub const password = Hint.password;
pub const expression = Hint.expression;
pub const localeId = Hint.localeId;
pub const hideQuaternionEdit = Hint.hideQuaternionEdit;
pub const oneshot = Hint.oneshot;
pub const groupEnable = Hint.groupEnable;
pub const inputName = Hint.inputName;
pub const toolButton = Hint.toolButton;
pub const arrayType = Hint.arrayType;
pub const dictionaryType = Hint.dictionaryType;
pub const custom = Hint.custom;
pub const fromRaw = Hint.fromRaw;

/// Unwraps `gdzig.Owned(Inner)` structurally without importing `owned.zig`.
pub fn unwrapOwned(comptime T: type) type {
    if (@typeInfo(T) == .@"struct" and @hasDecl(T, "OwnedPayload")) {
        return T.OwnedPayload;
    }
    return T;
}

/// Returns true when `T` structurally matches `gdzig.Ref(Target)` without importing `owned.zig`.
pub fn isRefType(comptime T: type) bool {
    return comptime blk: {
        if (@typeInfo(T) != .@"struct") break :blk false;
        if (!@hasDecl(T, "Target") or @TypeOf(T.Target) != type) break :blk false;
        if (!@hasField(T, "ptr") or @FieldType(T, "ptr") != ?*T.Target) break :blk false;
        break :blk @hasDecl(T, "getOptional") and @hasDecl(T, "replaceRetain");
    };
}

/// Extracts `Target` from a `gdzig.Ref(Target)`-shaped wrapper, or `null` otherwise.
pub fn refTarget(comptime T: type) ?type {
    return if (isRefType(T)) T.Target else null;
}

/// Unwraps `Owned(Inner) -> Inner` and `Ref(Target) -> ?*Target` for property validation.
pub fn unwrapFieldValue(comptime T: type) type {
    if (refTarget(T)) |Target| return ?*Target;
    return unwrapOwned(T);
}

/// Returns true when `ClassType` inherits Godot `RefCounted`.
pub fn isGodotRefCountedClass(comptime ClassType: type) bool {
    return classInherits(ClassType, "RefCounted");
}

/// Returns true when `ClassType` inherits Godot `Resource`.
pub fn isGodotResourceClass(comptime ClassType: type) bool {
    return classInherits(ClassType, "Resource");
}

/// Infers `PropertyInfo.class_name` for `gdzig.Ref(Target)` fields whose target
/// inherits Godot `RefCounted` (returning `"Texture2D"`, `"GLTFDocument"`, `"RefCounted"`, etc.).
pub fn inferClassNameForType(comptime FieldType: type) ?[:0]const u8 {
    if (refTarget(FieldType)) |Target| {
        if (classInherits(Target, "RefCounted")) {
            return typeToGodotClassName(Target);
        }
    }
    return null;
}

/// Extracts the unqualified short type name after the last `.` in `@typeName(T)`.
pub fn typeShortName(comptime T: type) [:0]const u8 {
    return comptime blk: {
        const full = @typeName(T);
        const short = if (std.mem.lastIndexOfScalar(u8, full, '.')) |dot|
            full[dot + 1 ..]
        else
            full;
        break :blk toSentinel(short);
    };
}

fn isExternNamed(comptime T: type, comptime expected_name: []const u8) bool {
    return comptime blk: {
        const info = @typeInfo(T);
        if (info != .@"struct" or info.@"struct".layout != .@"extern") break :blk false;
        break :blk std.mem.eql(u8, typeShortName(T), expected_name);
    };
}

fn isGodotColor(comptime T: type) bool {
    return comptime blk: {
        if (!isExternNamed(T, "Color")) break :blk false;
        const s = @typeInfo(T).@"struct";
        if (s.field_names.len != 4) break :blk false;
        break :blk @hasField(T, "r") and @FieldType(T, "r") == f32 and
            @hasField(T, "g") and @FieldType(T, "g") == f32 and
            @hasField(T, "b") and @FieldType(T, "b") == f32 and
            @hasField(T, "a") and @FieldType(T, "a") == f32 and
            @sizeOf(T) == 16;
    };
}

pub fn isGodotString(comptime T: type) bool {
    return comptime isExternNamed(T, "String") and
        (@hasDecl(T, "toUtf8Buf") or @hasDecl(T, "fromUtf8") or @hasDecl(T, "fromLatin1"));
}

pub fn isGodotStringName(comptime T: type) bool {
    return comptime isExternNamed(T, "StringName") and
        (@hasDecl(T, "fromComptimeLatin1") or @hasDecl(T, "fromString"));
}

pub fn isGodotNodePath(comptime T: type) bool {
    return comptime isExternNamed(T, "NodePath") and
        (@hasDecl(T, "getNameCount") or @hasDecl(T, "fromString"));
}

/// Identify generic containers from the type declaration and the single-handle layout. The metadata module can be tested independently and does not depend on generated engine types.
pub fn isTypedArray(comptime T: type) bool {
    return comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".layout == .@"extern" and
        @typeInfo(T).@"struct".field_names.len == 1 and @hasDecl(T, "GdzigArrayElement") and
        @TypeOf(T.GdzigArrayElement) == type and @hasField(T, "raw") and
        isExternNamed(@FieldType(T, "raw"), "Array") and @hasDecl(T, "init") and @hasDecl(T, "accepts");
}

pub fn isTypedDictionary(comptime T: type) bool {
    return comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".layout == .@"extern" and
        @typeInfo(T).@"struct".field_names.len == 1 and @hasDecl(T, "GdzigDictionaryKey") and
        @hasDecl(T, "GdzigDictionaryValue") and @TypeOf(T.GdzigDictionaryKey) == type and
        @TypeOf(T.GdzigDictionaryValue) == type and @hasField(T, "raw") and
        isExternNamed(@FieldType(T, "raw"), "Dictionary") and @hasDecl(T, "init") and @hasDecl(T, "accepts");
}

/// A standard HashMap exposes exact keys and values through KV. An arbitrary struct with an iterator must not be misidentified as a map.
pub fn isHashMap(comptime T: type) bool {
    return comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "KV") and @TypeOf(T.KV) == type and
        @typeInfo(T.KV) == .@"struct" and @hasField(T.KV, "key") and @hasField(T.KV, "value") and
        @hasDecl(T, "iterator") and @hasDecl(T, "count") and @hasDecl(T, "get") and
        ((@hasField(T, "allocator") and @hasField(T, "unmanaged") and @hasField(T, "ctx") and @hasDecl(T, "initContext")) or
            (@hasDecl(T, "getOrPutContext") and @hasDecl(T, "putContext")));
}

/// A writable native map must be able to rebuild its allocator and context, and both keys and values must be replaceable by value.
/// Containers with borrowed text or engine handles do not declare ownership and export a snapshot by default.
pub fn writableMap(comptime T: type) bool {
    if (!isHashMap(T) or !@hasField(T, "allocator") or !@hasField(T, "ctx")) return false;
    inline for (.{ "key", "value" }) |name| {
        switch (@typeInfo(@FieldType(T.KV, name))) {
            .int, .bool, .float, .@"enum" => {},
            else => return false,
        }
    }
    return true;
}

/// The Inspector uses engine type names. Zig integer widths share int, and class pointers keep the original ClassDB name.
pub fn containerTypeName(comptime T: type) [:0]const u8 {
    return comptime switch (@typeInfo(T)) {
        .int, .@"enum" => "int",
        .float => "float",
        .bool => "bool",
        .pointer => |ptr| if (T == []const u8) "String" else typeToGodotClassName(ptr.child),
        .optional => |opt| containerTypeName(opt.child),
        .@"union" => "Dictionary",
        .@"struct" => |s| if (s.backing_integer != null) "int" else typeToGodotClassName(T),
        else => typeToGodotClassName(T),
    };
}

fn isGodotArray(comptime T: type) bool {
    if (comptime isTypedArray(T)) return true;
    return comptime isExternNamed(T, "Array") and
        (@hasDecl(T, "pushBack") or @hasDecl(T, "append"));
}

fn isGodotPackedNumericArray(comptime T: type) bool {
    return comptime blk: {
        const info = @typeInfo(T);
        if (info != .@"struct" or info.@"struct".layout != .@"extern") break :blk false;
        const short = typeShortName(T);
        break :blk std.mem.eql(u8, short, "PackedByteArray") or
            std.mem.eql(u8, short, "PackedInt32Array") or
            std.mem.eql(u8, short, "PackedInt64Array") or
            std.mem.eql(u8, short, "PackedFloat32Array") or
            std.mem.eql(u8, short, "PackedFloat64Array");
    };
}

fn isGodotDictionary(comptime T: type) bool {
    if (comptime isTypedDictionary(T) or isHashMap(T)) return true;
    return comptime isExternNamed(T, "Dictionary") and @hasDecl(T, "has");
}

fn isGodotCallable(comptime T: type) bool {
    return comptime isExternNamed(T, "Callable") and (@hasDecl(T, "callv") or @hasDecl(T, "isValid"));
}

fn isGodotVector(comptime T: type) bool {
    return comptime blk: {
        const info = @typeInfo(T);
        if (info != .@"struct" or info.@"struct".layout != .@"extern") break :blk false;
        const short = typeShortName(T);
        const matches_name = std.mem.eql(u8, short, "Vector2") or
            std.mem.eql(u8, short, "Vector2i") or
            std.mem.eql(u8, short, "Vector3") or
            std.mem.eql(u8, short, "Vector3i") or
            std.mem.eql(u8, short, "Vector4") or
            std.mem.eql(u8, short, "Vector4i");
        break :blk matches_name and @hasField(T, "x") and @hasField(T, "y");
    };
}

fn isGodotQuaternion(comptime T: type) bool {
    return comptime isExternNamed(T, "Quaternion") and
        @hasField(T, "x") and @hasField(T, "y") and @hasField(T, "z") and @hasField(T, "w");
}

fn unwrapSingleClassPtr(comptime T: type) ?type {
    return comptime blk: {
        const PtrType = switch (@typeInfo(T)) {
            .optional => |opt| opt.child,
            else => T,
        };
        break :blk switch (@typeInfo(PtrType)) {
            .pointer => |ptr| if (ptr.size == .one) ptr.child else null,
            else => null,
        };
    };
}

fn classInherits(comptime ClassType: type, comptime target_short_name: []const u8) bool {
    return comptime switch (@typeInfo(ClassType)) {
        .@"opaque" => blk: {
            if (std.mem.eql(u8, typeShortName(ClassType), target_short_name)) break :blk true;
            if (@hasDecl(ClassType, "Base")) {
                break :blk classInherits(ClassType.Base, target_short_name);
            }
            break :blk false;
        },
        .@"struct" => blk: {
            if (!@hasField(ClassType, "base")) break :blk false;
            const BaseField = @FieldType(ClassType, "base");
            const BaseClass = switch (@typeInfo(BaseField)) {
                .pointer => |ptr| if (ptr.size == .one) ptr.child else break :blk false,
                .@"struct" => BaseField,
                else => break :blk false,
            };
            break :blk classInherits(BaseClass, target_short_name);
        },
        else => false,
    };
}

/// Default arguments use the same object inheritance rules; regular Zig optional pointers must not be treated as engine objects.
pub fn isObjectPointer(comptime T: type) bool {
    return isGodotClassPtrInheriting(T, "Object");
}

fn validButtonPart(comptime text: []const u8) bool {
    return std.mem.trim(u8, text, " \t\n\r").len != 0 and
        std.mem.indexOfAny(u8, text, ",\x00\n\r") == null and std.unicode.utf8ValidateSlice(text);
}

fn isGodotClassPtrInheriting(comptime T: type, comptime ancestor: []const u8) bool {
    return comptime blk: {
        const Child = unwrapSingleClassPtr(T) orelse break :blk false;
        break :blk classInherits(Child, ancestor);
    };
}

fn isExactGodotClassPtr(comptime T: type, comptime expected_name: []const u8) bool {
    return comptime blk: {
        const Child = unwrapSingleClassPtr(T) orelse break :blk false;
        break :blk @typeInfo(Child) == .@"opaque" and std.mem.eql(u8, typeShortName(Child), expected_name);
    };
}

/// Converts a Zig class type (e.g. `Texture2d`, `GltfDocument`, `Node3d`, `Resource`)
/// to its Godot ClassDB name (`"Texture2D"`, `"GLTFDocument"`, `"Node3D"`, `"Resource"`).
/// Prefers bindgen's exact `api_name` declaration when present.
pub fn typeToGodotClassName(comptime T: type) [:0]const u8 {
    return comptime blk: {
        switch (@typeInfo(T)) {
            .@"opaque", .@"struct" => {
                if (@hasDecl(T, "api_name") and isStringType(@TypeOf(T.api_name))) {
                    break :blk toSentinel(asStringSlice(T.api_name));
                }
            },
            else => {},
        }
        const full = @typeName(T);
        const short = short_blk: {
            if (std.mem.lastIndexOfScalar(u8, full, '.')) |dot| {
                break :short_blk full[dot + 1 ..];
            }
            break :short_blk full;
        };
        var buf: [short.len:0]u8 = undefined;
        @memcpy(buf[0..short.len], short);
        // Normalize GDZig's PascalCase 1d/2d/3d tokens (e.g. Node2d -> Node2D, Texture2dArray -> Texture2DArray).
        for (0..short.len) |i| {
            if (buf[i] == 'd' and i > 0 and (buf[i - 1] == '1' or buf[i - 1] == '2' or buf[i - 1] == '3')) {
                const at_boundary = (i + 1 == short.len) or std.ascii.isUpper(buf[i + 1]);
                if (at_boundary) buf[i] = 'D';
            }
        }
        const final = buf;
        break :blk &final;
    };
}

fn assertNumeric(comptime T: type, comptime label: []const u8) void {
    switch (@typeInfo(T)) {
        .int, .comptime_int, .float, .comptime_float => {},
        else => @compileError(label ++ " must be a numeric type, got " ++ @typeName(T)),
    }
}

fn toComptimeF64(comptime value: anytype) f64 {
    return switch (@typeInfo(@TypeOf(value))) {
        .int, .comptime_int => @floatFromInt(value),
        .float, .comptime_float => @floatCast(value),
        else => unreachable,
    };
}

fn formatNumber(comptime value: anytype) []const u8 {
    @setEvalBranchQuota(50_000);
    return switch (@typeInfo(@TypeOf(value))) {
        .int, .comptime_int => std.fmt.comptimePrint("{d}", .{value}),
        .float, .comptime_float => std.fmt.comptimePrint("{d}", .{value}),
        else => unreachable,
    };
}

/// Problem description for Hint.range arguments, or null if there is no problem.
fn rangeProblem(min: f64, max: f64, step: ?f64) ?[]const u8 {
    if (!std.math.isFinite(min) or !std.math.isFinite(max)) return "requires finite min and max";
    if (min > max) return "requires min <= max";
    if (step) |value| {
        if (!std.math.isFinite(value) or value <= 0) return "requires step > 0";
    }
    return null;
}

/// Problem description for one item of a hint-string list. comma_splits means ',' would split one item into two.
fn listItemProblem(item: []const u8, comma_splits: bool) ?[]const u8 {
    if (item.len == 0) return "must not be empty";
    if (comma_splits and std.mem.indexOfScalar(u8, item, ',') != null) return "must not contain ','";
    return null;
}

/// Join options that are addressed by index (enums, suggestions, bit flags). The whole-string form is used as-is.
fn joinOptions(comptime spec: anytype) [:0]const u8 {
    return comptime blk: {
        @setEvalBranchQuota(20_000);
        const T = @TypeOf(spec);
        if (isStringType(T)) {
            if (spec.len == 0) @compileError("Hint options must not be empty");
            break :blk toSentinel(asStringSlice(spec));
        }
        const sequence = switch (@typeInfo(T)) {
            .pointer => |ptr| if (ptr.size == .one) spec.* else spec,
            else => spec,
        };
        var count: usize = 0;
        for (sequence) |elem| {
            if (listItemProblem(asStringSlice(elem), true)) |problem| {
                @compileError("Hint option " ++ problem);
            }
            count += 1;
        }
        if (count == 0) @compileError("Hint options must not be empty");
        break :blk joinCsv(sequence);
    };
}

fn appendCsv(comptime existing: []const u8, comptime item: []const u8) []const u8 {
    // An empty item would shift the indexes of later options, so it must not be dropped silently.
    if (item.len == 0) @compileError("Hint list items must not be empty");
    if (existing.len == 0) return item;
    return existing ++ "," ++ item;
}

fn toSentinel(comptime text: []const u8) [:0]const u8 {
    var buf: [text.len:0]u8 = undefined;
    @memcpy(buf[0..text.len], text);
    const final = buf;
    return &final;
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
        @compileError("Expected a string literal or []const u8, got " ++ @typeName(T));
    }
    return value[0..];
}

fn joinCsv(comptime items: anytype) [:0]const u8 {
    return comptime blk: {
        const T = @TypeOf(items);
        if (isStringType(T)) {
            break :blk toSentinel(asStringSlice(items));
        }
        break :blk switch (@typeInfo(T)) {
            .@"struct" => |s| inner: {
                if (!s.is_tuple) {
                    @compileError("Expected string, slice, array, or tuple of strings, got " ++ @typeName(T));
                }
                var text: []const u8 = "";
                for (items) |elem| {
                    text = appendCsv(text, asStringSlice(elem));
                }
                break :inner toSentinel(text);
            },
            .array => inner: {
                var text: []const u8 = "";
                for (items) |elem| {
                    text = appendCsv(text, asStringSlice(elem));
                }
                break :inner toSentinel(text);
            },
            .pointer => |ptr| switch (ptr.size) {
                .slice => inner: {
                    var text: []const u8 = "";
                    for (items) |elem| {
                        text = appendCsv(text, asStringSlice(elem));
                    }
                    break :inner toSentinel(text);
                },
                .one => switch (@typeInfo(ptr.child)) {
                    .array, .@"struct" => joinCsv(items.*),
                    else => @compileError("Expected string or sequence of strings, got " ++ @typeName(T)),
                },
                else => @compileError("Expected string or sequence of strings, got " ++ @typeName(T)),
            },
            else => @compileError("Expected string or sequence of strings, got " ++ @typeName(T)),
        };
    };
}

fn joinTypeOrCsv(comptime spec: anytype) [:0]const u8 {
    return comptime blk: {
        const T = @TypeOf(spec);
        if (T == type) {
            break :blk typeToGodotClassName(spec);
        }
        if (isStringType(T)) {
            break :blk toSentinel(asStringSlice(spec));
        }
        break :blk switch (@typeInfo(T)) {
            .@"struct" => |s| inner: {
                if (!s.is_tuple) {
                    @compileError("Expected class type, string, slice, or tuple, got " ++ @typeName(T));
                }
                var text: []const u8 = "";
                for (spec) |elem| {
                    const part = if (@TypeOf(elem) == type) typeToGodotClassName(elem) else asStringSlice(elem);
                    text = appendCsv(text, part);
                }
                break :inner toSentinel(text);
            },
            .array => inner: {
                var text: []const u8 = "";
                for (spec) |elem| {
                    const part = if (@TypeOf(elem) == type) typeToGodotClassName(elem) else asStringSlice(elem);
                    text = appendCsv(text, part);
                }
                break :inner toSentinel(text);
            },
            .pointer => |ptr| switch (ptr.size) {
                .slice => inner: {
                    var text: []const u8 = "";
                    for (spec) |elem| {
                        const part = if (@TypeOf(elem) == type) typeToGodotClassName(elem) else asStringSlice(elem);
                        text = appendCsv(text, part);
                    }
                    break :inner toSentinel(text);
                },
                .one => switch (@typeInfo(ptr.child)) {
                    .array, .@"struct" => joinTypeOrCsv(spec.*),
                    else => @compileError("Expected class type, string, or sequence, got " ++ @typeName(T)),
                },
                else => @compileError("Expected class type, string, or sequence, got " ++ @typeName(T)),
            },
            else => @compileError("Expected class type, string, or sequence, got " ++ @typeName(T)),
        };
    };
}

//
// Inspector hints, type constraints, and metadata tests
//

test "containers and standard maps infer hints, and a forged marker does not trigger type evaluation" {
    const testing = std.testing;
    const Numeric = std.AutoHashMap(u16, f32);
    const Text = std.StringHashMap(i64);
    const Borrowed = std.AutoHashMapUnmanaged(u32, bool);
    try testing.expect(writableMap(Numeric));
    try testing.expect(!writableMap(Text) and !writableMap(Borrowed));
    try testing.expectEqualStrings("int;float", Hint.inferForType(Numeric).hint_string);
    try testing.expectEqualStrings("String;int", Hint.inferForType(Text).hint_string);
    try testing.expectEqualStrings("int;bool", Hint.inferForType(Borrowed).hint_string);

    const Ordinary = struct {
        pub const KV = 4;
        pub const GdzigArrayElement = 7;
        pub const GdzigDictionaryKey = 8;
    };
    try testing.expect(!isHashMap(Ordinary) and !isTypedArray(Ordinary) and !isTypedDictionary(Ordinary));
    try testing.expectEqual(HintKind.none, Hint.inferForType(Ordinary).kind);
}

test "range and expRange format Godot hint strings accurately" {
    const basic = range(0, 100, .{});
    try std.testing.expectEqual(HintKind.range, basic.kind);
    try std.testing.expectEqualStrings("0,100", basic.hint_string);

    const stepped = range(-360, 360, .{
        .step = 1,
        .or_greater = true,
        .or_less = true,
        .degrees = true,
        .suffix = "deg",
    });
    try std.testing.expectEqual(HintKind.range, stepped.kind);
    try std.testing.expectEqualStrings("-360,360,1,or_greater,or_less,degrees,suffix:deg", stepped.hint_string);

    const fractional = expRange(0.01, 10.0, .{
        .step = 0.05,
        .prefer_slider = true,
        .suffix = "s",
    });
    try std.testing.expectEqual(HintKind.range, fractional.kind);
    try std.testing.expectEqualStrings("0.01,10,0.05,exp,prefer_slider,suffix:s", fractional.hint_string);

    const easing = expEasing(.{ .attenuation = true, .positive_only = true });
    try std.testing.expectEqual(HintKind.exp_easing, easing.kind);
    try std.testing.expectEqualStrings("attenuation,positive_only", easing.hint_string);
}

test "resource, node, file, dir, and text hint builders" {
    const Texture2d = opaque {};
    const Marker2d = opaque {};
    const Node3d = opaque {};

    try std.testing.expectEqualStrings("Texture2D", resourceType("Texture2D").hint_string);
    try std.testing.expectEqual(HintKind.resource_type, resourceType("Texture2D").kind);
    try std.testing.expectEqualStrings("Texture2D", resourceType(Texture2d).hint_string);
    try std.testing.expectEqualStrings("Texture2D,Image", resourceType(&.{ "Texture2D", "Image" }).hint_string);

    try std.testing.expectEqual(HintKind.node_path_valid_types, nodePathValidTypes(&.{ "Node2D", "Marker2D" }).kind);
    try std.testing.expectEqualStrings("Node2D,Marker2D", nodePathValidTypes(&.{ "Node2D", "Marker2D" }).hint_string);
    try std.testing.expectEqualStrings("Marker2D,Node3D", nodePathValidTypes(.{ Marker2d, Node3d }).hint_string);

    try std.testing.expectEqual(HintKind.file, file("*.png,*.webp").kind);
    try std.testing.expectEqualStrings("*.png,*.webp", file(&.{ "*.png", "*.webp" }).hint_string);
    try std.testing.expectEqual(HintKind.global_file, globalFile(&.{"*.json"}).kind);
    try std.testing.expectEqualStrings("*.json", globalFile(&.{"*.json"}).hint_string);
    try std.testing.expectEqual(HintKind.dir, dir().kind);
    try std.testing.expectEqualStrings("", dir().hint_string);
    try std.testing.expectEqual(HintKind.global_dir, globalDir().kind);
    try std.testing.expectEqual(HintKind.save_file, saveFile("*.tres").kind);
    try std.testing.expectEqual(HintKind.global_save_file, globalSaveFile("*.cfg").kind);
    try std.testing.expectEqual(HintKind.file_path, filePath("*.gd").kind);

    try std.testing.expectEqual(HintKind.multiline_text, multilineText().kind);
    try std.testing.expectEqualStrings("", multilineText().hint_string);
    try std.testing.expectEqualStrings("monospace,no_wrap", multilineTextWith(.{ .monospace = true, .no_wrap = true }).hint_string);
    try std.testing.expectEqual(HintKind.color_no_alpha, colorNoAlpha().kind);
    try std.testing.expectEqualStrings("Enter name", placeholderText("Enter name").hint_string);
    try std.testing.expectEqualStrings("suffix:px/s", suffix("px/s").hint_string);
    try std.testing.expectEqualStrings("suffix:m", link("m").hint_string);
    try std.testing.expectEqualStrings("Click,ColorRect", toolButton("Click", "ColorRect").hint_string);
    try std.testing.expectEqualStrings("String;int", dictionaryType("String", "int").hint_string);
}

test "enumHint and flags introspect Zig enums and packed structs accurately" {
    const Contiguous = enum(i32) {
        idle = 0,
        run = 1,
        jump = 2,
    };
    const NonContiguous = enum(i32) {
        zero = 0,
        two = 2,
        three = 3,
        err = -1,
    };
    const CompactFlags = packed struct(u32) {
        world: bool = false,
        player: bool = false,
        enemy: bool = false,
        _pad: u29 = 0,
    };
    const SparseFlags = packed struct(u32) {
        bit0: bool = false,
        _gap: u2 = 0,
        bit3: bool = false,
        _pad: u28 = 0,
    };

    try std.testing.expectEqual(HintKind.@"enum", enumHint(Contiguous).kind);
    try std.testing.expectEqualStrings("idle,run,jump", enumHint(Contiguous).hint_string);
    try std.testing.expectEqualStrings("zero,two:2,three,err:-1", enumHint(NonContiguous).hint_string);
    try std.testing.expectEqualStrings("A,B,C", enumHint(&.{ "A", "B", "C" }).hint_string);

    try std.testing.expectEqual(HintKind.flags, flags(CompactFlags).kind);
    try std.testing.expectEqualStrings("world,player,enemy", flags(CompactFlags).hint_string);
    try std.testing.expectEqualStrings("bit0,bit3:8", flags(SparseFlags).hint_string);
    try std.testing.expectEqualStrings("Read,Write", flags(&.{ "Read", "Write" }).hint_string);

    // Auto-inference from field type.
    try std.testing.expectEqual(HintKind.@"enum", Hint.inferForType(NonContiguous).kind);
    try std.testing.expectEqualStrings("zero,two:2,three,err:-1", Hint.inferForType(NonContiguous).hint_string);
    try std.testing.expectEqual(HintKind.flags, Hint.inferForType(CompactFlags).kind);
    try std.testing.expectEqualStrings("world,player,enemy", Hint.inferForType(CompactFlags).hint_string);
    try std.testing.expectEqual(HintKind.none, Hint.inferForType(i64).kind);
}

test "range and list-item checks cover boundary values" {
    const inf = std.math.inf(f64);
    const nan = std.math.nan(f64);
    try std.testing.expectEqual(@as(?[]const u8, null), rangeProblem(0, 0, null));
    try std.testing.expectEqual(@as(?[]const u8, null), rangeProblem(-1, 1, 0.001));
    try std.testing.expectEqualStrings("requires finite min and max", rangeProblem(nan, 1, null).?);
    try std.testing.expectEqualStrings("requires finite min and max", rangeProblem(0, inf, null).?);
    try std.testing.expectEqualStrings("requires min <= max", rangeProblem(2, 1, null).?);
    try std.testing.expectEqualStrings("requires step > 0", rangeProblem(0, 1, 0).?);
    try std.testing.expectEqualStrings("requires step > 0", rangeProblem(0, 1, nan).?);
    try std.testing.expectEqualStrings("requires step > 0", rangeProblem(0, 1, inf).?);

    try std.testing.expectEqualStrings("must not be empty", listItemProblem("", false).?);
    try std.testing.expectEqualStrings("must not contain ','", listItemProblem("a,b", true).?);
    try std.testing.expectEqual(@as(?[]const u8, null), listItemProblem("*.png,*.jpg", false));
    try std.testing.expectEqual(@as(?[]const u8, null), listItemProblem("Run:2", true));
}

test "list and whole-string forms generate the same option string" {
    const names = [_][]const u8{ "A", "B:4" };
    try std.testing.expectEqualStrings("A,B:4", enumHint(names).hint_string);
    try std.testing.expectEqualStrings("A,B:4", enumHint(&names).hint_string);
    try std.testing.expectEqualStrings("A,B:4", enumHint("A,B:4").hint_string);
    try std.testing.expectEqualStrings("A,B:4", enumSuggestion(.{ "A", "B:4" }).hint_string);
    // One item of a file filter may itself contain ','.
    try std.testing.expectEqualStrings("*.png,*.jpg,*.webp", file(.{ "*.png,*.jpg", "*.webp" }).hint_string);
    try std.testing.expectEqualStrings("", file("").hint_string);
}

test "custom, fromRaw, UsageFlags, and PropertyInfo interop" {
    const MockGodotHint = enum(i32) {
        property_hint_none = 0,
        property_hint_range = 1,
        property_hint_password = 36,
    };
    const MockGodotUsage = packed struct(u32) {
        @"0": bool = false,
        property_usage_storage: bool = true,
        property_usage_editor: bool = true,
        _rest: u25 = 0,
        property_usage_read_only: bool = false,
        _top: u3 = 0,
    };
    const MockPropertyInfo = struct {
        hint: MockGodotHint = .property_hint_none,
        hint_string: []const u8 = "",
    };

    const h1 = custom(.password, "secret");
    try std.testing.expectEqual(MockGodotHint.property_hint_password, h1.toGodotHint(MockGodotHint));
    try std.testing.expect(h1.skip_type_check);

    const h2 = fromRaw(MockGodotHint.property_hint_range, "0,10");
    try std.testing.expectEqual(HintKind.range, h2.kind);
    try std.testing.expectEqualStrings("0,10", h2.hint_string);

    var pinfo: MockPropertyInfo = .{};
    h2.applyToPropertyInfo(MockPropertyInfo, &pinfo, h2.hint_string);
    try std.testing.expectEqual(MockGodotHint.property_hint_range, pinfo.hint);
    try std.testing.expectEqualStrings("0,10", pinfo.hint_string);

    // Verify UsageFlags exact ABI bit values.
    try std.testing.expectEqual(@as(u32, 0), @as(u32, @bitCast(UsageFlags.none)));
    try std.testing.expectEqual(@as(u32, 6), @as(u32, @bitCast(UsageFlags.default)));
    try std.testing.expectEqual(@as(u32, 2), @as(u32, @bitCast(UsageFlags.no_editor)));
    try std.testing.expectEqual(@as(u32, 4), @as(u32, @bitCast(UsageFlags.editor_only)));
    try std.testing.expectEqual(@as(u32, 64), @as(u32, @bitCast(UsageFlags{ .storage = false, .editor = false, .group = true })));
    try std.testing.expectEqual(@as(u32, 256), @as(u32, @bitCast(UsageFlags{ .storage = false, .editor = false, .subgroup = true })));

    const godot_ro = UsageFlags.read_only_default.toGodot(MockGodotUsage);
    try std.testing.expect(godot_ro.property_usage_storage);
    try std.testing.expect(godot_ro.property_usage_editor);
    try std.testing.expect(godot_ro.property_usage_read_only);
    try std.testing.expectEqual(UsageFlags.read_only_default, UsageFlags.fromGodot(godot_ro));
}

test "type compatibility checks enforce strict Godot whitelists while allowing valid types, Owned, and custom escape hatches" {
    const String = extern struct {
        raw: usize = 0,
        pub fn fromUtf8(_: []const u8) @This() {
            return .{};
        }
    };
    const StringName = extern struct {
        raw: usize = 0,
        pub fn fromComptimeLatin1(_: [:0]const u8) @This() {
            return .{};
        }
    };
    const NodePath = extern struct {
        raw: usize = 0,
        pub fn getNameCount(_: *const @This()) i64 {
            return 0;
        }
    };
    const Array = extern struct {
        raw: usize = 0,
        pub fn pushBack(_: *@This(), _: i64) void {}
    };
    const Dictionary = extern struct {
        raw: usize = 0,
        pub fn has(_: *const @This(), _: i64) bool {
            return false;
        }
    };
    const Callable = extern struct {
        raw: [2]usize = .{ 0, 0 },
        pub fn isValid(_: *const @This()) bool {
            return false;
        }
    };
    const Vector3 = extern struct {
        x: f32 = 0,
        y: f32 = 0,
        z: f32 = 0,
    };
    const Quaternion = extern struct {
        x: f32 = 0,
        y: f32 = 0,
        z: f32 = 0,
        w: f32 = 1,
    };
    const Color = extern struct {
        r: f32 = 0,
        g: f32 = 0,
        b: f32 = 0,
        a: f32 = 1,
    };
    const FakeColor = struct {
        r: f32 = 0,
        g: f32 = 0,
        b: f32 = 0,
        a: f32 = 1,
    };
    const UnrelatedStruct = struct {
        raw: usize = 0,
    };
    const OwnedString = struct {
        pub const OwnedPayload = String;
        inner: ?String = null,
    };

    const Object = opaque {};
    const RefCounted = opaque {
        pub const Base = Object;
    };
    const Resource = opaque {
        pub const Base = RefCounted;
    };
    const Texture2d = opaque {
        pub const Base = Resource;
    };
    const Node = opaque {
        pub const Base = Object;
    };
    const Node2d = opaque {
        pub const Base = Node;
    };
    const CustomResource = struct {
        base: *Resource,
    };
    const CustomNode = struct {
        base: *Node2d,
    };
    const PlainOpaque = opaque {};

    const MockFlags = packed struct(u32) {
        a: bool = false,
        _pad: u31 = 0,
    };
    const MockEnum = enum(i32) { a = 0, b = 1 };

    // Range accepts numeric scalars and Array, rejects unrelated structs / bool / enum / pointers.
    try std.testing.expect(range(0, 10, .{}).isCompatibleWithType(i64));
    try std.testing.expect(range(0, 10, .{}).isCompatibleWithType(f64));
    try std.testing.expect(range(0, 10, .{}).isCompatibleWithType(Array));
    try std.testing.expect(!range(0, 10, .{}).isCompatibleWithType(bool));
    try std.testing.expect(!range(0, 10, .{}).isCompatibleWithType(MockEnum));
    try std.testing.expect(!range(0, 10, .{}).isCompatibleWithType(UnrelatedStruct));
    try std.testing.expect(!range(0, 10, .{}).isCompatibleWithType(String));

    // Color strictly requires extern struct Color{r,g,b,a: f32}.
    try std.testing.expect(colorNoAlpha().isCompatibleWithType(Color));
    try std.testing.expect(!colorNoAlpha().isCompatibleWithType(FakeColor));
    try std.testing.expect(!colorNoAlpha().isCompatibleWithType(i64));

    // String-only hints accept String / Owned(String) and reject unrelated structs & NodePath.
    try std.testing.expect(file("*.png").isCompatibleWithType(String));
    try std.testing.expect(file("*.png").isCompatibleWithType(OwnedString));
    try std.testing.expect(multilineText().isCompatibleWithType(String));
    try std.testing.expect(dir().isCompatibleWithType(String));
    try std.testing.expect(!file("*.png").isCompatibleWithType(UnrelatedStruct));
    try std.testing.expect(!multilineText().isCompatibleWithType(Vector3));
    try std.testing.expect(!dir().isCompatibleWithType(NodePath));
    try std.testing.expect(!file("*.png").isCompatibleWithType(i64));

    // NodePath / Vector / Quaternion / Array / Dictionary / Callable / InputName strict checks.
    try std.testing.expect(nodePathValidTypes("Node2D").isCompatibleWithType(NodePath));
    try std.testing.expect(!nodePathValidTypes("Node2D").isCompatibleWithType(String));
    try std.testing.expect(link("m").isCompatibleWithType(Vector3));
    try std.testing.expect(!link("m").isCompatibleWithType(UnrelatedStruct));
    try std.testing.expect(hideQuaternionEdit().isCompatibleWithType(Quaternion));
    try std.testing.expect(!hideQuaternionEdit().isCompatibleWithType(Vector3));
    try std.testing.expect(arrayType("String").isCompatibleWithType(Array));
    try std.testing.expect(!arrayType("String").isCompatibleWithType(UnrelatedStruct));
    try std.testing.expect(dictionaryType("String", "int").isCompatibleWithType(Dictionary));
    try std.testing.expect(!dictionaryType("String", "int").isCompatibleWithType(Array));
    try std.testing.expect(toolButton("Run", null).isCompatibleWithType(Callable));
    try std.testing.expect(!toolButton("Run", null).isCompatibleWithType(UnrelatedStruct));
    try std.testing.expect(inputName(.{}).isCompatibleWithType(StringName));
    try std.testing.expect(!inputName(.{}).isCompatibleWithType(UnrelatedStruct));

    // Resource/Node hints accept matching Godot class hierarchies and reject raw pointers (*u8) & mismatched hierarchies.
    try std.testing.expect(resourceType("Resource").isCompatibleWithType(?*Resource));
    try std.testing.expect(resourceType("Texture2D").isCompatibleWithType(*Texture2d));
    try std.testing.expect(resourceType("Resource").isCompatibleWithType(?*CustomResource));
    try std.testing.expect(resourceType("Resource").isCompatibleWithType(?*Object));
    try std.testing.expect(!resourceType("Resource").isCompatibleWithType(*u8));
    try std.testing.expect(!resourceType("Resource").isCompatibleWithType(?*u8));
    try std.testing.expect(!resourceType("Resource").isCompatibleWithType(*PlainOpaque));
    try std.testing.expect(!resourceType("Resource").isCompatibleWithType(*Node2d));
    try std.testing.expect(!resourceType("Resource").isCompatibleWithType(*UnrelatedStruct));
    try std.testing.expect(!resourceType("Resource").isCompatibleWithType(i64));

    try std.testing.expect(nodeType("Node2D").isCompatibleWithType(?*Node2d));
    try std.testing.expect(nodeType("Node").isCompatibleWithType(*CustomNode));
    try std.testing.expect(!nodeType("Node").isCompatibleWithType(*u8));
    try std.testing.expect(!nodeType("Node").isCompatibleWithType(*Resource));
    try std.testing.expect(!nodeType("Node").isCompatibleWithType(*UnrelatedStruct));

    try std.testing.expect(flags(MockFlags).isCompatibleWithType(MockFlags));
    try std.testing.expect(flags("A,B").isCompatibleWithType(i64));
    try std.testing.expect(!flags("A,B").isCompatibleWithType(f64));

    // Custom & fromRaw escape hatches explicitly bypass strict type checking.
    try std.testing.expect(custom(.color_no_alpha, "").isCompatibleWithType(i64));
    try std.testing.expect(fromRaw(HintKind.resource_type, "Custom").isCompatibleWithType(*u8));
}

test "Ref(T) hint/class_name inference, api_name resolution, and compatibility boundaries" {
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
    };
    const NonGodotRef = struct {
        x: i32 = 0,
    };

    const MockRef = struct {
        fn Type(comptime T: type) type {
            return struct {
                pub const Target = T;
                ptr: ?*T = null,
                pub fn getOptional(self: *const @This()) ?*T {
                    return self.ptr;
                }
                pub fn replaceRetain(self: *@This(), p: ?*T) void {
                    self.ptr = p;
                }
            };
        }
    }.Type;

    // api_name resolves abbreviated class names exactly
    try std.testing.expectEqualStrings("GLTFDocument", typeToGodotClassName(GltfDocument));
    try std.testing.expectEqualStrings("Texture2D", typeToGodotClassName(Texture2d));
    try std.testing.expectEqualStrings("CustomResource", typeToGodotClassName(CustomResource));

    // Ref(Resource subclass) automatically infers Hint.resourceType + class_name
    const tex_hint = Hint.inferForType(MockRef(Texture2d));
    try std.testing.expectEqual(HintKind.resource_type, tex_hint.kind);
    try std.testing.expectEqualStrings("Texture2D", tex_hint.hint_string);
    try std.testing.expectEqualStrings("Texture2D", inferClassNameForType(MockRef(Texture2d)).?);

    const gltf_hint = Hint.inferForType(MockRef(GltfDocument));
    try std.testing.expectEqual(HintKind.resource_type, gltf_hint.kind);
    try std.testing.expectEqualStrings("GLTFDocument", gltf_hint.hint_string);
    try std.testing.expectEqualStrings("GLTFDocument", inferClassNameForType(MockRef(GltfDocument)).?);

    const custom_hint = Hint.inferForType(MockRef(CustomResource));
    try std.testing.expectEqual(HintKind.resource_type, custom_hint.kind);
    try std.testing.expectEqualStrings("CustomResource", custom_hint.hint_string);
    try std.testing.expectEqualStrings("CustomResource", inferClassNameForType(MockRef(CustomResource)).?);

    // Ref(RefCounted) that is not a Resource does not get a resource_type hint by mistake, but infers class_name = "RefCounted"
    const rc_hint = Hint.inferForType(MockRef(RefCounted));
    try std.testing.expectEqual(HintKind.none, rc_hint.kind);
    try std.testing.expectEqualStrings("", rc_hint.hint_string);
    try std.testing.expectEqualStrings("RefCounted", inferClassNameForType(MockRef(RefCounted)).?);

    // A target that is not a Godot RefCounted does not produce class_name
    try std.testing.expect(inferClassNameForType(MockRef(NonGodotRef)) == null);
    try std.testing.expect(inferClassNameForType(MockRef(Node)) == null);
    try std.testing.expect(inferClassNameForType(?*Texture2d) == null);

    // An ordinary struct that declares a non-type Target constant must not cause a compile error and must not be misidentified as Ref(T)
    const NonTypeTargetStruct = struct {
        pub const Target: u32 = 42;
        ptr: ?*u32 = null,
        pub fn getOptional(_: *const @This()) ?*u32 {
            return null;
        }
        pub fn replaceRetain(_: *@This(), _: ?*u32) void {}
    };
    try std.testing.expect(!isRefType(NonTypeTargetStruct));
    try std.testing.expect(refTarget(NonTypeTargetStruct) == null);
    try std.testing.expect(inferClassNameForType(NonTypeTargetStruct) == null);
    try std.testing.expectEqual(HintKind.none, Hint.inferForType(NonTypeTargetStruct).kind);

    // Compatibility check boundaries
    try std.testing.expect(resourceType("Texture2D").isCompatibleWithType(MockRef(Texture2d)));
    try std.testing.expect(resourceType("ImageTexture").isCompatibleWithType(MockRef(Resource)));
    try std.testing.expect(resourceType(CustomResource).isCompatibleWithType(MockRef(CustomResource)));
    try std.testing.expect(!resourceType("Resource").isCompatibleWithType(MockRef(RefCounted)));
    try std.testing.expect(!nodeType("Node").isCompatibleWithType(MockRef(Texture2d)));
    try std.testing.expect(!range(0, 10, .{}).isCompatibleWithType(MockRef(Texture2d)));
    try std.testing.expect(!file("*.png").isCompatibleWithType(MockRef(Texture2d)));
    try std.testing.expect(custom(.resource_type, "Any").isCompatibleWithType(MockRef(RefCounted)));
}

const std = @import("std");
