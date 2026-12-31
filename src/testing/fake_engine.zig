pub var get_godot_version_calls: usize = 0;

/// Clear the version-query counter before an isolated entrypoint test.
pub fn reset() void {
    get_godot_version_calls = 0;
}

/// Resolve the version query and memory functions; all other interface names receive an inert stub.
pub fn getProcAddress(name_ptr: [*c]const u8) callconv(.c) c.GDExtensionInterfaceFunctionPtr {
    const name = std.mem.span(@as([*:0]const u8, @ptrCast(name_ptr)));
    if (std.mem.eql(u8, name, "get_godot_version")) return @ptrCast(&getGodotVersion);
    if (std.mem.eql(u8, name, "mem_alloc")) return @ptrCast(&memAlloc);
    if (std.mem.eql(u8, name, "mem_realloc")) return @ptrCast(&memRealloc);
    if (std.mem.eql(u8, name, "mem_free")) return @ptrCast(&memFree);
    return @ptrCast(&stub);
}

/// Assert that the published numeric version matches the fake engine's version.
pub fn expectVersion(version: gdzig.Version) !void {
    try std.testing.expectEqual(options.snapshot_version, .{ version.major, version.minor, version.patch });
}

fn getGodotVersion(version: *c.GDExtensionGodotVersion) callconv(.c) void {
    get_godot_version_calls += 1;
    version.* = .{
        .major = options.snapshot_version[0],
        .minor = options.snapshot_version[1],
        .patch = options.snapshot_version[2],
        .string = "test",
    };
}

// Godot frees without passing a length, so each block stores its own in a header.
const header_len = 16;
const Block = []align(header_len) u8;

fn blockOf(payload: *anyopaque) Block {
    const start: [*]align(header_len) u8 = @ptrFromInt(@intFromPtr(payload) - header_len);
    return start[0..std.mem.readInt(usize, start[0..@sizeOf(usize)], .native)];
}

fn payloadOf(block: Block) *anyopaque {
    std.mem.writeInt(usize, block[0..@sizeOf(usize)], block.len, .native);
    return block.ptr + header_len;
}

fn memAlloc(len: usize) callconv(.c) ?*anyopaque {
    return payloadOf(allocator.alignedAlloc(u8, .@"16", len + header_len) catch return null);
}

fn memRealloc(payload: ?*anyopaque, len: usize) callconv(.c) ?*anyopaque {
    const old = payload orelse return memAlloc(len);
    return payloadOf(allocator.realloc(blockOf(old), len + header_len) catch return null);
}

fn memFree(payload: ?*anyopaque) callconv(.c) void {
    allocator.free(blockOf(payload orelse return));
}

fn stub() callconv(.c) void {}

const std = @import("std");
const allocator = std.testing.allocator;

const gdzig = @import("gdzig");
const c = gdzig.c;

const options = @import("options");
