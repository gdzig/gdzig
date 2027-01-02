//! Hot-reload state preservation, synchronous destruction re-entrancy guards,
//! and refcounted class metadata lifetime helpers.
//!
//! This module provides standalone building blocks for GDExtension hot reload
//! and teardown safety:
//!
//! - `DestroyGuard`: thread-local re-entrancy stack replacing heap-allocated
//!   Godot instance bindings, so no stale DLL callbacks survive reload (#302).
//! - `PredeleteTracker`: distinguishes permanent `Object::~Object()` teardown
//!   (`NOTIFICATION_PREDELETE`) from hot-reload `free_instance_func`.
//! - `ClassMetadata`: atomically refcounted `class_userdata` storage that
//!   outlives `Registry.deinit()` when late-teardown objects survive `exit()` (#257).
//! - `unregisterLevel`: unregisters classes in descending inheritance depth and
//!   reverse registration order so inheritors always unregister before parents.
//! - `saveState` / `restoreState` & `initDefaultInstance`: schema-safe field
//!   snapshotting and default `recreate_instance_func` construction.

/// Godot `Object` metadata key used to stash serialized state across DLL reload.
pub const state_meta_key: [:0]const u8 = "__gdzig_hot_reload_state";

/// Godot `Object` metadata key used to stash portable signal connections across DLL reload.
pub const connections_meta_key: [:0]const u8 = "__gdzig_hot_reload_connections";

/// Marker key distinguishing portable `Callable` descriptors inside `GodotDictionaryStore`.
pub const callable_descriptor_tag: [:0]const u8 = "__gdzig_callable_v1";

/// Decision produced when evaluating whether a saved signal connection should be
/// reconnected after hot reload.
pub const ConnectionRestoreAction = enum {
    reconnect,
    skip_already_connected,
    skip_dead_endpoint,
    skip_missing_member,
};

/// Returns true when a `Callable` targets a live Godot object method and can be
/// portably serialized as `(object_id, method, bound_args, unbind_count)` across DLL reload.
/// Godot 4 sets bit 63 on `RefCounted` object IDs (negative when viewed as `i64`),
/// so any non-zero `object_id` is valid.
pub inline fn shouldSnapshotCallable(object_id: i64, method_is_empty: bool) bool {
    return object_id != 0 and !method_is_empty;
}

/// Pure decision function for idempotent, schema-safe signal restoration across hot reload.
pub inline fn evaluateConnectionRestore(
    source_alive: bool,
    target_alive: bool,
    has_signal: bool,
    has_method: bool,
    already_connected: bool,
) ConnectionRestoreAction {
    if (!source_alive or !target_alive) return .skip_dead_endpoint;
    if (!has_signal or !has_method) return .skip_missing_member;
    if (already_connected) return .skip_already_connected;
    return .reconnect;
}

/// Active destruction direction tracked by `DestroyGuard`.
pub const DestroyPhase = enum {
    /// Zig code called `Object.destroy()`, which is currently inside `raw.objectDestroy()`.
    user_destroying,
    /// Godot invoked `free_instance_func`, which is currently inside `T.destroy()`.
    engine_destroying,
};

/// Synchronous, thread-local destruction re-entrancy guard.
///
/// Replaces Godot instance bindings for preventing mutual recursion between
/// `Object.destroy()` and `free_instance_func`. Because no binding is attached
/// to the engine `Object`, hot reload leaves zero DLL callback pointers on
/// surviving objects and never triggers pool leaks at extension teardown.
pub const DestroyGuard = struct {
    const max_depth = 64;

    const Frame = struct {
        object: *const anyopaque,
        phase: DestroyPhase,
    };

    threadlocal var stack: [max_depth]Frame = undefined;
    threadlocal var depth: usize = 0;

    /// Scoped guard returned by `beginUserDestroy` or `beginEngineDestroy`.
    /// Must be released via `defer guard.end()`.
    pub const Handle = struct {
        object: *const anyopaque,
        phase: DestroyPhase,
        active: bool = true,

        /// Pops this destruction frame from the thread-local stack. Idempotent.
        pub inline fn end(self: *Handle) void {
            if (!self.active) return;
            self.active = false;

            const d = depth;
            if (d == 0) return;
            const top = d - 1;
            if (stack[top].object == self.object and stack[top].phase == self.phase) {
                depth = top;
                return;
            }
            endSlow(self, top);
        }

        noinline fn endSlow(self: *const Handle, start_idx: usize) void {
            @branchHint(.cold);
            var idx = start_idx;
            while (idx > 0) {
                idx -= 1;
                if (stack[idx].object == self.object and stack[idx].phase == self.phase) {
                    var shift = idx;
                    while (shift + 1 < depth) : (shift += 1) {
                        stack[shift] = stack[shift + 1];
                    }
                    depth -= 1;
                    return;
                }
            }
        }
    };

    /// Begins a user-initiated `Object.destroy()` scope for `object`.
    ///
    /// Returns `null` if Godot is already destroying or reloading `object`
    /// (`engine_destroying`), telling the caller to skip `raw.objectDestroy()`.
    pub inline fn beginUserDestroy(object: *const anyopaque) ?Handle {
        const d = depth;
        if (d != 0) {
            if (activePhaseAt(object, d)) |phase| {
                if (phase == .engine_destroying) return null;
            }
        }
        return pushAt(object, .user_destroying, d);
    }

    /// Begins an engine-initiated `free_instance_func` scope for `object`.
    ///
    /// Returns `null` if user code is already inside `Object.destroy()`
    /// (`user_destroying`), telling the caller to skip re-entering `T.destroy()`.
    pub inline fn beginEngineDestroy(object: *const anyopaque) ?Handle {
        const d = depth;
        if (d != 0) {
            if (activePhaseAt(object, d)) |phase| {
                if (phase == .user_destroying) return null;
            }
        }
        return pushAt(object, .engine_destroying, d);
    }

    /// Returns the most recent active destruction phase for `object`, if any.
    pub inline fn activePhase(object: *const anyopaque) ?DestroyPhase {
        const d = depth;
        if (d == 0) return null;
        return activePhaseAt(object, d);
    }

    noinline fn activePhaseAt(object: *const anyopaque, d: usize) ?DestroyPhase {
        @branchHint(.cold);
        var idx = d;
        while (idx > 0) {
            idx -= 1;
            if (stack[idx].object == object) return stack[idx].phase;
        }
        return null;
    }

    /// Returns the number of active destruction frames on the current thread.
    pub fn activeDepth() usize {
        return depth;
    }

    /// Clears all frames on the current thread.
    pub fn reset() void {
        depth = 0;
    }

    inline fn pushAt(object: *const anyopaque, phase: DestroyPhase, d: usize) Handle {
        if (d >= max_depth) {
            @branchHint(.cold);
            @panic("gdzig: nested object destruction depth exceeded DestroyGuard capacity");
        }
        stack[d] = .{
            .object = object,
            .phase = phase,
        };
        depth = d + 1;
        return .{
            .object = object,
            .phase = phase,
        };
    }
};

