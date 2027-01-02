//! Ergonomic RAII ownership helpers for Godot builtins and `RefCounted` objects.
//!
//! Godot copy-on-write builtins (`String`, `StringName`, `NodePath`, `Array`,
//! `Dictionary`, `Callable`, `Signal`, `Packed*Array`) and `Variant` require
//! explicit `deinit()` calls, while `RefCounted` subclasses (`Resource`,
//! `Image`, `FileAccess`, etc.) require paired `reference()` / `unreference()`
//! management.
//!
//! This module provides zero-dependency structural wrappers that work with
//! every generated GDZig builtin and `RefCounted` class:
//!
//! - `Owned(T)` (aliased as `AutoDeinit(T)`): optional-backed RAII wrapper with
//!   move-out (`take`), safe overwrite (`replace`), cloning, and idempotent `deinit`.
//! - `Ref(T)`: RAII smart handle for `RefCounted` class pointers.
//! - `Scope`: allocator-backed heterogeneous LIFO cleanup guard with pointer-stable storage.
//! - `FixedScope` / `StackScope`: zero-heap-allocation LIFO cleanup guard for hot paths.

/// Returns true if `T` is a struct or union declaring a single-argument `deinit`
/// function taking either `*T` (Godot CoW builtins) or `T` (`Variant`).
pub fn isDestructible(comptime T: type) bool {
    switch (@typeInfo(T)) {
        .@"struct", .@"union" => {},
        else => return false,
    }
    if (!@hasDecl(T, "deinit")) return false;
    const FnType = @TypeOf(T.deinit);
    if (@typeInfo(FnType) != .@"fn") return false;
    const fn_info = @typeInfo(FnType).@"fn";
    if (fn_info.param_types.len != 1) return false;
    const param = fn_info.param_types[0] orelse return false;
    return param == *T or param == T;
}

/// Returns true if `T` supports cloning via `.clone()` (`Variant`) or `.copy()` (CoW builtins).
pub fn isCloneable(comptime T: type) bool {
    switch (@typeInfo(T)) {
        .@"struct", .@"union" => {},
        else => return false,
    }
    return @hasDecl(T, "clone") or @hasDecl(T, "copy");
}

/// Returns true if `T` is a Godot `RefCounted`-like class type providing
/// `reference`, `unreference`, and `destroy`.
pub fn isRefCounted(comptime T: type) bool {
    switch (@typeInfo(T)) {
        .@"struct", .@"opaque" => {},
        else => return false,
    }
    return @hasDecl(T, "reference") and @hasDecl(T, "unreference") and @hasDecl(T, "destroy");
}

/// Returns true if `T` is an `Owned(Inner)` instantiation.
pub fn isOwned(comptime T: type) bool {
    return comptime blk: {
        if (@typeInfo(T) != .@"struct") break :blk false;
        if (!@hasDecl(T, "OwnedPayload")) break :blk false;
        if (@TypeOf(T.OwnedPayload) != type) break :blk false;
        if (!isDestructible(T.OwnedPayload)) break :blk false;
        break :blk T == Owned(T.OwnedPayload);
    };
}

/// Returns true if `T` is a `Ref(Target)` instantiation.
pub fn isRef(comptime T: type) bool {
    return comptime blk: {
        if (@typeInfo(T) != .@"struct") break :blk false;
        if (!@hasDecl(T, "Target")) break :blk false;
        if (@TypeOf(T.Target) != type) break :blk false;
        if (!isRefCounted(T.Target)) break :blk false;
        break :blk T == Ref(T.Target);
    };
}

/// Unwraps `Owned(Inner)` to `Inner` and `Ref(Target)` to `?*Target`,
/// leaving any other type unchanged.
pub fn Unwrap(comptime T: type) type {
    if (isOwned(T)) return T.OwnedPayload;
    if (isRef(T)) return ?*T.Target;
    return T;
}

/// Calls `deinit` on `value`, dispatching uniformly across `*T` and by-value `T`
/// destructors as well as `*RefCounted` pointers.
pub fn deinitValue(comptime T: type, value: *T) void {
    if (comptime isDestructible(T)) {
        const param = @typeInfo(@TypeOf(T.deinit)).@"fn".param_types[0].?;
        if (param == *T) {
            value.deinit();
        } else {
            T.deinit(value.*);
        }
        return;
    }

    if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one and isRefCounted(@typeInfo(T).pointer.child)) {
        if (value.*.unreference()) value.*.destroy();
        return;
    }

    @compileError("Type '" ++ @typeName(T) ++ "' is not a destructible builtin or RefCounted pointer");
}

