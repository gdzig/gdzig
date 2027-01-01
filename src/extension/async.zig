//! Main-thread async tasks and an explicit coroutine state machine.
//!
//! Zig 0.17.1 has no stackful coroutine runtime suitable as a public dependency. This module therefore
//! expresses await as state transitions in fixed slots. Each task stores only a function pointer, user
//! data, and one wait description, and every Godot callback is checked against the slot generation.

/// Default number of task slots. Scheduler.init can use a fixed pool and does not
/// trigger Zig heap allocation in the frame loop.
pub const default_max_tasks: usize = 64;

/// Maximum number of arguments copied from each signal. Godot signals usually have only a few arguments. If this count is exceeded,
/// no arguments are copied and the waiter fails with error.TooManySignalArgs.
pub const max_signal_args: usize = 16;

/// Fixed child-task capacity of waitAll and waitAny.
pub const max_group_tasks: usize = 16;

/// Maximum number of background workers the scheduler manages at once. Slots are fixed, so shutdown can
/// join every thread in linear time and avoid missing a worker from a dynamic list during DLL unload.
pub const default_max_background_tasks: usize = 64;

/// Frame clock a task can use.
pub const Clock = enum {
    process,
    physics,
};

/// Task lifecycle state.
pub const TaskState = enum {
    free,
    ready,
    waiting,
    running,
    done,
    cancelled,
    failed,
};

/// Public scheduler errors.
pub const Error = error{
    Cancelled,
    FutureFailed,
    FutureMissing,
    SchedulerClosed,
    NoFreeTaskSlot,
    NoFreeBackgroundSlot,
    OutOfMemory,
    InvalidHandle,
    TooManyChildren,
    /// waitAny has no child tasks and can never receive a result.
    EmptyGroup,
    /// The wait duration is NaN.
    InvalidWaitDuration,
    /// The Future being waited on has already been released.
    InvalidFuture,
    /// The signal has more arguments than max_signal_args.
    TooManySignalArgs,
    InvalidSignalSource,
    SignalConnectionFailed,
    CallableUnavailable,
    FiberCreateFailed,
    FiberConvertFailed,
    FiberUnsupported,
} || std.Thread.SpawnError;

/// Errors from coroutine-based asynchronous resource loading.
pub const LoadThreadedError = Error || error{
    /// The resource path is empty or UTF-8 conversion failed.
    InvalidPath,
    /// ResourceLoader.loadThreadedRequest returned an error code other than .ok.
    RequestFailed,
    /// ResourceLoader.loadThreadedGetStatus returned .thread_load_invalid_resource.
    InvalidResource,
    /// ResourceLoader.loadThreadedGetStatus returned .thread_load_failed, or loadThreadedGet returned null.
    LoadFailed,
    /// The loaded resource is not the target type T (the reference has already been released automatically, with no leak).
    TypeMismatch,
    /// Loading did not finish before LoadThreadedOptions.timeout_seconds.
    TimedOut,
};

/// Progress callback for asynchronous resource loading (called on the main thread; progress is normalized to [0.0, 1.0]).
pub const LoadThreadedProgressFn = *const fn (progress: f64, user_data: ?*anyopaque) void;

/// Options for Coroutine.loadThreadedWithOptions.
pub const LoadThreadedOptions = struct {
    /// Optional Godot type_hint (UTF-8). The default empty string lets Godot choose the loader from the resource file, after which Zig downcasts exactly to T.
    type_hint: ?[]const u8 = null,
    /// Whether Godot may enable multithreaded loading for subresources.
    use_sub_threads: bool = false,
    /// Resource cache policy. Defaults to .cache_mode_reuse.
    cache_mode: ResourceLoader.CacheMode = .cache_mode_reuse,
    /// Frame clock used to poll load status.
    clock: Clock = .process,
    /// Poll interval in seconds (0 means poll every frame; NaN returns error.InvalidWaitDuration).
    poll_interval_seconds: f64 = 0.0,
    /// Optional timeout in seconds (null or +inf means no timeout; NaN returns error.InvalidWaitDuration).
    timeout_seconds: ?f64 = null,
    /// Optional main-thread progress callback, fired only when progress is first read or changes, and reporting 1.0 when loading completes.
    on_progress: ?LoadThreadedProgressFn = null,
    /// User pointer passed through to on_progress.
    progress_user_data: ?*anyopaque = null,
};

const ThreadedLoadState = enum(u8) {
    in_progress,
    loaded,
    failed,
    invalid_resource,
};

const ThreadedLoadPoll = struct {
    state: ThreadedLoadState,
    progress: ?f64 = null,
};

/// Lifecycle state of a background Future.
pub const FutureStatus = enum(u8) {
    running,
    succeeded,
    failed,
    cancelled,
};

/// Cooperative cancellation flag that a background worker can poll.
///
/// A background task cooperates with the main thread only through this flag and its own data. Godot objects, Variant,
/// Callable, and the GDExtension interface must stay on the main thread.
pub const CancelToken = struct {
    state: *anyopaque,
    is_cancelled_fn: *const fn (*anyopaque) bool,
    cancel_fn: *const fn (*anyopaque) void,

    /// Read the cancellation flag in a thread-safe way. A worker may poll it on a background thread, and the main thread may read it too.
    pub fn isCancelled(self: CancelToken) bool {
        return self.is_cancelled_fn(self.state);
    }

    /// Request cooperative cancellation in a thread-safe way. The worker still has to poll it and return promptly.
    pub fn cancel(self: CancelToken) void {
        self.cancel_fn(self.state);
    }
};

/// Background function signature for spawnBlocking, receiving the cancellation flag and the caller context.
pub fn BlockingFn(comptime T: type) type {
    return *const fn (CancelToken, ?*anyopaque) anyerror!T;
}

const FutureWaitOps = struct {
    is_ready: *const fn (*anyopaque) bool,
    retain: *const fn (*anyopaque) void,
    release: *const fn (*anyopaque) void,
    cancel: *const fn (*anyopaque) void,
};

fn FutureState(comptime T: type) type {
    return struct {
        const Self = @This();

        const Result = union(enum) {
            empty,
            value: T,
        };

        /// Written only by the worker, and read by the main thread after the status acquire.
        result: Result = .empty,
        failure: ?anyerror = null,
        status: std.atomic.Value(u8) = .init(@backingInt(FutureStatus.running)),
        cancel_requested: std.atomic.Value(bool) = .init(false),
        references: std.atomic.Value(usize) = .init(1),
        worker_thread_id: std.atomic.Value(u64) = .init(0),
        worker: BlockingFn(T),
        user_data: ?*anyopaque,
        cleanup: ?*const fn (*T) void,
        allocator: Allocator,
        thread: ?std.Thread = null,
        joined: bool = false,

        fn currentStatus(self: *const Self) FutureStatus {
            return @fromBackingInt(@intCast(self.status.load(.acquire)));
        }

        fn retain(self: *Self) void {
            _ = self.references.fetchAdd(1, .monotonic);
        }

        fn release(self: *Self) void {
            if (self.references.fetchSub(1, .acq_rel) != 1) return;
            if (self.result == .value) {
                if (self.cleanup) |cleanup| cleanup(&self.result.value);
                self.result = .empty;
            }
            self.allocator.destroy(self);
        }

        fn requestCancel(self: *Self) void {
            self.cancel_requested.store(true, .release);
        }

        fn isCancelled(self: *const Self) bool {
            return self.cancel_requested.load(.acquire);
        }

        fn token(self: *Self) CancelToken {
            return .{
                .state = @ptrCast(self),
                .is_cancelled_fn = &tokenIsCancelled,
                .cancel_fn = &tokenCancel,
            };
        }

        fn tokenIsCancelled(raw_state: *anyopaque) bool {
            const state: *Self = @ptrCast(@alignCast(raw_state));
            return state.isCancelled();
        }

        fn tokenCancel(raw_state: *anyopaque) void {
            const state: *Self = @ptrCast(@alignCast(raw_state));
            state.requestCancel();
        }

        fn run(raw_state: *Self) void {
            raw_state.worker_thread_id.store(@intCast(std.Thread.getCurrentId()), .release);
            const outcome = raw_state.worker(raw_state.token(), raw_state.user_data);

            if (raw_state.isCancelled()) {
                if (outcome) |value| {
                    raw_state.result = .{ .value = value };
                } else |_| {}
                raw_state.status.store(@backingInt(FutureStatus.cancelled), .release);
            } else {
                if (outcome) |value| {
                    raw_state.result = .{ .value = value };
                    raw_state.status.store(@backingInt(FutureStatus.succeeded), .release);
                } else |err| {
                    raw_state.failure = err;
                    raw_state.status.store(@backingInt(FutureStatus.failed), .release);
                }
            }
            // The worker reference is released only just before the worker actually exits, so the shared state stays valid
            // during shutdown joins and main-thread polling.
            raw_state.release();
        }
    };
}

fn futureOps(comptime T: type) FutureWaitOps {
    const State = FutureState(T);
    const Ops = struct {
        fn isReady(raw_state: *anyopaque) bool {
            const state: *State = @ptrCast(@alignCast(raw_state));
            return state.currentStatus() != .running;
        }

        fn retain(raw_state: *anyopaque) void {
            const state: *State = @ptrCast(@alignCast(raw_state));
            state.retain();
        }

        fn release(raw_state: *anyopaque) void {
            const state: *State = @ptrCast(@alignCast(raw_state));
            state.release();
        }

        fn cancel(raw_state: *anyopaque) void {
            const state: *State = @ptrCast(@alignCast(raw_state));
            state.requestCancel();
        }
    };
    return .{
        .is_ready = &Ops.isReady,
        .retain = &Ops.retain,
        .release = &Ops.release,
        .cancel = &Ops.cancel,
    };
}

/// Cross-thread completion handle. A Future does not destroy itself automatically; the caller should call
/// deinit when it is no longer needed. A waiting task keeps an extra shared-state reference, so releasing the Future early does not
/// let the worker or the main-thread wait slot access dangling memory.
pub fn Future(comptime T: type) type {
    return struct {
        const Self = @This();
        const State = FutureState(T);

        pub const ResultType = T;
        pub const StateType = State;

        state: ?*State = null,

        /// Copy a Future handle and increment the shared-state reference.
        pub fn clone(self: *const Self) Self {
            const state = self.state orelse return .{};
            state.retain();
            return .{ .state = state };
        }

        /// Release the user handle reference. Worker, Scheduler, and waitFuture references are unaffected.
        pub fn deinit(self: *Self) void {
            const state = self.state orelse return;
            self.state = null;
            state.release();
        }

        /// Abandon the result, request cooperative cancellation of the worker, and then release the user handle reference.
        pub fn abandon(self: *Self) void {
            if (self.state) |state| state.requestCancel();
            self.deinit();
        }

        /// Request cooperative cancellation of the worker.
        pub fn cancel(self: *const Self) bool {
            const state = self.state orelse return false;
            if (state.currentStatus() != .running) return false;
            state.requestCancel();
            return true;
        }

        pub fn status(self: *const Self) FutureStatus {
            const state = self.state orelse return .cancelled;
            return state.currentStatus();
        }

        pub fn isReady(self: *const Self) bool {
            return self.status() != .running;
        }

        pub fn isCancelled(self: *const Self) bool {
            const state = self.state orelse return true;
            return state.currentStatus() == .cancelled or state.isCancelled();
        }

        pub fn isFailed(self: *const Self) bool {
            return self.status() == .failed;
        }

        /// Return a copy of the result on success. Use take to transfer ownership.
        pub fn result(self: *const Self) ?T {
            const state = self.state orelse return null;
            if (state.currentStatus() != .succeeded) return null;
            return switch (state.result) {
                .empty => null,
                .value => |value| value,
            };
        }

        /// Move the result only on the main thread after the Future completes. The caller takes over the returned borrow,
        /// and the shared state no longer runs the cleanup hook for that result.
        pub fn take(self: *const Self) ?T {
            const state = self.state orelse return null;
            if (state.currentStatus() != .succeeded) return null;
            return switch (state.result) {
                .empty => null,
                .value => |value| blk: {
                    state.result = .empty;
                    break :blk value;
                },
            };
        }

        pub fn errorValue(self: *const Self) ?anyerror {
            const state = self.state orelse return null;
            if (state.currentStatus() != .failed) return null;
            return state.failure;
        }

        /// Return the worker thread id. Returns null if the Future has not completed or the worker has not started.
        pub fn workerThreadId(self: *const Self) ?u64 {
            const state = self.state orelse return null;
            const id = state.worker_thread_id.load(.acquire);
            return if (id == 0) null else id;
        }
    };
}

/// A task handle uses a slot index and a generation, so an old handle cannot operate on a new task.
pub const TaskHandle = struct {
    scheduler: ?*Scheduler = null,
    index: u16 = 0,
    generation: u32 = 0,

    /// Cancel the task. Repeated cancellation and completed tasks safely return false.
    pub fn cancel(self: TaskHandle) bool {
        const scheduler = self.scheduler orelse return false;
        return scheduler.cancel(self);
    }

    /// Return whether the handle still refers to the task currently in the slot.
    pub fn isValid(self: TaskHandle) bool {
        const scheduler = self.scheduler orelse return false;
        return scheduler.isCurrent(self);
    }

    /// Return whether the task has ended, including completion, cancellation, and connection failure.
    pub fn isDone(self: TaskHandle) bool {
        const scheduler = self.scheduler orelse return true;
        const idx = scheduler.currentIndex(self) orelse return true;
        return switch (scheduler.slot_states[idx]) {
            .done, .cancelled, .failed => true,
            else => false,
        };
    }

    /// Return whether the task was cancelled, or cancelled because its lifetime ended.
    pub fn isCancelled(self: TaskHandle) bool {
        const scheduler = self.scheduler orelse return false;
        const idx = scheduler.currentIndex(self) orelse return false;
        return scheduler.slot_states[idx] == .cancelled;
    }

    /// Return whether the task failed because connecting the waited signal failed.
    pub fn isFailed(self: TaskHandle) bool {
        const scheduler = self.scheduler orelse return false;
        const idx = scheduler.currentIndex(self) orelse return false;
        return scheduler.slot_states[idx] == .failed;
    }

    /// Two handles are equal if and only if they still point at the same scheduler slot generation.
    pub fn eql(self: TaskHandle, other: TaskHandle) bool {
        return self.scheduler == other.scheduler and self.index == other.index and self.generation == other.generation;
    }
};

/// Wait description. After construction, the task slot keeps an owned copy of the signal name, so the task callback does not need to free it manually.
pub const WaitSpec = struct {
    kind: Kind = .immediate,
    inner_kind: Kind = .immediate,
    clock: Clock = .process,
    seconds: f64 = 0,
    frames: u32 = 0,
    timeout_seconds: f64 = 0,
    timeout_clock: Clock = .process,
    emitter: ?*Object = null,
    emitter_id: u64 = 0,
    signal_name: StringName = .empty,
    signal_name_owned: bool = false,
    future_state: ?*anyopaque = null,
    future_ops: ?FutureWaitOps = null,
    future_ref_held: bool = false,
    children: [max_group_tasks]TaskHandle = undefined,
    child_count: usize = 0,
    cancel_remaining: bool = true,
    /// Problem found during construction. The constructor cannot return an error (a state-machine step returns the description directly), so it is reported when suspending.
    invalid: ?Error = null,

    /// Wait kind. timeout stores the inner wait kind in inner_kind.
    pub const Kind = enum {
        immediate,
        seconds,
        process_frame,
        physics_frame,
        frames,
        signal,
        all,
        any,
        timeout,
        future,
    };

    /// Release a signal name created by waitSignal but not yet handed to the scheduler.
    pub fn deinit(self: *WaitSpec) void {
        if (self.signal_name_owned) {
            self.signal_name.deinit();
            self.signal_name = .empty;
            self.signal_name_owned = false;
        }
        if (self.future_ref_held) {
            if (self.future_state) |state| {
                if (self.future_ops) |ops| ops.release(state);
            }
            self.future_state = null;
            self.future_ops = null;
            self.future_ref_held = false;
        }
    }
};

/// Task step function. State should be stored in the struct pointed to by TaskContext.userData().
pub const TaskStepFn = *const fn (*TaskContext) TaskResult;

/// Task step return value.
pub const TaskResult = union(enum) {
    done,
    /// Stay ready, and call the task again on the next matching frame.
    again,
    wait: WaitSpec,
};

/// Execution context of a task callback.
pub const TaskContext = struct {
    scheduler: *Scheduler,
    handle: TaskHandle,
    user_data: ?*anyopaque,
    delta_seconds: f64,
    clock: Clock,
    signal_values: []const Variant,
    timed_out: bool,

    /// Pointer to the task's user state.
    pub fn userData(self: *const TaskContext) ?*anyopaque {
        return self.user_data;
    }

    /// Current frame delta. When resumed by a signal, this is the delta of the frame before the signal fired.
    pub fn delta(self: *const TaskContext) f64 {
        return self.delta_seconds;
    }

    /// Clock of the current resume.
    pub fn currentClock(self: *const TaskContext) Clock {
        return self.clock;
    }

    /// Get the arguments copied by this waitSignal. The returned Variants are valid only during the current callback,
    /// and the task must not save their addresses.
    pub fn signalArgs(self: *const TaskContext) []const Variant {
        return self.signal_values;
    }

    /// Return whether this resume was triggered by timeout expiration.
    pub fn didTimeout(self: *const TaskContext) bool {
        return self.timed_out;
    }

    /// Cancel this task from inside the task, commonly used when a state-machine condition no longer holds.
    pub fn cancelSelf(self: *const TaskContext) void {
        _ = self.scheduler.cancel(self.handle);
    }
};

/// Wait until the selected clock has accumulated the given number of seconds. Negative values are treated as 0, and positive infinity waits until the task is cancelled.
pub fn waitSeconds(seconds: f64, clock: Clock) WaitSpec {
    return .{
        .kind = .seconds,
        .clock = clock,
        // Negative values are treated as 0. NaN is a caller computation error and must not be treated as 0.
        .seconds = @max(seconds, 0),
        .invalid = if (std.math.isNan(seconds)) error.InvalidWaitDuration else null,
    };
}

/// Wait for one ordinary process frame.
pub fn waitProcessFrame() WaitSpec {
    return .{ .kind = .process_frame, .clock = .process, .frames = 1 };
}

/// Wait for one physics frame.
pub fn waitPhysicsFrame() WaitSpec {
    return .{ .kind = .physics_frame, .clock = .physics, .frames = 1 };
}

/// Wait for a given number of frames.
pub fn waitFrames(frames: u32, clock: Clock) WaitSpec {
    return .{ .kind = .frames, .clock = clock, .frames = frames };
}

/// Wait for any Godot signal. The function copies the StringName, and the caller keeps ownership of the original value.
pub fn waitSignal(emitter: anytype, signal_name: StringName) WaitSpec {
    const object = asObject(emitter) orelse return .{ .kind = .signal, .invalid = error.InvalidSignalSource };
    return .{
        .kind = .signal,
        .emitter = object,
        .emitter_id = object.getInstanceId(),
        .signal_name = StringName.copy(signal_name),
        .signal_name_owned = true,
    };
}

/// Build a wait from a compile-time signal type, suitable for signals declared in generated bindings.
pub fn waitTypedSignal(emitter: anytype, comptime SignalType: type) WaitSpec {
    return waitSignal(emitter, StringName.fromSignal(SignalType));
}

// Coroutine methods have the same names as the module-level constructors. Use aliases so Zig does not
// resolve a constructor without self as a member function of the struct itself.
const makeWaitSeconds = waitSeconds;
const makeWaitProcessFrame = waitProcessFrame;
const makeWaitPhysicsFrame = waitPhysicsFrame;
const makeWaitFrames = waitFrames;
const makeWaitSignal = waitSignal;
const makeWaitTypedSignal = waitTypedSignal;
const makeWaitAll = waitAll;
const makeWaitAny = waitAny;
const makeWaitTimeout = waitTimeout;

/// Wait for a background Future to complete. The call keeps a shared-state reference for the wait slot, so the caller
/// can call Future.deinit() immediately without affecting the worker or the main-thread resume.
pub fn waitFuture(future: anytype) WaitSpec {
    const FutureType = @TypeOf(future);
    const ValueType = switch (@typeInfo(FutureType)) {
        .pointer => std.meta.Child(FutureType),
        else => FutureType,
    };
    if (!@hasDecl(ValueType, "ResultType") or !@hasField(ValueType, "state")) {
        @compileError("gdzig.async.waitFuture requires Future(T) or *Future(T)");
    }
    const state = future.state orelse return .{ .kind = .future, .invalid = error.InvalidFuture };
    const T = ValueType.ResultType;
    const ops = futureOps(T);
    ops.retain(@ptrCast(state));
    return .{
        .kind = .future,
        .future_state = @ptrCast(state),
        .future_ops = ops,
        .future_ref_held = true,
    };
}

