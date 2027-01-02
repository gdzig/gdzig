# gdzig Async Coroutine Design

## Goals and constraints

Async features run on the Godot main thread. The target platform is Windows x86_64 with Godot 4.8. The implementation must satisfy the following conditions:

- Coroutine suspend and resume happen only on the main thread. Pure Zig blocking work can run on a background worker, but the worker must not access Godot objects across threads.
- A task has an explicit slot, generation, and state. After cancellation, no stale callback can wake the task again.
- When a task stores a Godot value, it uses an owned `Variant`. Cancellation, completion, signal disconnection, and scheduler shutdown all follow the same release path.
- When a node leaves the scene tree, an object is deleted, the extension exits, or hot reload happens, tasks and signal connections must be cleanable.
- The common path uses fixed-capacity arrays and does not depend on per-frame heap allocation. Copying signal arguments may still be performed inside a Godot `Variant`; that is the cost of value semantics itself.

## Design context

### Zig 0.17.1 standard library

Zig 0.17.1 no longer provides a stackful coroutine runtime suitable as a public API. Language-level async syntax and the old `async` runtime model cannot serve as a stable foundation. The basic task API therefore uses an explicit state machine. The standard library's `std.mem`, fixed-length arrays, error unions, and function pointers are enough to build a task pool without dangling references. The task pool does not use `ArrayList` as a hot-path container, and it does not use `anyframe` or an undefined coroutine stack. Cases that need to keep local variables are handled by the Fiber platform layer described later, which provides an explicit stack and context switching.

### gdzig value and object model

`Callable`, `Signal`, and `Variant` are Godot builtin value types. Copying these values increases a reference count or copies internal data, and `deinit` must be called when they are no longer used. `Owned(T)`, `Ref(T)`, and `Scope` provide general ownership wrappers, but a task slot needs to scan and release everything at once on cancellation, so storing initialized values directly in the slot and using one cleanup function is more direct.

A raw Godot `Object` pointer cannot prove long-term validity. An object has a unique `getInstanceId`, which can be queried in ObjectDB through `general.isInstanceIdValid`. A slot caches both the instance ID and the pointer needed for the connection, but it validates the ID before every access. Only after validation succeeds is the cached pointer passed to a Godot method.

### Callable, Signal, and SceneTree

Godot's `Object.connectRaw` accepts a signal name, a `Callable`, and connection options. A `Callable` can be created with `GDExtensionCallableCustomInfo2`. The custom callback receives an array of `Variant` pointers, the argument count, and a call-error slot. The frame scheduler connects `SceneTree.ProcessFrame` and `SceneTree.PhysicsFrame`, and both connections use a custom Callable. When waiting for an arbitrary signal, the slot stores the signal source instance ID, the signal name, and a custom Callable, and sets `connect_one_shot`. After one emission, the arguments are copied first, then the connection is disconnected, and finally the task is marked runnable.

`SceneTree.ProcessFrame` and `PhysicsFrame` do not carry delta themselves. During automatic scheduling, the frame interval is read from `getProcessDeltaTime` or `getPhysicsProcessDeltaTime` on the scene tree root. Tests and hosts can also call `tickProcess(delta)` and `tickPhysics(delta)` directly, so they do not depend on Godot.

### Background thread bridge

The background bridge accepts only pure Zig workers. The worker signature is `BlockingFn(T)`. It receives a pollable `CancelToken` and a user data pointer, and returns `anyerror!T`. The worker must not access Godot objects, `Variant`, `Callable`, ObjectDB, or any GDExtension function. After the result is written to the Future shared slot, the worker publishes the state with a release atomic store. The main-thread tick reads the state with an acquire atomic load, then the main thread runs `std.Thread.join` and resumes the waiting task.

Each Future shared state is protected by four kinds of references. The user Future handle, the Scheduler background slot, the worker thread, and the `waitFuture` task each hold a reference. An early release by any party only drops its own reference, and the state is reclaimed only by the last reference. `deinit` releases the handle, and `abandon` also requests cooperative cancellation. The result can be read as a copy with `result()`, or moved out with `take()`. When a complex pure Zig result needs to be released, use `spawnBlockingWithCleanup` to register a cleanup hook. The hook runs if the Future is abandoned and the result was not moved out.