/// Clones `value`, dispatching uniformly across `.clone()` (`Variant`),
/// `.copy()` (Godot CoW builtins), and `RefCounted` `.reference()`.
pub fn cloneValue(comptime T: type, value: *const T) T {
    if (comptime isCloneable(T)) {
        if (@hasDecl(T, "clone")) {
            return value.clone();
        }
        return T.copy(value.*);
    }

    if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one and isRefCounted(@typeInfo(T).pointer.child)) {
        _ = value.*.reference();
        return value.*;
    }

    @compileError("Type '" ++ @typeName(T) ++ "' does not support clone, copy, or reference");
}

/// Ownership-tracking RAII guard for a single destructor-backed Godot builtin
/// (`String`, `StringName`, `NodePath`, `Array`, `Dictionary`, `Callable`,
/// `Signal`, `Packed*Array`, or `Variant`).
///
/// Tracks moved/deinitialized state so `defer guard.deinit()` becomes a no-op
/// after `guard.take()` and double-`deinit()` is safe.
pub fn Owned(comptime T: type) type {
    if (comptime !isDestructible(T)) {
        @compileError("Owned(" ++ @typeName(T) ++ ") requires a type with `pub fn deinit(*Self) void` or `pub fn deinit(Self) void`");
    }

    return struct {
        const Self = @This();

        /// Underlying Godot builtin type managed by this guard.
        pub const OwnedPayload = T;

        inner: ?T = null,

        /// An empty (released) handle that holds no value.
        pub const empty: Self = .{ .inner = null };

        /// Takes ownership of an already-constructed `val`.
        pub fn from(val: T) Self {
            return .{ .inner = val };
        }

        /// Copies a borrowed `val` (such as a registered method parameter) into a
        /// new owned handle.
        pub fn fromCopy(val: T) Self {
            return .{ .inner = cloneValue(T, &val) };
        }

        /// Constructs a default-initialized owned value via `T.init()`.
        pub fn init() Self {
            if (comptime !@hasDecl(T, "init")) {
                @compileError(@typeName(T) ++ " does not declare a zero-argument `init()`");
            }
            return .{ .inner = T.init() };
        }

        /// Returns true if this guard currently owns a live value.
        pub fn isAlive(self: *const Self) bool {
            return self.inner != null;
        }

        /// Returns a const pointer to the owned value. Asserts the handle is alive.
        pub fn get(self: *const Self) *const T {
            return &(self.inner orelse @panic("gdzig.owned.Owned: accessed moved or deinitialized value"));
        }

        /// Returns a mutable pointer to the owned value. Asserts the handle is alive.
        pub fn getMut(self: *Self) *T {
            return &(self.inner orelse @panic("gdzig.owned.Owned: accessed moved or deinitialized value"));
        }

        /// Returns a borrowed by-value handle copy suitable for passing to Godot APIs
        /// that accept `T` by value without transferring ownership.
        pub fn value(self: *const Self) T {
            return self.inner orelse @panic("gdzig.owned.Owned: accessed moved or deinitialized value");
        }

        /// Returns the owned value if alive, or `null` if empty/moved.
        pub fn asOptional(self: *const Self) ?T {
            return self.inner;
        }

        /// Produces an independently owned clone of the current value, or `.empty`
        /// if this guard is empty.
        pub fn clone(self: *const Self) Self {
            const existing = self.inner orelse return .empty;
            return .{ .inner = cloneValue(T, &existing) };
        }

        /// Destroys any currently owned value and adopts `new_value`.
        pub fn replace(self: *Self, new_value: T) void {
            self.deinit();
            self.inner = new_value;
        }

        /// Transfers ownership out of this guard, disarming future `deinit()` calls.
        pub fn take(self: *Self) T {
            const val = self.inner orelse @panic("gdzig.owned.Owned: attempted to take from empty or moved value");
            self.inner = null;
            return val;
        }

        /// Transfers ownership out if alive, returning `null` if empty/moved.
        pub fn takeOptional(self: *Self) ?T {
            const val = self.inner orelse return null;
            self.inner = null;
            return val;
        }

        /// Destroys the owned value if alive and transitions to `.empty`. Idempotent.
        pub fn deinit(self: *Self) void {
            if (self.inner) |*val| {
                deinitValue(T, val);
                self.inner = null;
            }
        }
    };
}

/// Alias for `Owned` matching RAII guard terminology.
pub const AutoDeinit = Owned;

/// Wraps `val` in an `Owned(@TypeOf(val))` guard taking ownership.
pub fn own(val: anytype) Owned(@TypeOf(val)) {
    return .from(val);
}

/// Copies a borrowed `val` into an `Owned(@TypeOf(val))` guard.
pub fn ownCopy(val: anytype) Owned(@TypeOf(val)) {
    return .fromCopy(val);
}

