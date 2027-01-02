//! Integration tests for the Godot 4.8 main-thread async scheduler.

const AsyncSignal = struct {
    value: i64,
    flag: bool,
};

const SignalEmitter = struct {
    base: *Object,

    pub fn create() !*SignalEmitter {
        const self = try allocator.create(SignalEmitter);
        self.* = .{ .base = Object.init() };
        self.base.setInstance(SignalEmitter, self);
        return self;
    }

    pub fn destroy(self: *SignalEmitter) void {
        self.base.destroy();
        allocator.destroy(self);
    }
};

const AsyncProbeNode = struct {
    base: *Node,
    result: u64 = 0,
    callback_count: usize = 0,

    pub fn create() !*AsyncProbeNode {
        const self = try allocator.create(AsyncProbeNode);
        self.* = .{ .base = Node.init() };
        self.base.setInstance(AsyncProbeNode, self);
        return self;
    }

    pub fn destroy(self: *AsyncProbeNode) void {
        self.base.destroy();
        allocator.destroy(self);
    }
};

pub fn register(r: *gdzig.extension.Registry) void {
    const class = r.createClass(SignalEmitter, {}, .auto);
    class.addSignal(AsyncSignal);
    _ = r.createClass(AsyncProbeNode, {}, .auto);
}

fn ensureRegistered() void {
    const Once = struct {
        var done: bool = false;
    };
    if (!Once.done) {
        Once.done = true;
        gdzig.testing.loadModule(@This());
    }
}

fn mainTree() !*SceneTree {
    return gdzig.class.downcast(*SceneTree, gdzig.class.Engine.getMainLoop()) orelse error.NoSceneTree;
}

fn rootNode(tree: *SceneTree) !*Node {
    const window = tree.getRoot() orelse return error.NoRoot;
    return gdzig.class.Node.upcast(window);
}

const SequenceState = struct {
    calls: usize = 0,
    phase: u8 = 0,
};

fn sequenceStep(ctx: *async.TaskContext) async.TaskResult {
    const state: *SequenceState = @ptrCast(@alignCast(ctx.userData().?));
    state.calls += 1;
    switch (state.phase) {
        0 => {
            state.phase = 1;
            return .{ .wait = async.waitSeconds(0.05, .process) };
        },
        1 => {
            state.phase = 2;
            return .{ .wait = async.waitProcessFrame() };
        },
        2 => {
            state.phase = 3;
            return .{ .wait = async.waitPhysicsFrame() };
        },
        3 => {
            state.phase = 4;
            return .{ .wait = async.waitFrames(2, .process) };
        },
        else => return .done,
    }
}

const SignalState = struct {
    emitter: *SignalEmitter,
    calls: usize = 0,
    value: i64 = 0,
    flag: bool = false,
    argument_count: usize = 0,
};

fn signalStep(ctx: *async.TaskContext) async.TaskResult {
    const state: *SignalState = @ptrCast(@alignCast(ctx.userData().?));
    if (state.calls == 0) {
        state.calls = 1;
        return .{ .wait = async.waitTypedSignal(state.emitter, AsyncSignal) };
    }
    const args = ctx.signalArgs();
    state.calls += 1;
    state.argument_count = args.len;
    if (args.len >= 1) state.value = args[0].as(i64) orelse -1;
    if (args.len >= 2) state.flag = args[1].as(bool) orelse false;
    return .done;
}

fn waitForeverStep(_: *async.TaskContext) async.TaskResult {
    return .{ .wait = async.waitSeconds(1000, .process) };
}

const ChildState = struct {
    calls: usize = 0,
};

fn childStep(ctx: *async.TaskContext) async.TaskResult {
    const state: *ChildState = @ptrCast(@alignCast(ctx.userData().?));
    state.calls += 1;
    if (state.calls == 1) return .{ .wait = async.waitProcessFrame() };
    return .done;
}

const GroupState = struct {
    children: [2]async.TaskHandle,
    calls: usize = 0,
    use_any: bool = false,
};

fn groupStep(ctx: *async.TaskContext) async.TaskResult {
    const state: *GroupState = @ptrCast(@alignCast(ctx.userData().?));
    state.calls += 1;
    if (state.calls == 1) {
        return .{ .wait = if (state.use_any) async.waitAny(&state.children) else async.waitAll(&state.children) };
    }
    return .done;
}

const TimeoutState = struct {
    calls: usize = 0,
    timed_out: bool = false,
};

fn timeoutStep(ctx: *async.TaskContext) async.TaskResult {
    const state: *TimeoutState = @ptrCast(@alignCast(ctx.userData().?));
    state.calls += 1;
    if (state.calls == 1) return .{ .wait = async.waitTimeout(async.waitSeconds(1, .process), 0.01) };
    state.timed_out = ctx.didTimeout();
    return .done;
}

