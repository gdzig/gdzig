//! Type-safe RPC configuration and invocation helpers for Godot `Node` classes.
//!
//! Validates RPC method signatures, transfer parameters, and argument tuples at
//! compile time, eliminating stringly-typed `rpc_config` dictionaries and
//! mismatched `Node.rpc` / `Node.rpc_id` argument lists.

/// Mirrors Godot `MultiplayerAPI.RPCMode`.
pub const Mode = enum(i64) {
    disabled = 0,
    any_peer = 1,
    authority = 2,
};

/// Mirrors Godot `MultiplayerPeer.TransferMode`.
pub const TransferMode = enum(i64) {
    unreliable = 0,
    unreliable_ordered = 1,
    reliable = 2,
};

/// Declarative RPC configuration matching Godot's `Node.rpc_config` dictionary keys.
pub const Config = struct {
    mode: Mode = .authority,
    transfer_mode: TransferMode = .reliable,
    call_local: bool = false,
    channel: i32 = 0,

    pub const Error = error{InvalidChannel};

    /// Validates runtime config bounds (channel index must be non-negative).
    pub fn validate(self: Config) Error!void {
        if (self.channel < 0) return error.InvalidChannel;
    }

    /// Populates a Godot `Dictionary` (or any test store providing `putInt`/`putBool`)
    /// with the exact `rpc_config` keys expected by `Node.rpc_config`.
    pub fn writeToStore(self: Config, store: anytype) !void {
        try self.validate();
        try store.putInt("rpc_mode", @backingInt(self.mode));
        try store.putInt("transfer_mode", @backingInt(self.transfer_mode));
        try store.putBool("call_local", self.call_local);
        try store.putInt("channel", self.channel);
    }
};

/// Extracts the parameter tuple after the receiver (`*Class` / `*const Class`)
/// for a concrete instance method `decl_name` on `Class`.
pub fn MethodParamsTuple(comptime Class: type, comptime decl_name: [:0]const u8) type {
    if (!@hasDecl(Class, decl_name)) {
        @compileError("rpc.Endpoint: method '" ++ decl_name ++ "' does not exist on " ++ @typeName(Class));
    }
    const FnType = @TypeOf(@field(Class, decl_name));
    if (@typeInfo(FnType) != .@"fn") {
        @compileError("rpc.Endpoint: declaration '" ++ decl_name ++ "' on " ++ @typeName(Class) ++ " is not a function");
    }
    const fn_info = @typeInfo(FnType).@"fn";
    if (fn_info.is_generic or fn_info.attrs.varargs) {
        @compileError("rpc.Endpoint: method '" ++ decl_name ++ "' on " ++ @typeName(Class) ++ " must be concrete and non-varargs");
    }
    if (fn_info.param_types.len == 0) {
        @compileError("rpc.Endpoint: method '" ++ decl_name ++ "' on " ++ @typeName(Class) ++ " must take *Class or *const Class");
    }
    const receiver = fn_info.param_types[0] orelse
        @compileError("rpc.Endpoint: method '" ++ decl_name ++ "' receiver cannot be anytype");
    if (receiver != *Class and receiver != *const Class) {
        @compileError("rpc.Endpoint: method '" ++ decl_name ++ "' receiver must be *" ++ @typeName(Class) ++ " or *const " ++ @typeName(Class));
    }

    const arg_count = fn_info.param_types.len - 1;
    var types: [arg_count]type = undefined;
    for (0..arg_count) |i| {
        types[i] = fn_info.param_types[i + 1] orelse
            @compileError("rpc.Endpoint: method '" ++ decl_name ++ "' parameters cannot be anytype");
    }
    return @Tuple(&types);
}