/// RAII reference-counted smart handle for Godot `RefCounted` subclasses
/// (`Resource`, `Image`, `Texture2d`, `FileAccess`, custom `RefCounted` types).
pub fn Ref(comptime T: type) type {
    if (comptime !isRefCounted(T)) {
        @compileError("Ref(" ++ @typeName(T) ++ ") requires a type with `reference`, `unreference`, and `destroy`");
    }

    return struct {
        const Self = @This();

        /// Referenced Godot class type.
        pub const Target = T;

        ptr: ?*T = null,

        /// Empty (null) reference handle.
        pub const empty: Self = .{ .ptr = null };

        /// Adopts an existing reference (for example from `Resource.init()` or
        /// `ResourceLoader.load()`) without incrementing the reference count.
        pub fn adopt(ptr: *T) Self {
            return .{ .ptr = ptr };
        }

        /// Adopts an optional reference without incrementing the reference count.
        pub fn adoptOptional(ptr: ?*T) Self {
            return .{ .ptr = ptr };
        }

        /// Increments the reference count of a borrowed `ptr` and wraps it.
        pub fn retain(ptr: *T) Self {
            _ = ptr.reference();
            return .{ .ptr = ptr };
        }

        /// Increments the reference count of a borrowed optional `ptr` (if non-null) and wraps it.
        pub fn retainOptional(ptr: ?*T) Self {
            const p = ptr orelse return .empty;
            _ = p.reference();
            return .{ .ptr = p };
        }

        /// Returns true if this handle points to a live object.
        pub fn isAlive(self: *const Self) bool {
            return self.ptr != null;
        }

        /// Returns the managed pointer. Asserts the handle is non-null.
        pub fn get(self: *const Self) *T {
            return self.ptr orelse @panic("gdzig.owned.Ref: dereferenced empty Ref");
        }

        /// Returns the managed pointer or `null` if empty.
        pub fn getOptional(self: *const Self) ?*T {
            return self.ptr;
        }

        /// Retains an additional reference and returns a second `Ref(T)`, or
        /// `.empty` if this handle is empty.
        pub fn clone(self: *const Self) Self {
            const p = self.ptr orelse return .empty;
            _ = p.reference();
            return .{ .ptr = p };
        }

        /// Releases any currently held reference and adopts `new_ptr`.
        pub fn replace(self: *Self, new_ptr: ?*T) void {
            if (self.ptr == new_ptr) return;
            self.deinit();
            self.ptr = new_ptr;
        }

        /// Retains a borrowed `new_ptr` (if non-null), updates this handle, and
        /// releases any previously held reference. Safe on self-assignment,
        /// re-entrant destruction, and clearing to `null`.
        pub fn replaceRetain(self: *Self, new_ptr: ?*T) void {
            if (self.ptr == new_ptr) return;
            if (new_ptr) |p| _ = p.reference();
            const old = self.ptr;
            self.ptr = new_ptr;
            if (old) |p| {
                if (p.unreference()) p.destroy();
            }
        }

        /// Transfers ownership out without decrementing the reference count.
        pub fn take(self: *Self) *T {
            const p = self.ptr orelse @panic("gdzig.owned.Ref: attempted to take from empty Ref");
            self.ptr = null;
            return p;
        }

        /// Transfers ownership out if non-null, returning `null` if empty.
        pub fn takeOptional(self: *Self) ?*T {
            const p = self.ptr orelse return null;
            self.ptr = null;
            return p;
        }

        /// Decrements the reference count and destroys the object if it reached 0.
        /// Idempotent.
        pub fn deinit(self: *Self) void {
            if (self.ptr) |p| {
                self.ptr = null;
                if (p.unreference()) p.destroy();
            }
        }
    };
}

/// Adopts an existing `RefCounted` pointer into a `Ref` handle with type inference.
pub fn adoptRef(ptr: anytype) Ref(std.meta.Child(@TypeOf(ptr))) {
    return .adopt(ptr);
}

const CleanupEntry = struct {
    ptr: *anyopaque,
    deinit_fn: *const fn (*anyopaque) void,
    active: bool = true,
};

fn makeBuiltinDeinit(comptime T: type) *const fn (*anyopaque) void {
    return &struct {
        fn run(raw_ptr: *anyopaque) void {
            const typed: *T = @ptrCast(@alignCast(raw_ptr));
            deinitValue(T, typed);
        }
    }.run;
}

fn makeRefDeinit(comptime T: type) *const fn (*anyopaque) void {
    return &struct {
        fn run(raw_ptr: *anyopaque) void {
            const obj: *T = @ptrCast(@alignCast(raw_ptr));
            if (obj.unreference()) obj.destroy();
        }
    }.run;
}

