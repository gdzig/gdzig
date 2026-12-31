pub fn register(r: *gdzig.extension.Registry) void {
    const class = r.createClass(PropertyNode, {}, .auto);

    // Field-based property with auto-detected getter/setter
    class.addProperty("field_value", .auto);

    // Read-only property (getter only, no setter)
    class.addProperty("read_only", .{ .setter = .none });

    // Property with explicit getter/setter methods
    const get_custom = class.createMethod("get_custom", .auto);
    const set_custom = class.createMethod("set_custom", .auto);
    class.addProperty("custom", .{
        .getter = .{ .method = get_custom },
        .setter = .{ .method = set_custom },
    });

    // Property groups
    const stats = class.createGroup("Stats");
    stats.addProperty("health", .auto);
    stats.addProperty("mana", .auto);

    // Property subgroups
    const combat = stats.createSubgroup("Combat");
    combat.addProperty("armor", .auto);
    combat.addProperty("damage", .auto);

    // Indexed properties - shared getter/setter with index parameter (requires Godot 4.2+)
    if (gdzig.api_version.gte(.@"4.2")) {
        const get_slot = class.createMethod("get_inventory_slot", .auto);
        const set_slot = class.createMethod("set_inventory_slot", .auto);
        class.addProperty("slot_0", .{ .getter = .{ .method = get_slot }, .setter = .{ .method = set_slot }, .index = 0 });
        class.addProperty("slot_1", .{ .getter = .{ .method = get_slot }, .setter = .{ .method = set_slot }, .index = 1 });
        class.addProperty("slot_2", .{ .getter = .{ .method = get_slot }, .setter = .{ .method = set_slot }, .index = 2 });
    }

    const validated = r.createClass(ValidatedNode, {}, .auto);
    validated.addProperty("accepted", .auto);
    validated.addProperty("rejected", .auto);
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

const PropertyNode = struct {
    base: *Object,

    // Field-based property
    field_value: i64 = 42,

    // Read-only property
    read_only: i64 = 999,

    // Custom getter/setter backing storage
    custom_backing: i64 = 0,

    // Grouped properties
    health: i64 = 100,
    mana: i64 = 50,

    // Subgrouped properties
    armor: i64 = 10,
    damage: i64 = 25,

    // Indexed property backing storage
    inventory: [3]i64 = .{ 100, 200, 300 },

    pub fn create() !*PropertyNode {
        const self = try allocator.create(PropertyNode);
        self.* = .{ .base = Object.init() };
        self.base.setInstance(PropertyNode, self);
        return self;
    }

    pub fn destroy(self: *PropertyNode) void {
        self.base.destroy();
        allocator.destroy(self);
    }

    // Custom property getter/setter
    pub fn getCustom(self: *const PropertyNode) i64 {
        return self.custom_backing;
    }

    pub fn setCustom(self: *PropertyNode, value: i64) void {
        self.custom_backing = value;
    }

    // Indexed property getter/setter
    pub fn getInventorySlot(self: *const PropertyNode, index: i64) i64 {
        if (index >= 0 and index < 3) {
            return self.inventory[@intCast(index)];
        }
        return 0;
    }

    pub fn setInventorySlot(self: *PropertyNode, index: i64, value: i64) void {
        if (index >= 0 and index < 3) {
            self.inventory[@intCast(index)] = value;
        }
    }
};

const ValidatedNode = struct {
    base: *Object,

    accepted: i64 = 1,
    rejected: i64 = 2,

    /// Godot reads the hint string after the hook returns, so the instance owns it.
    hint_string: String,
    /// Records that the hook edited `rejected` before it returned false.
    rejected_edited: bool = false,

    pub fn create() !*ValidatedNode {
        const self = try allocator.create(ValidatedNode);
        self.* = .{
            .base = Object.init(),
            .hint_string = .fromLatin1("0,10,1"),
        };
        self.base.setInstance(ValidatedNode, self);
        return self;
    }

    pub fn destroy(self: *ValidatedNode) void {
        self.hint_string.deinit();
        self.base.destroy();
        allocator.destroy(self);
    }

    pub fn _validateProperty(self: *ValidatedNode, property: *PropertyInfo) bool {
        const is_accepted = property.name.eql(.fromComptimeLatin1("accepted"));
        const is_rejected = property.name.eql(.fromComptimeLatin1("rejected"));
        if (!is_accepted and !is_rejected) return false;

        property.hint = .property_hint_range;
        property.hint_string = &self.hint_string;
        property.usage.property_usage_editor = false;

        if (is_rejected) self.rejected_edited = true;
        return is_accepted;
    }
};

/// Checks the hint, hint string and usage that Godot lists for the property `name`.
fn expectListedProperty(
    obj: *Object,
    comptime name: [:0]const u8,
    hint: PropertyHint,
    comptime hint_string: [:0]const u8,
    usage: PropertyUsageFlags,
) !void {
    var list = obj.getPropertyList();
    defer list.deinit();

    var index: i64 = 0;
    while (index < list.size()) : (index += 1) {
        const entry = list.get(index);
        defer entry.deinit();
        var property = entry.as(Dictionary).?;
        defer property.deinit();

        var listed_name = getField(String, &property, "name");
        defer listed_name.deinit();
        var expected_name: String = .fromLatin1(name);
        defer expected_name.deinit();
        if (!listed_name.eql(expected_name)) continue;

        var listed_hint_string = getField(String, &property, "hint_string");
        defer listed_hint_string.deinit();
        var expected_hint_string: String = .fromLatin1(hint_string);
        defer expected_hint_string.deinit();

        const listed_usage: u32 = @intCast(getField(i64, &property, "usage"));
        try testing.expectEqual(@as(i64, @backingInt(hint)), getField(i64, &property, "hint"));
        try testing.expect(listed_hint_string.eql(expected_hint_string));
        try testing.expectEqual(@as(u32, @bitCast(usage)), listed_usage);
        return;
    }

    return error.PropertyNotListed;
}

fn getField(comptime T: type, property: *const Dictionary, comptime key: [:0]const u8) T {
    var key_string: String = .fromLatin1(key);
    defer key_string.deinit();
    const key_variant: Variant = .init(String, key_string);
    defer key_variant.deinit();

    const value = property.get(key_variant, .{});
    defer value.deinit();
    return value.as(T).?;
}

test "field-based property" {
    ensureRegistered();

    const node = try PropertyNode.create();
    defer node.destroy();

    const obj = Object.upcast(node);

    var result = obj.get(.fromComptimeLatin1("field_value"));
    try testing.expectEqual(@as(i64, 42), result.as(i64).?);

    obj.set(.fromComptimeLatin1("field_value"), .init(i64, 100));
    result = obj.get(.fromComptimeLatin1("field_value"));
    try testing.expectEqual(@as(i64, 100), result.as(i64).?);
}

test "read-only property" {
    ensureRegistered();

    const node = try PropertyNode.create();
    defer node.destroy();

    const obj = Object.upcast(node);

    const result = obj.get(.fromComptimeLatin1("read_only"));
    try testing.expectEqual(@as(i64, 999), result.as(i64).?);
}

test "explicit getter/setter property" {
    ensureRegistered();

    const node = try PropertyNode.create();
    defer node.destroy();

    const obj = Object.upcast(node);

    var result = obj.get(.fromComptimeLatin1("custom"));
    try testing.expectEqual(@as(i64, 0), result.as(i64).?);

    obj.set(.fromComptimeLatin1("custom"), .init(i64, 555));
    result = obj.get(.fromComptimeLatin1("custom"));
    try testing.expectEqual(@as(i64, 555), result.as(i64).?);
}

test "grouped properties" {
    ensureRegistered();

    const node = try PropertyNode.create();
    defer node.destroy();

    const obj = Object.upcast(node);

    var result = obj.get(.fromComptimeLatin1("health"));
    try testing.expectEqual(@as(i64, 100), result.as(i64).?);

    result = obj.get(.fromComptimeLatin1("mana"));
    try testing.expectEqual(@as(i64, 50), result.as(i64).?);
}

test "subgrouped properties" {
    ensureRegistered();

    const node = try PropertyNode.create();
    defer node.destroy();

    const obj = Object.upcast(node);

    var result = obj.get(.fromComptimeLatin1("armor"));
    try testing.expectEqual(@as(i64, 10), result.as(i64).?);

    result = obj.get(.fromComptimeLatin1("damage"));
    try testing.expectEqual(@as(i64, 25), result.as(i64).?);
}

test "indexed properties" {
    ensureRegistered();

    // Indexed properties require Godot 4.2+
    if (!gdzig.api_version.gte(.@"4.2")) return error.SkipZigTest;

    const node = try PropertyNode.create();
    defer node.destroy();

    const obj = Object.upcast(node);

    // Check initial values
    var result = obj.get(.fromComptimeLatin1("slot_0"));
    try testing.expectEqual(@as(i64, 100), result.as(i64).?);

    result = obj.get(.fromComptimeLatin1("slot_1"));
    try testing.expectEqual(@as(i64, 200), result.as(i64).?);

    result = obj.get(.fromComptimeLatin1("slot_2"));
    try testing.expectEqual(@as(i64, 300), result.as(i64).?);

    // Modify via indexed property
    obj.set(.fromComptimeLatin1("slot_1"), .init(i64, 999));
    result = obj.get(.fromComptimeLatin1("slot_1"));
    try testing.expectEqual(@as(i64, 999), result.as(i64).?);

    // Verify other slots unchanged
    result = obj.get(.fromComptimeLatin1("slot_0"));
    try testing.expectEqual(@as(i64, 100), result.as(i64).?);

    result = obj.get(.fromComptimeLatin1("slot_2"));
    try testing.expectEqual(@as(i64, 300), result.as(i64).?);
}

test "validate property hook" {
    ensureRegistered();

    // The validate property hook requires Godot 4.2+
    if (!gdzig.api_version.gte(.@"4.2")) return error.SkipZigTest;

    const node = try ValidatedNode.create();
    defer node.destroy();

    const obj = Object.upcast(node);

    // Returning true applies the edits
    try expectListedProperty(obj, "accepted", .property_hint_range, "0,10,1", .{ .property_usage_editor = false });

    // Returning false drops them
    node.rejected_edited = false;
    try expectListedProperty(obj, "rejected", .property_hint_none, "", .property_usage_default);
    try testing.expect(node.rejected_edited);
}

const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const allocator = gdzig.testing.allocator;
const Object = gdzig.class.Object;
const PropertyInfo = gdzig.class.ClassDb.PropertyInfo;
const Dictionary = gdzig.builtin.Dictionary;
const String = gdzig.builtin.String;
const Variant = gdzig.builtin.Variant;
const PropertyHint = gdzig.global.PropertyHint;
const PropertyUsageFlags = gdzig.global.PropertyUsageFlags;
