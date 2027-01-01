//! Godot 4.8 integration tests for Inspector property groups/subgroups with
//! prefixes, comptime `PropertyHint` builders, declarative `godot_exports`
//! metadata, and one-line `Registry.autoRegister` / `Class(T).autoRegister`.
//!
//! Static call tests need to compile real GDScript, so they run after the scripting language is initialized.
//! All other tests here run cleanly in both initialization and deferred startup modes without requiring SceneTree.

pub fn register(r: *Registry) void {
    // 1. One-line registration for typed declarative Exports.
    r.autoRegister(HeroNode, {}, .auto);

    // 2. Mix `c.autoRegister()` (anonymous `godot_exports`) with manual APIs,
    //    and verify idempotency + name deduplication when overlapping manual calls exist.
    const mixed = r.createClass(AnonMixedNode, {}, .auto);
    mixed.addProperty("score", .withHint(.range(0, 100, .{ .step = 1 })));
    mixed.addSignal(AnonMixedNode.MixedPinged);
    mixed.addConst("MANUAL_LIMIT", .auto);
    mixed.autoRegister();
    mixed.autoRegister(); // Idempotent guard: second call must be a no-op.
    mixed.addProperty("score", .auto); // Deduped against already-registered property.
    mixed.addSignal(AnonMixedNode.MixedPinged); // Deduped against already-registered signal.
    mixed.addConst("MANUAL_LIMIT", .auto); // Deduped against already-registered constant.
    mixed.addPropertyGroup("Manual Section", "manual_");
    mixed.addProperty("manual_value", .withHint(.range(0, 50, .{ .step = 1 })));
    mixed.addPropertySubgroup("Manual Sub", "manual_sub_");
    mixed.addProperty("manual_sub_flag", .auto);
    mixed.addProperty("manual_ref", .auto);
    mixed.addMethod("manual_extra", .auto);
    mixed.addMethod("auto_ping", .auto); // Deduped against auto-registered method.

    // 3. One-line registration for plain classes without `godot_exports`.
    r.autoRegister(PlainAutoNode, {}, .auto);
    r.autoRegister(SignalWatcher, {}, .auto);
    r.autoRegister(ActionProbe, {}, .auto);
}

fn ensureRegistered() void {
    const S = struct {
        var done: bool = false;
    };
    if (!S.done) {
        S.done = true;
        gdzig.testing.loadModule(@This());
    }
}

const MoveMode = enum(i32) {
    idle = 0,
    run = 2,
    stunned = -1,
};

const AbilityFlags = packed struct(u32) {
    double_jump: bool = false,
    dash: bool = false,
    wall_climb: bool = false,
    _pad: u29 = 0,
};

const Action = union(enum) {
    none,
    damage: i32,
    shout: String,
};

const HealthChanged = struct {
    current: i64,
    max: i64,
};

const HeroNode = struct {
    base: *Node,
    // Plain native Zig fields — zero wrappers required.
    move_speed: f64 = 12.5,
    move_jump_height: f64 = 4.0,
    health: i64 = 100,
    max_health: i64 = 100,
    mode: MoveMode = .idle,
    abilities: AbilityFlags = .{ .double_jump = true },
    action: Action = .none,
    display_name: gdzig.Owned(String) = .empty,
    notes: gdzig.Owned(String) = .empty,
    config_file: gdzig.Owned(String) = .empty,
    save_dir: gdzig.Owned(String) = .empty,
    tint: Color = .{ .r = 1.0, .g = 0.5, .b = 0.25, .a = 1.0 },
    target_path: gdzig.Owned(NodePath) = .empty,
    icon_res: ?*Resource = null,
    ref_res: gdzig.Ref(Resource) = .empty,
    ref_tex: gdzig.Ref(Texture2d) = .empty,
    ref_rc: gdzig.Ref(RefCounted) = .empty,
    // OnReady field coexists cleanly on an auto-registered class.
    child_marker: gdzig.OnReady(?*Node) = .init("ChildMarker"),
    ready_count: usize = 0,
    unexported_cache: i64 = 777,

    pub const MAX_LEVEL: i64 = 99;

    pub const godot_exports: Exports = .{
        .properties = &.{
            .group("Movement", "move_"),
            .prop("move_speed", .{ .hint = .range(0, 100, .{ .step = 0.5, .suffix = "m/s" }) }),
            .subgroup("Jump", "move_jump_"),
            .prop("move_jump_height", .{ .hint = .expRange(0.1, 20.0, .{ .step = 0.1 }) }),
            .group("Combat", ""),
            .prop("health", .{ .hint = .range(0, 999, .{ .step = 1 }) }),
            .subgroup("State", ""),
            .field("mode"),
            .field("abilities"),
            .field("action"),
            .endGroup(),
            .prop("display_name", .{ .name = "hero_name", .hint = .placeholderText("Unnamed") }),
            .prop("notes", .{ .hint = .multilineTextWith(.{ .monospace = true }) }),
            .prop("config_file", .{ .hint = .file(&.{ "*.json", "*.cfg" }) }),
            .prop("save_dir", .{ .hint = .dir() }),
            .prop("tint", .{ .hint = .colorNoAlpha(), .read_only = true, .usage = .read_only_default }),
            .prop("target_path", .{ .hint = .nodePathValidTypes(&.{ "Node2D", "Marker2D" }) }),
            .prop("icon_res", .{ .hint = .resourceType("Resource"), .class_name = "Resource" }),
            .field("ref_res"),
            .field("ref_tex"),
            .field("ref_rc"),
            .computed("effective_power", .{ .getter = "getEffectivePower" }),
        },
        .signals = &.{HealthChanged},
        .enums = &.{MoveMode},
        .flags = &.{AbilityFlags},
        .unions = &.{Action},
        .constants = &.{
            .named("MAX_LEVEL"),
            .withValue("EXTRA_BONUS", 42),
        },
        .methods = .{
            .exclude = &.{"internalHelper"},
            .include = &.{ .renamed("_debugTag", "debug_tag"), .withArgs("takeDamage", &.{"amount"}) },
        },
    };

    pub fn create() !*HeroNode {
        const self = try allocator.create(HeroNode);
        self.* = .{ .base = Node.init() };
        self.base.setInstance(HeroNode, self);
        return self;
    }

    pub fn destroy(self: *HeroNode) void {
        self.display_name.deinit();
        self.notes.deinit();
        self.config_file.deinit();
        self.save_dir.deinit();
        self.target_path.deinit();
        self.ref_res.deinit();
        self.ref_tex.deinit();
        self.ref_rc.deinit();
        Variant.deinitUnion(self.action);
        self.base.destroy();
        allocator.destroy(self);
    }

    // Lifecycle/virtual/hot-reload hooks — auto-excluded from ClassDB methods.
    pub fn init() void {}
    pub fn deinit(_: *HeroNode) void {}
    pub fn _ready(self: *HeroNode) void {
        self.ready_count += 1;
    }
    pub fn _process(_: *HeroNode, _: f64) void {}
    pub fn _notification(_: *HeroNode, _: i32, _: bool) void {}
    pub fn hotReloadSave(_: *const HeroNode, _: anytype) void {}
    pub fn hotReloadRestore(_: *HeroNode, _: anytype) void {}

    // Explicitly excluded helper.
    pub fn internalHelper(self: *const HeroNode) i64 {
        return self.unexported_cache;
    }

    // Explicitly included underscore helper with custom Godot name.
    pub fn _debugTag(_: *const HeroNode) i64 {
        return 314;
    }

    // Custom getter/setter auto-detected by property `health`.
    pub fn getHealth(self: *const HeroNode) i64 {
        return self.health;
    }

    pub fn setHealth(self: *HeroNode, value: i64) void {
        self.health = std.math.clamp(value, 0, 999);
    }

    // Backing getter for computed property `effective_power`.
    pub fn getEffectivePower(self: *const HeroNode) i64 {
        return self.health * 2;
    }

    // Auto-discovered public instance method.
    pub fn takeDamage(self: *HeroNode, amount: i64) i64 {
        self.health = @max(@as(i64, 0), self.health - amount);
        return self.health;
    }

    // Auto-discovered public static method.
    pub fn defaultMaxLevel() i64 {
        return MAX_LEVEL;
    }
};