/// Wait for all child tasks to finish. An empty list completes immediately; exceeding max_group_tasks reports an error when suspending.
pub fn waitAll(handles: []const TaskHandle) WaitSpec {
    return waitGroup(.all, handles);
}

/// Wait for any child task to finish. An empty list or exceeding max_group_tasks reports an error when suspending.
pub fn waitAny(handles: []const TaskHandle) WaitSpec {
    if (handles.len == 0) return .{ .kind = .any, .invalid = error.EmptyGroup };
    return waitGroup(.any, handles);
}

fn waitGroup(kind: WaitSpec.Kind, handles: []const TaskHandle) WaitSpec {
    if (handles.len > max_group_tasks) return .{ .kind = kind, .invalid = error.TooManyChildren };
    var result: WaitSpec = .{ .kind = kind, .child_count = handles.len };
    for (handles, 0..) |handle, index| result.children[index] = handle;
    return result;
}

/// Add a timeout to a wait. The timeout is measured with ordinary process frames, while the inner wait keeps
/// its own physics or process frame clock. Nested timeouts use the shorter one; positive infinity means no timeout.
pub fn waitTimeout(inner: WaitSpec, seconds: f64) WaitSpec {
    var result = inner;
    if (std.math.isNan(seconds)) result.invalid = error.InvalidWaitDuration;
    const limit = @max(seconds, 0);
    if (inner.kind == .timeout) {
        result.timeout_seconds = @min(inner.timeout_seconds, limit);
        return result;
    }
    result.inner_kind = inner.kind;
    result.kind = .timeout;
    result.timeout_seconds = limit;
    result.timeout_clock = .process;
    return result;
}

const CallbackKind = enum {
    process_tick,
    physics_tick,
    task_signal,
    owner_exit,
};

const CallbackData = struct {
    scheduler: *Scheduler,
    index: u16 = 0,
    generation: u32 = 0,
    kind: CallbackKind,
};

const OwnerInfo = struct {
    object: ?*Object = null,
    object_id: u64 = 0,
    node: ?*Node = null,
    node_seen_inside: bool = false,
};

const TaskSlot = struct {
    callback: ?TaskStepFn = null,
    user_data: ?*anyopaque = null,
    owner: OwnerInfo = .{},
    wait: WaitSpec = .{},
    signal_callable: ?Callable = null,
    signal_connected: bool = false,
    signal_data: CallbackData = undefined,
    signal_fired: bool = false,
    signal_args: [max_signal_args]Variant = undefined,
    signal_arg_count: usize = 0,
    /// Error from the suspend phase, delivered to the coroutine on the next resume.
    wait_error: ?Error = null,
    timed_out: bool = false,
    owner_callable: ?Callable = null,
    owner_connected: bool = false,
    owner_data: CallbackData = undefined,
    /// Runtime object of a stackful coroutine task. Ordinary state-machine tasks leave this empty.
    fiber: ?*FiberTask = null,
};

const BackgroundOps = struct {
    is_ready: *const fn (*anyopaque) bool,
    cancel: *const fn (*anyopaque) void,
    join: *const fn (*anyopaque) void,
    release: *const fn (*anyopaque) void,
};

const BackgroundSlot = struct {
    state: ?*anyopaque = null,
    ops: ?BackgroundOps = null,
    active: bool = false,
};

fn backgroundOps(comptime T: type) BackgroundOps {
    const State = FutureState(T);
    const Ops = struct {
        fn isReady(raw_state: *anyopaque) bool {
            const state: *State = @ptrCast(@alignCast(raw_state));
            return state.currentStatus() != .running;
        }

        fn cancel(raw_state: *anyopaque) void {
            const state: *State = @ptrCast(@alignCast(raw_state));
            state.requestCancel();
        }

        fn join(raw_state: *anyopaque) void {
            const state: *State = @ptrCast(@alignCast(raw_state));
            if (state.joined) return;
            if (state.thread) |thread| {
                thread.join();
                state.thread = null;
            }
            state.joined = true;
        }

        fn release(raw_state: *anyopaque) void {
            const state: *State = @ptrCast(@alignCast(raw_state));
            state.release();
        }
    };
    return .{
        .is_ready = &Ops.isReady,
        .cancel = &Ops.cancel,
        .join = &Ops.join,
        .release = &Ops.release,
    };
}

/// Compact SoA metadata needed to advance waits each frame on the hot path, separated from cold data (16 Variant/Handle slots) to improve L1 locality.
const HotWait = struct {
    kind: WaitSpec.Kind = .immediate,
    inner_kind: WaitSpec.Kind = .immediate,
    clock: Clock = .process,
    timeout_clock: Clock = .process,
    /// Absolute due frame number (used by waitProcessFrame/waitPhysicsFrame/waitFrames, O(1) comparison with no decrement write-back).
    target_frame: u64 = 0,
    /// Absolute due time of a seconds wait, used to filter candidate tasks in batches by clock.
    deadline: f64 = 0,
    timeout_seconds: f64 = 0,
    group_pending_mask: u16 = 0,
    group_same_scheduler: bool = false,
    group_checked_seq: u64 = 0,
};

/// Within one clock, a bitmap first stores the earliest batch of tasks that are due at the same time. Other tasks record only
/// a conservative lower bound. When a high-frequency task suspends again every frame, the HotWait of long-wait slots does not need to be read repeatedly.
/// Frame numbers and seconds share the same grouping logic, while comparisons still use their own original types and absolute due values.
fn DeadlineBucket(comptime field: []const u8) type {
    const Time = @FieldType(HotWait, field);
    return struct {
        const Self = @This();

        const never = if (Time == f64) std.math.inf(Time) else std.math.maxInt(Time);
        first: Time = never,
        first_mask: u64 = 0,
        later: Time = never,
        later_mask: u64 = 0,

        inline fn add(self: *Self, bit: u64, at: Time) void {
            // first is never greater than later. When an earlier task is inserted, the old first batch can be merged back into the remainder in one step.
            if (at < self.first) {
                self.later = self.first;
                self.later_mask |= self.first_mask;
                self.first = at;
                self.first_mask = bit;
            } else if (at == self.first) {
                self.first_mask |= bit;
            } else {
                if (at < self.later) self.later = at;
                self.later_mask |= bit;
            }
        }

        inline fn remove(self: *Self, keep: u64) void {
            // Cancellation only clears a bit and does not recompute the minimum. An old lower bound can cause at most one early check and never delays a wake.
            self.first_mask &= keep;
            self.later_mask &= keep;
        }

        inline fn due(self: *Self, now: Time, waits: *const [default_max_tasks]HotWait) u64 {
            if (!(now >= self.first)) return 0;
            var ready = self.first_mask;
            self.first_mask = 0;
            // Before the next bound, the remainder can still be skipped as a batch. Raise its lower bound to the first bound and keep the later bound:
            // a task suspended at exactly the same time next can join the first batch, and the existing remainder is also checked at that time.
            self.first = self.later;
            if (now >= self.later) {
                var bits = self.later_mask;
                self.* = .{};
                while (bits != 0) {
                    const idx: u6 = @intCast(@ctz(bits));
                    bits &= bits - 1;
                    const bit = @as(u64, 1) << idx;
                    const at = @field(waits[idx], field);
                    if (now >= at) ready |= bit else self.add(bit, at);
                }
            }
            return ready;
        }
    };
}