const BackgroundInput = struct {
    count: u64,
};

fn backgroundSum(token: async.CancelToken, user_data: ?*anyopaque) anyerror!u64 {
    const input: *const BackgroundInput = @ptrCast(@alignCast(user_data.?));
    var sum: u64 = 0;
    for (0..input.count) |index| {
        if (token.isCancelled()) return error.Stopped;
        sum +%= @intCast(index);
    }
    return sum;
}

const BackgroundCancelProbe = struct {
    started: std.atomic.Value(bool) = .init(false),
    exited: std.atomic.Value(bool) = .init(false),
};

fn backgroundUntilCancelled(token: async.CancelToken, user_data: ?*anyopaque) anyerror!u64 {
    const probe: *BackgroundCancelProbe = @ptrCast(@alignCast(user_data.?));
    probe.started.store(true, .release);
    while (!token.isCancelled()) std.Thread.yield() catch {};
    probe.exited.store(true, .release);
    return error.Stopped;
}

const BackgroundTaskState = struct {
    future: async.Future(u64),
    node: *AsyncProbeNode,
    calls: usize = 0,
};

fn backgroundTaskStep(ctx: *async.TaskContext) async.TaskResult {
    const state: *BackgroundTaskState = @ptrCast(@alignCast(ctx.userData().?));
    state.calls += 1;
    if (state.calls == 1) return .{ .wait = async.waitFuture(state.future) };
    state.node.result = state.future.result() orelse 0;
    state.node.callback_count += 1;
    return .done;
}

const FiberSequenceState = struct {
    calls: usize = 0,
    seconds_seen: bool = false,
    process_seen: bool = false,
    physics_seen: bool = false,
    future_result: u64 = 0,
    timeout_seen: bool = false,
    defer_ran: bool = false,
};

fn fiberSequenceBody(co: *async.Coroutine, state: *FiberSequenceState) anyerror!void {
    defer state.defer_ran = true;
    state.calls += 1;
    try co.waitSeconds(0.01, .process);
    state.seconds_seen = true;
    try co.waitProcessFrame();
    state.process_seen = true;
    try co.waitPhysicsFrame();
    state.physics_seen = true;
    state.timeout_seen = !(try co.waitTimeout(async.waitProcessFrame(), 0));
}

const FiberSignalState = struct {
    emitter: *SignalEmitter,
    value: i64 = 0,
    flag: bool = false,
    args: usize = 0,
};

fn fiberSignalBody(co: *async.Coroutine, state: *FiberSignalState) anyerror!void {
    const values = try co.waitTypedSignal(state.emitter, AsyncSignal);
    state.args = values.len;
    if (values.len > 0) state.value = values[0].as(i64) orelse -1;
    if (values.len > 1) state.flag = values[1].as(bool) orelse false;
}

const FiberFutureState = struct {
    future: async.Future(u64),
    result: u64 = 0,
};

fn fiberFutureBody(co: *async.Coroutine, state: *FiberFutureState) anyerror!void {
    state.result = try co.awaitFuture(state.future);
}

const FiberCancelState = struct {
    defer_ran: bool = false,
};

fn fiberCancelBody(co: *async.Coroutine, state: *FiberCancelState) anyerror!void {
    defer state.defer_ran = true;
    try co.waitSeconds(1000, .process);
}

const FiberSignalCancelState = struct {
    emitter: *SignalEmitter,
    value: i64 = 0,
    args: usize = 0,
    timeout_args: usize = 0,
};

fn fiberSignalCancelBody(co: *async.Coroutine, state: *FiberSignalCancelState) anyerror!void {
    const values = try co.waitTypedSignal(state.emitter, AsyncSignal);
    state.args = values.len;
    _ = co.handle().cancel();
    if (values.len > 0) state.value = values[0].as(i64) orelse -1;
}

fn fiberTimeoutSignalArgsBody(co: *async.Coroutine, state: *FiberSignalCancelState) anyerror!void {
    if (try co.waitTimeout(async.waitTypedSignal(state.emitter, AsyncSignal), 1.0)) {
        state.timeout_args = co.signalArgs().len;
    }
}

const WideProbe = struct {
    emitter: *SignalEmitter,
    name: StringName,
    failure: ?anyerror = null,
    count: usize = 0,
    ordered: bool = false,
    finished: bool = false,
};

fn fiberWideSignalBody(co: *async.Coroutine, probe: *WideProbe) !void {
    if (co.waitSignal(probe.emitter, probe.name)) |args| {
        probe.count = args.len;
        probe.ordered = true;
        for (args, 0..) |arg, index| {
            if (arg.as(i64) != @as(i64, @intCast(index))) probe.ordered = false;
        }
    } else |err| {
        probe.failure = err;
    }
    probe.finished = true;
}