const AnonMixedNode = struct {
    base: *Node,
    score: i64 = 10,
    manual_value: i64 = 25,
    manual_sub_flag: bool = true,
    manual_ref: gdzig.Ref(Texture2d) = .empty,

    pub const MANUAL_LIMIT: i64 = 77;
    pub const MixedPinged = struct {
        code: i64,
    };

    pub const godot_exports = .{
        .properties = .{
            .{ .group = "Auto Section", .prefix = "" },
            .{ .field = "score", .hint = Hint.range(0, 100, .{ .step = 1 }) },
        },
        .signals = .{MixedPinged},
        .constants = .{"MANUAL_LIMIT"},
        .methods = .{
            .mode = .explicit,
            .include = .{"autoPing"},
        },
    };

    pub fn create() !*AnonMixedNode {
        const self = try allocator.create(AnonMixedNode);
        self.* = .{ .base = Node.init() };
        self.base.setInstance(AnonMixedNode, self);
        return self;
    }

    pub fn destroy(self: *AnonMixedNode) void {
        self.manual_ref.deinit();
        self.base.destroy();
        allocator.destroy(self);
    }

    pub fn autoPing(_: *const AnonMixedNode) i64 {
        return 111;
    }

    pub fn manualExtra(_: *const AnonMixedNode) i64 {
        return 222;
    }

    pub fn unexposedHelper(_: *const AnonMixedNode) i64 {
        return 333;
    }
};

const PlainAutoNode = struct {
    base: *Node,
    counter: i64 = 0,

    pub fn create() !*PlainAutoNode {
        const self = try allocator.create(PlainAutoNode);
        self.* = .{ .base = Node.init() };
        self.base.setInstance(PlainAutoNode, self);
        return self;
    }

    pub fn destroy(self: *PlainAutoNode) void {
        self.base.destroy();
        allocator.destroy(self);
    }

    pub fn _ready(_: *PlainAutoNode) void {}

    pub fn bump(self: *PlainAutoNode, delta: i64) i64 {
        self.counter += delta;
        return self.counter;
    }
};

const SignalWatcher = struct {
    base: *Object,
    calls: usize = 0,
    last_current: i64 = 0,
    last_max: i64 = 0,

    pub fn create() !*SignalWatcher {
        const self = try allocator.create(SignalWatcher);
        self.* = .{ .base = Object.init() };
        self.base.setInstance(SignalWatcher, self);
        return self;
    }

    pub fn destroy(self: *SignalWatcher) void {
        self.base.destroy();
        allocator.destroy(self);
    }

    pub fn onHealthChanged(self: *SignalWatcher, current: i64, max: i64) void {
        self.calls += 1;
        self.last_current = current;
        self.last_max = max;
    }
};

const ReflectedProp = struct {
    name_buf: [64]u8 = undefined,
    name_len: usize = 0,
    hint: i64 = 0,
    hint_string_buf: [128]u8 = undefined,
    hint_string_len: usize = 0,
    usage: i64 = 0,
    class_name_buf: [64]u8 = undefined,
    class_name_len: usize = 0,

    fn name(self: *const ReflectedProp) []const u8 {
        return self.name_buf[0..self.name_len];
    }

    fn hintString(self: *const ReflectedProp) []const u8 {
        return self.hint_string_buf[0..self.hint_string_len];
    }

    fn className(self: *const ReflectedProp) []const u8 {
        return self.class_name_buf[0..self.class_name_len];
    }
};

fn readPropertyList(comptime T: type, out: []ReflectedProp) usize {
    var list: Array = ClassDb.classGetPropertyList(.fromType(T), .{ .no_inheritance = true });
    defer list.deinit();

    const total: usize = @intCast(list.size());
    var count: usize = 0;

    for (0..total) |i| {
        if (count >= out.len) break;
        const elem = list.get(@intCast(i));
        defer elem.deinit();
        var dict = elem.as(Dictionary) orelse continue;
        defer dict.deinit();

        var rec: ReflectedProp = .{};

        const name_v = dict.get(Variant.wrap(StringName, &.fromComptimeLatin1("name")), .{});
        defer name_v.deinit();
        if (name_v.as(String)) |s| {
            var name_str = s;
            defer name_str.deinit();
            rec.name_len = name_str.toUtf8Buf(&rec.name_buf).len;
        }

        const hint_v = dict.get(Variant.wrap(StringName, &.fromComptimeLatin1("hint")), .{});
        defer hint_v.deinit();
        rec.hint = hint_v.as(i64) orelse 0;

        const hint_str_v = dict.get(Variant.wrap(StringName, &.fromComptimeLatin1("hint_string")), .{});
        defer hint_str_v.deinit();
        if (hint_str_v.as(String)) |s| {
            var hs = s;
            defer hs.deinit();
            rec.hint_string_len = hs.toUtf8Buf(&rec.hint_string_buf).len;
        }

        const usage_v = dict.get(Variant.wrap(StringName, &.fromComptimeLatin1("usage")), .{});
        defer usage_v.deinit();
        rec.usage = usage_v.as(i64) orelse 0;

        const cname_v = dict.get(Variant.wrap(StringName, &.fromComptimeLatin1("class_name")), .{});
        defer cname_v.deinit();
        if (cname_v.as(String)) |s| {
            var cs = s;
            defer cs.deinit();
            rec.class_name_len = cs.toUtf8Buf(&rec.class_name_buf).len;
        }

        out[count] = rec;
        count += 1;
    }

    return count;
}

