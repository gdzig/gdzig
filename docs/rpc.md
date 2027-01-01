# Type-safe RPC

`gdzig.extension.rpc` describes an RPC endpoint with a mode, a transfer mode, and an argument tuple. Signatures are checked at compile time, so a call does not depend on a stringly typed `rpc_config` dictionary.

`Mode` mirrors `MultiplayerAPI.RPCMode`: `disabled`, `any_peer`, and `authority`.

`TransferMode` mirrors `MultiplayerPeer.TransferMode`: `unreliable`, `unreliable_ordered`, and `reliable`.

```zig
const rpc = gdzig.extension.rpc;

const DamageRpc = rpc.Endpoint(Player, "takeDamage", "take_damage", .{
    .mode = .any_peer,
    .transfer_mode = .reliable,
});

DamageRpc.configureWith(gdzig, player);
_ = DamageRpc.callWith(gdzig, player, .{ 10, false });
```

`configureWith` writes the RPC configuration onto the node. `callWith` sends the call, and `callPeerWith` sends it to one peer. The argument tuple must match the declared method parameters.