fn wideSignalStep(ctx: *async.TaskContext) async.TaskResult {
    const probe: *WideProbe = @ptrCast(@alignCast(ctx.userData().?));
    probe.count += 1;
    if (probe.count == 1) return .{ .wait = async.waitSignal(probe.emitter, probe.name) };
    return .done;
}

fn numberedArgs(comptime count: usize) [count]gdzig.builtin.Variant {
    var args: [count]gdzig.builtin.Variant = undefined;
    for (&args, 0..) |*arg, index| arg.* = gdzig.builtin.Variant.init(i64, @intCast(index));
    return args;
}

const MissingSignalProbe = struct {
    failure: ?anyerror = null,
    connect_failure: ?anyerror = null,
    released_failure: ?anyerror = null,
};

fn fiberMissingSignalBody(co: *async.Coroutine, probe: *MissingSignalProbe) !void {
    const nobody: ?*Object = null;
    var name: StringName = .fromLatin1("no_such_signal", false);
    defer name.deinit();
    if (co.waitSignal(nobody, name)) |_| {} else |err| probe.failure = err;

    const emitter = Object.init();
    defer emitter.destroy();
    if (co.waitSignal(emitter, name)) |_| {} else |err| probe.connect_failure = err;

    var released: async.Future(u64) = .{};
    if (co.awaitFuture(&released)) |_| {} else |err| probe.released_failure = err;
}

const LoadThreadedProbe = struct {
    path: []const u8,
    loaded_id: u64 = 0,
    typed_ok: bool = false,
    progress_calls: usize = 0,
    last_progress: f64 = -1.0,
    mismatch_err: ?anyerror = null,
    missing_err: ?anyerror = null,
    empty_path_err: ?anyerror = null,
    finished: bool = false,

    fn onProgress(progress: f64, raw: ?*anyopaque) void {
        const self: *@This() = @ptrCast(@alignCast(raw.?));
        self.progress_calls += 1;
        self.last_progress = progress;
    }
};

fn fiberLoadThreadedBody(co: *async.Coroutine, probe: *LoadThreadedProbe) !void {
    // 1) An empty path returns InvalidPath
    if (co.loadThreaded(gdzig.class.Resource, "")) |res| {
        var r = res;
        r.deinit();
    } else |err| {
        probe.empty_path_err = err;
    }

    // 2) A missing path returns RequestFailed / InvalidResource / LoadFailed
    if (co.loadThreaded(gdzig.class.Resource, "res://definitely_missing_async_resource_9999.tres")) |res| {
        var r = res;
        r.deinit();
    } else |err| {
        probe.missing_err = err;
    }

    // 3) Real asynchronous resource loading (res://main.tscn -> PackedScene and user://*.tres -> StyleBoxFlat + progress callback)
    var scene_ref = try co.loadThreaded(gdzig.class.PackedScene, "res://main.tscn");
    defer scene_ref.deinit();
    try testing.expect(scene_ref.get().getInstanceId() != 0);

    var style_ref = try co.loadThreadedWithOptions(gdzig.class.StyleBoxFlat, probe.path, .{
        .cache_mode = .cache_mode_ignore,
        .on_progress = &LoadThreadedProbe.onProgress,
        .progress_user_data = @ptrCast(probe),
    });
    defer style_ref.deinit();
    probe.loaded_id = style_ref.get().getInstanceId();
    probe.typed_ok = style_ref.get().getBgColor().r > 0.7;

    // 4) A target subclass mismatch returns error.TypeMismatch and automatically releases the underlying reference (no leak)
    if (co.loadThreadedWithOptions(gdzig.class.PackedScene, probe.path, .{
        .cache_mode = .cache_mode_ignore,
    })) |wrong| {
        var w = wrong;
        w.deinit();
    } else |err| {
        probe.mismatch_err = err;
    }

    probe.finished = true;
}

const GdAsyncProbe = struct {
    host: *Node,
    sync_val: i64 = 0,
    async_val: i64 = 0,
    timed_out: bool = false,
    cancel_defer_ran: bool = false,
    cancel_err: ?anyerror = null,
    finished: bool = false,
};

fn fiberGdAsyncBody(co: *async.Coroutine, probe: *GdAsyncProbe) !void {
    const sync_name: StringName = .fromComptimeLatin1("sync_add");
    const sync_ret = try co.awaitGodotCall(probe.host, sync_name, .{ @as(i64, 13), @as(i64, 29) });
    defer sync_ret.deinit();
    probe.sync_val = sync_ret.as(i64) orelse 0;

    const async_name: StringName = .fromComptimeLatin1("async_double");
    const async_ret = try co.awaitGodotCall(probe.host, async_name, .{@as(i64, 21)});
    defer async_ret.deinit();
    probe.async_val = async_ret.as(i64) orelse 0;

    const maybe_ret = try co.awaitGodotCallTimeout(probe.host, async_name, .{@as(i64, 7)}, 0.03);
    if (maybe_ret) |v| {
        v.deinit();
    } else {
        probe.timed_out = true;
    }
    probe.finished = true;
}