fn findProp(props: []const ReflectedProp, target_name: []const u8) ?usize {
    for (props, 0..) |*p, i| {
        if (std.mem.eql(u8, p.name(), target_name)) return i;
    }
    return null;
}

/// Reads `dict[key]` as UTF-8 text into `buf`.
fn dictText(dict: *Dictionary, comptime key: [:0]const u8, buf: []u8) ![]const u8 {
    const value = dict.get(Variant.wrap(StringName, &.fromComptimeLatin1(key)), .{});
    defer value.deinit();
    var text = value.as(String) orelse return error.TestUnexpectedResult;
    defer text.deinit();
    return text.toUtf8Buf(buf);
}

/// Returns the name of the single argument of `method_name`, copied into `buf`.
fn soleArgName(methods: *Array, method_name: []const u8, buf: []u8) ![]const u8 {
    for (0..@intCast(methods.size())) |i| {
        const elem = methods.get(@intCast(i));
        defer elem.deinit();
        var dict = elem.as(Dictionary) orelse continue;
        defer dict.deinit();
        var name_buf: [64]u8 = undefined;
        if (!std.mem.eql(u8, try dictText(&dict, "name", &name_buf), method_name)) continue;

        const args_value = dict.get(Variant.wrap(StringName, &.fromComptimeLatin1("args")), .{});
        defer args_value.deinit();
        var args = args_value.as(Array) orelse return error.TestUnexpectedResult;
        defer args.deinit();
        try testing.expectEqual(@as(i64, 1), args.size());
        const arg = args.get(0);
        defer arg.deinit();
        var arg_dict = arg.as(Dictionary) orelse return error.TestUnexpectedResult;
        defer arg_dict.deinit();
        return dictText(&arg_dict, "name", buf);
    }
    return error.TestUnexpectedResult;
}

/// Register separately so that button actions, properties, and default values do not interfere with existing grouping and accessor tests.
const ActionProbe = struct {
    base: *Node,
    clicks: i64 = 0,

    pub const godot_exports: Exports = .{
        .properties = &.{
            .toolButton("applyMark", .{ .text = "Apply mark", .icon = "Callable", .name = "mark_button" }),
        },
        .methods = .{
            .mode = .explicit,
            .include = &.{
                .renamed("applyMark", "make_mark"),
                .{
                    .decl_name = "quote",
                    .name = "quote_price",
                    .arg_names = &.{ "units", "price", "promo", "label" },
                    .defaults = Registry.auto_register.normalizeDefaults(.{ 7, true, "tea" }),
                },
                .withDefaults("measure", .{ 0.5, null }),
                .withDefaults("names", .{ "market", "street/teahouse" }),
                .withDefaults("staticPrice", .{3}),
            },
        },
    };

    pub fn create() !*ActionProbe {
        const self = try allocator.create(ActionProbe);
        self.* = .{ .base = Node.init() };
        self.base.setInstance(ActionProbe, self);
        return self;
    }

    pub fn destroy(self: *ActionProbe) void {
        self.base.destroy();
        allocator.destroy(self);
    }

    pub fn applyMark(self: *ActionProbe) void {
        self.clicks += 1;
    }

    pub fn quote(_: *const ActionProbe, units: i64, price: i32, promo: bool, label: String) i64 {
        const delta: i64 = if (promo) 1 else 0;
        return if (label.eqlUtf8("tea")) units * price - delta else -1;
    }

    pub fn measure(_: *ActionProbe, scale: f32, target: ?*Node) f64 {
        return if (target == null) scale else -1;
    }

    pub fn staticPrice(price: i64) i64 {
        return price * 2;
    }

    pub fn names(_: *ActionProbe, name: StringName, path: NodePath) bool {
        var text = String.fromStringName(name);
        defer text.deinit();
        return text.eqlUtf8("market") and path.getNameCount() == 2;
    }
};

test "ClassDB reflects ordered property groups, subgroups, prefixes, hints, and usage flags" {
    ensureRegistered();

    var props_buf: [32]ReflectedProp = undefined;
    const count = readPropertyList(HeroNode, &props_buf);
    const props = props_buf[0..count];

    const idx_movement = findProp(props, "Movement").?;
    const idx_move_speed = findProp(props, "move_speed").?;
    const idx_jump = findProp(props, "Jump").?;
    const idx_move_jump_height = findProp(props, "move_jump_height").?;
    const idx_combat = findProp(props, "Combat").?;
    const idx_health = findProp(props, "health").?;
    const idx_state = findProp(props, "State").?;
    const idx_mode = findProp(props, "mode").?;
    const idx_abilities = findProp(props, "abilities").?;
    const idx_action = findProp(props, "action").?;
    const idx_hero_name = findProp(props, "hero_name").?;
    const idx_notes = findProp(props, "notes").?;
    const idx_config_file = findProp(props, "config_file").?;
    const idx_save_dir = findProp(props, "save_dir").?;
    const idx_tint = findProp(props, "tint").?;
    const idx_target_path = findProp(props, "target_path").?;
    const idx_icon_res = findProp(props, "icon_res").?;
    const idx_ref_res = findProp(props, "ref_res").?;
    const idx_ref_tex = findProp(props, "ref_tex").?;
    const idx_ref_rc = findProp(props, "ref_rc").?;
    const idx_effective_power = findProp(props, "effective_power").?;

    // Strict declaration order preserved across groups, subgroups, and properties.
    try testing.expect(idx_movement < idx_move_speed);
    try testing.expect(idx_move_speed < idx_jump);
    try testing.expect(idx_jump < idx_move_jump_height);
    try testing.expect(idx_move_jump_height < idx_combat);
    try testing.expect(idx_combat < idx_health);
    try testing.expect(idx_health < idx_state);
    try testing.expect(idx_state < idx_mode);
    try testing.expect(idx_mode < idx_abilities);
    try testing.expect(idx_abilities < idx_action);
    try testing.expect(idx_action < idx_hero_name);
    try testing.expect(idx_hero_name < idx_effective_power);

    // Group & subgroup usage flags and prefixes.
    const group_bit: i64 = @as(u32, @bitCast(PropertyUsageFlags{
        .property_usage_storage = false,
        .property_usage_editor = false,
        .property_usage_group = true,
    }));
    const subgroup_bit: i64 = @as(u32, @bitCast(PropertyUsageFlags{
        .property_usage_storage = false,
        .property_usage_editor = false,
        .property_usage_subgroup = true,
    }));
    try testing.expect((props[idx_movement].usage & group_bit) != 0);
    try testing.expectEqualStrings("move_", props[idx_movement].hintString());
    try testing.expect((props[idx_jump].usage & subgroup_bit) != 0);
    try testing.expectEqualStrings("move_jump_", props[idx_jump].hintString());
    try testing.expect((props[idx_combat].usage & group_bit) != 0);
    try testing.expectEqualStrings("", props[idx_combat].hintString());
    try testing.expect((props[idx_state].usage & subgroup_bit) != 0);

    // PropertyHint values and hint strings.
    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_range)), props[idx_move_speed].hint);
    try testing.expectEqualStrings("0,100,0.5,suffix:m/s", props[idx_move_speed].hintString());

    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_range)), props[idx_move_jump_height].hint);
    try testing.expectEqualStrings("0.1,20,0.1,exp", props[idx_move_jump_height].hintString());

    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_enum)), props[idx_mode].hint);
    try testing.expectEqualStrings("idle,run:2,stunned:-1", props[idx_mode].hintString());

    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_flags)), props[idx_abilities].hint);
    try testing.expectEqualStrings("double_jump,dash,wall_climb", props[idx_abilities].hintString());

    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_placeholder_text)), props[idx_hero_name].hint);
    try testing.expectEqualStrings("Unnamed", props[idx_hero_name].hintString());

    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_multiline_text)), props[idx_notes].hint);
    try testing.expectEqualStrings("monospace", props[idx_notes].hintString());

    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_file)), props[idx_config_file].hint);
    try testing.expectEqualStrings("*.json,*.cfg", props[idx_config_file].hintString());

    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_dir)), props[idx_save_dir].hint);

    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_color_no_alpha)), props[idx_tint].hint);
    const read_only_bit: i64 = @as(u32, @bitCast(PropertyUsageFlags{
        .property_usage_storage = false,
        .property_usage_editor = false,
        .property_usage_read_only = true,
    }));
    try testing.expect((props[idx_tint].usage & read_only_bit) != 0);

    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_node_path_valid_types)), props[idx_target_path].hint);
    try testing.expectEqualStrings("Node2D,Marker2D", props[idx_target_path].hintString());

    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_resource_type)), props[idx_icon_res].hint);
    try testing.expectEqualStrings("Resource", props[idx_icon_res].hintString());
    try testing.expectEqualStrings("Resource", props[idx_icon_res].className());

    // Auto-inferred gdzig.Ref(T) metadata: Resource subclasses get resource_type + class_name;
    // non-Resource RefCounted gets hint_none + class_name.
    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_resource_type)), props[idx_ref_res].hint);
    try testing.expectEqualStrings("Resource", props[idx_ref_res].hintString());
    try testing.expectEqualStrings("Resource", props[idx_ref_res].className());

    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_resource_type)), props[idx_ref_tex].hint);
    try testing.expectEqualStrings("Texture2D", props[idx_ref_tex].hintString());
    try testing.expectEqualStrings("Texture2D", props[idx_ref_tex].className());

    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_none)), props[idx_ref_rc].hint);
    try testing.expectEqualStrings("", props[idx_ref_rc].hintString());
    try testing.expectEqualStrings("RefCounted", props[idx_ref_rc].className());

    // Unexported field is absent.
    try testing.expect(findProp(props, "unexported_cache") == null);
    try testing.expect(findProp(props, "child_marker") == null);
}

