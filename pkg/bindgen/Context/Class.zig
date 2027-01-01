const Class = @This();

/// Markdown formatted docblock
doc: ?[]const u8 = null,

module: []const u8 = "",

/// The normalized name of the type
name: []const u8 = "_",
/// The name of the type used in `extension_api.json`
name_api: []const u8 = "_",

/// The normalize name of the base type
base: ?[]const u8 = null,
/// The name of the base type used in `extension_api.json`
base_api: ?[]const u8 = null,

/// Is THIS class a singleton
is_singleton: bool = false,
/// Is THIS or any PARENT class a singleton
has_singleton: bool = false,
/// Can this type be instantiated directly with no arguments
is_instantiable: bool = false,
/// Is this a reference counted type
is_refcounted: bool = false,

/// Constants exported by this class
constants: StringArrayHashMap(Constant) = .empty,
/// Enums exported by this class
enums: StringArrayHashMap(Enum) = .empty,
/// Flags exported by this class
flags: StringArrayHashMap(Flag) = .empty,
/// Methods exported by this class
functions: StringArrayHashMap(Function) = .empty,
/// Properties exported by this class
properties: StringArrayHashMap(Property) = .empty,
/// Signals exported by this class
signals: StringArrayHashMap(Signal) = .empty,
/// Own declarations come first. Trailing signals borrow the base class parameter list and docs, and live with the same Context.
inherited_signals: usize = 0,

/// Imports required by this class
imports: Imports = .empty,
/// Owned declaration names from this class and its flattened parent mixins.
mixin_names: StringArrayHashMap(void) = .empty,

pub fn fromApi(allocator: Allocator, api: GodotApi.Class, ctx: *const Context) !Class {
    var self: Class = .{};

    // Documentation
    const description = if (ctx.config.documentation == .brief)
        api.brief_description orelse api.description
    else
        api.description orelse api.brief_description;
    self.doc = if (description) |desc| try docs.convertDocsToMarkdown(allocator, desc, ctx, .{
        .current_class = api.name,
        .verbosity = ctx.config.verbosity,
    }) else null;

    // Name
    self.name = try casez.allocConvert(allocator, gdzig_case.type, api.name);
    self.name_api = api.name;
    self.imports.skip = try allocator.dupe(u8, api.name);

    self.module = try casez.allocConvert(allocator, gdzig_case.file, self.name);

    // Base
    self.base = if (api.inherits) |inherits|
        try casez.allocConvert(allocator, gdzig_case.type, inherits)
    else
        null;
    self.base_api = api.inherits;

    // Meta
    self.is_singleton = ctx.isSingleton(api.name);
    self.has_singleton = self.getNearestSingleton(ctx) != null;
    self.is_instantiable = !self.has_singleton and api.is_instantiable;
    self.is_refcounted = api.is_refcounted;

    // Constants
    for (api.constants orelse &.{}) |constant| {
        try self.constants.put(allocator, constant.name, try Constant.fromClass(allocator, constant, ctx));
    }

    // Enums
    for (api.enums orelse &.{}) |@"enum"| {
        if (@"enum".is_bitfield) {
            try self.flags.put(allocator, @"enum".name, try Flag.fromGlobalEnum(allocator, self.name_api, @"enum", ctx));
        } else {
            try self.enums.put(allocator, @"enum".name, try Enum.fromClass(allocator, self.name_api, @"enum", ctx));
        }
    }

    // Methods
    for (api.methods orelse &.{}) |method| {
        // Skip 'destroy' on RefCounted classes - provided by mixin instead
        if (self.is_refcounted and std.mem.eql(u8, method.name, "destroy")) continue;

        var function = try Function.fromClass(allocator, self.name_api, self.has_singleton, method, ctx);

        // Rename signal methods - mixin provides idiomatic wrappers
        if (std.mem.eql(u8, function.name_api, "connect")) {
            function.name = "connectRaw";
        } else if (std.mem.eql(u8, function.name_api, "disconnect")) {
            function.name = "disconnectRaw";
        } else if (std.mem.eql(u8, function.name_api, "emit_signal")) {
            function.name = "emitRaw";
        }

        try self.functions.put(allocator, function.name_api, function);
    }

    // Inherited methods
    if (self.getBasePtr(ctx)) |base| {
        try self.recordMixinNames(allocator, base.mixin_names.keys());
        // Copy the parent class functions
        for (base.functions.values()) |*function| {
            // A method redeclared by a derived class has its own receiver and binding hash, and should take precedence over an inherited entry.
            if (self.functions.contains(function.name_api)) continue;
            var inherited: Function = function.*;

            // Update the self type to this class
            inherited.self = switch (inherited.self) {
                .static => .static,
                .singleton => .singleton,
                .constant => .{ .constant = self.name },
                .mutable => .{ .mutable = self.name },
                .value => .{ .value = self.name },
            };

            // Convert the function to a singleton function if we are a singleton and the parent is not
            if (self.is_singleton and inherited.self != .static and inherited.self != .singleton) {
                inherited.self = .singleton;
            }

            // Rename signal methods - mixin provides idiomatic wrappers
            if (std.mem.eql(u8, inherited.name_api, "connect")) {
                inherited.name = "connectRaw";
            } else if (std.mem.eql(u8, inherited.name_api, "disconnect")) {
                inherited.name = "disconnectRaw";
            } else if (std.mem.eql(u8, inherited.name_api, "emit_signal")) {
                inherited.name = "emitRaw";
            }

            try self.functions.put(allocator, inherited.name_api, inherited);
        }
    }

    // Properties
    for (api.properties orelse &.{}) |property| {
        try self.properties.put(allocator, property.name, try Property.fromClass(allocator, self.name, property, self.is_singleton, ctx));
    }

    // Base classes are built before derived classes. Parse only signals declared by this class, and inherited entries reuse already converted parameters and docs.
    for (api.signals orelse &.{}) |signal| {
        try self.signals.put(allocator, signal.name, try Signal.fromClass(allocator, api.name, signal, ctx));
    }
    if (self.getBasePtr(ctx)) |base| {
        for (base.signals.values()) |sig| {
            if (self.signals.contains(sig.name_api)) continue;
            try self.signals.put(allocator, sig.name_api, sig);
            self.inherited_signals += 1;
        }
    }

    try self.loadMixinIfExists(allocator, ctx.config.io, ctx.config.input);
    return self;
}