/// Allocator-backed heterogeneous LIFO cleanup scope for Godot builtins and
/// `RefCounted` objects.
///
/// Values added via `own()` live inside an internal arena so returned `*T`
/// pointers stay valid as additional values are tracked. Calling `deinit()` or
/// `reset()` destroys all active values in reverse (LIFO) registration order.
pub const Scope = struct {
    backing: Allocator,
    arena: ArenaAllocator,
    entries: std.ArrayListUnmanaged(CleanupEntry) = .empty,

    /// Initializes an empty cleanup scope backed by `backing_allocator`.
    pub fn init(backing_allocator: Allocator) Scope {
        return .{
            .backing = backing_allocator,
            .arena = .init(backing_allocator),
        };
    }

    /// Takes ownership of a destructible builtin `val`, storing it in stable
    /// scope memory and returning a pointer to it.
    pub fn own(self: *Scope, val: anytype) Allocator.Error!*@TypeOf(val) {
        const T = @TypeOf(val);
        if (comptime !isDestructible(T)) {
            @compileError("Scope.own requires a destructible type, got " ++ @typeName(T));
        }

        const slot = try self.arena.allocator().create(T);
        slot.* = val;
        errdefer deinitValue(T, slot);

        try self.entries.append(self.backing, .{
            .ptr = @ptrCast(slot),
            .deinit_fn = makeBuiltinDeinit(T),
        });
        return slot;
    }

    /// Copies a borrowed builtin `val` and tracks the copy in this scope.
    pub fn ownCopy(self: *Scope, val: anytype) Allocator.Error!*@TypeOf(val) {
        const T = @TypeOf(val);
        const copied = cloneValue(T, &val);
        errdefer {
            var copy_mut = copied;
            deinitValue(T, &copy_mut);
        }
        return self.own(copied);
    }

    /// Adopts an existing `RefCounted` pointer so `unreference()` / `destroy()`
    /// runs on scope exit. Returns `ptr` unchanged for chaining.
    pub fn ownRef(self: *Scope, ptr: anytype) Allocator.Error!@TypeOf(ptr) {
        const Ptr = @TypeOf(ptr);
        if (comptime @typeInfo(Ptr) != .pointer or @typeInfo(Ptr).pointer.size != .one) {
            @compileError("Scope.ownRef requires a single-item pointer, got " ++ @typeName(Ptr));
        }
        const Child = @typeInfo(Ptr).pointer.child;
        if (comptime !isRefCounted(Child)) {
            @compileError("Scope.ownRef requires a RefCounted pointer, got " ++ @typeName(Ptr));
        }

        try self.entries.append(self.backing, .{
            .ptr = @ptrCast(ptr),
            .deinit_fn = makeRefDeinit(Child),
        });
        return ptr;
    }

    /// Registers an existing caller-owned variable `ptr` for LIFO cleanup on
    /// scope exit without moving it. `ptr` must outlive this `Scope`.
    pub fn deferDeinit(self: *Scope, ptr: anytype) Allocator.Error!void {
        const Ptr = @TypeOf(ptr);
        if (comptime @typeInfo(Ptr) != .pointer or @typeInfo(Ptr).pointer.size != .one) {
            @compileError("Scope.deferDeinit requires a single-item pointer, got " ++ @typeName(Ptr));
        }
        const Child = @typeInfo(Ptr).pointer.child;
        if (comptime !isDestructible(Child)) {
            @compileError("Scope.deferDeinit requires a pointer to a destructible type, got " ++ @typeName(Ptr));
        }

        try self.entries.append(self.backing, .{
            .ptr = @ptrCast(ptr),
            .deinit_fn = makeBuiltinDeinit(Child),
        });
    }

    /// Disarms cleanup for a previously `own()`ed pointer and moves the value out.
    pub fn take(self: *Scope, ptr: anytype) std.meta.Child(@TypeOf(ptr)) {
        const disarmed = self.disarm(ptr);
        std.debug.assert(disarmed);
        return ptr.*;
    }

    /// Disarms cleanup for `ptr` without running its destructor. Returns true if
    /// an active entry matching `ptr` was found.
    pub fn disarm(self: *Scope, ptr: *const anyopaque) bool {
        var i = self.entries.items.len;
        while (i > 0) {
            i -= 1;
            if (self.entries.items[i].active and self.entries.items[i].ptr == ptr) {
                self.entries.items[i].active = false;
                return true;
            }
        }
        return false;
    }

    /// Returns the number of currently active tracked entries.
    pub fn count(self: *const Scope) usize {
        var total: usize = 0;
        for (self.entries.items) |entry| {
            if (entry.active) total += 1;
        }
        return total;
    }

    /// Runs all active cleanups in LIFO order and resets internal storage for
    /// reuse (retaining allocated capacity).
    pub fn reset(self: *Scope) void {
        self.runCleanups();
        self.entries.clearRetainingCapacity();
        _ = self.arena.reset(.retain_capacity);
    }

    /// Runs all active cleanups in LIFO order and releases all scope memory.
    /// Idempotent.
    pub fn deinit(self: *Scope) void {
        self.runCleanups();
        self.entries.deinit(self.backing);
        self.entries = .empty;
        self.arena.deinit();
        self.arena = .init(self.backing);
    }

    fn runCleanups(self: *Scope) void {
        var i = self.entries.items.len;
        while (i > 0) {
            i -= 1;
            const entry = &self.entries.items[i];
            if (entry.active) {
                entry.active = false;
                entry.deinit_fn(entry.ptr);
            }
        }
    }
};

