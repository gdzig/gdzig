//! Platform-abstracted stackful Fiber context switching.
//!
//! - On Windows `x86_64` (`builtin.os.tag == .windows and builtin.cpu.arch == .x86_64`),
//!   uses a compact user-space Windows x64 ABI context switch that preserves all
//!   non-volatile GPRs (`rbx, rbp, rdi, rsi, r12-r15`), `xmm6-xmm15`, `MXCSR`/`FCW`,
//!   and the Windows TEB stack bounds (`StackBase`, `StackLimit`, `DeallocationStack`),
//!   avoiding `CreateFiber`/`SwitchToFiber` kernel32 overhead and never mutating the
//!   host Godot thread via `ConvertThreadToFiber`.
//! - On other Windows architectures (e.g. `aarch64`), falls back to native Win32 Fiber APIs.
//! - On POSIX `x86_64` and `aarch64` (Linux / macOS / BSD), provides compact
//!   callee-saved register context switching over 16-byte-aligned heap stacks.
//! - On other targets, compiles cleanly and returns `error.FiberUnsupported`.

/// Default stack size for a newly created coroutine fiber (64 KiB).
pub const default_stack_size: usize = 64 * 1024;

/// Minimum allowed stack size for a coroutine fiber (16 KiB).
pub const min_stack_size: usize = 16 * 1024;

pub const Error = error{
    FiberCreateFailed,
    FiberConvertFailed,
    FiberUnsupported,
    OutOfMemory,
};

/// Entry function invoked inside a newly created fiber.
///
/// IMPORTANT: `entry` MUST switch back to its caller via `switchBack` before
/// completing and MUST NEVER return normally (returning off a Win32 fiber
/// terminates the OS thread via `ExitThread`).
pub const EntryFn = *const fn (*anyopaque) noreturn;

/// Stable bootstrap record passed into the fiber trampoline.
/// Must live at a stable address for the lifetime of the fiber.
pub const Bootstrap = struct {
    entry: EntryFn,
    arg: *anyopaque,
};

pub const is_supported: bool = switch (builtin.os.tag) {
    .windows => true,
    else => switch (builtin.cpu.arch) {
        .x86_64, .aarch64 => true,
        else => false,
    },
};

const Backend = if (builtin.os.tag == .windows and builtin.cpu.arch == .x86_64)
    WindowsX86_64Backend
else if (builtin.os.tag == .windows)
    WindowsBackend
else if (builtin.cpu.arch == .x86_64)
    PosixX86_64Backend
else if (builtin.cpu.arch == .aarch64)
    PosixAarch64Backend
else
    UnsupportedBackend;

/// Caller/host execution context captured when switching into a `Fiber`.
pub const HostFiber = Backend.HostHandle;

/// Owned stackful fiber handle.
pub const Fiber = struct {
    handle: Backend.Handle,

    /// Ensures the current OS thread can act as a fiber caller and returns its
    /// host context handle. Idempotent on Windows (checks `IsThreadAFiber()`
    /// before calling `ConvertThreadToFiber`).
    pub inline fn ensureHost() Error!HostFiber {
        return Backend.ensureHost();
    }

    /// Creates a suspended fiber whose trampoline will invoke `bootstrap.entry(bootstrap.arg)`.
    /// `bootstrap` must remain at a stable address until the fiber is destroyed.
    pub fn create(allocator: Allocator, stack_size: usize, bootstrap: *Bootstrap) Error!Fiber {
        return .{ .handle = try Backend.create(allocator, stack_size, bootstrap) };
    }

    /// Suspends the current caller (saving its context into `caller`) and
    /// switches execution into `self`.
    pub inline fn switchTo(self: *Fiber, caller: *HostFiber) Error!void {
        try Backend.switchTo(caller, &self.handle);
    }

    /// Suspends `self` and switches execution back to `caller`.
    pub inline fn switchBack(self: *Fiber, caller: *const HostFiber) void {
        Backend.switchBack(&self.handle, caller);
    }

    /// Destroys `self` and frees its stack.
    ///
    /// MUST ONLY be called after `self` has switched back to the caller —
    /// NEVER call `destroy()` from inside the fiber itself!
    pub fn destroy(self: *Fiber, allocator: Allocator) void {
        Backend.destroy(&self.handle, allocator);
    }
};