pub fn loadMixinIfExists(self: *Class, allocator: Allocator, io: std.Io, input: std.Io.Dir) !void {
    const path = try std.fmt.allocPrint(allocator, "class/{s}.mixin.zig", .{self.name});
    defer allocator.free(path);
    var mixin: Mixin = (try Mixin.load(allocator, io, input, path)) orelse return;
    defer mixin.deinit(allocator);
    try self.recordMixinNames(allocator, mixin.names.items);
    self.applyMixin(&mixin);
}

/// Class overrides only suppress emission. Keep API signatures, imports,
/// hashes and inherited skip state intact for descendants and other consumers.
pub fn applyMixin(self: *Class, mixin: *const Mixin) void {
    for (mixin.declarations.items) |declaration| {
        for (self.functions.values()) |*function| {
            if (std.mem.eql(u8, function.name, declaration.name)) {
                function.skip = true;
                function.mixin_override = true;
            }
        }
    }
}

fn recordMixinNames(self: *Class, allocator: Allocator, names: []const []const u8) !void {
    for (names) |name| {
        if (self.mixin_names.contains(name)) continue;
        const owned = try allocator.dupe(u8, name);
        errdefer allocator.free(owned);
        try self.mixin_names.put(allocator, owned, {});
    }
}

pub fn deinit(self: *Class, allocator: Allocator) void {
    if (self.doc) |doc| allocator.free(doc);
    allocator.free(self.module);
    allocator.free(self.name);
    if (self.base) |base| allocator.free(base);

    for (self.constants.values()) |*constant| {
        constant.deinit(allocator);
    }
    self.constants.deinit(allocator);

    for (self.enums.values()) |*@"enum"| {
        @"enum".deinit(allocator);
    }
    self.enums.deinit(allocator);

    for (self.flags.values()) |*flag| {
        flag.deinit(allocator);
    }
    self.flags.deinit(allocator);

    for (self.functions.values()) |*function| {
        function.deinit(allocator);
    }
    self.functions.deinit(allocator);

    for (self.properties.values()) |*property| {
        property.deinit(allocator);
    }
    self.properties.deinit(allocator);

    for (self.signals.values()[0 .. self.signals.count() - self.inherited_signals]) |*signal| {
        signal.deinit(allocator);
    }
    self.signals.deinit(allocator);

    self.imports.deinit(allocator);
    for (self.mixin_names.keys()) |name| allocator.free(name);
    self.mixin_names.deinit(allocator);

    self.* = .{};
}

pub fn getBasePtr(self: *const Class, ctx: *const Context) ?*Class {
    return if (self.base_api) |base_api| ctx.classes.getPtr(base_api) else null;
}

pub fn getNearestSingleton(self: *const Class, ctx: *const Context) ?*const Class {
    if (self.is_singleton) return self;
    if (self.getBasePtr(ctx)) |base| {
        return base.getNearestSingleton(ctx);
    }
    return null;
}

/// Returns true if the given name collides with a signal, enum, or flag defined in this class.
/// Used to determine if an imported type needs a namespace prefix.
pub fn hasCollision(self: *const Class, name: []const u8) bool {
    // Check signal struct names
    for (self.signals.values()) |signal| {
        if (std.mem.eql(u8, signal.struct_name, name)) return true;
    }
    // Check enum names
    for (self.enums.values()) |@"enum"| {
        if (std.mem.eql(u8, @"enum".name, name)) return true;
    }
    // Check flag names
    for (self.flags.values()) |flag| {
        if (std.mem.eql(u8, flag.name, name)) return true;
    }
    return false;
}

const std = @import("std");
const Allocator = std.mem.Allocator;
const StringArrayHashMap = std.array_hash_map.String;

const casez = @import("casez");

const common = @import("common");
const gdzig_case = common.gdzig_case;
const GodotApi = @import("common").GodotApi;

const Context = @import("../Context.zig");
const Constant = Context.Constant;
const Enum = Context.Enum;
const Flag = Context.Flag;
const Function = Context.Function;
const Imports = Context.Imports;
const Property = Context.Property;
const Signal = Context.Signal;

const docs = @import("docs.zig");

const Mixin = @import("../Mixin.zig");