test "auto-registered properties read and write native fields, Owned builtins, enums, flags, unions, resources, and computed properties" {
    ensureRegistered();

    const hero = try HeroNode.create();
    defer hero.destroy();
    const obj: *Object = .upcast(hero);

    // Native f64 field.
    {
        const v = obj.get(.fromComptimeLatin1("move_speed"));
        defer v.deinit();
        try testing.expectEqual(@as(f64, 12.5), v.as(f64).?);
    }
    obj.set(.fromComptimeLatin1("move_speed"), .init(f64, 42.5));
    try testing.expectEqual(@as(f64, 42.5), hero.move_speed);

    // Custom getter/setter clamping on `health`.
    obj.set(.fromComptimeLatin1("health"), .init(i64, 2500));
    try testing.expectEqual(@as(i64, 999), hero.health);
    obj.set(.fromComptimeLatin1("health"), .init(i64, -50));
    try testing.expectEqual(@as(i64, 0), hero.health);
    obj.set(.fromComptimeLatin1("health"), .init(i64, 80));

    // Computed property `effective_power` (health * 2).
    {
        const v = obj.get(.fromComptimeLatin1("effective_power"));
        defer v.deinit();
        try testing.expectEqual(@as(i64, 160), v.as(i64).?);
    }

    // Enum field roundtrip including negative value.
    obj.set(.fromComptimeLatin1("mode"), .init(i64, -1));
    try testing.expectEqual(MoveMode.stunned, hero.mode);
    {
        const v = obj.get(.fromComptimeLatin1("mode"));
        defer v.deinit();
        try testing.expectEqual(@as(i64, -1), v.as(i64).?);
    }

    // Packed struct flags field roundtrip.
    obj.set(.fromComptimeLatin1("abilities"), .init(i64, 0b101));
    try testing.expect(hero.abilities.double_jump);
    try testing.expect(!hero.abilities.dash);
    try testing.expect(hero.abilities.wall_climb);

    // Tagged union field with owned String payload.
    {
        const shout: Action = .{ .shout = .fromLatin1("hi") };
        defer Variant.deinitUnion(shout);
        const boxed = Variant.init(Action, shout);
        defer boxed.deinit();
        obj.set(.fromComptimeLatin1("action"), boxed);
    }
    try testing.expect(hero.action == .shout);
    {
        var buf: [16]u8 = undefined;
        try testing.expectEqualStrings("hi", hero.action.shout.toUtf8Buf(&buf));
    }

    // Custom-named `Owned(String)` field (`display_name` -> `"hero_name"`).
    {
        var s = String.fromLatin1("Arno");
        defer s.deinit();
        const boxed = Variant.init(String, s);
        defer boxed.deinit();
        obj.set(.fromComptimeLatin1("hero_name"), boxed);
    }
    {
        const got = obj.get(.fromComptimeLatin1("hero_name"));
        defer got.deinit();
        var s = got.as(String).?;
        defer s.deinit();
        var buf: [16]u8 = undefined;
        try testing.expectEqualStrings("Arno", s.toUtf8Buf(&buf));
        try testing.expectEqualStrings("Arno", hero.display_name.get().toUtf8Buf(&buf));
    }

    // `Owned(NodePath)` field.
    {
        var path_text = String.fromLatin1("ChildMarker");
        defer path_text.deinit();
        var np = NodePath.fromString(path_text);
        defer np.deinit();
        const boxed = Variant.init(NodePath, np);
        defer boxed.deinit();
        obj.set(.fromComptimeLatin1("target_path"), boxed);
    }
    try testing.expect(hero.target_path.isAlive());

    // Read-only `Color` property.
    {
        const c_val = obj.get(.fromComptimeLatin1("tint"));
        defer c_val.deinit();
        const col = c_val.as(Color).?;
        try testing.expectEqual(@as(f32, 1.0), col.r);
        try testing.expectEqual(@as(f32, 0.5), col.g);
    }

    // Resource pointer property keeps exact RefCounted lifetime (zero leaks).
    const res = Resource.init();
    try testing.expectEqual(@as(i32, 1), res.getReferenceCount());
    {
        const boxed = Variant.init(*Resource, res);
        defer boxed.deinit();
        obj.set(.fromComptimeLatin1("icon_res"), boxed);
    }
    try testing.expectEqual(res, hero.icon_res.?);
    hero.icon_res = null;
    try testing.expectEqual(@as(i32, 1), res.getReferenceCount());
    try testing.expect(res.unreference());
    res.destroy();
}

