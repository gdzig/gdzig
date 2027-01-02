//! Read class and member documentation from the Zig AST. The tool only parses source files and does not execute user code.
//! By convention the first line is the brief summary, later lines are the body, and a struct marked with @signal describes signal parameters.
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 6) return error.InvalidArguments;
    const dir = std.Io.Dir.cwd();
    const source = try dir.readFileAllocOptions(init.io, args[1], arena, .unlimited, .of(u8), 0);
    const xml = try generate(arena, source, args[2], args[3], args[4]);
    try dir.writeFile(init.io, .{ .sub_path = args[5], .data = xml });
}

/// Attribute values and body text share the same escaping rules, preserving UTF-8 and Godot BBCode.
fn escape(w: *Writer, value: []const u8) !void {
    for (value) |ch| switch (ch) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '"' => try w.writeAll("&quot;"),
        '\'' => try w.writeAll("&apos;"),
        else => try w.writeByte(ch),
    };
}

fn attr(w: *Writer, name: []const u8, value: []const u8) !void {
    try w.print(" {s}=\"", .{name});
    try escape(w, value);
    try w.writeByte('"');
}

fn element(w: *Writer, name: []const u8, value: []const u8) !void {
    try w.print("<{s}>", .{name});
    try escape(w, value);
    try w.print("</{s}>\n", .{name});
}

/// Accept only documentation tokens immediately attached to an AST declaration, so strings, ordinary comments, and method bodies are not misidentified.
fn comments(arena: std.mem.Allocator, tree: *const Ast, at: u32, container: bool) ![]const u8 {
    var start = at;
    var end = at;
    if (container) {
        while (tree.tokenTag(end) == .container_doc_comment) end += 1;
    } else {
        while (start > 0 and tree.tokenTag(start - 1) == .doc_comment) start -= 1;
    }
    var buf: Writer.Allocating = .init(arena);
    for (start..end) |i| {
        if (i != start) try buf.writer.writeByte('\n');
        try buf.writer.writeAll(std.mem.trim(u8, tree.tokenSlice(@intCast(i))[3..], " \t\r"));
    }
    return std.mem.trim(u8, buf.written(), "\n");
}

/// Strip Zig pointers, optional markers, and namespaces. Numeric types use Godot slot names.
fn typeName(arena: std.mem.Allocator, raw: []const u8) ![]const u8 {
    var name = std.mem.trimStart(u8, raw, "?* ");
    if (std.mem.startsWith(u8, name, "const ")) name = name[6..];
    if (std.mem.lastIndexOfScalar(u8, name, '.')) |i| name = name[i + 1 ..];
    if (name.len > 1 and std.ascii.isDigit(name[1])) switch (name[0]) {
        'i', 'u' => return "int",
        'f' => return "float",
        else => {},
    };
    if (eql(u8, name, "usize") or eql(u8, name, "isize")) return "int";
    if (eql(u8, name, "void") or eql(u8, name, "bool")) return name;
    return casez.allocConvert(arena, names.type, name);
}

fn param(w: *Writer, index: usize, name: []const u8, ty: []const u8) !void {
    try w.print("<param index=\"{d}\"", .{index});
    try attr(w, "name", name);
    try attr(w, "type", ty);
    try w.writeAll(" />\n");
}

const Section = enum { methods, members, signals, constants };

