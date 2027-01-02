//! Run zig build bench-compile-bindings -Doptimize=ReleaseFast --summary all -j1 from the gdzig directory.
//! Link the same benchmark target against two binding versions, using a different --cache-dir each round, and keep the Zig global cache and
//! precision the same. Compare the runtime of gdzig-bindgen and the compile time of gdzig-compile-bindings separately.
//! For compile sampling only. Exported symbols exist only to force code generation and must not be used as a runtime dispatch interface.

/// Walk the real class table and force every public declaration to be analyzed, including resource types outside the node inheritance tree.
export fn bindingDeclarationCount() usize {
    return comptime blk: {
        @setEvalBranchQuota(2_000_000);
        var count: usize = 0;
        for (std.meta.declarations(gdzig.class)) |name| {
            const T = @field(gdzig.class, name);
            if (@TypeOf(T) == type and @typeInfo(T) == .@"opaque" and @hasDecl(T, "Base")) {
                count += std.meta.declarations(T).len;
            }
        }
        if (count == 0) @compileError("binding benchmark did not cover any engine class");
        break :blk count;
    };
}

/// The binding table is only available at runtime. If it stays undefined, ReleaseFast can treat every
/// engine call as unreachable and delete the whole call graph, so the measurement would only cover declaration analysis.
export fn setBindingDispatch(table: *const @TypeOf(gdzig.raw)) void {
    gdzig.raw = table.*;
}

/// Instantiate methods with arguments, without arguments, and across two ancestor levels for each node class. A runtime index stops the compiler
/// from analyzing only one known class, and explicitly calling derived signatures also covers default arguments and const receivers.
export fn compileNodeCalls(index: usize, receiver: *anyopaque) u64 {
    @setEvalBranchQuota(2_000_000);
    comptime var ordinal: usize = 0;
    inline for (comptime std.meta.declarations(gdzig.class)) |name| {
        const T = @field(gdzig.class, name);
        if (comptime @TypeOf(T) == type and @typeInfo(T) == .@"opaque" and
            @hasDecl(T, "Base") and gdzig.class.isA(gdzig.class.Node, T) and !@hasDecl(T, "instance"))
        {
            if (index == ordinal) {
                const node: *const T = @ptrCast(receiver);
                const children: u64 = @intCast(node.getChildCount(.{}));
                return node.getInstanceId() +% children +% @as(u64, @intFromBool(node.isInsideTree()));
            }
            ordinal += 1;
        }
    }
    if (ordinal == 0) @compileError("binding benchmark did not instantiate any node method");
    return 0;
}

const std = @import("std");

const gdzig = @import("gdzig");