fn normalizeStackSize(requested: usize) usize {
    const raw = if (requested == 0) default_stack_size else @max(requested, min_stack_size);
    return std.mem.alignForward(usize, raw, 16);
}

/// Fast user-space Windows x64 fiber backend.
///
/// Preserves the full Windows x64 non-volatile state (`xmm6..xmm15`, `rbx`,
/// `rbp`, `rdi`, `rsi`, `r12..r15`, `MXCSR`, `x87 FCW`) plus the TEB stack
/// bounds (`gs:0x08` StackBase, `gs:0x10` StackLimit, `gs:0x1478`
/// DeallocationStack) so `__chkstk`, stack probes, and unwind tables remain
/// consistent without calling `ConvertThreadToFiber` or `SwitchToFiber`.
const WindowsX86_64Backend = struct {
    comptime {
        if (builtin.os.tag == .windows and builtin.cpu.arch == .x86_64) {
            std.debug.assert(@offsetOf(std.os.windows.NT_TIB, "StackBase") == 0x08);
            std.debug.assert(@offsetOf(std.os.windows.NT_TIB, "StackLimit") == 0x10);
            std.debug.assert(@offsetOf(std.os.windows.TEB, "TlsSlots") == 0x1480);
        }
    }

    pub const HostHandle = extern struct {
        rsp: usize = 0,
    };

    pub const Handle = struct {
        ctx: HostHandle = .{},
        stack: []align(16) u8,
    };

    pub inline fn ensureHost() Error!HostHandle {
        return .{};
    }

    fn runBootstrap(boot: *Bootstrap) callconv(.c) noreturn {
        boot.entry(boot.arg);
    }

    fn trampoline() callconv(.naked) void {
        // Entered via `retq` from `switchContext` with `%rsp == stack_top`
        // (16-byte aligned) and `%r12 == @intFromPtr(bootstrap)`.
        // Reserve 32 bytes of Windows x64 shadow space (`%rsp % 16 == 0`), then
        // `call` pushes 8 bytes so `runBootstrap` enters with `%rsp % 16 == 8`.
        asm volatile (
            \\ subq $32, %%rsp
            \\ movq %%r12, %%rcx
            \\ call %[run:P]
            :
            : [run] "X" (&runBootstrap),
        );
    }

    fn switchContext() callconv(.naked) void {
        // Windows x64 ABI: `from` in `%rcx`, `to` in `%rdx`.
        // On entry `%rsp % 16 == 8`, so `subq $264, %rsp` aligns `%rsp` to 16 bytes
        // for aligned `movaps` spills of `xmm6..xmm15`.
        asm volatile (
            \\ subq $264, %%rsp
            \\ movaps %%xmm6, 0(%%rsp)
            \\ movaps %%xmm7, 16(%%rsp)
            \\ movaps %%xmm8, 32(%%rsp)
            \\ movaps %%xmm9, 48(%%rsp)
            \\ movaps %%xmm10, 64(%%rsp)
            \\ movaps %%xmm11, 80(%%rsp)
            \\ movaps %%xmm12, 96(%%rsp)
            \\ movaps %%xmm13, 112(%%rsp)
            \\ movaps %%xmm14, 128(%%rsp)
            \\ movaps %%xmm15, 144(%%rsp)
            \\ movq %%rbx, 160(%%rsp)
            \\ movq %%rbp, 168(%%rsp)
            \\ movq %%rdi, 176(%%rsp)
            \\ movq %%rsi, 184(%%rsp)
            \\ movq %%r12, 192(%%rsp)
            \\ movq %%r13, 200(%%rsp)
            \\ movq %%r14, 208(%%rsp)
            \\ movq %%r15, 216(%%rsp)
            \\ movq %%gs:0x08, %%rax
            \\ movq %%rax, 224(%%rsp)
            \\ movq %%gs:0x10, %%rax
            \\ movq %%rax, 232(%%rsp)
            \\ movq %%gs:0x1478, %%rax
            \\ movq %%rax, 240(%%rsp)
            \\ stmxcsr 248(%%rsp)
            \\ fnstcw 252(%%rsp)
            \\ movl 248(%%rsp), %%r8d
            \\ movzwl 252(%%rsp), %%r9d
            \\ movq %%rsp, (%%rcx)
            \\ movq (%%rdx), %%rsp
            \\ cmpl 248(%%rsp), %%r8d
            \\ je 1f
            \\ ldmxcsr 248(%%rsp)
            \\1:
            \\ movzwl 252(%%rsp), %%eax
            \\ cmpl %%eax, %%r9d
            \\ je 2f
            \\ fldcw 252(%%rsp)
            \\2:
            \\ movq 240(%%rsp), %%rax
            \\ movq %%rax, %%gs:0x1478
            \\ movq 232(%%rsp), %%rax
            \\ movq %%rax, %%gs:0x10
            \\ movq 224(%%rsp), %%rax
            \\ movq %%rax, %%gs:0x08
            \\ movq 216(%%rsp), %%r15
            \\ movq 208(%%rsp), %%r14
            \\ movq 200(%%rsp), %%r13
            \\ movq 192(%%rsp), %%r12
            \\ movq 184(%%rsp), %%rsi
            \\ movq 176(%%rsp), %%rdi
            \\ movq 168(%%rsp), %%rbp
            \\ movq 160(%%rsp), %%rbx
            \\ movaps 144(%%rsp), %%xmm15
            \\ movaps 128(%%rsp), %%xmm14
            \\ movaps 112(%%rsp), %%xmm13
            \\ movaps 96(%%rsp), %%xmm12
            \\ movaps 80(%%rsp), %%xmm11
            \\ movaps 64(%%rsp), %%xmm10
            \\ movaps 48(%%rsp), %%xmm9
            \\ movaps 32(%%rsp), %%xmm8
            \\ movaps 16(%%rsp), %%xmm7
            \\ movaps 0(%%rsp), %%xmm6
            \\ addq $264, %%rsp
            \\ retq
        );
    }

    inline fn callSwitch(from: *HostHandle, to: *const HostHandle) void {
        const SwitchFn = *const fn (*HostHandle, *const HostHandle) callconv(.c) void;
        const f: SwitchFn = @ptrCast(&switchContext);
        f(from, to);
    }

    pub fn create(allocator: Allocator, stack_size: usize, bootstrap: *Bootstrap) Error!Handle {
        const size = normalizeStackSize(stack_size);
        const stack = allocator.alignedAlloc(u8, .@"16", size) catch return error.OutOfMemory;
        const base = @intFromPtr(stack.ptr);
        const top = base + stack.len;
        // 272 bytes = 264-byte saved register frame + 8-byte initial return slot (16B aligned).
        const sp = top - 272;
        const frame: [*]u8 = @ptrFromInt(sp);
        @memset(frame[0..272], 0);
        const words: [*]usize = @ptrFromInt(sp);
        words[24] = @intFromPtr(bootstrap); // r12 at offset 192
        words[28] = top; // TEB.StackBase at offset 224
        words[29] = base; // TEB.StackLimit at offset 232
        words[30] = base; // TEB.DeallocationStack at offset 240
        std.mem.writeInt(u32, frame[248..252], 0x1F80, .little); // default MXCSR
        std.mem.writeInt(u16, frame[252..254], 0x027F, .little); // default Windows x64 x87 FCW
        words[33] = @intFromPtr(&trampoline); // return rip at offset 264
        return .{
            .ctx = .{ .rsp = sp },
            .stack = stack,
        };
    }

    pub inline fn switchTo(caller: *HostHandle, target: *Handle) Error!void {
        callSwitch(caller, &target.ctx);
    }

    pub inline fn switchBack(self: *Handle, caller: *const HostHandle) void {
        callSwitch(&self.ctx, caller);
    }

    pub fn destroy(self: *Handle, allocator: Allocator) void {
        allocator.free(self.stack);
    }
};

