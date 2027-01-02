//! Deferred binding fields for Node. Godot calls _ready while handling NOTIFICATION_READY,
//! and resolving at the virtual-method entry guarantees the user callback sees this result, including when the node re-enters the tree after requestReady.

const Marker = struct {};

/// Use OnReady(Node) or OnReady(*Node) for a required node, and OnReady(?*Node) for an optional node.
/// value is a borrowed pointer and must not be used after the child node is freed. A failed lookup always clears it,
/// and a missing or mistyped required node prevents this user _ready callback.
pub fn OnReady(comptime T: type) type {
    const Ptr = if (gdzig.class.isClass(T)) *T else gdzig.class.ClassPtrOf(T);
    const optional = @typeInfo(T) == .optional;
    comptime gdzig.class.assertIsA(Node, std.meta.Child(Ptr));
    return struct {
        pub const gdzig_onready = Marker;
        path: []const u8,
        value: ?Ptr = null,

        /// The path is relative to the current node and uses a compile-time string so its lifetime is guaranteed.
        pub fn init(comptime path: []const u8) @This() {
            return .{ .path = path };
        }

        fn resolve(self: *@This(), owner: *Node) bool {
            self.value = null;
            var text = gdzig.builtin.String.fromUtf8(self.path) catch return optional;
            defer text.deinit();
            var path = gdzig.builtin.NodePath.fromString(text);
            defer path.deinit();
            self.value = gdzig.class.downcast(Ptr, owner.getNodeOrNull(path));
            return self.value != null or optional;
        }
    };
}

fn isField(comptime F: type) bool {
    return @typeInfo(F) == .@"struct" and @hasDecl(F, "gdzig_onready") and F.gdzig_onready == Marker;
}

/// Add the virtual method only for classes that actually declare bindings, so ordinary classes pay no runtime cost.
pub fn hasFields(comptime T: type) bool {
    for (gdzig.class.selfAndAncestorsOf(T)) |Owner| {
        if (@typeInfo(Owner) != .@"struct") break;
        for (@typeInfo(Owner).@"struct".field_types) |F| {
            if (isField(F)) {
                gdzig.class.assertIsA(Node, T);
                return true;
            }
        }
    }
    return false;
}

/// Visit embedded extension base classes level by level. Even if a required field fails, refresh the remaining fields,
/// so pointers that became invalid the last time the node entered the scene tree are not kept.
pub fn resolve(comptime T: type, instance: *T) bool {
    const node: *Node = .upcast(instance);
    var ok = true;
    inline for (comptime gdzig.class.selfAndAncestorsOf(T)) |Owner| {
        if (@typeInfo(Owner) != .@"struct") break;
        const info = @typeInfo(Owner).@"struct";
        inline for (info.field_names, info.field_types) |name, F| {
            if (comptime isField(F)) {
                const field = &@field(gdzig.class.upcast(*Owner, instance), name);
                if (!field.resolve(node)) {
                    std.log.warn("{s}.{s} could not bind node {s}", .{ @typeName(Owner), name, field.path });
                    ok = false;
                }
            }
        }
    }
    return ok;
}


const std = @import("std");

const gdzig = @import("gdzig");
const Node = gdzig.class.Node;