const Generator = struct {
    arena: std.mem.Allocator,
    tree: *const Ast,
    w: *Writer,

    fn section(g: Generator, kind: Section, members: []const Ast.Node.Index) !void {
        const tree = g.tree;
        const w = g.w;
        try w.print("<{s}>\n", .{@tagName(kind)});
        for (members) |node| {
            const doc = try comments(g.arena, tree, tree.firstToken(node), false);
            if (doc.len == 0) continue;
            switch (kind) {
                .methods => {
                    var buf: [1]Ast.Node.Index = undefined;
                    const proto = tree.fullFnProto(&buf, node) orelse continue;
                    if (proto.visib_token == null) continue;
                    const name = tree.tokenSlice(proto.name_token orelse continue);
                    if (eql(u8, name, "create") or eql(u8, name, "destroy")) continue;
                    try w.writeAll("<method");
                    try attr(w, "name", try casez.allocConvert(g.arena, names.method, name));
                    try w.writeAll(">\n<return");
                    const ret = proto.ast.return_type.unwrap() orelse return error.MissingReturnType;
                    try attr(w, "type", try typeName(g.arena, tree.getNodeSource(ret)));
                    try w.writeAll(" />\n");
                    var it = proto.iterate(tree);
                    var index: usize = 0;
                    while (it.next()) |p| {
                        const arg = tree.tokenSlice(p.name_token orelse continue);
                        if (eql(u8, arg, "self")) continue;
                        const ty = p.type_expr orelse continue;
                        try param(w, index, arg, try typeName(g.arena, tree.getNodeSource(ty)));
                        index += 1;
                    }
                    try element(w, "description", doc);
                    try w.writeAll("</method>\n");
                },
                .members => {
                    const field = tree.fullContainerField(node) orelse continue;
                    const name = tree.tokenSlice(field.ast.main_token);
                    if (eql(u8, name, "base")) continue;
                    try w.writeAll("<member");
                    try attr(w, "name", try casez.allocConvert(g.arena, names.property, name));
                    try attr(w, "type", try typeName(g.arena, tree.getNodeSource(field.ast.type_expr.unwrap().?)));
                    try w.writeByte('>');
                    try escape(w, doc);
                    try w.writeAll("</member>\n");
                },
                .signals, .constants => {
                    const decl = tree.fullVarDecl(node) orelse continue;
                    if (tree.tokenTag(decl.ast.mut_token) != .keyword_const) continue;
                    const name = tree.tokenSlice(decl.ast.mut_token + 1);
                    const value = decl.ast.init_node.unwrap() orelse continue;
                    if (kind == .constants) {
                        if (decl.visib_token == null) continue;
                        // Parse integer literals, and do not treat imports, type declarations, or arbitrary expressions as constant values.
                        const n = std.fmt.parseInt(i64, tree.getNodeSource(value), 0) catch continue;
                        try w.writeAll("<constant");
                        try attr(w, "name", name);
                        try w.print(" value=\"{d}\">", .{n});
                        try escape(w, doc);
                        try w.writeAll("</constant>\n");
                    } else {
                        if (!std.mem.startsWith(u8, doc, "@signal")) continue;
                        var buf: [2]Ast.Node.Index = undefined;
                        const signal = tree.fullContainerDecl(&buf, value) orelse return error.InvalidSignal;
                        try w.writeAll("<signal");
                        try attr(w, "name", try casez.allocConvert(g.arena, names.signal, name));
                        try w.writeAll(">\n");
                        var index: usize = 0;
                        for (signal.ast.members) |arg| {
                            const field = tree.fullContainerField(arg) orelse continue;
                            try param(w, index, tree.tokenSlice(field.ast.main_token), try typeName(g.arena, tree.getNodeSource(field.ast.type_expr.unwrap().?)));
                            index += 1;
                        }
                        try element(w, "description", std.mem.trimStart(u8, doc["@signal".len..], " \n"));
                        try w.writeAll("</signal>\n");
                    }
                },
            }
        }
        try w.print("</{s}>\n", .{@tagName(kind)});
    }
};