/// Errors returned by `FixedScope` when its inline capacity is exhausted.
pub const FixedScopeError = error{
    ScopeFull,
};

/// Zero-heap-allocation fixed-capacity LIFO cleanup scope for hot paths such as
/// `_process` or `_physicsProcess`.
///
/// Stores tracked values inline inside an aligned byte buffer so returned `*T`
/// pointers remain stable until `reset()` or `deinit()`.
pub fn FixedScope(comptime max_entries: usize, comptime buffer_bytes: usize) type {
    return struct {
        const Self = @This();

        entries: [max_entries]CleanupEntry = undefined,
        entry_len: usize = 0,
        buffer: [buffer_bytes]u8 align(16) = undefined,
        offset: usize = 0,

        /// An empty zero-allocation scope ready for use.
        pub const empty: Self = .{};

        /// Takes ownership of `val`, storing it inline and returning a stable pointer.
        ///
        /// If capacity is exhausted, `val` is left unowned — wait: on `error.ScopeFull`,
        /// `val` is NOT destroyed by the scope, so callers retain responsibility or
        /// may clean it up on error.
        pub fn own(self: *Self, val: anytype) FixedScopeError!*@TypeOf(val) {
            const T = @TypeOf(val);
            if (comptime !isDestructible(T)) {
                @compileError("FixedScope.own requires a destructible type, got " ++ @typeName(T));
            }
            if (self.entry_len >= max_entries) return error.ScopeFull;

            const aligned_offset = std.mem.alignForward(usize, self.offset, @alignOf(T));
            const end_offset = aligned_offset + @sizeOf(T);
            if (end_offset > buffer_bytes) return error.ScopeFull;

            const slot: *T = @ptrCast(@alignCast(self.buffer[aligned_offset..end_offset].ptr));
            slot.* = val;
            self.offset = end_offset;
            self.entries[self.entry_len] = .{
                .ptr = @ptrCast(slot),
                .deinit_fn = makeBuiltinDeinit(T),
            };
            self.entry_len += 1;
            return slot;
        }

        /// Copies a borrowed `val` and tracks the copy inline.
        pub fn ownCopy(self: *Self, val: anytype) FixedScopeError!*@TypeOf(val) {
            const T = @TypeOf(val);
            const copied = cloneValue(T, &val);
            errdefer {
                var copy_mut = copied;
                deinitValue(T, &copy_mut);
            }
            return self.own(copied);
        }

        /// Adopts an existing `RefCounted` pointer so `unreference()` / `destroy()`
        /// runs on scope exit.
        pub fn ownRef(self: *Self, ptr: anytype) FixedScopeError!@TypeOf(ptr) {
            const Ptr = @TypeOf(ptr);
            if (comptime @typeInfo(Ptr) != .pointer or @typeInfo(Ptr).pointer.size != .one) {
                @compileError("FixedScope.ownRef requires a single-item pointer, got " ++ @typeName(Ptr));
            }
            const Child = @typeInfo(Ptr).pointer.child;
            if (comptime !isRefCounted(Child)) {
                @compileError("FixedScope.ownRef requires a RefCounted pointer, got " ++ @typeName(Ptr));
            }
            if (self.entry_len >= max_entries) return error.ScopeFull;

            self.entries[self.entry_len] = .{
                .ptr = @ptrCast(ptr),
                .deinit_fn = makeRefDeinit(Child),
            };
            self.entry_len += 1;
            return ptr;
        }

        /// Registers an external caller-owned variable `ptr` for LIFO cleanup.
        pub fn deferDeinit(self: *Self, ptr: anytype) FixedScopeError!void {
            const Ptr = @TypeOf(ptr);
            if (comptime @typeInfo(Ptr) != .pointer or @typeInfo(Ptr).pointer.size != .one) {
                @compileError("FixedScope.deferDeinit requires a single-item pointer, got " ++ @typeName(Ptr));
            }
            const Child = @typeInfo(Ptr).pointer.child;
            if (comptime !isDestructible(Child)) {
                @compileError("FixedScope.deferDeinit requires a pointer to a destructible type, got " ++ @typeName(Ptr));
            }
            if (self.entry_len >= max_entries) return error.ScopeFull;

            self.entries[self.entry_len] = .{
                .ptr = @ptrCast(ptr),
                .deinit_fn = makeBuiltinDeinit(Child),
            };
            self.entry_len += 1;
        }

        /// Disarms cleanup for a previously `own()`ed pointer and moves the value out.
        pub fn take(self: *Self, ptr: anytype) std.meta.Child(@TypeOf(ptr)) {
            const disarmed = self.disarm(ptr);
            std.debug.assert(disarmed);
            return ptr.*;
        }

        /// Disarms cleanup for `ptr` without running its destructor.
        pub fn disarm(self: *Self, ptr: *const anyopaque) bool {
            var i = self.entry_len;
            while (i > 0) {
                i -= 1;
                if (self.entries[i].active and self.entries[i].ptr == ptr) {
                    self.entries[i].active = false;
                    return true;
                }
            }
            return false;
        }

        /// Returns the number of currently active tracked entries.
        pub fn count(self: *const Self) usize {
            var total: usize = 0;
            for (self.entries[0..self.entry_len]) |entry| {
                if (entry.active) total += 1;
            }
            return total;
        }

        /// Runs all active cleanups in LIFO order and resets the inline buffer for reuse.
        pub fn reset(self: *Self) void {
            var i = self.entry_len;
            while (i > 0) {
                i -= 1;
                const entry = &self.entries[i];
                if (entry.active) {
                    entry.active = false;
                    entry.deinit_fn(entry.ptr);
                }
            }
            self.entry_len = 0;
            self.offset = 0;
        }

        /// Alias for `reset()` so `defer scope.deinit();` works identically to `Scope`.
        pub fn deinit(self: *Self) void {
            self.reset();
        }
    };
}