fn fiberGdAsyncCancelBody(co: *async.Coroutine, probe: *GdAsyncProbe) void {
    defer probe.cancel_defer_ran = true;
    const async_name: StringName = .fromComptimeLatin1("async_double");
    if (co.awaitGodotCall(probe.host, async_name, .{@as(i64, 5)})) |v| {
        v.deinit();
    } else |err| {
        probe.cancel_err = err;
    }
}

test "the real main thread covers seconds, process/physics frames, and waitFrames" {
    const tree = try mainTree();
    var scheduler = async.Scheduler.init(tree);
    defer scheduler.shutdown();

    var state: SequenceState = .{};
    const handle = try scheduler.start(null, &sequenceStep, @ptrCast(&state));

    scheduler.tickProcess(0.02);
    try testing.expectEqual(@as(usize, 1), state.calls);
    scheduler.tickProcess(0.04);
    try testing.expectEqual(@as(usize, 1), state.calls);
    scheduler.tickProcess(0.02);
    try testing.expectEqual(@as(usize, 2), state.calls);
    scheduler.tickProcess(0.016);
    try testing.expectEqual(@as(usize, 3), state.calls);
    scheduler.tickProcess(0.016);
    try testing.expectEqual(@as(usize, 3), state.calls);
    scheduler.tickPhysics(0.016);
    try testing.expectEqual(@as(usize, 4), state.calls);
    scheduler.tickProcess(0.016);
    scheduler.tickProcess(0.016);
    try testing.expectEqual(@as(usize, 5), state.calls);
    try testing.expect(handle.isDone());
    try testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
}

test "waitSignal copies arguments and disconnects automatically after one emission" {
    ensureRegistered();
    const tree = try mainTree();
    var scheduler = async.Scheduler.init(tree);
    defer scheduler.shutdown();

    const emitter = try SignalEmitter.create();
    defer emitter.destroy();

    var state: SignalState = .{ .emitter = emitter };
    const handle = try scheduler.start(null, &signalStep, @ptrCast(&state));
    scheduler.tickProcess(0.016);
    try testing.expectEqual(@as(usize, 1), state.calls);

    const signal_name = StringName.fromSignal(AsyncSignal);
    var connections = emitter.base.getSignalConnectionList(signal_name);
    try testing.expectEqual(@as(i64, 1), connections.size());

    try emitter.base.emit(AsyncSignal, .{ .value = 42, .flag = true });
    scheduler.tickProcess(0.016);
    try testing.expectEqual(@as(usize, 2), state.calls);
    try testing.expectEqual(@as(usize, 2), state.argument_count);
    try testing.expectEqual(@as(i64, 42), state.value);
    try testing.expect(state.flag);
    try testing.expect(handle.isDone());

    connections.deinit();
    connections = emitter.base.getSignalConnectionList(signal_name);
    defer connections.deinit();
    try testing.expectEqual(@as(i64, 0), connections.size());
}

test "TaskHandle cancellation, node exit from the tree, and destruction clean up associated tasks" {
    const tree = try mainTree();
    const root = try rootNode(tree);
    var scheduler = async.Scheduler.init(tree);
    defer scheduler.shutdown();

    const cancelled = try scheduler.start(null, &waitForeverStep, null);
    scheduler.tickProcess(0.016);
    try testing.expect(cancelled.cancel());
    try testing.expect(cancelled.isCancelled());
    try testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());

    const owner = Node.init();
    defer owner.destroy();
    root.addChild(owner, .{});
    const leaving = try scheduler.start(owner, &waitForeverStep, null);
    scheduler.tickProcess(0.016);
    root.removeChild(owner);
    try testing.expect(leaving.isCancelled());

    const destroyed = Node.init();
    const destroyed_id = destroyed.getInstanceId();
    const destroyed_handle = try scheduler.start(destroyed, &waitForeverStep, null);
    scheduler.tickProcess(0.016);
    destroyed.destroy();
    scheduler.tickProcess(0.016);
    try testing.expect(destroyed_handle.isCancelled());
    try testing.expect(!gdzig.general.isInstanceIdValid(@intCast(destroyed_id)));
}