/// Compile-time validated RPC endpoint bound to `Class.<decl_name>` and Godot method `godot_name`.
pub fn Endpoint(
    comptime Class: type,
    comptime decl_name: [:0]const u8,
    comptime godot_name: [:0]const u8,
    comptime config: Config,
) type {
    comptime {
        if (godot_name.len == 0) {
            @compileError("rpc.Endpoint: godot_name must not be empty");
        }
        if (config.channel < 0) {
            @compileError("rpc.Endpoint: channel must be >= 0");
        }
    }

    const ParamsType = MethodParamsTuple(Class, decl_name);

    return struct {
        pub const TargetClass = Class;
        pub const zig_decl: [:0]const u8 = decl_name;
        pub const method_name: [:0]const u8 = godot_name;
        pub const rpc_config: Config = config;
        pub const Params = ParamsType;
        pub const arg_count: usize = @typeInfo(ParamsType).@"struct".field_types.len;

        fn assertCompatibleReceiver(comptime Gdzig: type, comptime ReceiverType: type) void {
            const info = @typeInfo(ReceiverType);
            if (info != .pointer or info.pointer.size != .one) {
                @compileError("rpc.Endpoint expects a single-item pointer to " ++ @typeName(Class) ++ " or subclass, found " ++ @typeName(ReceiverType));
            }
            Gdzig.class.assertIsA(Class, info.pointer.child);
        }

        /// Configures this RPC endpoint on a Godot `Node` (or subclass of `TargetClass`)
        /// using `gdzig` dictionary/variant types supplied by the caller.
        pub fn configureWith(comptime Gdzig: type, node_or_instance: anytype) void {
            comptime assertCompatibleReceiver(Gdzig, @TypeOf(node_or_instance));
            const node = Gdzig.class.Node.upcast(node_or_instance);
            var dict = Gdzig.builtin.Dictionary.init();
            defer dict.deinit();

            putGodotKey(Gdzig, &dict, "rpc_mode", Gdzig.builtin.Variant.init(i64, @backingInt(config.mode)));
            putGodotKey(Gdzig, &dict, "transfer_mode", Gdzig.builtin.Variant.init(i64, @backingInt(config.transfer_mode)));
            putGodotKey(Gdzig, &dict, "call_local", Gdzig.builtin.Variant.init(bool, config.call_local));
            putGodotKey(Gdzig, &dict, "channel", Gdzig.builtin.Variant.init(i64, config.channel));

            const boxed = Gdzig.builtin.Variant.init(Gdzig.builtin.Dictionary, dict);
            defer boxed.deinit();
            node.rpcConfig(.fromComptimeLatin1(godot_name), boxed);
        }

        /// Broadcasts a compile-time type-checked RPC call to all configured peers.
        pub fn callWith(comptime Gdzig: type, node_or_instance: anytype, args: Params) Gdzig.global.Error {
            comptime assertCompatibleReceiver(Gdzig, @TypeOf(node_or_instance));
            const node = Gdzig.class.Node.upcast(node_or_instance);
            return node.rpcAlloc(.fromComptimeLatin1(godot_name), args);
        }

        /// Sends a compile-time type-checked RPC call to a single `peer_id`.
        pub fn callPeerWith(comptime Gdzig: type, node_or_instance: anytype, peer_id: i64, args: Params) Gdzig.global.Error {
            comptime assertCompatibleReceiver(Gdzig, @TypeOf(node_or_instance));
            const node = Gdzig.class.Node.upcast(node_or_instance);
            return node.rpcIdAlloc(peer_id, .fromComptimeLatin1(godot_name), args);
        }

        /// Invokes a mock transport callback with verified `method_name` and `args`.
        pub fn dispatchMock(transport: anytype, peer_id: ?i64, args: Params) !void {
            try transport.send(godot_name, config, peer_id, args);
        }
    };
}

fn putGodotKey(comptime Gdzig: type, dict: anytype, key: []const u8, val: anytype) void {
    var owned_val = val;
    defer owned_val.deinit();
    var k_str = Gdzig.builtin.String.fromLatin1(key);
    defer k_str.deinit();
    _ = dict.set(Gdzig.builtin.Variant.wrap(Gdzig.builtin.String, &k_str), owned_val);
}

//
// Unit Tests
//

test "type-safe RPC validates configuration, extracts the method argument tuple, and forwards canonical key values" {
    const MockNode = struct {
        hp: i64 = 100,

        pub fn takeDamage(self: *@This(), amount: i64, critical: bool) void {
            self.hp -= if (critical) amount * 2 else amount;
        }

        pub fn ping(self: *const @This()) void {
            _ = self;
        }
    };

    const TakeDamageRpc = Endpoint(MockNode, "takeDamage", "take_damage", .{
        .mode = .any_peer,
        .transfer_mode = .reliable,
        .call_local = true,
        .channel = 2,
    });
    const PingRpc = Endpoint(MockNode, "ping", "ping", .{
        .mode = .authority,
        .transfer_mode = .unreliable,
    });

    try std.testing.expectEqual(@as(usize, 2), TakeDamageRpc.arg_count);
    try std.testing.expectEqual(@as(usize, 0), PingRpc.arg_count);
    try std.testing.expectEqualStrings("take_damage", TakeDamageRpc.method_name);

    const Store = struct {
        rpc_mode: i64 = -1,
        transfer_mode: i64 = -1,
        call_local: bool = false,
        channel: i64 = -1,

        pub fn putInt(self: *@This(), key: []const u8, val: i64) !void {
            if (std.mem.eql(u8, key, "rpc_mode")) self.rpc_mode = val;
            if (std.mem.eql(u8, key, "transfer_mode")) self.transfer_mode = val;
            if (std.mem.eql(u8, key, "channel")) self.channel = val;
        }
        pub fn putBool(self: *@This(), key: []const u8, val: bool) !void {
            if (std.mem.eql(u8, key, "call_local")) self.call_local = val;
        }
    };

    var store: Store = .{};
    try TakeDamageRpc.rpc_config.writeToStore(&store);
    try std.testing.expectEqual(@as(i64, 1), store.rpc_mode);
    try std.testing.expectEqual(@as(i64, 2), store.transfer_mode);
    try std.testing.expect(store.call_local);
    try std.testing.expectEqual(@as(i64, 2), store.channel);

    const bad_cfg: Config = .{ .channel = -1 };
    try std.testing.expectError(error.InvalidChannel, bad_cfg.validate());

    const MockTransport = struct {
        last_method: []const u8 = "",
        last_peer: ?i64 = null,
        last_amount: i64 = 0,
        last_crit: bool = false,

        pub fn send(self: *@This(), method: []const u8, _: Config, peer_id: ?i64, args: TakeDamageRpc.Params) !void {
            self.last_method = method;
            self.last_peer = peer_id;
            self.last_amount = args[0];
            self.last_crit = args[1];
        }
    };

    var transport: MockTransport = .{};
    try TakeDamageRpc.dispatchMock(&transport, 42, .{ 35, true });
    try std.testing.expectEqualStrings("take_damage", transport.last_method);
    try std.testing.expectEqual(@as(?i64, 42), transport.last_peer);
    try std.testing.expectEqual(@as(i64, 35), transport.last_amount);
    try std.testing.expect(transport.last_crit);
}


const std = @import("std");