/// Default zero-allocation stack scope sized for up to 32 Godot builtins/variants.
pub const StackScope = FixedScope(32, 1024);

const testing = struct {
    const Log = struct {
        events: [16]u8 = undefined,
        len: usize = 0,

        fn push(self: *Log, ch: u8) void {
            self.events[self.len] = ch;
            self.len += 1;
        }

        fn slice(self: *const Log) []const u8 {
            return self.events[0..self.len];
        }
    };

    // Mirrors Godot CoW builtins (`String`, `Array`, `Dictionary`, `Packed*Array`):
    // `deinit(*Self)` + `copy(Self) Self`.
    const MockString = struct {
        id: u8,
        log: *Log,
        live_count: *usize,

        pub fn create(id: u8, log: *Log, live_count: *usize) MockString {
            live_count.* += 1;
            return .{ .id = id, .log = log, .live_count = live_count };
        }

        pub fn copy(from: MockString) MockString {
            from.live_count.* += 1;
            return from;
        }

        pub fn deinit(self: *MockString) void {
            self.live_count.* -= 1;
            self.log.push(self.id);
        }
    };

    // Mirrors `Variant`: `deinit(Self)` by value + `clone(Self) Self`.
    const MockVariant = struct {
        id: u8,
        log: *Log,
        live_count: *usize,

        pub fn create(id: u8, log: *Log, live_count: *usize) MockVariant {
            live_count.* += 1;
            return .{ .id = id, .log = log, .live_count = live_count };
        }

        pub fn clone(self: MockVariant) MockVariant {
            self.live_count.* += 1;
            return self;
        }

        pub fn deinit(self: MockVariant) void {
            self.live_count.* -= 1;
            self.log.push(self.id);
        }
    };

    // Mirrors Godot `RefCounted` / `Resource`.
    const MockResource = struct {
        id: u8,
        refs: i32 = 1,
        destroyed: *bool,
        log: *Log,

        pub fn reference(self: *MockResource) bool {
            self.refs += 1;
            return true;
        }

        pub fn unreference(self: *MockResource) bool {
            self.refs -= 1;
            return self.refs == 0;
        }

        pub fn destroy(self: *MockResource) void {
            self.destroyed.* = true;
            self.log.push(self.id);
        }
    };
};

test "Owned handles pointer-deinit and value-deinit builtins, move-out, replace, and clone" {
    var log: testing.Log = .{};
    var live: usize = 0;

    {
        var s = own(testing.MockString.create('A', &log, &live));
        defer s.deinit();

        try std.testing.expect(s.isAlive());
        try std.testing.expectEqual(@as(usize, 1), live);
        try std.testing.expectEqual(@as(u8, 'A'), s.get().id);

        // Replace destroys 'A' and takes ownership of 'B'.
        s.replace(testing.MockString.create('B', &log, &live));
        try std.testing.expectEqual(@as(usize, 1), live);
        try std.testing.expectEqualStrings("A", log.slice());

        // Clone creates a second independent owner.
        var cloned = s.clone();
        defer cloned.deinit();
        try std.testing.expectEqual(@as(usize, 2), live);

        // Take moves ownership out so defer s.deinit() becomes a no-op.
        var moved = s.take();
        try std.testing.expect(!s.isAlive());
        moved.deinit();
        try std.testing.expectEqual(@as(usize, 1), live);
    }

    try std.testing.expectEqual(@as(usize, 0), live);
    try std.testing.expectEqualStrings("ABB", log.slice());

    // Verify by-value deinit (`Variant` shape) and AutoDeinit alias.
    var v: AutoDeinit(testing.MockVariant) = .from(testing.MockVariant.create('V', &log, &live));
    try std.testing.expect(isOwned(@TypeOf(v)));
    try std.testing.expectEqual(testing.MockVariant, Unwrap(@TypeOf(v)));
    try std.testing.expectEqual(i64, Unwrap(i64));
    v.deinit();
    v.deinit(); // idempotent
    try std.testing.expectEqual(@as(usize, 0), live);
    try std.testing.expectEqualStrings("ABBV", log.slice());
}