/// Fixed-capacity main-thread task scheduler.
///
/// The scheduler address must stay stable while connections exist. It is usually stored in extension global state or
/// in a fixed field of an extension class instance, and shutdown is called on exit.
pub const Scheduler = struct {
    const max_pooled_fibers: usize = 16;

    comptime {
        std.debug.assert(default_max_tasks == 64 and default_max_background_tasks == 64 and max_group_tasks == 16);
    }

    tree: ?*SceneTree = null,
    tree_id: u64 = 0,
    /// 64-bit hardware bitmaps: use @ctz to locate free, active, ready, waiting, owner, and background slots in O(1), avoiding idle scans.
    free_mask: u64 = std.math.maxInt(u64),
    terminal_mask: u64 = 0,
    active_mask: u64 = 0,
    ready_mask: u64 = 0,
    waiting_mask: u64 = 0,
    /// Bucketed wait bitmaps: separate pure timers, pure frame counts, pure group waits, and compound/signal/Future waits for O(1) skipping.
    timers: [2]DeadlineBucket("deadline") = @splat(.{}),
    frames: [2]DeadlineBucket("target_frame") = @splat(.{}),
    group_wait_mask: u64 = 0,
    other_wait_mask: u64 = 0,
    /// When the inner frame or timer and the timeout belong to the same clock, the other clock does not need to poll slot by slot.
    timeout_mask: [2]u64 = .{ 0, 0 },
    owner_mask: u64 = 0,
    signal_wait_mask: u64 = 0,
    bg_active_mask: u64 = 0,
    /// Monotonic clocks and the nearest due bound: when this frame does not cross the nearest bound, skip all pure timer/pure frame wait slots in O(1).
    clock_time: [2]f64 = .{ 0.0, 0.0 },
    clock_frame: [2]u64 = .{ 0, 0 },

    /// Incremented whenever a task ends, so waitAll/waitAny can skip the whole batch in O(1) on frames where no child task ends.
    finish_seq: u64 = 1,
    group_checked_seq: u64 = 0,
    group_cross_sched_mask: u64 = 0,
    /// Compact hot arrays (the whole table stays in L1), avoiding a walk across ~1 KiB cold TaskSlot structs every frame.
    slot_states: [default_max_tasks]TaskState = @splat(.free),
    generations: [default_max_tasks]u32 = @splat(1),
    ready_epochs: [default_max_tasks]u64 = @splat(0),
    hot_wait: [default_max_tasks]HotWait = @splat(.{}),
    slots: [default_max_tasks]TaskSlot = undefined,
    background: [default_max_background_tasks]BackgroundSlot = undefined,
    next_slot: usize = 0,
    /// The default allocator of FutureState is the thread-safe smp_allocator. Tests and hosts can
    /// replace it before starting workers, so leaks of external Future handles can be detected.
    background_allocator: Allocator = std.heap.smp_allocator,
    active_count: usize = 0,
    epoch: u64 = 0,
    closed: bool = false,
    in_tick: bool = false,
    current_clock: Clock = .process,
    current_delta: f64 = 0,
    process_callable: ?Callable = null,
    physics_callable: ?Callable = null,
    process_connected: bool = false,
    physics_connected: bool = false,
    process_data: CallbackData = undefined,
    physics_data: CallbackData = undefined,
    /// The Fiber currently executing, non-null only during a main-thread tick.
    current_fiber: ?*FiberTask = null,
    /// Pool of idle Fibers with the default stack size, removing the OS stack allocation and free cost of frequent spawn calls.
    fiber_pool_head: ?*FiberTask = null,
    fiber_pool_count: usize = 0,

    /// Initialize the scheduler. tree may be null; the empty-tree mode supports only manual ticks and is suitable for unit tests.
    pub fn init(tree: ?*SceneTree) Scheduler {
        var scheduler: Scheduler = .{ .tree = tree };
        for (&scheduler.slots) |*slot| slot.* = .{};
        for (&scheduler.background) |*slot| slot.* = .{};
        if (tree) |scene_tree| scheduler.tree_id = scene_tree.getInstanceId();
        scheduler.process_data = .{ .scheduler = &scheduler, .kind = .process_tick };
        scheduler.physics_data = .{ .scheduler = &scheduler, .kind = .physics_tick };
        // The return value copies the scheduler, so callback contexts cannot keep this temporary address. attach
        // rewrites the scheduler pointer of both contexts before the real connection.
        scheduler.process_data.scheduler = undefined;
        scheduler.physics_data.scheduler = undefined;
        return scheduler;
    }

    inline fn clearWaitBucketBits(self: *Scheduler, index: u6, keep: u64) void {
        // Remove directionally according to the type at suspend time. Even if a failed suspend has already cleaned the cold slot, HotWait still records the original type.
        const hw = &self.hot_wait[index];
        switch (hw.kind) {
            .seconds => self.timers[@backingInt(hw.clock)].remove(keep),
            .frames, .process_frame, .physics_frame => self.frames[@backingInt(hw.clock)].remove(keep),
            .all, .any => {
                self.group_wait_mask &= keep;
                self.group_cross_sched_mask &= keep;
            },
            .timeout, .signal, .future => {
                self.timeout_mask[0] &= keep;
                self.timeout_mask[1] &= keep;
                self.other_wait_mask &= keep;
                self.signal_wait_mask &= keep;
            },
            .immediate => {},
        }
    }

    inline fn setSlotState(self: *Scheduler, index: u6, new_state: TaskState) void {
        const prev = self.slot_states[index];
        if (prev == new_state) return;
        const bit: u64 = @as(u64, 1) << index;
        const inv = ~bit;
        self.slot_states[index] = new_state;
        switch (prev) {
            .free => self.free_mask &= inv,
            .ready => {
                self.active_mask &= inv;
                self.ready_mask &= inv;
            },
            .waiting => {
                self.active_mask &= inv;
                self.waiting_mask &= inv;
                self.clearWaitBucketBits(index, inv);
            },
            .running => self.active_mask &= inv,
            .done, .cancelled, .failed => self.terminal_mask &= inv,
        }
        switch (new_state) {
            .free => self.free_mask |= bit,
            .ready => {
                self.active_mask |= bit;
                self.ready_mask |= bit;
            },
            .waiting => {
                self.active_mask |= bit;
                self.waiting_mask |= bit;
            },
            .running => self.active_mask |= bit,
            .done, .cancelled, .failed => self.terminal_mask |= bit,
        }
    }

    /// Call after the scheduler has been placed at its final address, to fix internal callback contexts and connect frame signals.
    pub fn attach(self: *Scheduler, tree: ?*SceneTree) Error!void {
        if (self.closed) return error.SchedulerClosed;
        if (tree) |scene_tree| {
            self.tree = scene_tree;
            self.tree_id = scene_tree.getInstanceId();
        }
        self.process_data = .{ .scheduler = self, .kind = .process_tick };
        self.physics_data = .{ .scheduler = self, .kind = .physics_tick };
        if (self.tree == null) return;
        if (self.process_connected and self.physics_connected) return;

        const scene_tree = self.tree.?;
        if (!isObjectIdValid(self.tree_id)) return error.InvalidSignalSource;

        if (!self.process_connected) {
            self.process_callable = try makeCallable(&self.process_data, self.tree_id);
            const signal_name = StringName.fromSignal(SceneTree.ProcessFrame);
            const result = gdzig.class.Object.upcast(scene_tree).connectRaw(signal_name, self.process_callable.?, .{});
            if (result != .ok) {
                self.process_callable.?.deinit();
                self.process_callable = null;
                return error.SignalConnectionFailed;
            }
            self.process_connected = true;
        }

        if (!self.physics_connected) {
            self.physics_callable = makeCallable(&self.physics_data, self.tree_id) catch |err| {
                self.disconnectFrameSignals();
                return err;
            };
            const signal_name = StringName.fromSignal(SceneTree.PhysicsFrame);
            const result = gdzig.class.Object.upcast(scene_tree).connectRaw(signal_name, self.physics_callable.?, .{});
            if (result != .ok) {
                self.physics_callable.?.deinit();
                self.physics_callable = null;
                self.disconnectFrameSignals();
                return error.SignalConnectionFailed;
            }
            self.physics_connected = true;
        }
    }

    /// Start a task. The task is not reentered in this function; the first execution happens on the next tick.
    pub fn start(self: *Scheduler, owner: anytype, callback: TaskStepFn, user_data: ?*anyopaque) Error!TaskHandle {
        if (self.closed) return error.SchedulerClosed;
        if (self.tree != null and (!self.process_connected or !self.physics_connected)) {
            try self.attach(self.tree);
        }

        const mask = if (self.free_mask != 0)
            self.free_mask
        else if (self.terminal_mask != 0)
            self.terminal_mask
        else
            return error.NoFreeTaskSlot;
        const rot: u6 = @intCast(self.next_slot & 63);
        const offset: u6 = @intCast(@ctz(std.math.rotr(u64, mask, rot)));
        const index: u6 = rot +% offset;
        self.next_slot = (@as(usize, index) + 1) & 63;

        var slot = &self.slots[index];
        var next_gen = self.generations[index] +% 1;
        if (next_gen == 0) next_gen = 1;
        self.generations[index] = next_gen;
        self.setSlotState(index, .ready);
        self.ready_epochs[index] = if (self.in_tick) self.epoch else 0;
        slot.callback = callback;
        slot.user_data = user_data;
        // Reset only the WaitSpec header fields, avoiding a zero-fill of the 256B children array on every start.
        slot.wait.kind = .immediate;
        slot.wait.inner_kind = .immediate;
        slot.wait.signal_name_owned = false;
        slot.wait.future_ref_held = false;
        slot.wait.child_count = 0;
        slot.wait.invalid = null;
        slot.signal_connected = false;
        slot.signal_callable = null;
        slot.owner_connected = false;
        slot.owner_callable = null;
        slot.signal_fired = false;
        slot.signal_arg_count = 0;
        slot.wait_error = null;
        slot.timed_out = false;
        slot.fiber = null;
        self.active_count += 1;

        if (comptime @typeInfo(@TypeOf(owner)) != .null) {
            slot.owner = .{};
            if (ownerObject(owner)) |object| {
                slot.owner.object = object;
                slot.owner.object_id = object.getInstanceId();
                if (!isObjectIdValid(slot.owner.object_id)) {
                    self.finishSlot(index, .cancelled);
                    return error.InvalidSignalSource;
                }
                self.owner_mask |= @as(u64, 1) << index;
                if (gdzig.class.downcast(*Node, object)) |node| {
                    slot.owner.node = node;
                    slot.owner.node_seen_inside = node.isInsideTree();
                    slot.owner_data = .{ .scheduler = self, .index = index, .generation = next_gen, .kind = .owner_exit };
                    slot.owner_callable = makeCallable(&slot.owner_data, slot.owner.object_id) catch |err| {
                        self.finishSlot(index, .failed);
                        return err;
                    };
                    const signal_name = StringName.fromSignal(Node.TreeExiting);
                    const result = object.connectRaw(signal_name, slot.owner_callable.?, .{ .flags = @bitCast(Object.ConnectFlags{ .connect_one_shot = true }) });
                    if (result == .ok) {
                        slot.owner_connected = true;
                    } else {
                        slot.owner_callable.?.deinit();
                        slot.owner_callable = null;
                    }
                }
            }
        }

        return .{ .scheduler = self, .index = index, .generation = next_gen };
    }

    /// The background function handles only its own data and must not access engine interfaces. The main thread checks the result
    /// on the next tick and resumes waitFuture tasks that are ready.
    pub fn spawnBlocking(
        self: *Scheduler,
        comptime T: type,
        worker: BlockingFn(T),
        user_data: ?*anyopaque,
    ) Error!Future(T) {
        return self.spawnBlockingWithCleanup(T, worker, user_data, null);
    }

    /// Background worker variant with a result cleanup hook. If the Future is abandoned and the result was not taken,
    /// the cleanup hook runs on the main thread when the shared state is released for the last time.
    pub fn spawnBlockingWithCleanup(
        self: *Scheduler,
        comptime T: type,
        worker: BlockingFn(T),
        user_data: ?*anyopaque,
        cleanup: ?*const fn (*T) void,
    ) Error!Future(T) {
        if (self.closed) return error.SchedulerClosed;
        try self.attach(self.tree);
        if (self.bg_active_mask != 0) self.pollBackground();

        const free_bg = ~self.bg_active_mask;
        if (free_bg == 0) return error.NoFreeBackgroundSlot;
        const index: u6 = @intCast(@ctz(free_bg));
        const State = FutureState(T);
        const future_state = self.background_allocator.create(State) catch return error.OutOfMemory;
        future_state.* = .{
            .worker = worker,
            .user_data = user_data,
            .cleanup = cleanup,
            .allocator = self.background_allocator,
        };

        // The user, the Scheduler slot, and the worker each hold one reference.
        future_state.retain();
        future_state.retain();
        self.background[index] = .{
            .state = @ptrCast(future_state),
            .ops = backgroundOps(T),
            .active = true,
        };
        self.bg_active_mask |= @as(u64, 1) << index;

        const thread = std.Thread.spawn(.{}, State.run, .{future_state}) catch |err| {
            self.background[index] = .{};
            self.bg_active_mask &= ~(@as(u64, 1) << index);
            future_state.release();
            future_state.release();
            future_state.release();
            return err;
        };
        future_state.thread = thread;
        return .{ .state = future_state };
    }

    /// Cancel a task.
    pub fn cancel(self: *Scheduler, handle: TaskHandle) bool {
        const idx = self.currentIndex(handle) orelse return false;
        if ((self.active_mask & (@as(u64, 1) << idx)) == 0) return false;
        self.finishSlot(idx, .cancelled);
        return true;
    }

    /// Cancel every task with the same owner. Use the ObjectDB id, and do not dereference an invalid object.
    pub fn cancelOwner(self: *Scheduler, owner: anytype) usize {
        const object = ownerObject(owner) orelse return 0;
        const object_id = object.getInstanceId();
        var cancelled: usize = 0;
        var bits = self.owner_mask;
        while (bits != 0) {
            const idx: u6 = @intCast(@ctz(bits));
            bits &= bits - 1;
            if ((self.active_mask & (@as(u64, 1) << idx)) == 0) continue;
            if (self.slots[idx].owner.object_id != object_id) continue;
            self.finishSlot(idx, .cancelled);
            cancelled += 1;
        }
        return cancelled;
    }

    /// Cancel a group of tasks.
    pub fn cancelMany(self: *Scheduler, handles: []const TaskHandle) usize {
        var cancelled: usize = 0;
        for (handles) |handle| {
            if (self.cancel(handle)) cancelled += 1;
        }
        return cancelled;
    }

    /// Drive an ordinary process frame. An external main loop may call this manually.
    pub inline fn tickProcess(self: *Scheduler, delta_seconds: f64) void {
        self.tick(.process, @max(delta_seconds, 0));
    }

    /// Drive a physics frame. An external main loop may call this manually.
    pub inline fn tickPhysics(self: *Scheduler, delta_seconds: f64) void {
        self.tick(.physics, @max(delta_seconds, 0));
    }

    /// Number of currently active tasks.
    pub fn activeTaskCount(self: *const Scheduler) usize {
        return self.active_count;
    }

    /// Number of background workers still managed by the Scheduler. A worker that has finished but has not yet been
    /// polled on the main thread is still counted until join completes and releases the background slot.
    pub fn activeBackgroundTaskCount(self: *const Scheduler) usize {
        return @popCount(self.bg_active_mask);
    }

    /// Whether the scheduler is already shut down.
    pub fn isClosed(self: *const Scheduler) bool {
        return self.closed;
    }

    /// Disconnect every Godot connection and release Callables, Variants, and StringNames stored in slots.
    /// The function is idempotent and can be called repeatedly on normal exit and hot-reload cleanup paths.
    pub fn shutdown(self: *Scheduler) void {
        if (self.closed) return;
        self.closed = true;
        var bits = self.active_mask;
        while (bits != 0) {
            const idx: u6 = @intCast(@ctz(bits));
            bits &= bits - 1;
            if ((self.active_mask & (@as(u64, 1) << idx)) != 0) {
                self.finishSlot(idx, .cancelled);
            }
        }
        self.drainFiberPool();
        self.shutdownBackground();
        self.disconnectFrameSignals();
        self.tree = null;
        self.tree_id = 0;
    }

    fn drainFiberPool(self: *Scheduler) void {
        while (self.fiber_pool_head) |task| {
            self.fiber_pool_head = task.pool_next;
            task.pool_next = null;
            task.pooled = false;
            if (self.fiber_pool_count > 0) self.fiber_pool_count -= 1;
            task.destroyNow();
        }
    }

    /// Settle old state and reopen the scheduler, for GDExtension reentrant initialization.
    pub fn reset(self: *Scheduler) void {
        if (self.in_tick or self.current_fiber != null) {
            std.log.warn("gdzig.async: cannot reset Scheduler during an active tick or Fiber callback", .{});
            return;
        }
        self.resetInPlace();
    }

    noinline fn resetInPlace(self: *Scheduler) void {
        comptime std.debug.assert(@typeInfo(Scheduler).@"struct".field_names.len == 43);
        self.shutdown();
        self.tree = null;
        self.tree_id = 0;
        self.free_mask = std.math.maxInt(u64);
        self.terminal_mask = 0;
        self.active_mask = 0;
        self.ready_mask = 0;
        self.waiting_mask = 0;
        self.timers = @splat(.{});
        self.frames = @splat(.{});
        self.timeout_mask = .{ 0, 0 };
        self.group_wait_mask = 0;
        self.other_wait_mask = 0;
        self.owner_mask = 0;
        self.signal_wait_mask = 0;
        self.bg_active_mask = 0;
        self.clock_time = .{ 0.0, 0.0 };
        self.clock_frame = .{ 0, 0 };

        self.finish_seq = 1;
        self.group_checked_seq = 0;
        self.group_cross_sched_mask = 0;
        self.slot_states = @splat(.free);
        self.generations = @splat(1);
        self.ready_epochs = @splat(0);
        self.hot_wait = @splat(.{});
        for (&self.slots) |*slot| slot.* = .{};
        for (&self.background) |*slot| slot.* = .{};
        self.next_slot = 0;
        self.background_allocator = std.heap.smp_allocator;
        self.active_count = 0;
        self.epoch = 0;
        self.closed = false;
        self.in_tick = false;
        self.current_clock = .process;
        self.current_delta = 0;
        self.process_callable = null;
        self.physics_callable = null;
        self.process_connected = false;
        self.physics_connected = false;
        self.process_data = .{ .scheduler = undefined, .kind = .process_tick };
        self.physics_data = .{ .scheduler = undefined, .kind = .physics_tick };
        self.current_fiber = null;
        self.fiber_pool_head = null;
        self.fiber_pool_count = 0;
    }

    /// deinit is an alias of shutdown, convenient for stack scopes.
    pub fn deinit(self: *Scheduler) void {
        self.shutdown();
    }

    /// Read the task state of the current handle.
    pub fn state(self: *const Scheduler, handle: TaskHandle) ?TaskState {
        const idx = self.currentIndex(handle) orelse return null;
        return self.slot_states[idx];
    }

    inline fn tick(self: *Scheduler, clock: Clock, delta_seconds: f64) void {
        if (self.closed or self.in_tick) return;
        self.epoch +%= 1;
        if (self.epoch == 0) self.epoch = 1;
        const ci: usize = @backingInt(clock);
        self.clock_time[ci] += delta_seconds;
        self.clock_frame[ci] +%= 1;
        if ((self.active_mask | self.bg_active_mask) == 0) return;

        self.current_clock = clock;
        self.current_delta = delta_seconds;
        // A pure clock wait that is not yet due does not need to enter the scheduling loop. Any other source that may produce a callback
        // must be ruled out first, especially owner invalidation checks, background reclamation, or cross-scheduler group waits.
        const poll = self.bg_active_mask | self.ready_mask | self.owner_mask | self.signal_wait_mask |
            self.group_wait_mask | self.other_wait_mask | self.timeout_mask[ci];
        if (poll == 0 and self.clock_time[ci] < self.timers[ci].first and
            self.clock_frame[ci] < self.frames[ci].first) return;
        self.tickActive(clock, delta_seconds);
    }

    fn tickActive(self: *Scheduler, clock: Clock, delta_seconds: f64) void {
        const ci: usize = @backingInt(clock);
        self.in_tick = true;
        defer self.in_tick = false;

        // Join only workers that have already finished, and only on the main thread. The Future result establishes visibility through the worker's
        // release store and this acquire load, and the background thread does not touch
        // task slots or Godot objects.
        if (self.bg_active_mask != 0) self.pollBackground();
        if ((self.owner_mask | self.signal_wait_mask) != 0) self.cancelInvalidOwners();

        // Collect the whole candidate batch first, then recheck it in ascending slot order with the existing bitmap. No callback runs here,
        // and when a group wait cancels a child or reuses a slot, the waiting_mask below still excludes invalid entries.
        if (self.waiting_mask != 0) {
            var wake_candidates = self.other_wait_mask | self.timeout_mask[ci];

            if (self.group_wait_mask != 0) {
                if (self.group_checked_seq != self.finish_seq) {
                    wake_candidates |= self.group_wait_mask;
                    self.group_checked_seq = self.finish_seq;
                } else if (self.group_cross_sched_mask != 0) {
                    wake_candidates |= self.group_cross_sched_mask;
                }
            }

            const clock_due = self.timers[ci].due(self.clock_time[ci], &self.hot_wait) |
                self.frames[ci].due(self.clock_frame[ci], &self.hot_wait);
            // When only pure clock waits are due, no group cancellation, Future, or signal callback is triggered. Due slots have already
            // been removed from the bucket, so switching the bitmap for the whole batch is enough, and resume still runs in the second phase in original slot order.
            // When other candidates are mixed in, keep the per-slot check, because a child task's defer may observe or cancel a later slot.
            if (wake_candidates == 0 and clock_due != 0) {
                self.waiting_mask &= ~clock_due;
                self.ready_mask |= clock_due;
                var bits = clock_due;
                while (bits != 0) {
                    const idx: u6 = @intCast(@ctz(bits));
                    bits &= bits - 1;
                    self.slot_states[idx] = .ready;
                    self.ready_epochs[idx] = self.epoch -% 1;
                }
            } else {
                wake_candidates |= clock_due;
            }
            while (wake_candidates != 0) {
                if (self.closed) break;
                const idx: u6 = @intCast(@ctz(wake_candidates));
                wake_candidates &= wake_candidates - 1;
                if ((self.waiting_mask & (@as(u64, 1) << idx)) == 0) continue;
                if (self.waitReady(idx, clock, delta_seconds)) {
                    self.wakeWaitingSlot(idx);
                }
            }
        }

        // Phase 2: scan only slots with ready_mask set, and resume tasks that can run this frame in ascending order.
        var run_bits = self.ready_mask;
        while (run_bits != 0) {
            if (self.closed) break;
            const idx: u6 = @intCast(@ctz(run_bits));
            run_bits &= run_bits - 1;
            if ((self.ready_mask & (@as(u64, 1) << idx)) == 0) continue;
            if (self.ready_epochs[idx] >= self.epoch) continue;
            self.runSlot(idx);
        }
    }

    fn wakeWaitingSlot(self: *Scheduler, idx: u6) void {
        const slot = &self.slots[idx];
        const hw = &self.hot_wait[idx];
        const inner_kind = if (hw.kind == .timeout) hw.inner_kind else hw.kind;
        const timeout_expired = hw.kind == .timeout and hw.timeout_seconds <= 0;
        if (timeout_expired and inner_kind == .future) self.cancelFutureWait(slot);
        const cancel_children = slot.wait.cancel_remaining and (inner_kind == .any or (timeout_expired and inner_kind == .all));
        var child_handles: [max_group_tasks]TaskHandle = undefined;
        var child_count: usize = 0;
        if (cancel_children) {
            child_count = slot.wait.child_count;
            @memcpy(child_handles[0..child_count], slot.wait.children[0..child_count]);
        }
        // Advance the parent slot first, then cancel child tasks. A child Fiber's defer can reenter
        // and cancel the parent task or call shutdown, so the parent slot must not be written back as ready.
        if (slot.signal_connected) self.clearWaitConnection(slot);
        self.setSlotState(idx, .ready);
        self.ready_epochs[idx] = self.epoch -% 1;
        if (cancel_children) self.cancelGroupChildren(child_handles[0..child_count]);
    }

    fn pollBackground(self: *Scheduler) void {
        var bits = self.bg_active_mask;
        while (bits != 0) {
            const idx: u6 = @intCast(@ctz(bits));
            bits &= bits - 1;
            const slot = &self.background[idx];
            const shared = slot.state orelse {
                slot.* = .{};
                self.bg_active_mask &= ~(@as(u64, 1) << idx);
                continue;
            };
            const ops = slot.ops.?;
            if (!ops.is_ready(shared)) continue;
            ops.join(shared);
            ops.release(shared);
            slot.* = .{};
            self.bg_active_mask &= ~(@as(u64, 1) << idx);
        }
    }

    fn shutdownBackground(self: *Scheduler) void {
        var bits = self.bg_active_mask;
        while (bits != 0) {
            const idx: u6 = @intCast(@ctz(bits));
            bits &= bits - 1;
            const slot = &self.background[idx];
            const shared = slot.state orelse {
                slot.* = .{};
                self.bg_active_mask &= ~(@as(u64, 1) << idx);
                continue;
            };
            const ops = slot.ops.?;
            ops.cancel(shared);
            ops.join(shared);
            ops.release(shared);
            slot.* = .{};
            self.bg_active_mask &= ~(@as(u64, 1) << idx);
        }
    }

    fn runSlot(self: *Scheduler, index: u6) void {
        const slot = &self.slots[index];
        if (self.slot_states[index] != .ready) return;
        const handle = TaskHandle{ .scheduler = self, .index = index, .generation = self.generations[index] };
        if (slot.fiber) |task| {
            self.runFiberSlot(index, handle, slot, task);
            return;
        }
        const callback = slot.callback orelse {
            self.finishSlot(index, .failed);
            return;
        };
        if (slot.wait_error) |err| {
            slot.wait_error = null;
            // A state-machine step has no error channel, so log a warning and finish as failed.
            std.log.warn("gdzig.async task failed to suspend: {s}", .{@errorName(err)});
            self.finishSlot(index, .failed);
            return;
        }
        self.setSlotState(index, .running);
        // If timeout was already confirmed due during armWait or waitReady, cancel the inner
        // Future first and then enter the user callback, so the callback observes a synchronous cancelled state.
        if (slot.timed_out) self.cancelFutureWait(slot);
        var context = TaskContext{
            .scheduler = self,
            .handle = handle,
            .user_data = slot.user_data,
            .delta_seconds = self.current_delta,
            .clock = self.current_clock,
            .signal_values = slot.signal_args[0..slot.signal_arg_count],
            .timed_out = slot.timed_out,
        };
        var result = callback(&context);

        // A callback may cancel the task or shut down the scheduler internally. Do not write a slot that has already been cleaned.
        if (!self.isCurrent(handle) or self.closed or self.slot_states[index] != .running) {
            discardResult(result);
            return;
        }

        const cancel_future = slot.timed_out;
        if (slot.wait.kind != .immediate or slot.signal_connected or slot.wait.signal_name_owned or slot.wait.future_ref_held) {
            self.clearWait(slot, cancel_future);
        }
        slot.timed_out = false;
        if (slot.signal_arg_count != 0 or slot.signal_fired) self.clearSignalArgs(slot);
        switch (result) {
            .done => self.finishSlot(index, .done),
            .again => {
                self.setSlotState(index, .ready);
                self.ready_epochs[index] = self.epoch;
            },
            .wait => |*spec| {
                // Transfer resources owned by the callback return value directly, avoiding a full copy of the child-handle array of a combined wait.
                self.armWait(index, spec) catch |err| {
                    // Do not finish the task here, otherwise the coroutine would only see error.Cancelled.
                    // A wait that failed to suspend no longer holds resources, so finishing the task later will not cancel the Future by mistake.
                    self.clearWait(slot, false);
                    slot.wait_error = err;
                    self.setSlotState(index, .ready);
                    self.ready_epochs[index] = self.epoch;
                };
            },
        }
    }

    /// Zero-copy resume and suspend channel for Fibers: pass task.pending_wait by pointer in place,
    /// removing the ~1.4 KiB stack copy of TaskResult / WaitSpec on every yield.
    fn runFiberSlot(self: *Scheduler, index: u6, handle: TaskHandle, slot: *TaskSlot, task: *FiberTask) void {
        if (slot.wait_error) |err| {
            slot.wait_error = null;
            task.wait_error = err;
        }
        self.setSlotState(index, .running);
        if (slot.timed_out) self.cancelFutureWait(slot);

        if (task.signal_arg_count != 0) task.clearResumeSignal();
        const signal_count = @min(slot.signal_arg_count, max_signal_args);
        if (signal_count != 0) {
            for (0..signal_count) |i| task.signal_args[i] = slot.signal_args[i].clone();
            task.signal_arg_count = signal_count;
            task.resume_signal = task.signal_args[0..signal_count];
        }
        task.resume_timed_out = slot.timed_out;
        task.in_step = true;
        self.current_fiber = task;
        if (!task.finished) {
            task.platform_fiber.?.switchTo(&task.host) catch |err| {
                task.failure = err;
                task.status = .failed;
                task.finished = true;
                task.poolable = false;
            };
        }
        self.current_fiber = null;

        if (task.finished) {
            const final_state: TaskState = switch (task.status) {
                .cancelled => .cancelled,
                .failed => .failed,
                else => .done,
            };
            if (!task.scheduler_slot_released and self.isCurrent(handle)) {
                self.finishSlot(index, final_state);
            }
            task.in_step = false;
            task.destroyAfterSchedulerRelease();
            return;
        }
        task.in_step = false;

        if (!self.isCurrent(handle) or self.closed or self.slot_states[index] != .running) {
            if (task.has_pending_wait) {
                task.pending_wait.deinit();
                task.has_pending_wait = false;
            }
            return;
        }

        const cancel_future = slot.timed_out;
        if (slot.wait.kind != .immediate or slot.signal_connected or slot.wait.signal_name_owned or slot.wait.future_ref_held) {
            self.clearWait(slot, cancel_future);
        }
        slot.timed_out = false;
        if (slot.signal_arg_count != 0 or slot.signal_fired) self.clearSignalArgs(slot);

        if (!task.has_pending_wait) {
            self.setSlotState(index, .ready);
            self.ready_epochs[index] = self.epoch;
            return;
        }
        task.has_pending_wait = false;
        self.armWait(index, &task.pending_wait) catch |err| {
            self.clearWait(slot, false);
            slot.wait_error = err;
            self.setSlotState(index, .ready);
            self.ready_epochs[index] = self.epoch;
        };
    }

    fn armWait(self: *Scheduler, index: u6, spec: *WaitSpec) Error!void {
        const slot = &self.slots[index];
        const bit: u64 = @as(u64, 1) << index;
        const inner_kind = if (spec.kind == .timeout) spec.inner_kind else spec.kind;
        // Copy only the fields actually used by the current wait kind, avoiding a copy of the 256B children array on every suspend.
        slot.wait.kind = spec.kind;
        slot.wait.inner_kind = spec.inner_kind;
        slot.wait.cancel_remaining = spec.cancel_remaining;
        slot.wait.invalid = spec.invalid;
        slot.wait.signal_name_owned = spec.signal_name_owned;
        slot.wait.future_ref_held = spec.future_ref_held;
        if (inner_kind == .signal) {
            slot.wait.emitter = spec.emitter;
            slot.wait.emitter_id = spec.emitter_id;
            slot.wait.signal_name = spec.signal_name;
        } else if (inner_kind == .future) {
            slot.wait.future_state = spec.future_state;
            slot.wait.future_ops = spec.future_ops;
        } else if (inner_kind == .all or inner_kind == .any) {
            slot.wait.child_count = spec.child_count;
            if (spec.child_count > 0) @memcpy(slot.wait.children[0..spec.child_count], spec.children[0..spec.child_count]);
        } else {
            slot.wait.child_count = 0;
        }
        spec.signal_name_owned = false;
        spec.future_ref_held = false;

        // The kind of a single-frame wait already specifies the clock. Resolve it uniformly when entering the bucket, so batch resume and individual resume
        // both use the same clock, including a WaitSpec constructed directly without an explicit clock.
        const wait_clock: Clock = switch (inner_kind) {
            .process_frame => .process,
            .physics_frame => .physics,
            else => spec.clock,
        };
        const wait_ci: usize = @backingInt(wait_clock);
        const target_f: u64 = if (inner_kind == .process_frame or inner_kind == .physics_frame)
            self.clock_frame[wait_ci] +% 1
        else
            self.clock_frame[wait_ci] +% spec.frames;
        const dl: f64 = self.clock_time[wait_ci] + spec.seconds;

        var hw: HotWait = .{
            .kind = spec.kind,
            .inner_kind = inner_kind,
            .clock = wait_clock,
            .timeout_clock = spec.timeout_clock,
            .target_frame = target_f,
            .deadline = dl,
            .timeout_seconds = spec.timeout_seconds,
        };
        if (inner_kind == .all or inner_kind == .any) {
            const cnt = spec.child_count;
            hw.group_pending_mask = if (cnt >= 16) 0xFFFF else (@as(u16, 1) << @intCast(cnt)) - 1;
            var all_same = true;
            for (slot.wait.children[0..cnt]) |ch| {
                if (ch.scheduler != self) {
                    all_same = false;
                    break;
                }
            }
            hw.group_same_scheduler = all_same;
            hw.group_checked_seq = self.finish_seq -% 1;
        }
        self.hot_wait[index] = hw;
        self.setSlotState(index, .waiting);
        if (slot.wait.invalid) |err| return err;

        if (hw.kind == .timeout and hw.timeout_seconds <= 0) {
            if (!self.innerReadyNow(index, inner_kind, spec.seconds, spec.frames)) {
                slot.timed_out = true;
                self.setSlotState(index, .ready);
                self.ready_epochs[index] = self.epoch;
                return;
            }
        }
        switch (inner_kind) {
            .immediate => {
                self.setSlotState(index, .ready);
                self.ready_epochs[index] = self.epoch;
            },
            .seconds => {
                if (spec.seconds <= 0) {
                    self.setSlotState(index, .ready);
                    self.ready_epochs[index] = self.epoch;
                } else if (hw.kind == .timeout) {
                    self.armClockTimeout(hw.clock, hw.timeout_clock, bit);
                } else {
                    self.timers[wait_ci].add(bit, dl);
                }
            },
            .process_frame, .physics_frame, .frames => {
                if (spec.frames == 0) {
                    self.setSlotState(index, .ready);
                    self.ready_epochs[index] = self.epoch;
                } else if (hw.kind == .timeout) {
                    self.armClockTimeout(hw.clock, hw.timeout_clock, bit);
                } else {
                    self.frames[wait_ci].add(bit, target_f);
                }
            },
            .signal => {
                try self.connectTaskSignal(index);
                self.signal_wait_mask |= bit;
                self.other_wait_mask |= bit;
            },
            .all, .any => {
                if (hw.kind == .timeout) {
                    self.other_wait_mask |= bit;
                } else {
                    self.group_wait_mask |= bit;
                    if (!hw.group_same_scheduler) self.group_cross_sched_mask |= bit;
                    // A newly suspended group wait must be checked at least once on the next frame, to catch child tasks that finished before the suspend.
                    self.group_checked_seq = self.finish_seq -% 1;
                }
            },
            .future => {
                self.other_wait_mask |= bit;
            },
            .timeout => unreachable,
        }
    }

    inline fn armClockTimeout(self: *Scheduler, inner: Clock, timeout: Clock, bit: u64) void {
        // Cross-clock waits are still checked on every tick. Timeouts keep the original per-step decrement and inner-first rule.
        if (inner == timeout) {
            self.timeout_mask[@backingInt(inner)] |= bit;
        } else {
            self.other_wait_mask |= bit;
        }
    }

    inline fn waitReady(self: *Scheduler, index: u6, clock: Clock, delta: f64) bool {
        const hw = &self.hot_wait[index];
        const ci: usize = @backingInt(clock);
        const inner_ready = switch (hw.inner_kind) {
            .immediate => true,
            .seconds => hw.clock == clock and self.clock_time[ci] >= hw.deadline,
            .process_frame => clock == .process,
            .physics_frame => clock == .physics,
            .frames => hw.clock == clock and self.clock_frame[ci] >= hw.target_frame,
            .signal => self.slots[index].signal_fired,
            .all => self.groupReady(index, true),
            .any => self.groupReady(index, false),
            .future => if (self.slots[index].wait.future_state) |future_state| blk: {
                const ops = self.slots[index].wait.future_ops.?;
                break :blk ops.is_ready(future_state);
            } else true,
            .timeout => unreachable,
        };
        if (inner_ready) return true;
        if (hw.kind == .timeout and hw.timeout_clock == clock) {
            hw.timeout_seconds -= delta;
            if (hw.timeout_seconds <= 0) {
                self.slots[index].signal_fired = false;
                self.slots[index].timed_out = true;
                return true;
            }
        }
        return false;
    }

    fn innerReadyNow(self: *Scheduler, index: u6, kind: WaitSpec.Kind, raw_seconds: f64, raw_frames: u32) bool {
        return switch (kind) {
            .immediate => true,
            .seconds => raw_seconds <= 0,
            .process_frame, .physics_frame, .frames => raw_frames == 0,
            .signal => self.slots[index].signal_fired,
            .all => self.groupReady(index, true),
            .any => self.groupReady(index, false),
            .future => if (self.slots[index].wait.future_state) |future_state| self.slots[index].wait.future_ops.?.is_ready(future_state) else true,
            .timeout => unreachable,
        };
    }

    fn groupReady(self: *Scheduler, index: u6, want_all: bool) bool {
        const hw = &self.hot_wait[index];
        if (hw.group_pending_mask == 0) return want_all;
        if (hw.group_same_scheduler and hw.group_checked_seq == self.finish_seq) return false;
        hw.group_checked_seq = self.finish_seq;

        const children = &self.slots[index].wait.children;
        var pending = hw.group_pending_mask;
        var bits = pending;
        if (hw.group_same_scheduler) {
            while (bits != 0) {
                const k: u4 = @intCast(@ctz(bits));
                bits &= bits - 1;
                const ch = children[k];
                const done = if (ch.index >= default_max_tasks or self.generations[ch.index] != ch.generation)
                    true
                else switch (self.slot_states[ch.index]) {
                    .free, .done, .cancelled, .failed => true,
                    else => false,
                };
                if (done) {
                    pending &= ~(@as(u16, 1) << k);
                    if (!want_all) {
                        hw.group_pending_mask = pending;
                        return true;
                    }
                }
            }
        } else {
            while (bits != 0) {
                const k: u4 = @intCast(@ctz(bits));
                bits &= bits - 1;
                if (children[k].isDone()) {
                    pending &= ~(@as(u16, 1) << k);
                    if (!want_all) {
                        hw.group_pending_mask = pending;
                        return true;
                    }
                }
            }
        }
        hw.group_pending_mask = pending;
        return if (want_all) pending == 0 else false;
    }

    fn cancelGroupChildren(self: *Scheduler, children: []const TaskHandle) void {
        for (children) |child| {
            if (self.closed) break;
            _ = self.cancel(child);
        }
    }

    fn cancelFutureWait(self: *Scheduler, slot: *const TaskSlot) void {
        _ = self;
        if (slot.wait.future_state) |future_state| {
            if (slot.wait.future_ops) |ops| ops.cancel(future_state);
        }
    }

    fn connectTaskSignal(self: *Scheduler, index: u6) Error!void {
        const slot = &self.slots[index];
        const emitter = slot.wait.emitter orelse return error.InvalidSignalSource;
        if (slot.wait.emitter_id == 0 or !isObjectIdValid(slot.wait.emitter_id)) return error.InvalidSignalSource;
        slot.signal_data = .{ .scheduler = self, .index = index, .generation = self.generations[index], .kind = .task_signal };
        slot.signal_callable = try makeCallable(&slot.signal_data, slot.owner.object_id);
        const result = emitter.connectRaw(slot.wait.signal_name, slot.signal_callable.?, .{ .flags = @bitCast(Object.ConnectFlags{ .connect_one_shot = true }) });
        if (result != .ok) {
            slot.signal_callable.?.deinit();
            slot.signal_callable = null;
            return error.SignalConnectionFailed;
        }
        slot.signal_connected = true;
    }

    fn receiveSignal(self: *Scheduler, index: u16, generation: u32, args: [*c]const c.GDExtensionConstVariantPtr, count: c.GDExtensionInt) void {
        if (self.closed or index >= self.slots.len) return;
        const idx: u6 = @intCast(index);
        if (self.generations[idx] != generation or self.slot_states[idx] != .waiting) return;
        if (self.hot_wait[idx].inner_kind != .signal) return;
        const slot = &self.slots[idx];

        self.clearSignalArgs(slot);
        const count_usize: usize = if (count < 0) 0 else @intCast(count);
        if (count_usize > max_signal_args) {
            slot.wait_error = error.TooManySignalArgs;
        } else {
            for (0..count_usize) |arg_index| {
                slot.signal_args[arg_index] = if (args[arg_index]) |raw_arg|
                    @as(*const Variant, @ptrCast(@alignCast(raw_arg))).clone()
                else
                    Variant.nil;
                slot.signal_arg_count += 1;
            }
        }
        slot.signal_fired = true;
        // Signal connections use CONNECT_ONE_SHOT, and Godot has already removed the
        // connection before entering the callback. Only release the local Callable here, and do not call disconnect again.
        if (slot.signal_callable) |*callable| callable.deinit();
        slot.signal_callable = null;
        slot.signal_connected = false;
        self.setSlotState(idx, .ready);
        self.ready_epochs[idx] = self.epoch;
    }

    fn ownerExit(self: *Scheduler, index: u16, generation: u32) void {
        if (self.closed or index >= self.slots.len) return;
        const idx: u6 = @intCast(index);
        if (self.generations[idx] != generation or (self.active_mask & (@as(u64, 1) << idx)) == 0) return;
        const slot = &self.slots[idx];
        // TreeExiting is also a one-shot connection, so the cleanup path does not disconnect twice.
        if (slot.owner_callable) |*callable| callable.deinit();
        slot.owner_callable = null;
        slot.owner_connected = false;
        self.finishSlot(idx, .cancelled);
    }

    fn cancelInvalidOwners(self: *Scheduler) void {
        var o_bits = self.owner_mask;
        while (o_bits != 0) {
            const idx: u6 = @intCast(@ctz(o_bits));
            o_bits &= o_bits - 1;
            if ((self.active_mask & (@as(u64, 1) << idx)) == 0) continue;
            const slot = &self.slots[idx];
            if (slot.owner.object_id == 0) continue;
            if (!isObjectIdValid(slot.owner.object_id)) {
                self.finishSlot(idx, .cancelled);
                continue;
            }
            if (slot.owner.node) |node| {
                if (slot.owner.node_seen_inside and !node.isInsideTree()) {
                    self.finishSlot(idx, .cancelled);
                } else if (node.isInsideTree()) {
                    slot.owner.node_seen_inside = true;
                }
            }
        }
        // The signal source may not be the task owner. Godot removes the connection when the source object is destroyed,
        // and the scheduler still has to settle the waiting slot as cancelled, so a task is not left waiting forever.
        var s_bits = self.signal_wait_mask;
        while (s_bits != 0) {
            const idx: u6 = @intCast(@ctz(s_bits));
            s_bits &= s_bits - 1;
            if ((self.waiting_mask & (@as(u64, 1) << idx)) == 0) continue;
            const slot = &self.slots[idx];
            if (slot.wait.emitter_id != 0 and !isObjectIdValid(slot.wait.emitter_id)) {
                self.finishSlot(idx, .cancelled);
            }
        }
    }

    fn clearWaitConnection(self: *Scheduler, slot: *TaskSlot) void {
        _ = self;
        if (slot.signal_connected) {
            if (slot.wait.emitter_id != 0 and isObjectIdValid(slot.wait.emitter_id)) {
                if (slot.wait.emitter) |emitter| emitter.disconnectRaw(slot.wait.signal_name, slot.signal_callable.?);
            }
            if (slot.signal_callable) |*callable| callable.deinit();
            slot.signal_callable = null;
            slot.signal_connected = false;
        }
    }

    fn clearWait(self: *Scheduler, slot: *TaskSlot, cancel_future: bool) void {
        const inner_kind = if (slot.wait.kind == .timeout) slot.wait.inner_kind else slot.wait.kind;
        if (cancel_future and inner_kind == .future) {
            if (slot.wait.future_state) |future_state| {
                if (slot.wait.future_ops) |ops| ops.cancel(future_state);
            }
        }
        if (slot.signal_connected) self.clearWaitConnection(slot);
        slot.wait.deinit();
        slot.wait.kind = .immediate;
        slot.wait.inner_kind = .immediate;
        slot.wait.child_count = 0;
        slot.wait.invalid = null;
    }

    fn clearSignalArgs(self: *Scheduler, slot: *TaskSlot) void {
        _ = self;
        for (0..slot.signal_arg_count) |index| slot.signal_args[index].deinit();
        slot.signal_arg_count = 0;
        slot.signal_fired = false;
    }

    fn clearOwnerConnection(self: *Scheduler, slot: *TaskSlot) void {
        _ = self;
        if (slot.owner_connected) {
            if (slot.owner.object_id != 0 and isObjectIdValid(slot.owner.object_id)) {
                if (slot.owner.object) |owner| owner.disconnectRaw(StringName.fromSignal(Node.TreeExiting), slot.owner_callable.?);
            }
            if (slot.owner_callable) |*callable| callable.deinit();
            slot.owner_callable = null;
            slot.owner_connected = false;
        }
    }

    fn finishSlot(self: *Scheduler, index: u6, final_state: TaskState) void {
        const bit: u64 = @as(u64, 1) << index;
        // done/cancelled/failed slots are kept for handle observation and must not be finished twice.
        if ((self.active_mask & bit) == 0) return;
        const slot = &self.slots[index];
        const detached_fiber = slot.fiber;
        const had_owner = (self.owner_mask & bit) != 0;
        self.setSlotState(index, final_state);
        self.finish_seq +%= 1;
        slot.callback = null;
        if (slot.wait.kind != .immediate or slot.signal_connected or slot.wait.signal_name_owned or slot.wait.future_ref_held) {
            self.clearWait(slot, final_state == .cancelled or final_state == .failed);
        }
        if (had_owner) {
            self.owner_mask &= ~bit;
            if (slot.owner_connected) self.clearOwnerConnection(slot);
            slot.owner = .{};
        }
        if (slot.signal_arg_count != 0 or slot.signal_fired) self.clearSignalArgs(slot);
        slot.user_data = null;
        slot.fiber = null;
        if (self.active_count > 0) self.active_count -= 1;

        if (detached_fiber) |owned_fiber| {
            // Detach the slot and decrement active_count first, then unwind cancellation. This way handle.isCancelled()
            // inside defer sees the final state, and a reentrant cancel only hits
            // an inactive slot. If the Fiber itself is running, it must not be entered again from here.
            owned_fiber.scheduler_slot_released = true;
            if (final_state == .cancelled or final_state == .failed) owned_fiber.requestCancel();
            if (!owned_fiber.in_fiber and !owned_fiber.finished) {
                const previous = self.current_fiber;
                self.current_fiber = owned_fiber;
                owned_fiber.unwindCancellation();
                self.current_fiber = previous;
            }
            owned_fiber.destroyAfterSchedulerRelease();
        }
    }

    fn disconnectFrameSignals(self: *Scheduler) void {
        if (self.tree) |scene_tree| {
            if (self.tree_id != 0 and isObjectIdValid(self.tree_id)) {
                const object = gdzig.class.Object.upcast(scene_tree);
                if (self.process_connected) object.disconnectRaw(StringName.fromSignal(SceneTree.ProcessFrame), self.process_callable.?);
                if (self.physics_connected) object.disconnectRaw(StringName.fromSignal(SceneTree.PhysicsFrame), self.physics_callable.?);
            }
        }
        if (self.process_callable) |*callable| callable.deinit();
        if (self.physics_callable) |*callable| callable.deinit();
        self.process_callable = null;
        self.physics_callable = null;
        self.process_connected = false;
        self.physics_connected = false;
    }

    inline fn currentIndex(self: *const Scheduler, handle: TaskHandle) ?u6 {
        if (handle.scheduler != self or handle.index >= default_max_tasks) return null;
        const idx: u6 = @intCast(handle.index);
        if (self.generations[idx] != handle.generation or self.slot_states[idx] == .free) return null;
        return idx;
    }

    fn isCurrent(self: *const Scheduler, handle: TaskHandle) bool {
        return self.currentIndex(handle) != null;
    }

    /// Start a stackful coroutine on the current scheduler.
    pub fn spawn(self: *Scheduler, owner: anytype, comptime function: anytype, ctx: FiberContextParam(function)) Error!TaskHandle {
        return spawnScheduler(self, owner, function, ctx);
    }

    /// Start a stackful coroutine on the current scheduler with a specified Fiber stack size.
    pub fn spawnWithOptions(self: *Scheduler, owner: anytype, comptime function: anytype, ctx: FiberContextParam(function), options: SpawnOptions) Error!TaskHandle {
        return spawnWithOptionsScheduler(self, owner, function, ctx, options);
    }
};

