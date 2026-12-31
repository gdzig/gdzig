/// Register one class, so an isolated entrypoint test allocates from its registry.
pub fn register(r: *gdzig.extension.Registry) void {
    r.addClass(FixtureNode, {}, .auto);
}

const FixtureNode = struct {
    base: *Node,

    /// Registration needs a constructor. The isolated tests never call it.
    pub fn create() !*FixtureNode {
        return error.Unexpected;
    }

    /// Registration needs a destructor. The isolated tests never call it.
    pub fn destroy(_: *FixtureNode) void {}
};

const gdzig = @import("gdzig");
const Node = gdzig.class.Node;