test "Ref manages reference counts across adopt, retain, clone, replace, and take" {
    var log: testing.Log = .{};
    var destroyed_a = false;
    var destroyed_b = false;
    var res_a: testing.MockResource = .{ .id = '1', .destroyed = &destroyed_a, .log = &log };
    var res_b: testing.MockResource = .{ .id = '2', .destroyed = &destroyed_b, .log = &log };

    {
        var r1 = adoptRef(&res_a);
        defer r1.deinit();
        try std.testing.expectEqual(@as(i32, 1), res_a.refs);

        var r2 = r1.clone();
        defer r2.deinit();
        try std.testing.expectEqual(@as(i32, 2), res_a.refs);

        // Retain increments refcount for borrowed pointer.
        var r3: Ref(testing.MockResource) = .retain(&res_a);
        try std.testing.expectEqual(@as(i32, 3), res_a.refs);
        r3.deinit();
        try std.testing.expectEqual(@as(i32, 2), res_a.refs);
        try std.testing.expect(!destroyed_a);

        // Replace drops one ref to res_a and adopts res_b.
        r2.replace(&res_b);
        try std.testing.expectEqual(@as(i32, 1), res_a.refs);
        try std.testing.expectEqual(@as(i32, 1), res_b.refs);

        // Take moves res_b out without releasing it.
        const raw_b = r2.take();
        try std.testing.expect(!r2.isAlive());
        try std.testing.expectEqual(&res_b, raw_b);
        try std.testing.expect(!destroyed_b);
    }

    try std.testing.expect(destroyed_a);
    try std.testing.expect(!destroyed_b);
    try std.testing.expectEqualStrings("1", log.slice());
}

test "Ref isRef/Unwrap detection, retainOptional, and replaceRetain semantics" {
    const FakeRefStruct = struct {
        pub const Target = testing.MockResource;
        ptr: ?*testing.MockResource = null,
    };
    const UnrelatedTargetStruct = struct {
        pub const Target = i64;
    };

    try std.testing.expect(isRef(Ref(testing.MockResource)));
    try std.testing.expect(!isRef(Owned(testing.MockString)));
    try std.testing.expect(!isRef(i64));
    try std.testing.expect(!isRef(FakeRefStruct));
    try std.testing.expect(!isRef(UnrelatedTargetStruct));
    try std.testing.expectEqual(?*testing.MockResource, Unwrap(Ref(testing.MockResource)));

    // Check reentrant destruction: when the old object reads the host Ref field during destroy, the field has already switched to the new object instead of a dangling old pointer.
    const ReentrantRes = struct {
        const SelfRes = @This();
        id: u8,
        refs: i32 = 1,
        destroyed: *bool,
        host_slot: ?*const anyopaque = null,
        observed_ptr_on_destroy: *?*SelfRes,

        pub fn reference(self: *SelfRes) bool {
            self.refs += 1;
            return true;
        }
        pub fn unreference(self: *SelfRes) bool {
            self.refs -= 1;
            return self.refs == 0;
        }
        pub fn destroy(self: *SelfRes) void {
            self.destroyed.* = true;
            if (self.host_slot) |raw| {
                const slot: *const Ref(SelfRes) = @ptrCast(@alignCast(raw));
                self.observed_ptr_on_destroy.* = slot.getOptional();
            }
        }
    };

    var destroyed_a = false;
    var destroyed_b = false;
    var observed_a: ?*ReentrantRes = null;
    var observed_b: ?*ReentrantRes = null;
    var res_a: ReentrantRes = .{ .id = 'A', .destroyed = &destroyed_a, .observed_ptr_on_destroy = &observed_a };
    var res_b: ReentrantRes = .{ .id = 'B', .destroyed = &destroyed_b, .observed_ptr_on_destroy = &observed_b };

    var field: Ref(ReentrantRes) = .retainOptional(null);
    try std.testing.expect(!field.isAlive());
    res_a.host_slot = &field;
    res_b.host_slot = &field;

    // Borrowed pointer write: replaceRetain changes refs from 1 to 2; after the caller returns the borrow, only the host holds 1.
    field.replaceRetain(&res_a);
    try std.testing.expectEqual(@as(i32, 2), res_a.refs);
    try std.testing.expect(!res_a.unreference());
    try std.testing.expectEqual(@as(i32, 1), res_a.refs);

    // Self-assignment must be a safe no-op when refs == 1 and must not destroy early.
    field.replaceRetain(&res_a);
    try std.testing.expectEqual(@as(i32, 1), res_a.refs);
    try std.testing.expect(!destroyed_a);

    // Replace with res_b: retain res_b first (1->2), switch the slot, then destroy res_a; when res_a is destroyed, reading the slot must see &res_b.
    field.replaceRetain(&res_b);
    try std.testing.expect(destroyed_a);
    try std.testing.expectEqual(@as(?*ReentrantRes, &res_b), observed_a);
    try std.testing.expectEqual(@as(i32, 2), res_b.refs);
    try std.testing.expect(!res_b.unreference());
    try std.testing.expectEqual(@as(i32, 1), res_b.refs);

    // Clear and release: res_b drops to zero and is destroyed, and the destroy callback must see null when it reads the slot.
    field.replaceRetain(null);
    try std.testing.expect(destroyed_b);
    try std.testing.expectEqual(@as(?*ReentrantRes, null), observed_b);
    try std.testing.expect(!field.isAlive());

    // Repeated clearing and retainOptional(non-null) are safe.
    field.replaceRetain(null);
    var res_c: ReentrantRes = .{ .id = 'C', .destroyed = &destroyed_b, .observed_ptr_on_destroy = &observed_b };
    destroyed_b = false;
    var held_c = Ref(ReentrantRes).retainOptional(&res_c);
    try std.testing.expectEqual(@as(i32, 2), res_c.refs);
    held_c.deinit();
    try std.testing.expectEqual(@as(i32, 1), res_c.refs);
    try std.testing.expect(!destroyed_b);
}