const WindowsBackend = struct {
    extern "kernel32" fn IsThreadAFiber() callconv(.winapi) c_int;
    extern "kernel32" fn ConvertThreadToFiber(lpParameter: ?*anyopaque) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn CreateFiber(
        dwStackSize: usize,
        lpStartAddress: *const fn (?*anyopaque) callconv(.winapi) void,
        lpParameter: ?*anyopaque,
    ) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn SwitchToFiber(lpFiber: *anyopaque) callconv(.winapi) void;
    extern "kernel32" fn DeleteFiber(lpFiber: *anyopaque) callconv(.winapi) void;

    pub const HostHandle = ?*anyopaque;

    pub const Handle = struct {
        raw: *anyopaque,
    };

    // Windows non-fiber threads carry a non-zero sentinel (0x1e00) in TEB.FiberData,
    // so GetCurrentFiber() alone cannot distinguish converted threads. Once converted
    // via ConvertThreadToFiber, this module assumes external code never calls
    // ConvertFiberToThread on the host thread, letting `thread_is_fiber` skip
    // IsThreadAFiber() and read TEB.FiberData directly.
    threadlocal var thread_is_fiber: bool = false;

    pub inline fn ensureHost() Error!HostHandle {
        if (thread_is_fiber) {
            const current = GetCurrentFiber();
            if (@intFromPtr(current) != 0) return current;
        }
        return ensureHostSlow();
    }

    noinline fn ensureHostSlow() Error!HostHandle {
        @branchHint(.cold);
        if (IsThreadAFiber() != 0) {
            thread_is_fiber = true;
            // GetCurrentFiber is a TEB macro in the Windows SDK, not a linkable symbol.
            // Keep a wrapper with the same name that reads the same FiberData, avoiding a declaration of a nonexistent
            // kernel32 export while matching the semantics of Win32 GetCurrentFiber exactly.
            const raw = GetCurrentFiber();
            if (@intFromPtr(raw) == 0) return error.FiberConvertFailed;
            return raw;
        }
        const converted = ConvertThreadToFiber(null) orelse return error.FiberConvertFailed;
        thread_is_fiber = true;
        return converted;
    }

    inline fn GetCurrentFiber() ?*anyopaque {
        return std.os.windows.teb().NtTib.DUMMYUNIONNAME.FiberData;
    }

    fn trampoline(param: ?*anyopaque) callconv(.winapi) void {
        const boot: *Bootstrap = @ptrCast(@alignCast(param.?));
        boot.entry(boot.arg);
    }

    pub fn create(allocator: Allocator, stack_size: usize, bootstrap: *Bootstrap) Error!Handle {
        _ = allocator;
        const size = normalizeStackSize(stack_size);
        const raw = CreateFiber(size, &trampoline, @ptrCast(bootstrap)) orelse return error.FiberCreateFailed;
        return .{ .raw = raw };
    }

    pub inline fn switchTo(caller: *HostHandle, target: *Handle) Error!void {
        // Capture the *currently executing* fiber every time so nested
        // fiber-cancels-fiber switches return cleanly to the true caller.
        caller.* = try ensureHost();
        SwitchToFiber(target.raw);
    }

    pub inline fn switchBack(self: *Handle, caller: *const HostHandle) void {
        _ = self;
        SwitchToFiber(caller.*.?);
    }

    pub fn destroy(self: *Handle, allocator: Allocator) void {
        _ = allocator;
        DeleteFiber(self.raw);
    }
};

