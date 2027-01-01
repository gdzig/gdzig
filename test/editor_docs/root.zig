const xml = @embedFile("class.xml");

/// Records the player score.
const DocumentedNode = struct {
    //! Shows the score & limit in the editor.
    base: *Node,
    /// Current score.
    score: i64 = 0,

    /// Score limit.
    pub const LIMIT = 100;
    /// @signal The score changed.
    pub const ScoreChanged = struct {
        value: i64,
    };

    /// Adds the given score.
    pub fn addScore(self: *DocumentedNode, amount: i64) void {
        self.score += amount;
    }

    pub fn create() !*DocumentedNode {
        const self = try allocator.create(DocumentedNode);
        self.* = .{ .base = Node.init() };
        self.base.setInstance(DocumentedNode, self);
        return self;
    }

    pub fn destroy(self: *DocumentedNode) void {
        allocator.destroy(self);
    }
};

pub fn register(r: *gdzig.extension.Registry) void {
    const class = r.createClass(DocumentedNode, {}, .auto);
    class.addMethod("add_score", .auto);
    class.addProperty("score", .auto);
    class.addSignal(DocumentedNode.ScoreChanged);
    class.addConst("LIMIT", .auto);
    r.addEditorDocs(xml);
}

var load_count: usize = 0;
var original: gdzig.c.GDExtensionsInterfaceEditorHelpLoadXmlFromUtf8Chars = null;

/// Records the actual call count and forwards to the real editor, so the test does not only check that the pointer exists.
fn observe(data: [*c]const u8) callconv(.c) void {
    if (std.mem.eql(u8, std.mem.span(data), xml)) load_count += 1;
    original.?(data);
}

test "pass XML for registered classes to Godot only at the editor level" {
    for ([_][]const u8{ "Records the player score.", "score &amp; limit", "name=\"add_score\"", "name=\"score_changed\"", "name=\"LIMIT\"", "name=\"score\"" }) |text| {
        try testing.expect(std.mem.indexOf(u8, xml, text) != null);
    }
    const editor = @import("options").minimum_initialization_level == .editor;
    try testing.expectEqual(editor, gdzig.class.Engine.isEditorHint());
    original = gdzig.raw.editorHelpLoadXmlFromUtf8Chars;
    defer gdzig.raw.editorHelpLoadXmlFromUtf8Chars = original;
    if (editor) try testing.expect(original != null);
    gdzig.raw.editorHelpLoadXmlFromUtf8Chars = &observe;
    gdzig.testing.loadModule(@This());
    try testing.expect(gdzig.class.ClassDb.classExists(.fromComptimeLatin1("DocumentedNode")));
    try testing.expectEqual(@as(usize, @intFromBool(editor)), load_count);
}

test "safely skip when the editor documentation interface is missing" {
    const saved = gdzig.raw.editorHelpLoadXmlFromUtf8Chars;
    defer gdzig.raw.editorHelpLoadXmlFromUtf8Chars = saved;
    gdzig.raw.editorHelpLoadXmlFromUtf8Chars = null;
    var registry = gdzig.extension.Registry.init(allocator);
    defer registry.deinit();
    registry.addEditorDocs(xml);
    registry.enter(.editor);
}

const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const allocator = gdzig.testing.allocator;
const Node = gdzig.class.Node;
