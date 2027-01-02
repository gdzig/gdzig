fn playStreamWithDefaults(playback: *AudioStreamPlaybackPolyphonic, stream: *AudioStream) i64 {
    return playback.playStream(stream, .{});
}

noinline fn poisonStack() void {
    var buf: [8192]u8 = undefined;
    for (&buf) |*b| b.* = 0xAA;
    std.mem.doNotOptimizeAway(&buf);
}

test "call builtin method with void return type" {
    var arr: Array = .init();
    defer arr.deinit();

    // set only replaces an existing element. Allocate the slot first, then read the result back, to make sure the call actually took effect.
    try testing.expectEqual(@as(i64, 0), arr.resize(1));
    arr.set(0, .init(bool, true));
    const value = arr.get(0);
    defer value.deinit();
    try testing.expect(value.as(bool).?);
}

test "default values for basic and flag types" {
    // Verify the opt struct with Dictionary default compiles (don't execute - needs valid surface data)
    _ = &ArrayMesh.addSurfaceFromArrays;
}

test "flag bits are laid out by value, not declaration order" {
    // RenderingDevice.TextureUsageBits lists TEXTURE_USAGE_DEPTH_RESOLVE_ATTACHMENT_BIT
    // (bit 12) before TEXTURE_USAGE_STORAGE_BIT (bit 3) in extension_api.json. Each
    // field must still land at its own bit position regardless of that ordering.
    try std.testing.expectEqual(
        @as(u32, 1),
        @as(u32, @bitCast(RenderingDevice.TextureUsageBits{ .texture_usage_sampling_bit = true })),
    );
    try std.testing.expectEqual(
        @as(u32, 8),
        @as(u32, @bitCast(RenderingDevice.TextureUsageBits{ .texture_usage_storage_bit = true })),
    );
    try std.testing.expectEqual(
        @as(u32, 128),
        @as(u32, @bitCast(RenderingDevice.TextureUsageBits{ .texture_usage_can_copy_from_bit = true })),
    );
}

test "enums with duplicate values alias the first declared member" {
    // RenderingDevice.ShaderStage aliases bit-shifted values onto the plain stage
    // enumerators (e.g. SHADER_STAGE_VERTEX_BIT == SHADER_STAGE_FRAGMENT == 1); only
    // the first-declared name for each value may become an enum tag, later members
    // with the same value must be alias constants equal to it.
    try std.testing.expectEqual(@as(i32, 4), @backingInt(RenderingDevice.ShaderStage.shader_stage_compute));
    try std.testing.expectEqual(RenderingDevice.ShaderStage.shader_stage_fragment, RenderingDevice.ShaderStage.shader_stage_vertex_bit);
    try std.testing.expectEqual(RenderingDevice.ShaderStage.shader_stage_tesselation_control, RenderingDevice.ShaderStage.shader_stage_fragment_bit);

    // RenderingDevice.DriverResource has DRIVER_RESOURCE_VULKAN_PHYSICAL_DEVICE aliasing
    // the earlier-declared DRIVER_RESOURCE_PHYSICAL_DEVICE (both == 1).
    try std.testing.expectEqual(RenderingDevice.DriverResource.driver_resource_physical_device, RenderingDevice.DriverResource.driver_resource_vulkan_physical_device);
}

test "enums with an acronym in their name are callable" {
    // Godot's Viewport.MSAA is declared as Viewport.Msaa, and signatures must match it.
    const sub_viewport = SubViewport.init();
    defer sub_viewport.destroy();
    const viewport = Viewport.upcast(sub_viewport);

    viewport.setMsaa2d(.msaa_4x);
    try std.testing.expectEqual(Viewport.Msaa.msaa_4x, viewport.getMsaa2d());
}

// Bug A: omitting an optional argument whose default is a nullable heap builtin
// (String/StringName/Array/Dictionary/...) must materialize a real empty value.
// Pre-fix the generated code passed `&opt.name` where the `?T` field was null, so
// Godot dereferenced a null Array/Dictionary internal pointer -> segfault.
test "Bug A: omitting nullable Array optional arg does not segfault" {
    const node = Node.init();
    defer node.destroy();

    // addUserSignal(signal, opt: { arguments: ?Array = null }); omit arguments.
    var name: String = .fromLatin1("my_signal");
    defer name.deinit();
    node.addUserSignal(name, .{});

    var sig: StringName = .fromLatin1("my_signal", false);
    defer sig.deinit();
    try testing.expect(node.hasUserSignal(sig));
}

test "Bug A: omitting nullable String optional arg materializes empty default" {
    var s: String = .fromLatin1("a,b,c");
    defer s.deinit();

    var parts = s.split(.{});
    defer parts.deinit();

    try testing.expect(parts.size() >= 1);
}