/// Thread-local tracker of objects that received `NOTIFICATION_PREDELETE`.
///
/// Godot sends `NOTIFICATION_PREDELETE` before calling `free_instance_func`
/// during permanent object destruction, but skips it during hot reload.
/// Checking `consume(obj)` in `free_instance_func` avoids snapshotting state
/// when an object is being permanently freed.
///
/// Uses a zero-allocation fixed-size open-addressing hash table (with
/// backward-shift deletion) paired with an intrusive FIFO ring so `mark`,
/// `isMarked`, and `consume` (LIFO, FIFO, or arbitrary order) are all O(1)
/// while preserving exact 64-entry oldest-first eviction semantics.
pub const PredeleteTracker = struct {
    const max_tracked = 64;
    const table_size = 128;
    const table_mask = table_size - 1;
    const empty_slot: u8 = 0xFF;

    const Node = struct {
        ptr: usize = 0,
        prev: u8 = empty_slot,
        next: u8 = empty_slot,
    };

    threadlocal var nodes: [max_tracked]Node = @splat(.{});
    threadlocal var table: [table_size]u8 = @splat(empty_slot);
    threadlocal var count: u8 = 0;
    threadlocal var bump: u8 = 0;
    threadlocal var head: u8 = empty_slot;
    threadlocal var tail: u8 = empty_slot;
    threadlocal var free_head: u8 = empty_slot;

    inline fn hashPtr(addr: usize) usize {
        const x: u64 = @as(u64, addr) >> 3;
        const mixed = x *% 0x9E37_79B9_7F4A_7C15;
        return @intCast((mixed >> 57) & table_mask);
    }

    inline fn tableFind(addr: usize) ?usize {
        var pos = hashPtr(addr);
        while (true) {
            const slot = table[pos];
            if (slot == empty_slot) return null;
            if (nodes[slot].ptr == addr) return pos;
            pos = (pos + 1) & table_mask;
        }
    }

    inline fn tableInsert(addr: usize, node_idx: u8) void {
        var pos = hashPtr(addr);
        while (table[pos] != empty_slot) {
            pos = (pos + 1) & table_mask;
        }
        table[pos] = node_idx;
    }

    fn tableRemoveAt(pos: usize) void {
        var hole = pos;
        var cur = (hole + 1) & table_mask;
        while (table[cur] != empty_slot) {
            const node_idx = table[cur];
            const home = hashPtr(nodes[node_idx].ptr);
            if (((cur -% home) & table_mask) >= ((cur -% hole) & table_mask)) {
                table[hole] = node_idx;
                hole = cur;
            }
            cur = (cur + 1) & table_mask;
        }
        table[hole] = empty_slot;
    }

    inline fn unlinkNode(idx: u8) void {
        const prev = nodes[idx].prev;
        const next = nodes[idx].next;
        if (prev != empty_slot) {
            nodes[prev].next = next;
        } else {
            head = next;
        }
        if (next != empty_slot) {
            nodes[next].prev = prev;
        } else {
            tail = prev;
        }
        nodes[idx].prev = empty_slot;
        nodes[idx].next = empty_slot;
    }

    inline fn appendNode(idx: u8) void {
        nodes[idx].prev = tail;
        nodes[idx].next = empty_slot;
        if (tail != empty_slot) {
            nodes[tail].next = idx;
        } else {
            head = idx;
        }
        tail = idx;
    }

    /// Records that `object` received `NOTIFICATION_PREDELETE`.
    pub fn mark(object: *const anyopaque) void {
        const addr = @intFromPtr(object);
        var pos = hashPtr(addr);
        while (true) {
            const slot = table[pos];
            if (slot == empty_slot) break;
            if (nodes[slot].ptr == addr) return;
            pos = (pos + 1) & table_mask;
        }

        if (count < max_tracked) {
            var idx: u8 = undefined;
            if (free_head != empty_slot) {
                idx = free_head;
                free_head = nodes[idx].next;
            } else {
                idx = bump;
                bump += 1;
            }
            count += 1;
            nodes[idx].ptr = addr;
            appendNode(idx);
            table[pos] = idx;
            return;
        }

        // Full capacity: evict the oldest entry so the most recent predelete is retained.
        const idx = head;
        const old_addr = nodes[idx].ptr;
        unlinkNode(idx);
        if (tableFind(old_addr)) |old_pos| {
            tableRemoveAt(old_pos);
        }
        nodes[idx].ptr = addr;
        appendNode(idx);
        tableInsert(addr, idx);
    }

    /// Returns true if `object` is currently marked as predeleting.
    pub inline fn isMarked(object: *const anyopaque) bool {
        if (count == 0) return false;
        return tableFind(@intFromPtr(object)) != null;
    }

    /// Consumes and returns whether `object` was marked for permanent deletion.
    pub inline fn consume(object: *const anyopaque) bool {
        if (count == 0) return false;
        return consumeNonEmpty(@intFromPtr(object));
    }

    noinline fn consumeNonEmpty(addr: usize) bool {
        const pos = tableFind(addr) orelse return false;
        const idx = table[pos];
        tableRemoveAt(pos);
        unlinkNode(idx);
        nodes[idx].next = free_head;
        free_head = idx;
        count -= 1;
        return true;
    }

    /// Clears all tracked predelete entries on the current thread.
    pub fn reset() void {
        if (count == 0 and bump == 0) return;
        count = 0;
        bump = 0;
        head = empty_slot;
        tail = empty_slot;
        free_head = empty_slot;
        @memset(&table, empty_slot);
    }
};

/// Atomically refcounted class-userdata box that outlives `Registry.deinit()`.
///
/// Holds one reference for the ClassDB registration plus one reference per live
/// extension instance. Unregistering decrements the registration reference; the
/// metadata frees itself only when unregistered and every live instance has
/// completed `free_instance_func`, preventing use-after-free during late
/// teardown (#257).
pub fn ClassMetadata(comptime Userdata: type) type {
    return struct {
        const Self = @This();

        userdata: Userdata,
        allocator: Allocator,
        ref_count: std.atomic.Value(usize),
        registered: std.atomic.Value(bool),

        /// Allocates metadata with an initial reference count of 1 for the registration.
        pub fn create(allocator: Allocator, userdata: Userdata) Allocator.Error!*Self {
            const self = try allocator.create(Self);
            self.* = .{
                .userdata = userdata,
                .allocator = allocator,
                .ref_count = .init(1),
                .registered = .init(true),
            };
            return self;
        }

        /// Retains a reference for a newly created or recreated extension instance.
        pub fn retainInstance(self: *Self) void {
            const prev = self.ref_count.fetchAdd(1, .monotonic);
            std.debug.assert(prev > 0);
        }

        /// Releases one instance reference, freeing the metadata if it was the last reference.
        pub fn releaseInstance(self: *Self) void {
            self.releaseRef();
        }

        /// Marks the class unregistered and releases the registration reference once.
        ///
        /// Safe to call multiple times (for example from manual `removeClass`
        /// followed by automatic `Registry.exit`). Returns true on the call that
        /// performed the transition.
        pub fn unregister(self: *Self) bool {
            if (!self.registered.swap(false, .acq_rel)) return false;
            self.releaseRef();
            return true;
        }

        /// Returns whether the ClassDB registration is still active.
        pub fn isRegistered(self: *const Self) bool {
            return self.registered.load(.acquire);
        }

        /// Returns the number of currently live instances holding references.
        pub fn liveInstances(self: *const Self) usize {
            const total = self.ref_count.load(.acquire);
            const reg_ref: usize = @intFromBool(self.registered.load(.acquire));
            return total -| reg_ref;
        }

        fn releaseRef(self: *Self) void {
            const prev = self.ref_count.fetchSub(1, .acq_rel);
            std.debug.assert(prev > 0);
            if (prev == 1) {
                const allocator = self.allocator;
                allocator.destroy(self);
            }
        }
    };
}

/// Type-erased class unregistration record used by `unregisterLevel`.
pub const UnregisterEntry = struct {
    level: i32,
    depth: usize,
    order: usize,
    registered: bool,
    context: *anyopaque,
    unregister_fn: *const fn (*anyopaque) void,
};

fn unregisterIndexHigherPriority(entries: []const UnregisterEntry, a: usize, b: usize) bool {
    const ea = entries[a];
    const eb = entries[b];
    if (ea.depth != eb.depth) return ea.depth > eb.depth;
    if (ea.order != eb.order) return ea.order > eb.order;
    return a < b;
}

