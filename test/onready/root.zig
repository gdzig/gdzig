const ReadyProbe = struct {
    base: *Node,
    child: gdzig.OnReady(Node2d) = .init("Child"),
    absent: gdzig.OnReady(?*Node) = .init("Missing"),
    wrong_type: gdzig.OnReady(?*Node2d) = .init("Plain"),
    seen: ?*Node2d = null,
    calls: usize = 0,

    pub fn create() !*ReadyProbe {
        const self = try allocator.create(ReadyProbe);
        self.* = .{ .base = Node.init() };
        self.base.setInstance(ReadyProbe, self);
        return self;
    }

    pub fn destroy(self: *ReadyProbe) void {
        allocator.destroy(self);
    }

    pub fn _ready(self: *ReadyProbe) void {
        // Record the result inside the user callback, so assigning only after the callback returns cannot make the test pass.
        self.calls += 1;
        self.seen = self.child.value;
    }
};

const PassiveProbe = struct {
    base: *Node,
    child: gdzig.OnReady(?*Node) = .init("Child"),

    pub fn create() !*PassiveProbe {
        const self = try allocator.create(PassiveProbe);
        self.* = .{ .base = Node.init() };
        self.base.setInstance(PassiveProbe, self);
        return self;
    }

    pub fn destroy(self: *PassiveProbe) void {
        allocator.destroy(self);
    }
};

pub fn register(r: *gdzig.extension.Registry) void {
    r.addClass(ReadyProbe, {}, .auto);
    r.addClass(PassiveProbe, {}, .auto);
}

fn attach(parent: *Node, child: *Node, comptime name: [:0]const u8) void {
    child.setName(.fromComptimeLatin1(name));
    parent.addChild(child, .{});
}

test "entering the scene tree binds fields before calling the user _ready" {
    gdzig.testing.loadModule(@This());
    const probe = try ReadyProbe.create();
    defer probe.base.destroy();
    const child = Node2d.init();
    attach(probe.base, .upcast(child), "Child");
    attach(probe.base, Node.init(), "Plain");
    try testing.expect(probe.child.value == null);

    const tree = gdzig.class.downcast(*gdzig.class.SceneTree, gdzig.class.Engine.getMainLoop()) orelse return error.NoSceneTree;
    const root = tree.getRoot() orelse return error.NoRoot;
    root.addChild(probe.base, .{});
    defer root.removeChild(probe.base);
    try testing.expectEqual(@as(usize, 1), probe.calls);
    try testing.expectEqual(child, probe.seen.?);
    try testing.expect(probe.absent.value == null and probe.wrong_type.value == null);

    // Replace the node at the same path when re-entering the tree, to make sure the first cached pointer is not reused.
    root.removeChild(probe.base);
    probe.base.removeChild(.upcast(child));
    defer child.destroy();
    const replacement = Node2d.init();
    attach(probe.base, .upcast(replacement), "Child");
    probe.base.requestReady();
    root.addChild(probe.base, .{});
    try testing.expectEqual(@as(usize, 2), probe.calls);
    try testing.expectEqual(replacement, probe.seen.?);
}

test "a missing or mistyped required node does not call the user callback, and a new notification refreshes it" {
    gdzig.testing.loadModule(@This());
    const probe = try ReadyProbe.create();
    defer probe.base.destroy();
    probe.base.notification(Node.NOTIFICATION_READY, .{});
    try testing.expectEqual(@as(usize, 0), probe.calls);
    const child = Node2d.init();
    attach(probe.base, .upcast(child), "Child");
    probe.base.notification(Node.NOTIFICATION_READY, .{});
    try testing.expectEqual(child, probe.seen.?);
    child.destroy();
    attach(probe.base, Node.init(), "Child");
    probe.base.notification(Node.NOTIFICATION_READY, .{});
    try testing.expect(probe.child.value == null);
    try testing.expectEqual(@as(usize, 1), probe.calls);
}

test "a class that does not implement _ready still resolves optional nodes" {
    gdzig.testing.loadModule(@This());
    const probe = try PassiveProbe.create();
    defer probe.base.destroy();
    const child = Node.init();
    attach(probe.base, child, "Child");
    probe.base.notification(Node.NOTIFICATION_READY, .{});
    try testing.expectEqual(child, probe.child.value.?);
}


const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const allocator = gdzig.testing.allocator;
const Node = gdzig.class.Node;
const Node2d = gdzig.class.Node2d;