test "non-empty StringName optional default compiles" {
    _ = &playStreamWithDefaults;
}

test "non-empty String optional default preserves declared value" {
    var input: String = .fromLatin1("x");
    defer input.deinit();

    var padded = input.lpad(3, .{});
    defer padded.deinit();

    var buf: [8]u8 = undefined;
    try testing.expectEqualStrings("  x", padded.toUtf8Buf(&buf));
}

test "empty StringName optional default remains valid" {
    const node = Node.init();
    defer node.destroy();

    var message: StringName = .fromLatin1("untranslated", false);
    defer message.deinit();

    var translated = node.tr(message, .{});
    defer translated.deinit();

    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("untranslated", translated.toUtf8Buf(&buf));
}

// Bug B: sub-8-byte scalar/enum/flag args and returns must be marshalled through int64
// temporaries to match the ptrcall ABI (godot-cpp method_ptrcall.h). These round-trips
// exercise the widened arg-encode and return-narrow paths under a poisoned stack, guarding
// against the out-of-bounds arg read / return-slot overwrite the narrow marshalling caused.
test "Bug B: enum arg and return round-trip under poisoned stack" {
    poisonStack();

    const node = Node.init();
    defer node.destroy();

    node.setProcessMode(.process_mode_disabled);

    poisonStack();
    try testing.expectEqual(Node.ProcessMode.process_mode_disabled, node.getProcessMode());
}

test "Bug B: i32 return under poisoned stack" {
    poisonStack();

    const node = Node.init();
    defer node.destroy();

    poisonStack();
    try testing.expectEqual(@as(i32, 0), node.getChildCount(.{}));
}

test "float math helpers return the selected precision" {
    const from_f32: f32 = 0.0;
    const to_f32: f32 = 1.0;
    const weight_f32: f32 = 0.5;
    const mixed_target: f64 = 1.0;
    const mixed_weight: f64 = 0.5;
    const angle_f32: f32 = gdzig.math.lerpAngle(f32, from_f32, mixed_target, mixed_weight);
    const lerp_f32: f32 = gdzig.math.lerpf(f32, from_f32, to_f32, weight_f32);

    try testing.expectApproxEqAbs(@as(f32, 0.5), angle_f32, 0.000001);
    try testing.expectApproxEqAbs(@as(f32, 0.5), lerp_f32, 0.000001);

    const angle_f64: f64 = gdzig.math.lerpAngle(f64, from_f32, mixed_target, mixed_weight);
    const lerp_f64: f64 = gdzig.math.lerpf(f64, from_f32, mixed_target, mixed_weight);

    try testing.expectApproxEqAbs(@as(f64, 0.5), angle_f64, 0.000000000001);
    try testing.expectApproxEqAbs(@as(f64, 0.5), lerp_f64, 0.000000000001);
}

test "integer math helpers return the selected width" {
    const value_i32: i32 = -5;
    const min_i64: i64 = 0;
    const max_i32: i32 = 10;
    const clamped_i32: i32 = gdzig.math.clampi(i32, value_i32, min_i64, max_i32);
    const clamped_i64: i64 = gdzig.math.clampi(i64, value_i32, min_i64, max_i32);
    const floored_i32: i32 = gdzig.math.floori(i32, @as(f32, 1.75));

    try testing.expectEqual(@as(i32, 0), clamped_i32);
    try testing.expectEqual(@as(i64, 0), clamped_i64);
    try testing.expectEqual(@as(i32, 1), floored_i32);
}

test "vararg utility function returns a native String" {
    var int: i64 = 7;
    var boolean = true;
    std.mem.doNotOptimizeAway(&int);
    std.mem.doNotOptimizeAway(&boolean);

    var joined = gdzig.general.str(.init(i64, 42), .{ int, boolean });
    defer joined.deinit();

    var buf: [16]u8 = undefined;
    try testing.expectEqualStrings("427true", joined.toUtf8Buf(&buf));
}

const std = @import("std");
const testing = std.testing;

const gdzig = @import("gdzig");
const Array = gdzig.builtin.Array;
const String = gdzig.builtin.String;
const StringName = gdzig.builtin.StringName;
const AudioStream = gdzig.class.AudioStream;
const AudioStreamPlaybackPolyphonic = gdzig.class.AudioStreamPlaybackPolyphonic;
const ArrayMesh = gdzig.class.ArrayMesh;
const RenderingDevice = gdzig.class.RenderingDevice;
const Node = gdzig.class.Node;
const SubViewport = gdzig.class.SubViewport;
const Viewport = gdzig.class.Viewport;
