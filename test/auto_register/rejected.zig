//! Compile each invalid declaration separately so that one expected diagnostic does not hide the other cases.
fn selected(comptime name: []const u8) bool {
    return std.mem.eql(u8, scenario, name);
}

const Bad = struct {
    pub const godot_exports: schema.Exports = if (selected("count"))
        .{ .methods = .{ .include = &.{.withDefaults("take", .{ 1, 2 })} } }
    else if (selected("narrow"))
        .{ .methods = .{ .include = &.{.withDefaults("take", .{256})} } }
    else if (selected("callback"))
        .{ .properties = &.{.toolButton("take", .{ .text = "Take" })} }
    else if (selected("icon"))
        .{ .properties = &.{.toolButton("clear", .{ .text = "Clear", .icon = "Clear,Reload" })} }
    else if (selected("collision"))
        .{
            .properties = &.{.toolButton("clear", .{ .text = "Clear" })},
            .methods = .{ .include = &.{.renamed("take", "_get_clear_button")} },
        }
    else
        @compileError("Unknown declarative export negative test case");

    pub fn take(_: *@This(), _: u8) void {}
    pub fn clear(_: *@This()) void {}
};

pub fn main() void {
    comptime schema.validate(Bad);
}

const std = @import("std");

const scenario = @import("scenario").name;

const schema = @import("schema");