/// Unregisters every active entry at `level` in descending inheritance `depth`,
/// breaking ties by descending registration `order` (LIFO), and deterministic
/// ascending slice index if `(depth, order)` both tie.
///
/// Guarantees derived classes are unregistered before their base classes with
/// zero heap allocation and without reordering `entries`. Uses an O(N) counting
/// bucket path when inheritance depths fit within 32 levels and registration
/// orders are strictly increasing per depth, falling back to O(N + K log K)
/// stack-indexed pdq sort (or bounded-memory chunked min-heap passes for huge
/// slices exceeding `batch_cap`). Returns the number of entries unregistered.
pub fn unregisterLevel(entries: []UnregisterEntry, level: i32) usize {
    if (entries.len == 0) return 0;

    const batch_cap = 4096;
    const max_fast_depths = 32;

    if (entries.len <= std.math.maxInt(u32)) {
        var idx_buf: [batch_cap]u32 = undefined;
        var counts: [max_fast_depths]u32 = @splat(0);
        var last_order: [max_fast_depths]usize = @splat(0);
        var has_depth: [max_fast_depths]bool = @splat(false);

        var matched: usize = 0;
        var first_idx: usize = 0;
        var max_depth: usize = 0;
        var can_bucket_sort = true;

        for (entries, 0..) |entry, i| {
            if (!entry.registered or entry.level != level) continue;
            if (matched == 0) first_idx = i;
            if (matched < batch_cap) {
                idx_buf[matched] = @intCast(i);
            }
            matched += 1;
            if (can_bucket_sort) {
                if (entry.depth >= max_fast_depths) {
                    can_bucket_sort = false;
                } else {
                    const d = entry.depth;
                    if (has_depth[d] and entry.order <= last_order[d]) {
                        can_bucket_sort = false;
                    } else {
                        has_depth[d] = true;
                        last_order[d] = entry.order;
                        counts[d] += 1;
                        if (d > max_depth) max_depth = d;
                    }
                }
            }
        }

        if (matched == 0) return 0;
        if (matched == 1) {
            entries[first_idx].registered = false;
            entries[first_idx].unregister_fn(entries[first_idx].context);
            return 1;
        }

        if (matched <= batch_cap) {
            if (can_bucket_sort) {
                // O(N) counting-bucket scatter: each depth bucket preserves ascending `order`,
                // so iterating buckets from `max_depth` down to 0 in reverse emits exact
                // descending `(depth, order)` order with zero comparisons and zero sorting.
                var offsets: [max_fast_depths]u32 = undefined;
                var total: u32 = 0;
                for (0..max_depth + 1) |d| {
                    offsets[d] = total;
                    total += counts[d];
                }
                var write_pos = offsets;
                var sorted_buf: [batch_cap]u32 = undefined;
                for (idx_buf[0..matched]) |raw_idx| {
                    const d = entries[raw_idx].depth;
                    sorted_buf[write_pos[d]] = raw_idx;
                    write_pos[d] += 1;
                }

                var unregistered_count: usize = 0;
                var d_rev = max_depth + 1;
                while (d_rev > 0) {
                    d_rev -= 1;
                    const start = offsets[d_rev];
                    var pos = write_pos[d_rev];
                    while (pos > start) {
                        pos -= 1;
                        const idx: usize = sorted_buf[pos];
                        if (!entries[idx].registered) continue;
                        entries[idx].registered = false;
                        entries[idx].unregister_fn(entries[idx].context);
                        unregistered_count += 1;
                    }
                }
                return unregistered_count;
            }

            // General O(K log K) in-place index sort (handles arbitrary depths, shuffled orders, and ties).
            const Ctx = struct {
                items: []const UnregisterEntry,
                pub fn lessThan(ctx: @This(), a: u32, b: u32) bool {
                    return unregisterIndexHigherPriority(ctx.items, a, b);
                }
            };
            std.sort.pdq(u32, idx_buf[0..matched], Ctx{ .items = entries }, Ctx.lessThan);
            var unregistered_count: usize = 0;
            for (idx_buf[0..matched]) |raw_idx| {
                const idx: usize = raw_idx;
                if (!entries[idx].registered) continue;
                entries[idx].registered = false;
                entries[idx].unregister_fn(entries[idx].context);
                unregistered_count += 1;
            }
            return unregistered_count;
        }

        return unregisterLevelBatched(u32, batch_cap, entries, level);
    }

    return unregisterLevelBatched(usize, 2048, entries, level);
}

noinline fn unregisterLevelBatched(
    comptime IndexT: type,
    comptime batch_cap: usize,
    entries: []UnregisterEntry,
    level: i32,
) usize {
    @branchHint(.cold);
    var heap: [batch_cap]IndexT = undefined;
    var unregistered_count: usize = 0;

    while (true) {
        var heap_len: usize = 0;
        for (entries, 0..) |entry, i| {
            if (!entry.registered or entry.level != level) continue;
            const idx: IndexT = @intCast(i);
            if (heap_len < batch_cap) {
                heap[heap_len] = idx;
                heapSiftUpMin(IndexT, entries, heap[0 .. heap_len + 1], heap_len);
                heap_len += 1;
            } else if (unregisterIndexHigherPriority(entries, i, @intCast(heap[0]))) {
                heap[0] = idx;
                heapSiftDownMin(IndexT, entries, heap[0..batch_cap], 0);
            }
        }
        if (heap_len == 0) break;

        const Ctx = struct {
            items: []const UnregisterEntry,
            pub fn lessThan(ctx: @This(), a: IndexT, b: IndexT) bool {
                return unregisterIndexHigherPriority(ctx.items, @intCast(a), @intCast(b));
            }
        };
        std.sort.pdq(IndexT, heap[0..heap_len], Ctx{ .items = entries }, Ctx.lessThan);
        for (heap[0..heap_len]) |raw_idx| {
            const idx: usize = @intCast(raw_idx);
            if (!entries[idx].registered) continue;
            entries[idx].registered = false;
            entries[idx].unregister_fn(entries[idx].context);
            unregistered_count += 1;
        }
    }

    return unregistered_count;
}

fn heapSiftUpMin(comptime IndexT: type, entries: []const UnregisterEntry, heap: []IndexT, start: usize) void {
    var pos = start;
    while (pos > 0) {
        const parent = (pos - 1) >> 1;
        // Min-heap root holds the lowest-priority entry among the retained top-K batch.
        if (unregisterIndexHigherPriority(entries, @intCast(heap[parent]), @intCast(heap[pos]))) {
            std.mem.swap(IndexT, &heap[parent], &heap[pos]);
            pos = parent;
        } else {
            break;
        }
    }
}

fn heapSiftDownMin(comptime IndexT: type, entries: []const UnregisterEntry, heap: []IndexT, start: usize) void {
    var pos = start;
    while (true) {
        const left = (pos << 1) + 1;
        if (left >= heap.len) break;
        const right = left + 1;
        var lowest = left;
        if (right < heap.len and unregisterIndexHigherPriority(entries, @intCast(heap[left]), @intCast(heap[right]))) {
            lowest = right;
        }
        if (unregisterIndexHigherPriority(entries, @intCast(heap[pos]), @intCast(heap[lowest]))) {
            std.mem.swap(IndexT, &heap[pos], &heap[lowest]);
            pos = lowest;
        } else {
            break;
        }
    }
}

/// Strategy used to construct a replacement `*T` during `recreate_instance_func`.
pub const RecreateStrategy = enum {
    /// Class declares `pub fn recreate(...)`; delegate to the user hook.
    custom,
    /// Allocator can be extracted from `Userdata` and all non-base/non-allocator
    /// fields have defaults; allocate and initialize in place without creating
    /// a temporary Godot `Object`.
    direct,
    /// Fallback: invoke `T.create(...)`, dispose the temporary base object under
    /// `DestroyGuard`, and rebind the root `base` pointer to the surviving object.
    create_and_rebind,
};

/// Selects the hot-reload instance construction strategy for class `T`.
pub fn recreateStrategy(comptime T: type, comptime Userdata: type) RecreateStrategy {
    if (@hasDecl(T, "recreate")) return .custom;
    if (canDirectConstruct(T, Userdata)) return .direct;
    return .create_and_rebind;
}

/// Returns whether automatic field snapshotting is enabled for class `T`.
///
/// Classes may opt out by declaring `pub const hot_reload_preserve_fields = false;`.
pub fn shouldPreserveFields(comptime T: type) bool {
    if (@hasDecl(T, "hot_reload_preserve_fields")) {
        return T.hot_reload_preserve_fields;
    }
    return true;
}

/// Extracts an `Allocator` from `userdata` when `Userdata` is `Allocator`,
/// `*Allocator`, `*const Allocator`, or a struct (or pointer to struct) with an
/// `allocator: Allocator` field.
pub fn extractAllocator(userdata: anytype) ?Allocator {
    const U = @TypeOf(userdata);
    if (U == Allocator) return userdata;
    if (U == *Allocator or U == *const Allocator) return userdata.*;
    return switch (@typeInfo(U)) {
        .@"struct" => if (@hasField(U, "allocator") and @FieldType(U, "allocator") == Allocator)
            userdata.allocator
        else
            null,
        .pointer => |ptr| if (ptr.size == .one and @typeInfo(ptr.child) == .@"struct") blk: {
            if (@hasField(ptr.child, "allocator") and @FieldType(ptr.child, "allocator") == Allocator) {
                break :blk userdata.allocator;
            }
            break :blk null;
        } else null,
        else => null,
    };
}

/// Returns whether `Userdata` can supply an `Allocator` at comptime.
pub fn hasExtractableAllocator(comptime Userdata: type) bool {
    if (Userdata == Allocator or Userdata == *Allocator or Userdata == *const Allocator) return true;
    return switch (@typeInfo(Userdata)) {
        .@"struct" => @hasField(Userdata, "allocator") and @FieldType(Userdata, "allocator") == Allocator,
        .pointer => |ptr| ptr.size == .one and
            @typeInfo(ptr.child) == .@"struct" and
            @hasField(ptr.child, "allocator") and
            @FieldType(ptr.child, "allocator") == Allocator,
        else => false,
    };
}