const PosixX86_64Backend = struct {
    pub const HostHandle = extern struct {
        rsp: usize = 0,
    };

    pub const Handle = struct {
        ctx: HostHandle = .{},
        stack: []align(16) u8,
    };

    pub fn ensureHost() Error!HostHandle {
        return .{};
    }

    fn runBootstrap(boot: *Bootstrap) callconv(.c) noreturn {
        boot.entry(boot.arg);
    }

    fn trampoline() callconv(.naked) void {
        // On entry via `retq` from `switchContext`, `%r12` holds `*Bootstrap`
        // and `%rsp % 16 == 8` (exact System V AMD64 function-entry alignment).
        asm volatile (
            \\ movq %%r12, %%rdi
            \\ jmp %[run:P]
            :
            : [run] "X" (&runBootstrap),
        );
    }

    fn switchContext() callconv(.naked) void {
        // System V AMD64 ABI: `from` in `%rdi`, `to` in `%rsi`.
        asm volatile (
            \\ pushq %%rbp
            \\ pushq %%rbx
            \\ pushq %%r12
            \\ pushq %%r13
            \\ pushq %%r14
            \\ pushq %%r15
            \\ movq %%rsp, (%%rdi)
            \\ movq (%%rsi), %%rsp
            \\ popq %%r15
            \\ popq %%r14
            \\ popq %%r13
            \\ popq %%r12
            \\ popq %%rbx
            \\ popq %%rbp
            \\ retq
        );
    }

    inline fn callSwitch(from: *HostHandle, to: *const HostHandle) void {
        const SwitchFn = *const fn (*HostHandle, *const HostHandle) callconv(.c) void;
        const f: SwitchFn = @ptrCast(&switchContext);
        f(from, to);
    }

    pub fn create(allocator: Allocator, stack_size: usize, bootstrap: *Bootstrap) Error!Handle {
        const size = normalizeStackSize(stack_size);
        const stack = allocator.alignedAlloc(u8, .@"16", size) catch return error.OutOfMemory;
        const top = @intFromPtr(stack.ptr) + stack.len;
        // Layout at top of 16-byte-aligned stack (8 words = 64 bytes):
        // [0]=r15, [1]=r14, [2]=r13, [3]=r12(bootstrap), [4]=rbx, [5]=rbp, [6]=rip(trampoline), [7]=0(dummy ret)
        const sp = top - 8 * @sizeOf(usize);
        const words: [*]usize = @ptrFromInt(sp);
        @memset(words[0..8], 0);
        words[3] = @intFromPtr(bootstrap);
        words[6] = @intFromPtr(&trampoline);
        return .{
            .ctx = .{ .rsp = sp },
            .stack = stack,
        };
    }

    pub fn switchTo(caller: *HostHandle, target: *Handle) Error!void {
        callSwitch(caller, &target.ctx);
    }

    pub fn switchBack(self: *Handle, caller: *const HostHandle) void {
        callSwitch(&self.ctx, caller);
    }

    pub fn destroy(self: *Handle, allocator: Allocator) void {
        allocator.free(self.stack);
    }
};