/// Default global scheduler. The caller should call global.attach(tree) after the extension enters the scene level,
/// and call global.shutdown() during deinitialization.
/// Fiber start options. The stack is allocated by the scheduler and reclaimed after the coroutine ends and the scheduler slot is released.
pub const SpawnOptions = struct {
    /// Fiber stack size. Zero means the default, and a value that is too small is raised to the platform safety minimum.
    stack_size: usize = fiber.default_stack_size,
};

const FiberStatus = enum {
    new,
    running,
    suspended,
    done,
    cancelled,
    failed,
};

const FiberInvoker = *const fn (*Coroutine, ?*anyopaque) anyerror!void;

/// Internal record of a Fiber task. It owns the platform stack, a copy of the user context, and the cancellation state.
/// If ctx is itself a pointer, only the pointer value is copied, and the caller is responsible for keeping the pointed-to data alive
/// until the coroutine ends. A small context (<= 64 bytes and alignment <= 16) is stored inline to avoid an extra heap allocation.
const FiberTask = struct {
    const inline_ctx_size: usize = 64;
    const inline_ctx_align: usize = 16;

    scheduler: *Scheduler,
    handle: TaskHandle,
    allocator: Allocator,
    platform_fiber: ?fiber.Fiber = null,
    host: fiber.HostFiber = undefined,
    bootstrap: fiber.Bootstrap = undefined,
    coroutine: Coroutine = undefined,
    invoke: FiberInvoker,
    context: ?*anyopaque = null,
    context_destroy: ?*const fn (Allocator, *anyopaque) void = null,
    inline_ctx: [inline_ctx_size]u8 align(inline_ctx_align) = undefined,
    uses_inline_ctx: bool = false,
    poolable: bool = false,
    stack_reusable: bool = true,
    pooled: bool = false,
    pool_next: ?*FiberTask = null,
    pending_wait: WaitSpec = .{},
    has_pending_wait: bool = false,
    cancel_requested: bool = false,
    suspended: bool = false,
    in_fiber: bool = false,
    in_step: bool = false,
    finished: bool = false,
    scheduler_slot_released: bool = false,
    destroyed: bool = false,
    status: FiberStatus = .new,
    failure: ?anyerror = null,
    resume_signal: []const Variant = &.{},
    signal_args: [max_signal_args]Variant = undefined,
    signal_arg_count: usize = 0,
    /// Error from the suspend phase, delivered to the coroutine on the next resume.
    wait_error: ?Error = null,
    resume_timed_out: bool = false,

    fn entry(raw: *anyopaque) noreturn {
        const self: *FiberTask = @ptrCast(@alignCast(raw));
        while (true) {
            self.in_fiber = true;
            self.stack_reusable = false;
            self.status = .running;
            self.invokeUser();
            self.stack_reusable = true;
            self.in_fiber = false;
            self.finished = true;
            if (self.status == .running) self.status = if (self.cancel_requested) .cancelled else .done;
            self.platform_fiber.?.switchBack(&self.host);
        }
    }

    fn invokeUser(self: *FiberTask) void {
        self.invoke(&self.coroutine, self.context) catch |err| {
            self.failure = err;
            self.status = if (err == error.Cancelled) .cancelled else .failed;
            if (err != error.Cancelled) {
                std.log.warn("gdzig.async Fiber task failed: {s}", .{@errorName(err)});
            }
        };
    }

    fn requestCancel(self: *FiberTask) void {
        self.cancel_requested = true;
    }

    fn clearResumeSignal(self: *FiberTask) void {
        for (0..self.signal_arg_count) |index| self.signal_args[index].deinit();
        self.signal_arg_count = 0;
        self.resume_signal = &.{};
    }

    fn unwindCancellation(self: *FiberTask) void {
        if (self.finished or self.destroyed) return;
        self.cancel_requested = true;
        if (self.status == .new) {
            self.status = .cancelled;
            self.finished = true;
            return;
        }
        if (!self.suspended) return;
        self.suspended = false;
        self.status = .running;
        if (self.platform_fiber) |*platform_fiber| {
            platform_fiber.switchTo(&self.host) catch |err| {
                self.failure = err;
                self.status = .failed;
                self.finished = true;
                self.in_fiber = false;
                self.poolable = false;
            };
        }
    }

    fn yieldWait(self: *FiberTask, spec: WaitSpec) Error!void {
        if (self.cancel_requested or self.scheduler.closed) {
            var abandoned = spec;
            abandoned.deinit();
            return error.Cancelled;
        }
        // After the next wait starts, the borrow of the previous signal arguments ends.
        if (self.signal_arg_count != 0) self.clearResumeSignal();
        if (self.has_pending_wait) self.pending_wait.deinit();
        self.pending_wait = spec;
        self.has_pending_wait = true;
        return self.suspendAndResume();
    }

    /// Zero-copy fast suspend for frame/time waits: write only the scalar header fields of WaitSpec and skip the 256B children array.
    fn yieldSimpleWait(
        self: *FiberTask,
        kind: WaitSpec.Kind,
        clock: Clock,
        seconds: f64,
        frames: u32,
        invalid: ?Error,
    ) Error!void {
        if (self.cancel_requested or self.scheduler.closed) return error.Cancelled;
        if (self.signal_arg_count != 0) self.clearResumeSignal();
        if (self.has_pending_wait) self.pending_wait.deinit();
        self.pending_wait.kind = kind;
        self.pending_wait.inner_kind = kind;
        self.pending_wait.clock = clock;
        self.pending_wait.seconds = seconds;
        self.pending_wait.frames = frames;
        self.pending_wait.signal_name_owned = false;
        self.pending_wait.future_ref_held = false;
        self.pending_wait.child_count = 0;
        self.pending_wait.cancel_remaining = true;
        self.pending_wait.invalid = invalid;
        self.has_pending_wait = true;
        return self.suspendAndResume();
    }

    inline fn suspendAndResume(self: *FiberTask) Error!void {
        self.suspended = true;
        self.status = .suspended;
        // Let the scheduler safely determine the reentrancy relationship after the current stack has already switched out.
        self.in_fiber = false;
        self.platform_fiber.?.switchBack(&self.host);
        self.in_fiber = true;
        self.suspended = false;
        if (self.cancel_requested or self.scheduler.closed) return error.Cancelled;
        if (self.wait_error) |err| {
            self.wait_error = null;
            return err;
        }
    }

    fn destroyAfterSchedulerRelease(self: *FiberTask) void {
        if (self.destroyed or self.pooled or !self.scheduler_slot_released or self.in_fiber or self.in_step or !self.finished) return;
        if (self.signal_arg_count != 0) self.clearResumeSignal();
        if (self.has_pending_wait) {
            self.pending_wait.deinit();
            self.has_pending_wait = false;
        }
        if (self.context) |context| {
            if (!self.uses_inline_ctx) {
                if (self.context_destroy) |destroy| destroy(self.allocator, context);
            }
            self.context = null;
            self.context_destroy = null;
            self.uses_inline_ctx = false;
        }
        // A completed Fiber with the default stack size is returned directly to the scheduler reuse pool, avoiding expensive CreateFiber/DeleteFiber system calls.
        // Also confirm that the platform stack has fully unwound back to the entry() loop boundary (stack_reusable), so a half-unwound dirty stack is never reused.
        if (self.poolable and self.stack_reusable and !self.scheduler.closed and self.platform_fiber != null and self.scheduler.fiber_pool_count < Scheduler.max_pooled_fibers) {
            self.pooled = true;
            self.pool_next = self.scheduler.fiber_pool_head;
            self.scheduler.fiber_pool_head = self;
            self.scheduler.fiber_pool_count += 1;
            return;
        }
        self.destroyNow();
    }

    fn destroyNow(self: *FiberTask) void {
        if (self.destroyed) return;
        self.destroyed = true;
        if (self.signal_arg_count != 0) self.clearResumeSignal();
        if (self.has_pending_wait) {
            self.pending_wait.deinit();
            self.has_pending_wait = false;
        }
        if (self.platform_fiber) |*platform_fiber| {
            platform_fiber.destroy(self.allocator);
            self.platform_fiber = null;
        }
        if (self.context) |context| {
            if (!self.uses_inline_ctx) {
                if (self.context_destroy) |destroy| destroy(self.allocator, context);
            }
            self.context = null;
            self.context_destroy = null;
            self.uses_inline_ctx = false;
        }
        self.allocator.destroy(self);
    }
};