An example state machine:

```zig
const input = .{ .count = 10000 };
var future = try scheduler.spawnBlocking(u64, &sumWorker, @ptrCast(&input));
defer future.deinit();

const state = .{ .future = future.clone(), .node = node };
const task = try scheduler.start(node, &step, @ptrCast(&state));

fn step(ctx: *gdzig.async.TaskContext) gdzig.async.TaskResult {
    const state: *State = @ptrCast(@alignCast(ctx.userData().?));
    if (!state.started) {
        state.started = true;
        return .{ .wait = gdzig.async.waitFuture(state.future) };
    }
    state.node.result = state.future.result() orelse 0;
    return .done;
}
```

`waitFuture` adds a wait reference when it is constructed, so the user can release their own Future handle after the wait starts. Task cancellation, a node leaving the tree, destruction of the signal source, and scheduler shutdown all release the wait reference and set the cancellation flag for the worker. The worker must poll the flag. Blocking system calls should be chosen by the caller in an interruptible or timed form. `Scheduler.activeBackgroundTaskCount()` can be used before exit to check how many workers are still managed by the scheduler.

### Hot reload, PredeleteTracker, and DestroyGuard

The existing hot-reload code uses `DestroyGuard` to prevent `Object.destroy` and `free_instance_func` from reentering each other, and uses `PredeleteTracker` to distinguish permanent deletion from hot-reload reconstruction. The async module does not modify these core implementations, but follows the same lifetime rules:

1. All long-lived task callbacks enter the scheduler through fixed slots and generation checks.
2. The node that owns a task additionally connects the one-shot `Node.TreeExiting` signal. When the node leaves the tree, associated tasks are cancelled immediately.
3. Before each frame is processed, the owner and the signal source are validated with the ObjectDB instance ID. An invalid object only runs slot cleanup and does not dereference the old pointer.
4. Call `Scheduler.shutdown` before extension exit or hot reload. It marks shutdown first, then disconnects frame signals, all waited signals, and node-exit signals, releases every `Callable` and `Variant`, and finally clears the slots.
5. The custom Callable `free_func` does not release the slot. Slots are released only by the scheduler, so the callback context is not reclaimed while Godot still holds a Callable copy. The callback context always lives in the scheduler's fixed array, and a callback from an old generation returns quickly.

The background side also sets `CancelToken` on every worker first, then `join`s them one by one. `shutdown` returns only after every worker has exited and released its worker reference. After it returns, no background code from the current DLL is still running, which meets the settling requirement for hot reload and DLL unload.

Before the extension is unloaded, externally held Future handles should still be released, or `abandon` should be called. `shutdown` is responsible for settling Scheduler and worker references. The lifetime of an external handle itself is managed by the caller.

The caller should run `shutdown` at the extension's minimum deinitialization level, and `init` again on the next initialization. This way Godot does not keep signal connections that point at old code after the DLL has been unloaded.

## State machine and API

### Task callback

A task is driven by `TaskStepFn`. The callback receives a `TaskContext`, reads user data, signal arguments, and the current delta, and then returns a `TaskResult`:

- `done` means the task is complete.
- `again` means the task continues on the next scheduling pass.
- `wait` carries a `WaitSpec` that describes seconds, frames, a signal, or a combined condition.

This is an explicit state machine. The user can store state in the struct pointed to by `userdata`, switch on that state in the callback, and return waits such as `waitSeconds` or `waitProcessFrame`. It does not save the Zig stack, and it does not require local variables to be kept across frames.

## Stackful coroutine Fiber layer

`Coroutine` can be used when local variables need to be written sequentially. The Fiber layer is still driven by the same `Scheduler`, and the ordinary state-machine API can be mixed with the Fiber API. A Fiber runs only on the main thread. When it waits, it saves the Zig stack and local variables. Worker threads can still use only pure Zig data.

### Platform context