/// Returns true if `T` can be allocated via `extractAllocator(userdata)` and
/// initialized without calling `T.create()`.
pub fn canDirectConstruct(comptime T: type, comptime Userdata: type) bool {
    if (!hasExtractableAllocator(Userdata)) return false;
    return canDefaultInitStruct(T, true);
}

fn canDefaultInitStruct(comptime S: type, comptime allow_root_base: bool) bool {
    return comptime blk: {
        const info = switch (@typeInfo(S)) {
            .@"struct" => |s| s,
            else => break :blk false,
        };
        if (info.layout == .@"packed") break :blk false;

        for (info.field_names, info.field_types, info.field_attrs) |name, FieldType, attrs| {
            if (attrs.@"comptime") continue;

            if (allow_root_base and std.mem.eql(u8, name, "base")) {
                switch (@typeInfo(FieldType)) {
                    .pointer => |ptr| {
                        if (ptr.size == .one) continue;
                        break :blk false;
                    },
                    .@"struct" => {
                        if (canDefaultInitStruct(FieldType, true)) continue;
                        break :blk false;
                    },
                    else => break :blk false,
                }
            }

            if (FieldType == Allocator) continue;
            if (attrs.default_value_ptr == null) break :blk false;
        }

        break :blk true;
    };
}

/// Allocates and default-initializes `T`, binding its root `base` pointer to
/// `base_obj` and populating any `Allocator` fields from `userdata`.
pub fn initDefaultInstance(
    comptime T: type,
    comptime Userdata: type,
    userdata: Userdata,
    base_obj: *anyopaque,
) Allocator.Error!*T {
    comptime {
        if (!canDirectConstruct(T, Userdata)) {
            @compileError("initDefaultInstance requires canDirectConstruct(" ++ @typeName(T) ++ ", " ++ @typeName(Userdata) ++ ")");
        }
    }

    const allocator = extractAllocator(userdata).?;
    const instance = try allocator.create(T);
    instance.* = initDefaultStructValue(T, allocator, base_obj);
    return instance;
}

fn initDefaultStructValue(comptime S: type, allocator: Allocator, base_obj: *anyopaque) S {
    const info = @typeInfo(S).@"struct";
    var value: S = undefined;

    inline for (info.field_names, info.field_types, info.field_attrs) |name, FieldType, attrs| {
        if (attrs.@"comptime") continue;

        if (comptime std.mem.eql(u8, name, "base")) {
            switch (@typeInfo(FieldType)) {
                .pointer => {
                    @field(value, name) = @ptrCast(@alignCast(base_obj));
                    continue;
                },
                .@"struct" => {
                    @field(value, name) = initDefaultStructValue(FieldType, allocator, base_obj);
                    continue;
                },
                else => unreachable,
            }
        }

        if (FieldType == Allocator) {
            @field(value, name) = allocator;
            continue;
        }

        @field(value, name) = attrs.defaultValue(FieldType).?;
    }

    return value;
}

/// Rebinds the leaf `base` engine pointer on `instance` (walking embedded user
/// base structs such as `ClassB { base: ClassA { base: *Object } }`).
pub fn setRootBase(comptime T: type, instance: *T, base_obj: *anyopaque) void {
    const BaseType = @FieldType(T, "base");
    switch (@typeInfo(BaseType)) {
        .pointer => @field(instance, "base") = @ptrCast(@alignCast(base_obj)),
        .@"struct" => setRootBase(BaseType, &@field(instance, "base"), base_obj),
        else => @compileError("Expected 'base' field of " ++ @typeName(T) ++ " to be a pointer or embedded base struct"),
    }
}

/// Reads the leaf `base` engine pointer from `instance`.
pub fn getRootBase(comptime T: type, instance: *const T) *anyopaque {
    const BaseType = @FieldType(T, "base");
    return switch (@typeInfo(BaseType)) {
        .pointer => @ptrCast(@constCast(@field(instance, "base"))),
        .@"struct" => getRootBase(BaseType, &@field(instance, "base")),
        else => @compileError("Expected 'base' field of " ++ @typeName(T) ++ " to be a pointer or embedded base struct"),
    };
}

/// Classification of a struct field for hot-reload state snapshotting.
pub const FieldKind = enum {
    base_ptr,
    embedded_base,
    allocator,
    custom_codec,
    scalar,
    optional_scalar,
    nested_struct,
    skip,
};

/// Classifies how a field of type `FieldType` named `field_name` is handled
/// during `saveState` and `restoreState`.
pub fn classifyField(
    comptime FieldType: type,
    comptime field_name: []const u8,
    comptime Store: type,
) FieldKind {
    if (std.mem.eql(u8, field_name, "base")) {
        return switch (@typeInfo(FieldType)) {
            .pointer => |ptr| if (ptr.size == .one) .base_ptr else .skip,
            .@"struct" => |info| if (info.layout != .@"packed" and @hasField(FieldType, "base")) .embedded_base else .skip,
            else => .skip,
        };
    }

    if (FieldType == Allocator) return .allocator;

    if (@hasDecl(Store, "supportsCustomType") and Store.supportsCustomType(FieldType)) {
        return .custom_codec;
    }

    if (isPreservableScalar(FieldType)) return .scalar;

    if (@typeInfo(FieldType) == .optional) {
        const Child = @typeInfo(FieldType).optional.child;
        if (isPreservableScalar(Child)) return .optional_scalar;
        return .skip;
    }

    if (@typeInfo(FieldType) == .@"struct") {
        const info = @typeInfo(FieldType).@"struct";
        if (info.layout != .@"packed" and !info.is_tuple and hasPreservableChild(FieldType, Store)) {
            return .nested_struct;
        }
    }

    return .skip;
}

fn isPreservableScalar(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .bool => true,
        .int => |info| info.bits <= 64,
        .float => |info| info.bits <= 64,
        .@"enum" => |info| @typeInfo(info.tag_type).int.bits <= 64,
        .@"struct" => |info| info.layout == .@"packed" and
            info.backing_integer != null and
            @typeInfo(info.backing_integer.?).int.bits <= 64,
        else => false,
    };
}

fn hasPreservableChild(comptime S: type, comptime Store: type) bool {
    const info = @typeInfo(S).@"struct";
    inline for (info.field_names, info.field_types, info.field_attrs) |name, FieldType, attrs| {
        if (attrs.@"comptime") continue;
        if (FieldType == Allocator) continue;
        if (@hasDecl(Store, "supportsCustomType") and Store.supportsCustomType(FieldType)) return true;
        if (isPreservableScalar(FieldType)) return true;
        if (@typeInfo(FieldType) == .optional and isPreservableScalar(@typeInfo(FieldType).optional.child)) return true;
        if (@typeInfo(FieldType) == .@"struct") {
            const sub = @typeInfo(FieldType).@"struct";
            if (sub.layout != .@"packed" and !sub.is_tuple and hasPreservableChild(FieldType, Store)) return true;
        }
        _ = name;
    }
    return false;
}

/// Snapshots all preservable fields of `instance` into `store`, then invokes
/// optional `T.hotReloadSave(instance, store)`.
pub fn saveState(comptime T: type, instance: *const T, store: anytype) !void {
    const Store = std.meta.Child(@TypeOf(store));

    if (comptime shouldPreserveFields(T)) {
        try saveStructFields(T, "", instance, store, Store);
    }

    if (@hasDecl(T, "hotReloadSave")) {
        const HookType = @TypeOf(T.hotReloadSave);
        const ReturnType = @typeInfo(HookType).@"fn".return_type orelse void;
        if (@typeInfo(ReturnType) == .error_union) {
            try T.hotReloadSave(instance, store);
        } else {
            T.hotReloadSave(instance, store);
        }
    }
}

/// Restores all matching preservable fields from `store` into `instance`, then
/// invokes optional `T.hotReloadRestore(instance, store)`.
///
/// Missing keys or type mismatches leave `instance`'s default values untouched,
/// allowing fields to be added, removed, reordered, or retyped across reloads.
pub fn restoreState(comptime T: type, instance: *T, store: anytype) !void {
    const Store = std.meta.Child(@TypeOf(store));

    if (comptime shouldPreserveFields(T)) {
        try restoreStructFields(T, "", instance, store, Store);
    }

    if (@hasDecl(T, "hotReloadRestore")) {
        const HookType = @TypeOf(T.hotReloadRestore);
        const ReturnType = @typeInfo(HookType).@"fn".return_type orelse void;
        if (@typeInfo(ReturnType) == .error_union) {
            try T.hotReloadRestore(instance, store);
        } else {
            T.hotReloadRestore(instance, store);
        }
    }
}