test "auto-registered Ref(T) fields preserve RefCounted lifetime across get, set, replace, null, wrong-type rejection, and destroy" {
    ensureRegistered();

    const hero = try HeroNode.create();
    const obj: *Object = .upcast(hero);

    // 1. When initially empty, the getter returns nil
    {
        const initial = obj.get(.fromComptimeLatin1("ref_res"));
        defer initial.deinit();
        try testing.expectEqual(Variant.Tag.nil, initial.tag);
    }

    // 2. Write a Resource: the setter increments the reference count (1 -> 2), and the getter increments it again and returns it when the returned Variant is destroyed
    const res_a = Resource.init();
    const res_b = Resource.init();
    try testing.expectEqual(@as(i32, 1), res_a.getReferenceCount());
    try testing.expectEqual(@as(i32, 1), res_b.getReferenceCount());
    {
        const boxed = Variant.init(*Resource, res_a);
        defer boxed.deinit();
        obj.set(.fromComptimeLatin1("ref_res"), boxed);
    }
    try testing.expectEqual(res_a, hero.ref_res.getOptional().?);
    try testing.expectEqual(@as(i32, 2), res_a.getReferenceCount());
    {
        const got = obj.get(.fromComptimeLatin1("ref_res"));
        defer got.deinit();
        try testing.expectEqual(@as(i32, 3), res_a.getReferenceCount());
        try testing.expectEqual(res_a, got.as(*Resource).?);
    }
    try testing.expectEqual(@as(i32, 2), res_a.getReferenceCount());

    // 3. Writing the same object again (self-assignment) keeps the reference count unchanged
    {
        const boxed = Variant.init(*Resource, res_a);
        defer boxed.deinit();
        obj.set(.fromComptimeLatin1("ref_res"), boxed);
    }
    try testing.expectEqual(@as(i32, 2), res_a.getReferenceCount());

    // 4. Replace with res_b: res_a drops by one back to 1, and res_b increases by one to 2
    {
        const boxed = Variant.init(*Resource, res_b);
        defer boxed.deinit();
        obj.set(.fromComptimeLatin1("ref_res"), boxed);
    }
    try testing.expectEqual(@as(i32, 1), res_a.getReferenceCount());
    try testing.expectEqual(@as(i32, 2), res_b.getReferenceCount());
    try testing.expectEqual(res_b, hero.ref_res.getOptional().?);

    // 5. A subclass ImageTexture can be written into Ref(Texture2d), while a wrong class (Node / plain Resource) is rejected without changing the original value
    const img_tex = ImageTexture.init();
    const wrong_node = Node.init();
    defer wrong_node.destroy();
    {
        const boxed = Variant.init(*ImageTexture, img_tex);
        defer boxed.deinit();
        obj.set(.fromComptimeLatin1("ref_tex"), boxed);
    }
    try testing.expectEqual(@as(i32, 2), img_tex.getReferenceCount());
    {
        const wrong_v = Variant.init(*Node, wrong_node);
        defer wrong_v.deinit();
        obj.set(.fromComptimeLatin1("ref_tex"), wrong_v);
    }
    {
        const wrong_res = Variant.init(*Resource, res_a);
        defer wrong_res.deinit();
        obj.set(.fromComptimeLatin1("ref_tex"), wrong_res);
    }
    try testing.expectEqual(@as(i32, 2), img_tex.getReferenceCount());
    try testing.expectEqual(@as(i32, 1), res_a.getReferenceCount());
    try testing.expectEqual(@as(?*Texture2d, gdzig.class.upcast(*Texture2d, img_tex)), hero.ref_tex.getOptional());

    // 5b. Ref(RefCounted) that is not a Resource can be read and written, and the reference count is conserved
    const rc = RefCounted.init();
    try testing.expectEqual(@as(i32, 1), rc.getReferenceCount());
    {
        const boxed = Variant.init(*RefCounted, rc);
        defer boxed.deinit();
        obj.set(.fromComptimeLatin1("ref_rc"), boxed);
    }
    try testing.expectEqual(@as(i32, 2), rc.getReferenceCount());
    try testing.expectEqual(@as(?*RefCounted, rc), hero.ref_rc.getOptional());
    obj.set(.fromComptimeLatin1("ref_rc"), .nil);
    try testing.expectEqual(@as(i32, 1), rc.getReferenceCount());
    try testing.expect(rc.unreference());
    rc.destroy();

    // 6. Clear and release: after ref_res is set to nil, the res_b reference returns to 1
    obj.set(.fromComptimeLatin1("ref_res"), .nil);
    try testing.expectEqual(@as(?*Resource, null), hero.ref_res.getOptional());
    try testing.expectEqual(@as(i32, 1), res_b.getReferenceCount());

    // 7. Destroying the host automatically releases remaining Ref(T) values (ref_tex returns the img_tex reference)
    hero.destroy();
    try testing.expectEqual(@as(i32, 1), img_tex.getReferenceCount());

    try testing.expect(res_a.unreference());
    res_a.destroy();
    try testing.expect(res_b.unreference());
    res_b.destroy();
    try testing.expect(img_tex.unreference());
    img_tex.destroy();
}