const PosixAarch64Backend = struct {
    pub const HostHandle = extern struct {
        sp: usize = 0,
    };

    pub const Handle = struct {
        ctx: HostHandle = .{},
        stack: []align(16) u8,
    };

    pub fn ensureHost() Error!HostHandle {
        return .{};
    }

    fn runBootstrap(boot: *Bootstrap) callconv(.c) noreturn {
        boot.entry(boot.arg);
    }

    fn trampoline() callconv(.naked) void {
        // On entry via `ret` from `switchContext`, `x19` holds `*Bootstrap`
        // and `x20` holds `&runBootstrap`, with `sp` 16-byte aligned.
        asm volatile (
            \\ mov x0, x19
            \\ br x20
        );
    }

    fn switchContext() callconv(.naked) void {
        // AAPCS64: `from` in `x0`, `to` in `x1`. Save x19-x30 (96 B) + d8-d15 (64 B) = 160 B.
        asm volatile (
            \\ sub sp, sp, #160
            \\ stp x19, x20, [sp, #0]
            \\ stp x21, x22, [sp, #16]
            \\ stp x23, x24, [sp, #32]
            \\ stp x25, x26, [sp, #48]
            \\ stp x27, x28, [sp, #64]
            \\ stp x29, x30, [sp, #80]
            \\ stp d8, d9, [sp, #96]
            \\ stp d10, d11, [sp, #112]
            \\ stp d12, d13, [sp, #128]
            \\ stp d14, d15, [sp, #144]
            \\ mov x9, sp
            \\ str x9, [x0]
            \\ ldr x9, [x1]
            \\ mov sp, x9
            \\ ldp x19, x20, [sp, #0]
            \\ ldp x21, x22, [sp, #16]
            \\ ldp x23, x24, [sp, #32]
            \\ ldp x25, x26, [sp, #48]
            \\ ldp x27, x28, [sp, #64]
            \\ ldp x29, x30, [sp, #80]
            \\ ldp d8, d9, [sp, #96]
            \\ ldp d10, d11, [sp, #112]
            \\ ldp d12, d13, [sp, #128]
            \\ ldp d14, d15, [sp, #144]
            \\ add sp, sp, #160
            \\ ret
        );
    }

    inline fn callSwitch(from: *HostHandle, to: *const HostHandle) void {
        const SwitchFn = *const fn (*HostHandle, *const HostHandle) callconv(.c) void;
        const f: SwitchFn = @ptrCast(&switchContext);
        f(from, to);
    }

    pub fn create(allocator: Allocator, stack_size: usize, bootstrap: *Bootstrap) Error!Handle {
        const size = normalizeStackSize(stack_size);
        const stack = allocator.alignedAlloc(u8, .@"16", size) catch return error.OutOfMemory;
        const top = @intFromPtr(stack.ptr) + stack.len;
        const sp = top - 20 * @sizeOf(usize);
        const words: [*]usize = @ptrFromInt(sp);
        @memset(words[0..20], 0);
        words[0] = @intFromPtr(bootstrap); // x19
        words[1] = @intFromPtr(&runBootstrap); // x20
        words[11] = @intFromPtr(&trampoline); // x30 (lr)
        return .{
            .ctx = .{ .sp = sp },
            .stack = stack,
        };
    }

    pub fn switchTo(caller: *HostHandle, target: *Handle) Error!void {
        callSwitch(caller, &target.ctx);
    }

    pub fn switchBack(self: *Handle, caller: *const HostHandle) void {
        callSwitch(&self.ctx, caller);
    }

    pub fn destroy(self: *Handle, allocator: Allocator) void {
        allocator.free(self.stack);
    }
};

const UnsupportedBackend = struct {
    pub const HostHandle = struct {};
    pub const Handle = struct {};

    pub fn ensureHost() Error!HostHandle {
        return error.FiberUnsupported;
    }

    pub fn create(_: Allocator, _: usize, _: *Bootstrap) Error!Handle {
        return error.FiberUnsupported;
    }

    pub fn switchTo(_: *HostHandle, _: *Handle) Error!void {
        return error.FiberUnsupported;
    }

    pub fn switchBack(_: *Handle, _: *const HostHandle) void {
        unreachable;
    }

    pub fn destroy(_: *Handle, _: Allocator) void {}
};

//
// Standalone Pure-Zig Unit Tests
//

test "Fiber switches back and forth cleanly, preserving local stack state and defer order" {
    if (!is_supported) return error.SkipZigTest;

    const State = struct {
        fiber: Fiber = undefined,
        host: HostFiber = undefined,
        boot: Bootstrap = undefined,
        steps: [4]u8 = @splat(0),
        step_count: usize = 0,
        defer_ran: bool = false,
        finished: bool = false,

        fn push(self: *@This(), ch: u8) void {
            self.steps[self.step_count] = ch;
            self.step_count += 1;
        }

        fn entry(raw: *anyopaque) noreturn {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.body();
            self.finished = true;
            self.fiber.switchBack(&self.host);
            unreachable;
        }

        fn body(self: *@This()) void {
            var local_acc: u64 = 10;
            defer {
                self.defer_ran = (local_acc == 42);
                self.push('D');
            }
            self.push('A');
            self.fiber.switchBack(&self.host);
            local_acc += 32;
            self.push('B');
            self.fiber.switchBack(&self.host);
            self.push('C');
        }
    };

    var st: State = .{};
    st.boot = .{ .entry = &State.entry, .arg = @ptrCast(&st) };
    st.host = try Fiber.ensureHost();
    // Idempotent second call to ensureHost must succeed (IsThreadAFiber check on Windows).
    _ = try Fiber.ensureHost();

    st.fiber = try Fiber.create(std.testing.allocator, default_stack_size, &st.boot);
    defer st.fiber.destroy(std.testing.allocator);

    try st.fiber.switchTo(&st.host);
    try std.testing.expectEqualStrings("A", st.steps[0..st.step_count]);
    try std.testing.expect(!st.finished);

    try st.fiber.switchTo(&st.host);
    try std.testing.expectEqualStrings("AB", st.steps[0..st.step_count]);
    try std.testing.expect(!st.finished);

    try st.fiber.switchTo(&st.host);
    try std.testing.expect(st.finished);
    try std.testing.expect(st.defer_ran);
    try std.testing.expectEqualStrings("ABCD", st.steps[0..st.step_count]);
}

test "Fiber created and destroyed without ever resuming leaks nothing" {
    if (!is_supported) return error.SkipZigTest;

    const Dummy = struct {
        fn entry(_: *anyopaque) noreturn {
            unreachable;
        }
    };
    var boot: Bootstrap = .{ .entry = &Dummy.entry, .arg = undefined };
    var f = try Fiber.create(std.testing.allocator, 32 * 1024, &boot);
    f.destroy(std.testing.allocator);
}

test "Fiber preserves non-volatile SIMD/float registers and nested fiber switches" {
    if (!is_supported) return error.SkipZigTest;

    const Vec4 = @Vector(4, f32);
    const NestedState = struct {
        outer: Fiber = undefined,
        inner: Fiber = undefined,
        host: HostFiber = undefined,
        outer_caller: HostFiber = undefined,
        outer_boot: Bootstrap = undefined,
        inner_boot: Bootstrap = undefined,
        inner_sum: f64 = 0,
        outer_sum: f64 = 0,

        fn innerEntry(raw: *anyopaque) noreturn {
            const self: *@This() = @ptrCast(@alignCast(raw));
            var v0: Vec4 = .{ 10.5, 20.5, 30.5, 40.5 };
            var v1: Vec4 = .{ -1.25, 2.75, -3.5, 4.25 };
            var v2: Vec4 = .{ 100.0, 200.0, 300.0, 400.0 };
            std.mem.doNotOptimizeAway(&v0);
            std.mem.doNotOptimizeAway(&v1);
            std.mem.doNotOptimizeAway(&v2);
            self.inner.switchBack(&self.outer_caller);
            const acc = v0 + v1 + v2;
            self.inner_sum = @as(f64, acc[0]) + @as(f64, acc[1]) + @as(f64, acc[2]) + @as(f64, acc[3]);
            self.inner.switchBack(&self.outer_caller);
            unreachable;
        }

        fn outerEntry(raw: *anyopaque) noreturn {
            const self: *@This() = @ptrCast(@alignCast(raw));
            var a: f64 = 1.125;
            var b: f64 = 2.25;
            var c: f64 = 3.375;
            var d: f64 = 4.5;
            var e: f64 = 5.625;
            var f: f64 = 6.75;
            var g: f64 = 7.875;
            var h: f64 = 9.0;
            var vx: Vec4 = .{ 1.5, 2.5, 3.5, 4.5 };
            var vy: Vec4 = .{ 5.5, 6.5, 7.5, 8.5 };
            std.mem.doNotOptimizeAway(&a);
            std.mem.doNotOptimizeAway(&b);
            std.mem.doNotOptimizeAway(&c);
            std.mem.doNotOptimizeAway(&d);
            std.mem.doNotOptimizeAway(&e);
            std.mem.doNotOptimizeAway(&f);
            std.mem.doNotOptimizeAway(&g);
            std.mem.doNotOptimizeAway(&h);
            std.mem.doNotOptimizeAway(&vx);
            std.mem.doNotOptimizeAway(&vy);
            // Switch into nested inner fiber while holding live SIMD/float locals.
            self.inner.switchTo(&self.outer_caller) catch unreachable;
            self.outer.switchBack(&self.host);
            self.inner.switchTo(&self.outer_caller) catch unreachable;
            const vz = vx + vy;
            self.outer_sum = a + b + c + d + e + f + g + h + @as(f64, vz[0] + vz[1] + vz[2] + vz[3]);
            self.outer.switchBack(&self.host);
            unreachable;
        }
    };

    var st: NestedState = .{};
    st.outer_boot = .{ .entry = &NestedState.outerEntry, .arg = @ptrCast(&st) };
    st.inner_boot = .{ .entry = &NestedState.innerEntry, .arg = @ptrCast(&st) };
    st.host = try Fiber.ensureHost();
    st.outer = try Fiber.create(std.testing.allocator, 32 * 1024, &st.outer_boot);
    defer st.outer.destroy(std.testing.allocator);
    st.inner = try Fiber.create(std.testing.allocator, 32 * 1024, &st.inner_boot);
    defer st.inner.destroy(std.testing.allocator);

    // Keep live float/SIMD values across both fiber switches on the host stack as well.
    var h0: Vec4 = .{ 0.25, 0.5, 0.75, 1.0 };
    var h1: Vec4 = .{ 2.0, 3.0, 4.0, 5.0 };
    var h2: f64 = 42.125;
    std.mem.doNotOptimizeAway(&h0);
    std.mem.doNotOptimizeAway(&h1);
    std.mem.doNotOptimizeAway(&h2);

    try st.outer.switchTo(&st.host);
    try st.outer.switchTo(&st.host);

    const hsum = @as(f64, (h0 + h1)[0] + (h0 + h1)[1] + (h0 + h1)[2] + (h0 + h1)[3]) + h2;
    try std.testing.expectApproxEqAbs(@as(f64, 58.625), hsum, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 1104.25), st.inner_sum, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 80.5), st.outer_sum, 1e-6);
}

test "Windows x64 Fiber isolates modified MXCSR across switches" {
    if (!(builtin.os.tag == .windows and builtin.cpu.arch == .x86_64)) return error.SkipZigTest;

    const readMxcsr = struct {
        fn call() u32 {
            var val: u32 = 0;
            asm volatile ("stmxcsr (%[ptr])"
                :
                : [ptr] "r" (&val),
                : .{ .memory = true });
            return val;
        }
    }.call;

    const writeMxcsr = struct {
        fn call(val: u32) void {
            asm volatile ("ldmxcsr (%[ptr])"
                :
                : [ptr] "r" (&val),
                : .{ .memory = true });
        }
    }.call;

    const MxState = struct {
        fiber: Fiber = undefined,
        host: HostFiber = undefined,
        boot: Bootstrap = undefined,
        seen_after_resume: u32 = 0,

        fn entry(raw: *anyopaque) noreturn {
            const self: *@This() = @ptrCast(@alignCast(raw));
            // Set round-toward-zero (bits 13..14 = 0b11 = 0x6000) inside fiber only.
            const orig = readMxcsr();
            const rtz = (orig & ~@as(u32, 0x6000)) | 0x6000;
            writeMxcsr(rtz);
            self.fiber.switchBack(&self.host);
            self.seen_after_resume = readMxcsr();
            writeMxcsr(orig);
            self.fiber.switchBack(&self.host);
            unreachable;
        }
    };

    const host_orig = readMxcsr();
    var st: MxState = .{};
    st.boot = .{ .entry = &MxState.entry, .arg = @ptrCast(&st) };
    st.host = try Fiber.ensureHost();
    st.fiber = try Fiber.create(std.testing.allocator, 32 * 1024, &st.boot);
    defer st.fiber.destroy(std.testing.allocator);

    try st.fiber.switchTo(&st.host);
    // Host MXCSR must remain completely unaffected while fiber is suspended with RTZ mode.
    try std.testing.expectEqual(host_orig & 0x6000, readMxcsr() & 0x6000);

    try st.fiber.switchTo(&st.host);
    // Fiber must have resumed with its own RTZ rounding mode intact, and host stays clean after exit.
    try std.testing.expectEqual(@as(u32, 0x6000), st.seen_after_resume & 0x6000);
    try std.testing.expectEqual(host_orig & 0x6000, readMxcsr() & 0x6000);
}


const std = @import("std");
const Allocator = std.mem.Allocator;

const builtin = @import("builtin");