test "all, any, and timeout combinations resume according to handle state" {
    const tree = try mainTree();
    var scheduler = async.Scheduler.init(tree);
    defer scheduler.shutdown();

    var first: ChildState = .{};
    var second: ChildState = .{};
    const first_handle = try scheduler.start(null, &childStep, @ptrCast(&first));
    const second_handle = try scheduler.start(null, &childStep, @ptrCast(&second));
    var all_state: GroupState = .{ .children = .{ first_handle, second_handle } };
    var any_state: GroupState = .{ .children = .{ first_handle, second_handle }, .use_any = true };
    _ = try scheduler.start(null, &groupStep, @ptrCast(&all_state));
    _ = try scheduler.start(null, &groupStep, @ptrCast(&any_state));
    var timeout_state: TimeoutState = .{};
    _ = try scheduler.start(null, &timeoutStep, @ptrCast(&timeout_state));

    scheduler.tickProcess(0.016);
    try testing.expectEqual(@as(usize, 1), all_state.calls);
    try testing.expectEqual(@as(usize, 1), any_state.calls);
    scheduler.tickProcess(0.016);
    scheduler.tickProcess(0.016);
    try testing.expectEqual(@as(usize, 2), all_state.calls);
    try testing.expectEqual(@as(usize, 2), any_state.calls);

    scheduler.tickProcess(0.02);
    try testing.expectEqual(@as(usize, 2), timeout_state.calls);
    try testing.expect(timeout_state.timed_out);
    try testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
}

test "no async tasks or signal connections remain after shutdown" {
    ensureRegistered();
    const tree = try mainTree();
    var scheduler = async.Scheduler.init(tree);
    const emitter = try SignalEmitter.create();
    const emitter_id = emitter.base.getInstanceId();
    var state: SignalState = .{ .emitter = emitter };
    _ = try scheduler.start(null, &signalStep, @ptrCast(&state));
    scheduler.tickProcess(0.016);
    scheduler.shutdown();
    scheduler.shutdown();
    try testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
    try testing.expect(scheduler.isClosed());

    var connections = emitter.base.getSignalConnectionList(StringName.fromSignal(AsyncSignal));
    defer connections.deinit();
    try testing.expectEqual(@as(i64, 0), connections.size());
    emitter.destroy();
    try testing.expect(!gdzig.general.isInstanceIdValid(@intCast(emitter_id)));
}

test "the Godot main thread safely updates node state through spawnBlocking and waitFuture" {
    ensureRegistered();
    const tree = try mainTree();
    var scheduler = async.Scheduler.init(tree);
    defer scheduler.shutdown();

    const node = try AsyncProbeNode.create();
    const node_id = node.base.getInstanceId();
    var input: BackgroundInput = .{ .count = 10_000 };
    var future = try scheduler.spawnBlocking(u64, &backgroundSum, @ptrCast(&input));
    var task_state: BackgroundTaskState = .{
        .future = future.clone(),
        .node = node,
    };
    const handle = try scheduler.start(node.base, &backgroundTaskStep, @ptrCast(&task_state));
    scheduler.tickProcess(0);

    var spins: usize = 0;
    while (!future.isReady() and spins < 100_000) : (spins += 1) {
        std.Thread.yield() catch {};
    }
    scheduler.tickProcess(0);
    try testing.expect(future.isReady());
    try testing.expectEqual(async.FutureStatus.succeeded, future.status());
    try testing.expectEqual(@as(u64, 49_995_000), node.result);
    try testing.expectEqual(@as(usize, 1), node.callback_count);
    try testing.expect(handle.isDone());

    task_state.future.deinit();
    future.deinit();
    node.destroy();
    try testing.expect(!gdzig.general.isInstanceIdValid(@intCast(node_id)));
}

test "task cancellation and shutdown in the Godot integration join background workers" {
    ensureRegistered();
    const tree = try mainTree();
    var scheduler = async.Scheduler.init(tree);
    const owner = try AsyncProbeNode.create();
    const owner_id = owner.base.getInstanceId();
    var probe: BackgroundCancelProbe = .{};
    var future = try scheduler.spawnBlocking(u64, &backgroundUntilCancelled, @ptrCast(&probe));
    var task_state: BackgroundTaskState = .{
        .future = future.clone(),
        .node = owner,
    };
    _ = try scheduler.start(owner.base, &backgroundTaskStep, @ptrCast(&task_state));
    scheduler.tickProcess(0);

    var spins: usize = 0;
    while (!probe.started.load(.acquire) and spins < 100_000) : (spins += 1) {
        std.Thread.yield() catch {};
    }
    try testing.expect(probe.started.load(.acquire));
    owner.destroy();
    scheduler.tickProcess(0);
    scheduler.shutdown();
    try testing.expect(probe.exited.load(.acquire));
    try testing.expectEqual(async.FutureStatus.cancelled, future.status());
    try testing.expect(!gdzig.general.isInstanceIdValid(@intCast(owner_id)));

    task_state.future.deinit();
    future.deinit();
}