fn saveStructFields(
    comptime S: type,
    comptime prefix: []const u8,
    instance: *const S,
    store: anytype,
    comptime Store: type,
) !void {
    const info = @typeInfo(S).@"struct";

    inline for (info.field_names, info.field_types, info.field_attrs) |name, FieldType, attrs| {
        if (attrs.@"comptime") continue;

        const key = comptime if (prefix.len == 0) name else prefix ++ "." ++ name;
        const kind = comptime classifyField(FieldType, name, Store);

        switch (kind) {
            .base_ptr, .allocator, .skip => {},
            .embedded_base, .nested_struct => {
                try saveStructFields(FieldType, key, &@field(instance, name), store, Store);
            },
            .custom_codec => {
                try store.putCustom(FieldType, key, &@field(instance, name));
            },
            .scalar => {
                try saveScalar(FieldType, key, @field(instance, name), store);
            },
            .optional_scalar => {
                const Child = @typeInfo(FieldType).optional.child;
                if (@field(instance, name)) |val| {
                    try saveScalar(Child, key, val, store);
                } else {
                    try store.putNull(key);
                }
            },
        }
    }
}

fn restoreStructFields(
    comptime S: type,
    comptime prefix: []const u8,
    instance: *S,
    store: anytype,
    comptime Store: type,
) !void {
    const info = @typeInfo(S).@"struct";

    inline for (info.field_names, info.field_types, info.field_attrs) |name, FieldType, attrs| {
        if (attrs.@"comptime") continue;

        const key = comptime if (prefix.len == 0) name else prefix ++ "." ++ name;
        const kind = comptime classifyField(FieldType, name, Store);

        switch (kind) {
            .base_ptr, .allocator, .skip => {},
            .embedded_base, .nested_struct => {
                try restoreStructFields(FieldType, key, &@field(instance, name), store, Store);
            },
            .custom_codec => {
                if (try store.getCustom(FieldType, key)) |restored| {
                    replaceCustomField(FieldType, &@field(instance, name), restored);
                }
            },
            .scalar => {
                if (loadScalar(FieldType, key, store)) |restored| {
                    @field(instance, name) = restored;
                }
            },
            .optional_scalar => {
                const Child = @typeInfo(FieldType).optional.child;
                if (store.isNull(key)) {
                    @field(instance, name) = null;
                } else if (loadScalar(Child, key, store)) |restored| {
                    @field(instance, name) = restored;
                }
            },
        }
    }
}

fn replaceCustomField(comptime T: type, slot: *T, new_value: T) void {
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "deinit")) {
        const FnInfo = @typeInfo(@TypeOf(T.deinit)).@"fn";
        if (FnInfo.param_types.len == 1) {
            if (FnInfo.param_types[0] == *T) {
                slot.deinit();
            } else if (FnInfo.param_types[0] == T) {
                T.deinit(slot.*);
            }
        }
    }
    slot.* = new_value;
}

fn saveScalar(comptime T: type, key: []const u8, value: T, store: anytype) !void {
    switch (@typeInfo(T)) {
        .bool => try store.putBool(key, value),
        .int => |info| {
            if (info.signedness == .unsigned and info.bits == 64) {
                try store.putUint(key, value);
            } else {
                try store.putInt(key, @intCast(value));
            }
        },
        .float => try store.putFloat(key, @floatCast(value)),
        .@"enum" => |info| {
            const Tag = info.tag_type;
            if (@typeInfo(Tag).int.signedness == .unsigned and @typeInfo(Tag).int.bits == 64) {
                try store.putUint(key, @backingInt(value));
            } else {
                try store.putInt(key, @intCast(@backingInt(value)));
            }
        },
        .@"struct" => |info| {
            const Backing = info.backing_integer.?;
            const raw_bits: Backing = @bitCast(value);
            if (@typeInfo(Backing).int.signedness == .unsigned and @typeInfo(Backing).int.bits == 64) {
                try store.putUint(key, raw_bits);
            } else {
                try store.putInt(key, @intCast(raw_bits));
            }
        },
        else => comptime unreachable,
    }
}

fn loadScalar(comptime T: type, key: []const u8, store: anytype) ?T {
    return switch (@typeInfo(T)) {
        .bool => store.getBool(key),
        .int => |info| {
            if (info.signedness == .unsigned and info.bits == 64) {
                return store.getUint(key);
            }
            const raw = store.getInt(key) orelse return null;
            return std.math.cast(T, raw);
        },
        .float => {
            const raw = store.getFloat(key) orelse return null;
            return @floatCast(raw);
        },
        .@"enum" => |info| {
            const Tag = info.tag_type;
            const raw_tag: Tag = if (@typeInfo(Tag).int.signedness == .unsigned and @typeInfo(Tag).int.bits == 64)
                store.getUint(key) orelse return null
            else blk: {
                const raw = store.getInt(key) orelse return null;
                break :blk std.math.cast(Tag, raw) orelse return null;
            };
            if (info.mode == .exhaustive) {
                inline for (info.field_values) |tag_val| {
                    if (raw_tag == tag_val) return @fromBackingInt(raw_tag);
                }
                return null;
            }
            return @fromBackingInt(raw_tag);
        },
        .@"struct" => |info| {
            const Backing = info.backing_integer.?;
            const raw_bits: Backing = if (@typeInfo(Backing).int.signedness == .unsigned and @typeInfo(Backing).int.bits == 64)
                store.getUint(key) orelse return null
            else blk: {
                const raw = store.getInt(key) orelse return null;
                break :blk std.math.cast(Backing, raw) orelse return null;
            };
            return @bitCast(raw_bits);
        },
        else => comptime unreachable,
    };
}

/// Self-contained in-memory key-value store implementing the `saveState` /
/// `restoreState` store contract.
///
/// Used by unit tests and in-memory snapshots; Godot runtime wiring
/// provides an equivalent store backed by a Godot `Dictionary` on `Object` metadata.
pub const MemoryStateStore = struct {
    allocator: Allocator,
    entries: std.StringHashMapUnmanaged(Value) = .empty,

    pub const Value = union(enum) {
        null_val,
        bool_val: bool,
        int_val: i64,
        uint_val: u64,
        float_val: f64,
        bytes_val: []u8,
    };

    /// Initializes an empty store backed by `allocator`.
    pub fn init(allocator: Allocator) MemoryStateStore {
        return .{ .allocator = allocator };
    }

    /// Frees all stored keys and byte buffers.
    pub fn deinit(self: *MemoryStateStore) void {
        var it = self.entries.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            if (entry.value_ptr.* == .bytes_val) {
                self.allocator.free(entry.value_ptr.bytes_val);
            }
        }
        self.entries.deinit(self.allocator);
        self.* = undefined;
    }

    /// Returns the number of stored keys.
    pub fn count(self: *const MemoryStateStore) usize {
        return self.entries.count();
    }

    /// Stores a `null` sentinel at `key`.
    pub fn putNull(self: *MemoryStateStore, key: []const u8) Allocator.Error!void {
        try self.putValue(key, .null_val);
    }

    /// Returns true if `key` holds a `null` sentinel.
    pub fn isNull(self: *const MemoryStateStore, key: []const u8) bool {
        const val = self.entries.get(key) orelse return false;
        return val == .null_val;
    }

    /// Stores a boolean at `key`.
    pub fn putBool(self: *MemoryStateStore, key: []const u8, val: bool) Allocator.Error!void {
        try self.putValue(key, .{ .bool_val = val });
    }

    /// Retrieves a boolean from `key`, or `null` on absence or type mismatch.
    pub fn getBool(self: *const MemoryStateStore, key: []const u8) ?bool {
        const val = self.entries.get(key) orelse return null;
        return switch (val) {
            .bool_val => |b| b,
            else => null,
        };
    }

    /// Stores a signed 64-bit integer at `key`.
    pub fn putInt(self: *MemoryStateStore, key: []const u8, val: i64) Allocator.Error!void {
        try self.putValue(key, .{ .int_val = val });
    }

    /// Retrieves a signed 64-bit integer from `key`, or `null` on absence or mismatch.
    pub fn getInt(self: *const MemoryStateStore, key: []const u8) ?i64 {
        const val = self.entries.get(key) orelse return null;
        return switch (val) {
            .int_val => |v| v,
            else => null,
        };
    }

    /// Stores an unsigned 64-bit integer at `key`.
    pub fn putUint(self: *MemoryStateStore, key: []const u8, val: u64) Allocator.Error!void {
        try self.putValue(key, .{ .uint_val = val });
    }

    /// Retrieves an unsigned 64-bit integer from `key`, or `null` on absence or mismatch.
    pub fn getUint(self: *const MemoryStateStore, key: []const u8) ?u64 {
        const val = self.entries.get(key) orelse return null;
        return switch (val) {
            .uint_val => |v| v,
            else => null,
        };
    }

    /// Stores a 64-bit float at `key`.
    pub fn putFloat(self: *MemoryStateStore, key: []const u8, val: f64) Allocator.Error!void {
        try self.putValue(key, .{ .float_val = val });
    }

    /// Retrieves a 64-bit float from `key`, or `null` on absence or mismatch.
    pub fn getFloat(self: *const MemoryStateStore, key: []const u8) ?f64 {
        const val = self.entries.get(key) orelse return null;
        return switch (val) {
            .float_val => |v| v,
            else => null,
        };
    }

    /// Stores an owned copy of `bytes` at `key`.
    pub fn putBytes(self: *MemoryStateStore, key: []const u8, bytes: []const u8) Allocator.Error!void {
        const duped = try self.allocator.dupe(u8, bytes);
        errdefer self.allocator.free(duped);
        try self.putValue(key, .{ .bytes_val = duped });
    }

    /// Retrieves a byte slice from `key`, or `null` on absence or mismatch.
    pub fn getBytes(self: *const MemoryStateStore, key: []const u8) ?[]const u8 {
        const val = self.entries.get(key) orelse return null;
        return switch (val) {
            .bytes_val => |b| b,
            else => null,
        };
    }

    /// Recognizes types exposing `hotReloadBytes()` and `fromHotReloadBytes()` for custom codec roundtrips.
    pub fn supportsCustomType(comptime T: type) bool {
        return @typeInfo(T) == .@"struct" and
            @hasDecl(T, "hotReloadBytes") and
            @hasDecl(T, "fromHotReloadBytes");
    }

    /// Serializes a custom byte-codec type into the store.
    pub fn putCustom(self: *MemoryStateStore, comptime T: type, key: []const u8, value: *const T) Allocator.Error!void {
        try self.putBytes(key, value.hotReloadBytes());
    }

    /// Deserializes a custom byte-codec type from the store.
    pub fn getCustom(self: *const MemoryStateStore, comptime T: type, key: []const u8) Allocator.Error!?T {
        const bytes = self.getBytes(key) orelse return null;
        return try T.fromHotReloadBytes(self.allocator, bytes);
    }

    fn putValue(self: *MemoryStateStore, key: []const u8, value: Value) Allocator.Error!void {
        if (self.entries.getPtr(key)) |existing| {
            if (existing.* == .bytes_val) {
                self.allocator.free(existing.bytes_val);
            }
            existing.* = value;
            return;
        }

        const duped_key = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(duped_key);
        try self.entries.put(self.allocator, duped_key, value);
    }
};