/// Stackful coroutine object. All wait methods must be called from the corresponding spawn callback.
pub const Coroutine = struct {
    task: *FiberTask,

    pub fn handle(self: *const Coroutine) TaskHandle {
        return self.task.handle;
    }

    pub fn isCancelled(self: *const Coroutine) bool {
        return self.task.cancel_requested or self.task.scheduler.closed;
    }

    /// Arguments of the most recent signal resume, borrowed until the next wait/yield.
    pub fn signalArgs(self: *const Coroutine) []const Variant {
        return self.task.resume_signal;
    }

    pub fn waitSeconds(self: *Coroutine, seconds: f64, clock: Clock) Error!void {
        const inv: ?Error = if (std.math.isNan(seconds)) error.InvalidWaitDuration else null;
        try self.task.yieldSimpleWait(.seconds, clock, @max(seconds, 0), 0, inv);
    }

    pub fn waitProcessFrame(self: *Coroutine) Error!void {
        try self.task.yieldSimpleWait(.process_frame, .process, 0, 1, null);
    }

    pub fn waitPhysicsFrame(self: *Coroutine) Error!void {
        try self.task.yieldSimpleWait(.physics_frame, .physics, 0, 1, null);
    }

    pub fn waitFrames(self: *Coroutine, frames: u32, clock: Clock) Error!void {
        try self.task.yieldSimpleWait(.frames, clock, 0, frames, null);
    }

    /// The returned Variant arguments are borrowed only until the next wait/yield call.
    pub fn waitSignal(self: *Coroutine, emitter: anytype, signal_name: StringName) Error![]const Variant {
        try self.task.yieldWait(makeWaitSignal(emitter, signal_name));
        return self.task.resume_signal;
    }

    pub fn waitTypedSignal(self: *Coroutine, emitter: anytype, comptime SignalType: type) Error![]const Variant {
        try self.task.yieldWait(makeWaitTypedSignal(emitter, SignalType));
        return self.task.resume_signal;
    }

    pub fn waitAll(self: *Coroutine, handles: []const TaskHandle) Error!void {
        try self.task.yieldWait(makeWaitAll(handles));
    }

    pub fn waitAny(self: *Coroutine, handles: []const TaskHandle) Error!void {
        try self.task.yieldWait(makeWaitAny(handles));
    }

    /// Return true on normal completion, false on timeout, and error.Cancelled on cancellation.
    pub fn waitTimeout(self: *Coroutine, spec: WaitSpec, seconds: f64) Error!bool {
        try self.task.yieldWait(makeWaitTimeout(spec, seconds));
        return !self.task.resume_timed_out;
    }

    /// Wait for a Future and move the result to the caller. The Future result state is read on the main thread,
    /// and the worker thread only writes it and publishes the completed state.
    pub fn awaitFuture(self: *Coroutine, future: anytype) anyerror!FutureResultType(@TypeOf(future)) {
        // A handle that has already been deinitialized is a caller error, distinct from task cancellation.
        if (future.state == null) return error.InvalidFuture;
        var retained = future.clone();
        defer retained.deinit();
        try self.task.yieldWait(waitFuture(retained));
        return switch (retained.status()) {
            .succeeded => retained.take() orelse error.FutureMissing,
            .cancelled => error.Cancelled,
            .failed => retained.errorValue() orelse error.FutureFailed,
            .running => error.FutureMissing,
        };
    }

    pub fn yield(self: *Coroutine) Error!void {
        try self.task.yieldSimpleWait(.immediate, .process, 0, 0, null);
    }

    /// Asynchronously load a resource in the background and safely downcast it to gdzig.Ref(T) (poll every frame by default, no timeout).
    ///
    /// T must be Resource or a RefCounted subclass. path accepts a UTF-8 slice/literal or gdzig.builtin.String.
    /// On cancellation or a failed cast, automatically release reference counts and temporary handles, with no leak.
    pub fn loadThreaded(self: *Coroutine, comptime T: type, path: anytype) LoadThreadedError!gdzig.Ref(T) {
        return self.loadThreadedWithOptions(T, path, .{});
    }

    /// Asynchronously load a resource in the background with custom options and safely downcast it to gdzig.Ref(T).
    pub fn loadThreadedWithOptions(
        self: *Coroutine,
        comptime T: type,
        path: anytype,
        options: LoadThreadedOptions,
    ) LoadThreadedError!gdzig.Ref(T) {
        comptime {
            gdzig.class.assertIsA(Resource, T);
            if (!gdzig.owned.isRefCounted(T)) {
                @compileError("Coroutine.loadThreaded requires target type '" ++ @typeName(T) ++ "' to support reference/unreference/destroy (so it can be stored in gdzig.Ref(T))");
            }
        }
        try validateLoadThreadedOptions(options);
        if (self.isCancelled()) return error.Cancelled;

        var owned_path: ?String = null;
        defer if (owned_path) |*p| p.deinit();
        const gd_path: String = switch (@TypeOf(path)) {
            String => blk: {
                if (path.isEmpty()) return error.InvalidPath;
                // Copy the CoW handle across multi-frame suspension, so the caller cannot free the original String early in a callback or a concurrent task.
                owned_path = String.copy(path);
                break :blk owned_path.?;
            },
            else => blk: {
                const slice: []const u8 = path;
                if (slice.len == 0) return error.InvalidPath;
                owned_path = String.fromUtf8(slice) catch return error.InvalidPath;
                break :blk owned_path.?;
            },
        };

        var owned_hint: ?String = null;
        defer if (owned_hint) |*h| h.deinit();
        if (options.type_hint) |hs| {
            if (hs.len > 0) {
                owned_hint = String.fromUtf8(hs) catch return error.InvalidPath;
            }
        }

        const GodotBackend = struct {
            path: String,
            type_hint: ?String,
            use_sub_threads: bool,
            cache_mode: ResourceLoader.CacheMode,
            progress_arr: ?Array = null,

            fn deinit(b: *@This()) void {
                if (b.progress_arr) |*arr| {
                    arr.deinit();
                    b.progress_arr = null;
                }
            }

            fn request(b: *@This()) LoadThreadedError!void {
                const err = ResourceLoader.loadThreadedRequest(b.path, .{
                    .type_hint = b.type_hint,
                    .use_sub_threads = b.use_sub_threads,
                    .cache_mode = b.cache_mode,
                });
                if (err != .ok) return error.RequestFailed;
            }

            fn poll(b: *@This(), want_progress: bool) ThreadedLoadPoll {
                if (want_progress and b.progress_arr == null) {
                    b.progress_arr = Array.init();
                }
                const status = ResourceLoader.loadThreadedGetStatus(b.path, .{
                    .progress = b.progress_arr,
                });
                var progress_val: ?f64 = null;
                if (want_progress) {
                    if (b.progress_arr) |*arr| {
                        if (arr.size() > 0) {
                            var v = arr.get(0);
                            defer v.deinit();
                            const raw_p: ?f64 = v.as(f64) orelse (if (v.as(i64)) |iv| @as(f64, @floatFromInt(iv)) else null);
                            if (raw_p) |p| {
                                if (std.math.isFinite(p)) {
                                    progress_val = std.math.clamp(p, 0.0, 1.0);
                                }
                            }
                        }
                    }
                }
                return .{
                    .state = switch (status) {
                        .thread_load_in_progress => .in_progress,
                        .thread_load_loaded => .loaded,
                        .thread_load_invalid_resource => .invalid_resource,
                        .thread_load_failed => .failed,
                    },
                    .progress = progress_val,
                };
            }

            fn takeResult(b: *@This()) LoadThreadedError!gdzig.Ref(T) {
                const raw_res = ResourceLoader.loadThreadedGet(b.path) orelse return error.LoadFailed;
                var loaded = gdzig.adoptRef(raw_res);
                errdefer loaded.deinit();
                if (comptime T == Resource) return loaded;
                const typed = gdzig.class.downcast(*T, loaded.get()) orelse return error.TypeMismatch;
                _ = loaded.take();
                return gdzig.Ref(T).adopt(typed);
            }
        };

        var backend: GodotBackend = .{
            .path = gd_path,
            .type_hint = owned_hint,
            .use_sub_threads = options.use_sub_threads,
            .cache_mode = options.cache_mode,
        };
        defer backend.deinit();
        return loadThreadedWithBackend(self, gdzig.Ref(T), GodotBackend, &backend, options);
    }

    /// Take ownership of a Variant returned by Object.call / Object.callAlloc:
    /// - If the target method is a GDScript async function (returning a GDScriptFunctionState with a completed signal),
    ///   the coroutine suspends until it completes and returns an owned Variant of the final result (the state object is released automatically on cancellation, with no leak);
    /// - If the target method returns synchronously, hand raw_result directly to the caller.
    pub fn awaitCallResult(self: *Coroutine, raw_result: Variant) Error!Variant {
        if (self.isCancelled()) {
            raw_result.deinit();
            return error.Cancelled;
        }
        if (raw_result.as(*Object)) |state_obj| {
            const state_cls: StringName = .fromComptimeLatin1("GDScriptFunctionState");
            const completed_sig: StringName = .fromComptimeLatin1("completed");
            if (state_obj.isClass(state_cls) and state_obj.hasSignal(completed_sig)) {
                defer raw_result.deinit();
                const sig_args = try self.waitSignal(state_obj, completed_sig);
                if (sig_args.len > 0) return sig_args[0].clone();
                return Variant.nil;
            }
        }
        return raw_result;
    }

    /// Call a method on the target object from inside the coroutine (supporting a GDScript async override or a synchronous method) and wait for the final return value.
    /// The caller is responsible for calling deinit() on the returned Variant.
    pub fn awaitGodotCall(self: *Coroutine, target: anytype, method_name: StringName, args: anytype) Error!Variant {
        if (self.isCancelled()) return error.Cancelled;
        const obj = asObject(target) orelse return error.InvalidSignalSource;
        const raw_result = obj.callAlloc(method_name, args);
        return self.awaitCallResult(raw_result);
    }

    /// GDScript async method call with a timeout: return the final Variant if it completes synchronously or in time, or null on timeout (the state object is cleaned up automatically).
    pub fn awaitGodotCallTimeout(
        self: *Coroutine,
        target: anytype,
        method_name: StringName,
        args: anytype,
        seconds: f64,
    ) Error!?Variant {
        if (std.math.isNan(seconds)) return error.InvalidWaitDuration;
        if (self.isCancelled()) return error.Cancelled;
        const obj = asObject(target) orelse return error.InvalidSignalSource;
        const raw_result = obj.callAlloc(method_name, args);
        if (raw_result.as(*Object)) |state_obj| {
            const state_cls: StringName = .fromComptimeLatin1("GDScriptFunctionState");
            const completed_sig: StringName = .fromComptimeLatin1("completed");
            if (state_obj.isClass(state_cls) and state_obj.hasSignal(completed_sig)) {
                defer raw_result.deinit();
                const completed = try self.waitTimeout(makeWaitSignal(state_obj, completed_sig), seconds);
                if (!completed) return null;
                const sig_args = self.signalArgs();
                if (sig_args.len > 0) return sig_args[0].clone();
                return Variant.nil;
            }
        }
        return raw_result;
    }
};

fn validateLoadThreadedOptions(options: LoadThreadedOptions) LoadThreadedError!void {
    if (std.math.isNan(options.poll_interval_seconds)) return error.InvalidWaitDuration;
    if (options.timeout_seconds) |limit| {
        if (std.math.isNan(limit)) return error.InvalidWaitDuration;
    }
}

fn loadThreadedWithBackend(
    co: *Coroutine,
    comptime ResultType: type,
    comptime Backend: type,
    backend: *Backend,
    options: LoadThreadedOptions,
) LoadThreadedError!ResultType {
    try validateLoadThreadedOptions(options);
    if (co.isCancelled()) return error.Cancelled;

    try backend.request();

    const poll_interval = @max(options.poll_interval_seconds, 0.0);
    const has_timeout = if (options.timeout_seconds) |limit| !std.math.isPositiveInf(limit) else false;
    const timeout_limit = if (options.timeout_seconds) |limit| @max(limit, 0.0) else std.math.inf(f64);
    const start_time = co.task.scheduler.clock_time[@backingInt(Clock.process)];
    const want_progress = options.on_progress != null;
    var last_progress: ?f64 = null;

    while (true) {
        if (co.isCancelled()) return error.Cancelled;

        const polled = backend.poll(want_progress);
        if (options.on_progress) |cb| {
            if (polled.progress) |p| {
                const clamped = std.math.clamp(p, 0.0, 1.0);
                if (last_progress == null or clamped != last_progress.?) {
                    last_progress = clamped;
                    cb(clamped, options.progress_user_data);
                    if (co.isCancelled()) return error.Cancelled;
                }
            }
        }

        switch (polled.state) {
            .loaded => {
                if (options.on_progress) |cb| {
                    if (last_progress == null or last_progress.? < 1.0) {
                        last_progress = 1.0;
                        cb(1.0, options.progress_user_data);
                        if (co.isCancelled()) return error.Cancelled;
                    }
                }
                return try backend.takeResult();
            },
            .invalid_resource => return error.InvalidResource,
            .failed => return error.LoadFailed,
            .in_progress => {
                if (has_timeout) {
                    const elapsed = co.task.scheduler.clock_time[@backingInt(Clock.process)] - start_time;
                    if (elapsed >= timeout_limit) return error.TimedOut;
                    const remaining = timeout_limit - elapsed;
                    if (poll_interval > 0.0) {
                        if (options.clock == .process) {
                            try co.waitSeconds(@min(poll_interval, remaining), .process);
                        } else {
                            _ = try co.waitTimeout(makeWaitSeconds(poll_interval, .physics), remaining);
                        }
                    } else if (options.clock == .process) {
                        try co.waitProcessFrame();
                    } else {
                        _ = try co.waitTimeout(makeWaitPhysicsFrame(), remaining);
                    }
                } else if (poll_interval > 0.0) {
                    try co.waitSeconds(poll_interval, options.clock);
                } else if (options.clock == .physics) {
                    try co.waitPhysicsFrame();
                } else {
                    try co.waitProcessFrame();
                }
            },
        }
    }
}

/// Semantic alias of Coroutine, useful when organizing application code around Fiber terminology.
pub const Fiber = Coroutine;

fn FutureResultType(comptime FutureValue: type) type {
    const ValueType = switch (@typeInfo(FutureValue)) {
        .pointer => std.meta.Child(FutureValue),
        else => FutureValue,
    };
    if (!@hasDecl(ValueType, "ResultType")) @compileError("awaitFuture requires Future(T)");
    return ValueType.ResultType;
}

fn destroyFiberContext(comptime Ctx: type) *const fn (Allocator, *anyopaque) void {
    return struct {
        fn destroy(allocator: Allocator, raw: *anyopaque) void {
            allocator.destroy(@as(*Ctx, @ptrCast(@alignCast(raw))));
        }
    }.destroy;
}

/// Infer the ctx parameter type from the compile-time callback signature. A two-parameter callback uses the original ContextType,
/// and a one-parameter callback uses ?void, letting Zig 0.17.1 result-location semantics handle literals, default fields,
/// comptime_int, pointer nullability, and other valid conversions, while rejecting extra or incorrect fields at compile time.
fn FiberContextParam(comptime Function: anytype) type {
    const FunctionType = @TypeOf(Function);
    const FnType = switch (@typeInfo(FunctionType)) {
        .pointer => |info| info.child,
        else => FunctionType,
    };
    if (@typeInfo(FnType) != .@"fn") @compileError("Fiber callback must be a function");
    const info = @typeInfo(FnType).@"fn";
    if (info.is_generic or info.attrs.varargs) @compileError("Fiber callback cannot be a generic or variadic function");
    if (info.param_types.len == 1) return ?void;
    if (info.param_types.len != 2) @compileError("Fiber callback must be fn (*Coroutine, Ctx) ... or fn (*Coroutine) ...");
    return info.param_types[1] orelse @compileError("the second Fiber callback parameter type cannot be anytype");
}

fn makeFiberInvoker(comptime Function: anytype) FiberInvoker {
    const FunctionType = @TypeOf(Function);
    const FnType = switch (@typeInfo(FunctionType)) {
        .pointer => |info| info.child,
        else => FunctionType,
    };
    if (@typeInfo(FnType) != .@"fn") @compileError("Fiber callback must be a function");
    const info = @typeInfo(FnType).@"fn";
    if (info.is_generic or info.attrs.varargs) {
        @compileError("Fiber callback cannot be a generic or variadic function");
    }
    if (info.param_types.len < 1 or info.param_types.len > 2) {
        @compileError("Fiber callback must be fn (*Coroutine, Ctx) ... or fn (*Coroutine) ...");
    }
    const first = info.param_types[0] orelse @compileError("Fiber callback parameter type cannot be anytype");
    if (first != *Coroutine) @compileError("the first Fiber callback parameter must be *gdzig.async.Coroutine");
    const ReturnType = info.return_type orelse void;
    switch (@typeInfo(ReturnType)) {
        .void => {},
        .error_union => |error_union| if (error_union.payload != void) {
            @compileError("the payload of a Fiber callback error union must be void");
        },
        else => @compileError("Fiber callback return type must be void or error!void"),
    }
    const has_context = info.param_types.len == 2;
    const ContextType = if (has_context)
        info.param_types[1] orelse @compileError("the second Fiber callback parameter type cannot be anytype")
    else
        void;
    return struct {
        fn invoke(coroutine: *Coroutine, raw_context: ?*anyopaque) anyerror!void {
            if (comptime has_context) {
                const context = raw_context orelse @panic("Fiber context is missing");
                const value: *ContextType = @ptrCast(@alignCast(context));
                if (comptime @typeInfo(ReturnType) == .error_union) {
                    try @call(.auto, Function, .{ coroutine, value.* });
                } else {
                    @call(.auto, Function, .{ coroutine, value.* });
                }
            } else if (comptime @typeInfo(ReturnType) == .error_union) {
                try @call(.auto, Function, .{coroutine});
            } else {
                @call(.auto, Function, .{coroutine});
            }
        }
    }.invoke;
}