test "Fiber sequential waits and timeout in the Godot main loop" {
    var scheduler = async.Scheduler.init(null);
    defer scheduler.shutdown();

    var state: FiberSequenceState = .{};
    const handle = try scheduler.spawn(null, &fiberSequenceBody, &state);
    scheduler.tickProcess(0.005);
    try testing.expectEqual(@as(usize, 1), state.calls);
    scheduler.tickProcess(0.005);
    try testing.expect(!state.seconds_seen);
    scheduler.tickProcess(0.005);
    try testing.expect(state.seconds_seen);
    scheduler.tickProcess(0.016);
    try testing.expect(state.process_seen);
    scheduler.tickPhysics(0.016);
    try testing.expect(state.physics_seen);
    scheduler.tickProcess(0.016);
    try testing.expect(handle.isDone());
    try testing.expect(state.timeout_seen);
    try testing.expect(state.defer_ran);
}

test "Godot Fiber waitTypedSignal argument borrows and Future results resume on the main thread" {
    ensureRegistered();
    const tree = try mainTree();
    var scheduler = async.Scheduler.init(tree);
    defer scheduler.shutdown();

    const emitter = try SignalEmitter.create();
    defer emitter.destroy();
    var signal_state: FiberSignalState = .{ .emitter = emitter };
    const signal_handle = try scheduler.spawn(null, &fiberSignalBody, &signal_state);
    scheduler.tickProcess(0.016);
    try emitter.base.emit(AsyncSignal, .{ .value = 73, .flag = true });
    scheduler.tickProcess(0.016);
    try testing.expect(signal_handle.isDone());
    try testing.expectEqual(@as(usize, 2), signal_state.args);
    try testing.expectEqual(@as(i64, 73), signal_state.value);
    try testing.expect(signal_state.flag);

    var input: BackgroundInput = .{ .count = 5000 };
    var future = try scheduler.spawnBlocking(u64, &backgroundSum, @ptrCast(&input));
    defer future.deinit();
    var future_state: FiberFutureState = .{ .future = future.clone() };
    defer future_state.future.deinit();
    const future_handle = try scheduler.spawn(null, &fiberFutureBody, &future_state);
    scheduler.tickProcess(0);
    var spins: usize = 0;
    while (!future.isReady() and spins < 100_000) : (spins += 1) std.Thread.yield() catch {};
    scheduler.tickProcess(0);
    try testing.expect(future_handle.isDone());
    try testing.expectEqual(@as(u64, 12_497_500), future_state.result);
}

test "Fiber cancellation, node exit from the tree, and shutdown all run defer and release the stack" {
    const tree = try mainTree();
    const root = try rootNode(tree);
    var scheduler = async.Scheduler.init(tree);
    defer scheduler.shutdown();

    var cancelled_state: FiberCancelState = .{};
    const cancelled = try scheduler.spawn(null, &fiberCancelBody, &cancelled_state);
    scheduler.tickProcess(0.016);
    try testing.expect(cancelled.cancel());
    try testing.expect(cancelled.isCancelled());
    try testing.expect(cancelled_state.defer_ran);

    const owner = Node.init();
    root.addChild(owner, .{});
    defer owner.destroy();
    var owner_state: FiberCancelState = .{};
    const owned = try scheduler.spawn(owner, &fiberCancelBody, &owner_state);
    scheduler.tickProcess(0.016);
    root.removeChild(owner);
    try testing.expect(owned.isCancelled());
    try testing.expect(owner_state.defer_ran);

    var shutdown_state: FiberCancelState = .{};
    _ = try scheduler.spawn(null, &fiberCancelBody, &shutdown_state);
    scheduler.tickProcess(0.016);
    scheduler.shutdown();
    try testing.expect(shutdown_state.defer_ran);
    try testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
}

test "Fiber signal arguments stay valid borrows after self-cancel and successful waitTimeout" {
    ensureRegistered();
    const tree = try mainTree();
    var scheduler = async.Scheduler.init(tree);
    defer scheduler.shutdown();
    const emitter = try SignalEmitter.create();
    defer emitter.destroy();

    var cancelled_state: FiberSignalCancelState = .{ .emitter = emitter };
    const cancelled = try scheduler.spawn(null, &fiberSignalCancelBody, &cancelled_state);
    scheduler.tickProcess(0.016);
    try emitter.base.emit(AsyncSignal, .{ .value = 81, .flag = true });
    scheduler.tickProcess(0.016);
    try testing.expect(cancelled.isCancelled());
    try testing.expectEqual(@as(usize, 2), cancelled_state.args);
    try testing.expectEqual(@as(i64, 81), cancelled_state.value);

    var timeout_state: FiberSignalCancelState = .{ .emitter = emitter };
    const timeout_handle = try scheduler.spawn(null, &fiberTimeoutSignalArgsBody, &timeout_state);
    scheduler.tickProcess(0.016);
    try emitter.base.emit(AsyncSignal, .{ .value = 99, .flag = false });
    scheduler.tickProcess(0.016);
    try testing.expect(timeout_handle.isDone());
    try testing.expectEqual(@as(usize, 2), timeout_state.timeout_args);
}