test "Ref(T) field ptrcall getter/setter, wrong-class rejection, and hot-reload roundtrip preserve exact refcounts" {
    ensureRegistered();

    const hero = try HeroNode.create();
    const img_tex = ImageTexture.init();
    const plain_res = Resource.init();
    try testing.expectEqual(@as(i32, 1), img_tex.getReferenceCount());
    try testing.expectEqual(@as(i32, 1), plain_res.getReferenceCount());

    const get_cfg = gdzig.extension.testing.MethodConfig(HeroNode).getter("get_ref_tex", "ref_tex");
    const set_cfg = gdzig.extension.testing.MethodConfig(HeroNode).setter("set_ref_tex", "ref_tex");

    // 1. ptrcall writes subclass ImageTexture -> refcount 1 -> 2 (plus 1 temporarily held by the local Ref slot)
    {
        var tex_ref: ?*anyopaque = null;
        gdzig.raw.refSetObject(@ptrCast(&tex_ref), @ptrCast(img_tex));
        defer gdzig.raw.refSetObject(@ptrCast(&tex_ref), null);
        try testing.expectEqual(@as(i32, 2), img_tex.getReferenceCount());

        const args = [_]?*const anyopaque{@ptrCast(&tex_ref)};
        set_cfg.ptr_call.?(hero, @ptrCast(&args), null);
        try testing.expectEqual(@as(i32, 3), img_tex.getReferenceCount());
    }
    try testing.expectEqual(@as(i32, 2), img_tex.getReferenceCount());
    try testing.expectEqual(@as(?*Texture2d, gdzig.class.upcast(*Texture2d, img_tex)), hero.ref_tex.getOptional());

    // 2. ptrcall reads the returned Ref slot -> refcount 2 -> 3, and returns to 2 after the slot is released
    {
        var out_ref: ?*anyopaque = null;
        defer gdzig.raw.refSetObject(@ptrCast(&out_ref), null);
        get_cfg.ptr_call.?(hero, null, @ptrCast(&out_ref));
        try testing.expectEqual(@as(?*anyopaque, @ptrCast(img_tex)), gdzig.raw.refGetObject(@ptrCast(&out_ref)));
        try testing.expectEqual(@as(i32, 3), img_tex.getReferenceCount());
    }
    try testing.expectEqual(@as(i32, 2), img_tex.getReferenceCount());

    // 3. ptrcall passing a wrong-class Resource (not Texture2d) is safely ignored, and the original value and both reference counts are unchanged
    {
        var wrong_ref: ?*anyopaque = null;
        gdzig.raw.refSetObject(@ptrCast(&wrong_ref), @ptrCast(plain_res));
        defer gdzig.raw.refSetObject(@ptrCast(&wrong_ref), null);
        const args = [_]?*const anyopaque{@ptrCast(&wrong_ref)};
        set_cfg.ptr_call.?(hero, @ptrCast(&args), null);
    }
    try testing.expectEqual(@as(i32, 2), img_tex.getReferenceCount());
    try testing.expectEqual(@as(i32, 1), plain_res.getReferenceCount());
    try testing.expectEqual(@as(?*Texture2d, gdzig.class.upcast(*Texture2d, img_tex)), hero.ref_tex.getOptional());

    // 4. Hot-reload save/restore: ref_tex is fully preserved across reload with no reference-count drift, and an empty ref_res stays empty
    const reloaded = try gdzig.extension.testing.simulateHotReload(HeroNode, hero);
    try testing.expectEqual(@as(?*Texture2d, gdzig.class.upcast(*Texture2d, img_tex)), reloaded.ref_tex.getOptional());
    try testing.expectEqual(@as(?*Resource, null), reloaded.ref_res.getOptional());
    try testing.expectEqual(@as(i32, 2), img_tex.getReferenceCount());

    // 5. ptrcall clear and release: ref_tex becomes empty, and the img_tex reference returns to 1
    {
        var null_ref: ?*anyopaque = null;
        const args = [_]?*const anyopaque{@ptrCast(&null_ref)};
        set_cfg.ptr_call.?(reloaded, @ptrCast(&args), null);
    }
    try testing.expectEqual(@as(?*Texture2d, null), reloaded.ref_tex.getOptional());
    try testing.expectEqual(@as(i32, 1), img_tex.getReferenceCount());

    reloaded.destroy();
    try testing.expect(img_tex.unreference());
    img_tex.destroy();
    try testing.expect(plain_res.unreference());
    plain_res.destroy();
}

test "auto-discovered methods register cleanly while lifecycle, virtual, and excluded hooks are skipped" {
    ensureRegistered();

    const cls: StringName = .fromType(HeroNode);

    // Expected bound methods.
    try testing.expect(ClassDb.classHasMethod(cls, .fromComptimeLatin1("take_damage"), .{ .no_inheritance = true }));
    try testing.expect(ClassDb.classHasMethod(cls, .fromComptimeLatin1("default_max_level"), .{ .no_inheritance = true }));
    try testing.expect(ClassDb.classHasMethod(cls, .fromComptimeLatin1("get_health"), .{ .no_inheritance = true }));
    try testing.expect(ClassDb.classHasMethod(cls, .fromComptimeLatin1("set_health"), .{ .no_inheritance = true }));
    try testing.expect(ClassDb.classHasMethod(cls, .fromComptimeLatin1("get_effective_power"), .{ .no_inheritance = true }));
    try testing.expect(ClassDb.classHasMethod(cls, .fromComptimeLatin1("debug_tag"), .{ .no_inheritance = true }));

    // Lifecycle, virtual, hot-reload, and explicitly excluded hooks must NOT be registered as ClassDB methods.
    const excluded = [_][:0]const u8{
        "create",
        "destroy",
        "init",
        "deinit",
        "_ready",
        "_process",
        "_notification",
        "hot_reload_save",
        "hot_reload_restore",
        "internal_helper",
        "_debug_tag",
    };
    for (excluded) |name| {
        try testing.expect(!ClassDb.classHasMethod(cls, .fromLatin1(name, true), .{ .no_inheritance = true }));
    }

    // Invoke auto-registered instance and renamed methods through Godot.
    const hero = try HeroNode.create();
    defer hero.destroy();
    const obj: *Object = .upcast(hero);

    {
        const res = obj.call(.fromComptimeLatin1("take_damage"), .{@as(i64, 30)});
        defer res.deinit();
        try testing.expectEqual(@as(i64, 70), res.as(i64).?);
    }
    {
        const res = obj.call(.fromComptimeLatin1("debug_tag"), .{});
        defer res.deinit();
        try testing.expectEqual(@as(i64, 314), res.as(i64).?);
    }
}

test "arg_names are reported by ClassDB and unnamed methods keep placeholder parameter names" {
    ensureRegistered();

    var methods = ClassDb.classGetMethodList(.fromType(HeroNode), .{ .no_inheritance = true });
    defer methods.deinit();

    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("amount", try soleArgName(&methods, "take_damage", &buf));
    // Godot fills in a placeholder for parameters registered without a name.
    try testing.expectEqualStrings("_unnamed_arg0", try soleArgName(&methods, "set_health", &buf));
}