/// Start a stackful coroutine on the main thread. Only the global scheduler tries to attach automatically from owner.getTree()
/// when owner is a Node and it is not attached yet. ctx is copied by value into the Fiber's private context slot; if ctx
/// is a pointer, only the pointer value is copied, and the pointed-to data must outlive the coroutine.
fn spawnScheduler(self: *Scheduler, owner: anytype, comptime function: anytype, ctx: FiberContextParam(function)) Error!TaskHandle {
    return self.spawnWithOptions(owner, function, ctx, .{});
}

fn spawnWithOptionsScheduler(self: *Scheduler, owner: anytype, comptime function: anytype, ctx: FiberContextParam(function), options: SpawnOptions) Error!TaskHandle {
    if (self.closed) return error.SchedulerClosed;
    if (self == &global and self.tree == null) {
        if (ownerSceneTree(owner)) |tree| try self.attach(tree);
    }

    const invoker = makeFiberInvoker(function);
    const function_type = @TypeOf(function);
    const fn_type = switch (@typeInfo(function_type)) {
        .pointer => |info| info.child,
        else => function_type,
    };
    const fn_info = @typeInfo(fn_type).@"fn";
    const has_context = fn_info.param_types.len == 2;
    const ContextType = FiberContextParam(function);

    const want_default_stack = options.stack_size == 0 or options.stack_size == fiber.default_stack_size;
    const handle = try self.start(owner, &fiberTaskStep, null);

    var recycled: ?*FiberTask = null;
    if (want_default_stack) {
        while (self.fiber_pool_head) |candidate| {
            self.fiber_pool_head = candidate.pool_next;
            candidate.pool_next = null;
            candidate.pooled = false;
            if (self.fiber_pool_count > 0) self.fiber_pool_count -= 1;
            if (candidate.allocator.ptr == self.background_allocator.ptr and candidate.allocator.vtable == self.background_allocator.vtable) {
                recycled = candidate;
                break;
            }
            candidate.destroyNow();
        }
    }

    const task: *FiberTask = if (recycled) |r| blk: {
        r.scheduler = self;
        r.handle = handle;
        r.invoke = invoker;
        r.coroutine = .{ .task = r };
        r.context = null;
        r.context_destroy = null;
        r.uses_inline_ctx = false;
        r.stack_reusable = true;
        r.has_pending_wait = false;
        r.cancel_requested = false;
        r.suspended = false;
        r.in_fiber = false;
        r.in_step = false;
        r.finished = false;
        r.scheduler_slot_released = false;
        r.destroyed = false;
        r.status = .new;
        r.failure = null;
        r.resume_signal = &.{};
        r.signal_arg_count = 0;
        r.wait_error = null;
        r.resume_timed_out = false;
        break :blk r;
    } else blk: {
        const fresh = self.background_allocator.create(FiberTask) catch {
            _ = self.cancel(handle);
            return error.OutOfMemory;
        };
        fresh.* = .{
            .scheduler = self,
            .handle = handle,
            .allocator = self.background_allocator,
            .invoke = invoker,
            .poolable = want_default_stack,
            .coroutine = undefined,
        };
        fresh.coroutine = .{ .task = fresh };
        break :blk fresh;
    };

    errdefer {
        task.scheduler_slot_released = true;
        task.finished = true;
        task.destroyAfterSchedulerRelease();
        _ = self.cancel(handle);
    }

    if (comptime has_context) {
        if (comptime @sizeOf(ContextType) <= FiberTask.inline_ctx_size and @alignOf(ContextType) <= FiberTask.inline_ctx_align) {
            const slot_ptr: *ContextType = @ptrCast(@alignCast(&task.inline_ctx));
            slot_ptr.* = ctx;
            task.context = @ptrCast(slot_ptr);
            task.uses_inline_ctx = true;
        } else {
            const context = self.background_allocator.create(ContextType) catch return error.OutOfMemory;
            context.* = ctx;
            task.context = @ptrCast(context);
            task.context_destroy = destroyFiberContext(ContextType);
        }
    }

    if (task.platform_fiber == null) {
        task.host = try fiber.Fiber.ensureHost();
        task.bootstrap = .{ .entry = &FiberTask.entry, .arg = @ptrCast(task) };
        task.platform_fiber = try fiber.Fiber.create(self.background_allocator, options.stack_size, &task.bootstrap);
    }
    self.slots[handle.index].fiber = task;
    return handle;
}

fn fiberTaskStep(_: *TaskContext) TaskResult {
    // Fiber slots are scheduled directly by Scheduler.runFiberSlot. This function is kept only as a non-null sentinel for slot.callback.
    unreachable;
}

fn ownerSceneTree(owner: anytype) ?*SceneTree {
    const object = ownerObject(owner) orelse return null;
    const node = gdzig.class.downcast(*Node, object) orelse return null;
    return node.getTree();
}

pub var global: Scheduler = .init(null);

/// Start function for convenient use of the global scheduler.
pub fn start(owner: anytype, callback: TaskStepFn, user_data: ?*anyopaque) Error!TaskHandle {
    return global.start(owner, callback, user_data);
}

/// Start a stackful coroutine with the global scheduler. If a Node owner can obtain the SceneTree, it attaches automatically.
pub fn spawn(owner: anytype, comptime function: anytype, ctx: FiberContextParam(function)) Error!TaskHandle {
    return global.spawn(owner, function, ctx);
}

/// Start a stackful coroutine with the global scheduler and a specified stack size.
pub fn spawnWithOptions(owner: anytype, comptime function: anytype, ctx: FiberContextParam(function), options: SpawnOptions) Error!TaskHandle {
    return global.spawnWithOptions(owner, function, ctx, options);
}

/// Start a background worker with the default global scheduler.
pub fn spawnBlocking(
    comptime T: type,
    worker: BlockingFn(T),
    user_data: ?*anyopaque,
) Error!Future(T) {
    return global.spawnBlocking(T, worker, user_data);
}

/// Start a background worker with a cleanup hook, using the default global scheduler.
pub fn spawnBlockingWithCleanup(
    comptime T: type,
    worker: BlockingFn(T),
    user_data: ?*anyopaque,
    cleanup: ?*const fn (*T) void,
) Error!Future(T) {
    return global.spawnBlockingWithCleanup(T, worker, user_data, cleanup);
}

/// Shutdown function for convenient use of the global scheduler.
pub fn shutdown() void {
    global.shutdown();
}

/// Reset the default global scheduler, so hot-reload reentry does not reuse callback state from the old DLL.
pub fn reset() void {
    global.reset();
}

fn ownerObject(owner: anytype) ?*Object {
    const OwnerType = @TypeOf(owner);
    return switch (@typeInfo(OwnerType)) {
        .null => null,
        .optional => if (owner) |value| gdzig.class.upcast(*Object, value) else null,
        .pointer => gdzig.class.upcast(*Object, owner),
        else => @compileError("gdzig.async owner must be a Godot object pointer or null"),
    };
}

fn asObject(value: anytype) ?*Object {
    const ValueType = @TypeOf(value);
    return switch (@typeInfo(ValueType)) {
        .pointer => gdzig.class.upcast(*Object, value),
        .optional => if (value) |object| gdzig.class.upcast(*Object, object) else null,
        else => @compileError("gdzig.async signal source must be a Godot object pointer"),
    };
}

fn isObjectIdValid(id: u64) bool {
    if (id == 0) return false;
    // Godot 4 sets bit 63 of the ObjectID for RefCounted. Look it up as u64 to avoid overflow from a signed i64 conversion.
    return gdzig.raw.objectGetInstanceFromId(id) != null;
}

fn makeCallable(data: *CallbackData, object_id: u64) Error!Callable {
    const create = gdzig.raw.callableCustomCreate2 orelse return error.CallableUnavailable;
    var callable: Callable = undefined;
    var info = std.mem.zeroes(c.GDExtensionCallableCustomInfo2);
    info.callable_userdata = @ptrCast(data);
    info.token = gdzig.raw.library;
    info.object_id = object_id;
    info.call_func = &customCall;
    info.is_valid_func = &customIsValid;
    info.free_func = &customFree;
    create(@ptrCast(&callable), &info);
    return callable;
}

fn customCall(
    userdata: ?*anyopaque,
    args: [*c]const c.GDExtensionConstVariantPtr,
    count: c.GDExtensionInt,
    _: c.GDExtensionVariantPtr,
    r_error: [*c]c.GDExtensionCallError,
) callconv(.c) void {
    // A custom Callable must explicitly return success, otherwise Godot treats an uninitialized
    // GDExtensionCallError as an argument conversion failure and aborts signal dispatch.
    if (r_error) |error_slot| {
        error_slot.* = std.mem.zeroes(c.GDExtensionCallError);
    }
    const raw_data = userdata orelse return;
    const data: *CallbackData = @ptrCast(@alignCast(raw_data));
    const scheduler = data.scheduler;
    if (scheduler.closed) return;
    switch (data.kind) {
        .process_tick => scheduler.tickProcess(autoProcessDelta(scheduler)),
        .physics_tick => scheduler.tickPhysics(autoPhysicsDelta(scheduler)),
        .task_signal => scheduler.receiveSignal(data.index, data.generation, args, count),
        .owner_exit => scheduler.ownerExit(data.index, data.generation),
    }
}

fn customIsValid(userdata: ?*anyopaque) callconv(.c) c.GDExtensionBool {
    const raw_data = userdata orelse return 0;
    const data: *CallbackData = @ptrCast(@alignCast(raw_data));
    if (data.scheduler.closed) return 0;
    if (data.kind == .task_signal or data.kind == .owner_exit) {
        if (data.index >= data.scheduler.slots.len) return 0;
        const idx: u6 = @intCast(data.index);
        if (data.scheduler.generations[idx] != data.generation or (data.scheduler.active_mask & (@as(u64, 1) << idx)) == 0) return 0;
    }
    return 1;
}

fn customFree(_: ?*anyopaque) callconv(.c) void {}

fn discardResult(result: TaskResult) void {
    switch (result) {
        .wait => |spec| {
            var mutable = spec;
            mutable.deinit();
        },
        else => {},
    }
}

fn autoDelta(self: *const Scheduler, physics: bool) f64 {
    const tree = self.tree orelse return 1.0 / 60.0;
    const root = tree.getRoot() orelse return 1.0 / 60.0;
    return if (physics) root.getPhysicsProcessDeltaTime() else root.getProcessDeltaTime();
}

fn autoProcessDelta(self: *const Scheduler) f64 {
    return autoDelta(self, false);
}

fn autoPhysicsDelta(self: *const Scheduler) f64 {
    return autoDelta(self, true);
}

const ThreadTestError = error{Stopped};

const ThreadProbe = struct {
    started: std.atomic.Value(bool) = .init(false),
    exited: std.atomic.Value(bool) = .init(false),
};

fn quickThreadWorker(_: CancelToken, _: ?*anyopaque) anyerror!u64 {
    return @intCast(std.Thread.getCurrentId());
}

fn cancellableThreadWorker(token: CancelToken, user_data: ?*anyopaque) anyerror!u64 {
    const probe: *ThreadProbe = @ptrCast(@alignCast(user_data.?));
    probe.started.store(true, .release);
    while (!token.isCancelled()) {
        std.Thread.yield() catch {};
    }
    probe.exited.store(true, .release);
    return ThreadTestError.Stopped;
}

const U64Future = Future(u64);

const FutureTaskState = struct {
    future: U64Future,
    calls: usize = 0,
};

fn futureTaskStep(ctx: *TaskContext) TaskResult {
    const state: *FutureTaskState = @ptrCast(@alignCast(ctx.userData().?));
    state.calls += 1;
    if (state.calls == 1) return .{ .wait = waitFuture(state.future) };
    return .done;
}

const CleanupResult = struct {
    payload: *u64,
    cleanup_count: *std.atomic.Value(usize),
};

const CleanupWorkState = struct {
    cleanup_count: *std.atomic.Value(usize),
};

fn cleanupResult(value: *CleanupResult) void {
    std.heap.page_allocator.destroy(value.payload);
    _ = value.cleanup_count.fetchAdd(1, .release);
}

fn cancellableCleanupWorker(token: CancelToken, user_data: ?*anyopaque) anyerror!CleanupResult {
    const work: *CleanupWorkState = @ptrCast(@alignCast(user_data.?));
    const payload = std.heap.page_allocator.create(u64) catch return error.OutOfMemory;
    payload.* = 99;
    while (!token.isCancelled()) {
        std.Thread.yield() catch {};
    }
    return .{ .payload = payload, .cleanup_count = work.cleanup_count };
}

var fiber_signature_counter: usize = 0;

fn fiberNoContextError(co: *Coroutine) anyerror!void {
    defer fiber_signature_counter += 1;
    fiber_signature_counter += 1;
    try co.yield();
}

fn fiberNoContextVoid(_: *Coroutine) void {
    fiber_signature_counter += 1;
}

fn fiberContextVoid(_: *Coroutine, value: *usize) void {
    value.* += 1;
}

const FiberTestError = error{WorkFailed};

fn fiberOrdinaryError(_: *Coroutine) anyerror!void {
    return FiberTestError.WorkFailed;
}

const FiberSelfCancelState = struct {
    scheduler: *Scheduler,
    original: TaskHandle = undefined,
    cancelled_seen: bool = false,
    replacement: ?TaskHandle = null,
    same_slot: bool = false,
};

fn fiberSelfCancelBody(co: *Coroutine, state: *FiberSelfCancelState) void {
    _ = co.handle().cancel();
    state.cancelled_seen = co.handle().isCancelled();
    state.replacement = state.scheduler.start(null, struct {
        fn run(_: *TaskContext) TaskResult {
            return .done;
        }
    }.run, null) catch null;
    if (state.replacement) |replacement| state.same_slot = replacement.index == state.original.index;
}

const FiberReentryState = struct {
    scheduler: *Scheduler,
    defer_ran: bool = false,
    cancel_result: bool = true,
    closed_in_defer: bool = false,
};

fn fiberReentryBody(co: *Coroutine, state: *FiberReentryState) anyerror!void {
    defer {
        state.defer_ran = true;
        state.cancel_result = co.handle().cancel();
        state.scheduler.shutdown();
        state.closed_in_defer = state.scheduler.isClosed();
    }
    try co.waitProcessFrame();
}

const FiberCrossCancelState = struct {
    target: TaskHandle,
    defer_ran: bool = false,
    target_cancelled_seen: bool = false,
};

fn fiberCrossCancelTarget(co: *Coroutine, state: *FiberCrossCancelState) anyerror!void {
    defer {
        state.defer_ran = true;
        state.target_cancelled_seen = co.handle().isCancelled();
    }
    try co.waitSeconds(1000, .process);
}

fn fiberCrossCancelSource(co: *Coroutine, state: *FiberCrossCancelState) void {
    _ = co;
    _ = state.target.cancel();
}

fn failingFutureWorker(_: CancelToken, _: ?*anyopaque) anyerror!u64 {
    return FiberTestError.WorkFailed;
}

const FiberFutureErrorState = struct {
    future: Future(u64),
    failed: bool = false,
};

const FiberFuturePointerState = struct {
    future: Future(u64),
    result: u64 = 0,
    failed: bool = false,
};

fn fiberFuturePointerBody(co: *Coroutine, state: *FiberFuturePointerState) void {
    state.result = co.awaitFuture(&state.future) catch {
        state.failed = true;
        return;
    };
}

fn fiberFutureErrorBody(co: *Coroutine, state: *FiberFutureErrorState) void {
    _ = co.awaitFuture(state.future) catch |err| {
        state.failed = err == FiberTestError.WorkFailed;
    };
}

const FiberWaitGroupState = struct {
    children: [2]TaskHandle,
    all_done: bool = false,
    any_done: bool = false,
};

fn fiberWaitGroupChild(co: *Coroutine, _: *usize) anyerror!void {
    try co.waitProcessFrame();
}

fn fiberWaitGroupParent(co: *Coroutine, state: *FiberWaitGroupState) anyerror!void {
    try co.waitAll(&state.children);
    state.all_done = true;
    try co.waitAny(&state.children);
    state.any_done = true;
}

const FiberResetState = struct {
    scheduler: *Scheduler,
    continued: bool = false,
};

const FiberAnyReentryState = struct {
    scheduler: *Scheduler,
    parent: TaskHandle = undefined,
    children: [3]TaskHandle = undefined,
    child_b_defer: bool = false,
    child_c_defer: bool = false,
    parent_defer: bool = false,
};

fn fiberAnyChildA(_: *Coroutine, _: *FiberAnyReentryState) void {}

fn fiberAnyChildB(co: *Coroutine, state: *FiberAnyReentryState) anyerror!void {
    defer {
        state.child_b_defer = true;
        _ = state.parent.cancel();
    }
    try co.waitSeconds(1000, .process);
}

fn fiberAnyChildC(co: *Coroutine, state: *FiberAnyReentryState) anyerror!void {
    defer state.child_c_defer = true;
    try co.waitSeconds(1000, .process);
}

fn fiberAnyParent(co: *Coroutine, state: *FiberAnyReentryState) anyerror!void {
    defer state.parent_defer = true;
    try co.waitAny(&state.children);
}

fn fiberKeeperStep(_: *TaskContext) TaskResult {
    return .{ .wait = waitSeconds(1000, .process) };
}

fn fiberResetBody(co: *Coroutine, state: *FiberResetState) void {
    _ = co;
    state.scheduler.reset();
    state.continued = true;
}

var fiber_value_context_seen: u64 = 0;

var fiber_struct_context_seen: u64 = 0;

fn fiberValueContextBody(_: *Coroutine, value: struct { number: u64, }) void {
    fiber_struct_context_seen = value.number;
}

fn fiberIntegerContextBody(_: *Coroutine, value: u64) void {
    fiber_value_context_seen = value;
}

var fiber_default_context_seen: i32 = 0;

fn fiberDefaultContextBody(_: *Coroutine, value: struct { a: i32, b: i32 = 42, }) void {
    fiber_default_context_seen = value.a + value.b;
}

const MockLoadBackend = struct {
    request_ok: bool = true,
    request_calls: usize = 0,
    polls_before_done: usize = 0,
    poll_calls: usize = 0,
    final_state: ThreadedLoadState = .loaded,
    progress_steps: []const f64 = &.{},
    return_value: ?u64 = 42,
    type_mismatch: bool = false,
    released_on_mismatch: bool = false,
    take_calls: usize = 0,

    fn request(self: *MockLoadBackend) LoadThreadedError!void {
        self.request_calls += 1;
        if (!self.request_ok) return error.RequestFailed;
    }

    fn poll(self: *MockLoadBackend, want_progress: bool) ThreadedLoadPoll {
        const idx = self.poll_calls;
        self.poll_calls += 1;
        const p: ?f64 = if (want_progress and idx < self.progress_steps.len) self.progress_steps[idx] else null;
        if (idx < self.polls_before_done) {
            return .{ .state = .in_progress, .progress = p };
        }
        return .{ .state = self.final_state, .progress = p };
    }

    fn takeResult(self: *MockLoadBackend) LoadThreadedError!u64 {
        self.take_calls += 1;
        if (self.type_mismatch) {
            self.released_on_mismatch = true;
            return error.TypeMismatch;
        }
        return self.return_value orelse error.LoadFailed;
    }
};

const MockProgressLog = struct {
    values: [8]f64 = @splat(-1.0),
    len: usize = 0,

    fn record(progress: f64, raw: ?*anyopaque) void {
        const self: *@This() = @ptrCast(@alignCast(raw.?));
        if (self.len < self.values.len) {
            self.values[self.len] = progress;
            self.len += 1;
        }
    }
};

test "clock buckets match a per-slot scan across cancellation, reuse, same-time due tasks, and large steps" {
    // A fixed sequence makes the case reproducible. Each round inserts or replaces several tasks, then compares against a per-slot decision that does not use buckets.
    var frames: DeadlineBucket("target_frame") = .{};
    var timers: DeadlineBucket("deadline") = .{};
    var waits: [default_max_tasks]HotWait = @splat(.{});
    var active: u64 = 0;
    var now: u64 = 0;
    var seed: u32 = 123;
    for (0..2048) |round| {
        for (0..7) |_| {
            seed = seed *% 1664525 +% 1013904223;
            const idx: u6 = @truncate(seed >> 13);
            const bit = @as(u64, 1) << idx;
            frames.remove(~bit);
            timers.remove(~bit);
            active &= ~bit;
            if (seed % 5 == 0) continue;
            const target = now + 1 + (seed >> 22) % 31;
            waits[idx].target_frame = target;
            waits[idx].deadline = @as(f64, @floatFromInt(target)) / 8.0;
            frames.add(bit, target);
            timers.add(bit, waits[idx].deadline);
            active |= bit;
        }
        now += if (round % 53 == 0) @as(u64, 37) else round % 3;
        var expected: u64 = 0;
        for (waits, 0..) |w, i| {
            if (now >= w.target_frame) expected |= @as(u64, 1) << @intCast(i);
        }
        expected &= active;
        try std.testing.expectEqual(expected, frames.due(now, &waits));
        try std.testing.expectEqual(expected, timers.due(@as(f64, @floatFromInt(now)) / 8.0, &waits));
        active &= ~expected;
        try std.testing.expectEqual(active, frames.first_mask | frames.later_mask);
        try std.testing.expectEqual(active, timers.first_mask | timers.later_mask);
    }
}