test "global spawn attaches automatically, while a local Scheduler stays manually driven" {
    ensureRegistered();
    const tree = try mainTree();
    const root = try rootNode(tree);
    const owner = Node.init();
    defer owner.destroy();
    root.addChild(owner, .{});

    async.reset();
    var global_state: FiberCancelState = .{};
    const global_handle = try async.spawn(owner, &fiberCancelBody, &global_state);
    try testing.expect(async.global.tree != null);
    async.global.tickProcess(0.016);
    try testing.expect(!global_handle.isDone());
    async.shutdown();
    try testing.expect(global_state.defer_ran);

    var local = async.Scheduler.init(null);
    var local_state: FiberCancelState = .{};
    const local_handle = try local.spawn(owner, &fiberCancelBody, &local_state);
    try testing.expect(local.tree == null);
    local.tickProcess(0.016);
    try testing.expect(!local_handle.isDone());
    try testing.expect(local.cancel(local_handle));
    try testing.expect(local_state.defer_ran);
    local.shutdown();
}





test "exactly 16 signal arguments are delivered in order, and 17 report TooManySignalArgs" {
    ensureRegistered();
    const tree = try mainTree();
    var scheduler = async.Scheduler.init(tree);
    defer scheduler.shutdown();

    const emitter = try SignalEmitter.create();
    defer emitter.destroy();
    var signal_text: gdzig.builtin.String = .fromLatin1("wide_signal");
    defer signal_text.deinit();
    emitter.base.addUserSignal(signal_text, .{});
    var name: StringName = .fromLatin1("wide_signal", false);
    defer name.deinit();

    var full: WideProbe = .{ .emitter = emitter, .name = name };
    const full_handle = try scheduler.spawn(null, &fiberWideSignalBody, &full);
    scheduler.tickProcess(0.016);
    _ = emitter.base.emitRaw(name, numberedArgs(async.max_signal_args));
    scheduler.tickProcess(0.016);
    try testing.expect(full_handle.isDone());
    try testing.expectEqual(@as(?anyerror, null), full.failure);
    try testing.expectEqual(async.max_signal_args, full.count);
    try testing.expect(full.ordered);

    var over: WideProbe = .{ .emitter = emitter, .name = name };
    const over_handle = try scheduler.spawn(null, &fiberWideSignalBody, &over);
    scheduler.tickProcess(0.016);
    _ = emitter.base.emitRaw(name, numberedArgs(async.max_signal_args + 1));
    scheduler.tickProcess(0.016);
    try testing.expect(over.finished);
    try testing.expect(over_handle.isDone() and !over_handle.isFailed());
    try testing.expectEqual(@as(?anyerror, error.TooManySignalArgs), over.failure);
    try testing.expectEqual(@as(usize, 0), over.count);

    // A state-machine step has no error channel: the task fails, and the step does not receive truncated arguments.
    var step_probe: WideProbe = .{ .emitter = emitter, .name = name };
    const step_handle = try scheduler.start(null, &wideSignalStep, @ptrCast(&step_probe));
    scheduler.tickProcess(0.016);
    _ = emitter.base.emitRaw(name, numberedArgs(async.max_signal_args + 1));
    scheduler.tickProcess(0.016);
    try testing.expect(step_handle.isFailed());
    try testing.expectEqual(@as(usize, 1), step_probe.count);

    // All three waits have already disconnected by the time they finish.
    var connections = emitter.base.getSignalConnectionList(name);
    defer connections.deinit();
    try testing.expectEqual(@as(i64, 0), connections.size());
}



test "an empty signal source, a missing signal, and a released Future report their own errors" {
    const tree = try mainTree();
    var scheduler = async.Scheduler.init(tree);
    defer scheduler.shutdown();

    var probe: MissingSignalProbe = .{};
    const handle = try scheduler.spawn(null, &fiberMissingSignalBody, &probe);
    for (0..6) |_| scheduler.tickProcess(0.016);
    try testing.expect(handle.isDone() and !handle.isFailed());
    try testing.expectEqual(@as(?anyerror, error.InvalidSignalSource), probe.failure);
    try testing.expectEqual(@as(?anyerror, error.SignalConnectionFailed), probe.connect_failure);
    try testing.expectEqual(@as(?anyerror, error.InvalidFuture), probe.released_failure);
}