test "declarative signals, enums, flags, tagged unions, and constants reflect and fire in Godot" {
    ensureRegistered();

    const cls: StringName = .fromType(HeroNode);

    // Enum, flags, tagged union, and standalone integer constants.
    try testing.expect(ClassDb.classHasEnum(cls, .fromComptimeLatin1("MoveMode"), .{ .no_inheritance = true }));
    try testing.expectEqual(@as(i64, 2), ClassDb.classGetIntegerConstant(cls, .fromComptimeLatin1("run")));
    try testing.expectEqual(@as(i64, -1), ClassDb.classGetIntegerConstant(cls, .fromComptimeLatin1("stunned")));

    try testing.expect(ClassDb.classHasEnum(cls, .fromComptimeLatin1("AbilityFlags"), .{ .no_inheritance = true }));
    try testing.expectEqual(@as(i64, 1), ClassDb.classGetIntegerConstant(cls, .fromComptimeLatin1("double_jump")));
    try testing.expectEqual(@as(i64, 4), ClassDb.classGetIntegerConstant(cls, .fromComptimeLatin1("wall_climb")));

    try testing.expect(ClassDb.classHasEnum(cls, .fromComptimeLatin1("Action"), .{ .no_inheritance = true }));
    try testing.expectEqual(@as(i64, 1), ClassDb.classGetIntegerConstant(cls, .fromComptimeLatin1("damage")));

    try testing.expectEqual(@as(i64, 99), ClassDb.classGetIntegerConstant(cls, .fromComptimeLatin1("MAX_LEVEL")));
    try testing.expectEqual(@as(i64, 42), ClassDb.classGetIntegerConstant(cls, .fromComptimeLatin1("EXTRA_BONUS")));

    // Signal reflection and end-to-end connect/emit/disconnect.
    try testing.expect(ClassDb.classHasSignal(cls, .fromComptimeLatin1("health_changed")));

    const hero = try HeroNode.create();
    defer hero.destroy();
    const watcher = try SignalWatcher.create();
    defer watcher.destroy();

    const callable: Callable = .fromClosure(watcher, &SignalWatcher.onHealthChanged);
    try hero.base.connect(HealthChanged, callable);
    try hero.base.emit(HealthChanged, .{ .current = 65, .max = 100 });
    try testing.expectEqual(@as(usize, 1), watcher.calls);
    try testing.expectEqual(@as(i64, 65), watcher.last_current);
    try testing.expectEqual(@as(i64, 100), watcher.last_max);

    hero.base.disconnect(HealthChanged, callable);
    try hero.base.emit(HealthChanged, .{ .current = 10, .max = 100 });
    try testing.expectEqual(@as(usize, 1), watcher.calls);
}

test "OnReady fields coexist cleanly on an auto-registered class" {
    ensureRegistered();

    const hero = try HeroNode.create();
    defer hero.destroy();

    const child = Node.init();
    child.setName(.fromComptimeLatin1("ChildMarker"));
    hero.base.addChild(child, .{});

    hero.base.notification(Node.NOTIFICATION_READY, .{});
    try testing.expectEqual(@as(usize, 1), hero.ready_count);
    try testing.expectEqual(child, hero.child_marker.value.?);
}

test "c.autoRegister mixes freely with manual Class(T) APIs and plain classes need no godot_exports" {
    ensureRegistered();

    // Mixed anonymous godot_exports + repeated autoRegister() + overlapping manual calls.
    const mixed_cls: StringName = .fromType(AnonMixedNode);
    try testing.expect(ClassDb.classHasMethod(mixed_cls, .fromComptimeLatin1("auto_ping"), .{ .no_inheritance = true }));
    try testing.expect(ClassDb.classHasMethod(mixed_cls, .fromComptimeLatin1("manual_extra"), .{ .no_inheritance = true }));
    try testing.expect(!ClassDb.classHasMethod(mixed_cls, .fromComptimeLatin1("unexposed_helper"), .{ .no_inheritance = true }));
    try testing.expect(ClassDb.classHasSignal(mixed_cls, .fromComptimeLatin1("mixed_pinged")));
    try testing.expectEqual(@as(i64, 77), ClassDb.classGetIntegerConstant(mixed_cls, .fromComptimeLatin1("MANUAL_LIMIT")));

    var props_buf: [16]ReflectedProp = undefined;
    const count = readPropertyList(AnonMixedNode, &props_buf);
    const props = props_buf[0..count];

    // `score` must appear exactly once despite manual + auto + repeated autoRegister() calls.
    var score_occurrences: usize = 0;
    for (props) |*p| {
        if (std.mem.eql(u8, p.name(), "score")) score_occurrences += 1;
    }
    try testing.expectEqual(@as(usize, 1), score_occurrences);

    const idx_score = findProp(props, "score").?;
    const idx_manual_sec = findProp(props, "Manual Section").?;
    const idx_manual_val = findProp(props, "manual_value").?;
    const idx_manual_sub = findProp(props, "Manual Sub").?;
    const idx_manual_flag = findProp(props, "manual_sub_flag").?;
    const idx_manual_ref = findProp(props, "manual_ref").?;

    try testing.expect(idx_score < idx_manual_sec);
    try testing.expect(idx_manual_sec < idx_manual_val);
    try testing.expect(idx_manual_val < idx_manual_sub);
    try testing.expect(idx_manual_sub < idx_manual_flag);
    try testing.expect(idx_manual_flag < idx_manual_ref);
    try testing.expectEqualStrings("manual_", props[idx_manual_sec].hintString());
    try testing.expectEqualStrings("manual_sub_", props[idx_manual_sub].hintString());
    try testing.expectEqualStrings("0,50,1", props[idx_manual_val].hintString());
    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_resource_type)), props[idx_manual_ref].hint);
    try testing.expectEqualStrings("Texture2D", props[idx_manual_ref].hintString());
    try testing.expectEqualStrings("Texture2D", props[idx_manual_ref].className());

    const mixed = try AnonMixedNode.create();
    defer mixed.destroy();
    const mixed_obj: *Object = .upcast(mixed);

    mixed_obj.set(.fromComptimeLatin1("manual_value"), .init(i64, 37));
    try testing.expectEqual(@as(i64, 37), mixed.manual_value);

    {
        const r1 = mixed_obj.call(.fromComptimeLatin1("auto_ping"), .{});
        defer r1.deinit();
        try testing.expectEqual(@as(i64, 111), r1.as(i64).?);

        const r2 = mixed_obj.call(.fromComptimeLatin1("manual_extra"), .{});
        defer r2.deinit();
        try testing.expectEqual(@as(i64, 222), r2.as(i64).?);
    }

    // Plain class without godot_exports.
    const plain_cls: StringName = .fromType(PlainAutoNode);
    try testing.expect(ClassDb.classHasMethod(plain_cls, .fromComptimeLatin1("bump"), .{ .no_inheritance = true }));
    try testing.expect(!ClassDb.classHasMethod(plain_cls, .fromComptimeLatin1("_ready"), .{ .no_inheritance = true }));
    try testing.expect(!ClassDb.classHasMethod(plain_cls, .fromComptimeLatin1("create"), .{ .no_inheritance = true }));

    const plain = try PlainAutoNode.create();
    defer plain.destroy();
    const res = Object.upcast(plain).call(.fromComptimeLatin1("bump"), .{@as(i64, 5)});
    defer res.deinit();
    try testing.expectEqual(@as(i64, 5), res.as(i64).?);
}