/// The arena holds both temporary AST data and the final XML, and is reclaimed when the build tool exits.
pub fn generate(arena: std.mem.Allocator, source: [:0]const u8, class_name: []const u8, zig_name: []const u8, inherits: []const u8) ![]const u8 {
    const tree = try Ast.parse(arena, source, .{});
    if (tree.errors.len != 0) return error.InvalidZigSource;
    var doc = try comments(arena, &tree, 0, true);
    var members = tree.rootDecls();
    var buf: [2]Ast.Node.Index = undefined;
    if (zig_name.len != 0) {
        for (tree.rootDecls()) |node| {
            const decl = tree.fullVarDecl(node) orelse continue;
            if (!eql(u8, tree.tokenSlice(decl.ast.mut_token + 1), zig_name)) continue;
            const value = decl.ast.init_node.unwrap() orelse return error.ExpectedStruct;
            const container = tree.fullContainerDecl(&buf, value) orelse return error.ExpectedStruct;
            if (tree.tokenTag(container.ast.main_token) != .keyword_struct) return error.ExpectedStruct;
            members = container.ast.members;
            const outer = try comments(arena, &tree, decl.firstToken(), false);
            const inner = try comments(arena, &tree, container.ast.main_token + 2, true);
            if (outer.len != 0) doc = outer;
            if (inner.len != 0) doc = if (outer.len == 0) inner else try std.mem.concat(arena, u8, &.{ outer, "\n", inner });
            break;
        } else return error.ClassNotFound;
    }
    var output: Writer.Allocating = .init(arena);
    const w = &output.writer;
    try w.writeAll("<?xml version=\"1.0\" encoding=\"UTF-8\" ?>\n<class");
    try attr(w, "name", class_name);
    try attr(w, "inherits", inherits);
    try w.writeAll(">\n");
    const end = std.mem.indexOfScalar(u8, doc, '\n') orelse doc.len;
    try element(w, "brief_description", doc[0..end]);
    try element(w, "description", std.mem.trimStart(u8, doc[end..], "\n"));
    const g: Generator = .{ .arena = arena, .tree = &tree, .w = w };
    inline for (.{ Section.methods, Section.members, Section.signals, Section.constants }) |kind| try g.section(kind, members);
    try w.writeAll("</class>\n");
    return output.written();
}

test "extract classes, methods, properties, signals, constants, and XML special characters" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source =
        \\/// Brief <example> & "quotes"
        \\pub const Probe = struct {
        \\    //! Body
        \\    /// Current score
        \\    scoreValue: i64,
        \\    /// Add score
        \\    pub fn addScore(self: *Probe, delta: i64) bool { return true; }
        \\    /// @signal Score updated
        \\    pub const ScoreChanged = struct { amount: i64 };
        \\    /// Limit
        \\    pub const MAX = 0x10;
        \\    /// Should not be exported
        \\    fn private() void {}
        \\};
    ;
    const xml = try generate(arena.allocator(), source, "CustomProbe", "Probe", "Node");
    for ([_][]const u8{
        "<class name=\"CustomProbe\" inherits=\"Node\">",
        "<brief_description>Brief &lt;example&gt; &amp; &quot;quotes&quot;</brief_description>",
        "<description>Body</description>",
        "<method name=\"add_score\">",
        "<return type=\"bool\" />",
        "<param index=\"0\" name=\"delta\" type=\"int\" />",
        "<member name=\"score_value\" type=\"int\">Current score</member>",
        "<signal name=\"score_changed\">",
        "<description>Score updated</description>",
        "<constant name=\"MAX\" value=\"16\">Limit</constant>",
    }) |needle| try std.testing.expect(std.mem.indexOf(u8, xml, needle) != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, "Should not be exported") == null);
}

test "file-level docs support CRLF, and invalid source or a missing type reports an error" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "//! First line\r\n//! Second line\r\nconst misleading = \"/// ignored\";\r\n";
    const xml = try generate(a, source, "FileClass", "", "Object");
    try std.testing.expect(std.mem.indexOf(u8, xml, "<description>Second line</description>") != null);
    try std.testing.expectError(error.ClassNotFound, generate(a, source, "Bad", "Bad", "Node"));
    try std.testing.expectError(error.InvalidZigSource, generate(a, "const =", "Bad", "", "Node"));
}


const std = @import("std");
const Ast = std.zig.Ast;
const eql = std.mem.eql;
const Writer = std.Io.Writer;

const casez = @import("casez");

const names = @import("common").godot_case;