test "Coroutine.loadThreaded loads resources asynchronously, downcasts exactly, reports progress, and does not leak on a type mismatch" {
    const tree = try mainTree();
    var scheduler = async.Scheduler.init(tree);
    defer scheduler.shutdown();

    const save_path_utf8 = "user://gdzig_async_load_threaded_test.tres";
    var save_path = try gdzig.builtin.String.fromUtf8(save_path_utf8);
    defer save_path.deinit();

    // Write a standard StyleBoxFlat .tres to user://, without depending on ResourceSaver or assets preinstalled in the test project
    {
        const file_raw = gdzig.class.FileAccess.open(save_path, .write) orelse return error.FileOpenFailed;
        var file = gdzig.adoptRef(file_raw);
        defer file.deinit();
        var content = try gdzig.builtin.String.fromUtf8(
            "[gd_resource type=\"StyleBoxFlat\" format=3]\n\n[resource]\nbg_color = Color(0.85, 0.25, 0.15, 1)\n",
        );
        defer content.deinit();
        _ = file.get().storeString(content);
        file.get().flush();
    }
    defer {
        _ = gdzig.class.DirAccess.removeAbsolute(save_path);
    }

    var probe: LoadThreadedProbe = .{ .path = save_path_utf8 };
    const handle = try scheduler.spawn(null, &fiberLoadThreadedBody, &probe);
    var ticks: usize = 0;
    while (!handle.isDone() and ticks < 500) : (ticks += 1) {
        scheduler.tickProcess(0.016);
        if (!handle.isDone()) gdzig.class.Os.delayMsec(1);
    }
    try testing.expect(handle.isDone() and !handle.isFailed());
    try testing.expect(probe.finished);
    try testing.expectEqual(@as(?anyerror, error.InvalidPath), probe.empty_path_err);
    try testing.expect(probe.missing_err != null);
    try testing.expect(probe.loaded_id != 0);
    try testing.expect(probe.typed_ok);
    try testing.expect(probe.progress_calls >= 1);
    try testing.expectApproxEqAbs(@as(f64, 1.0), probe.last_progress, 1e-6);
    try testing.expectEqual(@as(?anyerror, error.TypeMismatch), probe.mismatch_err);
    try testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
}




test "Coroutine.awaitGodotCall transparently waits for a GDScript async override, a synchronous return, timeout, and cancellation" {
    const tree = try mainTree();
    var scheduler = async.Scheduler.init(tree);
    defer scheduler.shutdown();

    var script = gdzig.adoptRef(gdzig.class.GdScript.init());
    defer script.deinit();
    var src = try gdzig.builtin.String.fromUtf8(
        \\extends Node
        \\signal resume_now
        \\func sync_add(a, b):
        \\    return a + b
        \\func async_double(x):
        \\    await resume_now
        \\    return x * 2
        \\
    );
    defer src.deinit();
    script.get().setSourceCode(src);
    try testing.expectEqual(gdzig.global.Error.ok, script.get().reload(.{}));

    const host = Node.init();
    defer host.destroy();
    const script_var = gdzig.builtin.Variant.init(*gdzig.class.GdScript, script.get());
    defer script_var.deinit();
    Object.upcast(host).setScript(script_var);

    var probe: GdAsyncProbe = .{ .host = host };
    const handle = try scheduler.spawn(null, &fiberGdAsyncBody, &probe);
    // The first frame runs sync_add and suspends on the first async_double await of resume_now
    scheduler.tickProcess(0.016);
    try testing.expect(!handle.isDone());
    try testing.expectEqual(@as(i64, 42), probe.sync_val);

    // Emit the GDScript resume_now signal to resume the first async_double, then enter the second call with a 0.03s timeout
    const resume_sig: StringName = .fromComptimeLatin1("resume_now");
    _ = Object.upcast(host).emitRaw(resume_sig, .{});
    scheduler.tickProcess(0.016);
    try testing.expectEqual(@as(i64, 42), probe.async_val);
    try testing.expect(!handle.isDone());

    // Advance past 0.03s to trigger the timeout branch and return null
    scheduler.tickProcess(0.05);
    try testing.expect(handle.isDone() and !handle.isFailed());
    try testing.expect(probe.finished);
    try testing.expect(probe.timed_out);

    // Cancelling a wait on GDScriptFunctionState midway unwinds defer normally and does not leak
    const cancel_handle = try scheduler.spawn(null, &fiberGdAsyncCancelBody, &probe);
    scheduler.tickProcess(0.016);
    try testing.expect(!cancel_handle.isDone());
    try testing.expect(cancel_handle.cancel());
    try testing.expect(probe.cancel_defer_ran);
    try testing.expectEqual(@as(?anyerror, error.Cancelled), probe.cancel_err);
    try testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
}


const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const allocator = gdzig.testing.allocator;
const async = gdzig.async;
const Node = gdzig.class.Node;
const Object = gdzig.class.Object;
const SceneTree = gdzig.class.SceneTree;
const StringName = gdzig.builtin.StringName;