test "ClassDB retains declarative defaults in their original order and dynamic calls can omit any trailing default arguments" {
    ensureRegistered();
    const probe = try ActionProbe.create();
    defer probe.destroy();
    const object = Object.upcast(probe);
    var methods = ClassDb.classGetMethodList(.fromType(ActionProbe), .{ .no_inheritance = true });
    defer methods.deinit();
    var found: usize = 0;
    for (0..@intCast(methods.size())) |i| {
        const elem = methods.get(@intCast(i));
        defer elem.deinit();
        var method = elem.as(Dictionary) orelse continue;
        defer method.deinit();
        var buf: [64]u8 = undefined;
        if (!std.mem.eql(u8, try dictText(&method, "name", &buf), "quote_price")) continue;
        found += 1;
        const raw = method.get(Variant.wrap(StringName, &.fromComptimeLatin1("default_args")), .{});
        defer raw.deinit();
        var args = raw.as(Array) orelse return error.MissingDefaults;
        defer args.deinit();
        try testing.expectEqual(3, args.size());
        try testing.expectEqual(7, args.indexConst(0).as(i64).?);
        try testing.expect(args.indexConst(1).as(bool).?);
        var text = args.indexConst(2).as(String).?;
        defer text.deinit();
        try testing.expect(text.eqlUtf8("tea"));
    }
    try testing.expectEqual(1, found);
    const name = StringName.fromComptimeLatin1("quote_price");
    for (0..4) |_| {
        const a = object.call(name, .{@as(i64, 4)});
        defer a.deinit();
        try testing.expectEqual(27, a.as(i64).?);
        const b = object.call(name, .{ @as(i64, 4), @as(i64, 9) });
        defer b.deinit();
        try testing.expectEqual(35, b.as(i64).?);
        const c = object.call(name, .{ @as(i64, 4), @as(i64, 9), false });
        defer c.deinit();
        try testing.expectEqual(36, c.as(i64).?);
        var text = try String.fromUtf8("custom");
        defer text.deinit();
        const d = object.call(name, .{ @as(i64, 4), @as(i64, 9), false, text });
        defer d.deinit();
        try testing.expectEqual(-1, d.as(i64).?);
    }
    const result = object.call(.fromComptimeLatin1("measure"), .{});
    defer result.deinit();
    try testing.expectEqual(@as(f64, 0.5), result.as(f64).?);
    const names = object.call(.fromComptimeLatin1("names"), .{});
    defer names.deinit();
    try testing.expect(names.as(bool).?);
}

test "GDScript compiler can fill in default arguments from ClassDB and call buttons directly" {
    ensureRegistered();
    const probe = try ActionProbe.create();
    defer probe.destroy();
    var script = gdzig.adoptRef(gdzig.class.GdScript.init());
    defer script.deinit();
    var source = try String.fromUtf8(
        \\extends Node
        \\func check_export(target: ActionProbe) -> bool:
        \\    if target.quote_price(4) != 27 or target.quote_price(4, 9, false) != 36:
        \\        return false
        \\    if target.measure() != 0.5 or not target.names() or ActionProbe.static_price() != 6:
        \\        return false
        \\    var action: Callable = target.mark_button
        \\    if not action.is_valid():
        \\        return false
        \\    action.call()
        \\    return true
    );
    defer source.deinit();
    script.get().setSourceCode(source);
    try testing.expectEqual(gdzig.global.Error.ok, script.get().reload(.{}));
    const host = Node.init();
    defer host.destroy();
    const script_var = Variant.init(*gdzig.class.GdScript, script.get());
    defer script_var.deinit();
    Object.upcast(host).setScript(script_var);
    const result = host.call(.fromComptimeLatin1("check_export"), .{probe.base});
    defer result.deinit();
    try testing.expect(result.as(bool) orelse false);
    try testing.expectEqual(1, probe.clicks);
}

test "dynamic adapter supplies defaults when the engine does not and rejects missing required, extra, and incorrectly typed arguments" {
    ensureRegistered();
    const probe = try ActionProbe.create();
    defer probe.destroy();
    const Method = gdzig.extension.testing.MethodConfig(ActionProbe);
    const sig = comptime Method.fromName("quote_price", "quote", .{ .defaults = Registry.auto_register.normalizeDefaults(.{ 7, true, "tea" }) });
    const units: Variant = .init(i64, 2);
    defer units.deinit();
    const answer = try sig.call.?(probe, &.{&units});
    defer answer.deinit();
    try testing.expectEqual(13, answer.as(i64).?);
    try testing.expectError(error.TooFewArguments, sig.call.?(probe, &.{}));
    try testing.expectError(error.TooManyArguments, sig.call.?(probe, &.{ &units, &units, &units, &units, &units }));
    try testing.expectError(error.InvalidArgument, sig.call.?(probe, &.{ &units, &units, &units }));
    const price = comptime Method.fromName("static_price", "staticPrice", .{ .defaults = Registry.auto_register.normalizeDefaults(.{3}) });
    const total = try price.call.?(null, &.{});
    defer total.deinit();
    try testing.expectEqual(6, total.as(i64).?);
}

test "inspector buttons are editor-only, reading does not execute them, and clicking affects only the corresponding instance" {
    ensureRegistered();
    var props: [4]ReflectedProp = undefined;
    const count = readPropertyList(ActionProbe, &props);
    const button = props[findProp(props[0..count], "mark_button") orelse return error.NoButton];
    try testing.expectEqual(@as(i64, @backingInt(PropertyHint.property_hint_tool_button)), button.hint);
    try testing.expectEqualStrings("Apply mark,Callable", button.hintString());
    try testing.expectEqual(@as(i64, 4), button.usage);
    const a = try ActionProbe.create();
    defer a.destroy();
    const b = try ActionProbe.create();
    defer b.destroy();
    for ([_]*ActionProbe{ a, b, a }, 0..) |receiver, i| {
        const value = Object.upcast(receiver).get(.fromComptimeLatin1("mark_button"));
        defer value.deinit();
        var click = value.as(Callable) orelse return error.NotCallable;
        defer click.deinit();
        try testing.expect(click.isValid());
        try testing.expectEqual(i, @as(usize, @intCast(a.clicks + b.clicks)));
        const ret = click.call(.{});
        defer ret.deinit();
    }
    try testing.expectEqual(2, a.clicks);
    try testing.expectEqual(1, b.clicks);
}

const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const allocator = gdzig.testing.allocator;
const Registry = gdzig.extension.Registry;
const Hint = Registry.Hint;
const Exports = Registry.Exports;
const ClassDb = gdzig.class.ClassDb;
const Node = gdzig.class.Node;
const Object = gdzig.class.Object;
const RefCounted = gdzig.class.RefCounted;
const Resource = gdzig.class.Resource;
const Texture2d = gdzig.class.Texture2d;
const ImageTexture = gdzig.class.ImageTexture;
const Array = gdzig.builtin.Array;
const Callable = gdzig.builtin.Callable;
const Color = gdzig.builtin.Color;
const Dictionary = gdzig.builtin.Dictionary;
const NodePath = gdzig.builtin.NodePath;
const String = gdzig.builtin.String;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;
const PropertyHint = gdzig.global.PropertyHint;
const PropertyUsageFlags = gdzig.global.PropertyUsageFlags;