Windows uses the native Win32 Fiber API. On first use, `IsThreadAFiber` is called first, and `ConvertThreadToFiber` is called only if the host thread has not already been converted. A host thread that is already a Fiber reads FiberData from the TEB directly. Creation, switching, and destruction use `CreateFiber`, `SwitchToFiber`, and `DeleteFiber` respectively. Extension unload does not call `ConvertFiberToThread`, so it does not disturb Godot's host thread.

Non-Windows x86_64 and aarch64 use a lightweight context switch that saves callee-saved registers. The Fiber stack is allocated with the scheduler allocator and aligned to 16 bytes. Other architectures return `error.FiberUnsupported` from `spawn`, and the project can still be checked by cross-compilation.

### Public API

Scheduler methods:

```zig
pub const SpawnOptions = struct {
    stack_size: usize = fiber_platform.default_stack_size,
};

pub fn Scheduler.spawn(
    self: *Scheduler,
    owner: anytype,
    comptime function: anytype,
    ctx: FiberContextParam(function),
) Error!TaskHandle;

pub fn Scheduler.spawnWithOptions(
    self: *Scheduler,
    owner: anytype,
    comptime function: anytype,
    ctx: FiberContextParam(function),
    options: SpawnOptions,
) Error!TaskHandle;

pub fn gdzig.async.spawn(owner: anytype, comptime function: anytype, ctx: FiberContextParam(function)) Error!TaskHandle;
pub fn gdzig.async.spawnWithOptions(
    owner: anytype,
    comptime function: anytype,
    ctx: FiberContextParam(function),
    options: SpawnOptions,
) Error!TaskHandle;
```

The global convenience entry uses `gdzig.async.global`. When the global scheduler is not yet attached to a `SceneTree` and `owner` is a Node that can obtain `getTree()`, the top-level `gdzig.async.spawn` automatically calls `attach(owner.getTree())`. A local `Scheduler` does not attach automatically because the owner changes, and a local scheduler keeps the deterministic semantics of manual `tickProcess` or `tickPhysics`. The existing `Scheduler.start` keeps its original behavior.

Callbacks support four forms. For a two-parameter callback, the `ctx` parameter type is inferred from the callback signature by `FiberContextParam(function)`. A one-parameter callback uses `?void`. Zig's native result-location semantics handle default fields, nested anonymous structs, comptime_int, pointer nullability, and const promotion, and reject unrelated named structs or extra fields:

```zig
fn (*Coroutine, Ctx) anyerror!void
fn (*Coroutine, Ctx) void
fn (*Coroutine) anyerror!void
fn (*Coroutine) void
```

A by-value `ctx` is copied into a Fiber-private slot. If `ctx` is a pointer, the private slot stores only the pointer value, and the pointed-to data must outlive the coroutine. The callback function is a compile-time parameter, so the caller does not need to write `ptrCast` or `alignCast`.

`Coroutine` method signatures:

```zig
pub fn waitSeconds(self: *Coroutine, seconds: f64, clock: Clock) Error!void;
pub fn waitProcessFrame(self: *Coroutine) Error!void;
pub fn waitPhysicsFrame(self: *Coroutine) Error!void;
pub fn waitFrames(self: *Coroutine, frames: u32, clock: Clock) Error!void;
pub fn waitSignal(self: *Coroutine, emitter: anytype, signal_name: StringName) Error![]const Variant;
pub fn waitTypedSignal(self: *Coroutine, emitter: anytype, comptime SignalType: type) Error![]const Variant;
pub fn signalArgs(self: *const Coroutine) []const Variant;
pub fn waitAll(self: *Coroutine, handles: []const TaskHandle) Error!void;
pub fn waitAny(self: *Coroutine, handles: []const TaskHandle) Error!void;
pub fn waitTimeout(self: *Coroutine, spec: WaitSpec, seconds: f64) Error!bool;
pub fn awaitFuture(self: *Coroutine, future: anytype) anyerror!FutureResultType(@TypeOf(future));
pub fn yield(self: *Coroutine) Error!void;
```

The Variant slice returned by `waitSignal` and `waitTypedSignal` is borrowed until the next `wait*` or `yield` call. When `waitTimeout` successfully waits for a signal, the same round of signal arguments can be read through `signalArgs()`. On cancellation or destruction of the signal source, the old slice is not returned. The caller should read it only in the synchronous code after the current resume.