const testing = struct {
    const FakeObject = struct {
        id: u64 = 0,
    };

    const Mode = enum(i32) {
        idle = 0,
        active = 2,
        paused = -1,
    };

    const Flags = packed struct(u32) {
        visible: bool = false,
        solid: bool = false,
        _pad: u30 = 0,
    };

    const Stats = struct {
        hp: i32 = 100,
        speed: f32 = 1.5,
    };

    const OwnedText = struct {
        allocator: ?Allocator = null,
        buf: []u8 = &.{},

        pub const empty: OwnedText = .{};

        pub fn init(allocator: Allocator, text: []const u8) !OwnedText {
            return .{
                .allocator = allocator,
                .buf = try allocator.dupe(u8, text),
            };
        }

        pub fn deinit(self: *OwnedText) void {
            if (self.allocator) |alloc| {
                if (self.buf.len > 0) alloc.free(self.buf);
            }
            self.allocator = null;
            self.buf = &.{};
        }

        pub fn hotReloadBytes(self: *const OwnedText) []const u8 {
            return self.buf;
        }

        pub fn fromHotReloadBytes(allocator: Allocator, bytes: []const u8) !OwnedText {
            return init(allocator, bytes);
        }
    };

    const BaseNode = struct {
        base: *FakeObject,
        allocator: Allocator,
        base_counter: i64 = 10,
    };

    const DerivedNode = struct {
        base: BaseNode,
        health: i32 = 50,
        mode: Mode = .idle,
        flags: Flags = .{},
        stats: Stats = .{},
        optional_score: ?i64 = 7,
        title: OwnedText = .empty,
        untracked_ptr: ?*FakeObject = null,
        custom_note: i64 = 0,

        pub fn hotReloadSave(self: *const DerivedNode, store: *MemoryStateStore) !void {
            try store.putInt("custom.note", self.custom_note);
        }

        pub fn hotReloadRestore(self: *DerivedNode, store: *const MemoryStateStore) !void {
            if (store.getInt("custom.note")) |n| self.custom_note = n;
        }
    };

    const ReloadedDerivedV2 = struct {
        base: BaseNode,
        // Type changed from i32 -> bool: must degrade to default rather than corrupt.
        health: bool = true,
        mode: Mode = .idle,
        flags: Flags = .{},
        stats: Stats = .{},
        optional_score: ?i64 = 99,
        // Newly added field: keeps default.
        newly_added: f64 = 4.25,
        // `title` and `custom_note` removed in V2: ignored cleanly.
    };
};

test "DestroyGuard blocks mutual re-entrancy and supports nested objects" {
    DestroyGuard.reset();
    defer DestroyGuard.reset();

    var obj_a: testing.FakeObject = .{ .id = 1 };
    var obj_b: testing.FakeObject = .{ .id = 2 };

    // Engine destroy suppresses nested Object.destroy on the same object,
    // while still allowing nested destruction of a different child object.
    var engine_a = DestroyGuard.beginEngineDestroy(&obj_a).?;
    try std.testing.expectEqual(@as(usize, 1), DestroyGuard.activeDepth());
    try std.testing.expect(DestroyGuard.beginUserDestroy(&obj_a) == null);

    var user_b = DestroyGuard.beginUserDestroy(&obj_b).?;
    try std.testing.expectEqual(@as(usize, 2), DestroyGuard.activeDepth());
    try std.testing.expect(DestroyGuard.beginEngineDestroy(&obj_b) == null);

    user_b.end();
    user_b.end(); // idempotent
    try std.testing.expectEqual(@as(usize, 1), DestroyGuard.activeDepth());

    engine_a.end();
    try std.testing.expectEqual(@as(usize, 0), DestroyGuard.activeDepth());
    try std.testing.expect(DestroyGuard.activePhase(&obj_a) == null);
}

test "PredeleteTracker distinguishes permanent delete from hot reload" {
    PredeleteTracker.reset();
    defer PredeleteTracker.reset();

    var obj_deleted: testing.FakeObject = .{ .id = 1 };
    var obj_reloaded: testing.FakeObject = .{ .id = 2 };

    PredeleteTracker.mark(&obj_deleted);
    try std.testing.expect(PredeleteTracker.isMarked(&obj_deleted));
    try std.testing.expect(!PredeleteTracker.isMarked(&obj_reloaded));

    try std.testing.expect(PredeleteTracker.consume(&obj_deleted));
    try std.testing.expect(!PredeleteTracker.consume(&obj_deleted));
    try std.testing.expect(!PredeleteTracker.consume(&obj_reloaded));
}

test "ClassMetadata survives unregister while late-teardown instances remain live" {
    const Meta = ClassMetadata(*const Allocator);
    const alloc = std.testing.allocator;

    const meta = try Meta.create(alloc, &alloc);
    try std.testing.expect(meta.isRegistered());
    try std.testing.expectEqual(@as(usize, 0), meta.liveInstances());

    meta.retainInstance();
    meta.retainInstance();
    try std.testing.expectEqual(@as(usize, 2), meta.liveInstances());

    // Extension unregisters while two Resource/Object instances are still alive (#257).
    try std.testing.expect(meta.unregister());
    try std.testing.expect(!meta.unregister()); // idempotent
    try std.testing.expect(!meta.isRegistered());
    try std.testing.expectEqual(@as(usize, 2), meta.liveInstances());

    // Userdata remains valid for late free_instance_func callbacks.
    try std.testing.expectEqual(&alloc, meta.userdata);
    meta.releaseInstance();
    try std.testing.expectEqual(@as(usize, 1), meta.liveInstances());

    // Releasing the final instance frees meta with zero leaks under testing.allocator.
    meta.releaseInstance();
}

test "ClassMetadata frees immediately on unregister when no instances are live" {
    const Meta = ClassMetadata(void);
    const meta = try Meta.create(std.testing.allocator, {});
    try std.testing.expect(meta.unregister());
}