test "same-frame wakeups run in slot order, and reusing the last slot after a callback cancels it does not reenter in the same frame" {
    const State = struct {
        replaced: TaskHandle = .{},
        replacement: TaskHandle = .{},
        calls: usize = 0,

        fn run(ctx: *TaskContext) TaskResult {
            const self: *@This() = @ptrCast(@alignCast(ctx.userData().?));
            if (ctx.scheduler.epoch == 1) {
                return .{ .wait = if (ctx.handle.index % 2 == 0) waitProcessFrame() else waitSeconds(0.25, .process) };
            }
            if (ctx.handle.index == 0) {
                if (!self.replaced.cancel()) return .done;
                self.replacement = ctx.scheduler.start(null, run, self) catch return .done;
            }
            self.calls += 1;
            return .done;
        }
    };
    var state: State = .{};
    var scheduler = Scheduler.init(null);
    defer scheduler.shutdown();
    for (0..default_max_tasks) |_| state.replaced = try scheduler.start(null, State.run, &state);
    scheduler.tickProcess(0);
    scheduler.tickProcess(0.25);
    try std.testing.expectEqual(default_max_tasks - 1, state.calls);
    try std.testing.expect(!state.replaced.isValid());
    try std.testing.expectEqual(state.replaced.index, state.replacement.index);
    try std.testing.expect(!state.replacement.isDone());
    scheduler.tickProcess(0);
    try std.testing.expectEqual(default_max_tasks, state.calls);
    try std.testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
}

test "a same-clock timeout is unaffected by the other clock, the inner wait wins at the same time, and a cross-clock wait can time out or complete first" {
    const State = struct {
        wait: WaitSpec,
        started: bool = false,
        result: ?bool = null,

        fn run(ctx: *TaskContext) TaskResult {
            const self: *@This() = @ptrCast(@alignCast(ctx.userData().?));
            if (!self.started) {
                self.started = true;
                return .{ .wait = self.wait };
            }
            self.result = ctx.didTimeout();
            return .done;
        }
    };
    var states = [_]State{
        .{ .wait = waitTimeout(waitSeconds(0.5, .process), 0.5) },
        .{ .wait = waitTimeout(waitFrames(3, .process), 0.5) },
        .{ .wait = waitTimeout(waitPhysicsFrame(), 0.25) },
        .{ .wait = waitTimeout(waitFrames(8, .physics), 0.25) },
        .{ .wait = .{ .kind = .physics_frame, .frames = 1 } },
    };
    var scheduler = Scheduler.init(null);
    defer scheduler.shutdown();
    for (&states) |*item| _ = try scheduler.start(null, State.run, item);
    scheduler.tickProcess(0);
    scheduler.tickPhysics(10);
    try std.testing.expect(states[0].result == null and states[1].result == null);
    try std.testing.expectEqual(false, states[2].result.?);
    try std.testing.expectEqual(false, states[4].result.?);
    scheduler.tickProcess(0.25);
    try std.testing.expectEqual(true, states[3].result.?);
    scheduler.tickProcess(0.25);
    try std.testing.expectEqual(false, states[0].result.?);
    try std.testing.expectEqual(true, states[1].result.?);
    try std.testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
}

test "resetting the scheduler clears wait bitmaps and due bounds, and keeps infinite-wait and cancellation semantics" {
    const stall = struct {
        fn step(ctx: *TaskContext) TaskResult {
            return .{ .wait = switch (ctx.handle.index) {
                0 => waitSeconds(std.math.inf(f64), .process),
                1 => waitFrames(10, .physics),
                else => waitTimeout(waitSeconds(30, .process), 1),
            }, };
        }
    }.step;
    var scheduler = Scheduler.init(null);
    defer scheduler.shutdown();
    const infinite = try scheduler.start(null, stall, null);
    _ = try scheduler.start(null, stall, null);
    _ = try scheduler.start(null, stall, null);
    scheduler.tickProcess(0);
    scheduler.tickProcess(100);
    try std.testing.expect(!infinite.isDone());
    try std.testing.expect(infinite.cancel());
    scheduler.reset();
    try std.testing.expectEqual(@as(u64, 0), scheduler.waiting_mask);
    for (0..2) |ci| {
        try std.testing.expectEqual(@as(u64, 0), scheduler.timeout_mask[ci]);
        try std.testing.expectEqualDeep(DeadlineBucket("deadline"){}, scheduler.timers[ci]);
        try std.testing.expectEqualDeep(DeadlineBucket("target_frame"){}, scheduler.frames[ci]);
    }
}

test "waiting for seconds, frames, and cancellation uses a fixed-slot state machine" {
    var scheduler = Scheduler.init(null);
    var state: struct { calls: usize = 0, phase: u8 = 0, } = .{};

    const step = struct {
        fn run(ctx: *TaskContext) TaskResult {
            const value: *@TypeOf(state) = @ptrCast(@alignCast(ctx.userData().?));
            value.calls += 1;
            if (value.phase == 0) {
                value.phase = 1;
                return .{ .wait = waitSeconds(0.5, .process) };
            }
            return .done;
        }
    }.run;

    const handle = try scheduler.start(null, step, @ptrCast(&state));
    scheduler.tickProcess(0.1);
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    scheduler.tickProcess(0.4);
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    scheduler.tickProcess(0.11);
    try std.testing.expectEqual(@as(usize, 2), state.calls);
    try std.testing.expect(handle.isDone());

    const cancelled = try scheduler.start(null, step, @ptrCast(&state));
    try std.testing.expect(cancelled.cancel());
    try std.testing.expect(cancelled.isCancelled());
    scheduler.shutdown();
}

test "process and physics frame waits do not interfere with each other" {
    var scheduler = Scheduler.init(null);
    var process_calls: usize = 0;
    var physics_calls: usize = 0;
    const process_step = struct {
        fn run(ctx: *TaskContext) TaskResult {
            const count: *usize = @ptrCast(@alignCast(ctx.userData().?));
            count.* += 1;
            return .done;
        }
    }.run;
    const wait_process = struct {
        fn run(ctx: *TaskContext) TaskResult {
            const count: *usize = @ptrCast(@alignCast(ctx.userData().?));
            if (ctx.currentClock() == .physics) {
                count.* += 1;
                return .done;
            }
            return .{ .wait = waitPhysicsFrame() };
        }
    }.run;
    _ = try scheduler.start(null, process_step, @ptrCast(&process_calls));
    _ = try scheduler.start(null, wait_process, @ptrCast(&physics_calls));
    scheduler.tickProcess(0.016);
    try std.testing.expectEqual(@as(usize, 1), process_calls);
    try std.testing.expectEqual(@as(usize, 0), physics_calls);
    scheduler.tickProcess(0.016);
    try std.testing.expectEqual(@as(usize, 0), physics_calls);
    scheduler.tickPhysics(0.016);
    try std.testing.expectEqual(@as(usize, 1), physics_calls);
    scheduler.shutdown();
}

test "wait constructors record invalid input, and a negative duration is still treated as zero" {
    const nan = std.math.nan(f64);
    try std.testing.expectEqual(@as(?Error, error.InvalidWaitDuration), waitSeconds(nan, .process).invalid);
    try std.testing.expectEqual(@as(?Error, error.InvalidWaitDuration), waitTimeout(waitProcessFrame(), nan).invalid);
    // An outer timeout must not hide a problem already found by the inner wait.
    try std.testing.expectEqual(@as(?Error, error.InvalidWaitDuration), waitTimeout(waitSeconds(nan, .process), 1).invalid);
    try std.testing.expectEqual(@as(?Error, null), waitSeconds(-1, .process).invalid);
    try std.testing.expectEqual(@as(f64, 0), waitSeconds(-1, .process).seconds);
    try std.testing.expectEqual(@as(?Error, error.EmptyGroup), waitAny(&.{}).invalid);
    try std.testing.expectEqual(@as(?Error, null), waitAll(&.{}).invalid);
    const many: [max_group_tasks + 1]TaskHandle = undefined;
    try std.testing.expectEqual(@as(?Error, error.TooManyChildren), waitAll(&many).invalid);
    try std.testing.expectEqual(@as(?Error, error.TooManyChildren), waitAny(&many).invalid);
    // Nested timeouts use the shorter one.
    try std.testing.expectEqual(@as(f64, 0.5), waitTimeout(waitTimeout(waitProcessFrame(), 2), 0.5).timeout_seconds);
    try std.testing.expectEqual(@as(f64, 0.5), waitTimeout(waitTimeout(waitProcessFrame(), 0.5), 2).timeout_seconds);
}

test "a state-machine step that returns an invalid wait fails the task instead of completing immediately" {
    var scheduler = Scheduler.init(null);
    defer scheduler.shutdown();
    var calls: usize = 0;
    const step = struct {
        fn run(ctx: *TaskContext) TaskResult {
            const count: *usize = @ptrCast(@alignCast(ctx.userData().?));
            count.* += 1;
            return .{ .wait = waitAny(&.{}) };
        }
    }.run;
    const handle = try scheduler.start(null, step, @ptrCast(&calls));
    scheduler.tickProcess(0.016);
    scheduler.tickProcess(0.016);
    try std.testing.expectEqual(@as(usize, 1), calls);
    try std.testing.expect(handle.isFailed());
}

test "a Fiber receives the real error from the suspend point instead of Cancelled, and can keep waiting" {
    var scheduler = Scheduler.init(null);
    defer scheduler.shutdown();
    const Probe = struct {
        seen: [4]?anyerror = @splat(null),
        resumed: bool = false,
    };
    var probe: Probe = .{};
    const body = struct {
        fn run(co: *Coroutine, out: *Probe) !void {
            if (co.waitAny(&.{})) |_| {} else |err| out.seen[0] = err;
            if (co.waitSeconds(std.math.nan(f64), .process)) |_| {} else |err| out.seen[1] = err;
            const many: [max_group_tasks + 1]TaskHandle = undefined;
            if (co.waitAll(&many)) |_| {} else |err| out.seen[2] = err;
            if (co.waitTimeout(waitProcessFrame(), std.math.nan(f64))) |_| {} else |err| out.seen[3] = err;
            try co.waitProcessFrame();
            out.resumed = true;
        }
    }.run;
    const handle = try scheduler.spawn(null, body, &probe);
    for (0..8) |_| scheduler.tickProcess(0.016);
    try std.testing.expectEqual(@as(?anyerror, error.EmptyGroup), probe.seen[0]);
    try std.testing.expectEqual(@as(?anyerror, error.InvalidWaitDuration), probe.seen[1]);
    try std.testing.expectEqual(@as(?anyerror, error.TooManyChildren), probe.seen[2]);
    try std.testing.expectEqual(@as(?anyerror, error.InvalidWaitDuration), probe.seen[3]);
    try std.testing.expect(probe.resumed);
    try std.testing.expect(handle.isDone() and !handle.isFailed());
}

test "a failed suspend immediately returns the Future reference, and finishing the task does not cancel the background task" {
    var scheduler = Scheduler.init(null);
    defer scheduler.shutdown();
    var probe: ThreadProbe = .{};
    var future = try scheduler.spawnBlocking(u64, &cancellableThreadWorker, @ptrCast(&probe));
    defer future.deinit();
    const references = &future.state.?.references;
    const baseline = references.load(.acquire);

    const step = struct {
        fn run(ctx: *TaskContext) TaskResult {
            const value: *U64Future = @ptrCast(@alignCast(ctx.userData().?));
            return .{ .wait = waitTimeout(waitFuture(value), std.math.nan(f64)) };
        }
    }.run;
    const cancelled = try scheduler.start(null, step, @ptrCast(&future));
    const failed = try scheduler.start(null, step, @ptrCast(&future));
    scheduler.tickProcess(0);
    // Before the error is delivered, the slot must no longer hold the reference.
    try std.testing.expectEqual(baseline, references.load(.acquire));
    try std.testing.expect(cancelled.cancel());
    try std.testing.expect(!future.isCancelled());
    scheduler.tickProcess(0);
    try std.testing.expect(failed.isFailed());
    try std.testing.expect(!future.isCancelled());

    const Probe = struct { future: *U64Future, held: usize = 0, cancelled: bool = true, };
    var seen: Probe = .{ .future = &future };
    const body = struct {
        fn run(co: *Coroutine, out: *Probe) !void {
            co.task.yieldWait(waitTimeout(waitFuture(out.future), std.math.nan(f64))) catch {};
            out.held = out.future.state.?.references.load(.acquire);
            out.cancelled = out.future.isCancelled();
        }
    }.run;
    const spawned = try scheduler.spawn(null, body, &seen);
    for (0..3) |_| scheduler.tickProcess(0);
    try std.testing.expect(spawned.isDone());
    try std.testing.expectEqual(baseline, seen.held);
    try std.testing.expect(!seen.cancelled);
    try std.testing.expect(future.cancel());
}

test "waitAll, waitAny, and waitTimeout combinations observe only handle generations" {
    var scheduler = Scheduler.init(null);
    var child_a: usize = 0;
    var child_b: usize = 0;
    const one_frame = struct {
        fn run(ctx: *TaskContext) TaskResult {
            const count: *usize = @ptrCast(@alignCast(ctx.userData().?));
            count.* += 1;
            if (count.* == 1) return .{ .wait = waitProcessFrame() };
            return .done;
        }
    }.run;
    const a = try scheduler.start(null, one_frame, @ptrCast(&child_a));
    const b = try scheduler.start(null, one_frame, @ptrCast(&child_b));
    var parents: struct { all_done: usize = 0, any_done: usize = 0, children: [2]TaskHandle = undefined, } = .{ .children = .{ a, b } };
    const all_step = struct {
        fn run(ctx: *TaskContext) TaskResult {
            const value: *@TypeOf(parents) = @ptrCast(@alignCast(ctx.userData().?));
            value.all_done += 1;
            if (value.all_done == 1) return .{ .wait = waitAll(&value.children) };
            return .done;
        }
    }.run;
    const any_step = struct {
        fn run(ctx: *TaskContext) TaskResult {
            const value: *@TypeOf(parents) = @ptrCast(@alignCast(ctx.userData().?));
            value.any_done += 1;
            if (value.any_done == 1) return .{ .wait = waitAny(&value.children) };
            return .done;
        }
    }.run;
    _ = try scheduler.start(null, all_step, @ptrCast(&parents));
    _ = try scheduler.start(null, any_step, @ptrCast(&parents));
    scheduler.tickProcess(0.016);
    scheduler.tickProcess(0.016);
    scheduler.tickProcess(0.016);
    try std.testing.expectEqual(@as(usize, 2), child_a);
    try std.testing.expectEqual(@as(usize, 2), child_b);
    try std.testing.expectEqual(@as(usize, 2), parents.all_done);
    try std.testing.expect(waitTimeout(waitProcessFrame(), 0.1).kind == .timeout);
    try std.testing.expect(a.isValid() and b.isValid());
    scheduler.shutdown();
}












test "a background Future resumes on the main thread and records different worker thread ids" {
    var scheduler = Scheduler.init(null);
    defer scheduler.shutdown();

    var future = try scheduler.spawnBlocking(u64, &quickThreadWorker, null);
    defer future.deinit();
    var task_state: FutureTaskState = .{ .future = future.clone() };
    defer task_state.future.deinit();
    const handle = try scheduler.start(null, &futureTaskStep, @ptrCast(&task_state));

    scheduler.tickProcess(0);
    var spins: usize = 0;
    while (!future.isReady() and spins < 100_000) : (spins += 1) {
        std.Thread.yield() catch {};
    }
    scheduler.tickProcess(0);

    try std.testing.expect(future.isReady());
    try std.testing.expectEqual(FutureStatus.succeeded, future.status());
    try std.testing.expect(future.workerThreadId() != null);
    try std.testing.expect(future.workerThreadId().? != @as(u64, @intCast(std.Thread.getCurrentId())));
    try std.testing.expectEqual(future.workerThreadId(), future.result());
    try std.testing.expect(handle.isDone());
    try std.testing.expectEqual(@as(usize, 2), task_state.calls);
}

test "CancelToken cooperative cancellation and Scheduler.shutdown join workers" {
    var scheduler = Scheduler.init(null);
    var probe: ThreadProbe = .{};
    var future = try scheduler.spawnBlocking(u64, &cancellableThreadWorker, @ptrCast(&probe));
    defer future.deinit();

    var spins: usize = 0;
    while (!probe.started.load(.acquire) and spins < 100_000) : (spins += 1) {
        std.Thread.yield() catch {};
    }
    try std.testing.expect(probe.started.load(.acquire));
    try std.testing.expect(future.cancel());
    scheduler.shutdown();
    try std.testing.expect(probe.exited.load(.acquire));
    try std.testing.expectEqual(FutureStatus.cancelled, future.status());
}

test "cancelling a task midway abandons the Future result and runs the cleanup hook" {
    var scheduler = Scheduler.init(null);
    defer scheduler.shutdown();
    var cleanup_count: std.atomic.Value(usize) = .init(0);
    var work: CleanupWorkState = .{ .cleanup_count = &cleanup_count };
    var future = try scheduler.spawnBlockingWithCleanup(
        CleanupResult,
        &cancellableCleanupWorker,
        @ptrCast(&work),
        &cleanupResult,
    );
    defer future.deinit();

    var task_state: struct { future: Future(CleanupResult), calls: usize = 0, } = .{ .future = future.clone() };
    defer task_state.future.deinit();
    const task = struct {
        fn run(ctx: *TaskContext) TaskResult {
            const state: *@TypeOf(task_state) = @ptrCast(@alignCast(ctx.userData().?));
            state.calls += 1;
            if (state.calls == 1) return .{ .wait = waitFuture(state.future) };
            return .done;
        }
    }.run;
    const handle = try scheduler.start(null, task, @ptrCast(&task_state));
    scheduler.tickProcess(0);
    try std.testing.expect(handle.cancel());
    scheduler.tickProcess(0);
    try std.testing.expect(future.cancel() or future.isCancelled());
    scheduler.shutdown();
    task_state.future.deinit();
    future.deinit();
    try std.testing.expectEqual(@as(usize, 1), cleanup_count.load(.acquire));
}

test "a timed-out Future is cancelled synchronously before the callback and settles the background slot" {
    var scheduler = Scheduler.init(null);
    var probe: ThreadProbe = .{};
    var future = try scheduler.spawnBlocking(u64, &cancellableThreadWorker, @ptrCast(&probe));
    defer future.deinit();
    try std.testing.expectEqual(@as(usize, 1), scheduler.activeBackgroundTaskCount());

    var state: struct {
        future: U64Future,
        calls: usize = 0,
        cancelled_seen: bool = false,
    } = .{ .future = future.clone() };
    defer state.future.deinit();
    const step = struct {
        fn run(ctx: *TaskContext) TaskResult {
            const value: *@TypeOf(state) = @ptrCast(@alignCast(ctx.userData().?));
            value.calls += 1;
            if (value.calls == 1) return .{ .wait = waitTimeout(waitFuture(value.future), 0) };
            value.cancelled_seen = value.future.isCancelled();
            return .done;
        }
    }.run;
    const handle = try scheduler.start(null, step, @ptrCast(&state));
    scheduler.tickProcess(0);
    scheduler.tickProcess(0);
    try std.testing.expect(handle.isDone());
    try std.testing.expect(state.cancelled_seen);

    scheduler.shutdown();
    try std.testing.expectEqual(@as(usize, 0), scheduler.activeBackgroundTaskCount());
    try std.testing.expect(probe.exited.load(.acquire));
}

test "background slots can rotate and reuse a completed Future" {
    var scheduler = Scheduler.init(null);
    defer scheduler.shutdown();
    for (0..default_max_background_tasks + 2) |_| {
        var future = try scheduler.spawnBlocking(u64, &quickThreadWorker, null);
        var spins: usize = 0;
        while (!future.isReady() and spins < 100_000) : (spins += 1) {
            std.Thread.yield() catch {};
        }
        scheduler.tickProcess(0);
        try std.testing.expect(future.isReady());
        future.deinit();
    }
    try std.testing.expectEqual(@as(usize, 0), scheduler.activeBackgroundTaskCount());
}



































