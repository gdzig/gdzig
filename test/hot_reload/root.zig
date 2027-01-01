//! Godot 4.8 integration tests for hot reload state preservation, reload crash
//! fix (#302), and teardown class-metadata lifetime / reverse-order
//! unregistration (#257).

pub fn register(r: *gdzig.extension.Registry) void {
    const reloadable = r.createClass(ReloadableNode, allocator, .auto);
    reloadable.addProperty("health", .auto);
    reloadable.addProperty("speed", .auto);

    _ = r.createClass(FallbackNode, {}, .auto);
    _ = r.createClass(BaseReloadNode, allocator, .auto);
    _ = r.createClass(DerivedReloadNode, allocator, .auto);

    const sig_cls = r.createClass(SignalReloadNode, allocator, .auto);
    sig_cls.addSignal(PingSignal);
    sig_cls.addMethod("on_ping", .auto);
    sig_cls.addMethod("on_bound_ping", .auto);
    sig_cls.addMethod("on_no_arg", .auto);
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

const Mode = enum(i32) {
    idle = 0,
    running = 2,
    paused = -1,
};

const Flags = packed struct(u32) {
    visible: bool = false,
    collidable: bool = false,
    _pad: u30 = 0,
};

const Stats = struct {
    stamina: i32 = 100,
    multiplier: f32 = 1.0,
};

const ReloadableNode = struct {
    base: *Node,
    allocator: Allocator,
    health: i64 = 100,
    speed: f64 = 2.5,
    active: bool = false,
    mode: Mode = .idle,
    flags: Flags = .{},
    stats: Stats = .{},
    checkpoint: ?i64 = 1,
    label: String = .empty,
    pos: Vector3 = .zero,
    items: gdzig.Owned(Array) = .empty,
    derived_tag: i64 = 0,
    reloaded_notifications: usize = 0,

    pub fn create(alloc: *Allocator) !*ReloadableNode {
        const self = try alloc.create(ReloadableNode);
        self.* = .{
            .base = Node.init(),
            .allocator = alloc.*,
        };
        self.base.setInstance(ReloadableNode, self);
        return self;
    }

    pub fn destroy(self: *ReloadableNode, alloc: *Allocator) void {
        self.label.deinit();
        self.items.deinit();
        self.base.destroy();
        alloc.destroy(self);
    }

    pub fn _notification(self: *ReloadableNode, what: i32, _: bool) void {
        if (what == Object.NOTIFICATION_EXTENSION_RELOADED) {
            self.reloaded_notifications += 1;
        }
    }

    pub fn hotReloadSave(self: *const ReloadableNode, store: anytype) !void {
        try store.putInt("custom.derived_tag", self.derived_tag);
    }

    pub fn hotReloadRestore(self: *ReloadableNode, store: anytype) !void {
        if (store.getInt("custom.derived_tag")) |v| self.derived_tag = v;
    }
};

const PingSignal = struct {
    amount: i64,
};

const SignalReloadNode = struct {
    base: *Node,
    allocator: Allocator,
    received_sum: i64 = 0,
    bound_sum: i64 = 0,
    no_arg_hits: usize = 0,
    saved_cb: Callable = std.mem.zeroes(Callable),
    owned_cb: gdzig.Owned(Callable) = .empty,
    unbound_cb: Callable = std.mem.zeroes(Callable),

    pub fn create(alloc: *Allocator) !*SignalReloadNode {
        const self = try alloc.create(SignalReloadNode);
        self.* = .{
            .base = Node.init(),
            .allocator = alloc.*,
            .saved_cb = Callable.init(),
            .unbound_cb = Callable.init(),
        };
        self.base.setInstance(SignalReloadNode, self);
        return self;
    }

    pub fn destroy(self: *SignalReloadNode, alloc: *Allocator) void {
        self.saved_cb.deinit();
        self.owned_cb.deinit();
        self.unbound_cb.deinit();
        self.base.destroy();
        alloc.destroy(self);
    }

    pub fn onPing(self: *SignalReloadNode, amount: i64) void {
        self.received_sum += amount;
    }

    pub fn onBoundPing(self: *SignalReloadNode, amount: i64, bonus: i64) void {
        self.bound_sum += amount + bonus;
    }

    pub fn onNoArg(self: *SignalReloadNode) void {
        self.no_arg_hits += 1;
    }
};

const FallbackNode = struct {
    base: *Node,
    counter: i64,

    pub fn create() !*FallbackNode {
        const self = try allocator.create(FallbackNode);
        self.* = .{
            .base = Node.init(),
            .counter = 1,
        };
        self.base.setInstance(FallbackNode, self);
        return self;
    }

    pub fn destroy(self: *FallbackNode) void {
        self.base.destroy();
        allocator.destroy(self);
    }
};

const BaseReloadNode = struct {
    base: *Node,
    allocator: Allocator,
    base_value: i64 = 10,

    pub fn create(alloc: *Allocator) !*BaseReloadNode {
        const self = try alloc.create(BaseReloadNode);
        self.* = .{
            .base = Node.init(),
            .allocator = alloc.*,
        };
        self.base.setInstance(BaseReloadNode, self);
        return self;
    }

    pub fn destroy(self: *BaseReloadNode, alloc: *Allocator) void {
        self.base.destroy();
        alloc.destroy(self);
    }
};

const DerivedReloadNode = struct {
    base: BaseReloadNode,
    derived_value: i64 = 20,

    pub fn create(alloc: *Allocator) !*DerivedReloadNode {
        const self = try alloc.create(DerivedReloadNode);
        self.* = .{
            .base = .{
                .base = Node.init(),
                .allocator = alloc.*,
            },
        };
        self.base.base.setInstance(DerivedReloadNode, self);
        return self;
    }

    pub fn destroy(self: *DerivedReloadNode, alloc: *Allocator) void {
        self.base.base.destroy();
        alloc.destroy(self);
    }
};

var late_destroy_count: usize = 0;

const LateTeardownNode = struct {
    base: *Node,
    allocator: Allocator,
    marker: i64 = 777,

    pub fn create(alloc: *Allocator) !*LateTeardownNode {
        const self = try alloc.create(LateTeardownNode);
        self.* = .{
            .base = Node.init(),
            .allocator = alloc.*,
        };
        self.base.setInstance(LateTeardownNode, self);
        return self;
    }

    pub fn destroy(self: *LateTeardownNode, alloc: *Allocator) void {
        late_destroy_count += 1;
        self.base.destroy();
        alloc.destroy(self);
    }
};

const TeardownParent = struct {
    base: *Node,

    pub fn create() !*TeardownParent {
        const self = try allocator.create(TeardownParent);
        self.* = .{ .base = Node.init() };
        self.base.setInstance(TeardownParent, self);
        return self;
    }

    pub fn destroy(self: *TeardownParent) void {
        allocator.destroy(self);
    }
};

const TeardownChild = struct {
    base: TeardownParent,

    pub fn create() !*TeardownChild {
        const self = try allocator.create(TeardownChild);
        self.* = .{ .base = .{ .base = Node.init() } };
        self.base.base.setInstance(TeardownChild, self);
        return self;
    }

    pub fn destroy(self: *TeardownChild) void {
        allocator.destroy(self);
    }
};

test "default direct recreate preserves scalars, builtins, Owned(Array), and custom hooks across consecutive reloads (#302)" {
    ensureRegistered();

    var alloc_copy = allocator;
    const node = try ReloadableNode.create(&alloc_copy);
    const original_obj: *Object = .upcast(node);

    const res = Resource.init();
    try testing.expectEqual(@as(i32, 1), res.getReferenceCount());

    node.health = 42;
    node.speed = 9.75;
    node.active = true;
    node.mode = .running;
    node.flags = .{ .visible = true, .collidable = true };
    node.stats = .{ .stamina = 35, .multiplier = 2.5 };
    node.checkpoint = null;
    node.label = .fromLatin1("reloaded_hero");
    node.pos = .initXYZ(1.0, 2.0, 3.0);
    node.derived_tag = 8888;
    {
        var arr: Array = .init();
        const boxed: Variant = .init(*Resource, res);
        arr.append(boxed);
        boxed.deinit();
        node.items = .from(arr);
    }
    try testing.expectEqual(@as(i32, 2), res.getReferenceCount());
    try testing.expectEqual(@as(?usize, 1), gdzig.extension.testing.activeMetadataLiveInstances(ReloadableNode));

    // Attach to real SceneTree before reloading.
    const tree = gdzig.class.downcast(*gdzig.class.SceneTree, gdzig.class.Engine.getMainLoop()) orelse return error.NoSceneTree;
    const root = tree.getRoot() orelse return error.NoRoot;
    root.addChild(node.base, .{});

    // Reload #1
    const first_reload = try gdzig.extension.testing.simulateHotReload(ReloadableNode, node);
    try testing.expectEqual(original_obj, Object.upcast(first_reload));
    try testing.expectEqual(@as(?*ReloadableNode, first_reload), original_obj.asInstance(ReloadableNode));
    try testing.expectEqual(@as(?*ReloadableNode, first_reload), gdzig.class.downcast(*ReloadableNode, original_obj));
    try testing.expect(!original_obj.hasMeta(.fromComptimeLatin1(gdzig.extension.hot_reload.state_meta_key)));
    try testing.expectEqual(@as(usize, 1), first_reload.reloaded_notifications);
    try testing.expectEqual(@as(i64, 42), first_reload.health);
    try testing.expectEqual(@as(f64, 9.75), first_reload.speed);
    try testing.expectEqual(true, first_reload.active);
    try testing.expectEqual(Mode.running, first_reload.mode);
    try testing.expect(first_reload.flags.visible and first_reload.flags.collidable);
    try testing.expectEqual(@as(i32, 35), first_reload.stats.stamina);
    try testing.expectEqual(@as(f32, 2.5), first_reload.stats.multiplier);
    try testing.expectEqual(@as(?i64, null), first_reload.checkpoint);
    try testing.expectEqual(@as(f32, 1.0), first_reload.pos.x);
    try testing.expectEqual(@as(f32, 2.0), first_reload.pos.y);
    try testing.expectEqual(@as(f32, 3.0), first_reload.pos.z);
    try testing.expectEqual(@as(i64, 8888), first_reload.derived_tag);
    try testing.expectEqual(@as(i64, 1), first_reload.items.get().size());
    try testing.expectEqual(@as(i32, 2), res.getReferenceCount());

    var text_buf: [32]u8 = undefined;
    try testing.expectEqualStrings("reloaded_hero", first_reload.label.toLatin1Buf(&text_buf));

    // Reload #2 verifies no stuck DestroyGuard or dangling binding across multiple reloads.
    first_reload.health = 77;
    first_reload.checkpoint = 5;
    const second_reload = try gdzig.extension.testing.simulateHotReload(ReloadableNode, first_reload);
    try testing.expectEqual(original_obj, Object.upcast(second_reload));
    try testing.expectEqual(@as(i64, 77), second_reload.health);
    try testing.expectEqual(@as(?i64, 5), second_reload.checkpoint);
    try testing.expectEqual(@as(i64, 8888), second_reload.derived_tag);
    try testing.expectEqual(@as(?usize, 1), gdzig.extension.testing.activeMetadataLiveInstances(ReloadableNode));

    root.removeChild(second_reload.base);
    second_reload.destroy(&alloc_copy);

    try testing.expectEqual(@as(?usize, 0), gdzig.extension.testing.activeMetadataLiveInstances(ReloadableNode));
    try testing.expectEqual(@as(i32, 1), res.getReferenceCount());
    try testing.expect(res.unreference());
    res.destroy();
}

test "default create_and_rebind recreate preserves state for void-userdata classes" {
    ensureRegistered();

    const node = try FallbackNode.create();
    const original_obj: *Object = .upcast(node);
    node.counter = 4242;

    const reloaded = try gdzig.extension.testing.simulateHotReload(FallbackNode, node);
    try testing.expectEqual(original_obj, Object.upcast(reloaded));
    try testing.expectEqual(@as(?*FallbackNode, reloaded), original_obj.asInstance(FallbackNode));
    try testing.expectEqual(@as(i64, 4242), reloaded.counter);

    reloaded.destroy();
    try testing.expectEqual(@as(?usize, 0), gdzig.extension.testing.activeMetadataLiveInstances(FallbackNode));
}

test "derived extension class preserves both embedded base and derived fields on hot reload" {
    ensureRegistered();

    var alloc_copy = allocator;
    const derived = try DerivedReloadNode.create(&alloc_copy);
    const original_obj: *Object = .upcast(derived);
    derived.base.base_value = 314;
    derived.derived_value = 271;

    const reloaded = try gdzig.extension.testing.simulateHotReload(DerivedReloadNode, derived);
    try testing.expectEqual(original_obj, Object.upcast(reloaded));
    try testing.expectEqual(@as(?*DerivedReloadNode, reloaded), original_obj.asInstance(DerivedReloadNode));
    try testing.expectEqual(@as(?*DerivedReloadNode, reloaded), gdzig.class.downcast(*DerivedReloadNode, original_obj));
    try testing.expectEqual(@as(i64, 314), reloaded.base.base_value);
    try testing.expectEqual(@as(i64, 271), reloaded.derived_value);

    reloaded.destroy(&alloc_copy);
    try testing.expectEqual(@as(?usize, 0), gdzig.extension.testing.activeMetadataLiveInstances(DerivedReloadNode));
}

test "Registry.exit automatically unregisters inheritors before parents (#257)" {
    var local_reg: gdzig.extension.Registry = .init(allocator);
    defer local_reg.deinit();

    // Register parent and child; exit must unregister child before parent cleanly.
    local_reg.addClass(TeardownParent, {}, .auto);
    local_reg.addClass(TeardownChild, {}, .auto);
    local_reg.enter(.scene);

    try testing.expect(ClassDb.classExists(.fromType(TeardownParent)));
    try testing.expect(ClassDb.classExists(.fromType(TeardownChild)));

    local_reg.exit(.scene);

    try testing.expect(!ClassDb.classExists(.fromType(TeardownChild)));
    try testing.expect(!ClassDb.classExists(.fromType(TeardownParent)));
}

test "ClassMetadata survives Registry.exit and Registry.deinit for late-teardown instances (#257)" {
    late_destroy_count = 0;

    var local_reg: gdzig.extension.Registry = .init(allocator);
    local_reg.addClass(LateTeardownNode, allocator, .auto);
    local_reg.enter(.scene);
    try testing.expect(ClassDb.classExists(.fromType(LateTeardownNode)));

    // Bind a live instance so Godot stores the refcounted ClassMetadata pointer on the object.
    var alloc_copy = allocator;
    const instance = try LateTeardownNode.create(&alloc_copy);
    const node_obj: *Object = .upcast(instance);
    try testing.expectEqual(@as(?usize, 1), gdzig.extension.testing.activeMetadataLiveInstances(LateTeardownNode));

    // Tear down and deinit the entire Registry while the engine object is still alive!
    local_reg.exit(.scene);
    local_reg.deinit();
    try testing.expect(!ClassDb.classExists(.fromType(LateTeardownNode)));

    // Now Godot destroys the surviving object via raw.objectDestroy, invoking
    // free_instance_func(class_userdata, inst) AFTER Registry.deinit()!
    gdzig.raw.objectDestroy(node_obj.ptr());

    // Destroy ran using valid refcounted userdata and freed metadata without UAF or leak.
    try testing.expectEqual(@as(usize, 1), late_destroy_count);
}

test "hot reload restores outgoing/incoming signals (with bound args), deduplicates preserved connections, and rebuilds Callable fields" {
    ensureRegistered();

    var alloc_copy = allocator;
    const emitter = try SignalReloadNode.create(&alloc_copy);
    defer emitter.destroy(&alloc_copy);
    const target_a = try SignalReloadNode.create(&alloc_copy);
    const listener = try SignalReloadNode.create(&alloc_copy);
    defer listener.destroy(&alloc_copy);

    const ping_name: StringName = .fromSignal(PingSignal);
    const on_ping_name: StringName = .fromComptimeLatin1("on_ping");
    const on_bound_name: StringName = .fromComptimeLatin1("on_bound_ping");

    // 1) Outgoing connection: target_a.ping_signal -> listener.on_ping
    var out_cb = Callable.initObjectMethod(Object.upcast(listener), on_ping_name);
    defer out_cb.deinit();
    try target_a.base.connect(PingSignal, out_cb);

    // 2) Incoming connection with bound arg: emitter.ping_signal -> target_a.on_bound_ping(bonus=100)
    var base_in_cb = Callable.initObjectMethod(Object.upcast(target_a), on_bound_name);
    defer base_in_cb.deinit();
    var bound_in_cb = base_in_cb.bind(.{@as(i64, 100)});
    defer bound_in_cb.deinit();
    try emitter.base.connect(PingSignal, bound_in_cb);

    // 3) Callable & Owned(Callable) fields (plain + bound arg + unbind(1)) stored on target_a
    target_a.saved_cb.deinit();
    target_a.saved_cb = Callable.initObjectMethod(Object.upcast(listener), on_ping_name);
    var own_base = Callable.initObjectMethod(Object.upcast(target_a), on_bound_name);
    defer own_base.deinit();
    target_a.owned_cb = .from(own_base.bind(.{@as(i64, 50)}));
    var no_arg_base = Callable.initObjectMethod(Object.upcast(target_a), .fromComptimeLatin1("on_no_arg"));
    defer no_arg_base.deinit();
    target_a.unbound_cb.deinit();
    target_a.unbound_cb = no_arg_base.unbind(1);

    // Reload #1: disconnect signals between prepare and recreate (simulating full extension reload)
    const reloaded = try gdzig.extension.testing.simulateHotReloadDisconnectingSignals(SignalReloadNode, target_a);
    try testing.expect(!Object.upcast(reloaded).hasMeta(.fromComptimeLatin1(gdzig.extension.hot_reload.connections_meta_key)));

    // Outgoing restored -> fires listener.onPing
    try reloaded.base.emit(PingSignal, .{ .amount = 7 });
    try testing.expectEqual(@as(i64, 7), listener.received_sum);

    // Incoming with bound arg restored -> fires reloaded.onBoundPing(5, 100)
    try emitter.base.emit(PingSignal, .{ .amount = 5 });
    try testing.expectEqual(@as(i64, 105), reloaded.bound_sum);

    // Reconstructed Callable, Owned(Callable), and unbind(1) Callable invoke cleanly
    try testing.expect(reloaded.saved_cb.isValid());
    const r1 = reloaded.saved_cb.call(.{@as(i64, 11)});
    defer r1.deinit();
    try testing.expectEqual(@as(i64, 18), listener.received_sum);

    try testing.expect(reloaded.owned_cb.isAlive() and reloaded.owned_cb.get().isValid());
    const r2 = reloaded.owned_cb.get().call(.{@as(i64, 9)});
    defer r2.deinit();
    try testing.expectEqual(@as(i64, 164), reloaded.bound_sum);

    try testing.expect(reloaded.unbound_cb.isValid());
    try testing.expectEqual(@as(i64, 1), reloaded.unbound_cb.getUnboundArgumentsCount());
    const r3 = reloaded.unbound_cb.call(.{@as(i64, 999)});
    defer r3.deinit();
    try testing.expectEqual(@as(usize, 1), reloaded.no_arg_hits);

    // Reload #2: preserved connections must not duplicate (count remains 1)
    const reloaded2 = try gdzig.extension.testing.simulateHotReload(SignalReloadNode, reloaded);
    var out_conns = reloaded2.base.getSignalConnectionList(ping_name);
    defer out_conns.deinit();
    try testing.expectEqual(@as(i64, 1), out_conns.size());
    var em_conns = emitter.base.getSignalConnectionList(ping_name);
    defer em_conns.deinit();
    try testing.expectEqual(@as(i64, 1), em_conns.size());

    reloaded2.destroy(&alloc_copy);
}

test "cross-thread thread_log queues background logs and flushes safely on Godot main thread" {
    const tlog = gdzig.extension.thread_log;
    const Probe = struct {
        var count: usize = 0;
        var saw_bg_thread: bool = false;
        var main_tid: u64 = 0;
        fn sink(entry: tlog.Entry) void {
            count += 1;
            if (entry.thread_id != main_tid) saw_bg_thread = true;
        }
    };

    tlog.clear();
    tlog.markMainThread();
    Probe.count = 0;
    Probe.saw_bg_thread = false;
    Probe.main_tid = tlog.currentThreadId();

    const prev_sink = tlog.setSink(&Probe.sink);
    defer _ = tlog.setSink(prev_sink);
    const prev_lvl = tlog.setMinLevel(.debug);
    defer _ = tlog.setMinLevel(prev_lvl);

    const Bg = struct {
        fn run() void {
            tlog.info("bg info {d}", .{1});
            tlog.warn("bg warn {d}", .{2});
            tlog.stdLogFn(.err, .bg_worker, "bg err {d}", .{3});
        }
    };
    var t1 = try std.Thread.spawn(.{}, Bg.run, .{});
    var t2 = try std.Thread.spawn(.{}, Bg.run, .{});
    t1.join();
    t2.join();

    try testing.expectEqual(@as(usize, 0), Probe.count);
    try testing.expectEqual(@as(usize, 6), tlog.pendingCount());
    try testing.expectEqual(@as(usize, 6), tlog.flush());
    try testing.expectEqual(@as(usize, 6), Probe.count);
    try testing.expect(Probe.saw_bg_thread);

    // Bridge directly into Godot's real printWarningWithMessage on the main thread
    tlog.installGodotSinks(gdzig.raw.printErrorWithMessage, gdzig.raw.printWarningWithMessage, null);
    defer tlog.installGodotSinks(null, null, null);
    tlog.warn("gdzig cross-thread logger main-thread smoke check", .{});
    try testing.expectEqual(@as(usize, 0), tlog.pendingCount());
}

test "rpc.Endpoint and dependency.GodotBackend work against live Godot 4.8 ClassDB and Node" {
    ensureRegistered();

    // 1) RefCounted bit-63 ObjectID Callable roundtrip through GodotDictionaryStore
    var res = gdzig.adoptRef(Resource.init());
    defer res.deinit();
    var alloc_copy = allocator;
    const node = try SignalReloadNode.create(&alloc_copy);
    node.saved_cb.deinit();
    node.saved_cb = Callable.initObjectMethod(Object.upcast(res.get()), .fromComptimeLatin1("get_path"));
    const reloaded = try gdzig.extension.testing.simulateHotReload(SignalReloadNode, node);
    defer reloaded.destroy(&alloc_copy);
    try testing.expect(reloaded.saved_cb.isValid());
    try testing.expectEqual(@as(i64, @bitCast(Object.upcast(res.get()).getInstanceId())), reloaded.saved_cb.getObjectId());

    // 2) Live Godot Node RPC configuration via strongly-typed rpc.Endpoint
    const OnPingRpc = gdzig.extension.rpc.Endpoint(SignalReloadNode, "onPing", "on_ping", .{
        .mode = .any_peer,
        .transfer_mode = .reliable,
        .call_local = true,
        .channel = 1,
    });
    OnPingRpc.configureWith(gdzig, reloaded);

    // 3) Live Godot dependency check via dependency.GodotBackend
    const dep = gdzig.extension.dependency;
    const backend: dep.GodotBackend(gdzig) = .{};
    const present_reqs = [_]dep.Requirement{
        .{
            .extension_name = "core_godot",
            .required_classes = &.{ "Node", "SignalReloadNode" },
            .required_singletons = &.{"OS"},
            .required_methods = &.{
                .{ .class_name = "Node", .method_name = "get_name" },
                .{ .class_name = "SignalReloadNode", .method_name = "on_ping" },
            },
        },
    };
    const ok_rep = dep.checkWithBackend(8, &present_reqs, backend);
    try testing.expect(ok_rep.isSatisfied());

    const missing_reqs = [_]dep.Requirement{
        .{
            .extension_name = "missing_peer",
            .required_classes = &.{"DefinitelyMissingExtClass999"},
            .required_singletons = &.{"DefinitelyMissingSingleton999"},
            .required_methods = &.{.{ .class_name = "Node", .method_name = "no_such_method_999" }},
        },
    };
    const bad_rep = dep.checkWithBackend(8, &missing_reqs, backend);
    try testing.expect(!bad_rep.isSatisfied());
    try testing.expectEqual(@as(usize, 3), bad_rep.total_missing);
    try testing.expect(bad_rep.hasKind(.missing_class));
    try testing.expect(bad_rep.hasKind(.missing_singleton));
    try testing.expect(bad_rep.hasKind(.missing_method));
}

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const gdzig = @import("gdzig");
const allocator = gdzig.testing.allocator;
const Array = gdzig.builtin.Array;
const Callable = gdzig.builtin.Callable;
const ClassDb = gdzig.class.ClassDb;
const Node = gdzig.class.Node;
const Object = gdzig.class.Object;
const Resource = gdzig.class.Resource;
const String = gdzig.builtin.String;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;
const Vector3 = gdzig.builtin.Vector3;