test "Scope destroys heterogeneous values in LIFO order, supports take and reset" {
    var log: testing.Log = .{};
    var live: usize = 0;
    var destroyed_res = false;
    var res: testing.MockResource = .{ .id = 'R', .destroyed = &destroyed_res, .log = &log };

    var scope: Scope = .init(std.testing.allocator);
    defer scope.deinit();

    const s1 = try scope.own(testing.MockString.create('1', &log, &live));
    const v1 = try scope.own(testing.MockVariant.create('2', &log, &live));
    _ = try scope.ownRef(&res);

    var external = testing.MockString.create('3', &log, &live);
    try scope.deferDeinit(&external);

    try std.testing.expectEqual(@as(usize, 4), scope.count());
    try std.testing.expectEqual(@as(u8, '1'), s1.id);
    try std.testing.expectEqual(@as(u8, '2'), v1.id);

    // Take v1 out before reset so scope skips it.
    var taken = scope.take(v1);
    try std.testing.expectEqual(@as(usize, 3), scope.count());

    scope.reset();
    try std.testing.expectEqual(@as(usize, 0), scope.count());
    try std.testing.expect(destroyed_res);
    try std.testing.expectEqualStrings("3R1", log.slice());
    try std.testing.expectEqual(@as(usize, 1), live);

    // Reuse scope after reset.
    _ = try scope.own(testing.MockString.create('4', &log, &live));
    taken.deinit();
    scope.deinit();

    try std.testing.expectEqual(@as(usize, 0), live);
    try std.testing.expectEqualStrings("3R124", log.slice());
}

test "FixedScope runs with zero heap allocations and reports ScopeFull" {
    var log: testing.Log = .{};
    var live: usize = 0;

    var scope: FixedScope(2, 128) = .empty;
    defer scope.deinit();

    const a = try scope.own(testing.MockString.create('A', &log, &live));
    const b = try scope.own(testing.MockVariant.create('B', &log, &live));
    try std.testing.expectEqual(@as(u8, 'A'), a.id);
    try std.testing.expectEqual(@as(u8, 'B'), b.id);

    var extra = testing.MockString.create('C', &log, &live);
    try std.testing.expectError(error.ScopeFull, scope.own(extra));
    extra.deinit();

    scope.deinit();
    try std.testing.expectEqual(@as(usize, 0), live);
    try std.testing.expectEqualStrings("CBA", log.slice());
}

test "FixedScope supports ownCopy, ownRef, deferDeinit, and take" {
    var log: testing.Log = .{};
    var live: usize = 0;
    var destroyed_res = false;
    var res: testing.MockResource = .{ .id = 'R', .destroyed = &destroyed_res, .log = &log };

    var scope: StackScope = .empty;
    defer scope.deinit();

    var borrowed = testing.MockString.create('B', &log, &live);
    const copied = try scope.ownCopy(borrowed);
    const taken_ptr = try scope.own(testing.MockString.create('T', &log, &live));
    _ = try scope.ownRef(&res);
    try scope.deferDeinit(&borrowed);

    try std.testing.expectEqual(@as(usize, 3), live);
    try std.testing.expectEqual(@as(u8, 'B'), copied.id);

    var taken = scope.take(taken_ptr);
    scope.reset();
    try std.testing.expect(destroyed_res);
    try std.testing.expectEqual(@as(usize, 1), live);
    try std.testing.expectEqualStrings("BRB", log.slice());

    taken.deinit();
    try std.testing.expectEqual(@as(usize, 0), live);
    try std.testing.expectEqualStrings("BRBT", log.slice());
}

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