test "Fiber sequential waits keep stack locals and run defer" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    defer scheduler.shutdown();
    const State = struct {
        calls: usize = 0,
        local_after_resume: usize = 0,
        defer_ran: bool = false,
    };
    var state: State = .{};
    const run = struct {
        fn body(co: *Coroutine, value: *State) anyerror!void {
            var local: usize = 10;
            defer value.defer_ran = true;
            value.calls += 1;
            try co.waitProcessFrame();
            local += 32;
            value.local_after_resume = local;
            value.calls += 1;
        }
    }.body;
    const handle = try scheduler.spawn(null, &run, &state);
    scheduler.tickProcess(0.016);
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    try std.testing.expect(!handle.isDone());
    scheduler.tickProcess(0.016);
    try std.testing.expectEqual(@as(usize, 2), state.calls);
    try std.testing.expectEqual(@as(usize, 42), state.local_after_resume);
    try std.testing.expect(state.defer_ran);
    try std.testing.expect(handle.isDone());
}

test "Fiber cancellation unwinds defer first, and all four callback signatures compile and run" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    defer scheduler.shutdown();
    fiber_signature_counter = 0;
    var value: usize = 0;
    const error_handle = try scheduler.spawn(null, &fiberNoContextError, null);
    const void_handle = try scheduler.spawn(null, &fiberNoContextVoid, null);
    const context_handle = try scheduler.spawn(null, &fiberContextVoid, &value);
    scheduler.tickProcess(0);
    try std.testing.expectEqual(@as(usize, 2), fiber_signature_counter);
    try std.testing.expectEqual(@as(usize, 1), value);
    try std.testing.expect(error_handle.cancel());
    try std.testing.expect(error_handle.isCancelled());
    scheduler.tickProcess(0);
    try std.testing.expectEqual(@as(usize, 3), fiber_signature_counter);
    try std.testing.expect(void_handle.isDone());
    try std.testing.expect(context_handle.isDone());
}

test "Fiber awaitFuture and timeout resume on the main thread" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    defer scheduler.shutdown();
    var future = try scheduler.spawnBlocking(u64, &quickThreadWorker, null);
    defer future.deinit();
    const State = struct {
        result: u64 = 0,
        timed_out: bool = false,
    };
    var state: State = .{};
    const run = struct {
        fn body(co: *Coroutine, value: *State) anyerror!void {
            value.timed_out = !(try co.waitTimeout(waitProcessFrame(), 0));
            value.result = try co.awaitFuture(value_future.*);
        }
        var value_future: *Future(u64) = undefined;
    };
    run.value_future = &future;
    const handle = try scheduler.spawn(null, &run.body, &state);
    scheduler.tickProcess(0);
    var spins: usize = 0;
    while (!future.isReady() and spins < 100_000) : (spins += 1) std.Thread.yield() catch {};
    scheduler.tickProcess(0);
    scheduler.tickProcess(0);
    try std.testing.expect(handle.isDone());
    try std.testing.expect(state.timed_out);
    try std.testing.expect(state.result != 0);
}

test "Fiber normal completion, ordinary errors, and cancellation before the first run all release safely" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    defer scheduler.shutdown();

    const normal = try scheduler.spawn(null, &fiberNoContextVoid, null);
    const failed = try scheduler.spawn(null, &fiberOrdinaryError, null);
    const never_started = try scheduler.spawn(null, &fiberNoContextVoid, null);
    try std.testing.expect(never_started.cancel());
    try std.testing.expect(never_started.isCancelled());
    scheduler.tickProcess(0);
    try std.testing.expect(normal.isDone());
    try std.testing.expect(failed.isFailed());
    try std.testing.expect(never_started.isCancelled());
    try std.testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
}

test "a Fiber can reuse a slot after self-cancel and does not overwrite the cancelled state" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    defer scheduler.shutdown();
    var state: FiberSelfCancelState = .{ .scheduler = &scheduler };
    const handle = try scheduler.spawn(null, &fiberSelfCancelBody, &state);
    state.original = handle;
    scheduler.tickProcess(0);
    try std.testing.expect(state.cancelled_seen);
    try std.testing.expect(handle.isCancelled());
    try std.testing.expect(state.replacement != null);
    scheduler.tickProcess(0);
    try std.testing.expect(state.replacement.?.isDone());
    try std.testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
}

test "Fiber self-cancel reuses the terminal slot at the same index when slots are full" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    defer scheduler.shutdown();
    var keepers: [default_max_tasks - 1]TaskHandle = undefined;
    for (&keepers) |*keeper| keeper.* = try scheduler.start(null, &fiberKeeperStep, null);
    var state: FiberSelfCancelState = .{ .scheduler = &scheduler };
    const handle = try scheduler.spawn(null, &fiberSelfCancelBody, &state);
    state.original = handle;
    scheduler.tickProcess(0);
    try std.testing.expect(state.same_slot);
    try std.testing.expect(state.replacement != null);
    try std.testing.expect(state.cancelled_seen);
    try std.testing.expect(!handle.isValid());
    scheduler.tickProcess(0);
    try std.testing.expect(state.replacement.?.isDone());
    _ = scheduler.cancelMany(&keepers);
    try std.testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
}

test "reentrant cancel and shutdown inside defer during external cancellation do not leak" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    var state: FiberReentryState = .{ .scheduler = &scheduler };
    const handle = try scheduler.spawn(null, &fiberReentryBody, &state);
    scheduler.tickProcess(0);
    try std.testing.expect(handle.cancel());
    try std.testing.expect(state.defer_ran);
    try std.testing.expect(!state.cancel_result);
    try std.testing.expect(state.closed_in_defer);
    try std.testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
}

test "current_fiber is restored correctly when Fiber A cancels suspended Fiber B" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    defer scheduler.shutdown();
    var state: FiberCrossCancelState = undefined;
    state = .{ .target = undefined };
    const target = try scheduler.spawn(null, &fiberCrossCancelTarget, &state);
    state.target = target;
    const source = try scheduler.spawn(null, &fiberCrossCancelSource, &state);
    scheduler.tickProcess(0);
    try std.testing.expect(source.isDone());
    try std.testing.expect(target.isCancelled());
    try std.testing.expect(state.defer_ran);
    try std.testing.expect(state.target_cancelled_seen);
    try std.testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
}

test "Fiber awaitFuture propagates worker failure and cooperative cancellation" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    defer scheduler.shutdown();
    var failed_future = try scheduler.spawnBlocking(u64, &failingFutureWorker, null);
    defer failed_future.deinit();
    var failed_state: FiberFutureErrorState = .{ .future = failed_future.clone() };
    defer failed_state.future.deinit();
    const failed_handle = try scheduler.spawn(null, &fiberFutureErrorBody, &failed_state);
    scheduler.tickProcess(0);
    var spins: usize = 0;
    while (!failed_future.isReady() and spins < 100_000) : (spins += 1) std.Thread.yield() catch {};
    scheduler.tickProcess(0);
    try std.testing.expect(failed_handle.isDone());
    try std.testing.expect(failed_state.failed);

    var probe: ThreadProbe = .{};
    var cancelled_future = try scheduler.spawnBlocking(u64, &cancellableThreadWorker, @ptrCast(&probe));
    defer cancelled_future.deinit();
    var cancelled_state: FiberFutureErrorState = .{ .future = cancelled_future.clone() };
    defer cancelled_state.future.deinit();
    const cancelled_handle = try scheduler.spawn(null, &fiberFutureErrorBody, &cancelled_state);
    scheduler.tickProcess(0);
    spins = 0;
    while (!probe.started.load(.acquire) and spins < 100_000) : (spins += 1) std.Thread.yield() catch {};
    try std.testing.expect(cancelled_future.cancel());
    spins = 0;
    while (!cancelled_future.isReady() and spins < 100_000) : (spins += 1) std.Thread.yield() catch {};
    scheduler.tickProcess(0);
    try std.testing.expect(cancelled_handle.isDone());
    try std.testing.expect(!cancelled_state.failed);
}

test "an awaitFuture pointer handle still completes through the wait reference after an external deinit" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    defer scheduler.shutdown();
    var external = try scheduler.spawnBlocking(u64, &quickThreadWorker, null);
    var state: FiberFuturePointerState = .{ .future = external.clone() };
    defer state.future.deinit();
    defer external.deinit();
    const handle = try scheduler.spawn(null, &fiberFuturePointerBody, &state);
    scheduler.tickProcess(0);
    state.future.deinit();
    var spins: usize = 0;
    while (!external.isReady() and spins < 100_000) : (spins += 1) std.Thread.yield() catch {};
    scheduler.tickProcess(0);
    try std.testing.expect(handle.isDone());
    try std.testing.expect(!state.failed);
    try std.testing.expect(state.result != 0);
}

test "Fiber waitAll, waitAny, spawnWithOptions, and a by-value struct context" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    defer scheduler.shutdown();
    var child_value: usize = 0;
    const child_a = try scheduler.spawnWithOptions(null, &fiberWaitGroupChild, &child_value, .{ .stack_size = 16 * 1024 });
    const child_b = try scheduler.spawn(null, &fiberWaitGroupChild, &child_value);
    var group: FiberWaitGroupState = .{ .children = .{ child_a, child_b } };
    const parent = try scheduler.spawn(null, &fiberWaitGroupParent, &group);
    fiber_value_context_seen = 0;
    fiber_struct_context_seen = 0;
    const value_handle = try scheduler.spawn(null, &fiberValueContextBody, .{ .number = 1234 });
    const integer_handle = try scheduler.spawn(null, &fiberIntegerContextBody, 5678);
    fiber_default_context_seen = 0;
    const default_handle = try scheduler.spawn(null, &fiberDefaultContextBody, .{ .a = 7 });
    scheduler.tickProcess(0);
    try std.testing.expect(value_handle.isDone());
    try std.testing.expectEqual(@as(u64, 1234), fiber_struct_context_seen);
    try std.testing.expect(integer_handle.isDone());
    try std.testing.expectEqual(@as(u64, 5678), fiber_value_context_seen);
    try std.testing.expect(default_handle.isDone());
    try std.testing.expectEqual(@as(i32, 49), fiber_default_context_seen);
    scheduler.tickProcess(0);
    scheduler.tickProcess(0);
    scheduler.tickProcess(0);
    try std.testing.expect(parent.isDone());
    try std.testing.expect(group.all_done);
    try std.testing.expect(group.any_done);
}

test "reset inside a Fiber is rejected and scheduler invariants are preserved" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    defer scheduler.shutdown();
    var state: FiberResetState = .{ .scheduler = &scheduler };
    const handle = try scheduler.spawn(null, &fiberResetBody, &state);
    scheduler.tickProcess(0);
    try std.testing.expect(state.continued);
    try std.testing.expect(handle.isDone());
    try std.testing.expect(!scheduler.isClosed());
}

test "reentrant parent cancellation while waitAny cancels a child Fiber does not revive the parent slot" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    defer scheduler.shutdown();
    var state: FiberAnyReentryState = .{ .scheduler = &scheduler };
    state.children[1] = try scheduler.spawn(null, &fiberAnyChildB, &state);
    state.children[2] = try scheduler.spawn(null, &fiberAnyChildC, &state);
    state.children[0] = try scheduler.spawn(null, &fiberAnyChildA, &state);
    state.parent = try scheduler.spawn(null, &fiberAnyParent, &state);
    scheduler.tickProcess(0);
    scheduler.tickProcess(0);
    try std.testing.expect(state.child_b_defer);
    try std.testing.expect(state.child_c_defer);
    try std.testing.expect(state.parent_defer);
    try std.testing.expect(state.parent.isCancelled());
    try std.testing.expect(state.children[1].isCancelled());
    try std.testing.expect(state.children[2].isCancelled());
    try std.testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
}



test "the loadThreaded coroutine state machine covers immediate completion, multi-frame progress deduplication, interval/physics clock polling, and no-leak failure paths" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    defer scheduler.shutdown();

    // 1) Multi-frame load + progress deduplication + automatic final report of 1.0
    const ProgressState = struct {
        backend: MockLoadBackend,
        log: MockProgressLog = .{},
        outcome: ?LoadThreadedError!u64 = null,
    };
    var pstate: ProgressState = .{
        .backend = .{
            .polls_before_done = 3,
            .progress_steps = &.{ 0.0, 0.25, 0.25, 0.85 },
            .return_value = 9001,
        },
    };
    const pbody = struct {
        fn run(co: *Coroutine, st: *ProgressState) void {
            st.outcome = loadThreadedWithBackend(co, u64, MockLoadBackend, &st.backend, .{
                .on_progress = &MockProgressLog.record,
                .progress_user_data = @ptrCast(&st.log),
            });
        }
    }.run;
    const phandle = try scheduler.spawn(null, pbody, &pstate);
    for (0..6) |_| scheduler.tickProcess(0.016);
    try std.testing.expect(phandle.isDone());
    try std.testing.expectEqual(@as(u64, 9001), try pstate.outcome.?);
    try std.testing.expectEqual(@as(usize, 1), pstate.backend.request_calls);
    try std.testing.expectEqual(@as(usize, 4), pstate.backend.poll_calls);
    // Consecutive duplicate 0.25 values are deduplicated, and completion automatically reports 1.0 after 0.85.
    try std.testing.expectEqual(@as(usize, 4), pstate.log.len);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), pstate.log.values[0], 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.25), pstate.log.values[1], 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.85), pstate.log.values[2], 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), pstate.log.values[3], 1e-9);

    // 2) Immediate readiness + timeout_seconds=0 still succeeds first and does not time out by mistake
    var imm_state: ProgressState = .{ .backend = .{ .polls_before_done = 0, .return_value = 77 } };
    const imm_body = struct {
        fn run(co: *Coroutine, st: *ProgressState) void {
            st.outcome = loadThreadedWithBackend(co, u64, MockLoadBackend, &st.backend, .{ .timeout_seconds = 0.0 });
        }
    }.run;
    const imm_h = try scheduler.spawn(null, imm_body, &imm_state);
    scheduler.tickProcess(0.016);
    try std.testing.expect(imm_h.isDone());
    try std.testing.expectEqual(@as(u64, 77), try imm_state.outcome.?);

    // 3) Full-path checks for request failure / invalid resource / load failure / type mismatch / NaN argument errors
    const ErrCase = struct {
        backend: MockLoadBackend,
        options: LoadThreadedOptions = .{},
        want: LoadThreadedError,
    };
    const cases = [_]ErrCase{
        .{ .backend = .{ .request_ok = false }, .want = error.RequestFailed },
        .{ .backend = .{ .final_state = .invalid_resource }, .want = error.InvalidResource },
        .{ .backend = .{ .final_state = .failed }, .want = error.LoadFailed },
        .{ .backend = .{ .return_value = null }, .want = error.LoadFailed },
        .{ .backend = .{ .type_mismatch = true }, .want = error.TypeMismatch },
        .{ .backend = .{}, .options = .{ .poll_interval_seconds = std.math.nan(f64) }, .want = error.InvalidWaitDuration },
        .{ .backend = .{}, .options = .{ .timeout_seconds = std.math.nan(f64) }, .want = error.InvalidWaitDuration },
        .{ .backend = .{ .polls_before_done = 5 }, .options = .{ .timeout_seconds = -std.math.inf(f64) }, .want = error.TimedOut },
    };
    for (cases) |c_item| {
        const Holder = struct {
            backend: MockLoadBackend,
            options: LoadThreadedOptions,
            got: ?LoadThreadedError!u64 = null,
        };
        var holder: Holder = .{ .backend = c_item.backend, .options = c_item.options };
        const run_err = struct {
            fn body(co: *Coroutine, h: *Holder) void {
                h.got = loadThreadedWithBackend(co, u64, MockLoadBackend, &h.backend, h.options);
            }
        }.body;
        const eh = try scheduler.spawn(null, run_err, &holder);
        scheduler.tickProcess(0.016);
        try std.testing.expect(eh.isDone());
        try std.testing.expectError(c_item.want, holder.got.?);
        if (c_item.want == error.TypeMismatch) {
            try std.testing.expect(holder.backend.released_on_mismatch);
        }
        if (c_item.want == error.InvalidWaitDuration) {
            try std.testing.expectEqual(@as(usize, 0), holder.backend.request_calls);
        }
    }
}

test "loadThreaded supports timeout (including cross-clock timeout while polling physics frames) and unwinds defer on mid-flight cancellation" {
    var scheduler = Scheduler.init(null);
    scheduler.background_allocator = std.testing.allocator;
    defer scheduler.shutdown();

    // 1) Physics-frame polling can still return TimedOut on time when only the process clock advances
    const TimeoutState = struct {
        backend: MockLoadBackend = .{ .polls_before_done = 999 },
        outcome: ?LoadThreadedError!u64 = null,
    };
    var t_phys: TimeoutState = .{};
    const t_body = struct {
        fn run(co: *Coroutine, st: *TimeoutState) void {
            st.outcome = loadThreadedWithBackend(co, u64, MockLoadBackend, &st.backend, .{
                .clock = .physics,
                .timeout_seconds = 0.05,
            });
        }
    }.run;
    const th = try scheduler.spawn(null, t_body, &t_phys);
    scheduler.tickProcess(0.02);
    try std.testing.expect(!th.isDone());
    scheduler.tickProcess(0.06);
    try std.testing.expect(th.isDone());
    try std.testing.expectError(error.TimedOut, t_phys.outcome.?);

    // 2) poll_interval_seconds=0.10 does not skip the shorter timeout_seconds=0.04
    var t_iv: TimeoutState = .{};
    const iv_body = struct {
        fn run(co: *Coroutine, st: *TimeoutState) void {
            st.outcome = loadThreadedWithBackend(co, u64, MockLoadBackend, &st.backend, .{
                .poll_interval_seconds = 0.10,
                .timeout_seconds = 0.04,
            });
        }
    }.run;
    const iv_h = try scheduler.spawn(null, iv_body, &t_iv);
    scheduler.tickProcess(0.01);
    scheduler.tickProcess(0.04);
    try std.testing.expect(iv_h.isDone());
    try std.testing.expectError(error.TimedOut, t_iv.outcome.?);

    // 3) Mid-flight cancellation returns error.Cancelled and unwinds defer correctly
    const CancelState = struct {
        backend: MockLoadBackend = .{ .polls_before_done = 999 },
        defer_ran: bool = false,
        saw_cancelled: bool = false,
    };
    var cstate: CancelState = .{};
    const cbody = struct {
        fn run(co: *Coroutine, st: *CancelState) void {
            defer st.defer_ran = true;
            _ = loadThreadedWithBackend(co, u64, MockLoadBackend, &st.backend, .{}) catch |err| {
                st.saw_cancelled = (err == error.Cancelled);
            };
        }
    }.run;
    const ch = try scheduler.spawn(null, cbody, &cstate);
    scheduler.tickProcess(0.016);
    try std.testing.expect(!ch.isDone());
    try std.testing.expect(ch.cancel());
    try std.testing.expect(ch.isCancelled());
    try std.testing.expect(cstate.defer_ran);
    try std.testing.expect(cstate.saw_cancelled);

    // 4) Cancelling the task from inside the on_progress callback stops immediately and does not call takeResult
    const CallbackCancelState = struct {
        backend: MockLoadBackend = .{ .polls_before_done = 0, .progress_steps = &.{1.0}, .return_value = 99 },
        handle: TaskHandle = .{},
        outcome: ?LoadThreadedError!u64 = null,
        fn cancelInProgress(_: f64, raw: ?*anyopaque) void {
            const st: *@This() = @ptrCast(@alignCast(raw.?));
            _ = st.handle.cancel();
        }
    };
    var cb_cancel: CallbackCancelState = .{};
    const cb_body = struct {
        fn run(co: *Coroutine, st: *CallbackCancelState) void {
            st.outcome = loadThreadedWithBackend(co, u64, MockLoadBackend, &st.backend, .{
                .on_progress = &CallbackCancelState.cancelInProgress,
                .progress_user_data = @ptrCast(st),
            });
        }
    }.run;
    cb_cancel.handle = try scheduler.spawn(null, cb_body, &cb_cancel);
    scheduler.tickProcess(0.016);
    try std.testing.expect(cb_cancel.handle.isCancelled());
    try std.testing.expectError(error.Cancelled, cb_cancel.outcome.?);
    try std.testing.expectEqual(@as(usize, 0), cb_cancel.backend.take_calls);
    try std.testing.expectEqual(@as(usize, 0), scheduler.activeTaskCount());
}


const std = @import("std");
const Allocator = std.mem.Allocator;

const builtin = @import("builtin");

const gdzig = @import("gdzig");
const Array = gdzig.builtin.Array;
const c = gdzig.c;
const Callable = gdzig.builtin.Callable;
const Node = gdzig.class.Node;
const Object = gdzig.class.Object;
const Resource = gdzig.class.Resource;
const ResourceLoader = gdzig.class.ResourceLoader;
const SceneTree = gdzig.class.SceneTree;
const String = gdzig.builtin.String;
const StringName = gdzig.builtin.StringName;
const Variant = gdzig.builtin.Variant;

const fiber = @import("fiber.zig");