test "unregisterLevel unregisters inheritors before parents in reverse order" {
    const Recorder = struct {
        const Self = @This();

        ids: [8]u8 = undefined,
        len: usize = 0,

        fn record(ctx: *anyopaque) void {
            const slot: *Slot = @ptrCast(@alignCast(ctx));
            slot.recorder.ids[slot.recorder.len] = slot.id;
            slot.recorder.len += 1;
        }

        const Slot = struct {
            recorder: *Self,
            id: u8,
        };
    };

    var rec: Recorder = .{};
    var s_base: Recorder.Slot = .{ .recorder = &rec, .id = 'A' };
    var s_child1: Recorder.Slot = .{ .recorder = &rec, .id = 'B' };
    var s_grandchild: Recorder.Slot = .{ .recorder = &rec, .id = 'C' };
    var s_child2: Recorder.Slot = .{ .recorder = &rec, .id = 'D' };
    var s_editor: Recorder.Slot = .{ .recorder = &rec, .id = 'E' };

    var entries = [_]UnregisterEntry{
        .{ .level = 2, .depth = 1, .order = 0, .registered = true, .context = &s_base, .unregister_fn = &Recorder.record },
        .{ .level = 2, .depth = 2, .order = 1, .registered = true, .context = &s_child1, .unregister_fn = &Recorder.record },
        .{ .level = 2, .depth = 3, .order = 2, .registered = true, .context = &s_grandchild, .unregister_fn = &Recorder.record },
        .{ .level = 2, .depth = 2, .order = 3, .registered = true, .context = &s_child2, .unregister_fn = &Recorder.record },
        .{ .level = 3, .depth = 1, .order = 4, .registered = true, .context = &s_editor, .unregister_fn = &Recorder.record },
    };

    // Unregister scene level (2): depth 3 ('C'), depth 2 LIFO ('D', 'B'), depth 1 ('A').
    try std.testing.expectEqual(@as(usize, 4), unregisterLevel(&entries, 2));
    try std.testing.expectEqualStrings("CDBA", rec.ids[0..rec.len]);
    try std.testing.expect(entries[4].registered);

    // Calling again is a no-op; editor level (3) still unregisters cleanly.
    try std.testing.expectEqual(@as(usize, 0), unregisterLevel(&entries, 2));
    try std.testing.expectEqual(@as(usize, 1), unregisterLevel(&entries, 3));
    try std.testing.expectEqualStrings("CDBAE", rec.ids[0..rec.len]);
}

test "initDefaultInstance and state snapshot roundtrip including embedded base and schema evolution" {
    const alloc = std.testing.allocator;
    var alloc_copy = alloc;

    try std.testing.expectEqual(RecreateStrategy.direct, recreateStrategy(testing.DerivedNode, *Allocator));

    var old_obj: testing.FakeObject = .{ .id = 42 };
    const original = try initDefaultInstance(testing.DerivedNode, *Allocator, &alloc_copy, &old_obj);
    defer {
        original.title.deinit();
        alloc.destroy(original);
    }

    original.base.base_counter = 999;
    original.health = 17;
    original.mode = .active;
    original.flags = .{ .visible = true, .solid = true };
    original.stats = .{ .hp = 250, .speed = 9.5 };
    original.optional_score = null;
    original.title = try testing.OwnedText.init(alloc, "hero");
    original.custom_note = 12345;

    var store: MemoryStateStore = .init(alloc);
    defer store.deinit();

    try saveState(testing.DerivedNode, original, &store);

    // Recreate same schema on the surviving object.
    const recreated = try initDefaultInstance(testing.DerivedNode, *Allocator, &alloc_copy, &old_obj);
    defer {
        recreated.title.deinit();
        alloc.destroy(recreated);
    }
    try restoreState(testing.DerivedNode, recreated, &store);

    try std.testing.expectEqual(@as(*anyopaque, @ptrCast(&old_obj)), getRootBase(testing.DerivedNode, recreated));
    try std.testing.expectEqual(@as(i64, 999), recreated.base.base_counter);
    try std.testing.expectEqual(@as(i32, 17), recreated.health);
    try std.testing.expectEqual(testing.Mode.active, recreated.mode);
    try std.testing.expect(recreated.flags.visible and recreated.flags.solid);
    try std.testing.expectEqual(@as(i32, 250), recreated.stats.hp);
    try std.testing.expectEqual(@as(f32, 9.5), recreated.stats.speed);
    try std.testing.expectEqual(@as(?i64, null), recreated.optional_score);
    try std.testing.expectEqualStrings("hero", recreated.title.buf);
    try std.testing.expectEqual(@as(i64, 12345), recreated.custom_note);

    // Recreate evolved schema (health changed i32 -> bool, newly_added added, title removed).
    var new_obj: testing.FakeObject = .{ .id = 77 };
    const evolved = try initDefaultInstance(testing.ReloadedDerivedV2, *Allocator, &alloc_copy, &new_obj);
    defer alloc.destroy(evolved);
    try restoreState(testing.ReloadedDerivedV2, evolved, &store);

    try std.testing.expectEqual(@as(i64, 999), evolved.base.base_counter);
    try std.testing.expectEqual(true, evolved.health); // type mismatch kept default
    try std.testing.expectEqual(testing.Mode.active, evolved.mode);
    try std.testing.expectEqual(@as(?i64, null), evolved.optional_score);
    try std.testing.expectEqual(@as(f64, 4.25), evolved.newly_added); // new field kept default

    // Verify setRootBase rebinding through embedded base structs.
    var swapped_obj: testing.FakeObject = .{ .id = 88 };
    setRootBase(testing.ReloadedDerivedV2, evolved, &swapped_obj);
    try std.testing.expectEqual(@as(*anyopaque, @ptrCast(&swapped_obj)), getRootBase(testing.ReloadedDerivedV2, evolved));
}

test "recreateStrategy, extractAllocator, and hot_reload_preserve_fields opt-out" {
    const CustomNode = struct {
        base: *testing.FakeObject,
        pub fn recreate(_: *testing.FakeObject) *@This() {
            unreachable;
        }
    };
    const NonDefaultedNode = struct {
        base: *testing.FakeObject,
        required_id: i64,
    };
    const OptOutNode = struct {
        pub const hot_reload_preserve_fields = false;
        base: *testing.FakeObject,
        counter: i64 = 1,
    };
    const UserdataBox = struct {
        allocator: Allocator,
    };

    try std.testing.expectEqual(RecreateStrategy.custom, recreateStrategy(CustomNode, void));
    try std.testing.expectEqual(RecreateStrategy.create_and_rebind, recreateStrategy(NonDefaultedNode, *Allocator));
    try std.testing.expectEqual(RecreateStrategy.create_and_rebind, recreateStrategy(testing.DerivedNode, void));
    try std.testing.expectEqual(RecreateStrategy.direct, recreateStrategy(testing.DerivedNode, UserdataBox));
    try std.testing.expectEqual(RecreateStrategy.direct, recreateStrategy(testing.DerivedNode, *UserdataBox));

    var box: UserdataBox = .{ .allocator = std.testing.allocator };
    try std.testing.expect(extractAllocator(std.testing.allocator) != null);
    try std.testing.expect(extractAllocator(box) != null);
    try std.testing.expect(extractAllocator(&box) != null);
    try std.testing.expect(extractAllocator({}) == null);

    var fake: testing.FakeObject = .{ .id = 1 };
    var opt_out: OptOutNode = .{ .base = &fake, .counter = 42 };
    var store: MemoryStateStore = .init(std.testing.allocator);
    defer store.deinit();

    try saveState(OptOutNode, &opt_out, &store);
    try std.testing.expectEqual(@as(usize, 0), store.count());
}

