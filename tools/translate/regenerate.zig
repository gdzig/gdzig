const preamble =
    \\//! Generated from gdextension_interface.h by tools/translate/regenerate.zig.
    \\const target = @import("builtin").target;
    \\const arch = target.cpu.arch;
    \\// Match the pinned C translator's fixedEnumTagType and wchar_t rules.
    \\const EnumTag = if (target.abi == .msvc) c_int else c_uint;
    \\pub const wchar_t = switch (target.os.tag) {
    \\    .windows, .uefi, .ps4, .ps5 => c_ushort,
    \\    .openbsd, .netbsd => c_int,
    \\    else => if (target.os.tag.isDarwin()) c_int else switch (arch) {
    \\        .ve, .msp430 => c_uint,
    \\        .xcore => u8,
    \\        else => if (arch.isArm() or arch.isAarch64()) c_uint else c_int,
    \\    },
    \\};
    \\
;

/// Format portable Godot declarations and optionally compare them with the checked-in file.
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const cwd = std.Io.Dir.cwd();
    const source = try cwd.readFileAlloc(init.io, args[1], arena, .unlimited);
    const header = try cwd.readFileAlloc(init.io, args[2], arena, .unlimited);
    const generated = try portable(arena, source, header);

    if (args.len == 5) {
        const current = try cwd.readFileAlloc(init.io, args[4], arena, .unlimited);
        if (!mem.eql(u8, current, generated)) {
            std.process.fatal("Stale interface: run zig build --build-file tools/translate/build.zig regenerate", .{});
        }
    }
    try cwd.writeFile(init.io, .{ .sub_path = args[3], .data = generated });
}

fn portable(arena: mem.Allocator, source: []const u8, header: []const u8) ![]const u8 {
    // The pinned translator emits standard headers, then the input, then macros.
    const start = mem.find(u8, source, "pub const char32_t = u32;") orelse return error.MissingTypes;
    const end = mem.findPos(u8, source, start, "pub const __VERSION__") orelse return error.MissingMacros;
    const body = source[start..end];
    if (mem.count(u8, body, "usize") != mem.count(u8, header, "size_t")) return error.CheckPointerWidths;

    var out: std.Io.Writer.Allocating = .init(arena);
    try out.writer.writeAll(preamble);

    var enums: usize = 0;
    var lines = mem.tokenizeScalar(u8, body, '\n');
    while (lines.next()) |line| {
        try validate(line);
        if (mem.cutSuffix(u8, line, " = c_uint;")) |name| {
            try out.writer.print("{s} = EnumTag;\n", .{name});
            enums += 1;
            continue;
        }

        // C functions with unspecified arguments are non-variadic on wasm.
        if (mem.cut(u8, line, " = ?*const fn (...) ")) |callback| {
            const signature = mem.trimEnd(u8, callback[1], ";");
            try out.writer.print("{s} = if (target.cpu.arch.isWasm()) ?*const fn () {s} " ++
                "else ?*const fn (...) {s};\n", .{ callback[0], signature, signature });
        } else try out.writer.print("{s}\n", .{line});
    }
    if (enums != 6) return error.CheckEnumTypes;

    const tree = try std.zig.Ast.parse(arena, try out.toOwnedSliceSentinel(0), .{});
    if (tree.errors.len != 0) return error.InvalidTranslation;
    return tree.renderAlloc(arena);
}

fn validate(line: []const u8) !void {
    if (mem.count(u8, line, "@import") != mem.count(u8, line, "@import(\"std\")")) return error.UnexpectedImport;
    for ([_][]const u8{ "@compileError", "c_long", "c_ulong" }) |token| {
        if (mem.find(u8, line, token) != null) return error.UnexpectedType;
    }

    const decl = mem.cutPrefix(u8, line, "pub const ") orelse return;
    for ([_][]const u8{ "GD", "char16_t ", "char32_t " }) |prefix| {
        if (mem.startsWith(u8, decl, prefix)) return;
    }
    return error.UnexpectedDeclaration;
}

const std = @import("std");
const mem = std.mem;