### Suspend failure

A wait description is constructed by an ordinary function. Problems found by the constructor are recorded on `WaitSpec.invalid`, and are reported at suspend time together with errors from the connection stage: a NaN duration, an empty or destroyed signal source, a connection failure, a released `Future`, an empty `waitAny` list, a combination of more than 16 handles, or more than 16 signal arguments. The scheduler does not finish the task directly during suspend. Instead, it delivers the error to the coroutine wait method. A `Scheduler.start` state machine has no error channel, so it logs a warning and becomes `failed`.

### Cancellation unwind and release

When a Fiber task is cancelled, the slot is first marked `cancelled`, removed from the scheduler slot, and the active count is decremented. Then the coroutine cancellation flag is set. If the Fiber is waiting, the scheduler immediately switches back to that Fiber so the wait method returns `error.Cancelled`. The error union unwinds up the native Zig call stack, and every `defer` and `errdefer` runs. After the Fiber returns to the host, the FiberTask, context, wait references, signal arguments, and platform stack are released. This order guarantees that a reentrant `cancel`, `cancelOwner`, or `shutdown` inside defer can observe only the terminal state, and does not decrement or destroy twice.

A node's `TreeExiting`, an invalid ObjectDB entry, `Scheduler.shutdown()`, and an explicit `TaskHandle.cancel()` all reuse this path. `shutdown` handles only active slots, and the historical state of completed handles is not rewritten. `Scheduler.reset()` is rejected while a tick or Fiber callback is active, so scheduler state that is in use is not overwritten in place. `shutdown` cancels and settles active Fibers and background workers one by one. After it returns, no code from the current DLL is still running on a background thread or a Fiber stack.

If the user function returns `error.Cancelled`, the task state is `cancelled`. Other errors mark the task `failed` and record the error name. After a Fiber has ended, the scheduler slot is released first, and then the platform stack and context memory are reclaimed, so a Fiber never deletes its own stack from inside itself.

### Limitations

- A Fiber may resume only on the main thread that created it. `Coroutine` methods cannot be called from a worker thread.
- A Fiber that is doing pure computation and has not passed a wait point cannot be preempted asynchronously. A cancellation request records the flag first, and `defer` can unwind only after the function returns or the next wait method is called.
- Hot reload does not save a Fiber stack snapshot. `shutdown` must be called when the extension exits, and old Fibers are cancelled and released. Coroutines need to be started again after reload.
- The Fiber stack size is the fixed `SpawnOptions.stack_size`. Deep recursion or very large local variables should increase the stack explicitly. Stack exhaustion is an error in the user function.
- The POSIX backend saves the general-purpose and floating-point registers required by the ABI, but it does not save MXCSR, the x87 FCW, or FPCR. The Windows backend uses `CreateFiber`, which is compatible with the host thread. Code that changes the floating-point control word should not rely on it staying the same across a wait point.
- If the extension uses a lower initialization level, it should still call `gdzig.async.shutdown()` before scene-level resources are unregistered, so coroutines that depend on scene objects settle first.

### Basic waits

- `waitSeconds(seconds, .process)` accumulates time with ordinary frames.
- `waitSeconds(seconds, .physics)` accumulates time with physics frames.
- `waitProcessFrame()` waits for one ordinary frame.
- `waitPhysicsFrame()` waits for one physics frame.
- `waitFrames(n, clock)` waits for a given number of ordinary or physics frames.
- `waitSignal(object, signal_name)` waits for any Godot signal and copies the arguments to `TaskContext.signalArgs()`.

`waitFrames(0, ...)` and a non-positive number of seconds resume on the next scheduling pass, so a slot that waits forever is not created.

### Task handles and combinations

A `TaskHandle` consists of a slot index, a generation, and the scheduler address. The cancellation interface accepts only a handle that still matches the current generation, so an old handle cannot cancel a new task. The scheduler provides single cancellation, cancellation by owner, and batch cancellation.

`waitAll`, `waitAny`, and `waitTimeout` are combination constructors of `WaitSpec`. They store only a fixed number of child handles and do not allocate a growable list:

- `waitAll` resumes after every child task has completed or been cancelled.
- `waitAny` resumes after any child task has completed or been cancelled, and can cancel the remaining child tasks according to policy.
- `waitTimeout` resumes when the inner condition completes first or the seconds run out. `TaskContext.didTimeout()` reports whether it timed out.

When a Future is abandoned by timeout, its `CancelToken` is set synchronously, and the Scheduler then continues to join the worker.

Combined waits observe only handle state and do not hold child-task pointers. Cancelling a parent task does not automatically release a child task that is still referenced by another parent task. The caller can cancel a batch explicitly.

## Cleanup order and invariants

The slot cleanup order is fixed: mark `cancelled`, prevent reentry, disconnect the waited signal, disconnect the node-exit signal, release signal-argument `Variant`s, and clear the user-data reference. The next time the slot is reused, the generation is incremented and the slot returns to the ready state. A signal callback first checks that the scheduler is not shut down, that the slot index is in range, that the generation matches, and that the slot is still waiting for a signal. If any condition fails, it returns immediately.

After the scheduler is shut down, every public operation returns `SchedulerClosed` or `InvalidHandle`. The shutdown function is idempotent and can be called repeatedly during extension deinitialization and test cleanup. The module does not write any task state into Godot metadata, so hot reload does not serialize an old DLL address onto an object.

## Test strategy

Standalone unit tests use manual `tickProcess` and `tickPhysics` to verify slots, generations, cancellation, frame counts, and combined conditions, without Godot. Integration tests create a scheduler on a real Godot main thread and verify frame signals, seconds, signal-argument copying, one-shot disconnection, cancellation on node destruction, and scheduler shutdown. At the end of a test, the active task count, active connection count, and instance validity are checked, to make sure no ObjectDB or memory resources remain.

## Asynchronous resource loading

`Coroutine.loadThreaded` and `Coroutine.loadThreadedWithOptions` start `ResourceLoader.loadThreadedRequest` and suspend the coroutine until the resource is ready. Both return an owned `gdzig.Ref(T)`. `T` must be `Resource` or a `RefCounted` subclass. The path may be a UTF-8 slice or a `gdzig.builtin.String`.

`loadThreaded` uses the default options: poll every frame on the process clock, and do not time out.

`LoadThreadedOptions` controls:

- `type_hint`: optional Godot type hint. The default lets Godot choose the loader, then Zig downcasts to `T`.
- `use_sub_threads`: allow multithreaded loading of subresources.
- `cache_mode`: resource cache policy. The default is `.cache_mode_reuse`.
- `clock`: frame clock used to poll status. The default is `.process`.
- `poll_interval_seconds`: seconds between polls. `0` polls every frame. `NaN` returns `error.InvalidWaitDuration`.
- `timeout_seconds`: optional timeout. `null` or positive infinity means no timeout. A timeout returns `error.TimedOut`.
- `on_progress`: optional main-thread callback. It runs when progress is first read or changes, and reports `1.0` when loading completes.
- `progress_user_data`: pointer passed through to `on_progress`.

Failure cases include `error.InvalidPath`, `error.RequestFailed`, `error.InvalidResource`, `error.LoadFailed`, `error.TypeMismatch`, and `error.TimedOut`. Cancellation returns `error.Cancelled`.

If the coroutine is cancelled, the load times out, or the loaded resource cannot be downcast to `T`, the temporary reference is released. A failed downcast does not leak.

```zig
fn onProgress(progress: f64, user_data: ?*anyopaque) void {
    _ = user_data;
    _ = progress;
}

fn loadTown(co: *gdzig.Coroutine) !void {
    var scene = try co.loadThreaded(gdzig.class.PackedScene, "res://main.tscn");
    defer scene.deinit();

    var detailed = try co.loadThreadedWithOptions(gdzig.class.PackedScene, "res://main.tscn", .{
        .use_sub_threads = true,
        .poll_interval_seconds = 0.05,
        .timeout_seconds = 8.0,
        .on_progress = onProgress,
    });
    defer detailed.deinit();
}
```

The caller owns the returned `Ref(T)` and must call `deinit`.