test "PredeleteTracker handles empty, duplicate marks, FIFO eviction, middle removal, and sustained churn" {
    PredeleteTracker.reset();
    defer PredeleteTracker.reset();

    var objs: [128]testing.FakeObject = undefined;
    for (&objs, 0..) |*o, i| o.* = .{ .id = i };

    // Empty state
    try std.testing.expect(!PredeleteTracker.isMarked(&objs[0]));
    try std.testing.expect(!PredeleteTracker.consume(&objs[0]));

    // Duplicate mark is idempotent and does not consume extra capacity
    for (0..100) |_| PredeleteTracker.mark(&objs[0]);
    for (1..64) |i| PredeleteTracker.mark(&objs[i]);
    try std.testing.expect(PredeleteTracker.isMarked(&objs[0]));
    try std.testing.expect(PredeleteTracker.isMarked(&objs[63]));

    // 65th distinct object evicts oldest (objs[0]), retaining objs[1..65]
    PredeleteTracker.mark(&objs[64]);
    try std.testing.expect(!PredeleteTracker.isMarked(&objs[0]));
    try std.testing.expect(!PredeleteTracker.consume(&objs[0]));
    try std.testing.expect(PredeleteTracker.isMarked(&objs[1]));
    try std.testing.expect(PredeleteTracker.isMarked(&objs[64]));

    // Middle removal + FIFO consumption preserves all remaining entries
    try std.testing.expect(PredeleteTracker.consume(&objs[32]));
    try std.testing.expect(!PredeleteTracker.consume(&objs[32]));
    for (1..65) |i| {
        if (i == 32) continue;
        try std.testing.expect(PredeleteTracker.consume(&objs[i]));
        try std.testing.expect(!PredeleteTracker.consume(&objs[i]));
    }
    try std.testing.expect(!PredeleteTracker.isMarked(&objs[64]));

    // Sustained churn across 2000 cycles (verifies backward-shift deletion never leaks slots or degrades)
    for (0..2000) |round| {
        const a = &objs[round & 127];
        const b = &objs[(round + 37) & 127];
        PredeleteTracker.mark(a);
        PredeleteTracker.mark(b);
        try std.testing.expect(PredeleteTracker.consume(a));
        try std.testing.expect(PredeleteTracker.consume(b));
    }
    try std.testing.expect(!PredeleteTracker.isMarked(&objs[0]));
}

test "unregisterLevel covers empty, single, shuffled high-depth pdq, tie-breaking, re-entrant, and >4096 batched paths" {
    // Empty slice
    var empty: [0]UnregisterEntry = .{};
    try std.testing.expectEqual(@as(usize, 0), unregisterLevel(&empty, 2));

    // Shuffled orders + high depth (>32) + duplicate (depth, order) tie-breaking (smaller slice index first)
    const TieRec = struct {
        const Self = @This();
        out: [6]u8 = undefined,
        len: usize = 0,
        fn cb(raw: *anyopaque) void {
            const s: *Slot = @ptrCast(@alignCast(raw));
            s.rec.out[s.rec.len] = s.tag;
            s.rec.len += 1;
        }
        const Slot = struct { rec: *Self, tag: u8, };
    };
    var trec: TieRec = .{};
    var ts = [_]TieRec.Slot{
        .{ .rec = &trec, .tag = '0' },
        .{ .rec = &trec, .tag = '1' },
        .{ .rec = &trec, .tag = '2' },
        .{ .rec = &trec, .tag = '3' },
        .{ .rec = &trec, .tag = '4' },
        .{ .rec = &trec, .tag = '5' },
    };
    var mixed = [_]UnregisterEntry{
        .{ .level = 2, .depth = 50, .order = 5, .registered = true, .context = &ts[0], .unregister_fn = &TieRec.cb },
        .{ .level = 2, .depth = 50, .order = 5, .registered = true, .context = &ts[1], .unregister_fn = &TieRec.cb },
        .{ .level = 2, .depth = 100, .order = 1, .registered = true, .context = &ts[2], .unregister_fn = &TieRec.cb },
        .{ .level = 2, .depth = 50, .order = 9, .registered = true, .context = &ts[3], .unregister_fn = &TieRec.cb },
        .{ .level = 2, .depth = 10, .order = 99, .registered = false, .context = &ts[4], .unregister_fn = &TieRec.cb },
        .{ .level = 3, .depth = 999, .order = 0, .registered = true, .context = &ts[5], .unregister_fn = &TieRec.cb },
    };
    try std.testing.expectEqual(@as(usize, 4), unregisterLevel(&mixed, 2));
    // Expected: depth 100 ('2'), depth 50 order 9 ('3'), depth 50 order 5 idx 0 ('0'), idx 1 ('1').
    try std.testing.expectEqualStrings("2301", trec.out[0..trec.len]);
    // Slice order preserved: index 5 (level 3) must remain registered at index 5.
    try std.testing.expect(mixed[5].registered);
    try std.testing.expectEqual(@as(usize, 1), unregisterLevel(&mixed, 3));
    try std.testing.expectEqualStrings("23015", trec.out[0..trec.len]);

    // Re-entrant callback unregisters a lower-priority entry before its turn
    const Reentrant = struct {
        entries: []UnregisterEntry,
        calls: usize = 0,
        fn cb(raw: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.calls += 1;
            self.entries[0].registered = false;
        }
    };
    var re_entries: [2]UnregisterEntry = undefined;
    var re: Reentrant = .{ .entries = &re_entries };
    re_entries[0] = .{ .level = 2, .depth = 1, .order = 0, .registered = true, .context = &re, .unregister_fn = &Reentrant.cb };
    re_entries[1] = .{ .level = 2, .depth = 2, .order = 1, .registered = true, .context = &re, .unregister_fn = &Reentrant.cb };
    try std.testing.expectEqual(@as(usize, 1), unregisterLevel(&re_entries, 2));
    try std.testing.expectEqual(@as(usize, 1), re.calls);

    // Large >4096 chunked min-heap path (N = 5000, arbitrary shuffled depths & orders)
    const alloc = std.testing.allocator;
    const n_large: usize = 5000;
    const BigTracker = struct {
        const Self = @This();
        count: usize = 0,
        last_depth: usize = std.math.maxInt(usize),
        last_order: usize = std.math.maxInt(usize),
        last_idx: usize = 0,
        fn cb(raw: *anyopaque) void {
            const s: *Slot = @ptrCast(@alignCast(raw));
            const t = s.tracker;
            if (t.count > 0) {
                const ok = s.depth < t.last_depth or
                    (s.depth == t.last_depth and s.order < t.last_order) or
                    (s.depth == t.last_depth and s.order == t.last_order and s.idx > t.last_idx);
                std.debug.assert(ok);
            }
            t.last_depth = s.depth;
            t.last_order = s.order;
            t.last_idx = s.idx;
            t.count += 1;
        }
        const Slot = struct { tracker: *Self, depth: usize, order: usize, idx: usize, };
    };
    const big_slots = try alloc.alloc(BigTracker.Slot, n_large);
    defer alloc.free(big_slots);
    const big_entries = try alloc.alloc(UnregisterEntry, n_large);
    defer alloc.free(big_entries);
    var big_tracker: BigTracker = .{};
    for (0..n_large) |i| {
        const depth = (i *% 37) % 64;
        const order = (i *% 1009) % 5000;
        big_slots[i] = .{ .tracker = &big_tracker, .depth = depth, .order = order, .idx = i };
        big_entries[i] = .{
            .level = 2,
            .depth = depth,
            .order = order,
            .registered = true,
            .context = @ptrCast(&big_slots[i]),
            .unregister_fn = &BigTracker.cb,
        };
    }
    try std.testing.expectEqual(n_large, unregisterLevel(big_entries, 2));
    try std.testing.expectEqual(n_large, big_tracker.count);
    try std.testing.expectEqual(@as(usize, 0), unregisterLevel(big_entries, 2));
}

test "hot-reload signal restore decisions and portable Callable snapshot checks" {
    const refcounted_id: i64 = @bitCast(@as(u64, 0x8000_0000_0000_0001));
    try std.testing.expect(shouldSnapshotCallable(12345, false));
    try std.testing.expect(shouldSnapshotCallable(refcounted_id, false));
    try std.testing.expect(!shouldSnapshotCallable(0, false));
    try std.testing.expect(!shouldSnapshotCallable(12345, true));
    try std.testing.expect(!shouldSnapshotCallable(refcounted_id, true));

    try std.testing.expectEqual(
        ConnectionRestoreAction.reconnect,
        evaluateConnectionRestore(true, true, true, true, false),
    );
    try std.testing.expectEqual(
        ConnectionRestoreAction.skip_already_connected,
        evaluateConnectionRestore(true, true, true, true, true),
    );
    try std.testing.expectEqual(
        ConnectionRestoreAction.skip_dead_endpoint,
        evaluateConnectionRestore(false, true, true, true, false),
    );
    try std.testing.expectEqual(
        ConnectionRestoreAction.skip_dead_endpoint,
        evaluateConnectionRestore(true, false, true, true, false),
    );
    try std.testing.expectEqual(
        ConnectionRestoreAction.skip_missing_member,
        evaluateConnectionRestore(true, true, false, true, false),
    );
    try std.testing.expectEqual(
        ConnectionRestoreAction.skip_missing_member,
        evaluateConnectionRestore(true, true, true, false, false),
    );
}


const std = @import("std");
const Allocator = std.mem.Allocator;
